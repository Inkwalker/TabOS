---@meta

---@alias audio.Waveform
---| "sine"
---| "square"
---| "sawtooth"
---| "triangle"
---| "noise"

---An opaque loaded WAV sound. Memory is released by garbage collection.
---@class audio.Sound

---TabOS audio: six voices (1–6), each playing an oscillator or WAV sound.
---Playback and setter calls return whether the command was queued.
audio = {}

---Queue an oscillator tone for a fixed duration. Noise generates a fresh pseudorandom sample on each frame.
---A silent voice fades in within the duration.
---@param voice integer Voice number (1–6).
---@param hz number Frequency in Hz, strictly above 0 and below 11025. Noise has no audible pitch.
---@param waveform audio.Waveform
---@param volume number Linear voice gain (0–1).
---@param duration number Positive duration in seconds.
---@return boolean queued
function audio.play_tone(voice, hz, waveform, volume, duration) end

---Cancel current and queued playback for a voice, or all voices when omitted or nil.
---@param voice? integer Voice number (1–6); nil stops all voices.
---@return boolean queued
function audio.stop(voice) end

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

---Set a voice's gain.
---@param voice integer Voice number (1–6).
---@param volume number Linear gain (0–1).
---@return boolean queued
function audio.set_volume(voice, volume) end

---Set the overall output gain.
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
