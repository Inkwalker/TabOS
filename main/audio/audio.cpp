#include "audio.hpp"
#include "sound.hpp"

#include <algorithm>
#include <array>
#include <atomic>
#include <bit>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <memory>
#include <new>
#include <numbers>

#include "M5Unified.h"
#include "esp_log.h"
#include "esp_random.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/semphr.h"
#include "freertos/task.h"

namespace tabos::audio {
namespace {

constexpr const char* tag = "audio";
constexpr int audio_core = 0;
constexpr UBaseType_t speaker_priority = 3;
constexpr int speaker_channel = 0;
constexpr std::size_t block_samples = 64; // Frames per PCM block and DMA buffer.
constexpr std::size_t queue_depth = 32;
static_assert(max_sfx_notes <= queue_depth);
constexpr unsigned playback_slot_mask = (1u << std::bit_width(queue_depth)) - 1;
constexpr std::size_t queue_count = voice_count + 1; // One extra queue for mixer-wide commands.
constexpr unsigned table_bits = 10;
constexpr unsigned phase_fraction_bits = 32 - table_bits;
constexpr int table_size = 1u << table_bits;
constexpr int voice_peak = INT8_MAX;
constexpr int mix_divisor = 8; // Keep roughly the same output level and leave headroom.
constexpr int pcm_scale = 256; // Expand signed 8-bit levels into the 16-bit PCM range.
static_assert(voice_count <= mix_divisor);
constexpr int envelope_max = sample_rate / 100; // 10 ms release at one unit per sample.
constexpr int attack_step = 2; // 5 ms attack.
constexpr int gain_max = 4096;

struct Command {
    Action action;
    std::size_t voice;
    double value;
    Waveform waveform;
    Sound* sound = nullptr; // The queue owns one reference for a PlayWav command.
    uint32_t tone_samples = 0;
    int tone_volume = gain_max;
    Command* notes = nullptr; // The queue owns this array until the effect starts.
    unsigned note_count = 0;
    unsigned generation = 0;
};

bool valid_note(const Note& note)
{
    return note.hz > 0 && note.hz < sample_rate / 2 &&
           note.waveform >= Waveform::Sine && note.waveform < Waveform::Count &&
           note.volume >= 0 && note.volume <= 1 &&
           note.duration > 0 && note.duration <= max_tone_duration;
}

Command tone_command(std::size_t voice, const Note& note)
{
    Command command{Action::PlayTone, voice, note.hz, note.waveform};
    command.tone_samples = static_cast<uint32_t>(std::max(1.0, std::round(note.duration * sample_rate)));
    command.tone_volume = std::lround(note.volume * gain_max);
    return command;
}

using Wavetable = std::array<int8_t, table_size>;
using Wavetables = std::array<Wavetable, static_cast<std::size_t>(Waveform::Noise)>;

constexpr uint32_t matching_phase(const Wavetable& table, int amplitude)
{
    std::size_t closest = 0;
    int closest_difference = 2 * voice_peak + 1;
    for (std::size_t i = 0; i < table.size(); ++i) {
        const int difference = std::abs(static_cast<int>(table[i]) - amplitude);
        // Relative amplitude tolerance; zero requires an exact match.
        if (difference * 100 <= std::abs(amplitude) * 15) {
            return static_cast<uint32_t>(i) << phase_fraction_bits;
        }
        if (difference < closest_difference) {
            closest = i;
            closest_difference = difference;
        }
    }
    return static_cast<uint32_t>(closest) << phase_fraction_bits;
}

unsigned playback_slots(const Command& command)
{
    if (command.voice >= voice_count) {
        return 0;
    }
    if (command.action == Action::PlaySfx) {
        return command.note_count;
    }
    return command.action == Action::PlayTone || command.action == Action::PlayWav;
}

// Store the generation and slot count together so the mixer can release slots
// while a producer replaces the queue. Superseded commands release no slots.
std::array<std::atomic<unsigned>, voice_count> pending_playback{};
std::atomic<unsigned> mixer_busy_voices{0};

unsigned playback_generation(unsigned state)
{
    return state & ~playback_slot_mask;
}

void release_playback_slots(std::size_t voice, unsigned generation, unsigned slots)
{
    auto& pending = pending_playback[voice];
    auto state = pending.load();
    while (playback_generation(state) == generation &&
           !pending.compare_exchange_weak(state, state - slots)) {
    }
}

void discard(const Command& command)
{
    if (command.sound) {
        command.sound->release();
    }
    delete[] command.notes;
    if (const auto slots = playback_slots(command)) {
        release_playback_slots(command.voice, command.generation, slots);
    }
}

struct Voice {
    void seed_noise(uint32_t seed)
    {
        noise_state = seed == 0 ? 1 : seed;
    }

