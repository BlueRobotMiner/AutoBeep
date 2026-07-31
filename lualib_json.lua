-- lualib_json.lua — minimal JSON encode/decode for plain Lua tables.
-- Used by AutoBeeper operation scripts to read args files and write result files
-- when communicating with main.js over fuscript.exe (no external Lua JSON lib
-- is guaranteed to be present in Resolve's bundled Lua).
local M = {}

local function escapeStr(s)
    return (s:gsub('[%c"\\]', function(c)
        if c == '"'  then return '\\"'  end
        if c == '\\' then return '\\\\' end
        if c == '\n' then return '\\n'  end
        if c == '\t' then return '\\t'  end
        if c == '\r' then return '\\r'  end
        return string.format('\\u%04x', string.byte(c))
    end))
end

local function isArray(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    if n == 0 then return true end -- empty table encodes as []
    for i = 1, n do
        if t[i] == nil then return false end
    end
    return true
end

function M.encode(v)
    local t = type(v)
    if v == nil then
        return "null"
    elseif t == "boolean" then
        return v and "true" or "false"
    elseif t == "number" then
        return tostring(v)
    elseif t == "string" then
        return '"' .. escapeStr(v) .. '"'
    elseif t == "table" then
        if isArray(v) then
            local parts = {}
            for i = 1, #v do parts[i] = M.encode(v[i]) end
            return "[" .. table.concat(parts, ",") .. "]"
        else
            local parts = {}
            for k, val in pairs(v) do
                parts[#parts + 1] = '"' .. escapeStr(tostring(k)) .. '":' .. M.encode(val)
            end
            return "{" .. table.concat(parts, ",") .. "}"
        end
    end
    return "null"
end

-- Minimal recursive-descent JSON parser — handles objects, arrays, strings,
-- numbers, booleans and null. Sufficient for AutoBeeper's flat/nested payloads.
function M.decode(str)
    local pos = 1
    local len  = #str
    local parseValue

    local function skipWs()
        while pos <= len and str:sub(pos, pos):match('%s') do pos = pos + 1 end
    end

    local function parseString()
        pos = pos + 1
        local buf = {}
        while true do
            local c = str:sub(pos, pos)
            if c == '"' then pos = pos + 1; break end
            if c == '\\' then
                local nx = str:sub(pos + 1, pos + 1)
                local map = { n = '\n', t = '\t', r = '\r', ['"'] = '"', ['\\'] = '\\', ['/'] = '/' }
                if map[nx] then
                    buf[#buf + 1] = map[nx]; pos = pos + 2
                elseif nx == 'u' then
                    local hex = str:sub(pos + 2, pos + 5)
                    buf[#buf + 1] = string.char(tonumber(hex, 16) % 256)
                    pos = pos + 6
                else
                    buf[#buf + 1] = nx; pos = pos + 2
                end
            else
                buf[#buf + 1] = c; pos = pos + 1
            end
        end
        return table.concat(buf)
    end

    local function parseNumber()
        local startPos = pos
        while pos <= len and str:sub(pos, pos):match('[%d%.%-%+eE]') do pos = pos + 1 end
        return tonumber(str:sub(startPos, pos - 1))
    end

    local function parseArray()
        pos = pos + 1
        local arr = {}
        skipWs()
        if str:sub(pos, pos) == ']' then pos = pos + 1; return arr end
        while true do
            skipWs()
            arr[#arr + 1] = parseValue()
            skipWs()
            local c = str:sub(pos, pos)
            if c == ',' then pos = pos + 1
            elseif c == ']' then pos = pos + 1; break
            else error("JSON parse error at " .. pos) end
        end
        return arr
    end

    local function parseObject()
        pos = pos + 1
        local obj = {}
        skipWs()
        if str:sub(pos, pos) == '}' then pos = pos + 1; return obj end
        while true do
            skipWs()
            local key = parseString()
            skipWs()
            pos = pos + 1 -- skip ':'
            skipWs()
            obj[key] = parseValue()
            skipWs()
            local c = str:sub(pos, pos)
            if c == ',' then pos = pos + 1
            elseif c == '}' then pos = pos + 1; break
            else error("JSON parse error at " .. pos) end
        end
        return obj
    end

    parseValue = function()
        skipWs()
        local c = str:sub(pos, pos)
        if c == '"' then return parseString()
        elseif c == '{' then return parseObject()
        elseif c == '[' then return parseArray()
        elseif str:sub(pos, pos + 3) == 'true' then pos = pos + 4; return true
        elseif str:sub(pos, pos + 4) == 'false' then pos = pos + 5; return false
        elseif str:sub(pos, pos + 3) == 'null' then pos = pos + 4; return nil
        else return parseNumber()
        end
    end

    skipWs()
    if pos > len then return nil end
    return parseValue()
end

return M
