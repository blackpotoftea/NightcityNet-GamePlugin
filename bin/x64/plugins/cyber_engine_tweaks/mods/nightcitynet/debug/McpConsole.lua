--- debug/McpConsole.lua — runs an agent's lua_eval snippet in the game, inside the NCNMcp.Poke hook.
--- The DLL calls Poke on the game thread; this answers through NCN.McpReply. docs/design/mcp-console.md §5.
local NCN   = require('NCNNatives')
local Hooks = require('Hooks')

local McpConsole = {}

-- MAX_BYTES matches McpConsole::kMaxReply: past it the DLL truncates, so building more only stalls the frame.
local MAX_DEPTH, MAX_ITEMS, MAX_BYTES = 4, 200, 64 * 1024

-- `S`, what a snippet keeps between calls: one session only, dropped with the world it was filled in.
local _session = {}
local _ranThisSession = false

-- st = { left = bytes still allowed, path = tables open above, done = tables already printed }
local function dump(v, depth, st)
    local t = type(v)
    if t == 'string' then return string.format('%q', v) end
    if t ~= 'table' then return tostring(v) end
    if st.path[v] then return '<cycle>' end
    if st.done[v] then return '<shown above>' end
    if depth >= MAX_DEPTH then return '{...}' end
    st.path[v], st.done[v] = true, true
    local parts, n = {}, 0
    for k, val in pairs(v) do
        n = n + 1
        if n > MAX_ITEMS or st.left <= 0 then parts[#parts + 1] = '...'; break end
        local key = type(k) == 'string' and k or ('[' .. tostring(k) .. ']')
        local child = dump(val, depth + 1, st)
        -- A table child already spent its own bytes inside the call; count only what is new here.
        st.left = st.left - #key - 3 - (type(val) == 'table' and 0 or #child)
        parts[#parts + 1] = key .. ' = ' .. child
    end
    st.path[v] = nil
    return '{ ' .. table.concat(parts, ', ') .. ' }'
end

-- The prefix on the same line keeps the agent's line numbers. CET's sandbox has no setfenv, so a
-- global the snippet assigns lands in the mod's environment and outlives every load; S does not.
local function compile(code)
    local loader = loadstring or load
    local fn = loader('local print, S = ...; return ' .. code, '=lua_eval')
    if fn then return fn end
    return loader('local print, S = ...; ' .. code, '=lua_eval')
end

-- `n` because a returned nil leaves a hole that # cannot see past.
local function pack(...)
    local t = { ... }
    t.n = select('#', ...)
    return t
end

---@param code string
---@return boolean ok, string text  the printed lines, then each returned value
function McpConsole.Eval(code)
    local lines = {}
    local function capture(...)
        local parts = {}
        for i = 1, select('#', ...) do parts[i] = tostring((select(i, ...))) end
        lines[#lines + 1] = table.concat(parts, '\t')
    end
    local fn, err = compile(code)
    if not fn then return false, 'compile: ' .. tostring(err) end
    _ranThisSession = true
    local r = pack(pcall(fn, capture, _session))
    if not r[1] then
        -- An error object whose __tostring throws must still come back as an error, not as no reply.
        local okS, msg = pcall(tostring, r[2])
        lines[#lines + 1] = 'error: ' .. (okS and msg or ('<unprintable error: ' .. type(r[2]) .. '>'))
        return false, table.concat(lines, '\n')
    end
    local st = { left = MAX_BYTES, path = {}, done = {} }
    for i = 2, r.n do
        local okD, s = pcall(dump, r[i], 0, st)
        lines[#lines + 1] = okD and s or ('<unprintable: ' .. tostring(s) .. '>')
    end
    if #lines == 0 then return true, '(no value)' end
    return true, table.concat(lines, '\n')
end

function McpConsole.Run(id)
    local code, why = NCN.McpCode(id)
    if code == nil then print('[NCN][mcp] no code for ' .. tostring(id) .. ': ' .. tostring(why)); return end
    if code == '' then return end   -- a late poke: that call has already answered
    local ok, text = McpConsole.Eval(code)
    local taken, whyR = NCN.McpReply(id, ok, text)
    if taken == nil then print('[NCN][mcp] reply for ' .. tostring(id) .. ' lost: ' .. tostring(whyR)) end
end

--- Lifecycle.OnDeactivate. A handle left in S or in a finished snippet's locals is a strong ref, released
--- here as early as the teardown learns of it rather than inside the next world (hazard 5). No eval, no GC.
function McpConsole.ForgetSession(reason)
    _session = {}
    if not _ranThisSession then return end
    _ranThisSession = false
    local t0 = os.clock()
    collectgarbage('collect')
    print(string.format('[NCN][mcp] session end (%s): S dropped, Lua collected in %.0f ms',
                        tostring(reason), (os.clock() - t0) * 1000))
end

--- onInit only: CET attaches Observe there.
function McpConsole.Init()
    Observe('NCNMcp', 'Poke', Hooks.Named('mcp', function(_, id) McpConsole.Run(id) end))
    return true
end

return McpConsole
