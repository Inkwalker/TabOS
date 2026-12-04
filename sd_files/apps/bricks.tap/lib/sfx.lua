local sfx = {}
local tones = {
    wall = {voice = 1, frequency = 330, duration = 0.045, volume = 0.22},
    paddle = {voice = 2, frequency = 440, duration = 0.065, volume = 0.28},
    brick = {voice = 3, frequency = 660, duration = 0.055, volume = 0.24},
}
function sfx.play(kind)
    local tone = assert(tones[kind], "unknown collision sound")
    audio.play_tone(tone.voice, tone.frequency, "triangle", tone.volume, tone.duration)
end

function sfx.stop()
    for _, tone in pairs(tones) do
        audio.stop(tone.voice)
    end
end

return sfx
