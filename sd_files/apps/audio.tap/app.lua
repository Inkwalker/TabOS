local launch_path = ...
local Sound = require("sound")
local Playback = require("playback")
local Song = require("song")
local File = require("sound_file")
local bg, panel, button = gfx.rgb(9,15,24), gfx.rgb(18,28,42), gfx.rgb(42,65,88)
local text, muted, blue = gfx.rgb(235,242,250), gfx.rgb(160,178,200), gfx.rgb(108,205,255)
local mint, gold, focus = gfx.rgb(118,227,188), gfx.rgb(255,203,115), gfx.rgb(36,59,80)
-- Seven-pixel waveform previews, in Sound.waves order.
local wave_shapes = {
    {3, 1, 0, 3, 6, 5, 3}, {0, 0, 0, 6, 6, 6, 0}, {6, 5, 4, 3, 2, 1, 0},
    {3, 1, 1, 3, 5, 5, 3}, {6, 3, 0, 3, 6, 3, 6}, {2, 6, 1, 4, 0, 5, 3}, {3, 0, 3, 6, 3, 1, 3},
}
local lanes = {
    {label = "Vol", key = "volume", min = 0, max = 100, step = 5},
    {label = "Wave", key = "wave", min = 1, max = #Sound.waves, step = 1},
}
local cell, steps = 8, 32
local grid_width = cell * steps
local left, grid_y, bottom = 300 - grid_width, 20, 153
local lane_y = grid_y + 13 * cell
local scales = {
    {"Off"}, {"Major", 0, 2, 4, 5, 7, 9, 11}, {"Natural minor", 0, 2, 3, 5, 7, 8, 10},
    {"Major pent.", 0, 2, 4, 7, 9}, {"Minor pent.", 0, 3, 5, 7, 10}, {"Blues", 0, 3, 5, 6, 7, 10},
}
local scale_bg, scale_focus = gfx.rgb(23, 65, 69), gfx.rgb(40, 95, 98)
local root, scale, scale_rows = 0, 1, {}

-- Each visible octave starts and ends on C.
local function set_scale(key, index)
    root, scale, scale_rows = key, index, {}
    local intervals = scales[index]
    for i = 2, #intervals do
        local pitch = (key + intervals[i]) % 12
        scale_rows[#scale_rows + 1] = grid_y + (12 - pitch) * cell
        if pitch == 0 then scale_rows[#scale_rows + 1] = grid_y end
    end
end

local project, state, drag, notice, selecting
local draw, modal
local playing, position, song_player

local function clamp(v, lo, hi)
    return math.max(lo, math.min(hi, v))
end

local function boundary(j)
    return left + j * cell
end

local function stop()
    if song_player then
        for v = 1, Song.voices do audio.stop(v) end
        song_player = nil
    elseif playing then audio.stop(1) end
    playing, position = nil, nil
end

local function filename(path)
    return path and path:match("[^/]+$") or "Untitled.sfx"
end

local function message(title, detail, accept, callback)
    modal = {title = title, detail = detail or "", accept = accept, callback = callback}
end

local function new_sound()
    return {notes = Sound.new(), steps = steps, base = 60, selected = 1, lane = 1, loop = false, length = 7, dirty = false}
end

local function select_slot(id)
    if not song_player then stop() end
    project.active = id
    state = project.slots[id] or new_sound()
    project.slots[id] = state
    modal, notice, selecting = nil, nil, false
end

local function changed()
    state.used, state.dirty, project.dirty = true, true, true
end

local function replace_song(next_song)
    local function replace()
        project = next_song
        project.song_view = true
        select_slot(project.active)
    end
    if project.dirty then
        message("Discard unsaved song?", "The arrangement and all sounds will be replaced.", "Discard", replace)
    else
        replace()
    end
end

local function replace_sound(next_state, status)
    local function replace()
        if state.used or next_state.used then project.dirty = true end
        project.slots[project.active] = next_state
        select_slot(project.active)
        notice = status
    end
    if state.dirty then
        message("Discard unsaved edits?", filename(state.path), "Discard", replace)
    else
        replace()
    end
end

local function open_file(path, is_song)
    local loaded, err = File.read(path, is_song)
    if not loaded then message("Open failed", err) return end
    if is_song then
        replace_song(loaded)
    else
        project.song_view = false
        replace_sound(loaded, "Opened")
    end
end

local function write_file(path, expected, target)
    local ok, err = File.write(path, expected, target)
    if not ok then message("Save failed", err) return end
    target.path, target.source, target.dirty = path, fs.stat(path), false
    if target == project then
        for _, sound in pairs(project.slots) do sound.dirty = false end
    end
    notice = "Saved"
    if err then message("Saved with warning", err) end
end

local function save_as(path, target, extension)
    if path:lower():sub(-#extension) ~= extension then path = path .. extension end
    local existing, err, code = fs.stat(path)
    if existing and existing.type == "file" then
        message("Replace existing file?", filename(path), "Replace", function() write_file(path, existing, target) end)
    elseif existing or code ~= 2 then
        message("Save failed", err or "Choose a file destination")
    else
        write_file(path, nil, target)
    end
end

local function file_action(command)
    stop()
    modal, notice = nil, nil
    local is_song = project.song_view
    if command == "New" then
        if is_song then replace_song(Song.new()) else replace_sound(new_sound()) end
        return
    end
    local target = is_song and project or state
    local extension = is_song and ".song" or ".sfx"
    local path = target.path
    local writable = path and path:sub(1, 4) == "/sd/"
    if command == "Save" and writable and target.source and path:lower():sub(-#extension) == extension then
        write_file(path, target.source, target)
        return
    end
    if not os.file_dialog then message("File picker unavailable") return end
    local opening = command == "Open"
    local options = {mode = opening and "open" or "save", directory = "/sd"}
    if path and (opening or writable) then options.directory = path:match("^(.+)/[^/]+$") end
    if not opening then options.root, options.name = "/sd", path and filename(path) or "Untitled" .. extension end
    local queued, err = os.file_dialog(options, function(file, failure)
        drag = nil
        if failure then message("File picker failed", failure)
        elseif file then
            if opening then open_file(file, is_song) else save_as(file, target, extension) end
        end
        draw()
    end)
    if not queued then message("File picker failed", err) end
end

local function set_steps(count)
    count = clamp(count, 1, steps)
    if count ~= state.steps then changed() end
    state.steps, notice = count, nil
end

local function action(key)
    notice = nil
    if key == "Sound" or key == "Song" then
        if playing and key == "Song" then stop() end
        project.song_view = key == "Song"
    elseif key == "slots" then
        modal = {slots = true, cursor = project.active}
    elseif key == "play" then
        if playing or song_player then stop() return end
        if project.song_view then
            song_player = Song.player()
            notice = "Empty song"
            return
        end
        for i = 1, state.steps do
            if state.notes[i].volume > 0 then playing = Playback.new() return end
        end
        notice = "Draw a pitch"
    elseif key == "loop" then
        if project.song_view then
            project.loop, project.dirty = not project.loop, true
            return
        end
        changed()
        state.loop = not state.loop
    elseif key == "select" then
        selecting = not selecting
    elseif key == "scale" then
        modal = {scale = scale, root = root}
    elseif key == "erase" then
        if state.notes[state.selected].volume ~= 0 then changed() end
        state.notes[state.selected].volume = 0
    elseif key == "-" or key == "+" then
        state.base = clamp(state.base + (key == "+" and 12 or -12), 12, 108)
    elseif key == "shorter" or key == "longer" then
        local length = clamp(state.length + (key == "longer" and 1 or -1), 1, #Sound.lengths)
        if length ~= state.length then changed() end
        state.length = length
    else
        state.lane = key
    end
end

local function edit(i, key, value)
    notice = nil
    state.selected = i
    local note = state.notes[i]
    if note[key] ~= value or (key == "pitch" and note.volume == 0) then changed() end
    note[key] = value
    if key == "pitch" and note.volume == 0 then note.volume = 50 end
end

local function page_start()
    return (project.column - 1) // 8 * 8
end

local function place(row, column, id)
    local song = project
    song.row, song.column = row, column
    if song.tracks[row][column] ~= id then
        song.tracks[row][column] = id
        song.dirty = true
    end
    notice = nil
end

local function song_key(pressed)
    notice = nil
    local song = project
    local row, column = song.row, song.column
    if pressed("left") or pressed("right") then
        local delta = pressed("left") and -1 or 1
        if input.key("ctrl") then select_slot(clamp(project.active + delta, 1, Song.slot_count))
        else song.column = clamp(column + delta, 1, Song.columns) end
    elseif pressed("up") or pressed("down") then
        song.row = clamp(row + (pressed("up") and -1 or 1), 1, Song.voices)
    elseif pressed("enter") then place(row, column, project.active)
    elseif pressed("delete") or pressed("backspace") then place(row, column, nil)
    elseif pressed("l", false) then action("loop")
    elseif pressed("m", false) then song.muted[row] = not song.muted[row]
    else return false end
    return true
end

local function keyboard()
    local pressed = input.keyp
    if input.key("ctrl") and pressed("n", false) then file_action("New")
    elseif input.key("ctrl") and pressed("o", false) then file_action("Open")
    elseif input.key("ctrl") and pressed("s", false) then file_action(input.key("alt") and "Save As" or "Save")
    elseif pressed("b", false) then action("slots")
    elseif pressed("space", false) then action("play")
    elseif pressed("t", false) then action(project.song_view and "Sound" or "Song")
    elseif project.song_view then return song_key(pressed)
    elseif pressed("l", false) then set_steps(state.selected)
    elseif pressed("s", false) then action("scale")
    elseif pressed("tab", false) then action(state.lane % #lanes + 1)
    elseif pressed("delete") or pressed("backspace") then action("erase")
    elseif pressed("left") or pressed("right") then
        state.selected = clamp(state.selected + (pressed("left") and -1 or 1), 1, 32)
    elseif pressed("up") or pressed("down") then
        if input.key("shift") then return false end
        local delta = pressed("up") and 1 or -1
        local i, lane = state.selected, lanes[state.lane]
        local n = state.notes[i]
        if input.key("ctrl") then
            edit(i, lane.key, clamp(n[lane.key] + delta * lane.step, lane.min, lane.max))
        else
            local pitch = clamp(n.pitch + delta, 12, 120)
            edit(i, "pitch", pitch)
            if pitch < state.base or pitch > state.base + 12 then
                state.base = math.min(108, pitch // 12 * 12)
            end
        end
    else
        return false
    end
    return true
end

local controls = {
    {38, 34, "Sound"}, {74, 30, "Song"}, {106, 28, "play"}, {136, 28, "loop"},
    {166, 16, "-"}, {200, 16, "+"}, {218, 22, "select"}, {242, 22, "erase"}, {266, 34, "scale"},
}
local song_controls = {
    controls[1], controls[2], controls[3], controls[4],
    {166, 40, "Erase"}, {208, 38, "slots"}, {248, 25, "<"}, {275, 25, ">"},
}

local function song_touch(t)
    local song = project
    notice = nil
    if t.x < 0 or t.x >= 300 or t.y >= 180 then return end
    if t.y >= 140 then
        song.erase = false
        select_slot(1 + t.x * 16 // 300 + (t.y - 140) // 20 * 16)
    elseif t.y >= 32 then
        local row = 1 + (t.y - 32) // 18
        if t.x < 22 then
            song.muted[row] = not song.muted[row]
        elseif t.x < 246 then
            drag.key, drag.row = "arrange", row
            if not song.erase then drag.id_to_place = project.active end
        end
    end
end

local function begin_touch(t)
    drag = {id = t.id}
    if t.y < 20 then
        if t.x < 36 then
            stop()
            local target = project.song_view and project or state
            local name = project.song_view and not target.path and "Untitled.song" or filename(target.path)
            modal = {menu = true,
                title = project.song_view and "Song" or string.format("Sound %02d", project.active),
                detail = name .. (target.dirty and " *" or "")}
        end
        for _, c in ipairs(project.song_view and song_controls or controls) do
            if t.x >= c[1] and t.x < c[1] + c[2] then
                local key, song = c[3], project
                if key == "Erase" then song.erase = not song.erase
                elseif key == "<" or key == ">" then
                    notice = nil
                    song.column = clamp(song.column + (key == "<" and -8 or 8), 1, Song.columns)
                else action(key) end
                break
            end
        end
    elseif project.song_view then song_touch(t)
    elseif t.y >= bottom then
        if t.x < 64 then action(t.x // 32 + 1)
        elseif t.x < 84 then action("shorter")
        elseif t.x >= 122 and t.x < 142 then action("longer")
        elseif t.x >= 142 and t.x < 162 then set_steps(state.steps - 1)
        elseif t.x >= 200 and t.x < 220 then set_steps(state.steps + 1) end
    elseif t.x < left and t.y >= lane_y then action("slots")
    elseif t.x >= left then
        if selecting then drag.key = "select"
        elseif t.y < lane_y then drag.key = "pitch"
        else
            drag.lane = lanes[state.lane]
            drag.key = drag.lane.key
        end
    end
end

local function touch(t)
    if not t then drag = nil return false end
    local first = not drag
    if first then begin_touch(t) end
    if t.id ~= drag.id or not drag.key then return first end
    if drag.key == "arrange" then
        local column = page_start() + clamp((t.x - 22) // 28 + 1, 1, 8)
        local prev = drag.column or column
        for j = prev, column, prev <= column and 1 or -1 do place(drag.row, j, drag.id_to_place) end
        drag.column = column
        return true
    end
    local i = clamp((t.x - left) // cell + 1, 1, steps)
    if drag.key == "select" then
        state.selected = i
        return true
    end
    local value
    if drag.key == "pitch" then
        value = state.base + clamp((lane_y - 1 - t.y) // cell, 0, 12)
    else
        local lane = drag.lane
        local fraction = clamp((bottom - 1 - t.y) / (bottom - lane_y - 1), 0, 1)
        value = lane.min + math.floor(fraction * (lane.max - lane.min) / lane.step + 0.5) * lane.step
    end
    if drag.i == i and drag.value == value then return false end
    -- Fill columns skipped between input polls, in either direction.
    if drag.i and drag.i ~= i then
        local direction = i > drag.i and 1 or -1
        for j = drag.i + direction, i - direction, direction do
            local v = drag.value + (value - drag.value) * (j - drag.i) / (i - drag.i)
            local step = drag.lane and drag.lane.step or 1
            -- Waveforms are categories, so don't invent intermediate instruments.
            edit(j, drag.key, drag.key == "wave" and drag.value or math.floor(v / step + 0.5) * step)
        end
    end
    edit(i, drag.key, value)
    drag.i, drag.value = i, value
    return true
end

local function center(x, y, w, label, color)
    gfx.print(x + (w - #label * 6) // 2, y, label, color)
end

local function draw_column(i, lane)
    local x = boundary(i - 1)
    local width = cell - 1
    local n = state.notes[i]
    local selected = i == state.selected
    local active = playing and position == i
    local outside = i > state.steps
    local color = outside and muted or selected and gold or mint
    gfx.rectfill(x, grid_y, width, bottom - grid_y, active and button or selected and focus or outside and bg or panel)
    if not outside then
        for _, y in ipairs(scale_rows) do
            gfx.rectfill(x, y, width, cell - 1, (active or selected) and scale_focus or scale_bg)
        end
    end
    if active then gfx.rectfill(x, grid_y, 1, bottom - grid_y, mint) end
    if selected then gfx.rectfill(x, grid_y - 2, width, 2, gold) end
    if n.volume > 0 then
        local offset = n.pitch - state.base
        if offset < 0 or offset > 12 then
            center(x, offset < 0 and lane_y - 10 or grid_y + 1, width, offset < 0 and "v" or "^", color)
        else
            gfx.rectfill(x, grid_y + (12 - offset) * cell, width, cell - 1, color)
        end
    end
    local value = n[lane.key]
    local range = bottom - lane_y - 4
    local h = math.floor((value - lane.min) / (lane.max - lane.min) * range + 0.5)
    local ink = outside and button or selected and gold or blue
    if lane.key == "wave" then
        gfx.rectfill(x, bottom - 4 - h, width, 4, ink)
        local y = h > range // 2 and bottom - 11 or lane_y + 3
        for j, v in ipairs(wave_shapes[value]) do gfx.rectfill(x + j - 1, y + v, 1, 2, outside and muted or text) end
    elseif value > 0 then
        h = math.max(2, h)
        gfx.rectfill(x + 1, bottom - h, width - 2, h, ink)
    end
end

local menu_items = {"New", "Open", "Save", "Save As", "Cancel"}

local scale_buttons = {}
for i = 0, 11 do
    scale_buttons[#scale_buttons + 1] = {x = 18 + i % 6 * 44, y = 28 + i // 6 * 24,
        w = 44, label = Sound.pitch_class(i), field = "root", value = i}
end
for i, item in ipairs(scales) do
    scale_buttons[#scale_buttons + 1] = {x = 18 + (i - 1) % 3 * 88, y = 82 + (i - 1) // 3 * 24,
        w = 88, label = item[1], field = "scale", value = i}
end
scale_buttons[#scale_buttons + 1] = {x = 18, y = 138, w = 264, label = "Done"}

local function draw_scale()
    gfx.rectfill(10, 6, 280, 162, blue)
    gfx.rectfill(11, 7, 278, 160, panel)
    center(10, 14, 280, "Scale highlighting", text)
    for _, b in ipairs(scale_buttons) do
        local color = not b.field and blue or modal[b.field] == b.value and mint or button
        gfx.rectfill(b.x, b.y, b.w - 2, 22, color)
        center(b.x, b.y + 7, b.w - 2, b.label, color == button and text or bg)
    end
end

local function update_scale(contact)
    local apply = input.keyp("enter", false)
    if input.keyp("left") or input.keyp("right") then
        modal.root = (modal.root + (input.keyp("left") and -1 or 1)) % 12
    elseif input.keyp("up") or input.keyp("down") then
        modal.scale = (modal.scale - 1 + (input.keyp("up") and -1 or 1)) % #scales + 1
    elseif contact then
        for _, b in ipairs(scale_buttons) do
            if contact.x >= b.x and contact.x < b.x + b.w and contact.y >= b.y and contact.y < b.y + 24 then
                if b.field then modal[b.field] = b.value else apply = true end
                break
            end
        end
    elseif not apply then
        return false
    end
    if apply then
        set_scale(modal.root, modal.scale)
        modal = nil
    end
    return true
end

local slot_actions = {"Copy", "Done"}
local function draw_slots()
    gfx.cls(panel)
    local name = project.path and filename(project.path) or "Untitled.song"
    center(0, 7, 300, "Song" .. (project.dirty and "*  " or "   ") .. name:sub(1, 40), text)
    for id = 1, Song.slot_count do
        local x, y = 7 + (id - 1) % 8 * 36, 24 + (id - 1) // 8 * 25
        local sound = project.slots[id]
        local used = sound and sound.used
        local fill = id == modal.cursor and gold or id == project.active and mint or used and button or bg
        gfx.rectfill(x, y, 34, 23, fill)
        center(x, y + 7, 34, string.format("%02d", id),
            (fill == gold or fill == mint) and bg or used and text or muted)
        if used then gfx.rectfill(x + 5, y + 19, 24, 2, fill == button and mint or bg) end
    end
    local hint = modal.copy and "Copy %02d to another slot" or "Sound %02d   /   Underlined slots in use"
    center(0, 129, 300, string.format(hint, project.active), modal.copy and gold or muted)
    for i, label in ipairs(slot_actions) do
        local x = 7 + (i - 1) * 144
        local on = label == "Copy" and modal.copy
        gfx.rectfill(x, 146, 142, 27, on and gold or button)
        center(x, 155, 142, label, on and bg or text)
    end
end

local function choose_slot(id)
    if not modal.copy or id == project.active then select_slot(id) return end
    local function duplicate()
        project.slots[id] = File.copy(state)
        select_slot(id)
        changed()
    end
    if project.slots[id] and project.slots[id].used then
        message(string.format("Replace sound %02d?", id),
            string.format("Copy sound %02d into this slot.", project.active), "Replace", duplicate)
    else
        duplicate()
    end
end

local function update_slots(t)
    local pressed = input.keyp
    local command
    if t and t.x >= 7 and t.x < 295 and t.y >= 24 and t.y < 124 then
        choose_slot(1 + (t.x - 7) // 36 + (t.y - 24) // 25 * 8)
    elseif t and t.x >= 7 and t.x < 295 and t.y >= 146 and t.y < 173 then
        command = slot_actions[1 + (t.x - 7) // 144]
    elseif pressed("enter", false) then choose_slot(modal.cursor)
    elseif pressed("b", false) then command = "Done"
    elseif pressed("c", false) then command = "Copy"
    else
        local delta = pressed("left") and -1 or pressed("right") and 1
            or pressed("up") and -8 or pressed("down") and 8
        if not delta then return false end
        modal.cursor = clamp(modal.cursor + delta, 1, Song.slot_count)
    end
    if command == "Done" then modal = nil
    elseif command == "Copy" then modal.copy = not modal.copy end
    return true
end

local function draw_modal()
    if modal.scale then return draw_scale() end
    gfx.rectfill(16, 44, 268, 92, blue)
    gfx.rectfill(17, 45, 266, 90, panel)
    center(18, 54, 264, modal.title, text)
    local detail = modal.detail:gsub("%c", " ")
    if #detail > 84 then detail = detail:sub(1, 38) .. "..." .. detail:sub(-42) end
    if #detail > 0 then center(18, 72, 264, detail:sub(1, 42), muted) end
    if #detail > 42 then center(18, 83, 264, detail:sub(43), muted) end
    local items = modal.menu and menu_items or (modal.accept and {"Cancel", modal.accept} or {"OK"})
    local width = 256 // #items
    for i, label in ipairs(items) do
        local x = 22 + (i - 1) * width
        gfx.rectfill(x, 100, width - 2, 26, label == modal.accept and gold or button)
        center(x, 109, width - 2, label, label == modal.accept and bg or text)
    end
end

local function update_modal(contact)
    local press = contact and not drag
    drag = contact and {id = contact.id} or nil
    if input.keyp("escape", false) then
        modal = nil
    elseif modal.slots then
        return update_slots(press and contact)
    elseif modal.scale then
        return update_scale(press and contact)
    elseif press and contact.x >= 22 and contact.x < 278 and contact.y >= 100 and contact.y < 126 then
        local dialog = modal
        modal = nil
        if dialog.menu then
            local command = menu_items[(contact.x - 22) // (256 // #menu_items) + 1]
            if command and command ~= "Cancel" then file_action(command) end
        elseif dialog.callback and contact.x >= 150 then
            dialog.callback()
        end
    elseif input.keyp("enter", false) and not modal.menu then
        local callback = modal.callback
        modal = nil
        if callback then callback() end
    else
        return
    end
    return true
end

local function stepper(x, label, value)
    gfx.rectfill(x, 154, 18, 26, button)
    gfx.rectfill(x + 58, 154, 18, 26, button)
    center(x, 163, 18, "-", text)
    center(x + 58, 163, 18, "+", text)
    center(x + 18, 156, 40, label, muted)
    center(x + 18, 169, 40, value, text)
end

local function draw_song()
    local song, start = project, page_start()
    for j = 0, 7 do
        center(22 + j * 28, 21, 26, string.format("%02d", start + j + 1), muted)
    end
    center(246, 21, 54, "Seconds", muted)
    for v, track in ipairs(song.tracks) do
        local y = 32 + (v - 1) * 18
        gfx.rectfill(0, y, 20, 16, song.muted[v] and gold or button)
        center(0, y + 4, 20, song.muted[v] and "M" or tostring(v), song.muted[v] and bg or text)
        for j = 0, 7 do
            local x, col = 22 + j * 28, start + j + 1
            local id = track[col]
            local used = id and project.slots[id] and project.slots[id].used
            local active = song_player and song_player.cursors[v] == col
            local selected = song.row == v and song.column == col
            local fill = active and mint or selected and focus or used and button or panel
            gfx.rectfill(x, y, 26, 16, fill)
            center(x, y + 4, 26, id and string.format("%02d", id) or "--",
                active and bg or used and text or id and gold or muted)
            if selected then gfx.rectfill(x, y + 14, 26, 2, gold) end
        end
        center(246, y + 4, 54, string.format("%.3f", Song.duration(song, v) / 1000), muted)
    end
    for id = 1, Song.slot_count do
        local j = (id - 1) % 16
        local x, y = (j * 300 + 15) // 16, 140 + (id - 1) // 16 * 20
        local used = project.slots[id] and project.slots[id].used
        gfx.rectfill(x, y, 17, 19, id == project.active and blue or used and button or panel)
        center(x, y + 6, 17, string.format("%02d", id), id == project.active and bg or used and text or muted)
    end
    if notice and notice ~= "Saved" then
        gfx.rectfill(22, 19, 224, 13, panel)
        center(22, 21, 224, notice, gold)
    end
end

draw = function()
    gfx.set_font()
    gfx.clip()
    gfx.fill_pattern(0xffff)
    if modal and modal.slots then return draw_slots() end
    gfx.cls(bg)
    local target = project.song_view and project or state
    gfx.rectfill(0, 0, 36, 18, blue)
    center(0, 5, 36, target.dirty and "File*" or "File", bg)
    local labels = {play = (playing or song_player) and "Stop" or "Play", loop = "Loop",
        select = "Sel", erase = "Del", scale = "Scale", slots = "Slots"}
    for _, c in ipairs(project.song_view and song_controls or controls) do
        local x, w, key = c[1], c[2], c[3]
        local on = key == "loop" and target.loop or key == "play" and (playing or song_player)
            or key == "Sound" and not project.song_view or key == "Song" and project.song_view
            or key == "Erase" and project.erase or key == "select" and selecting
            or key == "scale" and scale ~= 1
        gfx.rectfill(x, 0, w, 18, on and mint or button)
        center(x, 5, w, labels[key] or key, on and bg or text)
    end
    if project.song_view then
        draw_song()
        if modal then draw_modal() end
        return
    end
    center(182, 5, 18, Sound.name(state.base), text)
    local lane = lanes[state.lane]
    for i = 1, steps do draw_column(i, lane) end
    for row = 0, 12 do
        local y = grid_y + row * cell
        gfx.rectfill(left, y + cell - 1, grid_width, 1, row == 12 and blue or bg)
        if row == 0 or row == 3 or row == 5 or row == 8 or row == 10 or row == 12 then
            center(0, y, left, Sound.name(state.base + 12 - row), muted)
        end
    end
    for j = 0, steps - 1, 4 do
        gfx.rectfill(boundary(j) - 1, grid_y, 1, bottom - grid_y, j % 8 == 0 and muted or button)
    end
    gfx.rectfill(boundary(state.steps) - 1, grid_y, 1, bottom - grid_y, gold)
    gfx.rectfill(0, lane_y, left - 2, bottom - lane_y, button)
    center(0, lane_y + 4, left - 2, project.dirty and "Slots*" or "Slots", text)
    center(0, bottom - 12, left - 2, string.format("%02d", project.active), mint)
    for i, item in ipairs(lanes) do
        local x = (i - 1) * 32
        gfx.rectfill(x, 154, 30, 26, lane == item and blue or button)
        center(x, 163, 30, item.label, lane == item and bg or text)
    end
    stepper(64, "Step", Sound.lengths[state.length] .. "ms")
    stepper(142, "Length", tostring(state.steps))
    local n = state.notes[state.selected]
    gfx.print(222, 156, string.format("#%02d %s %d%%", state.selected, Sound.name(n.pitch), n.volume), gold)
    gfx.print(222, 169, notice or Sound.waves[n.wave], text)
    if modal then draw_modal() end
end

local function shallow_copy(source)
    local copy = {}
    for k, v in pairs(source) do copy[k] = v end
    return copy
end

local function restore_sound(saved)
    local sound = shallow_copy(saved)
    if not saved.length then
        -- Older sessions stored a duration per note. Keep the selected step's timing.
        sound = {notes = Sound.new(), base = saved.base, selected = saved.selected,
            lane = saved.lane == 3 and 1 or saved.lane, loop = saved.loop,
            length = saved.notes[saved.selected].length}
        for i, n in ipairs(saved.notes) do
            sound.notes[i] = {pitch = n.pitch, volume = n.volume, wave = n.wave}
        end
    end
    if not saved.path and saved.dirty == nil then sound.dirty = true end
    sound.steps = sound.steps or Sound.legacy_steps(sound.notes)
    sound.used = true
    return sound
end

function init(saved, explicit_args)
    if saved and saved.slots then
        -- Older sessions held the arrangement separately from its sound slots.
        project = shallow_copy(saved.song or (saved.tracks and saved) or Song.new())
        project.slots = shallow_copy(saved.slots)
        project.active, project.song_view = saved.active, saved.song_view
        if saved.dirty or (not saved.tracks and not project.path) then project.dirty = true end
    else
        project = Song.new()
        if saved then
            project.slots[1] = restore_sound(saved)
            project.dirty = true
        end
    end
    select_slot(project.active)
    if launch_path and (not saved or explicit_args) then
        local ext = launch_path:lower():sub(-5)
        open_file(os.path(launch_path), ext == ".song")
    end
    draw()
end

function update(dt)
    local contact = input.touch()[1]
    if playing then playing:advance(dt) end
    if song_player then song_player:advance(dt) end
    local dirty
    if modal then
        dirty = update_modal(contact)
    else
        dirty = touch(contact)
        if not contact and keyboard() then dirty = true end
    end
    if playing then
        local current, err = playing:schedule(state)
        if current ~= position then position, dirty = current, true end
        if not current then playing, notice, dirty = nil, err, true end
    end
    if song_player then
        local running, err, moved = song_player:schedule(project)
        if running then
            if notice == "Empty song" then notice = nil end
            dirty = dirty or moved
        else
            if err then stop() notice = err end
            song_player, dirty = nil, true
        end
    end
    if dirty then draw() end
end

function save_state()
    return project
end

function deinit()
    stop()
end
