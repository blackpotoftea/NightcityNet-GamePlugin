--[[
intimacy/Consent.lua -- the DOOR onto the DLL's consent (intimacy/Consent, rtti/Natives_Consent.cpp; intimacy-system.md
§8). CAN this happen, not whether anybody wants it: wanting is the character's judgement, made in their own prompt.
The DLL answers what the world makes impossible -- dead, mid-fight, already in a scene, a quest scene has them, no
scene free -- and, when the target is another NPC, that person's own say. This file turns handles into eids.
]]

local Consent = {}

local Eid = require('identity/Eid')
local NCN = require('NCNNatives')

local function eidOf(body)
    local e = IsDefined(body) and Eid.Norm(Eid.Of(body) or '') or nil
    return (e ~= nil and e ~= '') and e or nil
end

--- ONE BODY'S OWN RUNGS -> ok, why. The same check the scene run makes before it touches anybody.
function Consent.BodyFree(who)
    local eid = eidOf(who)
    if not eid then return false, 'they have no body' end
    local why = NCN.CheckBodyFree(eid)
    if why == nil then return false, 'could not ask whether a scene may have them' end
    if why ~= '' then return false, why end
    return true
end

--- HARD only -> ok, why: both bodies free and a scene free to begin. Asked before the verb is offered.
function Consent.CanPhysically(actor, target)
    if not (IsDefined(actor) and IsDefined(target)) then return false, 'one of them has no body' end
    local t, why = NCN.CheckConsent(eidOf(actor), eidOf(target), { physicalOnly = true })
    if not t then return false, 'could not ask whether a scene can start: ' .. tostring(why) end
    return t.ok == true, (t.why ~= '' and t.why) or nil
end

--- The whole gate -> ok, why, tier ('hard' the world, 'soft' the third party). opts: targetIsPlayer, actorId,
--- actorName, targetId, targetName.
function Consent.Offer(actor, target, opts)
    opts = opts or {}
    if not (IsDefined(actor) and IsDefined(target)) then return false, 'one of them has no body', 'hard' end
    local t, why = NCN.CheckConsent(eidOf(actor), eidOf(target), {
        targetIsPlayer = opts.targetIsPlayer == true, actorId = opts.actorId, actorName = opts.actorName,
        targetId = opts.targetId, targetName = opts.targetName,
    })
    if not t then return false, 'could not ask whether a scene can start: ' .. tostring(why), 'hard' end
    if t.ok == true then return true, nil, nil end
    return false, t.why, t.tier
end

function Consent.Init() end

return Consent
