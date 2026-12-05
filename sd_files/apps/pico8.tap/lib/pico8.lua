local floor, min, max = math.floor, math.min, math.max

local palette_rgb = {
    [0] = 0x000000, 0x1d2b53, 0x7e2553, 0x008751,
    0xab5236, 0x5f574f, 0xc2c3c7, 0xfff1e8,
    0xff004d, 0xffa300, 0xffec27, 0x00e436,
    0x29adff, 0x83769c, 0xff77a8, 0xffccaa,
}

-- font.ltab stores the P8SCII symbols at U+00C0–U+00D9.
local symbol_glyphs = {
    ["█"] = "À", ["▒"] = "Á", ["🐱"] = "Â", ["⬇"] = "Ã", ["░"] = "Ä", ["✽"] = "Å",
    ["●"] = "Æ", ["♥"] = "Ç", ["☉"] = "È", ["웃"] = "É", ["⌂"] = "Ê", ["⬅"] = "Ë",
    ["😐"] = "Ì", ["♪"] = "Í", ["🅾"] = "Î", ["◆"] = "Ï", ["…"] = "Ð", ["➡"] = "Ñ",
    ["★"] = "Ò", ["⧗"] = "Ó", ["⬆"] = "Ô", ["ˇ"] = "Õ", ["∧"] = "Ö", ["❎"] = "×",
    ["▤"] = "Ø", ["▥"] = "Ù", ["\239\184\142"] = "", ["\239\184\143"] = "",
}

