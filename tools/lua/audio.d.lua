---@meta

---@alias audio.Waveform
---| "sine"
---| "square"
---| "sawtooth"
---| "triangle"
---| "organ"
---| "noise"
---| "phaser"

---An opaque loaded WAV sound. Memory is released by garbage collection.
---@class audio.Sound

---@class audio.SfxNote
---@field hz number Frequency in Hz, strictly above 0 and below 11025.
---@field waveform audio.Waveform
---@field volume number Linear oscillator gain (0–1), multiplied by the voice gain.
---@field duration number Positive duration in seconds.
---@field loop_offset? integer Relative jump after this note finishes. Zero or nil advances to the next note.

---TabOS audio: six voices (1–6), each playing an oscillator or WAV sound.
---Playback and setter calls return whether the command was queued.
audio = {}

---Queue an oscillator tone for a fixed duration. Noise generates a fresh pseudorandom sample on each frame.
---A silent voice fades in within the duration.
---@param voice integer Voice number (1–6).
---@param hz number Frequency in Hz, strictly above 0 and below 11025. Noise has no audible pitch.
---@param waveform audio.Waveform
---@param volume number Linear oscillator gain (0–1), multiplied by the voice gain.
---@param duration number Positive duration in seconds.
---@return boolean queued
function audio.play_tone(voice, hz, waveform, volume, duration) end

---Queue a sequence of 1–32 notes as one request. Nonzero offsets must point to a note in the effect.
---With a voice, replace its waiting sounds and let its current note or WAV finish.
---With no voice, the mixer picks the first idle voice or drops the effect if all voices are busy.
---@param sound audio.SfxNote[] Consecutive notes starting at index 1. Copied on submission.
---@param voice? integer Voice number (1–6), or nil for automatic selection.
---@return boolean queued
---@return string? error Validation or queue error when queued is false.
function audio.sfx(sound, voice) end

---Cancel current and queued playback, or disable jumps and let playback finish.
---@param voice? integer Voice number (1–6), or nil for all voices.
---@param finish_playback? boolean True disables jumps in active and queued effects and lets playback finish. Defaults to false.
---@return boolean queued
function audio.stop(voice, finish_playback) end

---Check whether a voice has finished playback and release and has no queued sounds.
---@param voice? integer Voice number (1–6), or nil to check whether any voice is idle.
---@return boolean idle False when audio is unavailable.
function audio.idle(voice) end

---Check the 3.5 mm headphone jack, even when playback is idle.
---@return boolean? connected True if plugged in, false if unplugged, nil if unavailable.
function audio.headphones() end

---Read the one-based index of the current sound-effect note, including jumps.
---@param voice integer Voice number (1–6).
---@return integer position 1 during a standalone tone, or 0 when no synthesized note is playing.
function audio.position(voice) end

---Change an active oscillator's frequency. Noise uses this setting when switched to a pitched waveform.
---@param voice integer Voice number (1–6).
---@param frequency number Frequency in Hz, strictly above 0 and below 11025.
---@return boolean queued
function audio.set_frequency(voice, frequency) end

---Change an active oscillator's waveform, preserving frequency, volume, and envelope.
---Stopped voices and WAV playback are unaffected.
---@param voice integer Voice number (1–6).
---@param waveform audio.Waveform
---@return boolean queued
function audio.set_waveform(voice, waveform) end

---Set the gain applied to a voice's current and future notes and WAVs.
---This gain persists across sounds and stops.
---@param voice integer Voice number (1–6).
---@param volume number Linear gain (0–1).
---@return boolean queued
function audio.set_volume(voice, volume) end

---Set the master gain. The SD shell multiplies it by the system gain.
---@param volume number Linear gain (0–1).
---@return boolean queued
function audio.set_master_volume(volume) end

---Load an 8-bit PCM WAV at 22050 Hz, mono or stereo.
---@param path string WAV filesystem path.
---@return audio.Sound? sound Loaded sound, or nil on failure.
---@return string? error Error message on failure.
function audio.load(path) end

---Queue a loaded sound for the duration of the WAV. A nil voice selects the first idle voice when processed.
---If all voices are busy, automatic selection drops the sound even if it was queued.
---@param voice integer|nil Voice number (1–6), or nil for automatic selection.
---@param sound audio.Sound
---@return boolean queued
function audio.play_wav(voice, sound) end
