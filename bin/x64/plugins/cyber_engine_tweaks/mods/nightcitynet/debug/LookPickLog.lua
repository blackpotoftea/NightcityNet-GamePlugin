--[[
debug/LookPickLog.lua -- every change in what one of ours looks at, one log line each, to check the
look-around (docs/design/npc-attention.md §12) against a game run. Off by default; the Body facing
section's checkbox turns it on. It only reads NCN.ReadLooks -- the native look state, no native added.
]]

local LookPickLog = {}

local Cron      = require('lib/Cron')
local json      = require('lib/json')
local Lifecycle = require('Lifecycle')
local NCN       = require('NCNNatives')

local TICK = 0.25   -- the shortest look is ~0.9 s (a listener's look away), so none is missed

local _timer = nil
local _last  = {}   -- eid -> the last line's key, so only a change is logged
local _said  = {}   -- each distinct read failure, said once

local function sayOnce(why)
    if _said[why] then return end
    _said[why] = true
    print('[NCN][lookpick] ' .. why)
end

-- What one gaze row is looking at, as the line prints it.
local function lookOf(r)
    if r.reacting then return 'REACTING to ' .. tostring(r.glance) end
    if r.glance ~= nil and r.glance ~= '' then return 'glance ' .. r.glance end
    if not r.cycling or not r.on then return 'nothing of ours (the game\'s own look shows)' end
    if r.pick == 'friend' then return 'friend ' .. ((r.target ~= nil and r.target ~= '') and r.target or 'V') end
    if r.pick == 'squad' or r.pick == 'threat' then return r.pick .. ' ' .. tostring(r.pickEid) end
    return tostring(r.pick)
end

local function step()
    local s, why = NCN.ReadLooks()
    if not s then return sayOnce('unreadable: ' .. tostring(why)) end
    local ok, t = pcall(json.decode, s)
    if not ok or type(t) ~= 'table' or type(t.gaze) ~= 'table' then
        return sayOnce('unreadable answer: ' .. tostring(ok and s or t))
    end
    local seen = {}
    for _, r in ipairs(t.gaze) do
        local eid = tostring(r.eid)
        seen[eid] = true
        local look = lookOf(r)
        if _last[eid] ~= look then
            _last[eid] = look
            print(('[NCN][lookpick] %s -> %s  hold %.1fs  %s'):format(eid, look, tonumber(r.t) or -1,
                r.talking and 'talking' or 'idle'))
        end
    end
    for eid in pairs(_last) do
        if not seen[eid] then
            _last[eid] = nil
            print('[NCN][lookpick] ' .. eid .. ' -> no row (forgotten)')
        end
    end
end

function LookPickLog.On() return _timer ~= nil end

--- Game thread only.
function LookPickLog.Set(on)
    if on and not _timer then
        _last, _said = {}, {}
        _timer = Cron.Every(TICK, step, { name = 'lookpick:log' })
        print('[NCN][lookpick] on')
    elseif not on and _timer then
        Cron.Halt(_timer)
        _timer = nil
        print('[NCN][lookpick] off')
    end
end

Lifecycle.OnDeactivate(function() _last = {} end)   -- ids repeat across saves: a new world starts clean

return LookPickLog
