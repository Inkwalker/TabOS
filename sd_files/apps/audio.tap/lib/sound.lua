local Sound = {}

Sound.waves = {"sine", "square", "sawtooth", "triangle", "organ", "noise", "phaser"}
Sound.lengths = {5, 10, 15, 20, 25, 30, 40, 50, 60, 80, 100, 125, 150, 200, 250, 375, 500, 750, 1000}
local names = {"C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"}

function Sound.pitch_class(pitch)
    return names[pitch % 12 + 1]
end

function Sound.name(pitch)
    return Sound.pitch_class(pitch) .. (pitch // 12 - 1)
end

function Sound.new()
    local notes = {}
    for i = 1, 32 do
        notes[i] = {pitch = 60, volume = 0, wave = 4}
    end
    return notes
end

-- Older files and sessions stopped at the last audible note.
function Sound.legacy_steps(notes)
    local last = #notes
    while last > 0 and notes[last].volume == 0 do last = last - 1 end
    return last > 0 and last or #notes
end

return Sound
