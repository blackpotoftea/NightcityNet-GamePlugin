--[[
debug/AnimTarget.lua -- WHO the animation controls act on, and the mode lists they offer.

Shared because three panels (Anim, AnimSpots, and the live cache in Bridge) must resolve the same
body; two copies of this judgement is exactly the bug class this codebase keeps paying for.
Game thread only -- every branch is a game call.
]]

local AnimTarget = {}

local Party = require('npc/Party')
local _AIControl

-- The vehicle sample, on the GAME thread. Deliberately NOT folded into _refreshLive: that function
-- has early returns (no NPC targeted -> return), and the nearest car has nothing to do with whether
-- V is looking at anybody. Hanging this off the end of it would make the car quietly stop updating
-- the moment you look away from Panam -- a bug that would read as "the detection is flaky".
-- WHO THE ANIMATION BUTTONS ACT ON.
--
-- It used to be one thing: the spawned Panam copy, hardwired. That made sense when a copy was the
-- only NPC we could reliably command, and it stopped making sense the moment there was a party --
-- the buttons did nothing for anybody else, which reads as "animations are broken" rather than
-- "animations are pointed somewhere else".
--
-- Resolution order, most specific first. GAME THREAD ONLY: every branch is a game call.
--   1. whoever you are aiming at   -- the same target every other control in this menu uses
--   2. the first party member with a body -- so it works with nobody in the crosshair
--   3. the Panam copy              -- the original behaviour, kept as the last resort
local function animTargetNpc()
    -- Bodies.LastAimed, NOT LookedAt. The look-at pick is a native proximity query with sight rays,
    -- and this is sampled at 4Hz to draw one line of text. LastAimed is the cached ref every other
    -- control in this menu already acts on, so this is both free and more consistent.
    local npc = require('identity/Bodies').LastAimed()
    if IsDefined(npc) then return npc, 'look-at' end

    for _, m in ipairs(Party.List()) do
        local body = Party.BodyOf(m.npcId)
        if IsDefined(body) then
            return body, 'party: ' .. ((m.name ~= '' and m.name) or m.npcId)
        end
    end

    local cid = _AIControl and _AIControl.GetCopyId and _AIControl.GetCopyId('panam')
    if cid then
        local n
        pcall(function() n = Game.FindEntityByID(cid) end)
        if IsDefined(n) then return n, 'Panam copy' end
    end
    return nil, 'nobody'
end

-- WHO is in a paired animation: two NPCs, or V and the NPC you aim at. Not which side -- the cast
-- picks that (NCN.ReadCast), so "NPC + V" was the same pair as "V + NPC".
local ANIM_PAIR_MODES = { 'NPC + NPC', 'V + NPC' }
-- WHERE V WATCHES FROM.
--   locked     the takedown feel -- the camera rides the animation. Only bites when V is an actor.
--   free look  the personal-link flavour: V can look around from their own head.
--   orbit      a separate camera entity circling the pair. When V is NOT performing (a stand-in is
--              playing their half) this also PARKS V, or the player camera fights ours for the view
--              -- which is the "the orbit did nothing and I could just walk around" case.
--   roam       the same camera, but V keeps control: walk around the scene while it plays.
local ANIM_CAM_MODES = { 'locked', 'free look', 'orbit', 'roam' }
-- How wide an authored offset reaches. Most specific wins at play time, so a spot-level value
-- overrides the kind, which overrides the animation's own default.
local ANIM_SCOPES = { 'this spot only', 'this kind', 'everywhere' }
-- WHERE it happens, overriding the manifest. 'auto' = whatever the action itself says (a lying pose
-- looks for a bed, a standing one plays in place); the rest force it. AnimLibrary.PlaceKinds() is
-- the library-side list -- keep the two in step when a kind is added there.
local ANIM_PLACES     = { 'auto (manifest)', 'in place', 'bed', 'shower' }
local ANIM_PLACE_ARG  = { 'auto', 'here', 'bed', 'shower' }   -- 'auto' -> pass nil
local function animPlaceArg(idx)
    local v = ANIM_PLACE_ARG[idx or 1]
    if v == 'auto' then return nil end
    return v
end

--- A SECOND actor for a synced animation. A paired animation needs a BODY, not a relationship: any
--- NPC can be either half, so this widens outward rather than insisting on the party --
---   party member != lead  ->  whoever V last looked at  ->  the nearest NPC  ->  the Panam copy.
--- (the copy is what the two-actor buttons used to assume outright).
local function animPartnerNpc(lead)
    local leadHash
    if IsDefined(lead) then pcall(function() leadHash = lead:GetEntityID().hash end) end
    local function isLead(n)
        if not IsDefined(n) then return true end
        local h; pcall(function() h = n:GetEntityID().hash end)
        return h ~= nil and h == leadHash
    end

    local leadId
    if IsDefined(lead) then pcall(function() leadId = Party.NpcIdOf(lead) end) end
    for _, m in ipairs(Party.List()) do
        if m.npcId ~= leadId then
            local body = Party.BodyOf(m.npcId)
            if IsDefined(body) and not isLead(body) then
                return body, (m.name ~= '' and m.name) or m.npcId
            end
        end
    end

    -- Nobody in the party: any nearby stranger will do.
    local look = require('identity/Bodies').LastAimed()
    if IsDefined(look) and not isLead(look) then return look, 'look-at NPC' end

    local nearest, nd
    pcall(function()
        local player = Game.GetPlayer()
        local ppos = player:GetWorldPosition()
        for _, t in pairs(player:GetEntitiesAroundObject(12.0, Game['TSF_NPC;']()) or {}) do
            if IsDefined(t) and t:IsNPC() and not isLead(t) then
                local d = Vector4.Distance(t:GetWorldPosition(), ppos)
                if not nd or d < nd then nearest, nd = t, d end
            end
        end
    end)
    if IsDefined(nearest) then return nearest, ('nearest NPC (%.1fm)'):format(nd or 0) end

    local cid = _AIControl and _AIControl.GetCopyId and _AIControl.GetCopyId('panam')
    if cid then
        local n
        pcall(function() n = Game.FindEntityByID(cid) end)
        if IsDefined(n) and not isLead(n) then return n, 'Panam copy' end
    end
    return nil, nil
end

AnimTarget.animTargetNpc, AnimTarget.animPartnerNpc = animTargetNpc, animPartnerNpc
AnimTarget.animPlaceArg = animPlaceArg
AnimTarget.PAIR_MODES, AnimTarget.CAM_MODES = ANIM_PAIR_MODES, ANIM_CAM_MODES
AnimTarget.SCOPES, AnimTarget.PLACES = ANIM_SCOPES, ANIM_PLACES

function AnimTarget.Init(d)
    _AIControl = d.AIControl
end

return AnimTarget
