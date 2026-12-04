#include "audio.hpp"
#include "sound.hpp"

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdio>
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
};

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

bool is_voice_playback(const Command& command)
{
    return command.voice < voice_count &&
           (command.action == Action::PlayTone || command.action == Action::PlayWav);
}

// A playback command keeps its slot until it starts, even after dispatch to the mixer.
std::array<std::atomic<unsigned>, voice_count> pending_playback{};

struct Voice {
    void seed_noise(uint32_t seed)
    {
        noise_state = seed == 0 ? 1 : seed;
    }

    bool idle() const
    {
        return remaining == 0 && queued_count == 0 && envelope == 0;
    }

    void stop()
    {
        remaining = 0;
        sound.reset();
        while (queued_count != 0) {
            const auto& pending = pop();
            if (pending.sound) {
                pending.sound->release();
            }
            --pending_playback[pending.voice];
        }
    }

    void apply(const Command& command, const Wavetables& tables)
    {
        switch (command.action) {
        case Action::PlayTone:
        case Action::PlayWav:
            if (remaining == 0 && queued_count == 0) {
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
            volume = std::lround(command.value * gain_max);
            break;
        }
    }

    int8_t sample(const Wavetables& tables)
    {
        if (remaining == 0 && queued_count != 0) {
            start(pop());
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
    int volume = gain_max;
    Waveform waveform = Waveform::Sine;
    SoundRef sound;
    bool last_was_tone = false;
    bool releasing = false;

    const Command& pop()
    {
        const auto& command = queued[queued_head];
        queued_head = (queued_head + 1) % queued.size();
        --queued_count;
        return command;
    }

    void start(const Command& command)
    {
        if (is_voice_playback(command)) {
            --pending_playback[command.voice];
        }
        if (envelope == 0 || !last_was_tone) {
            phase = 0;
        }
        if (releasing && envelope != 0) {
            envelope = envelope_max;
        }
        releasing = false;

        last_was_tone = command.action == Action::PlayTone;
        if (last_was_tone) {
            remaining = command.tone_samples;
            waveform = command.waveform;
            volume = command.tone_volume;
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
        return static_cast<int8_t>(last_source * envelope * volume / (envelope_max * gain_max));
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
        if (pending.sound) {
            pending.sound->release();
        }
        if (is_voice_playback(pending)) {
            --pending_playback[pending.voice];
        }
    }
}

bool enqueue(const Command& command)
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
        const bool voice_playback = is_voice_playback(command);
        if (!voice_playback || pending_playback[command.voice].load() < queue_depth) {
            if (voice_playback) {
                ++pending_playback[command.voice];
            }
            queued = xQueueSend(command_queues[command.voice], &command, 0) == pdPASS;
            if (voice_playback && !queued) {
                --pending_playback[command.voice];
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
                voices[command.voice].apply(command, tables);
            } else if (command.action == Action::PlayWav) {
                const auto idle = std::find_if(voices.begin(), voices.end(), [](const Voice& voice) {
                    return voice.idle();
                });
                if (idle != voices.end()) {
                    idle->apply(command, tables);
                } else {
                    command.sound->release();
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
        action == Action::PlayWav || action == Action::PlayTone) {
        return false;
    }
    const Command command{action, voice, value, waveform};
    return enqueue(command);
}

bool play_tone(std::size_t voice, double hz, Waveform waveform, double volume, double duration)
{
    if (voice >= voice_count || !(hz > 0 && hz < sample_rate / 2) ||
        waveform < Waveform::Sine || waveform >= Waveform::Count ||
        !(volume >= 0 && volume <= 1) || !(duration > 0 && duration <= max_tone_duration)) {
        return false;
    }

    Command command{Action::PlayTone, voice, hz, waveform};
    command.tone_samples = static_cast<uint32_t>(std::max(1.0, std::round(duration * sample_rate)));
    command.tone_volume = std::lround(volume * gain_max);
    return enqueue(command);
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