    bool idle() const
    {
        return remaining == 0 && !effect && queued_count == 0 && envelope == 0;
    }

    void stop()
    {
        remaining = 0;
        sound.reset();
        clear_queue();
    }

    void apply(const Command& command, const Wavetables& tables)
    {
        switch (command.action) {
        case Action::PlaySfx:
            clear_queue();
            [[fallthrough]];
        case Action::PlayTone:
        case Action::PlayWav:
            if (remaining == 0 && !effect && queued_count == 0) {
                start(command);
            } else {
                queued[(queued_head + queued_count) % queued.size()] = command;
                ++queued_count;
            }
            break;
        case Action::Stop:
            stop();
            break;
        case Action::SetFrequency:
            if (remaining != 0 && !sound) {
                set_frequency(command.value);
            }
            break;
        case Action::SetWaveform:
            if (remaining != 0 && !sound && waveform != command.waveform) {
                waveform = command.waveform;
                if (waveform != Waveform::Noise) {
                    phase = matching_phase(tables[static_cast<std::size_t>(waveform)], last_source);
                }
            }
            break;
        case Action::SetVolume:
            voice_gain = std::lround(command.value * gain_max);
            update_gain();
            break;
        }
    }

    int8_t sample(const Wavetables& tables)
    {
        if (remaining == 0) {
            if (effect) {
                start_next_note();
            } else if (queued_count != 0) {
                start(pop());
            }
        }
        if (remaining != 0) {
            last_source = sound ? sound->sample(sound_position++) : oscillator_sample(tables);
            const auto result = output();
            envelope = std::min(envelope + attack_step, envelope_max);
            if (--remaining == 0) {
                sound.reset();
            }
            return result;
        }
        if (envelope == 0) {
            return 0;
        }

        // Extend the oscillator or the final WAV sample through the release.
        releasing = true;
        --envelope;
        if (last_was_tone) {
            last_source = oscillator_sample(tables);
        }
        return output();
    }

private:
    // The mixer is the sole owner of these commands. Slots are reserved by enqueue().
    std::array<Command, queue_depth> queued;
    std::size_t queued_head = 0;
    std::size_t queued_count = 0;
    std::size_t remaining = 0;
    std::size_t sound_position = 0;
    uint32_t phase = 0;
    uint32_t phase_step = 0;
    uint32_t noise_state = 1;
    int last_source = 0;
    int envelope = 0;
    int voice_gain = gain_max;
    int source_gain = gain_max;
    int output_gain = gain_max;
    Waveform waveform = Waveform::Sine;
    SoundRef sound;
    std::unique_ptr<Command[]> effect;
    unsigned next_note = 0;
    unsigned note_count = 0;
    unsigned effect_generation = 0;
    bool last_was_tone = false;
    bool releasing = false;

    const Command& pop()
    {
        const auto& command = queued[queued_head];
        queued_head = (queued_head + 1) % queued.size();
        --queued_count;
        return command;
    }

    void clear_queue()
    {
        if (effect) {
            const auto voice = effect[next_note].voice;
            if (voice < voice_count) {
                release_playback_slots(voice, effect_generation, note_count - next_note);
            }
            effect.reset();
        }
        while (queued_count != 0) {
            discard(pop());
        }
    }

    void start(const Command& command)
    {
        if (command.action == Action::PlaySfx) {
            effect.reset(command.notes);
            note_count = command.note_count;
            effect_generation = command.generation;
            next_note = 0;
            start_next_note();
        } else {
            start_sound(command, command.generation);
        }
    }

    void start_next_note()
    {
        start_sound(effect[next_note++], effect_generation);
        if (next_note == note_count) {
            effect.reset();
        }
    }

