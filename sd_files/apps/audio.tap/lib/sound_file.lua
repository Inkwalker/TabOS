local Sound = require("sound")
local Song = require("song")
local File = {}

local function index_of(values, value)
    for i, item in ipairs(values) do
        if item == value then return i end
    end
end

local function integer(v, low, high)
    return math.type(v) == "integer" and v >= low and v <= high
end

-- Store milliseconds and waveform names so UI option order can change.
local function decode(data)
    if type(data) ~= "table" then return nil, "Invalid sound" end
    local length = index_of(Sound.lengths, data.step_ms)
    if data.version ~= 1 or not length or type(data.loop) ~= "boolean" or type(data.notes) ~= "table" then
        return nil, "Invalid or unsupported sound file"
    end
    for key in pairs(data.notes) do
        if not integer(key, 1, 32) then return nil, "Invalid sound step index" end
    end
    local steps = data.steps
    if steps ~= nil and not integer(steps, 1, 32) then return nil, "Invalid sound length" end
    local notes, first = {}
    for i = 1, 32 do
        local n = data.notes[i]
        local wave = type(n) == "table" and index_of(Sound.waves, n.waveform)
        if not wave or not integer(n.pitch, 12, 120) or not integer(n.volume, 0, 100) then
            return nil, "Invalid sound step " .. i
        end
        notes[i] = {pitch = n.pitch, volume = n.volume, wave = wave}
        if not first and i <= (steps or 32) and n.volume > 0 then first = i end
    end
    first = first or 1
    return {notes = notes, length = length, loop = data.loop,
        steps = steps or Sound.legacy_steps(notes), lane = 1, selected = first,
        base = math.min(108, notes[first].pitch // 12 * 12)}
end

local function encode(state)
    local data = {version = 1, step_ms = Sound.lengths[state.length], steps = state.steps, loop = state.loop, notes = {}}
    for i, n in ipairs(state.notes) do
        data.notes[i] = {pitch = n.pitch, volume = n.volume, waveform = Sound.waves[n.wave]}
    end
    return data
end

function File.copy(sound)
    return decode(encode(sound))
end

function File.read(path, is_song)
    local info, err = fs.stat(path)
    if not info or info.type ~= "file" then return nil, err or "Choose a file" end
    local data, failure = fs.read_table(path)
    if not data then return nil, failure end
    local result
    if is_song then
        if data.version ~= 1 or type(data.slots) ~= "table" then return nil, "Invalid song file" end
        result, err = Song.decode(data)
        if not result then return nil, err or "Invalid song arrangement" end
        for id, item in pairs(data.slots) do
            if not integer(id, 1, Song.slot_count) then return nil, "Invalid sound slot" end
            local sound, problem = decode(item)
            if not sound then return nil, "Slot " .. id .. " - " .. problem end
            sound.used = true
            result.slots[id] = sound
        end
    else
        result, err = decode(data)
        if not result then return nil, err end
        result.used = true
    end
    result.path, result.source = path, info
    return result
end

function File.write(path, expected, state)
    local actual, err, code = fs.stat(path)
    if not actual and code ~= 2 then return nil, err or "Cannot check destination" end
    if expected then
        if not actual or actual.type ~= "file" or actual.size ~= expected.size or actual.mtime ~= expected.mtime then
            return nil, "File changed on disk. Use Save As."
        end
    elseif actual then
        return nil, "File already exists. Use Save As."
    end
    if not state.slots then return fs.write_table(path, encode(state)) end
    local data = {version = 1, slots = {}, tracks = state.tracks, loop = state.loop}
    for id, sound in pairs(state.slots) do
        if sound.used then data.slots[id] = encode(sound) end
    end
    return fs.write_table(path, data)
end

return File