local function add(list, value, index)
    if index then table.insert(list, index, value) else list[#list + 1] = value end
    return value
end

local function del(list, value)
    for index, item in ipairs(list) do
        if item == value then return table.remove(list, index) end
    end
end

local function foreach(list, callback)
    local index = 1
    while index <= #list do
        local item = list[index]
        callback(item)
        -- A callback can remove its own object, shifting the next one into its slot.
        if list[index] == item then index = index + 1 end
    end
end

local function noop() end

local function all(list)
    local index, previous = 1, nil
    return function()
        if previous ~= nil and list[index] == previous then index = index + 1 end
        previous = list[index]
        return previous
    end
end

local function new(atlas, map_data, flags, pixels, button, pressed, left, top, sfx)
    local font_data = assert(fs.read_table(os.path("font.ltab")))
    local font = assert(gfx.create_font(font_data))
    local line_height, advances = font_data.line_height, {}
    for character, glyph in pairs(font_data.glyphs) do advances[character] = glyph.advance end
    local space_advance = advances[" "] or 0
    local api = {
        assert = assert, error = error, ipairs = ipairs, next = next, pairs = pairs, pcall = pcall,
        select = select, tonumber = tonumber, tostring = tostring, type = type, unpack = table.unpack,
        add = add, del = del, deli = table.remove, all = all, foreach = foreach,
        count = function(list) return #list end,
        abs = math.abs, flr = floor, min = min, max = max, sub = string.sub,
        ceil = math.ceil, sqrt = math.sqrt, sgn = function(n) return n < 0 and -1 or 1 end,
        mid = function(a, b, c) return max(min(a, b), min(max(a, b), c)) end,
        sin = function(turns) return -math.sin(turns * (2 * math.pi)) end,
        cos = function(turns) return math.cos(turns * (2 * math.pi)) end,
        rnd = function(limit)
            if type(limit) == "table" then return #limit > 0 and limit[math.random(#limit)] or nil end
            return math.random() * (limit or 1)
        end,
        music = noop, sfx = sfx,
    }
    api._G = api
    local colors, indices = {}, {}
    for index, rgb in pairs(palette_rgb) do
        colors[index] = gfx.rgb(rgb >> 16, (rgb >> 8) & 255, rgb & 255)
        indices[colors[index]] = index
    end
    local remap, changed_colors = {}, 0
    local offset_x, offset_y = left, top
    local current_color, transparent = 6, 1
    local sprite_rows = {}
    local sprite_masks = {}
    local cached_map, cached_x, cached_y, cached_w, cached_h = {}, nil, nil, nil, nil

    local function color(index)
        index = floor(index or current_color) & 15
        return colors[remap[index] or index]
    end

    local function buttons(query, index, player)
        if player and player ~= 0 then return index == nil and 0 or false end
        if index ~= nil then return query(index) end
        local mask = 0
        for i = 0, 5 do
            if query(i) then mask = mask | (1 << i) end
        end
        return mask
    end

    function api.btn(index, player) return buttons(button, index, player) end
    function api.btnp(index, player) return buttons(pressed, index, player) end

    function api.color(ink) current_color = ink or 6 end

    function api.pal(from, to)
        if from == nil then
            for index in pairs(remap) do remap[index] = nil end
            changed_colors = 0
            transparent = 1
        elseif from == to then
            remap[from] = nil
            changed_colors = changed_colors & ~(1 << from)
        else
            remap[from] = to
            changed_colors = changed_colors | (1 << from)
        end
    end

    function api.palt(index, enabled)
        if index == nil then transparent = 1; return end
        local bit = 1 << (floor(index) & 15)
        transparent = enabled and (transparent | bit) or (transparent & ~bit)
    end

    function api.camera(x, y)
        offset_x, offset_y = left - floor(x or 0), top - floor(y or 0)
    end

    function api.cls(ink)
        gfx.rectfill(left, top, 128, 128, color(ink or 0))
    end

    function api.pset(x, y, ink)
        gfx.pset(offset_x + floor(x), offset_y + floor(y), color(ink))
    end

    function api.pget(x, y)
        x, y = offset_x + floor(x), offset_y + floor(y)
        if x < left or x >= left + 128 or y < top or y >= top + 128 then return 0 end
        return indices[gfx.pget(x, y)] or 0
    end

    function api.rect(x1, y1, x2, y2, ink)
        x1, y1, x2, y2 = floor(x1), floor(y1), floor(x2), floor(y2)
        gfx.rect(offset_x + min(x1, x2), offset_y + min(y1, y2),
            math.abs(x2 - x1) + 1, math.abs(y2 - y1) + 1, color(ink))
    end

    function api.rectfill(x1, y1, x2, y2, ink)
        x1, y1, x2, y2 = floor(x1), floor(y1), floor(x2), floor(y2)
        gfx.rectfill(offset_x + min(x1, x2), offset_y + min(y1, y2),
            math.abs(x2 - x1) + 1, math.abs(y2 - y1) + 1, color(ink))
    end

    function api.circfill(x, y, radius, ink)
        gfx.circfill(offset_x + floor(x), offset_y + floor(y), floor(radius or 4), color(ink))
    end

    function api.circ(x, y, radius, ink)
        gfx.circ(offset_x + floor(x), offset_y + floor(y), floor(radius or 4), color(ink))
    end

    function api.line(x1, y1, x2, y2, ink)
        gfx.line(offset_x + floor(x1), offset_y + floor(y1),
            offset_x + floor(x2), offset_y + floor(y2), color(ink))
    end

    local print_x, print_y = 0, 0
    function api.cursor(x, y, ink)
        print_x, print_y = x or 0, y or 0
        if ink ~= nil then api.color(ink) end
    end

    local function draw_text(message, x, y, ink)
        local widest, lines = 0, 0
        for line in (message .. "\n"):gmatch("([^\n]*)\n") do
            if line ~= "" then gfx.print(x, y + lines * line_height, line, ink) end
            local width = 0
            for character in line:gmatch("[\32-\127\194-\244][\128-\191]*") do
                width = width + (advances[character] or space_advance)
            end
            widest, lines = max(widest, width), lines + 1
        end
        return widest, lines
    end

    function api.print(message, x, y, ink)
        x, y = x or print_x, y or print_y
        message = tostring(message):gsub("[\194-\244][\128-\191]+", symbol_glyphs)
        ink = color(ink)
        local pixel_x, pixel_y = floor(x), floor(y)
        gfx.set_font(font)
        local ok, width, lines = pcall(draw_text, message, offset_x + pixel_x, offset_y + pixel_y, ink)
        gfx.set_font()
        if not ok then error(width, 0) end
        print_x, print_y = x, y + lines * line_height
        return pixel_x + width
    end

    local function pixel(x, y)
        local packed = pixels:byte(y * 64 + x // 2 + 1)
        return (packed >> ((x % 2) * 4)) & 15
    end

    function api.sget(x, y)
        x, y = floor(x), floor(y)
        if x < 0 or y < 0 or x >= 128 or y >= 128 then return 0 end
        return pixel(x, y)
    end

    local function read_sprite(index, sx, sy)
        local runs, mask = {}, 0
        for row = 0, 7 do
            local start, previous = 0, -1
            for column = 0, 8 do
                local ink = column < 8 and pixel(sx + column, sy + row) or -1
                if ink ~= previous then
                    if previous >= 0 then
                        add(runs, {start, row, column - start, previous})
                        mask = mask | (1 << previous)
                    end
                    start, previous = column, ink
                end
            end
        end
        sprite_rows[index], sprite_masks[index] = runs, mask
    end

    local function draw_tile(index, x, y, flip_x, flip_y)
        local sx, sy = index % 16 * 8, index // 16 * 8
        if changed_colors ~= 0 or transparent ~= 1 then
            if not sprite_masks[index] then read_sprite(index, sx, sy) end
            if (changed_colors | (transparent ~ 1)) & sprite_masks[index] ~= 0 then
                for _, run in ipairs(sprite_rows[index]) do
                    local dx, dy, width, ink = table.unpack(run)
                    if transparent & (1 << ink) == 0 then
                        if flip_x then dx = 8 - dx - width end
                        if flip_y then dy = 7 - dy end
                        gfx.rectfill(x + dx, y + dy, width, 1, color(ink))
                    end
                end
                return
            end
        end
        gfx.sspr(atlas, sx, sy, 8, 8, x, y, 8, 8, colors[0], flip_x, flip_y)
    end

    function api.spr(index, x, y, w, h, flip_x, flip_y)
        index = floor(index) & 255
        x, y = offset_x + floor(x), offset_y + floor(y)
        w, h = w or 1, h or 1
        for row = 0, h - 1 do
            for column = 0, w - 1 do
                local dx = flip_x and w - 1 - column or column
                local dy = flip_y and h - 1 - row or row
                draw_tile((index + row * 16 + column) & 255, x + dx * 8, y + dy * 8, flip_x, flip_y)
            end
        end
    end

    function api.mget(x, y)
        if x < 0 or y < 0 or x >= 128 or y >= 64 then return 0 end
        return map_data:byte(1 + floor(y) * 128 + floor(x))
    end

    function api.fget(index, bit)
        local value = flags:byte(1 + (floor(index) & 255))
        if bit == nil then return value end
        return value & (1 << bit) ~= 0
    end

    function api.map(tx, ty, x, y, w, h, layer)
        tx, ty, x, y = tx or 0, ty or 0, x or 0, y or 0
        w, h, layer = w or 128, h or 32, layer or 0
        if cached_x ~= tx or cached_y ~= ty or cached_w ~= w or cached_h ~= h then
            cached_map, cached_x, cached_y, cached_w, cached_h = {}, tx, ty, w, h
        end
        local tiles = cached_map[layer]
        if not tiles then
            tiles = {}
            cached_map[layer] = tiles
            for row = 0, h - 1 do
                for column = 0, w - 1 do
                    local index = api.mget(tx + column, ty + row)
                    if index ~= 0 and flags:byte(index + 1) & layer == layer then
                        add(tiles, index)
                        add(tiles, column * 8)
                        add(tiles, row * 8)
                    end
                end
            end
        end
        x, y = offset_x + floor(x), offset_y + floor(y)
        for i = 1, #tiles, 3 do
            draw_tile(tiles[i], x + tiles[i + 1], y + tiles[i + 2])
        end
    end

    local function fill_atlas()
        gfx.target(128, 128)
        for y = 0, 127 do
            local start, previous = 0, 0
            for x = 0, 128 do
                local ink = x < 128 and pixel(x, y) or 0
                if ink ~= previous then
                    if previous ~= 0 then gfx.rectfill(start, y, x - start, 1, colors[previous]) end
                    start, previous = x, ink
                end
            end
        end
        gfx.flip(atlas)
    end

    return api, fill_atlas
end

return new
