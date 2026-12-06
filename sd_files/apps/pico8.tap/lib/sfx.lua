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

local function read_sound(row, id)
    if not is_note_row(row) then return end

    local frames = math.max(1, hex(row, 3, 4)) * frames_per_tick
    local loop_start, loop_end = hex(row, 5, 6), hex(row, 7, 8)
    local last = note_count
    -- A start marker on its own sets the length.
    if loop_end == 0 and loop_start > 0 then last = math.min(last, loop_start) end
    return {
        id = id, row = row, frames = frames, length = last,
        loop_start = loop_start, loop_end = loop_end,
        looping = loop_start < loop_end and loop_end <= note_count,
    }
end

local function read_notes(sound, instruments, offset, length, gain, pattern_frames)
    local row, frames = sound.row, sound.frames
    local duration = frames / sample_rate
    local loop_start, loop_end = sound.loop_start, sound.loop_end
    local looping = length == 0 and offset <= loop_start and sound.looping
    local last = sound.length
    if not pattern_frames then
        -- Standalone SFX trim trailing padding, while music keeps the written rests.
        local minimum = looping and loop_end or offset
        while last > minimum and hex(row, 7 + last * 5, 7 + last * 5) == 0 do
            last = last - 1
        end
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
        elseif pattern_frames then
            -- A full row has no room to split the note, so hold it through the pattern.
            note.duration = math.max(frames, pattern_frames - (loop_note - 1) * frames) / sample_rate
        end
    end
    return notes
end

local function read_patterns(rows, sounds)
    local patterns, loop_start = {}, 1
    for index, row in ipairs(rows) do
        local flags, channels = row:match("^(%x%x)%s+(%x+)$")
        flags = tonumber(flags, 16)
        if flags & 1 ~= 0 then loop_start = index end
        local pattern = {tracks = {}}
        local frames, fastest = nil, math.huge
        for voice = 1, channel_count do
            local id = hex(channels, voice * 2 - 1, voice * 2)
            local sound = sounds[id + 1]
            if sound then
                pattern.tracks[voice] = sound
                if not frames and not sound.looping then frames = sound.length * sound.frames end
                fastest = math.min(fastest, sound.frames)
            end
        end
        if fastest ~= math.huge then
            pattern.frames = frames or note_count * fastest
            if flags & 4 == 0 then pattern.next = flags & 2 ~= 0 and loop_start or index + 1 end
        end
        patterns[index] = pattern
    end
    return patterns
end

return function(rows, volume, music_rows)
    local instruments = custom_waveforms(rows)
    local sounds = {}
    for index, row in ipairs(rows) do sounds[index] = read_sound(row, index - 1) end
    local patterns = read_patterns(music_rows or {}, sounds)
    local playing, music_playing, pending = {}, {}, {}
    local pattern, remaining
    local reserved = 0

    local function stop(voice)
        if not audio.stop(voice) then return false end
        playing[voice], music_playing[voice], pending[voice] = nil, nil, nil
        return true
    end

    local function sync_music()
        -- Keep a voice pending if its stop or start command could not be queued.
        for voice = 1, channel_count do
            if pending[voice] and (not music_playing[voice] or audio.stop(voice)) then
                music_playing[voice] = nil
                local track = pattern and pattern.tracks[voice]
                if not track or (playing[voice] and not audio.idle(voice)) then
                    pending[voice] = nil
                else
                    local notes = read_notes(track, instruments, 0, 0, volume(), pattern.frames)
                    if audio.sfx(notes, voice) then
                        playing[voice], music_playing[voice], pending[voice] = nil, track.id, nil
                    end
                end
            end
        end
    end

    local function start_pattern(index)
        pattern = patterns[index]
        if pattern and pattern.frames then
            remaining = pattern.frames / sample_rate
        else
            pattern, reserved = nil, 0
        end
        for voice = 1, channel_count do pending[voice] = true end
        sync_music()
    end

    local function music(id, _fade_ms, mask)
        id = math.tointeger(id)
        if not id or id < -1 or id > 63 then return end
        reserved = (math.tointeger(mask or 0) or 0) & 0xf
        start_pattern(id + 1)
    end

    local function update(dt)
        if pattern then
            remaining = remaining - dt
            if remaining <= 0 then
                start_pattern(pattern.next)
                return
            end
        end
        if next(pending) then sync_music() end
    end

    local function sfx(id, channel, offset, length)
        id = math.tointeger(id)
        channel = math.tointeger(channel or -1)
        if not id or not channel or channel < -2 or channel >= channel_count then return end

        if id == -1 then
            if channel < 0 then
                if audio.stop() then playing, music_playing, pending = {}, {}, {} end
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
                if playing[voice] == id or music_playing[voice] == id then stop(voice) end
            end
            return
        end

        offset, length = math.tointeger(offset or 0), math.tointeger(length or 0)
        if not offset or offset < 0 or offset >= note_count or not length or length < 0 then return end
        local sound = sounds[id + 1]
        if not sound then return end
        local notes = read_notes(sound, instruments, offset, length, volume())
        if #notes == 0 then return end

        local voice = channel + 1
        if channel == -1 then
            for candidate = 1, channel_count do
                if reserved & (1 << (candidate - 1)) == 0 then
                    local idle = audio.idle(candidate)
                    if playing[candidate] == id and not idle then
                        voice = candidate
                        break
                    end
                    if voice == 0 and idle then voice = candidate end
                end
            end
            if voice == 0 then return end
        end
        if music_playing[voice] and not stop(voice) then return end
        if audio.sfx(notes, voice) then
            playing[voice], pending[voice] = id, nil
            return voice - 1
        end
    end

    return sfx, music, update
end
