local Panel = require("lib.ui.panel")
local Label = require("lib.ui.label")
local Button = require("lib.ui.button")
local LauncherTouch = require("lib.launcher_touch")
local SystemMenu = {}
SystemMenu.__index = SystemMenu

function SystemMenu.new(colors, capture, volume)
    local root = Panel.new({x = 24, y = 16, width = 252, height = 148}, colors.panel, colors.accent)
    root:add(Label.new({x = 8, y = 8, width = 236, height = 8}, "System Menu", colors.text))
    local style = {color = colors.text, align = "left", padding = 8, pressed_background = colors.pressed}
    local controls = root:add(Panel.new({x = 8, y = 20, width = 236, height = 24}))
    controls:add(Label.new({x = 8, y = 0, width = 100, height = 24}, "System Volume", colors.text))
    local volume_style = {color = colors.text, border = colors.muted, pressed_background = colors.pressed}
    controls:add(Button.new({x = 122, y = 0, width = 26, height = 24}, "-", "volume_down", volume_style))
    local volume_label = controls:add(Label.new({x = 148, y = 0, width = 54, height = 24}, "",
        colors.text, "center"))
    controls:add(Button.new({x = 202, y = 0, width = 26, height = 24}, "+", "volume_up", volume_style))
    local rows = {}
    for index, option in ipairs({
        {"Suspend App", "suspend"}, {"Exit App", "exit"}, {"Cancel", "cancel"},
    }) do
        rows[index] = root:add(Button.new({x = 8, y = 48 + (index - 1) * 28, width = 236, height = 22},
            option[1], option[2], style))
    end
    local self = setmetatable({root = root, rows = rows, touch = LauncherTouch.new(),
        selected = #rows, highlight = colors.pressed, volume_label = volume_label}, SystemMenu)
    self:set_volume(volume)
    if capture then
        local frame, err = gfx.create_sprite(gfx.width, gfx.height)
        if not frame then return nil, err end
        local ok, detail = pcall(gfx.flip, frame)
        if not ok then
            frame:close()
            return nil, detail
        end
        self.frame = frame
    end
    return self
end

function SystemMenu:set_volume(volume)
    self.volume_label.text = math.floor(volume * 100 + 0.5) .. "%"
end

function SystemMenu:poll(input, dt)
    if input.keyp("escape", false) then return "cancel" end
    if input.keyp("left", false) then return "volume_down" end
    if input.keyp("right", false) then return "volume_up" end
    if input.keyp("enter", false) then return self.rows[self.selected].action end
    if input.keyp("up", false) then
        self.selected = (self.selected - 2) % #self.rows + 1
    elseif input.keyp("down", false) then
        self.selected = self.selected % #self.rows + 1
    end
    return self.touch:update(self.root, input.touch(), dt)
end

function SystemMenu:draw_background()
    if self.frame then
        gfx.target()
        gfx.spr(self.frame, 0, 0)
    end
    return true
end

function SystemMenu:draw()
    for index, row in ipairs(self.rows) do
        row.background = index == self.selected and self.highlight or nil
    end
    return self.root:draw()
end

function SystemMenu:close()
    local frame = self.frame
    if frame then
        gfx.target(frame.width, frame.height)
        gfx.spr(frame, 0, 0)
        frame:close()
        self.frame = nil
    end
end

return SystemMenu
