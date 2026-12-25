#pragma once

#include <cstddef>
#include <cstdint>
#include <span>

#include "lua/lua_vm.hpp"

namespace tabos::audio {

class Sound;

inline constexpr std::size_t voice_count = 6;
inline constexpr std::size_t all_voices = voice_count;
inline constexpr std::size_t max_sfx_notes = 32;
inline constexpr unsigned sample_rate = 22050;
inline constexpr double max_tone_duration = UINT32_MAX / static_cast<double>(sample_rate);

enum class Action { PlayTone, Stop, SetFrequency, SetWaveform, SetVolume, PlayWav, PlaySfx };
enum class Waveform { Sine, Square, Sawtooth, Triangle, Organ, Noise, Phaser, Count };

struct Note {
    double hz;
    Waveform waveform;
    double volume;
    double duration;
    int loop_offset = 0; // A nonzero offset jumps relative to this note after it plays.
};

// Initialize once after M5.begin() and before starting Lua.
bool init();

// Voice is zero-based. all_voices stops every voice or sets the master volume.
// The value is Hz for SetFrequency, or a linear gain (0..1) for SetVolume.
// For Stop, finish_playback disables jumps in active and queued effects so playback can finish.
bool post(Action action, std::size_t voice, double value = 0, Waveform waveform = Waveform::Sine,
          bool finish_playback = false);
// all_voices checks whether any voice is idle. Returns false if audio is unavailable.
bool is_idle(std::size_t voice);
enum class JackState { Unknown, Connected, Disconnected };
JackState headphone_state();
// Returns the one-based note index, or zero when no synthesized note is playing.
unsigned position(std::size_t voice);
// Duration is in seconds. Volume is the oscillator gain (0..1), scaled by voice gain.
bool play_tone(std::size_t voice, double hz, Waveform waveform, double volume, double duration);
// Copies the notes and replaces pending playback. all_voices selects an idle voice as for play_wav.
// Returns nullptr on admission, or a static error message.
const char* play_sfx(std::size_t voice, std::span<const Note> notes);
// all_voices selects the first idle voice at dispatch, or drops the sound if all are busy.
bool play_wav(std::size_t voice, Sound& sound);
lua_vm::Module lua_module();

}
