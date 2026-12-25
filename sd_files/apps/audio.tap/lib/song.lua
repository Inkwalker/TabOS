local Sound = require("sound")
local Playback = require("playback")
local Song = {voices = 6, columns = 32, slot_count = 32}

function Song.new()
    local tracks = {}
    for v = 1, Song.voices do tracks[v] = {} end
    return {slots = {}, active = 1, tracks = tracks, loop = false, row = 1, column = 1, muted = {}}
end

local function index(n, max)
    return math.type(n) == "integer" and n >= 1 and n <= max
end

function Song.decode(data)
    if type(data.tracks) ~= "table" or type(data.loop) ~= "boolean" then return end
    local song = Song.new()
    song.loop = data.loop
    for v, track in pairs(data.tracks) do
        if not index(v, Song.voices) or type(track) ~= "table" then return end
        for column, id in pairs(track) do
            if not index(column, Song.columns) then
                return nil, "Track " .. v .. " has a position outside 1-" .. Song.columns
            end
            if not index(id, Song.slot_count) then return end
            song.tracks[v][column] = id
        end
    end
    return song
end

function Song.duration(song, v)
    local ms = 0
    for _, id in pairs(song.tracks[v]) do
        local sound = song.slots[id]
        if sound and sound.used then ms = ms + sound.steps * Sound.lengths[sound.length] end
    end
    return ms
end

local Player = {}
Player.__index = Player

function Song.player()
    local self = setmetatable({voices = {}, cursors = {}}, Player)
    for v = 1, Song.voices do
        local voice = Playback.new()
        voice.column, voice.step = 1, 1
        self.voices[v] = voice
    end
    return self
end

function Player:advance(dt)
    for _, voice in ipairs(self.voices) do voice:advance(dt) end
end

local rest = {pitch = 60, wave = 1, volume = 0}
function Player:schedule(song)
    -- Fill each voice independently. Only the end of a complete pass is shared.
    local restarting = false
    while true do
        local longest, added = 0, false
        for v, voice in ipairs(self.voices) do
            while voice.ahead < Playback.lookahead and voice.column <= Song.columns do
                local sound = song.slots[song.tracks[v][voice.column]]
                if sound and sound.used and voice.step <= sound.steps then
                    if not voice:enqueue(v, voice.column, sound.notes[voice.step],
                            Sound.lengths[sound.length] / 1000, song.muted[v]) then
                        return nil, "Play failed"
                    end
                    voice.step = voice.step + 1
                    added = true
                else
                    voice.column, voice.step = voice.column + 1, 1
                end
            end
            longest = math.max(longest, voice.ahead)
        end
        if not song.loop or longest == 0 then break end
        -- Pad finished tracks only as far as the longest already queued voice.
        -- Even very short loops may need multiple passes in one update.
        for v, voice in ipairs(self.voices) do
            local gap = longest - voice.ahead
            if voice.ahead < Playback.lookahead and gap > 0.5 / 22050 then
                if not voice:enqueue(v, nil, rest, gap, true) then return nil, "Play failed" end
            end
        end
        if longest >= Playback.lookahead then break end
        if not added and restarting then break end
        for _, voice in ipairs(self.voices) do voice.column, voice.step = 1, 1 end
        restarting = true
    end
    local running, changed = false, false
    for v, voice in ipairs(self.voices) do
        local head = voice.queue[1]
        local column = head and head.index
        if head then running = true end
        if self.cursors[v] ~= column then changed = true end
        self.cursors[v] = column
    end
    return running, nil, changed
end

return Song
