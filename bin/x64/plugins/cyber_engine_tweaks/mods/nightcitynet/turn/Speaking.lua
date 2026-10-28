--[[
turn/Speaking.lua — WHO IS STILL TALKING, and the three different ways of stopping them.

LIFTED OUT OF init.lua, where the slot and its four verbs sat among forty other things. They are one
concern: a single turn that is still making sound while something else wants the floor. The three
verbs read almost identically and mean completely different things, which is exactly the shape that
gets one of them called in the wrong place.

    Cancel    stop it dead        a scene, a teardown, a hang-up. Not V.
    Interrupt let the sentence LAND, drop the backlog     V talking over them.
    Forget    let go, stop nothing                        native decides whether it ends.

WHY THREE. A cut mid-word reads as a bug; a cut at a sentence boundary reads as an interruption. And
when a new turn for the SAME NPC supersedes the old one inside Brain, charging a stop here too
produced two stops per barge-in.

FORGET STOPS NOTHING. The turn is still whatever native makes it: superseded when V's send was for
the same NPC, still talking when it was for somebody else.

WHY THE SLOT IS HELD RATHER THAN FORGOTTEN AT OPEN. Opening the text box must not cut anyone off:
CancelTurn stops the TTS and the audio device, so backing out with Esc used to cost a sentence. The
interrupt is charged when V actually SPEAKS -- typing at submit, mic at the press. Safe because a
turn is inert until its text arrives: StartTurn only files the request and PushUserText is what
enqueues RunTurn, so two live turns can never both play.
--]]

local Speaking = {}

local NCN, OnCancel, ClearCaptions

--- Injected, never required: this has to be drivable by a test with no DLL and no game.
--- `OnCancel(npcId)` reaches dependants of a turn this module stops; `ClearCaptions({npcId})` takes a
--- silenced speaker's captions down, queued ones included.
function Speaking.Init(d)
    d = d or {}
    NCN      = d.NCN
    OnCancel = d.OnCancel
    ClearCaptions = d.ClearCaptions
end

--- { id, npcId } or nil. The npcId is read from native at Set, while the turn is certainly live.
local _slot = nil

local function cancelled(npcId)
    if OnCancel and type(npcId) == 'string' and npcId ~= '' then OnCancel(npcId) end
end

--- Who is holding the floor, or nil. For a caller that needs the id rather than a verb.
function Speaking.Id() return _slot and _slot.id or nil end
function Speaking.Any() return _slot ~= nil end

--- This turn is now the one still talking. Replaces whatever was there WITHOUT stopping it -- the
--- caller decides that, because the three verbs are not interchangeable.
function Speaking.Set(id)
    if id == nil then _slot = nil; return end
    local npcId = NCN and NCN.ReadTurnNpcId and NCN.ReadTurnNpcId(id) or nil
    _slot = { id = id, npcId = npcId }
end

--- CUT THEM OFF. A scene claiming the room, or the session going away -- the last matters most,
--- since the slot holds an ENTITY and a handle from a dead session is an uncatchable AV.
---@return boolean stopped
function Speaking.Cancel()
    if not _slot then return false end
    cancelled(_slot.npcId)
    NCN.CancelTurn(_slot.id)
    _slot = nil
    return true
end

--- V TALKED OVER THEM. The sentence in flight LANDS and only the backlog is dropped.
---@return boolean stopped
function Speaking.Interrupt()
    if not _slot then return false end
    cancelled(_slot.npcId)
    NCN.InterruptTurn(_slot.id)
    _slot = nil
    return true
end

--- LET GO WITHOUT STOPPING ANYTHING: the slot only. Native owns whether that turn ends, and says so
--- with `turnEnd` or `done`. The most-travelled of the three: every typed reply hits it.
---@return boolean released
function Speaking.Forget()
    if not _slot then return false end
    _slot = nil
    return true
end

--- STOP ONE SPEAKER, whose body just died, was choked out or left: their face, every live turn of
--- theirs, and what is already playing. Others in the room keep talking.
---@return integer cancelled  live turns that matched; 0 is ordinary (already finished)
function Speaking.SilenceFor(npcId)
    if type(npcId) ~= 'string' or npcId == '' or not NCN then return 0 end
    cancelled(npcId)
    if _slot and _slot.npcId == npcId then _slot = nil end
    local n = NCN.CancelRoomTurnsFor(npcId)   -- not their texts or calls with V: those are not in the room
    NCN.StopVoiceFor(npcId)
    -- The voice stops dead, so the lines it will never say must not caption on (2026-10-01: two did).
    if ClearCaptions then ClearCaptions({ npcId }) end
    return n
end

--- Tests only.
function Speaking.__reset() _slot = nil end

return Speaking
