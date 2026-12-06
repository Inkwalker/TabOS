local launch_path = ...
local read_cartridge = require("cartridge")
local translate = require("syntax")
local make_pico8 = require("pico8")
local make_audio = require("sfx")

local viewport = 128
local top, left, width, height
local atlas, cart, cart_path, next_path, message
local update_audio
local frame_time = 0
local stats_elapsed = 0
local fps_label, cpu0_label, cpu1_label = "FPS --", "CPU0 --", "CPU1 --"
local buttons, previous, pressed = {}, {}, {}
local stick_id, previous_touches = nil, {}
local stick_top, stick_height = 50, 94
local stick_x
local stick_y = stick_top + stick_height // 2
local knob_dx, knob_dy = 0, 0
local stick_radius, knob_radius, stick_dead_zone = 30, 9, 6
local stick_travel = stick_radius - knob_radius - 2
local diagonal_threshold = math.sqrt(2) - 1 -- tan(22.5 degrees)
local action_x, action_width
local jump_x, dash_x
local jump_y, dash_y, action_height = 51, 102, 42
local exit_x, exit_y
local exit_width, exit_height = 84, 20
local launcher_exit_y, launcher_exit_height = 146, 24
local colors
local open_x, open_y, open_width, open_height = 88, 128, 144, 26
local volume_y, volume_width, volume_button_size, volume_step = 8, 60, 18, 5
local volume_x, volume_plus_x
local settings_path = os.path("config.ltab")
local settings, master_volume, volume_save_failed

local function contains(x, y, left_edge, top_edge, width, height)
    return x >= left_edge and y >= top_edge and x < left_edge + width and y < top_edge + height
end

local function move_stick(touch)
    local dx, dy = touch.x - stick_x, touch.y - stick_y
    local length = math.sqrt(dx * dx + dy * dy)
    local scale = length > stick_travel and stick_travel / length or 1
    knob_dx, knob_dy = math.floor(dx * scale + 0.5), math.floor(dy * scale + 0.5)
    if length <= stick_dead_zone then return end
    local horizontal, vertical = math.abs(dx), math.abs(dy)
    if horizontal >= vertical * diagonal_threshold then buttons[dx < 0 and 0 or 1] = true end
    if vertical >= horizontal * diagonal_threshold then buttons[dy < 0 and 2 or 3] = true end
end

local function poll_buttons(touches)
    buttons[0] = input.key("left") or input.key("a") -- Left / A
    buttons[1] = input.key("right") or input.key("d") -- Right / D
    buttons[2] = input.key("up") or input.key("w") -- Up / W
    buttons[3] = input.key("down") or input.key("s") -- Down / S
    buttons[4] = input.key("z") or input.key("c")  -- Z / C
    buttons[5] = input.key("x") or input.key("v")  -- X / V
    local stick_touch, new_stick_touch
    for _, touch in ipairs(touches) do
        local x, y = touch.x, touch.y
        if touch.id == stick_id then
            stick_touch = touch
        elseif not new_stick_touch and not previous_touches[touch.id]
            and contains(x, y, 0, stick_top, left, stick_height) then
            new_stick_touch = touch
        elseif contains(x, y, jump_x, jump_y, action_width, action_height) then
            buttons[4] = true
        elseif contains(x, y, dash_x, dash_y, action_width, action_height) then
            buttons[5] = true
        elseif contains(x, y, exit_x, exit_y, exit_width, exit_height) then
            return true
        end
    end
    stick_touch = stick_touch or new_stick_touch
    stick_id = stick_touch and stick_touch.id
    if stick_touch then
        move_stick(stick_touch)
    else
        knob_dx, knob_dy = 0, 0
    end
    for index = 0, 5 do
        pressed[index] = pressed[index] or (buttons[index] and not previous[index])
        previous[index] = buttons[index]
    end
    return input.keyp("escape", false)
end

local function button(index)
    return buttons[index] == true
end