    void start_sound(const Command& command, unsigned generation)
    {
        if (playback_slots(command)) {
            release_playback_slots(command.voice, generation, 1);
        }
        if (envelope == 0 || !last_was_tone) {
            phase = 0;
        }
        if (releasing && envelope != 0) {
            envelope = envelope_max;
        }
        releasing = false;

        last_was_tone = command.action == Action::PlayTone;
        source_gain = last_was_tone ? command.tone_volume : gain_max;
        update_gain();
        if (last_was_tone) {
            remaining = command.tone_samples;
            waveform = command.waveform;
            set_frequency(command.value);
        } else {
            sound.reset(command.sound);
            remaining = sound->size();
            sound_position = 0;
        }
    }

    int oscillator_sample(const Wavetables& tables)
    {
        const auto index = phase >> phase_fraction_bits;
        phase += phase_step;
        if (waveform == Waveform::Noise) {
            // xorshift32 keeps the per-sample work in the mixer to integer operations.
            noise_state ^= noise_state << 13;
            noise_state ^= noise_state >> 17;
            noise_state ^= noise_state << 5;
            return static_cast<int>(noise_state % (2 * voice_peak + 1)) - voice_peak;
        }
        return tables[static_cast<std::size_t>(waveform)][index];
    }

    int8_t output() const
    {
        return static_cast<int8_t>(last_source * envelope * output_gain / (envelope_max * gain_max));
    }

    void update_gain()
    {
        output_gain = (source_gain * voice_gain + gain_max / 2) / gain_max;
    }

