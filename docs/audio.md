# audio

Audio uses six voices numbered 1–6. Each voice plays an oscillator or a loaded WAV sound. Available waveforms are `"sine"`, `"square"`, `"sawtooth"`, `"triangle"`, `"organ"`, `"noise"`, and `"phaser"`. The organ waveform has two triangular lobes of different heights per cycle. Noise generates a fresh pseudorandom value per sample. Its sound is independent of the frequency setting. Phaser averages two sine oscillators, with the second tuned about 0.78% lower.

Each voice has its own 32-command queue. Sound effects, automatic voice selection, and master volume use a shared 32-command queue. The mixer dispatches commands in submission order across all queues. Each voice plays its queued tones and WAVs in order, without a gap or fade between them.

| API | Behavior |
| --- | --- |
| `audio.play_tone(voice, hz, waveform, volume, duration)` | Queue an oscillator tone for the specified duration in seconds. The tone's `volume` sets its oscillator amplitude. |
| `audio.sfx(sound [, voice])` | Queue a synthesized sound effect. Pass a voice number from 1 to 6 to replace that voice's waiting sounds. When omitted or `nil`, the mixer picks the first idle voice or drops the effect if all voices are busy. |
| `audio.stop([voice [, finish_playback]])` | Cancel current and queued sounds by default. Pass `true` for `finish_playback` to disable jumps in current and queued effects and let playback finish. A missing or `nil` voice applies to all voices. The default stop-all clears pending playback even when queues are full and preserves the latest master gain. |
| `audio.idle([voice])` | Return whether a voice is idle. When omitted or `nil`, return whether any voice is idle. |
| `audio.position(voice)` | Return the one-based index of the current sound-effect note, `1` during a standalone tone, or `0` during WAV playback, after the last note, or when audio is unavailable. |
| `audio.set_frequency(voice, frequency)` | Change an active oscillator's frequency. For noise, this sets the frequency used when switching to a pitched waveform. Stopped voices and WAV playback are unaffected. |
| `audio.set_waveform(voice, waveform)` | Change an active oscillator's waveform while preserving its frequency, volume, and envelope. Stopped voices and WAV playback are unaffected. |
| `audio.set_volume(voice, volume)` | Set the gain applied to a voice's current and future playback. |
| `audio.set_master_volume(volume)` | Set the overall output gain. |
| `audio.load(path)` | Load an 8-bit PCM WAV at 22050 Hz, mono or stereo. Return a sound object, or `nil, error` on failure. |
| `audio.play_wav(voice, sound)` | Play a loaded sound once for the duration of the WAV. A `nil` voice selects the first idle voice when the command is processed, or drops the sound if all voices are busy. |

Frequencies must be above 0 and below 11025 Hz. Volumes are linear gains from 0 to 1. Tone durations must be positive and fit within 4,294,967,295 frames at 22,050 Hz. The mixer rounds each duration to the nearest frame, with a minimum of one frame.

Each voice starts with gain `1`. A synthesized note's oscillator amplitude is multiplied by the voice gain. A WAV's original samples are also scaled by the voice gain. For example, a note with volume `0.6` on a voice set to `0.5` plays at `0.3` before the envelope and master gain. Voice gain persists across notes, WAVs, and stops.

A voice is idle when it has no current or queued playback and its release has finished. Automatically assigned sounds affect the result once the mixer assigns them a voice. `audio.idle` returns `false` when audio is unavailable.

The SD shell reads its initial `master_volume` from `/sd/sys/config.ltab`. Open the **System Menu** with **Ctrl+Esc** and use **−** and **+**, or the left and right arrow keys, to adjust it in five-percentage-point steps. Adjustments apply immediately and last until reboot. The mixer multiplies the system volume by the app's gain while the app is active.

The mixer updates `audio.position` once per audio block. The index follows sound-effect jumps and returns to `0` during the release after the final note.

A silent voice fades in during its first sound. Once a voice runs out of sounds, it fades out after the final sound's duration. Consecutive tones keep the oscillator phase. Playback and setter calls return whether the command was queued. An automatically assigned WAV can still be dropped if all voices are busy when the mixer processes it.

`audio.sfx` takes an array of 1–32 notes. Each note has `hz`, `waveform`, `volume`, and `duration` fields with the same ranges and units as `audio.play_tone`. The optional integer `loop_offset` defaults to zero, which advances to the next note. After a note with a nonzero offset finishes, playback jumps to that note's index plus the offset. The destination must be within the effect. For example, `loop_offset = -1` on note 2 jumps back to note 1 every time note 2 finishes.

```lua
local pickup = {
    { hz = 660, waveform = "triangle", volume = 0.24, duration = 0.04 },
    { hz = 880, waveform = "triangle", volume = 0.20, duration = 0.06 },
}

audio.sfx(pickup)     -- Pick an idle voice.
audio.sfx(pickup, 3)  -- Replace sounds waiting on voice 3.
```

The call copies the entire array and returns `true` when the request is queued. On a specified voice, it discards waiting tones, WAVs, and later notes in an earlier effect. The note or WAV already playing finishes before the new effect starts. A malformed array, invalid voice, or unavailable queue returns `false, error` and leaves playback as it was. `audio.stop(voice)` cancels the effect along with the rest of that voice's playback.

`audio.stop(voice, true)` lets the current note finish, then plays the remaining notes in array order from the following note. Queued sounds also play through. New effects submitted afterward use their own offsets normally. Use `audio.stop(nil, true)` to disable jumps on all voices.
