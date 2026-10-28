-- npc/WeaponAim.lua -- a body holds its drawn gun on one target: the native aim, and a follower's follow
-- facing that target instead of V (docs/design/npc-weapon-aim.md §4.2).

local WeaponAim = {}

local function eidOf(body)
    local ok, eid = pcall(function() return require('identity/Eid').Of(body) end)
    return ok and eid or nil
end

--- -> ok, why. Refused (nothing changed) when the native will not take it: no gun drawn, a weapon kind
--- with no measured limits, no body.
function WeaponAim.Hold(npc, target)
    if not (IsDefined(npc) and IsDefined(target)) then return false, 'no body or no target' end
    local ok, why = require('NCNNatives').WriteWeaponAim(eidOf(npc), eidOf(target))
    if not ok then return false, why end
    local _, follow = require('npc/AIControl').SetFollowLookAt(npc, target)
    return true, follow
end

--- -> was one held.
function WeaponAim.Lower(npc)
    if not IsDefined(npc) then return false end
    local was = require('NCNNatives').ClearWeaponAim(eidOf(npc))
    require('npc/AIControl').SetFollowLookAt(npc, nil)
    return was == true
end

return WeaponAim
