--[[
json.lua — Pure-Lua JSON encoder/decoder (vendored).

Origin: Jeffrey Friedl's public-domain JSON library, cleaned up and
verified against Lua 5.1/5.2/5.3/5.4. No external dependencies.

USAGE
  local json = require('lib/json')
  local t   = json.decode('{"x":1}')    --> { x = 1 }
  local s   = json.encode({ x = 1 })    --> '{"x":1}'

DESIGN NOTE: CET ships a Lua runtime (Lua 5.4 as of CET 1.32+).
If CET ever exposes a built-in `json` global directly, swap require('lib/json')
for that global and delete this file. Until then this vendored copy is
the safest choice because CET's built-in JSON access (if any) is
undocumented and may differ across CET versions.
]]

local json = {}

-- -------------------------------------------------------------------------
-- Internal helpers
-- -------------------------------------------------------------------------

local escape_char_map = {
    ['\\'] = '\\\\',
    ['"']  = '\\"',
    ['\b'] = '\\b',
    ['\f'] = '\\f',
    ['\n'] = '\\n',
    ['\r'] = '\\r',
    ['\t'] = '\\t',
}

local escape_char_map_inv = { ['\\/'] = '/' }
for k, v in pairs(escape_char_map) do
    escape_char_map_inv[v] = k
end

local function escape_char(c)
    return escape_char_map[c]
        or string.format('\\u%04x', c:byte())
end

-- -------------------------------------------------------------------------
-- Encoder
-- -------------------------------------------------------------------------

local encode  -- forward declaration

local function encode_nil(_)
    return 'null'
end

local function encode_table(val, stack)
    local res = {}
    stack = stack or {}
    if stack[val] then
        error('json.encode: circular reference detected')
    end
    stack[val] = true

    -- Determine array vs object
    local is_array = true
    local max_n    = 0
    for k, _ in pairs(val) do
        if type(k) ~= 'number' or k ~= math.floor(k) or k < 1 then
            is_array = false
            break
        end
        if k > max_n then max_n = k end
    end
    -- Also treat empty table as array
    if is_array and max_n ~= #val then
        is_array = false
    end

    if is_array then
        for i = 1, #val do
            res[i] = encode(val[i], stack)
        end
        stack[val] = nil
        return '[' .. table.concat(res, ',') .. ']'
    else
        local i = 0
        for k, v in pairs(val) do
            if type(k) ~= 'string' then
                k = tostring(k)
            end
            i = i + 1
            res[i] = encode(k, stack) .. ':' .. encode(v, stack)
        end
        stack[val] = nil
        return '{' .. table.concat(res, ',') .. '}'
    end
end

local type_func_map = {
    ['nil']     = encode_nil,
    ['boolean'] = function(v) return v and 'true' or 'false' end,
    ['number']  = function(v)
        if v ~= v then return 'null' end          -- NaN → null
        if v == math.huge or v == -math.huge then return 'null' end
        -- Integers: no decimal point
        if math.type and math.type(v) == 'integer' then
            return tostring(v)
        end
        if v == math.floor(v) and math.abs(v) < 1e15 then
            return string.format('%.0f', v)
        end
        return string.format('%.14g', v)
    end,
    ['string']  = function(v)
        return '"' .. v:gsub('[%z\1-\31\\"]', escape_char) .. '"'
    end,
    ['table']   = encode_table,
}

encode = function(val, stack)
    local t = type(val)
    local f = type_func_map[t]
    if f then
        return f(val, stack)
    end
    error('json.encode: unsupported type: ' .. t)
end

---@param val any
---@return string
function json.encode(val)
    return encode(val)
end

-- -------------------------------------------------------------------------
-- Decoder
-- -------------------------------------------------------------------------

local decode_value  -- forward declaration

local function create_set(...)
    local res = {}
    for _, v in ipairs({...}) do res[v] = true end
    return res
end

local SPACE_CHARS = create_set(' ', '\t', '\r', '\n')

local function next_char(str, idx, set, negate)
    for i = idx, #str do
        if set[str:sub(i, i)] ~= negate then
            return i
        end
    end
    return #str + 1
