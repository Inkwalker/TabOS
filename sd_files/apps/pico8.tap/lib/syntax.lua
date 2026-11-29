local compounds = {
    ["+="] = "+", ["-="] = "-", ["*="] = "*", ["/="] = "/",
    ["%="] = "%", ["^="] = "^", ["..="] = "..",
}
local binary = {}
for op in ("+ - * / // % ^ .. & | ~ << >> < > <= >= == ~= and or"):gmatch("%S+") do
    binary[op] = true
end
local unary = {["-"] = true, ["~"] = true, ["#"] = true, ["not"] = true}
local keywords = {}
for word in ("and break do else elseif end false for function goto if in local nil not or repeat return then true until while"):gmatch("%S+") do
    keywords[word] = true
end
local closes = {["("] = ")", ["["] = "]", ["{"] = "}"}

local function long_end(source, start)
    local _, opening, equals = source:find("^%[(=*)%[", start)
    if not opening then return end
    local _, ending = source:find("]" .. equals .. "]", opening + 1, true)
    return ending or #source
end

local function tokenize(source)
    local tokens, stack = {}, {}
    local start, line, newline = 1, 1, source:find("\n", 1, true)
    while start <= #source do
        while newline and newline < start do
            line, newline = line + 1, source:find("\n", newline + 1, true)
        end
        local char = source:sub(start, start)
        local pair = source:sub(start, start + 1)
        local triple = source:sub(start, start + 2)
        local last, kind
        local long = char == "[" and long_end(source, start)
        if char:match("%s") then
            last = select(2, source:find("^%s+", start))
        elseif pair == "--" then
            last = long_end(source, start + 2) or (newline and newline - 1 or #source)
        elseif char == '"' or char == "'" then
            last = start + 1
            while last <= #source and source:sub(last, last) ~= char do
                last = last + (source:sub(last, last) == "\\" and 2 or 1)
            end
            last, kind = math.min(last, #source), "literal"
        elseif long then
            last, kind = long, "literal"
        elseif char:match("[%a_]") then
            last = select(2, source:find("^[%a_][%w_]*", start))
            kind = keywords[source:sub(start, last)] and "symbol" or "name"
        elseif char:match("%d") or pair:match("^%.%d") then
            local number = source:match("^0[xX]%x*%.?%x*[pP][+-]?%d+", start)
                or source:match("^0[xX]%x*%.?%x*", start)
                or source:match("^%d+%.?%d*[eE][+-]?%d+", start)
                or source:match("^%.%d+[eE][+-]?%d+", start)
                or source:match("^%d+%.%d*", start)
                or source:match("^%.?%d+", start)
            last, kind = start + #number - 1, "literal"
        else
            local size = (triple == "..." or compounds[triple]) and 3
                or (compounds[pair] or binary[pair] or pair == "!=" or pair == "::") and 2 or 1
            last, kind = start + size - 1, "symbol"
        end
        if kind then
            local token = {text = source:sub(start, last), start = start, last = last, line = line, kind = kind}
            tokens[#tokens + 1] = token
            local opening = tokens[stack[#stack]]
            if closes[token.text] then
                stack[#stack + 1] = #tokens
            elseif opening and closes[opening.text] == token.text then
                token.match, opening.match = stack[#stack], #tokens
                stack[#stack] = nil
            end
        end
        start = last + 1
    end
    return tokens
end

local function operand_end(tokens, index)
    while tokens[index] and unary[tokens[index].text] do index = index + 1 end
    local token = tokens[index]
    if not token then return end
    if token.kind == "literal" or token.text == "nil" or token.text == "true"
        or token.text == "false" or token.text == "..." then return index end
    if token.text == "{" then return token.match end
    if token.text == "(" and token.match then index = token.match
    elseif token.kind ~= "name" then return end
    while tokens[index + 1] do
        local next_token = tokens[index + 1]
        if next_token.match and closes[next_token.text] then
            index = next_token.match
        elseif next_token.kind == "literal" and next_token.text:match("^[\"'%[]") then
            index = index + 1
        elseif (next_token.text == "." or next_token.text == ":")
            and tokens[index + 2] and tokens[index + 2].kind == "name" then
            index = index + 2
        else
            break
        end
    end
    return index
end

local function prefix_start(tokens, index)
    local token = tokens[index]
    if not token then return end
    local previous = tokens[index - 1]
    if token.kind == "name" then
        if previous and (previous.text == "." or previous.text == ":") then
            return prefix_start(tokens, index - 2)
        end
        return index
    end
    if (token.text == ")" or token.text == "]") and token.match then
        return prefix_start(tokens, token.match - 1) or (token.text == ")" and token.match or nil)
    end
end

local function apply(source, edits)
    if #edits == 0 then return source end
    local parts, start = {}, 1
    table.sort(edits, function(a, b)
        if a.start ~= b.start then return a.start < b.start end
        if a.last ~= b.last then return a.last < b.last end
        return a.order < b.order
    end)
    for _, edit in ipairs(edits) do
        parts[#parts + 1] = source:sub(start, edit.start - 1)
        parts[#parts + 1] = edit.text
        start = edit.last + 1
    end
    parts[#parts + 1] = source:sub(start)
    return table.concat(parts)
end

return function(source)
    local tokens, edits = tokenize(source), {}
    local function replace(start, last, text)
        edits[#edits + 1] = {start = start, last = last, text = text, order = #edits + 1}
    end
    local function insert(start, text) replace(start, start - 1, text) end
    for _, token in ipairs(tokens) do
        if token.text == "!=" then replace(token.start, token.last, "~=") end
    end
    if #edits > 0 then
        source = apply(source, edits)
        tokens, edits = tokenize(source), {}
    end
    local temp = "__p8_target"
    while source:find(temp, 1, true) do temp = temp .. "_" end
    local key = temp .. "_key"

    for index, op in ipairs(tokens) do
        if compounds[op.text] then
            local target, previous = tokens[index - 1], tokens[index - 2]
            local at = operand_end(tokens, index + 1)
            while at and tokens[at + 1] and binary[tokens[at + 1].text] do
                at = operand_end(tokens, at + 2)
            end
            local suffix = target and (target.text == "]" and target.match
                or target.kind == "name" and previous and previous.text == "." and index - 2)
            local first = suffix and prefix_start(tokens, suffix - 1)
            assert(at and target and (first or not suffix and target.kind == "name"),
                "Unsupported compound assignment on cartridge line " .. op.line)
            local reference = target.text
            if first then
                local base = source:sub(tokens[first].start, tokens[suffix].start - 1)
                local field = source:sub(tokens[suffix].last + 1, target.start - 1)
                if target.text ~= "]" then field = field .. string.format("%q", target.text) end
                reference = temp .. "[" .. key .. "]"
                -- Keep the original line count for diagnostics, including multiline targets.
                replace(tokens[first].start, target.last,
                    "do local " .. temp .. ", " .. key .. " = " .. base .. ", " .. field .. "; " .. reference)
            end
            replace(op.start, op.last, "= " .. reference .. " " .. compounds[op.text] .. " (")
            insert(tokens[at].last + 1, first and ") end " or ")")
        end
    end

    for index, token in ipairs(tokens) do
        local keyword = token.text == "if" and "then" or token.text == "while" and "do"
        local opening = tokens[index + 1]
        local closing = keyword and opening and opening.text == "(" and opening.match
        local body = closing and tokens[closing + 1]
        if body and body.line == token.line and body.text ~= keyword and not binary[body.text] then
            local condition_end = operand_end(tokens, index + 1)
            local following = condition_end and tokens[condition_end + 1]
            if not following or following.text ~= keyword and not binary[following.text] then
                local ending = closing + 1
                while tokens[ending + 1] and tokens[ending + 1].line == token.line do ending = ending + 1 end
                insert(body.start, keyword .. " ")
                insert(tokens[ending].last + 1, " end")
            end
        end
    end
    return apply(source, edits)
end
