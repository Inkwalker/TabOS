#include "audio.hpp"
#include "voice.hpp"

#include <algorithm>
#include <array>
#include <atomic>
#include <bit>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <memory>
#include <new>
#include <optional>

#include "M5Unified.h"
#include "esp_log.h"
#include "esp_random.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/semphr.h"
#include "freertos/task.h"

namespace tabos::audio {
namespace {

using namespace detail;

constexpr const char* tag = "audio";
constexpr int audio_core = 0;
constexpr UBaseType_t speaker_priority = 3;
constexpr int speaker_channel = 0;
constexpr std::size_t block_samples = 64; // Frames per PCM block and DMA buffer.
static_assert(max_sfx_notes <= queue_depth);
constexpr unsigned playback_slot_mask = (1u << std::bit_width(queue_depth)) - 1;
constexpr std::size_t queue_count = voice_count + 1; // One extra queue for mixer-wide commands.
constexpr int mix_divisor = 8; // Keep roughly the same output level and leave headroom.
constexpr int pcm_scale = 256; // Expand signed 8-bit levels into the 16-bit PCM range.
static_assert(voice_count <= mix_divisor);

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
    command.loop_offset = note.loop_offset;
    return command;
}

// Store the generation and slot count together so the mixer can release slots
// while a producer replaces the queue. Superseded commands release no slots.
std::array<std::atomic<unsigned>, voice_count> pending_playback{};
std::atomic<unsigned> mixer_busy_voices{0};
std::array<std::atomic<unsigned>, voice_count> mixer_note_positions{};

unsigned playback_generation(unsigned state)
{
    return state & ~playback_slot_mask;
}

}

namespace detail {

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

}

namespace {

std::array<QueueHandle_t, queue_count> command_queues{};
QueueSetHandle_t command_set = nullptr;
SemaphoreHandle_t command_gate = nullptr;
TaskHandle_t mixer_task = nullptr;
std::atomic<bool> ready{false};

bool receive_command(Command& command)
{
    const auto queue = xQueueSelectFromSet(command_set, 0);
    return queue && xQueueReceive(queue, &command, 0) == pdPASS;
}

std::optional<Command> drain_commands()
{
    std::optional<Command> master_volume;
    Command pending;
    while (receive_command(pending)) {
        if (pending.voice == all_voices && pending.action == Action::SetVolume) {
            master_volume = pending;
        }
        discard(pending);
    }
    return master_volume;
}

bool enqueue(Command command)
{
    const bool stop_all = command.action == Action::Stop && command.voice == all_voices &&
                          !command.finish_playback;
    const bool set_master_volume = command.action == Action::SetVolume && command.voice == all_voices;
    // The shell sets the master volume immediately after stopping all playback.
    if (!command_gate || xSemaphoreTake(command_gate, (stop_all || set_master_volume) ? portMAX_DELAY : 0) != pdTRUE) {
        return false;
    }
    if (stop_all && ready.load()) {
        // A lifecycle boundary must discard old queued playback and must not
        // lose its stop command to a full queue. The gate also excludes the
        // mixer while we consume the queue set's notifications and commands.
        // Keep the latest gain so stop-all cannot undo a pending volume change.
        if (const auto volume = drain_commands()) {
            xQueueSend(command_queues[all_voices], &*volume, 0);
        }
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
    if (queued) {
        xTaskNotify(mixer_task, 0, eNoAction);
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

void dispatch_commands(std::array<Voice, voice_count>& voices, int& master_volume)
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
                voices[command.voice].apply(command);
            } else if (command.action == Action::PlayWav || command.action == Action::PlaySfx) {
                const auto idle = std::find_if(voices.begin(), voices.end(), [](const Voice& voice) {
                    return voice.idle();
                });
                if (idle != voices.end()) {
                    mixer_busy_voices.fetch_or(1u << (idle - voices.begin()));
                    idle->apply(command);
                } else {
                    discard(command);
                }
            } else if (command.action == Action::SetVolume) {
                master_volume = std::lround(command.value * gain_max);
            } else {
                for (auto& voice : voices) {
                    voice.stop(command.finish_playback);
                }
            }
        }
    }
}

