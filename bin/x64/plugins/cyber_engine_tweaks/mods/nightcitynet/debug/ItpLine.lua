--[[
debug/ItpLine.lua -- one line under the Anim tab's camera picker: what Immersive Third Person is doing and what it
said to our orbit's lease (NCN.ReadItp; docs/design/itp-camera-lease.md). Draw runs on the render thread, so the
read is queued onto the game thread through Bridge's pending queue, once a second, and Draw shows the last answer.
]]

local ItpLine = {}

local NCN = require('NCNNatives')

local EVERY = 1.0
local STATUS = { [2] = 'effective', [1] = 'shadowed', [0] = 'lapsed / released', [-1] = 'wall',
                 [-2] = 'bad arguments', [-3] = 'API Access off', [-4] = 'full', [-5] = 'ITP not ready',
                 [-6] = 'blocked', [-100] = 'not installed', [-101] = 'could not ask' }

local _text  = 'ITP: not read yet'
local _asked = -EVERY

local function word(b, on, off)
    if b == nil then return '?' end
    return b and on or off
end

local function refresh()
    local t, why = NCN.ReadItp()
    if not t then
        _text = 'ITP: unreadable -- ' .. tostring(why)
        return
    end
    if not t.known then _text = 'ITP: not read yet'; return end
    if not t.installed then _text = 'ITP: not installed'; return end
    local s = ('ITP API %s | API Access %s | %s | override %s | scenes in TPP %s'):format(
        tostring(t.apiLevel), word(t.apiAccess, 'on', 'OFF'), tostring(t.perspective or '?'),
        tostring(t.override or '?'), word(t.sceneTpp, 'on', 'off'))
    if t.ready == false then s = s .. ' | not answering' end
    if type(t.lease) == 'table' then
        local st = tonumber(t.lease.status)
        s = s .. ('\nour lease: %s -> %s'):format(tostring(t.lease.op), STATUS[st] or tostring(st))
        if t.lease.why and t.lease.why ~= '' then s = s .. ' (' .. tostring(t.lease.why) .. ')' end
    end
    _text = s
end

--- Render thread: draws the last read, and queues the next one onto `pending` (Bridge.pending) once a second.
function ItpLine.Draw(pending)
    local now = os.clock()
    if now - _asked >= EVERY then
        _asked = now
        pending[#pending + 1] = refresh
    end
    ImGui.TextDisabled(_text)
end

return ItpLine
