local Sound = require("sound")
local Playback = {}
Playback.__index = Playback

-- Cover one 30 Hz update plus a mixer block. Short steps may need several
-- individual tones, while a long step needs no successor until near its end.
local lookahead = 1 / 30 + 64 / 22050

function Playback.new()
    return setmetatable({queue = {}, last_queued = 0}, Playback)
end

function Playback:advance(dt)
    local q = self.queue
    while q[1] and dt >= q[1].remaining do
        dt = dt - q[1].remaining
        table.remove(q, 1)
    end
    if q[1] then q[1].remaining = q[1].remaining - dt end
end

local function successor(i, last, loop)
    if i < last then return i + 1 end
    if loop and last > 0 then return 1 end
end

function Playback:schedule(state)
    local q = self.queue
    local last = Sound.last_step(state.notes)
    -- Keep time through a temporarily empty loop while the user redraws it.
    if last > 0 then self.loop_end = last
    elseif state.loop then last = self.loop_end or 0 end
    local duration = Sound.lengths[state.length] / 1000
    -- Match the mixer's rounding so fractional sample counts don't drift.
    local seconds = math.floor(duration * 22050 + 0.5) / 22050
    local ahead = 0
    for _, entry in ipairs(q) do ahead = ahead + entry.remaining end

    while ahead < lookahead do
        local i = successor(self.last_queued, last, state.loop)
        if not i then break end
        local n = state.notes[i]
        local hz = 440 * 2 ^ ((n.pitch - 69) / 12)
        if not audio.play_tone(1, hz, Sound.waves[n.wave], n.volume / 100, duration) then
            if not q[1] then return nil, "Playback failed" end
            break
        end
        self.last_queued = i
        q[#q + 1] = {index = i, remaining = seconds}
        ahead = ahead + seconds
    end
    if q[1] then return q[1].index end
end

return Playback
