--[[
phone/Call.lua — the voice-call channel: V and an NPC talk on the phone.

  OUT   Ring  (NPC -> V, they ring and V picks up)   Dial (V -> NPC, we time the far end answering)
  IN    Reply (V types over the live call HUD)
  END   they hang up ([ACTION: EndConversation]), V hangs up (the phone key), the line dies, a load.

A call turn is an SMS turn that is HEARD: NCN.BuildPhoneContext(..., 'call') sets
input.method="call", which native-side keeps TTS and the `subtitle` event and drops the narration.
There is no entity anywhere in it -- a caller is a journal contact, not a body -- and that is the
source of every trap in here. Three face-to-face behaviours must NOT follow a call, all keyed on
IsTurn():

  * submit-time re-targeting  -- would pick a bystander within 12m and answer as THEM.
  * the voice target          -- would spatialize their voice onto a passer-by's head, jaw and all.
  * the caption               -- with no body the overhead bubble declines and the line falls back to
                                 the centre-screen banner, which reads as somebody in the room. The
                                 `subtitle` EVENT still fires: it is the "they spoke" edge the GM
                                 cooldown, name disclosure and the reply buffers hang off, and only
                                 the drawing of it is gated (init.lua, the `subtitle` handler).

The reds half (reds/NCNCall.reds) owns the game side: it queues questTriggerCallRequest, draws the
hang-up card, and exposes the three reads this module polls -- TakeAnswered (a latch), IsLive (the
BLACKBOARD phase, because the talking fact churns), ClearStale (load-time repair).

Everything runs on the game thread. Injected deps only (Init below); this module reaches for no
sibling directly, so init.lua stays the only place that knows the wiring.

Design + the decompiled call state machine: docs/design/npc-phone-calls.md
]]

local Call = {}

-- Injected (Call.Init). Locals, not globals: CET sandboxes mods and gives no writable _G.
local NCN, ConversationEnd, nextId
local clearSubtitles
local Eid = require('identity/Eid')   -- pure: the bound face's body goes to the DLL by eid
local RingOut = require('phone/RingOut')   -- V dialled somebody asleep: the ring nobody answers
-- Presence, injected: BodyHere(npcId) -> the caller's body when they are standing near V, NoteTurn
-- files it on the turn row. Absent = a call is bodiless, which is what it always was.
local BodyHere, NoteTurn

-- Forward-declared: defined beside Call.HoloCall below, used by Call.Ring above it (the video
-- tier routes through the holocall cast lookup).
local holoFacts
--- Forward-declared for the same reason holoFacts is: BOTH Ring and Dial call it, and a `local
--- function` between them would be out of scope in the earlier one -- resolving to a nil global at
--- runtime, silently, because a Lua local's scope begins after its declaration.
local startVideoTier

--- requestId -> { contactId, name } for turns that are a CALL. Membership is the answer to "is this
--- turn a call", and it is the only one. Carries the NAME because a subtitle can land after the call
--- is torn down, and that late line still has to say who is speaking.
local _turns = {}

--- The call currently up: { contactId, npcId, name, dialledBy }. A call OUTLIVES its turns -- it is
--- the thing that gets hung up, and the thing whose conversation has to be closed afterwards.
--- `dialledBy` is here for the same reason: only the OPENING turn is told who rang, and every later
--- turn has to answer it the same way.
local _active = nil

--- Ringing/connecting, not yet answered: { contactId, dialledBy, answerIn?, grace? }. reds knows the
--- phone was picked up; only Lua knows whose brain to ask, so the two halves meet here.
local _pending = nil

--- A VANILLA holocall WE fired (holo-studio.md 1): { stem, fam, contactId, endFact, live, age,
--- bound, bindTries }. The scene owns the ring, the pickup HUD and the staged lit body; it is a
--- content-free shell that holds the line open, so the CONVERSATION is ours. `byGame`: a call V
--- dialled that a scene answered and we joined (Call.OnForeign) -- no holo_setup edge, no end fact.
local _holoRide = nil
--- Our feed panel is up for the current holo call. It shows the SAME live camera as vanilla's
--- bust; it exists because vanilla's hides under the typing popup and ours -- a dumb inkImage
--- with no context listeners -- is the candidate that survives it. If it does, vanilla's widget
--- gets hidden next and ours becomes THE call video (user call, 2026-08-11).
local _holoView = false
--- The vanilla phone widgets are hidden RIGHT NOW. Its own flag, set only when PhoneHide actually
--- ran (review 2, finding 2: hide and restore gated on different conditions left the whole phone
--- HUD hidden for the session when the view-open threw).
local _holoHid = false

--- OUR video tier (track B): { stem, ready, attached }. The DLL's studio stages our own subject while
--- the line is connecting, and the card attaches on answer reading OUR camera atlas. Voice never
--- waits for any of it: a studio that refuses (no spawn recipe for this character yet) just means
--- a voice call.
---
--- BOTH DIRECTIONS, since 2026-08-14. It began as the dial tier because vanilla never had outgoing
--- video and the ride covered incoming -- but riding vanilla for OUR calls costs the game's global
--- `holo_setup_active` mutex and bumps `holo_<name>_calls_v_start_count`, i.e. an emergent
--- conversation writing into the story's own call bookkeeping. The ride is still reachable per
--- call (see Ride below); it is no longer what an incoming call gets by default.
local _video = nil

--- Should an incoming ring RIDE VANILLA instead of using our studio? Off by default, per the note
--- above. Kept as a switch rather than deleted: for the ~60 characters CDPR staged, the ride gives
--- the real story-outfitted singleton under their lighting, which our copy cannot, and the two can
--- only be judged side by side on the same character.
local _rideVanilla = false

--- The npcId whose face OUR solver is currently driving, or nil. One flag for BOTH bind sites --
--- the dial's own video tier and the vanilla holocall ride -- because the release is shared and a
--- per-tier flag released only one of them. Holds the id rather than a bool so the unbind cannot
--- be aimed at whoever happens to be _active by the time the call ends.
local _faceBound = nil

--- The BODY that id was bound to, kept across an unbind so SetFaceBind can put it back. Without
--- it, re-binding had to re-derive the body from NCN.StudioSubject() -- which is nil on a
--- vanilla holocall ride, whose puppet is the game's and not ours. That made the debug toggle
--- one-way on exactly that path: off worked, on refused forever, and the call lost its TTS mouth
--- for good. Outlives _faceBound on purpose; both die together at End and at the boundary. The body's
--- EID, never the body: the DLL finds and holds it (docs/design/voice-native.md).
local _faceEid = nil

-- Our solver drives this face from the call audio, the voice staying in V's ear. False and said when
-- the DLL refuses (no body for the eid, no id).
local function bindFace(eid)
    if not (_active and eid) then return false end
    local ans, why = NCN.BindSpeaker('face_only', _active.npcId, eid)
    if not ans then print('[NCN][call] face bind refused -- ' .. tostring(why)) end
    return ans ~= nil
end

--- Set when the model emits [ACTION: EndConversation]; consumed on audioDone. The gap between the
--- two is their last sentence still playing, and hanging up inside it cuts the goodbye off mid-word.
--- It also CLOSES THE CALL TO NEW TURNS: observed in-game, V replied while the goodbye was playing,
--- so a turn started on top of an armed hang-up and the disconnect landed in the middle of it.
local _hangUpAfterAudio = nil

-- (`_spoke` lived here: requestIds that had produced at least one `speak`. It existed because
-- audioDone used to mean "the audio queue drained", so a turn that made no sound never emitted one
-- and a hang-up armed on it waited for ever. audioDone is now emitted per TURN -- by the end-of-turn
-- marker, or directly by the brain when there is no audio backend at all -- so exactly one arrives
-- for every completed turn, sound or silence, and the guess is no longer needed. See
-- contracts/IAudioOut.h::EndOfTurn and native/tests/test_audio_turn.cpp case [G].)

