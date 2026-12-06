local dimensions = {gfx = {128, 128}, map = {256, 32}, gff = {256, 2}}
local row_limits = {sfx = 64, music = 64}

local function decode(rows, section, low_first)
    local width, height = table.unpack(dimensions[section])
    local bytes = {}
    assert(#rows <= height, "Malformed __" .. section .. "__ data")
    for index, row in ipairs(rows) do
        assert(#row == width and row:match("^%x+$"), "Malformed __" .. section .. "__ data")
        bytes[index] = row:gsub("(.)(.)", function(a, b)
            local first, second = tonumber(a, 16), tonumber(b, 16)
            return string.char(low_first and (first | second << 4) or (first << 4 | second))
        end)
    end
    return table.concat(bytes) .. ("\0"):rep((height - #rows) * (width // 2))
end

return function(path)
    assert(path:lower():sub(-3) == ".p8", "Choose a text .p8 cartridge")
    local file <close> = assert(io.open(path, "rb"))
    local header = file:read("l") or ""
    header = header:gsub("^\239\187\191", "")
    assert(header:match("^pico%-8 cartridge"), "Expected a text PICO-8 cartridge")
    local sections = {lua = {}, gfx = {}, map = {}, gff = {}, sfx = {}, music = {}}
    local section, rows, lua_start
    local line_number = 1
    for raw_line in file:lines() do
        line_number = line_number + 1
        local line = raw_line:gsub("\r$", "")
        local marker = line:match("^__([a-z]+)__$")
        if marker then
            section, rows = marker, sections[marker]
            if marker == "lua" then lua_start = line_number end
        elseif section == "lua" then
            rows[#rows + 1] = line
        elseif rows then
            line = line:match("^%s*(.-)%s*$")
            if line ~= "" then
                local height = row_limits[section] or dimensions[section][2]
                assert(#rows < height, "Malformed __" .. section .. "__ data")
                if section == "music" then
                    assert(line:match("^%x%x%s+%x%x%x%x%x%x%x%x$"), "Malformed __music__ data")
                end
                rows[#rows + 1] = line
            end
        end
    end
    assert(#sections.lua > 0, "Cartridge has no __lua__ section")
    local pixels = decode(sections.gfx, "gfx", true)
    -- Map rows 32–63 share the lower half of the sprite sheet.
    local map = decode(sections.map, "map", false) .. pixels:sub(4097)
    local source = ("\n"):rep(lua_start) .. table.concat(sections.lua, "\n")
    return source, map, decode(sections.gff, "gff", false), pixels, sections.sfx, sections.music
end