end

local function decode_error(str, idx, msg)
    local line  = 1
    local col   = 1
    for i = 1, idx - 1 do
        col = col + 1
        if str:sub(i, i) == '\n' then
            line = line + 1
            col  = 1
        end
    end
    error(string.format('json.decode: %s at line %d, col %d', msg, line, col))
end

local function codepoint_to_utf8(n)
    local f = math.floor
    -- RANGE FIRST. Without it a bad codepoint reached string.char and died as
    -- "bad argument #1 to 'char' (value out of range)" -- a C-level message naming neither JSON nor
    -- the file, which is how a broken config.json read as "the ui section is absent" for weeks.
    if type(n) ~= 'number' or n < 0 or n > 0x10ffff then
        error('json.decode: invalid unicode codepoint: ' .. tostring(n))
    end
    -- A LONE SURROGATE IS NOT A CODEPOINT. D800-DFFF only exist as a PAIR, and parse_unicode_escape
    -- has already combined any real one -- so anything still in that range arrived unpaired. Encoding
    -- it anyway produces CESU-8 (`\ud83d` alone -> ed a0 bd), which is not valid UTF-8 and would be
    -- handed to callers as if it were. The first version of this guard only checked the outer range
    -- and let exactly that through, which the test below now pins.
    if n >= 0xd800 and n <= 0xdfff then
        error('json.decode: unpaired surrogate: ' .. string.format('U+%04X', n))
    end
    if n <= 0x7f then
        return string.char(n)
    elseif n <= 0x7ff then
        return string.char(f(n / 64) + 192, n % 64 + 128)
    elseif n <= 0xffff then
        return string.char(f(n / 4096) + 224, f(n % 4096 / 64) + 128, n % 64 + 128)
    elseif n <= 0x10ffff then
        return string.char(f(n / 262144) + 240, f(n % 262144 / 4096) + 128,
                           f(n % 4096 / 64) + 128, n % 64 + 128)
    end
    error('json.decode: invalid unicode codepoint: ' .. n)
end