    void set_frequency(double frequency)
    {
        constexpr double phase_per_hz = 4294967296.0 / sample_rate;
        phase_step = std::max(uint32_t{1}, static_cast<uint32_t>(frequency * phase_per_hz));
    }
};

std::array<QueueHandle_t, queue_count> command_queues{};
QueueSetHandle_t command_set = nullptr;
SemaphoreHandle_t command_gate = nullptr;
std::atomic<bool> ready{false};

bool receive_command(Command& command)
{
    const auto queue = xQueueSelectFromSet(command_set, 0);
    return queue && xQueueReceive(queue, &command, 0) == pdPASS;
}

void drain_commands()
{
    Command pending;
    while (receive_command(pending)) {
        discard(pending);
    }
}

bool enqueue(Command command)
{
    const bool stop_all = command.action == Action::Stop && command.voice == all_voices;
    if (!command_gate || xSemaphoreTake(command_gate, stop_all ? portMAX_DELAY : 0) != pdTRUE) {
        return false;
    }
    if (stop_all && ready.load()) {
        // A lifecycle boundary must discard old queued playback and must not
        // lose its stop command to a full queue. The gate also excludes the
        // mixer while we consume the queue set's notifications and commands.
        drain_commands();
    }
    bool queued = false;
    if (ready.load()) {
        const auto slots = playback_slots(command);
        if (slots == 0) {
            queued = xQueueSend(command_queues[command.voice], &command, 0) == pdPASS;
        } else {
            auto& pending = pending_playback[command.voice];
            const auto state = pending.load();
            command.generation = playback_generation(state);
            if (command.action == Action::PlaySfx) {
                // Use the shared queue so even a full voice queue can be replaced.
                command.generation += playback_slot_mask + 1;
                queued = xQueueSend(command_queues[all_voices], &command, 0) == pdPASS;
                if (queued) {
                    pending.store(command.generation | slots);
                }
            } else if ((state & playback_slot_mask) + slots <= queue_depth) {
                pending += slots;
                queued = xQueueSend(command_queues[command.voice], &command, 0) == pdPASS;
                if (!queued) {
                    pending -= slots;
                }
            }
        }
    }
    xSemaphoreGive(command_gate);
    return queued;
}

void discard_pending_commands()
{
    // Close the queues to producers before releasing their sound references.
    xSemaphoreTake(command_gate, portMAX_DELAY);
    ready.store(false);
    xSemaphoreGive(command_gate);
    drain_commands();
}

void dispatch_commands(std::array<Voice, voice_count>& voices, const Wavetables& tables, int& master_volume)
{
    // Dispatch the commands already waiting before rendering the next block so a
    // queued successor is available even when the current sound ends in this block.
    auto waiting = uxQueueMessagesWaiting(command_set);
    std::array<Command, queue_depth> pending;
    while (waiting != 0) {
        std::size_t count = 0;
        // Select and receive together so stop-all cannot drain a selected queue.
        xSemaphoreTake(command_gate, portMAX_DELAY);
        while (count < pending.size() && count < waiting && receive_command(pending[count])) {
            ++count;
        }
        xSemaphoreGive(command_gate);
        if (count == 0) {
            break;
        }
        waiting -= count;
        for (std::size_t i = 0; i < count; ++i) {
            const auto& command = pending[i];
            if (command.voice != all_voices) {
                if (playback_slots(command) != 0) {
                    if (command.generation != playback_generation(pending_playback[command.voice].load())) {
                        discard(command);
                        continue;
                    }
                    // Publish busy before starting playback can release its pending slot.
                    mixer_busy_voices.fetch_or(1u << command.voice);
                }
                voices[command.voice].apply(command, tables);
            } else if (command.action == Action::PlayWav || command.action == Action::PlaySfx) {
                const auto idle = std::find_if(voices.begin(), voices.end(), [](const Voice& voice) {
                    return voice.idle();
                });
                if (idle != voices.end()) {
                    mixer_busy_voices.fetch_or(1u << (idle - voices.begin()));
                    idle->apply(command, tables);
                } else {
                    discard(command);
                }
            } else if (command.action == Action::SetVolume) {
                master_volume = std::lround(command.value * gain_max);
            } else {
                for (auto& voice : voices) {
                    voice.stop();
                }
            }
        }
    }
}

void publish_busy_voices(const std::array<Voice, voice_count>& voices)
{
    unsigned busy = 0;
    for (std::size_t i = 0; i < voices.size(); ++i) {
        if (!voices[i].idle()) {
            busy |= 1u << i;
        }
    }
    mixer_busy_voices.store(busy);
}

void task(void* context)
{
    auto config = M5.Speaker.config();
    config.sample_rate = sample_rate;
    config.dma_buf_len = block_samples;
    config.dma_buf_count = 4;
    config.task_pinned_core = audio_core;
    config.task_priority = speaker_priority;
    config.magnification = 8;
    M5.Speaker.config(config);
    M5.Speaker.setVolume(255);

    static Wavetables tables;
    auto& [sine, square, sawtooth, triangle, organ] = tables;
    for (int i = 0; i < table_size; ++i) {
        sine[i] = std::lround(voice_peak * std::sin(2 * std::numbers::pi * i / table_size));
        square[i] = i < table_size / 2 ? voice_peak : -voice_peak;
        sawtooth[i] = std::lround(voice_peak * (2.0 * i / (table_size - 1) - 1));
        triangle[i] = std::lround(voice_peak * (1 - 4 * std::abs(1.0 * i / table_size - 0.5)));
        // Two triangular lobes sharing a trough, with the second two-thirds as tall.
        const double lobe = 1 - std::abs(4.0 * (i % (table_size / 2)) / table_size - 1);
        const double rise = i < table_size / 2 ? 2.0 : 4.0 / 3;
        const double centered = rise * lobe - 5.0 / 6;
        organ[i] = std::lround(voice_peak * centered / (7.0 / 6));
    }

    const bool started = M5.Speaker.begin();
    if (!started) {
        M5.Speaker.end();
    }
    ready.store(started);
    xTaskNotify(static_cast<TaskHandle_t>(context), started, eSetValueWithOverwrite);
    if (started) {
        static std::array<Voice, voice_count> voices;
        for (auto& voice : voices) {
            voice.seed_noise(esp_random());
        }
        int master_volume = gain_max;
        // The speaker can hold two blocks at once. Render into a third block so
        // the next playRaw call can wait for a slot without overwriting PCM.
        std::array<std::array<int16_t, block_samples>, 3> buffers;
        for (std::size_t block = 0;; block = (block + 1) % buffers.size()) {
            dispatch_commands(voices, tables, master_volume);

            auto& buffer = buffers[block];
            for (auto& sample : buffer) {
                int mix = 0;
                for (auto& voice : voices) {
                    mix += voice.sample(tables);
                }
                sample = static_cast<int16_t>(mix * master_volume * pcm_scale / (gain_max * mix_divisor));
            }
            publish_busy_voices(voices);

            if (!M5.Speaker.playRaw(buffer.data(), buffer.size(), sample_rate, false, 1, speaker_channel)) {
                discard_pending_commands();
                for (auto& voice : voices) {
                    voice.stop();
                }
                ESP_LOGE(tag, "Could not queue PCM for playback");
                // Release the speaker's references before the buffers go out of scope.
                M5.Speaker.end();
                break;
            }
        }
    }
    vTaskDelete(nullptr);
}

bool create_command_queues()
{
    // One notification per command preserves submission order across the queues.
    command_set = xQueueCreateSet(queue_count * queue_depth);
    if (!command_set) {
        return false;
    }
    for (auto& queue : command_queues) {
        queue = xQueueCreate(queue_depth, sizeof(Command));
        if (!queue || xQueueAddToSet(queue, command_set) != pdPASS) {
            return false;
        }
    }
    return true;
}

void delete_command_queues()
{
    for (auto& queue : command_queues) {
        if (queue) {
            xQueueRemoveFromSet(queue, command_set);
            vQueueDelete(queue);
            queue = nullptr;
        }
    }
    if (command_set) {
        vQueueDelete(command_set);
        command_set = nullptr;
    }
}

}

bool init()
{
    if (create_command_queues()) {
        command_gate = xSemaphoreCreateMutex();
    }
    if (command_gate) {
        if (xTaskCreatePinnedToCore(task, "audio", 6144, xTaskGetCurrentTaskHandle(),
                                    speaker_priority + 1, nullptr, audio_core) == pdPASS) {
            uint32_t started = 0;
            xTaskNotifyWait(0, UINT32_MAX, &started, portMAX_DELAY);
            if (started) {
                return true;
            }
        }
        vSemaphoreDelete(command_gate);
        command_gate = nullptr;
    }
    delete_command_queues();
    return false;
}

bool post(Action action, std::size_t voice, double value, Waveform waveform)
{
    const bool whole_mix = voice == all_voices && (action == Action::Stop || action == Action::SetVolume);
    if ((!whole_mix && voice >= voice_count) ||
        (action == Action::SetFrequency && !(value > 0 && value < sample_rate / 2)) ||
        (action == Action::SetVolume && !(value >= 0 && value <= 1)) ||
        (action == Action::SetWaveform && (waveform < Waveform::Sine || waveform >= Waveform::Count)) ||
        action == Action::PlayWav || action == Action::PlayTone || action == Action::PlaySfx) {
        return false;
    }
    const Command command{action, voice, value, waveform};
    return enqueue(command);
}

bool is_idle(std::size_t voice)
{
    if (!ready.load() || voice > all_voices) {
        return false;
    }
    const auto voice_idle = [](std::size_t index) {
        return (pending_playback[index].load() & playback_slot_mask) == 0 &&
               (mixer_busy_voices.load() & (1u << index)) == 0;
    };
    if (voice != all_voices) {
        return voice_idle(voice);
    }
    for (std::size_t index = 0; index < voice_count; ++index) {
        if (voice_idle(index)) {
            return true;
        }
    }
    return false;
}

bool play_tone(std::size_t voice, double hz, Waveform waveform, double volume, double duration)
{
    const Note note{hz, waveform, volume, duration};
    return voice < voice_count && valid_note(note) && enqueue(tone_command(voice, note));
}

const char* play_sfx(std::size_t voice, std::span<const Note> notes)
{
    if (voice > all_voices || notes.empty() || notes.size() > max_sfx_notes ||
        !std::all_of(notes.begin(), notes.end(), valid_note)) {
        return "invalid sound effect";
    }

    std::unique_ptr<Command[]> commands(new (std::nothrow) Command[notes.size()]);
    if (!commands) {
        return "out of memory copying sound effect";
    }
    for (std::size_t i = 0; i < notes.size(); ++i) {
        commands[i] = tone_command(voice, notes[i]);
    }
    Command command{Action::PlaySfx, voice, 0, Waveform::Sine};
    command.notes = commands.get();
    command.note_count = static_cast<unsigned>(notes.size());
    if (!enqueue(command)) {
        return "audio queue is full or unavailable";
    }
    commands.release();
    return nullptr;
}

bool play_wav(std::size_t voice, Sound& sound)
{
    if (voice > all_voices) {
        return false;
    }
    sound.retain();
    if (enqueue({Action::PlayWav, voice, 0, Waveform::Sine, &sound})) {
        return true;
    }
    sound.release();
    return false;
}

}
