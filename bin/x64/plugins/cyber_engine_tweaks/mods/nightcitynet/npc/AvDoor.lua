--[[
npc/AvDoor.lua -- "Get in" at an AV of ours, "Get out" sitting in one: a prompt in the game's own choice list.

V cannot board an AV on foot (research/av-seating-and-flight.md §7: something blocks V at the door), so the AVs we
spawn offer their own. What V can do is the DLL's answer (NCN.ReadAvDoor); getting in and out is the DLL's too
(NCN.BoardAv / AlightAv, docs/design/av-flight.md). This module only shows the prompt: phone/ChoiceHub is CET's
dialogue widget, which nothing native can draw. It never shows over the NPC menu, which shares the hub.
]]

local AvDoor = {}

local _hub, _menu, _nat
local _shown = nil     -- {can, eid, id} of the prompt we put up (id = ChoiceHub.ShownId); nil = none of ours
local _since = 0

function AvDoor.Init(deps)
    _hub, _menu, _nat = deps.ChoiceHub, deps.NpcMenu, deps.NCN
end

-- The hub up is still ours: the NPC menu takes it over on the same press that picks our leaf.
local function ours()
    return _shown ~= nil and _hub.ShownId() == _shown.id
end

local function hide()
    if ours() then _hub.Hide() end
    _shown = nil
end

local function act(can, eid)
    local r, why
    if can == 'board' then r, why = _nat.BoardAv(eid, 'V') else r, why = _nat.AlightAv(eid, 'V') end
    if not r or not r.ok then
        print(('[NCN][av] V %s: %s'):format(can == 'board' and 'not in' or 'not out', tostring(r and r.why or why)))
    end
end

--- Behind the session gate, four times a second: the prompt follows what the DLL says V can do.
function AvDoor.Tick(dt)
    _since = _since + (tonumber(dt) or 0)
    if _since < 0.25 then return end
    _since = 0
    local r = _nat and _nat.ReadAvDoor and _nat.ReadAvDoor() or nil
    local can, eid = r and r.can or '', r and r.eid or ''
    if can == '' or (_menu and _menu.IsOpen()) then return hide() end
    if ours() and _shown.can == can and _shown.eid == eid then return end
    if _hub.IsShown() and not ours() then return end   -- somebody else's hub is up
    local label = can == 'board' and 'Get in' or 'Get out'
    local ok = _hub.Show('AV', { { label = label, callback = function() act(can, eid) end } })
    _shown = ok and { can = can, eid = eid, id = _hub.ShownId() } or nil
end

--- The world is going down: forget the prompt (the hub's own Reset clears the widget's side).
function AvDoor.Reset()
    _shown, _since = nil, 0
end

return AvDoor
