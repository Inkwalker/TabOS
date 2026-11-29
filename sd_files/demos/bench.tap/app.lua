local width, height = 32, 32
local rectangles = {}
local max_x, max_y = gfx.width - width, gfx.height - height
local fps_label = "FPS: --"
local frame_count, frame_time = 0, 0
local sram_label = "SRAM: --"
local psram_label = "PSRAM: --"
local cpu_label = "CPU0: --  CPU1: --"
local glyph_width = 6 -- Default gfx.print font at size 1.
local count_y = gfx.height - 9
local attraction_radius = 80
local attraction_strength = 2
local beep_remaining = {}
local knight_sprite
local sprite_transparent = gfx.rgb(255, 0, 255)
local render_mode = 1
local checkerboard_mode = 4
local render_labels = {"Squares: ", "Sprites (spr): ", "Sprites (sspr): ", "Checkerboard: "}
local clip_enabled = false
local clip_size = 128
local clip_x, clip_y = (gfx.width - clip_size) // 2, (gfx.height - clip_size) // 2

local function beep()
    for voice = 1, 6 do
        if not beep_remaining[voice] then
            if audio.set_volume(voice, 0.22)
                and audio.start(voice, 330, "triangle") then
                beep_remaining[voice] = 0.045
            end
            return
        end
    end
end

local function update_beeps(dt)
    for voice, remaining in pairs(beep_remaining) do
        remaining = remaining - dt
        beep_remaining[voice] = remaining
        -- Retry next frame if the audio command queue is full.
        if remaining <= 0 and audio.stop(voice) then
            beep_remaining[voice] = nil
        end
    end
end

local function toggle_render_mode()
    render_mode = render_mode % #render_labels + 1
    local sprite_mode = render_mode == 2 or render_mode == 3
    width = sprite_mode and knight_sprite.width or 32
    height = sprite_mode and knight_sprite.height or 32
    max_x, max_y = gfx.width - width, gfx.height - height
    for _, rect in ipairs(rectangles) do
        rect.x = math.min(rect.x, max_x)
        rect.y = math.min(rect.y, max_y)
    end
    frame_count, frame_time = 0, 0
    fps_label = "FPS: --"
end

local function move(position, speed, limit, dt)
    position = position + speed * dt
    if position < 0 then
        return -position, -speed
    elseif position > limit then
        return 2 * limit - position, -speed
    end
    return position, speed
end

local function steer_toward_touches(rect, touches, dt)
    for _, touch in ipairs(touches) do
        local dx = touch.x - (rect.x + width / 2)
        local dy = touch.y - (rect.y + height / 2)
        local distance_squared = dx * dx + dy * dy
        if distance_squared > 0 and distance_squared < attraction_radius * attraction_radius then
            local distance = math.sqrt(distance_squared)
            local speed = math.sqrt(rect.vx * rect.vx + rect.vy * rect.vy)
            local pull = attraction_strength * dt * (1 - distance / attraction_radius)
            local vx = rect.vx + dx / distance * speed * pull
            local vy = rect.vy + dy / distance * speed * pull
            local scale = speed / math.sqrt(vx * vx + vy * vy)
            rect.vx, rect.vy = vx * scale, vy * scale
        end
    end
end

local function set_square_count(count)
    count = math.max(1, count)
    for i = #rectangles, count + 1, -1 do
        rectangles[i] = nil
    end
    for i = #rectangles + 1, count do
        rectangles[i] = {
            x = math.random(0, max_x),
            y = math.random(0, max_y),
            vx = math.random(60, 140) * (2 * math.random(0, 1) - 1),
            vy = math.random(60, 140) * (2 * math.random(0, 1) - 1),
            color = math.random(1, 0xffff),
            flip_x = false,
        }
    end
end

function init()
    gfx.fill_pattern()
    gfx.print(1, 1, "Initializing...")
    sys.cpu_load()
    knight_sprite = assert(gfx.load_sprite(os.path("spr/knight.png")))
    assert(knight_sprite.width < gfx.width and knight_sprite.height < gfx.height,
        "knight sprite must be smaller than the canvas")
    set_square_count(100)