local function centered(text, x, y, width, color)
    gfx.print(x + (width - #text * 6) // 2, y, text, color)
end

local function update_volume(touches)
    local down = input.keyp("-", false)
    local up = input.keyp("+", false)
    local active_touches = {}
    for _, touch in ipairs(touches) do
        active_touches[touch.id] = true
        if not previous_touches[touch.id] then
            down = down or contains(touch.x, touch.y, volume_x, volume_y, volume_button_size, volume_button_size)
            up = up or contains(touch.x, touch.y, volume_plus_x, volume_y, volume_button_size, volume_button_size)
        end
    end
    previous_touches = active_touches
    if down == up then return end

    local change = up and volume_step or -volume_step
    local next_volume = math.max(0, math.min(100, master_volume + change))
    if next_volume == master_volume then return end
    master_volume = next_volume
    settings.master_volume = master_volume
    volume_save_failed = not fs.write_table(settings_path, settings)
end

local function draw_volume()
    local size = volume_button_size
    local text_y = volume_y + (size - 8) // 2
    gfx.rectfill(volume_x, volume_y, volume_width, size, colors.panel)
    gfx.rect(volume_x, volume_y, size, size, colors.border)
    gfx.rect(volume_plus_x, volume_y, size, size, colors.border)
    centered("-", volume_x, text_y, size, colors.text)
    centered("+", volume_plus_x, text_y, size, colors.text)
    centered(master_volume .. "%", volume_x + size, text_y, volume_width - size * 2, colors.text)
    if volume_save_failed then
        centered("Vol unsaved", action_x, volume_y + size + 3, action_width, colors.hint)
    end
end

local function draw_action(x, y, label, pressed)
    local radius = action_height // 2 - 1
    local cx, cy = x + action_width // 2, y + action_height // 2
    gfx.circfill(cx, cy, radius, pressed and colors.active or colors.panel)
    gfx.circ(cx, cy, radius, colors.border)
    centered(label, x, cy - 4, action_width, colors.text)
end

local function draw_controls()
    gfx.rectfill(6, 6, 84, 40, colors.panel)
    centered(fps_label, 6, 10, 84, colors.text)
    centered(cpu0_label, 6, 22, 84, colors.hint)
    if cpu1_label then centered(cpu1_label, 6, 34, 84, colors.hint) end
    draw_volume()
    gfx.circfill(stick_x, stick_y, stick_radius, colors.panel)
    gfx.circ(stick_x, stick_y, stick_radius, colors.border)
    gfx.circfill(stick_x + knob_dx, stick_y + knob_dy, knob_radius, stick_id and colors.active or colors.hint)
    draw_action(jump_x, jump_y, "O", button(4))
    draw_action(dash_x, dash_y, "X", button(5))
    gfx.rect(exit_x, exit_y, exit_width, exit_height, colors.border)
    centered("EXIT", exit_x, exit_y + (exit_height - 8) // 2, exit_width, colors.hint)
end

local function start_cartridge(path)
    local source, map, flags, pixels, sound_rows, music_rows = read_cartridge(path)
    atlas = assert(gfx.create_sprite(viewport, viewport))
    local sfx, music, advance_audio = make_audio(sound_rows, function() return master_volume / 100 end, music_rows)
    local env, fill_atlas = make_pico8(atlas, map, flags, pixels, button,
        function(index) return pressed[index] == true end, left, top, sfx, music)
    local name = "@" .. path
    local chunk = assert(load(translate(source), name, "t", env))
    fill_atlas()
    gfx.target(width, height)
    gfx.clip(left, top, viewport, viewport)
    chunk()
    for _, hook in ipairs({"_init", "_update", "_update60", "_draw"}) do
        assert(env[hook] == nil or type(env[hook]) == "function", hook .. " must be a function")
    end
    if env._init then env._init() end
    if env._draw then env._draw() end
    gfx.clip()
    pcall(sys.cpu_load) -- Prime the utilization counters before the first sample.
    draw_controls()
    frame_time = 0
    cart, cart_path, update_audio = env, path, advance_audio
end

local function open_cartridge(path)
    local ok, err = pcall(start_cartridge, path)
    if ok then return end
    if gfx.width ~= width or gfx.height ~= height then gfx.target(width, height) end
    gfx.clip()
    if atlas then
        audio.stop()
        atlas:close()
        atlas = nil
    end
    message = tostring(err)
    print(message)
end

local function queue_cartridge(path)
    -- The shell presents this frame before update starts loading the cartridge.
    next_path = path
    gfx.clip()
    gfx.cls()
    centered("Loading cartridge...", 0, (height - 8) // 2, width, colors.text)
end

local function request_cartridge()
    if not os.file_dialog then
        message = "Launch this app with a .p8 path."
        return
    end
    local ok, err = os.file_dialog({mode = "open", directory = "/sd"}, function(path, failure)
        message = failure
        if path then queue_cartridge(path) end
    end)
    if not ok then message = err end
end

local function draw_launcher()
    gfx.cls()
    centered("PICO-8 Player", 0, 28, width, colors.text)
    draw_volume()
    if message then
        local text = message:gsub("%c", " ")
        local columns = (width - 24) // 6
        for row = 0, 4 do
            local line = text:sub(row * columns + 1, (row + 1) * columns)
            gfx.print(12, 49 + row * 11, line, colors.hint)
        end
    else
        centered("Choose a text .p8 cartridge", 0, 65, width, colors.hint)
    end
    gfx.rectfill(open_x, open_y, open_width, open_height, colors.panel)
    gfx.rect(open_x, open_y, open_width, open_height, colors.border)
    centered("Open cartridge", open_x, open_y + 9, open_width, colors.text)
    gfx.rect(action_x, launcher_exit_y, action_width, launcher_exit_height, colors.border)
    centered("EXIT", action_x, launcher_exit_y + 8, action_width, colors.hint)
end

local function update_launcher(touches)
    local open = input.keyp("enter", false)
    local exit = input.keyp("escape", false)
    for _, touch in ipairs(touches) do
        open = open or contains(touch.x, touch.y, open_x, open_y, open_width, open_height)
        exit = exit or contains(touch.x, touch.y, action_x, launcher_exit_y, action_width, launcher_exit_height)
    end
    if exit then os.exit()
    elseif open then request_cartridge() end
    draw_launcher()
end

local function sample_stats(dt)
    stats_elapsed = stats_elapsed + dt
    if stats_elapsed < 0.5 then return end
    stats_elapsed = 0
    local fps = gfx.presenter_fps()
    fps_label = fps > 0 and string.format("FPS %.0f", fps) or "FPS --"
    local ok, core0, core1 = pcall(sys.cpu_load)
    cpu0_label = ok and core0 and string.format("CPU0 %.0f%%", core0) or "CPU0 --"
    if ok and core0 then
        cpu1_label = core1 and string.format("CPU1 %.0f%%", core1) or nil
    elseif cpu1_label then
        cpu1_label = "CPU1 --"
    end
end

local function step(dt)
    if cart._update60 then
        -- The shell presents at 30 Hz. Advance the cartridge clock in 60 Hz steps.
        frame_time = math.min(frame_time + dt * 60, 4)
        if frame_time < 1 then draw_controls(); return end
    end
    gfx.clip(left, top, viewport, viewport)
    if cart._update60 then
        while frame_time >= 1 do
            cart._update60()
            frame_time = frame_time - 1
            if frame_time >= 1 then
                for index = 0, 5 do pressed[index] = false end
            end
        end
    elseif cart._update then
        cart._update()
    end
    if cart._draw then cart._draw() end
    for index = 0, 5 do pressed[index] = false end
    gfx.clip()
    draw_controls()
end

function init(state)
    settings = fs.read_table(settings_path) or {}
    local saved_volume = settings.master_volume
    master_volume = 75
    if math.type(saved_volume) == "integer" and saved_volume >= 0 and saved_volume <= 100 then
        master_volume = saved_volume
    end
    width, height = gfx.width, gfx.height
    left, top = (width - viewport) // 2, (height - viewport) // 2
    local game_bottom = top + viewport
    exit_x = left + (viewport - exit_width) // 2
    exit_y = game_bottom + (height - game_bottom - exit_height) // 2
    stick_x = left // 2
    action_x = left + viewport + 12
    action_width = gfx.width - action_x - 12
    volume_x = action_x + action_width - volume_width
    volume_plus_x = action_x + action_width - volume_button_size
    jump_x, dash_x = action_x + 8, action_x - 8
    colors = {
        panel = gfx.rgb(22, 23, 34),
        active = gfx.rgb(111, 40, 77),
        border = gfx.rgb(69, 66, 87),
        text = gfx.rgb(255, 241, 232),
        hint = gfx.rgb(194, 195, 199),
    }
    gfx.fill_pattern()
    gfx.clip()
    local path = launch_path or state and state.path
    if path then queue_cartridge(path) else draw_launcher() end
end

function update(dt)
    if next_path then
        local path = next_path
        next_path = nil
        open_cartridge(path)
        if not cart then draw_launcher() end
        return
    end
    local touches = input.touch()
    if cart and poll_buttons(touches) then
        os.exit()
        return
    end
    update_volume(touches)
    if not cart then update_launcher(touches); return end
    update_audio(dt)
    sample_stats(dt)
    step(dt)
end

function save_state()
    if cart_path then return {path = cart_path} end
end

function deinit()
    gfx.clip()
    if atlas then atlas:close() end
end
