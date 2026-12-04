# audio

Audio uses six voices numbered 1–6. Each voice plays an oscillator or a loaded WAV sound. Available waveforms are `"sine"`, `"square"`, `"sawtooth"`, `"triangle"`, `"organ"`, and `"noise"`. The organ waveform has two triangular lobes of different heights per cycle. Noise generates a fresh pseudorandom value per sample. Its sound is independent of the frequency setting.

Each voice has its own 32-command queue. Automatic voice selection and master volume use a separate 32-command queue. The mixer dispatches commands in submission order across all queues. Each voice plays its queued tones and WAVs in order, without a gap or fade between them.

| API | Behavior |
| --- | --- |
| `audio.play_tone(voice, hz, waveform, volume, duration)` | Queue an oscillator tone for the specified duration in seconds. The volume sets the voice's gain when the tone starts. |
| `audio.stop([voice])` | Cancel a voice's current and queued sounds and release its output. When omitted or `nil`, discard pending commands from every queue and stop all voices, even when queues are full. |
| `audio.set_frequency(voice, frequency)` | Change an active oscillator's frequency. For noise, this sets the frequency used when switching to a pitched waveform. Stopped voices and WAV playback are unaffected. |
| `audio.set_waveform(voice, waveform)` | Change an active oscillator's waveform while preserving its frequency, volume, and envelope. Stopped voices and WAV playback are unaffected. |
| `audio.set_volume(voice, volume)` | Set a voice's gain. |
| `audio.set_master_volume(volume)` | Set the overall output gain. |
| `audio.load(path)` | Load an 8-bit PCM WAV at 22050 Hz, mono or stereo. Return a sound object, or `nil, error` on failure. |
| `audio.play_wav(voice, sound)` | Play a loaded sound once for the duration of the WAV. A `nil` voice selects the first idle voice when the command is processed, or drops the sound if all voices are busy. |

Frequencies must be above 0 and below 11025 Hz. Volumes are linear gains from 0 to 1. Tone durations must be positive and fit within 4,294,967,295 frames at 22,050 Hz. The mixer rounds each duration to the nearest frame, with a minimum of one frame.

A silent voice fades in during its first sound. Once a voice runs out of sounds, it fades out after the final sound's duration. Consecutive tones keep the oscillator phase. Playback and setter calls return whether the command was queued. An automatically assigned WAV can still be dropped if all voices are busy when the mixer processes it.
