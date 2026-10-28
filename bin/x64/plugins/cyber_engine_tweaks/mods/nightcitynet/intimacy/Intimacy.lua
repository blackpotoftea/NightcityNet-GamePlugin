--[[
intimacy/Intimacy.lua -- the DOOR onto the DLL's intimacy model (native/src/intimacy/; intimacy-system.md §5.3-§5.4).
The model, the faces, the frame clock, the HUD card and an `ended` releasing its scene are all native
(rtti/Natives_IntimacyTick.cpp). This file is what the panel reads, keyed on the scene record's integer id.
]]

local Intimacy = {}

local NCN = require('NCNNatives')
local _Scene
local _hud = true   -- the switch as last read or written: the panel draws from it, and onDraw may not call a native

function Intimacy.Init(deps)
    _Scene = (deps or {}).Scene
    _hud = NCN.ReadIntimacyHud()
end

function Intimacy.HudEnabled() return _hud end
--- Game thread only (the panel queues it): the DLL's tick reads the same switch.
function Intimacy.SetHud(on)
    _hud = NCN.WriteIntimacyHud(on == true)
    return _hud
end

--- The live scene's state, or nil. Asks the record for the ids rather than tracking one here.
function Intimacy.State()
    if not _Scene then return nil end
    for _, s in pairs(_Scene.All()) do
        local st = NCN.IntimacyGet(s.id)
        if st then return st end
    end
    return nil
end

function Intimacy.Status() return (NCN.IntimacyStatus and NCN.IntimacyStatus()) or 'intimacy: not wired' end

--- A push from outside the pose: a compliment, a touch, a drug. Returns ok.
function Intimacy.Nudge(npcId, delta, why)
    if not npcId then return false end
    return NCN.IntimacyNudge(npcId, delta, why or 'manual')
end

return Intimacy
