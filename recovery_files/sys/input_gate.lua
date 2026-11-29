local Gate = {}
local modifiers = {sym = true, shift = true, ctrl = true, alt = true}

-- Suppress keys held across an ownership change until they have been released.
function Gate.new(raw)
    local blocked = {}
    local repeats_blocked = {}
    local touch_blocked = true
    local gate = setmetatable({}, {__index = raw})
    function gate.reset()
        blocked = {}
        repeats_blocked = {}
        touch_blocked = true
        local held = raw.keys()
        for _, key in ipairs(held) do blocked[key] = true end
        raw.txt()
    end
    function gate.refresh()
        if #raw.touch() == 0 then touch_blocked = false end
        for key in pairs(blocked) do
            if not raw.key(key) then blocked[key] = nil end
        end
        for key in pairs(repeats_blocked) do
            if not raw.key(key) then repeats_blocked[key] = nil end
        end
    end
    function gate.touch()
        if touch_blocked then return {} end
        return raw.touch()
    end
    for _, name in ipairs({"key", "keyr"}) do
        gate[name] = function(key)
            return not blocked[key] and raw[name](key)
        end
    end
    function gate.keyp(key, include_repeat)
        return not blocked[key] and raw.keyp(key, not repeats_blocked[key] and include_repeat)
    end
    function gate.reset_repeats()
        local held = raw.keys()
        for _, key in ipairs(held) do repeats_blocked[key] = true end
    end
    local function visible(keys)
        local result = {}
        for _, key in ipairs(keys) do
            if not blocked[key] then result[#result + 1] = key end
        end
        return result
    end
    function gate.keys()
        local held, pressed = raw.keys()
        return visible(held), visible(pressed)
    end
    function gate.txt()
        local text = raw.txt()
        -- Modifiers held at launch should not suppress newly typed characters.
        for key in pairs(blocked) do
            if not modifiers[key] then return "" end
        end
        return text
    end
    function gate.update()
        raw.update()
        gate.refresh()
    end
    gate.reset()
    return gate
end

return Gate
