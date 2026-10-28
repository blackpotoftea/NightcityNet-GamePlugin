--[[
debug/Probe.lua -- the one-shot probe runner, and the file every probe also writes to.

Game thread only: a probe executes script functions. Panels queue it via Bridge.
]]

local Probe = {}


-- Console probe runner (game thread only — probes execute script functions).
-- EVERY PROBE ALSO GOES TO A FILE.
--
-- These printed to the CET console and nowhere else, which makes the result of a probe something a
-- human has to select, copy and paste back -- for output that is often forty lines of RTTI. The
-- point of a probe is that somebody else reads it. APPEND, so pressing a second probe does not
-- destroy the first (the same mistake locprobe.log already had to fix).
local PROBE_LOG = 'data/probe.log'

local function probeWrite(lines)
    pcall(function()
        local f = io.open(PROBE_LOG, 'a')
        if not f then return end
        for _, l in ipairs(lines or {}) do f:write(tostring(l), '\n') end
        f:flush()
        f:close()
    end)
end

function Probe.Clear()
    pcall(function()
        local f = io.open(PROBE_LOG, 'w')
        if f then f:close() end
    end)
    print('[NCN] probe.log cleared')
end

local function runProbe(title, fn, needNpc)
    print('[NCN] --- ' .. title .. ' ---')
    local out = { '', '=== ' .. tostring(title) .. ' ===' }
    local lines
    if needNpc then
        local npc = require('identity/Bodies').LastAimed()
        if not IsDefined(npc) then
            print('[NCN] (look at an NPC in gameplay first)')
            print('[NCN] --- end ---')
            out[#out + 1] = '(no NPC targeted -- look at one in gameplay first)'
            probeWrite(out)
            return
        end
        lines = fn(npc)
    else
        lines = fn()
    end
    for _, l in ipairs(lines or {}) do
        print('[NCN] ' .. tostring(l))
        out[#out + 1] = tostring(l)
    end
    print('[NCN] --- end ---')
    print('[NCN] (also written to ' .. PROBE_LOG .. ')')
    probeWrite(out)
end

Probe.Run, Probe.Write, Probe.LOG = runProbe, probeWrite, PROBE_LOG

function Probe.Init() end   -- nothing injected any more; kept for the menu's Init sweep

return Probe
