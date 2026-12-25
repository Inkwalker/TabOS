#pragma once

#include <algorithm>
#include <array>
#include <bit>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <memory>

#include "audio.hpp"
#include "instrument.hpp"
#include "sound.hpp"

namespace tabos::audio::detail {

inline constexpr std::size_t queue_depth = 32;
inline constexpr int gain_max = 4096;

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
    int8_t loop_offset = 0;
    bool finish_playback = false;
};

unsigned playback_slots(const Command& command);
void release_playback_slots(std::size_t voice, unsigned generation, unsigned slots);
void discard(const Command& command);

struct Voice {
    void seed_noise(uint32_t seed)
    {
        noise.seed(seed);
    }

    bool idle() const
    {
        return remaining == 0 && !effect && queued_count == 0 && envelope == 0;
    }

    unsigned position() const
    {
        return (last_was_tone || resting) && (remaining != 0 || effect) ? current_note + 1 : 0;
    }

    void stop(bool finish_playback = false)
    {
        if (finish_playback) {
            effect_jumps_enabled = false;
            return;
        }
        remaining = 0;
        sound.reset();
        clear_queue();
    }

    void apply(const Command& command)
    {
        switch (command.action) {
        case Action::PlaySfx:
            clear_queue();
            effect_jumps_enabled = true;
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
            stop(command.finish_playback);
            break;
        case Action::SetFrequency:
            if (remaining != 0 && !sound && !resting) {
                instrument().set_frequency(command.value);
            }
            break;
        case Action::SetWaveform:
            if (remaining != 0 && !sound && !resting && select_waveform(command.waveform)) {
                instrument().match_phase(last_source);
            }
            break;
        case Action::SetVolume:
            voice_gain = std::lround(command.value * gain_max);
            update_gain();
            break;
        }
    }

    int8_t sample()
    {
        if (remaining == 0) {
            if (effect) {
                advance_effect();
            }
            if (remaining == 0 && queued_count != 0) {
                start(pop());
            }
        }
        if (remaining != 0 && !resting) {
            last_source = sound ? sound->sample(sound_position++) : instrument().sample();
            const auto result = output();
            envelope = std::min(envelope + attack_step, envelope_max);
            if (--remaining == 0) {
                sound.reset();
            }
            return result;
        }
        if (remaining != 0) {
            --remaining;
        }
        if (envelope == 0) {
            return 0;
        }

        // Extend the oscillator or the final WAV sample through the release.
        --envelope;
        if (last_was_tone) {
            last_source = instrument().sample();
        }
        return output();
    }

private:
    static constexpr int envelope_max = sample_rate / 100; // 10 ms release at one unit per sample.
    static constexpr int attack_step = 2; // 5 ms attack.

    // The mixer is the sole owner of these commands. Slots are reserved by enqueue().
    std::array<Command, queue_depth> queued;
    std::size_t queued_head = 0;
    std::size_t queued_count = 0;
    std::size_t remaining = 0;
    std::size_t sound_position = 0;
    std::array<ToneInstrument, static_cast<std::size_t>(Waveform::Noise)> tones{
        ToneInstrument{Waveform::Sine},
        ToneInstrument{Waveform::Square},
        ToneInstrument{Waveform::Sawtooth},
        ToneInstrument{Waveform::Triangle},
        ToneInstrument{Waveform::Organ},
    };
    NoiseInstrument noise;
    PhaserInstrument phaser{Waveform::Triangle};
    int last_source = 0;
    int envelope = 0;
    int voice_gain = gain_max;
    int source_gain = gain_max;
    int output_gain = gain_max;
    SoundRef sound;
    std::unique_ptr<Command[]> effect;
    static_assert(max_sfx_notes <= 32);
    uint32_t started_notes = 0;
    int current_note = 0;
    int note_count = 0;
    unsigned effect_generation = 0;
    bool effect_jumps_enabled = true;
    Waveform active_waveform = Waveform::Sine;
    bool last_was_tone = false;
    bool resting = false;

    Instrument& instrument()
    {
        switch (active_waveform) {
        case Waveform::Noise:
            return noise;
        case Waveform::Phaser:
            return phaser;
        default:
            return tones[static_cast<std::size_t>(active_waveform)];
        }
    }

    bool select_waveform(Waveform waveform)
    {
        if (waveform == active_waveform) {
            return false;
        }
        auto& previous = instrument();
        active_waveform = waveform;
        instrument().continue_from(previous);
        return true;
    }

    const Command& pop()
    {
        const auto& command = queued[queued_head];
        queued_head = (queued_head + 1) % queued.size();
        --queued_count;
        return command;
    }

    void clear_queue()
    {
        clear_effect();
        while (queued_count != 0) {
            discard(pop());
        }
    }

    void clear_effect()
    {
        if (effect) {
            const auto voice = effect[0].voice;
            const auto unstarted = note_count - std::popcount(started_notes);
            if (voice < voice_count && unstarted != 0) {
                release_playback_slots(voice, effect_generation, unstarted);
            }
            effect.reset();
        }
    }

    void start(const Command& command)
    {
        if (command.action == Action::PlaySfx) {
            effect.reset(command.notes);
            note_count = command.note_count;
            effect_generation = command.generation;
            started_notes = 0;
            start_effect_note(0);
        } else {
            if (playback_slots(command)) {
                release_playback_slots(command.voice, command.generation, 1);
            }
            current_note = 0;
            start_sound(command);
        }
    }

    void advance_effect()
    {
        const auto offset = effect[current_note].loop_offset;
        const auto next_note = current_note + (effect_jumps_enabled && offset != 0 ? offset : 1);
        if (next_note == note_count) {
            clear_effect();
        } else {
            start_effect_note(next_note);
        }
    }

    void start_effect_note(int index)
    {
        current_note = index;
        const auto& command = effect[index];
        const auto bit = uint32_t{1} << index;
        // A jump can revisit a note whose slot has already been released.
        if ((started_notes & bit) == 0) {
            started_notes |= bit;
            if (command.voice < voice_count) {
                release_playback_slots(command.voice, effect_generation, 1);
            }
        }
        start_sound(command);
        if (index + 1 == note_count && (!effect_jumps_enabled || command.loop_offset == 0)) {
            clear_effect();
        }
    }

    void start_sound(const Command& command)
    {
        // Count the rest while releasing the previous source at its original gain.
        resting = command.action == Action::PlayTone && command.tone_volume == 0;
        if (resting) {
            remaining = command.tone_samples;
            return;
        }
        if (envelope == 0 || !last_was_tone) {
            instrument().reset_phase();
        }

        last_was_tone = command.action == Action::PlayTone;
        source_gain = last_was_tone ? command.tone_volume : gain_max;
        update_gain();
        if (last_was_tone) {
            remaining = command.tone_samples;
            select_waveform(command.waveform);
            instrument().set_frequency(command.value);
        } else {
            sound.reset(command.sound);
            remaining = sound->size();
            sound_position = 0;
        }
    }

    int8_t output() const
    {
        return static_cast<int8_t>(last_source * envelope * output_gain / (envelope_max * gain_max));
    }

    void update_gain()
    {
        output_gain = (source_gain * voice_gain + gain_max / 2) / gain_max;
    }
};

}
