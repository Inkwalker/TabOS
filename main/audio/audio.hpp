#pragma once

#include <cstddef>
#include <cstdint>

#include "lua/lua_vm.hpp"

namespace tabos::audio {

class Sound;

inline constexpr std::size_t voice_count = 6;
inline constexpr std::size_t all_voices = voice_count;
inline constexpr unsigned sample_rate = 22050;
inline constexpr double max_tone_duration = UINT32_MAX / static_cast<double>(sample_rate);

enum class Action { PlayTone, Stop, SetFrequency, SetWaveform, SetVolume, PlayWav };
enum class Waveform { Sine, Square, Sawtooth, Triangle, Organ, Noise, Count };

// Initialize once after M5.begin() and before starting Lua.
bool init();

// Voice is zero-based. all_voices stops every voice or sets the master volume.
// The value is Hz for SetFrequency, or a linear gain (0..1) for SetVolume.
bool post(Action action, std::size_t voice, double value = 0, Waveform waveform = Waveform::Sine);
// Duration is in seconds and volume is a linear gain (0..1).
bool play_tone(std::size_t voice, double hz, Waveform waveform, double volume, double duration);
// all_voices selects the first idle voice at dispatch, or drops the sound if all are busy.
bool play_wav(std::size_t voice, Sound& sound);
lua_vm::Module lua_module();

}
