--[[
turn/EventRoute.lua — what to do with one event off NCN.PollEvents, decided in one place.

WHY THIS IS NOT A LINE IN init.lua ANY MORE. The gate used to be:

    if ev.requestId == nil and not TURNLESS_EVENTS[ev.type] then trace-drop end

with `TURNLESS_EVENTS = { lineStart = true }` -- a one-entry hardcoded set. Three things were wrong
with it, and only the first was known:

  1. A NEW TURNLESS TYPE LOOKED EXACTLY LIKE AN UNWIRED HANDLER. Both produce silence, and the drop
     was `Log.Trace`, which is file-only. That cost a round trip on 2026-08-23.

  2. THE RULE ASKED THE WRONG QUESTION, and native was already working around it. `GameMaster::Emit`
     sets `requestId = 0` with the comment "a decision is not a turn"; `ActionResolver` does the same
     and says why out loud -- "the dispatcher drops an event with no requestId, so inventing one here
     would silently strand the pick". Two emitters lying to a gate is the gate being wrong, not the
     emitters. A type either belongs to a turn or it does not, and that is a property of the TYPE.

  3. AN UNKNOWN TYPE WAS INDISTINGUISHABLE FROM A DROPPED ONE. A type native emits and Lua has never
     heard of is a wiring bug -- the one thing here that should be loud.

So the answer is declared per type, and the module is PURE: no globals, no game calls, no engine. It
decides; init.lua acts.

ADDING A TYPE IS ONE LINE HERE. If you add a native event and forget, you get a named warning on the
first one that arrives rather than silence -- which is the whole point.
]]

local EventRoute = {}

-- `turn`   this event is ABOUT one turn and carries its requestId. Without one there is nothing to
--          apply it to, so it is dropped (traced, not warned -- a stale turn is ordinary).
-- `ignore` a type we KNOW about and deliberately do nothing with. Telemetry the browser panel reads
--          off the same queue. Not a bug, not a warning, and saying so here is what stops somebody
--          "fixing" it later.
local TYPES = {
    -- ---- the turn pipeline: every one of these names the turn it belongs to -------------------
    transcript = { turn = true },   -- STT: what V said out loud
    choice     = { turn = true },   -- what V said over a vanilla menu, matched and picked or not
    thinking   = { turn = true },   -- the model started
    addressee  = { turn = true },   -- who this line is aimed at, in a multi-party scene
    subtitle   = { turn = true },   -- a streamed sentence, as text
    speak      = { turn = true },   -- ...and as audio
    narration  = { turn = true },   -- [NARRATION: ...] split out of the reply
    emotion    = { turn = true },   -- the facial overlay for the line being spoken
    action     = { turn = true },   -- [ACTION: ...] resolved to a verb
    done       = { turn = true },   -- the turn finished
    error      = { turn = true },   -- ...or did not
    turnEnd    = { turn = true },   -- native let the turn go, however it ended: the only word a cancel,
                                    -- a barge-in or an abandoned box ever sends

    -- ---- turnless: real events that belong to no turn -----------------------------------------
    -- audioDone and voice are emitted BOTH ways -- Brain with a live requestId, AudioOut and
    -- VoiceProvisioner with 0 or none -- so neither may require one.
    audioDone  = { turn = false },  -- a clip finished playing
    voice      = { turn = false },  -- a clone/provision stage changed
    lineStart  = { turn = false },  -- a queued line began, keyed on npcId not a turn
    playerLineStart = { turn = false },  -- V's own clip began; the DLL's caption queue takes it off the sink
    gm         = { turn = false },  -- the game master picked somebody. "A decision is not a turn."
    resolved   = { turn = false },  -- phase two of an action, seconds after the turn that asked
    selfie     = { turn = false },  -- phase two of a selfie: the five picks and the line (phone/Selfie.lua)
    fightEnded = { turn = false },  -- an Attack fight was taken back: the gun goes away (npc-attack.md §6)
    aimLook    = { turn = false },  -- a native standoff's gun went up or down: a follower faces V (npc-weapon-aim.md §4.2)
    double     = { turn = false },  -- V's stand-in arrived or never will (rtti/Natives_AnimDouble.cpp)
    approach   = { turn = false },  -- somebody came within earshot of V: one of ours turns to look (native-ring.md)
    greet      = { turn = false },  -- the ring decided one of ours says hello; Lua starts the turn (npc-greetings.md)
    ['orders.done'] = { turn = false },  -- a native AI order list ended; its caller's onDone runs (order-queue-native.md)
    ['pose.run']    = { turn = false },  -- a pose's native run ended (anim/PoseRun); its caller's onDone runs
    ['call.foreign'] = { turn = false }, -- the DLL joined or adopted V's vanilla dial; Call.OnForeign opens the talk
    ['studio']      = { turn = false },  -- the native holo studio is ready or never will be (vision/Studio)
    ['shoot']       = { turn = false },  -- one native picture ended (vision/Shoot); its caller's done runs
    ['ctx.built']   = { turn = false },  -- an in-person context landed over its frames; its turn starts
    ['scene.play']  = { turn = false },  -- a paired scene run's word (anim/ScenePlay); its caller's report hears it
    ['car.phantom'] = { turn = false },  -- the car ride asked a phantom out of a seat; Johnny goes (car-ride-native.md)
    modevent   = { turn = false },  -- what other mods hear of a scene; CET listeners run (mod-events.md)
    travel     = { turn = false },  -- the native travel tick: a body to make near V, or a journey it ended (npc-journey-legs.md §8)
    embody     = { turn = false },  -- the DLL released a body of ours, or it has gone (npc-journey-legs.md step 5b)
    locator    = { turn = false },  -- the locator sweep handed our copy over to the scene body (locator-native.md §3)
    routine    = { turn = false },  -- what the native routine tick fired this frame (routine-tick-native.md)
    convoEnd   = { turn = false },  -- a conversation with V is over; Lua leaves the mode (conversation-end.md)
    vcombat    = { turn = false },  -- V's combat values moved; the DLL owns the fight flag (npc-state.md)
    follow     = { turn = false },  -- tick:follow lets go of a member whose body left the world (follow-native.md §5)
    reaction   = { turn = false },  -- a reaction group ran out its window: Lua raises the one turn (event-reactions.md §3.5)
    puppet     = { turn = false },  -- a body died or went unresponsive: silence it, or let a permadead go (native-first.md §6.1)
    copy       = { turn = false },  -- a native copy release finished: retirement watch and cleanup (carried-to-native.md §5b C2b)
    carried    = { turn = false },  -- a carried person to rebuild, hold or give up on (carried-to-native.md §5b C5)
    ft         = { turn = false },  -- a fast travel's follower to rebuild or let go (fast-travel-native.md §3)
    generic_look = { turn = false },  -- a look built from a live body, spawned or not (generic-npc.md §9.1)
    generic_person = { turn = false },  -- a kept person's look kept on their row, or why not (generic-npc.md §9.3)
    generic_wear = { turn = false },  -- V's items worn in a body's slots: which slots hold them (generic-npc.md §9.7)
    -- ---- known, and not ours ------------------------------------------------------------------
    bg         = { turn = false, ignore = true },   -- background task telemetry -> the panel's feed
}

