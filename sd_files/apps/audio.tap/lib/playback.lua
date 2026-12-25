local Sound = require("sound")
local Playback = {}
Playback.__index = Playback

-- Cover one 30 Hz update plus a mixer block. Short steps may need several
-- individual tones, while a long step needs no successor until near its end.
Playback.lookahead = 1 / 30 + 64 / 22050

function Playback.new()
    return setmetatable({queue = {}, last_queued = 0, ahead = 0}, Playback)
end

function Playback:advance(dt)
    local q = self.queue
    self.ahead = math.max(0, self.ahead - dt)
    while q[1] and dt >= q[1].remaining do
        dt = dt - q[1].remaining
        table.remove(q, 1)
    end
    if q[1] then q[1].remaining = q[1].remaining - dt end
end

function Playback:enqueue(voice, index, note, duration, mute)
    local hz = 440 * 2 ^ ((note.pitch - 69) / 12)
    if not audio.play_tone(voice, hz, Sound.waves[note.wave], mute and 0 or note.volume / 100, duration) then
        return false
    end
    -- Match the mixer's rounding so fractional sample counts don't drift.
    local seconds = math.floor(duration * 22050 + 0.5) / 22050
    self.queue[#self.queue + 1] = {index = index, remaining = seconds}
    self.ahead = self.ahead + seconds
    return true
end

local function successor(i, last, loop)
    if i < last then return i + 1 end
    if loop and last > 0 then return 1 end
end

function Playback:schedule(state)
    local q = self.queue
    local duration = Sound.lengths[state.length] / 1000
    while self.ahead < Playback.lookahead do
        local i = successor(self.last_queued, state.steps, state.loop)
        if not i then break end
        if not self:enqueue(1, i, state.notes[i], duration) then
            if not q[1] then return nil, "Play failed" end
            break
        end
        self.last_queued = i
    end
    if q[1] then return q[1].index end
end

return Playback