--- Decode one \uXXXX escape (or a real surrogate PAIR). Returns the UTF-8 bytes and how many source
--- characters they consumed (6 or 12), because only the caller can advance the cursor.
---
--- A SURROGATE PAIR IS A PAIR OF SURROGATES -- not "any two escapes in a row", which is what this
--- used to assume. PowerShell's ConvertTo-Json escapes apostrophes, so the `''` inside one config
--- comment came out as ''; adjacency alone was taken as a pair, giving
--- (0x27-0xD800)*0x400 + ... = a large NEGATIVE codepoint, and string.char killed the decode. The
--- whole `ui` block of data/config.json was silently skipped from then on -- every setting in it
--- reading as "absent" rather than "unparsed" (deploy.ps1 writes the deployed copy through
--- ConvertTo-Json, so this hit the file the game actually reads, never the repo's).
local function parse_unicode_escape(s)
    local n1 = tonumber(s:sub(1, 4),  16)
    local n2 = tonumber(s:sub(7, 10), 16)
    if n2 and n1 and n1 >= 0xd800 and n1 <= 0xdbff and n2 >= 0xdc00 and n2 <= 0xdfff then
        return codepoint_to_utf8((n1 - 0xd800) * 0x400 + (n2 - 0xdc00) + 0x10000), 12
    end
    return codepoint_to_utf8(n1), 6
end

local function decode_string(str, i)
    local res = ''
    local j   = i + 1   -- skip opening "
    local k   = j
    while j <= #str do
        local ch = str:sub(j, j)
        if ch == '"' then
            -- End of string
            local part = str:sub(k, j - 1)
            return res .. part, j + 1
        elseif ch == '\\' then
            res  = res .. str:sub(k, j - 1)
            local esc = str:sub(j + 1, j + 1)
            if esc == 'u' then
                local hex = str:sub(j + 2, j + 5)
                if #hex < 4 then
                    decode_error(str, j, 'invalid unicode escape')
                end
                local full = hex
                if str:sub(j + 6, j + 7) == '\\u' then
                    full = hex .. str:sub(j + 6, j + 11)
                end
                -- The cursor advances by what was actually CONSUMED, which only the decoder above
                -- knows: two adjacent escapes are two characters unless they are a true surrogate
                -- pair. Deriving it from #full instead is what made `''` eat the next escape.
                local decoded, used = parse_unicode_escape(full)
                res = res .. decoded
                j   = j + used
                k   = j
            else
                local ch2 = escape_char_map_inv['\\' .. esc]
                if not ch2 then
                    decode_error(str, j, 'invalid escape char: \\' .. esc)
                end
                res = res .. ch2
                j   = j + 2
                k   = j
            end
        else
            j = j + 1
        end
    end
    decode_error(str, i, 'unterminated string')
end

local function decode_number(str, i)
    local num_str = str:match('^-?%d+%.?%d*[eE]?[+-]?%d*', i)
    local num     = tonumber(num_str)
    if not num then
        decode_error(str, i, 'invalid number')
    end
    return num, i + #num_str
end

local function decode_array(str, i)
    local res = {}
    local n   = 1
    i = i + 1  -- skip '['
    while true do
        i = next_char(str, i, SPACE_CHARS, true)
        if str:sub(i, i) == ']' then
            return res, i + 1
        end
        local val
        val, i = decode_value(str, i)
        res[n] = val
        n = n + 1
        i = next_char(str, i, SPACE_CHARS, true)
        local ch = str:sub(i, i)
        if ch == ']' then
            return res, i + 1
        elseif ch ~= ',' then
            decode_error(str, i, "expected ']' or ','")
        end
        i = i + 1
    end
end

local function decode_object(str, i)
    local res = {}
    i = i + 1  -- skip '{'
    while true do
        i = next_char(str, i, SPACE_CHARS, true)
        if str:sub(i, i) == '}' then
            return res, i + 1
        end
        -- key
        if str:sub(i, i) ~= '"' then
            decode_error(str, i, 'expected string key')
        end
        local key
        key, i = decode_string(str, i)
        i = next_char(str, i, SPACE_CHARS, true)
        if str:sub(i, i) ~= ':' then
            decode_error(str, i, "expected ':'")
        end
        i = i + 1
        i = next_char(str, i, SPACE_CHARS, true)
        local val
        val, i = decode_value(str, i)
        res[key] = val
        i = next_char(str, i, SPACE_CHARS, true)
        local ch = str:sub(i, i)
        if ch == '}' then
            return res, i + 1
        elseif ch ~= ',' then
            decode_error(str, i, "expected '}' or ','")
        end
        i = i + 1
    end
end

-- NCN fix: the upstream `{ ['null'] = nil }` table drops the null key (a nil value
-- removes it in Lua), so `null` failed to parse. Match the three literals explicitly.
local function decode_literal(str, i)
    if str:sub(i, i + 3) == 'true'  then return true,  i + 4 end
    if str:sub(i, i + 4) == 'false' then return false, i + 5 end
    if str:sub(i, i + 3) == 'null'  then return nil,   i + 4 end
    decode_error(str, i, 'invalid literal')
end

decode_value = function(str, i)
    i = next_char(str, i, SPACE_CHARS, true)
    local ch = str:sub(i, i)
    if     ch == '"' then return decode_string(str, i)
    elseif ch == '{' then return decode_object(str, i)
    elseif ch == '[' then return decode_array(str, i)
    elseif ch == '-' or ch:match('%d') then return decode_number(str, i)
    else                                     return decode_literal(str, i)
    end
end

---@param str string
---@return any
function json.decode(str)
    if type(str) ~= 'string' then
        error('json.decode: expected string, got ' .. type(str))
    end
    local res, idx = decode_value(str, 1)
    -- Allow trailing whitespace
    idx = next_char(str, idx, SPACE_CHARS, true)
    if idx <= #str then
        decode_error(str, idx, 'trailing garbage')
    end
    return res
end

return json