--- What should the dispatcher DO with this event?
---
--- Returns one of:
---   'handle'  -- run the type switch
---   'ignore'  -- a known type we do nothing with; say nothing
---   'noturn'  -- turn-scoped, but it names no turn. Trace it: ordinary, and occasionally a clue
---   'unknown' -- nobody declared this type. LOUD: it is a wiring bug, not a quiet frame
---
--- `hasRequestId` is a boolean rather than the value, so the caller owns what "present" means --
--- native emits 0 for several turnless types, and 0 is a legitimate id-shaped answer, not an absence.
function EventRoute.Decide(evType, hasRequestId)
    if type(evType) ~= 'string' or evType == '' then return 'unknown' end
    local t = TYPES[evType]
    if t == nil then return 'unknown' end
    if t.ignore then return 'ignore' end
    if t.turn and not hasRequestId then return 'noturn' end
    return 'handle'
end

--- Every declared type. For the test that asserts this table and init.lua's switch agree -- a type
--- declared here with no branch is a handler somebody forgot to write, and a branch with no entry
--- here is dropped as 'unknown' at runtime.
function EventRoute.Names()
    local out = {}
    for k in pairs(TYPES) do out[#out + 1] = k end
    table.sort(out)
    return out
end

--- Does this type belong to a turn? Exposed for the same reason: so a test can check the two native
--- emitters that fake `requestId = 0` are declared turnless here rather than relying on the fake.
function EventRoute.IsTurnScoped(evType)
    local t = TYPES[evType]
    return (t ~= nil) and (t.turn == true) or false
end

--- THE GAME MASTER'S `gm` EVENT, read: (npcId, topic, toName, toId, act), or nil for nothing to
--- dispatch. Speak, Text and Call -- native offers nothing else, so another verb is a moved contract and
--- is said. A Speak's target is the NAME the digest rendered them under (`toName`); an id with no name
--- is aimed at V and said, never at a string nobody answers to. `say` is the logger (print).
function EventRoute.GmWant(ev, say)
    say = say or function() end
    if type(ev) ~= 'table' or ev.act == nil or ev.act == 'None' then return nil end
    local act = ev.act
    if act ~= 'Speak' and act ~= 'Text' and act ~= 'Call' then
        say('[NightCityNet][gm] ignoring act "' .. tostring(act) .. '" -- only Speak, Text and Call dispatch')
        return nil
    end
    if type(ev.npcId) ~= 'string' or ev.npcId == '' then return nil end
    local topic = tostring(ev.topic or '')
    -- A text or a call is always to V: there is nobody else on the other end of V's phone.
    if act ~= 'Speak' then return ev.npcId, topic, 'V', nil, act end
    local to = (type(ev.to) == 'string') and ev.to or ''
    if to == '' or to == 'V' then return ev.npcId, topic, 'V', nil, act end
    if type(ev.toName) ~= 'string' or ev.toName == '' then
        say('[NightCityNet][gm] target "' .. to .. '" is not on this digest -- aiming at V')
        return ev.npcId, topic, 'V', nil, act
    end
    return ev.npcId, topic, ev.toName, to, act
end

return EventRoute
