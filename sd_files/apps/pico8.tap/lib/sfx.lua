local channel_count = 4
local note_count = 32
local sample_rate = 22050
local frames_per_tick = 183
local waveforms = {
    [0] = "triangle", "sawtooth", "sawtooth", "square",
    "square", "organ", "noise", "phaser",
}

local function hex(row, first, last)
    return tonumber(row:sub(first, last), 16)
end

local function is_note_row(row)
    return row and #row == 8 + note_count * 5 and row:match("^%x+$")
        and (hex(row, 1, 2) & 0x80) == 0
end

local function custom_waveforms(rows)
    local instruments = {}
    for instrument = 8, 15 do
        local row = rows[instrument - 7]
        instruments[instrument] = "triangle"
        if is_note_row(row) then
            -- Borrow the waveform of the first audible built-in note in the instrument.
            for position = 9, #row, 5 do
                local waveform = waveforms[hex(row, position + 2, position + 2)]
                if waveform and hex(row, position + 3, position + 3) > 0 then
                    instruments[instrument] = waveform
                    break
                end
            end
        end
    end
    return instruments
end

local function read_notes(row, instruments, offset, length, gain)
    if not is_note_row(row) then return end

    local frames = math.max(1, hex(row, 3, 4)) * frames_per_tick
    local duration = frames / sample_rate
    local loop_start, loop_end = hex(row, 5, 6), hex(row, 7, 8)
    local looping = length == 0 and offset <= loop_start and loop_start < loop_end and loop_end <= note_count
    local last = note_count
    -- A start marker on its own sets the length.
    if loop_end == 0 and loop_start > 0 then last = math.min(last, loop_start) end
    -- Preserve rests through the end of the loop, then trim trailing padding.
    local minimum = looping and loop_end or offset
    while last > minimum and hex(row, 7 + last * 5, 7 + last * 5) == 0 do
        last = last - 1
    end
    if length > 0 then last = math.min(last, offset + math.min(length, note_count)) end

    local notes = {}
    for index = offset, last - 1 do
        local position = 9 + index * 5
        local pitch = hex(row, position, position + 1) & 63
        local instrument = hex(row, position + 2, position + 2)
        notes[#notes + 1] = {
            hz = 440 * 2 ^ ((pitch - 33) / 12),
            waveform = waveforms[instrument] or instruments[instrument],
            volume = (hex(row, position + 3, position + 3) & 7) / 7 * gain,
            duration = duration,
        }
    end
    if looping then
        local loop_note = loop_end - offset
        local note = notes[loop_note]
        if loop_end - loop_start > 1 then
            note.loop_offset = loop_start - loop_end + 1
        elseif #notes < note_count then
            -- Split a one-note loop into two tones so the second can jump back.
            local first_frames = frames // 2
            note.duration = first_frames / sample_rate
            table.insert(notes, loop_note + 1, {
                hz = note.hz, waveform = note.waveform, volume = note.volume,
                duration = (frames - first_frames) / sample_rate, loop_offset = -1,
            })
        end
    end
    return notes
end

return function(rows, volume)
    local instruments = custom_waveforms(rows)
    local playing = {}

    local function stop(voice)
        if audio.stop(voice) then playing[voice] = nil end
    end

    return function(id, channel, offset, length)
        id = math.tointeger(id)
        channel = math.tointeger(channel or -1)
        if not id or not channel or channel < -2 or channel >= channel_count then return end

        if id == -1 then
            if channel < 0 then
                if audio.stop() then playing = {} end
            else
                stop(channel + 1)
            end
            return
        end
        if id == -2 then
            local voice = channel >= 0 and channel + 1 or nil
            audio.stop(voice, true)
            return
        end
        if id < 0 or id > 63 then return end
        if channel == -2 then
            for voice = 1, channel_count do
                if playing[voice] == id then stop(voice) end
            end
            return
        end

        offset, length = math.tointeger(offset or 0), math.tointeger(length or 0)
        if not offset or offset < 0 or offset >= note_count or not length or length < 0 then return end
        local notes = read_notes(rows[id + 1], instruments, offset, length, volume())
        if not notes or #notes == 0 then return end

        local voice = channel + 1
        if channel == -1 then
            for candidate = 1, channel_count do
                local idle = audio.idle(candidate)
                if playing[candidate] == id and not idle then
                    voice = candidate
                    break
                end
                if voice == 0 and idle then voice = candidate end
            end
            if voice == 0 then return end
        end
        if audio.sfx(notes, voice) then
            playing[voice] = id
            return voice - 1
        end
    end
end