end

-- dt is elapsed time in seconds.
function update(dt)
    if input.keyp("escape", false) then os.exit(); return end
    update_beeps(dt)
    if input.keyp("tab", false) then toggle_render_mode() end -- Tab
    if input.keyp("c", false) then clip_enabled = not clip_enabled end -- C
    for key in input.txt():gmatch("[+%-]") do
        set_square_count(#rectangles + (key == "+" and 50 or -50))
    end

    frame_count = frame_count + 1
    frame_time = frame_time + dt
    if frame_time >= 0.5 then
        local presenter_fps = gfx.presenter_fps()
        fps_label = "FPS: " .. math.floor(frame_count / frame_time + 0.5) .. " (" .. math.floor(presenter_fps + 0.5) .. ")"
        frame_count, frame_time = 0, 0

        local sram_used, sram_total   = sys.sram()
        local psram_used, psram_total = sys.psram()
        sram_label = "SRAM: " .. sram_used // 1000 .. "K / " .. sram_total // 1000 .. "K"
        psram_label = "PSRAM: " .. psram_used // 1000 .. "K / " .. psram_total // 1000 .. "K"

        local core0, core1 = sys.cpu_load()
        if core0 ~= nil then
            cpu_label = string.format("CPU0: %.0f%%  CPU1: %.0f%%", core0, core1)
        end
    end

    if dt > 0.01 then dt = 0.01 end
    local touches = input.touch()
    gfx.cls()
    if clip_enabled then gfx.clip(clip_x, clip_y, clip_size, clip_size) end
    local checkerboard = render_mode == checkerboard_mode
    if checkerboard then gfx.fill_pattern(0xA5A5) end
    for i = 1, #rectangles do
        local rect = rectangles[i]
        if #touches > 0 then
            steer_toward_touches(rect, touches, dt)
        end
        local previous_vx, previous_vy = rect.vx, rect.vy
        rect.x, rect.vx = move(rect.x, rect.vx, max_x, dt)
        rect.y, rect.vy = move(rect.y, rect.vy, max_y, dt)

        if rect.vx ~= previous_vx or rect.vy ~= previous_vy then
            rect.flip_x = not rect.flip_x
            beep()
            -- Choose a nonblack color distinct from the current one.
            local next_color = math.random(1, 0xfffe)
            if next_color >= rect.color then next_color = next_color + 1 end
            rect.color = next_color
        end

        if render_mode == 3 then
            gfx.sspr(knight_sprite, 0, 0, width, height,
                math.floor(rect.x), math.floor(rect.y), width, height, sprite_transparent, rect.flip_x)
        elseif render_mode == 2 then
            gfx.spr(knight_sprite, math.floor(rect.x), math.floor(rect.y), sprite_transparent, rect.flip_x)
        else
            gfx.color(rect.color)
            gfx.rectfill(math.floor(rect.x), math.floor(rect.y), width, height)
        end
    end

    if checkerboard then gfx.fill_pattern() end
    gfx.clip()
    local cpu_x = gfx.width - #cpu_label * glyph_width - 1
    gfx.color(0x0000)
    gfx.print(2, 2, fps_label)
    gfx.print(cpu_x + 1, 2, cpu_label)

    gfx.color(0xffff)
    gfx.print(1, 1, fps_label)
    gfx.print(cpu_x, 1, cpu_label)
    gfx.print(1, 160, sram_label)
    gfx.print(1, 170, psram_label)
    for i = 1, #touches do
        local touch = touches[i]
        gfx.circ(touch.x, touch.y, 16, 0xffff)
    end

    local count_label = render_labels[render_mode] .. #rectangles
    local count_width = #count_label * glyph_width
    local count_x = gfx.width - count_width - 1
    gfx.rectfill(count_x - 1, count_y - 1, count_width + 2, 10, 0x0000)
    gfx.print(count_x, count_y, count_label, 0xffff)
    collectgarbage("step")
end

function deinit()
    audio.stop()
    if knight_sprite then knight_sprite:close() end
end
