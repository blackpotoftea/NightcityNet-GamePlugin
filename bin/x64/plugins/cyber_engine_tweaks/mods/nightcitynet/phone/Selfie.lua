--[[
phone/Selfie.lua -- [ACTION: Selfie]: the DLL decides whether it may be offered, studio or where they stand, the
packet and the composition (phone/SelfiePlan, rtti/Natives_Selfie.cpp, docs/design/selfie-native.md). What stays
here is what C++ cannot do yet: hand the picture its `selfie` event asks for to the DLL's shoot (NCN.StartShoot)
and send it (Actions).
]]

local Selfie = {}

local Deps = require('Deps')

local NCN, Actions, ActionArgs, Bodies

local function say(s) print('[NCN][selfie] ' .. tostring(s)) end

--- May this person be offered `Selfie` on this channel? (npcId, 'sms'|'call') -> bool, why.
function Selfie.Offerable(npcId, method) return NCN.CheckSelfieOffer(npcId, method) end

--- Compose a selfie for `npcId`. `body` is optional (an SMS from across town has none); `asked` overrides V's words
--- for the turn (the Phone panel's scenarios). -> started, why.
function Selfie.Request(npcId, requestId, body, method, asked)
    -- What they answered before deciding on a picture: ActionArgs holds the turn's spoken lines.
    local said = ''
    if ActionArgs and ActionArgs.SpokenFor then
        local okS, s = pcall(ActionArgs.SpokenFor, requestId)
        if not okS then say('SpokenFor threw: ' .. tostring(s)) elseif type(s) == 'string' then said = s end
    end
    return NCN.StartSelfie(npcId, requestId, method or 'sms', body, said, asked)
end

--- The `selfie` event (core/SelfieComposer.cpp Emit): the DLL turns it into a shot, this shoots it and sends it.
function Selfie.OnEvent(ev)
    if type(ev) ~= 'table' or ev.type ~= 'selfie' then return false end
    local npcId = tostring(ev.npcId or '')
    local shot, why = NCN.TakeSelfieShot(ev)
    if not shot then
        say(npcId .. ': ' .. tostring(why))
        return true
    end
    local body
    if type(shot.eid) == 'string' and shot.eid ~= '' then
        local epoch = NCN.SessionEpoch()
        body = Bodies.FromNative(shot.eid, epoch, epoch)
    end
    if shot.world and not IsDefined(body) then
        say(npcId .. ': dropped -- composed to be filmed where they stand, and the body would not resolve')
        return true
    end
    local req, text = shot.req, tostring(shot.req.text or '')
    req.text = nil
    req.body = shot.world and body or nil
    local token, why = NCN.StartShoot(req, function(ok, pathOrWhy)
        if not ok then
            say(('%s: the shoot failed -- %s'):format(npcId, tostring(pathOrWhy)))
            return
        end
        local sent = Actions.SendPhoto(body, npcId, text, pathOrWhy)
        if not sent then say(('%s: the photo was taken (%s) and could not be sent'):format(npcId, tostring(pathOrWhy))) end
    end)
    if not token then
        say(('%s: the shoot was refused (%s) -- the composed picture is dropped'):format(npcId, tostring(why)))
    end
    return true
end

--- The Phone panel's test toggle: the packet says familiar/warm/lovers whatever the relationship reads. Session-only.
-- Before Init (the panel can draw first) there is no door: the toggle reads off and a set is said, not dropped.
function Selfie.SetIgnoreRelationship(on)
    if not NCN then say('ignore relationship: not initialised yet'); return end
    NCN.WriteSelfieIgnoreRel(on == true)
end
function Selfie.IgnoresRelationship()
    if not NCN then return false end
    return NCN.ReadSelfieIgnoreRel() == true
end

function Selfie.Init(d)
    d = d or {}
    Deps.Check('Selfie', d, {
        NCN     = { 'CheckSelfieOffer', 'StartSelfie', 'TakeSelfieShot', 'WriteSelfieIgnoreRel',
                    'ReadSelfieIgnoreRel', 'SessionEpoch', 'StartShoot' },
        Actions = { 'SendPhoto' },
        Bodies  = { 'FromNative' },
    })
    NCN, Actions, ActionArgs, Bodies = d.NCN, d.Actions, d.ActionArgs, d.Bodies
end

return Selfie
