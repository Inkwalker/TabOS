local Keyboard = {}
Keyboard.__index = Keyboard

function Keyboard.new()
    return setmetatable({repeat_at = {}, time = 0}, Keyboard)
end

function Keyboard.down(name)
    return input.key(name)
end

function Keyboard.pressed(name)
    return input.keyp(name)
end

function Keyboard:advance(dt)
    self.time = self.time + dt
    for name in pairs(self.repeat_at) do
        if not Keyboard.down(name) then self.repeat_at[name] = nil end
    end
end

function Keyboard:repeat_press(name)
    if Keyboard.pressed(name) then
        if Keyboard.down(name) then self.repeat_at[name] = self.time + 0.4 end
        return true
    end
    local next_press = self.repeat_at[name]
    if next_press and self.time >= next_press then
        self.repeat_at[name] = self.time + 0.05
        return true
    end
    return false
end

function Keyboard:reset_repeat()
    self.repeat_at = {}
end

return Keyboard