--- The "connecting" beat before a dialled NPC answers. It is the only cover for LLM latency on the
--- dial path (an incoming call at least has the player's own answer to hide behind), and it has to
--- stay well inside the game's 8s failsafe -- dial, connect and Start() must all land before it
--- fires, or the call is hung up under us.
local ANSWER_AFTER = 2.0

--- LANE 1: V RANG SOMEONE from the in-game contacts list. The DLL watches that call
--- (phone/CallWatch, call-watch-native.md): the game gets first refusal, a scene answering one of
--- ours is joined, and one nobody answers inside 5.5s is adopted. Call.OnForeign opens the talk.

--- questPhoneCallPhase.StartCall, as NCN_CallPeek reports it.
local PHASE_START = 2

local function parsePeek(s)
    if type(s) ~= 'string' then return nil end
    local p = {}
    for k, v in s:gmatch('([%w_]+)=([^;]*)') do p[k] = v end
    return { mine = p.mine == '1', phase = tonumber(p.phase) or 0,
             player = p.player == '1', contact = p.contact or '' }
end

local function trace(line) NCN.TracePhone(line, 'call') end

--- The phone as the game sees it, one line: the reds state dump, the holocall facts vanilla's
--- interrupt phase reads, and whether V is in combat. Printed at the moments a call can die, so a
--- dead line says which guard bit instead of "the phase just stopped being live".
local function phoneState(when)
    local parts = {}
    if Game and Game.NCN_CallState then
        local ok, st = pcall(Game.NCN_CallState)
        parts[#parts + 1] = ok and tostring(st) or ('state threw: ' .. tostring(st))
    end
    local qs = Game and Game.GetQuestsSystem and Game.GetQuestsSystem()
    if qs then
        for _, f in ipairs({ 'holo_setup_started', 'holo_setup_active', 'holo_interrupt_call',
                             'holo_force_reset', 'holo_reset' }) do
            local okF, v = pcall(function() return qs:GetFactStr(f) end)
            parts[#parts + 1] = f .. '=' .. (okF and tostring(v) or '?')
        end
    end
    local okC, inCombat = pcall(function() return Game.GetPlayer():IsInCombat() end)
    parts[#parts + 1] = 'V.combat=' .. (okC and tostring(inCombat) or '?')
    print('[NCN][phone] [call] state @' .. tostring(when) .. ': ' .. table.concat(parts, '  '))
end

--- WHAT HER EYES ARE DOING. A property of the TURN, so it is set from here rather than guessed by
--- the studio, and it is the one input the autonomous gaze needs: eyes behave measurably
--- differently in each state -- she looks away most while thinking (and UP), least while
--- listening, and blinks most while speaking.
---
---   thinking  the brain has the turn and no audio has started
---   speaking  her line is playing
---   listening the floor is V's
---
--- A silent no-op when no studio is up, so the audio-only call path costs nothing.
---
--- TRACED, because the state is the difference between looking at you and looking away and there
--- is no other way to tell which she is in. Thinking averts 64% of the time by design and
--- listening 14% -- so "she stares off to the side and only sometimes at the lens" is the exact
--- shape of a state that never advanced, and it is indistinguishable on screen from a broken aim.
--- Chased that ambiguity through a whole session with no line in the log to settle it.
local function gaze(state)
    local r, why = NCN.WriteStudio({ gazeState = state })
    -- `gazeState` false means the studio rejected the name; nil means no face is bound YET, which is
    -- normal early on (the state is stored and pushed when the face lands) and not a failure.
    trace('  gaze -> ' .. tostring(state) .. (r and (r.gazeState == false and '  (REFUSED)' or '')
                                                 or ('  (ERROR: ' .. tostring(why) .. ')')))
end

--- Ring/Dial return a status STRING, not a bool -- it carries the reason, which is the point. A
--- refusal is the reds-side guard (no such JournalContact, which would null-deref the HUD), and it
--- means no call was placed: treating any string as success armed a pending call for a phone that
--- never rang.
local function refused(res)
    return type(res) == 'string' and res:sub(1, 7) == 'REFUSED'
end

--- Our video layer, attached when BOTH are true: the call is answered (_active) and the studio
--- reports ready. Either can happen first -- the tick calls this until it attaches, which is what
--- lets an incoming call be picked up in one second and grow its picture a moment later.
local function attachVideo()
    if not (_video and _video.ready and _active) or _video.attached then return end
    -- WHOSE PICTURE IS THIS? The channel alone cannot get these out of step -- every lane sets
    -- `_video.stem` and `_active.contactId` from the same contact id -- so this guard is for the
    -- one thing that CAN: the debug panel's BUILD STUDIO, which starts the service for whatever
    -- name is in its subject box, live call or not. Do that mid-call and the studio is Judy while
    -- the call is Panam; without this, our card opens labelled Panam over Judy's body and
    -- BindFaceOnly drives Panam's TTS through Judy's face.
    --
    -- NOT PINNED BY test_call_holo: producing the mismatch needs the panel, which is outside that
    -- test's surface. Kept anyway -- it costs one comparison, and the failure it blocks is one a
    -- screenshot cannot diagnose.
    if _video.stem ~= _active.contactId then
        trace(('video: NOT attaching -- the studio up is "%s" but this call is "%s". '
               .. 'A studio outlived its call; tear it down.')
              :format(tostring(_video.stem), tostring(_active.contactId)))
        _video.attached = true   -- do not re-report every tick
        return
    end
    _video.attached = true
    local okV = pcall(function()
        if Game.NCN_CallVideoOpen ~= nil then
            trace('video: ' .. Game.NCN_CallVideoOpen(300.0, 80.0, 160.0,
                                                      _active.name or '', true))
        else
            error('NCN_CallVideoOpen missing -- reds needs a FULL restart')
        end
    end)
    _holoView = okV
    if not okV then
        trace('video: card refused -- voice continues without a picture')
        return
    end
    local okH = pcall(function()
        trace('video: hide vanilla -> ' .. Game.NCN_HoloPhoneHide(true))
    end)
    _holoHid = okH
    -- The face: OUR subject, whose id the studio hands us directly -- no resolver hunt.
    local id = NCN.StudioSubject()
    if id then
        local body
        pcall(function() body = Game.FindEntityByID(id) end)
        local eid = IsDefined(body) and Eid.Of(body) or nil
        if eid and bindFace(eid) then
            _faceBound, _faceEid = _active.npcId, eid
            -- ...AND HER EYES. The studio only ever knew the contact stem; the facial runtime is
            -- keyed by npcId, and this is the first moment both a face and an id exist.
            local r, why = NCN.WriteStudio({ face = _active.npcId or '' })
            if not r then trace('video: the studio face not set -- ' .. tostring(why)) end
            trace('video: face bound to our subject -- mouth follows our TTS')
        end
    end
end

--- Bind or drop the facial driver on a LIVE call, without touching the studio or the call itself.
---
--- THE EYE QUESTION, on a button. Our facial solver owns an `eyes` part and an `eyeDirections`
--- muzzle (native/src/facial/FacialSolver.cpp), and the engine's look-at is eye-led -- so on a
--- video call there are two writers on the same bones, and "she isn't looking at us" cannot be
--- attributed by reading either one. Dropping the bind for a moment settles it: if her eyes find
--- the lens with the face unbound, the solver is the one holding them.
---
--- Goes through _faceBound rather than asking the DLL, because Call.End reads that flag to decide
--- whether to unbind -- a toggle that lied to it would leave a bound face on a dead call, or unbind an
--- id we are no longer driving.
function Call.SetFaceBind(on)
    if not _active then return false, 'no call is up' end
    if on then
        if _faceBound then return true, 'already bound' end
        -- The body we last bound, whichever tier bound it. Falling back to the studio covers a
        -- bind-from-cold that never happened yet; it is NOT the primary route, because a vanilla
        -- ride has no studio and re-deriving from one is what made this toggle one-way there.
        local eid = _faceEid
        if not eid then
            local id = NCN.StudioSubject()
            local body
            if id then pcall(function() body = Game.FindEntityByID(id) end) end
            eid = IsDefined(body) and Eid.Of(body) or nil
        end
        if not eid then return false, 'no bound body to put back' end
        if not bindFace(eid) then return false, 'the face bind was refused' end
        _faceBound, _faceEid = _active.npcId, eid
        trace('FACE BIND on -- our solver drives the face again')
        return true, 'bound'
    end
    if not _faceBound then return true, 'already unbound' end
    local who = _faceBound
    _faceBound = nil
    NCN.WriteSpeaker('unbind_face_only', who)
    trace('FACE BIND off -- the face is the game\'s again (TTS will not move the mouth)')
    return true, 'unbound'
end

--- Is our solver currently driving a face? Second return is whether a call is up at all, so a
--- panel can tell "off" from "nothing to be off about" ([[absent-is-not-false]]).
function Call.FaceBound()
    if not _active then return false, false end
    return _faceBound ~= nil, true
end

--- The call never happened (refused, rung out, unanswered, or a scene took it): the studio goes
--- with it. Reached from all three lanes now -- dial, ring, and the adopt of a call the player
--- placed from the game's own phone. NOT for the
--- session boundary -- ResetState only forgets, and the DLL's studio forgets itself there.
local function dropVideo(why)
    if not _video then return end
    _video = nil
    NCN.StopStudio()
    trace('video: dropped -- ' .. tostring(why))
end

--- WHO IS ON THE OTHER END, and may we call them at all? Returns npcId, name -- or nil and the
--- reason, already traced.
---
--- Resolution mirrors the SMS path exactly (engine key -> contact id -> display name) rather than
--- re-deriving it: one npcId rule, one place.
---
--- ASKED BEFORE THE PHONE RINGS, not when the turn starts. The gates used to live in startTurn,
--- which runs after the call is already connected -- so calling a dead contact rang, connected, and
--- then sat in silence with a live call UI nobody could answer. A call you must not have should
--- never be placed. (`jackie_dead` is a real vanilla contact id; the dead keep their entry.)
--- `allowFallback` decides what happens to a contact with no character sheet:
---
---   false -- "do we OWN this one?" Used to pick calls worth taking over instantly (Call.CanCall).
---   true  -- "can this call run AT ALL?" Used once a call is actually happening. A contact with no
---            sheet still gets to talk: the npcId falls back to the contact id, the DLL's loader
---            falls back to default.json, and they answer as a stranger -- the same path a promoted
---            crowd NPC takes before anyone writes their persona. Mr. Hands has no sheet, and
---            "adopted the call, then refused to speak" is the worst of both.
---
--- The contact id is the fallback key on purpose: stable, unique, already the phone's own name for
--- this person, and it reads as itself in a log.
--- `quiet` = asked, not placing: a roster walk logged two lines per contact.
local function resolve(contactId, allowFallback, quiet)
    local say = quiet and function() end or trace
    local name = NCN.ReadContactName(contactId)
    if name == '' then name = contactId end
    local npcId = NCN.ReadContactNpcId(contactId)
    if npcId == '' then npcId = NCN.CanonicalNpcId(contactId) or '' end
    if npcId == '' then npcId = NCN.CanonicalNpcId(name) or '' end

    local gate = NCN.ReadStoryGate('', name)
    say(string.format('WHO? contact="%s" name="%s" -> npcId="%s" deceased=%s unreachable=%s',
                      contactId, tostring(name), tostring(npcId), tostring(gate.dead), tostring(gate.away)))
    -- DEAD FIRST. Both checks refuse, so the order does not change the outcome -- it changes what
    -- the log SAYS, and that is the whole value of a refusal. jackie_dead resolved to no profile
    -- while being plainly deceased, and we reported "no profile answers to it": true, useless, and
    -- it sends you looking for a missing .json instead of reading the story state.
    if gate.dead then
        say('  -> NO CALL: the story has killed this character -- the dead do not pick up')
        return nil
    end
    -- ALIVE AND NOT ANSWERING: Evelyn from the heist until she dies. Rings out with NO message --
    -- nobody knows she is missing; V finds that out by asking around, which IS Automatic Love.
    -- The reason is for this log only, never for a prompt or the screen.
    if gate.away then
        say('  -> NO CALL: unreachable (alive) -- ' .. gate.why)
        return nil
    end
    if npcId == '' then
        if not allowFallback then
            say('  -> not ours: no profile answers to that contact')
            return nil
        end
        npcId = contactId
        say('  -> no character sheet; talking as "' .. npcId .. '" on the default persona')
    end
    return npcId, name
end

--- Can this contact be called at all? Asks without placing one; `log` traces the answer and its
--- reason, for a caller that is about to place or refuse a call.
function Call.CanCall(contactId, log)
    if type(contactId) ~= 'string' or contactId == '' then return false end
    return resolve(contactId, false, not log) ~= nil
end

local function admits(contactId) return Call.CanCall(contactId, true) end

function Call.Init(deps)
    NCN             = deps.NCN
    ConversationEnd = deps.ConversationEnd
    nextId          = deps.nextId
    clearSubtitles  = deps.clearSubtitles
    BodyHere        = deps.BodyHere
    NoteTurn        = deps.NoteTurn
end

-- ---------------------------------------------------------------------------
-- What the rest of the mod asks about a call
-- ---------------------------------------------------------------------------

--- Is this requestId a call turn? The one predicate the face-to-face paths branch on.
function Call.IsTurn(requestId) return _turns[requestId] ~= nil end

--- Who is speaking on this turn, or nil if it is not a call. A call has no _activeTurnName: that is
--- set where a turn targets an ENTITY, and a caller has no body -- so without this a call line
--- attributed itself to "NPC" and Panam introduced herself as one. Nothing V-facing reads it while
--- the caption is suppressed (header); kept because the name is the same one a call status line
--- would need -- npc-phone-calls.md §8.2.
function Call.NameForTurn(requestId)
    local t = _turns[requestId]
    if t and t.name and t.name ~= '' then return t.name end
    return nil
end

--- The live call, or nil. Used to route the talk hotkey to the phone.
function Call.Active() return _active end

-- ---------------------------------------------------------------------------
-- Turns
-- ---------------------------------------------------------------------------

--- Start a call turn. Returns the requestId, or nil if any gate declined.
---
--- Resolution mirrors the SMS path exactly (engine key -> contact id -> display name) rather than
--- re-deriving it: one npcId rule, one place. The deceased gate applies for the same reason it does
--- to a text -- the dead do not call.
---
--- NOT registered in init.lua's _smsTurns on purpose: that routes a finished turn into a phone
--- BUBBLE, and a call is spoken and leaves no thread.
---
--- The CALLER decides what V's side of this turn is -- a canned event (the NPC speaks first) or the
--- text box (V speaks) -- which is the only difference between the two directions of a call.
local function startTurn(contactId, dialledBy, speech)
    if type(contactId) ~= 'string' or contactId == '' then return nil end
    -- THEY ARE ALREADY HANGING UP. The goodbye is still playing; the disconnect fires when it ends.
    -- Refuse, and say so -- silence here reads as a dead button.
    if _hangUpAfterAudio then
        trace('  -> turn REFUSED: they have hung up (their last words are still playing)')
        return nil
    end
    -- WHO RANG belongs to the CALL, not to one turn of it. Only the OPENING turn is told -- the talk
    -- hotkey reaches Call.Reply through Call.Active() and has nothing to pass -- so the call
    -- remembers it and every later turn reads it back. This defaulted to 'npc' instead, and V's call
    -- to Stout had her answer turn two with "I didn't call to reminisce" (2026-09-01 00:08).
    -- Unknown stays UNKNOWN: BuildPhoneContext omits the field and the template asserts no direction.
    if dialledBy ~= 'player' and dialledBy ~= 'npc' and _active then
        dialledBy = _active.dialledBy
    end

    -- Asked again here, not only at Ring/Dial: a call runs for many turns and the story can kill
    -- someone in the middle of one. Cheap, and the alternative is a dead person finishing a sentence.
    -- allowFallback: by the time a turn starts the call is REAL. Refusing here would leave a live
    -- line with nobody behind it -- adopted, connected, silent, and un-hangable because none of the
    -- state that owns a call (_active, the card) is ever created.
    local npcId, name = resolve(contactId, true)
    if not npcId then return nil end

    -- ONE lookup, carried into both the menu and the turn row: a caller standing in the room may be
    -- told to do a physical thing, and the verb must land on the body it was offered for.
    local here = BodyHere and BodyHere(npcId) or nil
    local ctx = NCN.BuildPhoneContext(npcId, name, 'call', dialledBy, Call.HasVideo(), speech, here)
    if not ctx then
        trace('  -> NO VOICE: BuildPhoneContext returned nil for npcId=' .. npcId)
        return nil
    end

    local id = nextId()
    if here and NoteTurn then NoteTurn(id, here) end
    if not NCN.StartTurn(ctx, id) then
        trace('  -> NO VOICE: StartTurn refused (brain busy or DLL absent)')
        return nil
    end
    _turns[id] = { contactId = contactId, name = name }   -- BEFORE any push: everything keys off this
    -- The direction is in the line because it is the thing that used to drift between turns of one
    -- call, and reading it needed turns.jsonl to notice.
    trace(('  -> call turn %s sent to the brain as %s (dialled by %s)')
          :format(id, npcId, dialledBy or 'nobody said'))
    -- THE COGNITIVE PAUSE. The brain has the turn and no audio has started, which is exactly the
    -- gap the aversion literature calls a cognitive event: people look away for ~3.5s while
    -- thinking, starting BEFORE they speak, and mostly upward. It is also the longest silence on
    -- a call, so it is the one most worth not spending as a blank stare.
    gaze('thinking')
    -- 'phone', the kind ConversationEnd already reserves for this channel -- not a second name for
    -- the same thing. Nothing auto-ends it (no distance rule applies to someone who is not here, and
    -- there is no pane to close), so the hang-up must call ConversationEnd.End explicitly.
    ConversationEnd.Note(npcId, name, 'phone')
    if not _active and Game and Game.NCN_CallCardOpen then
        pcall(Game.NCN_CallCardOpen, name)   -- the on-screen hang-up, once per call
    end
    _active = { contactId = contactId, npcId = npcId, name = name, dialledBy = dialledBy }
    return id
end

--- THE NPC SPEAKS FIRST. The model needs a turn to answer, so what we push is the EVENT, not a
--- motive and not a script: why they called is theirs to decide from who they are and what they
--- remember.
--- `gm` is the game master's want when it commissioned the call: the turn carries it, so the brain
--- settles it at the first word (gm-event-cue.md §5).
function Call.Speak(contactId, openingEvent, dialledBy, gm)
    local speech = { kind = 'direction' }
    if type(gm) == 'table' then speech.cause, speech.gm = 'gm', gm end
    local id = startTurn(contactId, dialledBy, speech)
    if not id then return false end
    NCN.PushUserText(id, openingEvent or '(V answers the phone)')
    return true
end

--- V SPEAKS -- open the native text box against a fresh call turn. init.lua's submit handler sees
--- IsTurn(id) and pushes the text verbatim instead of re-resolving a target (there is no body here
--- to re-resolve to).
function Call.Reply(contactId, dialledBy)
    local id = startTurn(contactId, dialledBy)
    if not id then return false end
    if not NCN.OpenInputBox(id) then
        trace('  -> input box refused to open on turn ' .. id .. ' -- cancelling, nothing was asked')
        NCN.CancelTurn(id)
        _turns[id] = nil
        return false
    end
    trace('  -> box open on turn ' .. id .. ': type, press TalkType again to send')
    return true
end

--- V SPEAKS OUT LOUD -- Reply's twin for the mic key. Returns the requestId now listening, or nil.
--- The transcript comes back through init.lua's submit handler, which sees IsTurn(id) as for typing.
function Call.ReplyByVoice(contactId, dialledBy)
    local id = startTurn(contactId, dialledBy)
    if not id then return nil end
    local ok, why = NCN.BeginListen(id)
    if not ok then
        trace('  -> mic refused on turn ' .. id .. ' (' .. tostring(why or 'refused') .. ') -- cancelling')
        NCN.CancelTurn(id)
        _turns[id] = nil
        return nil
    end
    trace('  -> listening on turn ' .. id)
    return id
end

-- ---------------------------------------------------------------------------
-- Placing and ending a call
-- ---------------------------------------------------------------------------

--- NPC -> V. reds rings and arms its own auto-StartCall on the pickup; we remember WHO is calling so
--- the pickup can open the conversation. Armed, not active: there is no conversation until somebody
--- picks up, and an unanswered ring must leave nothing behind.
function Call.Ring(contactId, dialledBy, opts)
    if type(contactId) ~= 'string' or contactId == '' then return false end
    if not admits(contactId) then return false end   -- never ring a phone nobody can answer
    -- BUSY REFUSES THE WHOLE RING, before the tiers. Without this, the video tier's "fall back
    -- rather than lose the call" turned busy into a SECOND call: the holo tier refused (a ride
    -- was up) and the plain ring below rang on top of it (caught by test_call_holo).
    if Call.Busy() then trace('RING refused: a call is already up'); return false end
    local scene = Call.SceneRefusal()
    if scene then trace('RING refused: ' .. scene); return false end

    -- THE VANILLA RIDE, now OPT-IN (holo-studio.md 2.6, reversed 2026-08-14). One fact runs CDPR's
    -- whole holocall -- their ring, pickup HUD and staged lit body, with our conversation over it
    -- -- and for the ~60 characters they staged it looks better than anything we can spawn: the
    -- real story-outfitted singleton under their lighting.
    --
    -- It is no longer the default because OUR call should not pay a STORY cost for a picture. The
    -- ride takes `holo_setup_active`, a global mutex every one of the game's 68 holocall phases
    -- respects and which deadlocks all of them if it leaks (and it rides the save), and each ride
    -- bumps that character's real `holo_<name>_calls_v_start_count`. An emergent conversation
    -- writing into the story's own call bookkeeping is a bug class we would never suspect later.
    --
    -- Kept reachable rather than deleted precisely because the look is a real trade, and it can
    -- only be judged with the same character rung both ways on one save.
    local ride = _rideVanilla
    if opts and opts.ride ~= nil then ride = opts.ride == true end
    if ride then
        local fe, entry = holoFacts(contactId, 'holo')
        if fe and fe.start and entry and entry.staged then
            if Call.HoloCall(contactId, 'holo') then return true end
            -- The cascade must never cost anyone their call: a refused ride falls through to our
            -- own ring below rather than failing.
            trace('RING: ride refused -- falling back to our own ring')
        else
            trace('RING: ride asked for, but "' .. contactId .. '" is not staged -- using ours')
        end
    end

    if not (Game and Game.NCN_CallRing) then
        trace('RING failed: NCN_CallRing missing (needs a FULL restart)')
        return false
    end
    local ok, res = pcall(Game.NCN_CallRing, contactId, true)   -- true = auto-StartCall on pickup
    if not ok then trace('RING threw: ' .. tostring(res)); return false end
    trace(tostring(res))
    -- THE NATIVE REFUSED. Its own guard (no such JournalContact) fires before ours can matter, and
    -- arming a pending call for a phone that never rang left the tick to clean it up 750ms later as
    -- "nobody picked up" -- a real-sounding event for a call that was never placed.
    if refused(res) then return false end
    -- `opening` and `gm`: why the game master had them ring, carried to the pickup (gm-event-cue.md §5).
    -- `onMissed`: the caller's own follow-up when V never picks up (GmPhone texts instead).
    _pending = { contactId = contactId, dialledBy = dialledBy or 'npc', grace = 0.75,
                 opening = opts and opts.opening or nil, gm = opts and opts.gm or nil,
                 onMissed = opts and opts.onMissed or nil }
    -- OUR PICTURE, ON AN INCOMING CALL. Started at the RING, not at the pickup: the phone rings for
    -- several seconds and the studio wants every one of them, but nothing waits on it -- pick up
    -- instantly and the call is voice until attachVideo sees both halves ready.
    startVideoTier(contactId, opts)
    return true
end

--- Ride vanilla's holocall for incoming calls to staged characters, instead of using our studio.
--- Off by default; see the note in Ring for what the ride costs. Per-call `opts.ride` overrides.
function Call.SetRideVanilla(on)
    _rideVanilla = on == true
    return _rideVanilla
end
function Call.RideVanilla() return _rideVanilla end

--- IS THERE A PICTURE OF THEM ON V'S SCREEN for the live call? The model has to know: a holo call
--- shows their face while they talk, and the call rules told them the opposite.
---
--- nil, not false, when no call is up -- absent is not false, and a turn with no call has nothing to
--- answer. Read per TURN (startTurn), never held: the tier is decided per call and a refused spawn
--- is a voice call.
---
--- The studio STARTING is the answer, not attachVideo's `attached`: the tier starts at the ring or
--- the dial and the card attaches a moment later, so gating on `attached` would tell the opening
--- turn -- the one that sets how they play the call -- that it is voice.
function Call.HasVideo()
    if _holoRide then return _holoRide.fam == 'holo' end   -- the ride's audio family stages nobody
    if _video then return true end
    if _active or _pending then return false end
    return nil
end

--- BRING OUR STUDIO UP FOR THIS CALL, in whichever direction placed it.
---
--- One implementation on purpose: it began inside Dial, and the moment an incoming ring wanted the
--- same picture, a second copy would have been two places for the shot rule, the pose lookup and
--- the "a refusal is a voice call" contract to drift apart.
---
--- The studio starts NOW -- at the dial's connecting beat, or while the phone is still ringing --
--- so the picture has the longest possible run at being ready by the time somebody answers. It is
--- never load-bearing: `attachVideo` waits for BOTH the answer and the studio, in either order, so
--- a slow spawn costs a picture that arrives a moment late rather than a call.
---
--- `opts.shot` names a shot (vision/Shot) for this call's framing; nil takes the studio's own
--- default. Passed through rather than stored, because framing is a property of the SHOT, not of
--- the character -- the same Panam is a face on one call and a whole figure on the next.
startVideoTier = function(contactId, opts)
    -- The studio spawns by npcId, not by contact: a promoted NPC's contact is a dynamic slot
    -- ("ncn_dyn_00000") and no recipe answers to it, so the spawn was refused and the call fell
    -- to voice.
    local subject, name = resolve(contactId, true)
    subject = subject or contactId
    -- The character's own call pose (an anim-library action id baked from the vanilla studio's
    -- spots); nil lets the studio's authored default serve.
    local _, hEntry = holoFacts(subject, 'holo')
    local r = NCN.StartStudio({
        stems = { subject },
        anim = hEntry and hEntry.anim or nil,
        shot = opts and opts.shot or nil,
        -- The display name opens a sheet the npcId alone cannot (meredith_stout -> MeredithStout).
        name = name,
        use  = 'a holo call',   -- what a refused spawn will name as the reason (NCN.ReadStudioUse)
    }, function(okR, why)
        if _video then _video.ready = okR == true end
        if not okR then trace('video: studio not ready -- ' .. tostring(why)) end
    end)
    local started = r ~= nil and r.ok == true
    if started then
        -- The stem stays the CONTACT id -- attachVideo compares it against the live call.
        _video = { stem = contactId, ready = false }
        trace(('video: studio starting for "%s" (contact "%s")'):format(subject, contactId))
        phoneState('studio start')
    else
        -- A refused studio and a voice call look identical on screen; this branch said nothing.
        trace(('video: studio REFUSED for "%s" -- this call is voice only'):format(subject))
    end
    return started
end

--- V -> NPC. Not a mirror of Ring: there is no ring banner (vanilla only draws one for an incoming
--- call) and nobody on the far end picks up on their own, so Tick times the answer and calls Start().
--- `opts.shot` names a shot (vision/Shot) for this call's framing; nil takes the studio's
--- default. Passed through rather than stored, because framing is a property of the SHOT, not of
--- the character -- the same Panam is a face on one call and a whole figure on the next.
function Call.Dial(contactId, opts)
    if type(contactId) ~= 'string' or contactId == '' then return false end
    if not admits(contactId) then return false end   -- the dead do not pick up
    -- Same rule Ring learned from its test: busy refuses BEFORE anything is placed.
    if Call.Busy() then trace('DIAL refused: a call is already up'); return false end
    if not (Game and Game.NCN_CallDial) then
        trace('DIAL failed: NCN_CallDial missing (needs a FULL restart)')
        return false
    end
    local ok, res = pcall(Game.NCN_CallDial, contactId)
    if not ok then trace('DIAL threw: ' .. tostring(res)); return false end
    trace(tostring(res))
    if refused(res) then return false end
    -- ASLEEP: it rings out (RingOut.lua). No studio: nobody is going to appear.
    local npcId = NCN.ReadContactNpcId(contactId)
    if npcId == '' then npcId = NCN.CanonicalNpcId(contactId) or '' end
    local ringing, woken = RingOut.Place(NCN, contactId, npcId, trace)
    if ringing then _pending = ringing; return true end
    _pending = { contactId = contactId, dialledBy = 'player', answerIn = ANSWER_AFTER, grace = 0.75, woken = woken == 'woken' }
    startVideoTier(contactId, opts)
    return true
end

--- NPC -> V over VANILLA's holocall (holo-studio.md 1). One fact runs CDPR's whole pipeline --
--- ring, pickup HUD, staged lit body -- and holo_setup_started=1 is "the line is live" (measured:
--- staging completion, 0.4-2.8s, NOT the player's pickup). The tick watches it and opens the
--- normal call conversation against the contact, exactly as if our own ring had been answered.
-- The DLL's cast (NCN.HoloCastFacts). Returns (facts, entry) -- the entry carries `staged`, and video is
-- only promised where vanilla actually stages a body.
holoFacts = function(stem, fam)
    return require('NCNNatives').HoloCastFacts(stem, fam)
end

--- stem = the holocall_cast key ("panam"); fam = 'holo' (staged video) or 'audio' (voice-only).
function Call.HoloCall(stem, fam)
    fam = fam or 'holo'
    if Call.Busy() then trace('HOLO refused: a call is already up'); return false end
    local scene = Call.SceneRefusal()
    if scene then trace('HOLO refused: ' .. scene); return false end
    local fe = holoFacts(stem, fam)
    if not (fe and fe.start) then
        trace(('HOLO refused: no %s trigger for "%s" in data/holocall_cast.json')
              :format(fam, tostring(stem)))
        return false
    end
    -- The ride bypasses our reds ring, not our judgement: the dead do not video-call either.
    if not admits(stem) then return false end
    local qs = Game.GetQuestsSystem and Game.GetQuestsSystem()
    if not qs then trace('HOLO refused: no QuestsSystem'); return false end
    local ok = pcall(function() qs:SetFactStr(fe.start, 1) end)
    if not ok then trace('HOLO: SetFactStr(' .. fe.start .. ') threw'); return false end
    -- holo_setup_started is a GLOBAL level, and the PREVIOUS call's teardown holds it at 1 for
    -- seconds after End (measured: 6.4-10.6s). Trusting the level let a fast re-ring go "live"
    -- into the old call's corpse (review 2, finding 1) -- so the go-live test is an EDGE: this
    -- ride must see 0 before it believes a 1.
    local startedNow
    pcall(function() startedNow = tonumber(qs:GetFactStr('holo_setup_started')) end)
    _holoRide = { stem = stem, fam = fam, contactId = stem, endFact = fe['end'],
              live = false, age = 0.0, sawZero = (startedNow == 0) }
    trace(('HOLO %s "%s": %s fired -- waiting on holo_setup_started'):format(fam, stem, fe.start))
    return true
end

--- HANG UP, and close the books on the conversation.
---
--- The second half is the point. Turn events are written to the store as they happen, so nothing is
--- lost while a call runs -- but they stay RAW until the conversation ENDS, which is what runs the
--- distillation and the interaction/affect update. Nothing auto-ends a 'phone' conversation, so if
--- this is never called the call is remembered only as a pile of unprocessed lines.
--- `keepLine` closes only our side: the line is the game's and must stay up.
function Call.End(reason, keepLine)
    -- A holo call ends VANILLA's call with it. The scene-ended path (started->0 in the tick)
    -- clears _holoRide BEFORE calling here, so the end fact only fires while the line is actually
    -- live -- a stale end_activate=1 would eat the next holo call.
    local hadRide = _holoRide ~= nil
    if _holoRide then
        local r = _holoRide
        _holoRide = nil
        if r.endFact then
            pcall(function() Game.GetQuestsSystem():SetFactStr(r.endFact, 1) end)
            trace('  -> holo: ' .. tostring(r.endFact) .. ' fired (vanilla call ends with ours)')
        end
    end
    -- Our feed panel and the face bind go with the call, whichever side hung up -- and the
    -- vanilla widgets come back: hiding them was for the call's duration, not the session's.
    -- Restore and close key on THEIR OWN flags: a view that failed to open must not block the
    -- phone HUD's return.
    if _holoHid then
        pcall(function() Game.NCN_HoloPhoneHide(false) end)
        _holoHid = false
    end
    if _holoView then
        -- The card lives in NCNCallVideo.reds now; the old close covers a stale-reds session.
        pcall(function()
            if Game.NCN_CallVideoClose ~= nil then Game.NCN_CallVideoClose()
            else Game.NCN_HoloViewClose() end
        end)
        _holoView = false
    end
    -- STOP DRIVING BEFORE RELEASING, in that order and for a reason.
    --
    -- UnbindFaceOnly erases this face's FacialRuntime from the DLL -- but while the id is still
    -- ALWAYS-DRIVEN the DLL keeps that face and its body through any release (its body is held nowhere
    -- else), so an unbind landing first would leave the tick writing bones onto a body we had let go.
    --
    -- Today both happen inside this one function with no frame boundary between them, so the
    -- window is closed by luck rather than by design. Ordering it explicitly is what makes it
    -- stay closed -- and dropVideo tears the studio down WITHOUT an unbind at all, so the two
    -- paths have to agree on which comes first.
    local sd, sdWhy = NCN.WriteStudio({ stopDriving = true })
    if not sd then trace('end: the studio face drive not stopped -- ' .. tostring(sdWhy)) end

    -- UNBIND ONLY WHAT WE BOUND, and unbind the id we actually bound rather than whoever _active
    -- names by now. This used to fire on every End regardless. Not a live hazard -- the DLL's
    -- `unbind_face_only` edge touches only a face-only row, so an
    -- unbind for an id we never face-bound is already a no-op -- but the books have to say what
    -- is true for the toggle above to be able to trust them.
    if _faceBound then
        local who = _faceBound
        _faceBound = nil
        NCN.WriteSpeaker('unbind_face_only', who)
    end
    _faceEid = nil
    -- ...and so does our studio: subject, camera, room -- the whole service.
    if _video then
        _video = nil
        NCN.StopStudio()
    end
    local c = _active
    _active = nil
    _hangUpAfterAudio = nil
    if not c then
        -- STILL RINGING: cancel it, or Busy() refuses every call until the ring times out on its own.
        if not _pending then return hadRide end
        _pending = nil
        if Game and Game.NCN_CallEnd then pcall(Game.NCN_CallEnd) end
        trace('  -> ring cancelled before anyone answered (' .. tostring(reason) .. ')')
        return true
    end
    -- THE VOICE GOES WITH THE LINE. Hanging up mid-sentence has to cut them off; audio that outlives
    -- the call is a voice with no call attached and the player has no way to silence it. Harmless on
    -- THEIR hang-up: that runs from audioDone, so there is nothing left to stop.
    -- AND THE TURN GOES WITH IT. Hanging up mid-turn left the brain streaming into a call that no
    -- longer existed: the reply still arrived, still logged, and still tried to act on a dead line.
    -- The words are already in the store, so nothing is lost by cutting it here.
    for id in pairs(_turns) do pcall(NCN.CancelTurn, id) end
    _turns = {}

    -- THE CALLER, NOT THE STREET. `c.npcId` is who this call was with; silencing everything would
    -- cut off whoever is talking to V in the room as well, and hanging up a phone is not a reason
    -- for the vendor beside you to stop mid-word.
    pcall(NCN.StopVoiceFor, c.npcId)
    -- AND THE CAPTION GOES WITH IT. The subtitle queue is a separate pipeline from the audio: cut
    -- the voice alone and the words they never finished saying keep appearing, line after line,
    -- against a call that is already over. Whatever is on screen goes too, not just what is queued.
    if clearSubtitles then pcall(clearSubtitles) end
    NCN.CloseInputBox()   -- the box may still be open against a turn nobody will answer
    if Game and Game.NCN_CallCardClose then pcall(Game.NCN_CallCardClose) end
    if not keepLine and Game and Game.NCN_CallEnd then pcall(Game.NCN_CallEnd) end
    ConversationEnd.End(c.npcId, reason or 'call ended')
    trace('  -> call ended (' .. tostring(reason) .. ') -- conversation closed for ' .. tostring(c.npcId))
    return true
end

--- SESSION TEARDOWN. Forget the call WITHOUT touching the game: the widgets die with the session,
--- and a reds call during teardown is the crash window the lifecycle gate exists to avoid (same rule
--- as NCN.ResetInputBox).
---
--- Deliberately does NOT close the conversation. A load is not the end of a conversation, it is the
--- end of the world that conversation was in -- firing End here would count an interaction and kick
--- off consolidation against a session that is going away. That is the rule the native conversation
--- watch follows for every other channel (it drops on the session epoch), and a call is not special.
---
--- Without this our state stayed live between sessions: `_active` still naming a call in a world
--- that no longer exists, and reds still believing it owns one -- so the next session's first
--- foreign call could match a stale contact and be read as ours.
function Call.ResetState()
    -- _holoRide dies WITHOUT firing its end fact: this is the no-game-calls path, and vanilla's
    -- holocall_initializers re-clear the holo_setup mutexes at quest load anyway.
    _active, _pending, _hangUpAfterAudio, _holoRide = nil, nil, nil, nil
    _holoView = false   -- the widget died with the session's HUD; the flag must not outlive it
    _holoHid = false    -- likewise the hidden-widget list inside the reds system
    _video = nil        -- the studio forgets itself at the boundary (NCN_SessionBump)
    _faceBound, _faceEid = nil, nil   -- FORGET, not unbind: that body died with its world
    _turns = {}
end

--- A CALL CANNOT SURVIVE A LOAD. PhoneCallInformation rides the save and the vanilla HUD controller
--- re-queues it on OnInitialize, so loading a save made mid-call brings the call UI back with no
--- audio, no turn and nobody driving it. Our own state did not ride the save, so this is the only
--- thing that can clear it. Clean saves report "clean" and do nothing.
function Call.ClearStale()
    _active, _pending, _hangUpAfterAudio, _holoRide = nil, nil, nil, nil
    _holoView = false
    _holoHid = false
    _video = nil
    _faceBound, _faceEid = nil, nil   -- the pre-load call's body is gone; nothing to unbind
    _turns = {}
    if not (Game and Game.NCN_CallClearStale) then return end
    local ok, res = pcall(Game.NCN_CallClearStale)
    if ok and type(res) == 'string' and res:sub(1, 5) ~= 'clean' then trace('load: ' .. res) end
end

-- ---------------------------------------------------------------------------
-- Brain events (called from init.lua's dispatcher)
-- ---------------------------------------------------------------------------

--- [ACTION: EndConversation]. Returns true if this was a call hang-up and the action is consumed.
---
--- ALWAYS ARMS, because an audioDone is always coming. It used to ask "did this turn make a sound"
--- first and disconnect immediately when the answer was no, since a silent turn drained no audio and
--- so produced no audioDone to wait for. The turn now emits one either way, so the question is moot
--- and the two branches have become one.
function Call.OnAction(requestId, actionStr)
    if actionStr ~= 'endconversation' or not _turns[requestId] then return false end
    -- THE CALL IS ALREADY OVER. V hung up while this turn was still streaming, so its hang-up is a
    -- decision about a line that no longer exists. Arming it would leave _hangUpAfterAudio set with
    -- no audioDone coming to clear it -- and startTurn refuses while it is set, so the NEXT call
    -- would be turned away with "they have hung up".
    if not _active then
        trace('  -> they decided to hang up, but the call was already over -- ignored')
        return true
    end
    _hangUpAfterAudio = true
    trace('  -> they are hanging up (armed; call is closed to new turns while their last words play)')
    return true
end

--- Their last words have played. Armed by OnAction above.
--- WHOSE audio finished. More than one NPC can be sounding at once, so this has to check: with the
--- event unscoped, a ripperdoc two metres away finishing their turn fired the hang-up armed for a
--- caller on the phone, and the call dropped for no reason the player could see. An absent npcId
--- (an older event, or a backend that does not name the speaker) is treated as ours, which is the
--- pre-slot behaviour and the safe direction -- a hang-up that fires late beats one that never does.
function Call.OnAudioDone(npcId)
    -- Her line has finished; the floor is V's. Set BEFORE the hang-up gate below, because this is
    -- true whether or not she is hanging up -- and in real conversation mutual gaze is
    -- re-established before a turn ends, so listening is the state that looks at you most.
    if (not npcId) or npcId == '' or not (_active and _active.npcId)
       or npcId == _active.npcId then
        gaze('listening')
    end
    if not _hangUpAfterAudio then return end
    if npcId and npcId ~= '' and _active and _active.npcId and npcId ~= _active.npcId then
        trace('  -> audioDone for ' .. tostring(npcId) .. ', not the caller -- ignored')
        return
    end
    _hangUpAfterAudio = nil
    Call.End('they hung up')
end

--- A call leaves no thread and no bubble: the words were already spoken. Just release the id.
function Call.OnDone(requestId, fullText)
    if _turns[requestId] then
        _turns[requestId] = nil
        trace('  -> spoke (turn ' .. tostring(requestId) .. '): ' .. tostring(fullText or ''):sub(1, 120))
    end
    -- THE LINE STARTS PLAYING HERE, not ends: OnDone is the brain finishing, and the TTS runs
    -- after it. So this is where "thinking" becomes "speaking"; OnAudioDone is where it stops.
    gaze('speaking')
end

--- Release the id on failure too, or the NEXT turn on it would be treated as a call.
function Call.OnError(requestId, msg)
    if _turns[requestId] then
        _turns[requestId] = nil
        trace('  -> turn ' .. tostring(requestId) .. ' FAILED: ' .. tostring(msg))
    end
    -- AND RELEASE HER EYES. startTurn set 'thinking' and only OnDone clears it, so a turn that
    -- fails leaves her thinking forever -- looking away in ~3.5s stretches, mostly upward, on a
    -- call where nothing is happening. 'listening' is what is actually true: no line is playing
    -- and the floor is V's.
    gaze('listening')
end

-- ---------------------------------------------------------------------------
-- The tick
-- ---------------------------------------------------------------------------

--- Everything a call needs to notice happens somewhere Lua is not: the pickup is a quest fact, the
--- hang-up is a HUD input action, the stale call is a blackboard that rode the save. Polling is the
--- only way any of it reaches us. Free unless a call is ringing or up -- init.lua gates the call.
local _poll = 0.0
function Call.Tick(dt)
    _poll = _poll + (dt or 0)
    if _poll < 0.25 then return end
    local elapsed = _poll
    _poll = 0.0

    -- THE VANILLA HOLOCALL WE FIRED, or a scene's call we joined. holo_setup_started 0->1 opens the conversation (the NPC called, so they speak
    -- first); 1->0 without our End is the scene ending under us (HUD hang-up, scene timeout) --
    -- close the conversation WITHOUT re-firing the end fact. Falls through: the phone-key
    -- hang-up, the card arm and the line-dead checks below apply to a holo call like any call.
    if _holoRide then
        local started
        if not _holoRide.byGame then
            pcall(function()
                started = tonumber(Game.GetQuestsSystem():GetFactStr('holo_setup_started'))
            end)
        end
        if not _holoRide.live and started == 0 then
            _holoRide.sawZero = true
        end
        if not _holoRide.live and started == 1 and _holoRide.sawZero then
            _holoRide.live = true
            trace('HOLO: line is live -- opening the conversation')
            if not Call.Speak(_holoRide.contactId, '(V answers the holocall)', 'npc') then
                trace('HOLO: turn refused -- hanging the vanilla call up')
                Call.End('holo turn refused')   -- fires the end fact via the holo block in End
            else
                -- The CALL card (styled like vanilla's), in the corner TopLeftPhone occupied.
                -- Placement is Lua-side on purpose: tune the numbers, no redscript restart.
                local okV = pcall(function()
                    if Game.NCN_HoloCallViewOpen ~= nil then
                        trace('HOLO: ' .. Game.NCN_HoloCallViewOpen(300.0, 80.0, 160.0,
                                                                    _active and _active.name or ''))
                    else
                        Game.NCN_HoloViewOpen(340.0, false)   -- stale reds: the debug card
                    end
                end)
                _holoView = okV
                -- ONE video: ours. The vanilla bust is hidden by name (TopLeftPhone and friends);
                -- the diagnostic lists hid+seen so a miss is fixable from the log. Re-run at +3s
                -- for call widgets that spawn after this moment. _holoHid records that the hide
                -- RAN -- the restore keys on it, nothing else.
                local okH = pcall(function()
                    trace('HOLO: hide vanilla -> ' .. Game.NCN_HoloPhoneHide(true))
                end)
                _holoHid = okH
            end
        elseif _holoRide.live and started == 1 then
            -- Widgets that spawn AFTER the line goes live (the bust rides StartCall, not the
            -- ring): one delayed re-hide catches them.
            _holoRide.liveAge = (_holoRide.liveAge or 0) + elapsed
            if not _holoRide.rehid and _holoRide.liveAge > 3.0 then
                _holoRide.rehid = true
                if _holoHid then
                    pcall(function() trace('HOLO: re-hide -> ' .. Game.NCN_HoloPhoneHide(true)) end)
                end
            end
        elseif _holoRide.live and started == 0 then
            trace('HOLO: the line dropped (HUD hang-up or scene end)')
            _holoRide = nil          -- BEFORE End: the scene already ended, no end fact to fire
            Call.End('they hung up (holo HUD)')
        elseif not _holoRide.live then
            -- Rung out / rejected: the scene cleans up on its own and `started` never fires.
            -- The end fact fires anyway (review finding 5): if the scene DID take vanilla's
            -- holo_setup mutex before dying, a silent forget strands it -- and a stranded mutex
            -- rides the save and deadlocks all 68 vanilla holocalls. The end path is a no-op on
            -- an already-clean call, so firing it costs nothing.
            _holoRide.age = _holoRide.age + elapsed
            if _holoRide.age > 30.0 then
                trace('HOLO: never went live in 30s (rung out or rejected) -- ending vanilla side too')
                local r = _holoRide
                _holoRide = nil
                if r.endFact then
                    pcall(function() Game.GetQuestsSystem():SetFactStr(r.endFact, 1) end)
                end
            end
        end

        -- THE STAGED BODY'S MOUTH, resolved BY REFERENCE, not by proximity. Review verdict
        -- (2026-08-11): every NPC sweep draws its candidates from the player-bubble registry no
        -- matter which object it is centred on, so proximity could never work from 8.7km away --
        -- while everything below BindFaceOnly is verified correct. ResolveNodeRef is the
        -- engine's own ref->entity path (the stimBroadcaster idiom: spawner NodeRef -> root
        -- context -> GlobalNodeRef, whose hash IS the EntityID), and FindEntityByID resolves at
        -- any distance. Every step logs, so the next failure names its own link.
        if _holoRide and _holoRide.live and _active and not _holoRide.bound then
            _holoRide.bindTries = (_holoRide.bindTries or 0) + 1
            local body, note = nil, ''

            -- An id is only a body if the world says so: NPC or nothing.
            local function tryId(u64, from)
                if body ~= nil or u64 == nil then return end
                local ok = pcall(function()
                    local e = Game.FindEntityByID(EntityID.new({ hash = u64 }))
                    if IsDefined(e) and e:IsNPC() then body = e end
                end)
                if ok and body ~= nil then note = ('id %s via %s'):format(tostring(u64), from) end
            end
            local function tryIdStr(s, from)
                if type(s) ~= 'string' or not s:match('^%d+$') then return end
                -- The ULL round-trip: JSON carries ids as strings because Lua doubles die past
                -- 2^53; loadstring is the one way to mint a 64-bit literal in CET.
                local okL, f2 = pcall(loadstring, 'return ' .. s .. 'ULL')
                if okL and f2 then
                    local okV, u = pcall(f2)
                    if okV then tryId(u, from) end
                end
            end

            pcall(function()
                local nodeRef = Game.CreateEntityReference('#' .. _holoRide.stem .. '_holo', {}).reference
                local gref = ResolveNodeRef(nodeRef, GlobalNodeID.GetRoot())
                if gref == nil then
                    note = 'ResolveNodeRef returned nothing'
                    return
                end
                -- Step 1: the node hash itself (known to miss for community puppets; kept
                -- because it is free and the day it works this chain shortens to one step).
                tryId(gref.hash, 'node hash')
                -- Step 2: the community's own active-id virtual -- the one list no census read.
                if body == nil then
                    pcall(function()
                        local wss = Game.GetWorldStateSystem()
                        local comm = wss:GetCommunity(nodeRef)
                        for _, id in ipairs(comm:GetActiveEntityIDs() or {}) do
                            tryId(id.hash or id, 'GetActiveEntityIDs')
                            if body ~= nil then break end
                        end
                    end)
                end
                -- Step 3: the native probe -- community-system guts, candidates as strings.
                if body == nil and Game.NCN_HoloBodyProbe ~= nil then
                    local raw = Game.NCN_HoloBodyProbe(gref.hash, _holoRide.stem .. '_holo')
                    note = 'probe: ' .. tostring(raw)
                    local okJ, doc = pcall(function() return require('lib/json').decode(raw) end)
                    if okJ and type(doc) == 'table' then
                        for _, s in ipairs(doc.activeIds or {}) do tryIdStr(s, 'probe activeIds') end
                        for _, e in ipairs(doc.entries or {}) do
                            for _, listName in ipairs({ 'spawned', 'restored', 'spawningStub',
                                                        'reserved', 'candidates' }) do
                                for _, s in ipairs(e[listName] or {}) do
                                    tryIdStr(s, 'probe ' .. listName)
                                end
                            end
                        end
                    end
                end
            end)

            if IsDefined(body) then
                local eid = Eid.Of(body)
                if eid and bindFace(eid) then
                    _holoRide.bound = true
                    -- The shared pair End releases, and what lets the debug toggle put a VANILLA
                    -- ride's face back: there is no studio here to re-derive a body from.
                    _faceBound, _faceEid = _active.npcId, eid
                    trace('HOLO: face bound (' .. tostring(note) .. ') -- mouth follows our TTS')
                end
            elseif _holoRide.bindTries >= 40 then
                _holoRide.bound = true   -- stop trying; the call still works, the mouth does not
                trace('HOLO: no lip sync this call -- last state: ' .. tostring(note))
            end
        end
    end

    -- Our video layer: answered call + ready studio, in whichever order they arrive.
    attachVideo()

    -- V DIALLED AND THE FAR END PICKS UP. Start() first -- that is what cancels the game's failsafe
    -- -- then the turn, so a slow model cannot cost us the call. They speak first because they
    -- answered; what we hand the model is the event, not a reason. Why V called is V's to say.
    -- V DIALLED SOMEBODY ASLEEP: it rings, and then it stops (RingOut.lua). The dead-line check below never
    -- runs past this block, so a decline is RingOut's to notice.
    if _pending and _pending.ringOut then
        if RingOut.Tick(_pending, elapsed, trace) ~= 'ringing' then _pending = nil end
        return
    end

    if _pending and _pending.answerIn then
        _pending.answerIn = _pending.answerIn - elapsed
        if _pending.answerIn <= 0 then
            local p = _pending
            _pending = nil
            -- SOMEBODY GOT THERE FIRST. Dial queues IncomingCall and nothing else, so a phase of
            -- StartCall before our own Start() can only be a baked scene answering. We let the bridge
            -- go and the DLL's watcher sees a dialled call already answered: one door joins (call-watch-native.md §2).
            if Game and Game.NCN_CallPeek then
                local okP, raw = pcall(Game.NCN_CallPeek)
                local pk
                if okP then pk = parsePeek(raw) end
                if pk and pk.phase == PHASE_START then
                    trace('  -> a baked scene answered before we did -- releasing it to the call watcher')
                    dropVideo('a baked scene answered this call')
                    local okR, released = pcall(Game.NCN_CallRelease)
                    if not (okR and released) then
                        trace('  -> could not release the bridge (' .. tostring(released)
                              .. ') -- the next dial to ' .. p.contactId .. ' may read as ours')
                    end
                    return
                end
            end
            local started = false
            if Game and Game.NCN_CallStart then
                local ok, r = pcall(Game.NCN_CallStart); started = ok and r == true
            end
            if not started then
                trace('  -> DIAL failed: StartCall refused, the line never opened')
                dropVideo('the line never opened')
                return
            end
            trace(p.woken and '  -> they picked up, woken' or '  -> they picked up')
            -- SPEAK CAN REFUSE (no context, brain busy, DLL absent) and then nothing is _active
            -- -- same orphan as the stand-down above, so the studio must not outlive it either.
            Call.Speak(p.contactId, p.woken and RingOut.WOKEN_OPENING or '(you answer your phone -- V is calling you)', 'player')
            if not _active then dropVideo('the conversation never opened') end
            return
        end
    end

    -- V PICKED UP -> they start talking. Drained once (a reds latch), so a slow turn cannot double-fire.
    if _pending and Game and Game.NCN_CallTakeAnswered then
        local ok, answered = pcall(Game.NCN_CallTakeAnswered)
        if ok and answered == true then
            local p = _pending
            _pending = nil
            trace('  -> V answered -- opening the conversation')
            phoneState('answered')
            -- SPEAK CAN REFUSE (no context, brain busy, DLL absent) and then nothing is _active.
            -- Same orphan the dial path guards above, and it went live the moment Ring started
            -- bringing a studio up: without this a ring that is answered but whose turn refuses
            -- leaves a spawned body and an enabled RTT camera for the rest of the session, and
            -- `_video` still pointing at it -- which the NEXT call would then attach.
            Call.Speak(p.contactId, p.opening, p.dialledBy, p.gm)
            if not _active then dropVideo('the conversation never opened') end
        end
    end

    -- THE PLAYER PRESSED THE PHONE KEY (vanilla PhoneInteract -- the same action that answers a
    -- ring). Their hang-up goes through the same teardown as theirs, so the conversation closes and
    -- gets distilled either way.
    if _active and Game and Game.NCN_CallTakeHangUp then
        local ok, pressed = pcall(Game.NCN_CallTakeHangUp)
        if ok and pressed == true then Call.End('V hung up'); return end
    end

    -- The chat box keeps its own key and its own life: it pushes a modal context that should hold
    -- gameplay actions off the phone listener anyway, but we disarm explicitly rather than trust it.
    if _active and Game and Game.NCN_CallCardArm then
        pcall(Game.NCN_CallCardArm, not NCN.CheckInputBoxOpen())
    end

    -- A GRACE BEAT BEFORE BELIEVING THE PHASE. Ring/Dial only QUEUE the request; the phase is not
    -- live until PhoneSystem processes it, and this tick can easily run first. Without the grace the
    -- very next poll reads "not live" and declares the call dead 250ms after placing it.
    if _pending and _pending.grace then
        _pending.grace = _pending.grace - elapsed
        if _pending.grace > 0 then return end
        _pending.grace = nil
    end

    -- THE LINE WENT DEAD AND IT WAS NOT US: the player pressing PhoneReject, the 8s failsafe on a
    -- ring nobody answered, a scene tearing the phone down. None of them tell us anything -- the
    -- phase just stops being live. Without this the turn stays live and the conversation never
    -- closes, which is the same hole [ACTION: EndConversation] fixed from their side.
    --
    -- Not while a hang-up is armed: that IS us, mid-teardown, with End() queued behind their last words.
    if (_active or _pending) and not _hangUpAfterAudio and Game and Game.NCN_CallIsLive then
        local ok, live = pcall(Game.NCN_CallIsLive)
        if ok and live == false then
            if _pending then
                trace('  -> nobody picked up (the ring timed out or was declined)')
                local missed = _pending.onMissed
                _pending = nil
                dropVideo('nobody picked up')
                if missed then missed() end
            end
            if _active then
                phoneState('line dead')
                Call.End('the line went dead (player hung up, or the call dropped)')
            end
        end
    end
end

--- Is anything happening? init.lua uses this to keep Tick free when no call exists.
function Call.Busy() return _active ~= nil or _pending ~= nil or _holoRide ~= nil end

--- Why nobody may ring V now, or nil. A scene has V: the voice gate's tier, the game master's rule.
--- Unread refuses too -- the game master's room does the same, and a ring over a scene cannot be undone.
function Call.SceneRefusal()
    local r, why = NCN.ReadSceneTier()
    if type(r) ~= 'table' or r.known ~= true then
        return 'scene tier unread (' .. tostring(type(r) == 'table' and r.why or why) .. ')'
    end
    if r.active == true then return ('the game has V in a scene (tier %s >= %s)'):format(tostring(r.tier), tostring(r.gate)) end
    return nil
end

--- A CALL V DIALLED ON THE GAME'S PHONE, already taken by the DLL's watcher (`call.foreign`,
--- call-watch-native.md §5). `joined`: a scene answered one of ours -- its hub keeps the line, our
--- conversation rides it. `adopted`: nobody answered, the line is ours and open.
function Call.OnForeign(ev)
    local contact = type(ev) == 'table' and ev.contact or ''
    if contact == '' then return end
    local opening = '(you answer your phone -- V is calling you)'
    -- A holocall of ours that rang out is not a call: V's dial replaced it. Same end as the ride tick's 30 s.
    if _holoRide and not _holoRide.live and not _holoRide.byGame then
        local r = _holoRide
        _holoRide = nil
        trace('HOLO: rang out, V dialled ' .. contact .. ' over it -- dropped')
        if r.endFact then
            pcall(function() Game.GetQuestsSystem():SetFactStr(r.endFact, 1) end)
        end
    end
    if Call.Busy() then
        trace('foreign call ' .. tostring(ev.how) .. ' for ' .. contact .. ', but a call of ours is up -- giving it back')
        if ev.how == 'joined' then pcall(Game.NCN_CallRelease) else pcall(Game.NCN_CallEnd) end
        return
    end
    if ev.how == 'joined' then
        -- No holo_setup edge to watch on a call the game answered; the face bind still finds #<contact>_holo.
        -- The call's own mode decides; a staged cast row only says a face can be found.
        local _, entry = holoFacts(contact, 'holo')
        local video = ev.audio ~= true and entry ~= nil and entry.staged == true
        _holoRide = { stem = contact, fam = video and 'holo' or 'audio',
                      contactId = contact, live = true, age = 0.0, byGame = true }
        if not Call.Speak(contact, opening, 'player') then
            _holoRide = nil
            trace('  -> joined but no turn started -- the call stays the game\'s')
            pcall(Game.NCN_CallRelease)
        end
        return
    end
    if ev.owned then startVideoTier(contact, nil) end
    if not Call.Speak(contact, opening, 'player') then
        trace('  -> adopted but no turn started -- hanging up rather than holding a dead line')
        pcall(Game.NCN_CallEnd)
        dropVideo('the conversation never opened')
    end
end

return Call
