--[[
Reds.lua — the redscript boundary, as NCNNatives.lua is the native one.

Covers the module that had a private copy: Intimacy (Markers, NCNInput and NCNMoneyPrompt were three more;
they are the DLL's now, as is the messenger's). debug/panels/Call.lua still has its own — it tells
"missing" from "threw" and this cannot, which is audit F2. A missing reds build is an ordinary
answer here, so every caller logs "not compiled" for a call that merely threw.

Pinned by cet/tests/test_reds.lua.
]]

local Reds = {}

-- LuaJIT is 5.1: `table.unpack` is nil there, and resolves today only via CET's 5.2 compat flag.
local _unpack = table.unpack or unpack   -- luacheck: ignore 143

--- Call a redscript global function by name. Returns (ok, result).
---
--- `Game` is indexed at CALL time; a reference captured at require would be nil for the session.
---@param name string  the redscript global, e.g. 'NCN_OpenInput'
---@return boolean ok
---@return any result  the return value when ok, otherwise the reason to log
function Reds.Call(name, ...)
    -- NOT `#args`: a nil argument holes the table and `#` may then answer any border, dropping every
    -- argument after it. No caller passes an interior nil today; this makes that not matter.
    local n = select('#', ...)
    local args = { ... }
    local ok, res = pcall(function() return Game[name](_unpack(args, 1, n)) end)
    return ok, res
end

return Reds
