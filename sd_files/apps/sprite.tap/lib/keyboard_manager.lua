local KeyboardManager = {}
KeyboardManager.__index = KeyboardManager

local arrows = {"left", "right", "up", "down"}

function KeyboardManager.new(actions)
    return setmetatable({actions = actions}, KeyboardManager)
end

function KeyboardManager:update()
    local text = input.txt()
    if input.keyp("escape", false) then
        self.actions.suspend()
        return true
    end
    local control = input.key("ctrl")
    if control then
        if input.keyp("o", false) then
            self.actions.open()
            return true
        end
        if input.keyp("s", false) then
            self.actions.save()
            return true
        end
        if input.keyp("z", false) then
            self.actions.undo()
            return true
        end
        if input.keyp("y", false) then
            self.actions.redo()
            return true
        end
    end

    local handled = false
    -- The backtick key is also tilde with Sym or Aa held.
    local draw_held = input.key("`")
        and not (control or input.key("alt") or input.key("sym") or input.key("shift"))
    for _, name in ipairs(arrows) do
        if input.keyp(name) then
            self.actions.tool_key(name, draw_held)
            handled = true
        end
    end
    -- TabOS decodes the physical key and its modifiers into the typed symbol.
    for symbol in text:gmatch("[+~%-`]") do
        if symbol == "`" then
            self.actions.tool_key(symbol)
        else
            self.actions.zoom(symbol == "+" and 1 or -1)
        end
        handled = true
    end
    return handled
end

return KeyboardManager