void publish_voice_state(const std::array<Voice, voice_count>& voices)
{
    unsigned busy = 0;
    for (std::size_t i = 0; i < voices.size(); ++i) {
        mixer_note_positions[i].store(voices[i].position(), std::memory_order_relaxed);
        if (!voices[i].idle()) {
            busy |= 1u << i;
        }
    }
    mixer_busy_voices.store(busy);
}

// M5Unified configures both pins on the Tab5's first PI4IO expander.
// The headphones share the codec output, so only switch the amplifier.
constexpr TickType_t jack_poll_interval = pdMS_TO_TICKS(25);
std::atomic<JackState> jack_state{JackState::Unknown};

struct SpeakerRoute {
    bool speaker_enabled = true; // M5.Speaker.begin() enables the amplifier.
    bool previous_unplugged = true; // Accept the first valid boot sample immediately.

    void update()
    {
        constexpr uint8_t hp_det = 7;
        constexpr uint8_t spk_en = 1;
        auto& io = M5.getIOExpander(0);
        bool plugged;
        const bool valid = io.getInputLevel(hp_det, &plugged);
        const bool unplugged = valid && !plugged;
        // Mute immediately on insertion or a failed read. Require two clear
        // samples before re-enabling the speaker to filter contact bounce.
        const bool enable = unplugged && previous_unplugged;
        previous_unplugged = unplugged;
        if (!valid) {
            jack_state.store(JackState::Unknown);
        } else if (plugged || enable) {
            jack_state.store(plugged ? JackState::Connected : JackState::Disconnected);
        }
        if (enable != speaker_enabled && io.digitalWrite(spk_en, enable)) {
            speaker_enabled = enable;
        }
    }
};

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

    ToneInstrument::initialize_wavetables();

    const bool started = M5.Speaker.begin();
    SpeakerRoute route;
    if (started) {
        route.update();
    } else {
        M5.Speaker.end();
    }
    TickType_t last_poll = xTaskGetTickCount();
    mixer_task = xTaskGetCurrentTaskHandle();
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
        for (std::size_t block = 0;;) {
            const auto elapsed = xTaskGetTickCount() - last_poll;
            if (elapsed >= jack_poll_interval) {
                route.update();
                last_poll = xTaskGetTickCount();
            }
            dispatch_commands(voices, master_volume);

            if (std::all_of(voices.begin(), voices.end(), [](const Voice& voice) { return voice.idle(); })) {
                publish_voice_state(voices);
                // A notification stays pending even if a command arrives just before the wait.
                xTaskNotifyWait(0, 0, nullptr, jack_poll_interval);
                continue;
            }

            auto& buffer = buffers[block];
            for (auto& sample : buffer) {
                int mix = 0;
                for (auto& voice : voices) {
                    mix += voice.sample();
                }
                sample = static_cast<int16_t>(mix * master_volume * pcm_scale / (gain_max * mix_divisor));
            }
            publish_voice_state(voices);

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
            block = (block + 1) % buffers.size();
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

bool post(Action action, std::size_t voice, double value, Waveform waveform, bool finish_playback)
{
    const bool whole_mix = voice == all_voices && (action == Action::Stop || action == Action::SetVolume);
    if ((!whole_mix && voice >= voice_count) ||
        (action == Action::SetFrequency && !(value > 0 && value < sample_rate / 2)) ||
        (action == Action::SetVolume && !(value >= 0 && value <= 1)) ||
        (action == Action::SetWaveform && (waveform < Waveform::Sine || waveform >= Waveform::Count)) ||
        action == Action::PlayWav || action == Action::PlayTone || action == Action::PlaySfx) {
        return false;
    }
    Command command{action, voice, value, waveform};
    command.finish_playback = finish_playback;
    return enqueue(command);
}

JackState headphone_state()
{
    return ready.load() ? jack_state.load() : JackState::Unknown;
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

unsigned position(std::size_t voice)
{
    if (voice >= voice_count || !ready.load()) {
        return 0;
    }
    return mixer_note_positions[voice].load(std::memory_order_relaxed);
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
    const auto count = static_cast<int>(notes.size());
    for (int i = 0; i < count; ++i) {
        const auto offset = notes[i].loop_offset;
        if (offset < -i || offset >= count - i) {
            return "sound effect loop_offset must point to a note in the effect";
        }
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
