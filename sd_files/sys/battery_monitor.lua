local monitor = {}
local last_color
local can_pulse
local pulse_elapsed
local pulse_period = 4
local pulse_peak_green = 96

local colors = {
    normal = 0x00ff00,
    low = 0xff0000,
    charging = 0xffbf00,
    off = 0x000000,
}

local function set_color(color)
    if color == last_color then return end
    -- Retry failed writes so an attached keyboard receives the current status.
    if sys.set_led(1, color >> 16, (color >> 8) & 0xff, color & 0xff) then
        last_color = color
    end
end

function monitor.update(level, charging, auto_shutdown)
    if auto_shutdown == true and level == 0 then sys.shutdown() end

    can_pulse = charging == false and level ~= nil and level > 20
    if can_pulse and pulse_elapsed then return end
    pulse_elapsed = nil

    local color = colors.normal
    if level ~= nil and level <= 5 then
        -- Status is sampled every half second. Alternate after each successful write.
        color = last_color == colors.low and colors.off or colors.low
    elseif charging then
        color = colors.charging
    elseif level ~= nil and level < 20 then
        color = colors.low
    end
    set_color(color)
end

function monitor.animate(dt, asleep)
    if asleep and can_pulse then
        pulse_elapsed = pulse_elapsed and (pulse_elapsed + dt) % pulse_period or 0
        local wave = (1 - math.cos(2 * math.pi * pulse_elapsed / pulse_period)) / 2
        local green = math.floor(wave * pulse_peak_green + 0.5)
        set_color(green << 8)
    elseif pulse_elapsed then
        pulse_elapsed = nil
        set_color(colors.normal)
    end
end

return monitor
