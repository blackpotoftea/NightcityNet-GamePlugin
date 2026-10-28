--[[
init.lua -- NightCityNet CET Lua bridge: boot wiring, the turn pipeline, onUpdate.

No file-IPC and no Cron polling loops; both retired with legacy/init_opensource.lua.

Threading: everything runs on the game thread (CET guarantee), and onUpdate must stay cheap --
one PollEvents() + a small decode + dispatch.

Natives are plain Lua globals with underscore names (NCN_StartTurn(...)); the wrappers live in
NCNNatives.lua.
]]

-- FIRST, before any module can print at load time: tees print() into data/nightcitynet-lua.log,
-- because CET's own scripting.log stops dead at 5 MiB.
local Log              = require('Log')
Log.Install()

-- The epoch-guarded body ref. Up here with Log because the turn wiring below mints refs from it.
local Bodies           = require('identity/Bodies')
-- A ref holds the id and asks the world at use, so a deleted body reads as gone (bodies-by-id.md §5).
do
    local Eid = require('identity/Eid')   -- once: the finder runs on every ref resolve, and a CET require is ~0.25 ms
    Bodies.SetFinder(function(id) return Game.FindEntityByID(id) end,
                     function(eid) return (Eid.Raw(eid)) end)
end

-- No turn registry here: a turn's fields ride its events, and its table is the brain's
-- (docs/design/turn-registry-native.md).
-- "[NCN: Processing ...]" over a head while the brain HOLDS the reply to clone that voice. Its own
-- module and not a caption: a marker with no audio behind it has no cue to be revealed by
-- (docs/design/dynamic-voice-pool.md §4a).
local VoiceWait        = require('turn/VoiceWait')
-- WHO ANSWERS A LINE AIMED AT ANOTHER NPC. Turns the addressee's memory row into their own turn.
local Reply            = require('turn/Reply')

-- WHICH MODULE DIED, AND WHY. CET reports a load-time throw as one line ("Mod nightcitynet failed
-- to load!") with no module name, no error text and no traceback. The gates cannot cover it either:
-- luacheck only parses, and the module-load harness runs Lua 5.4 with stubbed CET globals while the
-- game runs LuaJIT with the real ones.
--
-- Re-raised, not swallowed -- a half-loaded mod is worse than one that plainly did not load. Two
-- markers, because a pcall'd require on its own printed nothing at all:
--   no "starting"                     -> print/Log is not what we think
--   "starting", no "loaded N"/FAILED  -> a require died in a way pcall cannot catch
--   FAILED line                       -> the module and the error
print('[NCN][boot] log installed, starting module loads')

-- Which clock debug/Perf can have. The CET console has its own sandbox, so it is asked here.
do
    local okFfi, ffiOrErr = pcall(require, 'ffi')
    print('[NCN][boot] ffi: ' .. (okFfi and 'AVAILABLE (QueryPerformanceCounter is reachable)'
                                        or ('blocked -- ' .. tostring(ffiOrErr))))
end

local _needed = 0
-- SUCCESS IS NOT ENOUGH -- IT HAS TO HAND BACK A TABLE. A module CET cannot compile does not throw:
-- `require` returns nil. Counting that as loaded is how DebugMenu's >120-upvalue overflow stayed
-- invisible while init.lua indexed a nil module 500 lines later.
local function need(name)
    local ok, mod = pcall(require, name)
    if ok and type(mod) == 'table' then _needed = _needed + 1 return mod end
    local why = ok and ('returned ' .. type(mod) .. ', not a table -- it probably failed to COMPILE '
                        .. '(see the mod log for the real reason)')
                    or tostring(mod)
    print(('[NCN][boot] FAILED loading "%s": %s'):format(name, why))
    error(('nightcitynet: module "%s" failed to load -- %s'):format(name, why), 0)
end

local PickTarget       = need('turn/PickTarget')   -- WHO are we talking to (rules native: conversation/TargetSelect)
local AIControl        = need('npc/AIControl')
local Party            = need('npc/Party')          -- WHO IS WITH V (native roster; see cet/npc/Party.lua)
local NpcState         = need('npc/NpcState')       -- WHAT they are doing (native machine + gate)
local Routines         = need('npc/Routines')       -- a named group of actions run as one unit (DLL-driven)
local Perf             = need('debug/Perf')         -- where the frame went; OFF unless switched on
local ChoiceHub        = need('phone/ChoiceHub')       -- a hub of ours in the game's choice list
local NpcMenu          = need('phone/NpcMenu')         -- ...and the tree it shows for somebody with V
local AvDoor           = need('npc/AvDoor')            -- "Get in" at an AV of ours; a local, as it ticks per frame
local Travel           = need('npc/Travel')         -- puts somebody on the road, and takes them off it
local Commute          = need('npc/Commute')        -- IS ANYBODY DUE TO LEAVE (the wake)
local AnimLibrary      = need('anim/AnimLibrary')   -- manifest-driven NPC animation performance (cet/anim/)
local Scene            = need('anim/Scene')          -- the ONE record for a running scene
-- V's TPP stand-in (V's FPP rig cannot play these): the DLL's, Scene's door onto it (rtti/Natives_AnimDouble.cpp).
local AnimDouble       = Scene.Double
local Intimacy         = need('intimacy/Intimacy')   -- how a paired scene is GOING (the DLL owns it)
local Consent          = need('intimacy/Consent')    -- may these two START, and why not
local Cron             = need('lib/Cron')
local Hooks            = need('Hooks')        -- Lifecycle gate for Observe callbacks
local json             = need('lib/json')
local DebugMenu        = need('debug/DebugMenu')
local GameSession      = need('lib/GameSession')  -- psiberx cet-kit; per-save key + load events
local Lifecycle        = need('Lifecycle')    -- single owner of session-active state
local Reactions        = need('turn/Reactions')     -- the third channel: the turn somebody has to ANSWER
local FactProbe        = need('probe/FactProbe')     -- the instrument; wired via debug/FactProbes
local FactProbes       = need('debug/FactProbes')    -- ...and its wiring, out of this file
local LocationProbe    = need('probe/LocationProbe') -- read an UNSPAWNED named NPC's position (stub PS)
local ContactWatch     = need('anim/ContactWatch')  -- the door onto the DLL's contact watch: overlay + panel
local CacheBar         = need('debug/CacheBar')     -- the path-cache build's only player-facing surface
local MenuHint         = need('debug/MenuHint')     -- the main menu's "visit the panel" box
local AudioOrbit       = need('debug/AudioOrbit')   -- the spatial-audio test voice and its screen marker
local LookProbeView    = need('debug/LookProbeView') -- the look-layer probe's step banner and side-target marker
local Contacts         = need('phone/Contacts')       -- who can reach whom: V's journal, or the relationship type
local EventRoute       = need('turn/EventRoute')      -- what dispatchEvent does with one polled event (pure)
local NCN              = need('NCNNatives')     -- native bridge (was §1 here): thin NCN.* wrappers
local WebCommands      = need('WebCommands')    -- the panel's buttons, drained on the game thread
local ModEvents        = need('integration/ModEvents')   -- other CET mods' listeners; returned below as GetMod's table

local MinimapDate = need('world/MinimapDate')   -- the story date beside the minimap clock
MinimapDate.Init({ ReadClock = NCN.ReadClock, Reds = require('Reds') })
-- The one door for "somebody texts V" (docs/design/sms-door.md). Before Actions, which sends through it.
local Phone = need('phone/Phone')
Phone.Init({ NCN = NCN, Reds = require('Reds') })

-- Facing goes through a closure: npc/Facing is required far below here.
-- OnNote: the speaker's EYES go to the addressee; the ADDRESSEE's BODY turns to face them. Being
-- spoken to is what turns you round, taking a turn is not (docs/design/npc-body-facing.md).
-- THE TURN-START EDGE, called by whoever starts a turn, once StartTurn has said yes. Under pcall and
-- logged: a body that cannot be turned must never cost the turn. '' is "no addressee", not a person.
local function turnStarted(body, toNpcId)
    local ok, err = pcall(function()
        require('npc/Facing').OnTurnStart(body, (toNpcId ~= nil and toNpcId ~= '') and toNpcId or nil)
    end)
    if not ok then print('[NCN][turns] the turn-start subscriber FAILED: ' .. tostring(err)) end
end
-- A fast travel mid-clone leaves the turn unfinished and the bubble owed. Safe here, above
-- Lifecycle.Init -- OnDeactivate only appends.
VoiceWait.Init({ Lifecycle = Lifecycle, NCN = NCN })
-- PARTIAL COUNT: eight more requires sit below this line and one is reached mid-table.
print(('[NCN][boot] %d modules loaded so far, continuing'):format(_needed))
local Actions          = need('npc/Actions')        -- NPC actions (follow/leave/move/vehicle/money): one impl, two callers
-- The same action path the LLM's [ACTION: ...] tag takes, handed to the web drain as-is.
WebCommands.SetApply(Actions.Apply)
-- The verb list is published from the TICK, not here: NCNNatives has not resolved the Game proxy at
-- file scope, so a publish on this line silently does nothing.

local JohnnyNpc        = need('npc/Johnny')         -- WHERE he appears, which way he faces, when he stops being there
local ConversationEnd  = need('turn/ConversationEnd') -- a chat ENDING -> count the interaction + flush background work
local ConversationGroup = need('turn/ConversationGroup') -- committed speech -> physical participant map
local Call             = need('phone/Call')          -- the voice-call channel (docs/design/npc-phone-calls.md)
local FollowUp         = need('phone/FollowUp')      -- after an NPC-to-NPC exchange, the far side acts on it
local Selfie           = need('phone/Selfie')        -- [ACTION: Selfie]: compose, shoot, send (needs Actions)
local ActionArgs       = need('npc/ActionArgs')       -- phase two of an action: WHICH food/look/thing (generic)
local ArgProviders     = need('npc/ArgProviders')     -- ...and the option lists themselves
local Facing           = need('npc/Facing')           -- head doors and the feet's turn policy
local Mentions         = need('turn/Mentions')        -- who a [TO:] or a spoken name means (native)


-- Conversation membership; the DLL's stance holds the followers in each group it hands over.
ConversationGroup.Init({
    Bodies = Bodies, Mentions = Mentions, NCN = NCN, Replies = Reply,
    Party = Party, Live = function(body) return IsDefined(body) end,
})

-- Sibling injection: refs are only STORED, nothing is called until runtime, so load time is fine.
NCN.Init({
    json = json,
})
-- Something V DID, run as a turn so the NPC answers it. Forward-declared because Actions.Init runs
-- at load and runEventTurn is defined far below; assigned once it exists.
local _eventTurn

Actions.Init({
    -- Events: the DLL's event door (NCN.Emit, events-to-native.md §8).
    AIControl = AIControl, Events = NCN,
    -- The yes/no card is the DLL's (phone/YesNoCard); Actions asks through these three.
    NCNMoneyPrompt = { Request = NCN.RequestMoney, Ask = NCN.AskYesNo, IsOpen = NCN.CheckPromptOpen },
    Keep = function(npc, npcId) return NCN.KeepPerson(npcId, npc) end,   -- a crowd body is kept before a friend is made on their word
    BodyForId = Bodies.WithNpcId,   -- ...and one reached where they stand is kept the same way
    PinToFriend = function(...) return FollowUp.OnPinShared(...) end,   -- a pin shared after an exchange goes to the far side
    AnimLibrary = AnimLibrary,
    -- The transfer bar: V approves, the bar runs, THEN the eddies move. Absent = they move at once,
    -- which is the pre-bar behaviour and the fallback whenever the bar cannot be had.
    ProgressBar = { Run = NCN.RunBar },
    Phone = Phone,                    -- [ACTION: Reach Out V] by sms / Share Contact -> the one SMS door
    -- [ACTION: Reach Out V] by call -> V's phone rings with the speaker on the line. Call owns every
    -- refusal (no such contact, a call already up); this file must not re-implement one of them.
    Call = Call,
    -- [ACTION: Reach Out <who>] -> an exchange with somebody who is NOT here, and the person made
    -- when the tag names one nobody holds yet.
    Reply = Reply, MintPerson = NCN.MintPerson,
    ArriveAt = function(npcId, goal) return require('npc/Arrive').To(npcId, goal) end,
    -- [ACTION: stop] inside a scene. The library releases the pair; only this gives V their body
    -- back, and the double is in no pair the library knows about.
    AnimDouble = AnimDouble,
    -- [ACTION: Intimate <who>]. Consent owns every refusal; phase two picks the opening pose before
    -- the first mount, with the already-resolved partner supplied explicitly.
    Consent = Consent,
    PickIntimatePose = function(npc, requestId, opts)
        return ActionArgs.Begin('intimate pose', '', npc, requestId, opts)
    end,
    -- PHASE TWO, for the verbs that have one. A closure rather than the module, because ActionArgs
    -- requires Actions back; this is the same shape PickIntimatePose above already used.
    -- `npcId` rides along because a bodiless turn has no puppet to derive one from, and the phone
    -- verbs are exactly the ones that reach V from anywhere.
    -- A TABLE fifth argument passes through whole: reachOut asks the trade with its own `apply`.
    ArgsBegin = function(verb, tail, npc, requestId, npcIdOrOpts)
        local opts = type(npcIdOrOpts) == 'table' and npcIdOrOpts or { npcId = npcIdOrOpts }
        return ActionArgs.Begin(verb, tail, npc, requestId, opts)
    end,
    -- What followed the verb: how many, how much, to whom, into what. The three Lua tail parsers
    -- are gone. docs/design/action-tail-to-native.md
    ParseTail = NCN.ParseActionTail,
    -- [ACTION: Selfie]. WHICH CHANNEL THE TURN IS ON lives here and nowhere else -- Selfie.Offerable
    -- uses it to refuse a tag the model was never offered (a call, or an in-person turn, that wrote
    -- the tag anyway), and neither Actions nor Selfie can see the call and sms state to work it out.
    RequestSelfie = function(npcId, requestId, target)
        local method = 'spoken'
        local sms, smsKnown = ConversationEnd.IsKindActive('sms')
        if Call.IsTurn(requestId) then method = 'call'
        elseif sms == true then method = 'sms'
        elseif smsKnown == false then print('[NightCityNet] selfie: could not ask whether a text is live -- read as spoken') end
        return Selfie.Request(npcId, requestId, target, method)
    end,
})


-- npcId -> body is native now (NCN.BodyEidOf through Bodies.OfNpcId, routine-tick-native.md §6).

-- LEAVING AND ARRIVING, and it must be registered BEFORE the fallback below: executorFor walks the
-- list in order and the first entry with `owns == nil` claims everything. The WALKING steps never
-- reach it -- they run in C++ from the routine tick (rtti/Natives_RoutineWalk.cpp).
local RoutineMove = require('npc/RoutineMove')
RoutineMove.Init({
    -- The walk-in retry waits on this. "No route" flaps on a scale of seconds (measured 2026-08-23),
    -- so asking again beats dropping a body on V the first time the answer is no.
    after     = function(secs, fn) return Cron.After(secs, fn) end,
    Party     = Party,    -- leaving the party is the FIRST step of leaving, never the last
    stopCarrying = function(npcId, why) return NCN.StopCarrying(npcId, why) end,
    -- MAKE THEM VIRTUAL, without asking what state they are in. npc/Embodiment owns that question
    -- and the deferred-delete wait behind it: DeleteTagged lands frames later, and in that window
    -- our own corpse reads as a body the WORLD owns. Release only -- the journey is `travel`'s step.
    goVirtual    = function(npcId, onDone)
        return require('npc/Embodiment').GoVirtual(npcId, onDone)
    end,
    -- The other half of the pair. Idempotent the same way: somebody who already has a body is a
    -- success with nothing done, not a second Panam.
    materialise  = function(npcId, at, onDone)
        return require('npc/Embodiment').Materialise(npcId, at, onDone)
    end,
    -- Durable, unlike the cursor: the goal saying "they went indoors" is gone five seconds after they
    -- land, and the standing rule runs for ever after.
    noteWhere    = function(npcId, loc) return NCN.StateSetLocation(npcId, loc) end,
    -- ARRIVE, DO NOT APPEAR: out of a lift when the destination is an interior, off a road point
    -- otherwise, then walk the last stretch. Both machines anchor their PLACEMENT on V -- it is about
    -- the streamed sector, not about the destination -- and `to` aims the WALK at the goal.
    -- ALREADY HAS A BODY, STILL NOT THERE: a trip to the goal from where the body stands, on the mover.
    walkTo       = function(npcId, goal)
        local body = Bodies.OfNpcId(npcId)
        if not IsDefined(body) then return false end
        return require('npc/Arrive').WalkIn(body, {
            key = npcId, to = { x = goal.x, y = goal.y, z = goal.z }, goalId = tostring(goal.key or 'place'),
        }) ~= false
    end,
    -- ONE LINE, BECAUSE THIS IS THE WIRING FILE. Which machine an arrival uses is policy and it
    -- belongs to npc/Arrive, the facade that already owns OnFoot/ByCar/Indoors -- it lived here as
    -- forty lines until 2026-08-24.
    arriveAt     = function(npcId, goal) return require('npc/Arrive').To(npcId, goal) end,
    -- The same function the 1Hz sweep uses, so an arrival and the sweep cannot disagree one second apart.
    mayEmbody    = function(npcId, at)
        local p
        pcall(function() p = Game.GetPlayer():GetWorldPosition() end)
        if not p then return 'none', 'V has no position' end
        -- byRoutine: the asker IS the routine, so the "a routine owns this body" guard -- which
        -- exists to stop the SWEEP undoing a routine mid-flight -- must not fire against itself.
        return require('npc/Embodiment').Reconcile(npcId, at, { x = p.x, y = p.y, z = p.z }, true)
    end,
    -- WHERE THEY WERE GOING, off the cursor -- `arrival` is fired with the goal that was travelled
    -- to, because the unit that held it ended minutes of game time ago.
    goalOf       = function(npcId)
        local g = NCN.RoutineGet(npcId)
        return type(g) == 'table' and g.goal or nil
    end,
})
Routines.RegisterExecutor('move', RoutineMove.Owns, RoutineMove.Run, RoutineMove.Forget)

-- GOING SOMEWHERE FAR. A FACADE over the four machines that already do this -- npc/Arrive (itself a
-- facade), npc/Travel, the locator -- for the reason Arrive's own header gives: they earned their
-- shape from shipped bugs, and merging them would risk that coverage to fix a problem about the SEAM.
--
-- BEFORE the anim fallback, same as the mover: executorFor returns the first entry whose `owns` is
-- nil, so anything registered after it is never asked.
-- IS THERE A BODY, and make there not be one. ONE owner for a question three modules were each
-- answering differently -- and the deferred-delete wait behind it, which is the half that made them
-- get it wrong.
local Embodiment = require('npc/Embodiment')
Embodiment.Init({
    -- Only a body WE spawned can be released: deleting a community singleton takes the game's own
    -- NPC away (npc-virtual-entity.md 3.6).
    --
    -- (id, live). Was `CopyIdOf(key) ~= nil` -- a claim coerced to a boolean, so State could not tell
    -- an entity that had streamed from one CreateEntity had merely accepted.
    ownCopyId   = function(key) return AIControl.CopyLive(key) end,
    bodiesFor   = function(key) return NCN.ReadBodiesFor(key) or {} end,
    setWhere    = function(npcId, loc) return NCN.StateSetLocation(npcId, loc) end,
    -- WHERE THE BODY WENT, told to the locator -- otherwise its fix stays at the old destination and
    -- the sweep deletes the body for being 323m from V while it stands next to them.
    observeAt   = function(npcId, at)
        -- A LIVE FIX WITHOUT A TIMESTAMP IS REFUSED by the store (it could never decay), so the clock
        -- is not optional here.
        local t = 0
        pcall(function() t = NCN.GameSeconds() end)
        return NCN.LocatorObserve(npcId, { x = at.x, y = at.y, z = at.z,
                                           src = 'live', asOf = t, zKnown = true })
    end,
    -- ---- the standing proximity rule (npc-virtual-entity.md 5a), for a routine asking about its own ----
    playerPos   = function()
        local p
        pcall(function() p = Game.GetPlayer():GetWorldPosition() end)
        return p and { x = p.x, y = p.y, z = p.z } or nil
    end,
    -- WHAT KIND OF PLACE THEY WERE HEADED FOR. `home`/`work` come off an ADDRESS record, and an
    -- address is a building interior -- somebody at home must not appear on the pavement outside it.
    goalKindOf  = function(npcId)
        local g = NCN.RoutineGet(npcId)
        return type(g) == 'table' and type(g.goal) == 'table' and g.goal.key or nil
    end,
    -- The box containing `at`, nil for none; an index that cannot be asked RAISES, which Embodiment reads as unknown.
    regionAt    = function(at)
        local r, why = NCN.ReadRegionAt(at and at.x, at and at.y, at and at.z)
        if r == nil then error('region index: ' .. tostring(why)) end
        return r.found and r or nil
    end,
    -- THE ENGINE'S OWN ANSWER, and it outranks every box we have drawn. `regions.json` is hand-made
    -- and stops short of the rooms it names -- measured 2026-08-24 17:03, V in their own flat with
    -- the engine saying indoors and no authored box containing the point. This needs a BODY, which
    -- is why the boxes still exist: a dot standing nowhere has no entity to ask about.
    entityIndoors = function(ent)
        if not IsDefined(ent) then return false, false end
        local okB, fn = pcall(function() return Game.IsEntityInInteriorArea end)
        if not okB or fn == nil then return false, false end
        local okC, res = pcall(fn, ent)
        if not okC or type(res) ~= 'boolean' then return false, false end
        return res, true
    end,
    -- THE DURABLE HALF of "are they inside". Read before the cursor, because the cursor is gone.
    whereOf     = function(npcId) return NCN.StateSummary(npcId).where end,
    -- A TRIP IN FLIGHT IS NOT OURS TO INTERRUPT: Locator keeps a commuter virtual on purpose, and a
    -- body given mid-route is a statue nobody commands while the dot walks on without it.
    isTravelling = function(npcId) return NCN.LocatorJourney(npcId) ~= nil end,
    -- A routine mid-flight owns their body; the sweep must not undo what it is doing.
    hasRoutine   = function(npcId)
        local c = NCN.RoutineGet(npcId)
        return type(c) == 'table' and type(c.routine) == 'string' and c.routine ~= ''
    end,
    -- V FIRST, the candidate SECOND: CheckPathTo snaps its DESTINATION, and here the destination is
    -- the point we are about to stand somebody on -- see Embodiment.Materialise.
    snapTo      = function(at)
        local p
        pcall(function() p = Game.GetPlayer():GetWorldPosition() end)
        if not p then return nil end
        -- A MEASURED HEIGHT IS KEPT: it came off a body standing on a real floor, and grounding it
        -- would throw that away: a read, however good, is a guess beside a body's own floor.
        --
        -- ONLY AN INTERPOLATED POINT NEEDS THE CAST: a dot mid-journey carries its DEPARTURE's z on
        -- every vertex but the last, so one in from the Badlands floats ~120m over the city. Gate on
        -- `zKnown`, NOT `src` -- `last_seen` covers both kinds, and only a reader that held a body
        -- sets the flag.
        local measured = (at.zKnown == true)
        local probe = { x = at.x, y = at.y, z = at.z or p.z }

        -- WHERE V IS, ASKED PROPERLY. NCN.ReadWhere is the one answer for that -- indoors, the
        -- mapped box, and whether this is V's own flat, in a single read -- and the height lookup
        -- below consulted none of it. The old ground read put the ROAD first, so inside a megabuilding
        -- it returned the street a hundred metres down: Judy was placed at z=23.6 with V at z=123.3,
        -- four metres away on the map and in the garage (2026-08-20).
        local indoors = false
        do
            local w, whyW = NCN.ReadWhere()
            if w == nil then print('[NCN][where] not read, placed as outdoors -- ' .. tostring(whyW)) end
            if type(w) == 'table' then
                indoors = (w.isHome == true)
                          or (w.indoorsKnown == true and w.indoors == true)
                          or (function(k) return k == 'v_apartment' or k == 'venue' end)(
                                 tostring(w.region and w.region.kind or ''))
            end
        end

        if not measured and indoors then
            -- V'S OWN HEIGHT, which was read off V's body and is therefore measured. Marked so, or
            -- nothing downstream will trust it.
            probe.z = p.z
            probe.zKnown = true
        elseif not measured then
            local z = NCN.ReadGroundZ(at.x, at.y, p.z)
            if z then
                probe.z = z
            else
                -- SAID, NOT SWALLOWED: falling back to an interpolated height is a guess, and a snap
                -- failure afterwards means something different from one against solid ground.
                print(('[NCN][body] no ground under (%.0f,%.0f) -- snapping against the recorded height')
                      :format(at.x or 0, at.y or 0))
            end
        end
        return NCN.CheckPath(nil, { x = p.x, y = p.y, z = p.z }, probe)
    end,
    -- THE INVERSE: place OUR copy at a point. Arbitrary placement works for a body we spawned --
    -- the dead end in singleton-arbitrary-spawn.md is about the community's own entity, which
    -- nothing borrows any more.
    --
    -- THREE OUTCOMES, and a caller must read all three (AIControl.lua:330): a nil RETURN is refused
    -- on the spot with no hook ever firing; onSpawned means it takes commands; onFailed means it was
    -- created and never became a body. The first is the one that is easy to miss.
    -- BOTH RETURNS FORWARDED. SpawnCopyNearV answers `nil, why` for six different refusals; dropping
    -- the second here would put them all back behind one "refused outright".
    spawnAt     = function(key, at, done)
        return AIControl.SpawnRecipeAt(key, at, done)
    end,
})

local RoutineTravel = require('npc/RoutineTravel')
RoutineTravel.Init({
    goalOf   = function(npcId)
        local g = NCN.RoutineGet(npcId)
        return type(g) == 'table' and g.goal or nil
    end,
    -- TO V. Only this direction has a last-few-metres approach and a double-spawn guard.
    arrive   = {
        byCar   = function(key) return require('npc/Arrive').ByCar(key) end,
        -- SECONDS IS CARRIED, because Arrive.OnFoot takes it (Arrive.lua:134 -> SendToIn). Dropping
        -- it here made the debug compressor a no-op for a to-V trip while the panel said it applied.
        onFoot  = function(key, seconds) return require('npc/Arrive').OnFoot(key, seconds) end,
        indoors = function(key) return require('npc/Arrive').Indoors(key) end,
    },
    -- Indoors changes where a walk-in STARTS, which is the whole body of the on-foot ladder, so it
    -- is its own machine rather than a branch inside one. Unknown reads as outdoors: the ordinary
    -- case, and the one whose failure merely looks like a long walk.
    playerIndoors = function()
        local h, why = NCN.ReadHome()
        if h == nil then return nil, why end
        return h.isHome == true, h.why
    end,
    -- TO A PLACE. Travel owns the embodied refusal and the logging; NCN.TravelSendTo is behind it.
    travelTo = function(npcId, goal, drive, arriveInS)
        return require('npc/Travel').To(npcId, goal, {
            drive = drive, why = 'travelling', arriveInS = arriveInS,
        })
    end,
    -- WHAT ARRIVING MEANS, from Travel rather than a second copy of the string here.
    arrivedWhy = Travel.ARRIVED,
    -- ENDING `travel` IS PART OF ARRIVING. Measured 2026-08-19: the journey ended at 10:23:51 and
    -- `travel` stayed live until 10:24:51 -- `set_off`'s 60s hold is a backstop for a trip nobody
    -- reports, and nothing shortened it when the trip actually reported. So the driver's second-fire
    -- gate refused the chain every time: "arrival refused: they are already running 'travel'".
    endRoutine = function(npcId, reason) return NCN.RoutineEnd(npcId, reason or 'stopped') end,
    -- WHAT THIS PLACE IS TO THEM, filed on the locator's own fix so it survives a save -- NpcState's
    -- location record has no Snapshot/Restore at all, so "she is home" would die on a load.
    notePlace  = function(npcId, place)
        if NCN.LocatorNotePlace(npcId, place) then return true, nil end
        return false, 'no fix to name, or the only one is a scheduled guess'
    end,
    -- nested=FALSE. With the line above, the stack is empty by the time this runs -- and the goal
    -- travels on the promise rather than being read from a cursor, precisely because whether one
    -- still exists is not something the far end of a journey should have to depend on.
    fire       = function(npcId, routineId, goal)
        return Routines.Fire(npcId, routineId, false, false, goal)
    end,
})
-- NO `ended` CALLBACK, deliberately. `travel` is one step: it reports, the unit ends, and the
-- journey then runs for minutes with the arrival promise outliving it -- which is the entire point.
-- Clearing on the routine ending would cancel every arrival the instant the trip began.
Routines.RegisterExecutor('travel', RoutineTravel.Owns, RoutineTravel.Run)

-- ARRIVING IS WHAT THE TRIP WAS FOR. Registered alongside the commute wake rather than replacing it
-- -- the hook is a list precisely because a second listener used to unhook the first in silence.
Travel.OnJourneyEnd(RoutineTravel.OnJourneyEnd)

-- "WHAT IS THIS NPC DOING", one call. Deliberately a THIRD module rather than a method on NpcState:
-- Routines already requires NpcState, so hanging it there would close a require cycle and CET hands
-- back a half-built table for one of those (npc-state.md, "One question, one call").
--
-- Only the body-dependent half is injected, because native has neither a body nor the game clock.
-- The (label, known) pair is load-bearing: no body and a body doing nothing are different answers.
-- NAMED PLACES -> somewhere to walk to. The only thing that mints a routine goal: a template names a
-- KIND of place ("home", "poi:bar") and never coordinates, so the resolving happens once, here,
-- where it is testable.
local Destination = require('npc/Destination')
Destination.Init({
    -- ONE STATEMENT PER pcall, so a nil answer has one possible source rather than two.
    playerPos   = function()
        local player
        if not pcall(function() player = Game.GetPlayer() end) then return nil end
        if not IsDefined(player) then return nil end
        local p
        if not pcall(function() p = player:GetWorldPosition() end) or not p then return nil end
        return { x = p.x, y = p.y, z = p.z }
    end,
    -- The stored persona sheet, which already carries home and work as full address records
    -- INCLUDING coordinates (npc-home-and-work.md, shipped).
    situationOf = function(npcId) return NCN.SituationGet(npcId) end,
    -- WHERE SOMEBODY ELSE IS. A person is a destination too -- meeting, visiting, following someone
    -- home -- and the locator answers for a dot as readily as for a body.
    locate      = function(key) return NCN.LocatorLocate(key, NCN.GameSeconds()) end,
    -- Existing, not Of: a name we ALREADY have, needing no body -- which is the whole point when the
    -- person we are walking towards is a dot.
    nameOf      = function(key) return (NCN.ExistingName(key)) end,
    -- WHAT A PLACE IS CALLED when the POI itself has no name -- which is most of them, since the
    -- MapPin harvest is "a floor and never a total". Gives "a bar near Kennedy Avenue" instead of
    -- the bare word "bar".
    addressAt   = function(x, y, z) return NCN.AddressAt(x, y, z) end,
})

local Status = require('npc/Status')
Status.Init({
    activityOf = function(npcId)
        local body = Bodies.OfNpcId(npcId)
        if not IsDefined(body) then return '', false end
        local info = NCN.ActivityOf(body)
        if type(info) ~= 'table' or type(info.summary) ~= 'string' then return '', false end
        -- ActivityOf says 'unknown' when it could not read the body, which is not an activity.
        if info.summary == 'unknown' then return '', false end
        return info.summary, true
    end,
})

-- (Holding somebody at gunpoint is served natively: the routine tick runs `gunpoint` steps and stands the
-- standoff down when its routine ends, rtti/Natives_Gunpoint.cpp.)

-- THE FALLBACK EXECUTOR. `owns = nil` claims every intent left; a vehicle executor registered BEFORE
-- this one takes its own verbs when it lands (npc-routines.md §3a).
Routines.RegisterExecutor('anim', nil, function(body, npcId, ev)
    local intent = tostring(ev.intent or '')
    if intent == '' then return false, 'the step names no intent' end
    local ok, msg = AnimLibrary.Perform(body, intent, function(s)
        print('[NCN][routine] ' .. tostring(npcId) .. ': ' .. tostring(s))
    end)
    return ok, msg
end)

print(('[NCN][boot] all %d modules loaded and wired -- past every require'):format(_needed))

local _overlayOpen    = false   -- CET overlay visible? (our ImGui only draws when true)
local _showNarration  = true    -- display the NPC's stage directions? (config: ui.show_narration)
                                -- Purely cosmetic: the DLL never voices narration either way.

-- The subtitle queue and its state are the DLL's (subtitle/CaptionQueue, rtti/Natives_Captions.cpp).
--
-- ui.subtitle_seconds is deliberately NOT wired -- it never was, it only printed as if it were. The
-- name could mean the reading-time ceiling, the floor or a final linger; see data/config.json.

-- NPC-activity console logging: print only on a change of NPC or state, so the console shows a clean
-- live trace instead of per-frame spam.
local _npcDbgSig = nil
local _sceneDbgTier = nil  -- last-printed player scene tier (dialogue/scene gate trace)
-- Session-active state lives in Lifecycle.lua; subsystems register their transition cleanups via
-- Lifecycle.OnDeactivate in onInit.
local _posePrintT = 0.0    -- throttle for the 3D-voice pose diagnostic print
local _facePrintT = 0.0    -- throttle for the multi-face drive-loop diagnostic


-- ==========================================================================
-- requestId counter -- the bridge owns it. Lua numbers are doubles, so counting to 2^53 is exact.
-- ==========================================================================

local _nextId = 1

local function nextId()
    local id = _nextId
    _nextId   = _nextId + 1
    return id
end

-- requestId -> contactId, for turns whose reply goes to the PHONE instead of the HUD. Apart from
-- _activeTurnId on purpose: an SMS turn has no target entity, so none of the voice/facial/action
-- machinery that keys off it applies.
local _smsTurns = {}
-- V's phone after a load, restored once the engine hid its loading screen: activation's 5 s fallback and Codeware's
-- Session/Ready both come mid-load (docs/research/engine-loading-state.md). One table, not three main-chunk locals.
-- Never in a menu: the boot menu's world activates too, and its store is not this save's.
-- The backstop is wall time (summed `delta` hit 30 s in one frame), counted through `loading` too so a game Start
-- that never comes cannot strand it. Two load-over signals: the hook missed a load OnLoadingScreenFinished caught.
local _phone = { snap = nil, pending = false, since = nil, screenDone = false }
function _phone.Tick()
    if not _phone.pending then return end
    local m = NCN.ReadMenuState()
    local readable = m ~= nil and m.listening == true and m.ready ~= nil
    if readable and m.state ~= 'game' and m.state ~= 'loading' then
        _phone.since = nil
        return
    end
    _phone.since = _phone.since or os.time()
    local waited = os.time() - _phone.since
    local how
    if readable and m.ready then
        how = ('%ds in, the load being over (HideLoadingScreen)'):format(waited)
    elseif _phone.screenDone then
        how = ('%ds in, the load being over (OnLoadingScreenFinished)'):format(waited)
    elseif waited >= 120 then
        how = 'on the 120s backstop -- no load-over signal' .. (readable and '' or ' (the DLL\'s cannot be read)')
    else
        return
    end
    _phone.pending = false
    print('[NCN][phone] restoring the phone ' .. how)
    -- Restore before ArmPhone, whose roster push reads the claims.
    if _phone.snap then
        local okP, whyP = NCN.RestorePhone(_phone.snap)
        if not okP then print('[NCN][phone] the phone was not restored: ' .. tostring(whyP)) end
        _phone.snap = nil
    end
    -- THE GAME'S OWN TEXTS reach an NPC's memory here, not from a debug button: hear them as they
    -- arrive, and backfill the save, each behind a config key (docs/design/sms-incoming.md).
    local armed, whyArm = NCN.ArmPhone()
    if not armed then print('[NCN][phone] arm failed: ' .. tostring(whyArm)) end
end

-- THE CO-LOCATED CALLER'S BODY, per phone turn. NOT on the turn's events (ctx.body): their readers all
-- assume an in-person turn, and naming one there would make every one of them treat a phone turn as
-- standing in the room -- several exclusions to remember instead of one table.
-- A REF, never a handle: it outlives the frame and hazard 5 says a stale one is somebody else.
local _phoneBodies = {}
local function notePhoneBody(id, body)
    if id ~= nil and IsDefined(body) then _phoneBodies[id] = Bodies.Ref(body) end
end
local function forgetPhoneBody(id) if id ~= nil then _phoneBodies[id] = nil end end
--- The body a phone turn was built against, or nil. Bodies.Get refuses a ref from a world we left.
local function phoneBodyFor(id)
    local ref = id ~= nil and _phoneBodies[id] or nil
    return ref and Bodies.Get(ref) or nil
end


--- V'S OWN TURN -- the one the input box, the barge-in and the cancel keys act on. An id into the
--- brain's request table, not a second copy: it says which live turn is V's, never what that turn is.
local _activeTurnId   = nil
local _activeTurnName = ''   -- NPC display name for subtitle prefix
-- THE MIC KEY. `held` = { id, t0, ended } while the key is down or its capture is being recognised.
-- One table, not six locals: this chunk sits at LuaJIT's 200-local ceiling.
local Mic = {
    held        = nil,
    TAP_SEC     = 0.3,   -- shorter is a mis-press: nothing is said and nobody is cut off
    MAX_HOLD_SEC = 30,   -- longer ends the capture as if released: a stuck key must not record for ever
}

-- WHO IS STILL TALKING, and the three ways of stopping them -> turn/Speaking.lua. The slot and its
-- verbs moved out together: they are one concern, and the three read alike while meaning different
-- things, which is the shape that gets one called in the wrong place.
local Speaking = need('turn/Speaking')
-- OnCancel releases the face at once: a turn already erased by its own end sends no turnEnd to do it.
Speaking.Init({ NCN = NCN,
                OnCancel = function(npcId) NCN.WriteSpeaker('turn_gone', npcId) end,
                ClearCaptions = NCN.ClearCaptions })

-- A phone turn's co-located body is the only per-turn row Lua still keeps (`_phoneBodies`).
local function forgetTurn(id)
    forgetPhoneBody(id)
end
local cancelSpeaking    = Speaking.Cancel
local interruptSpeaking = Speaking.Interrupt
local forgetSpeaking    = Speaking.Forget

--- NOBODY IS TALKING AFTER THIS. Both slots, in one call, so a new teardown cannot end one and forget
--- the other -- a voice outliving its session holds an entity from it, which is a crash not a miss.
---
--- pcall'd because the teardown path runs when the native side may already be gone.
---
--- Two callers deliberately do NOT use this: submit cancels only the speaker (the active turn is the
--- one being sent), and the box-open handover moves the active turn into the slot instead of ending it.
local function endTurns()
    cancelSpeaking()
    -- EVERY turn in the room, not just V's: an event turn never takes `_activeTurnId`, so cancelling
    -- that slot alone left unprompted lines playing into a scene. V's own texts and calls are spared.
    -- Each one's turnEnd releases its face and settles its GM want in the brain.
    NCN.CancelRoomTurns()
    -- And every "[NCN: Processing ...]" marker: the brain's waitEnd covers a turn it still owns, this
    -- covers the rest. Nothing expires an overhead line.
    VoiceWait.Clear()
    -- Tidy-up, not a crash guard: an exchange's refs die with the epoch whether or not this runs.
    Reply.Clear()
    _activeTurnId   = nil
    _activeTurnName = ''
    -- BY ITS OWN ID TOO: a call turn is V on the line, so the room cancel above spares it, and a
    -- capture nobody cancels leaves the recogniser refusing every press after it.
    if Mic.held then
        local okC, errC = pcall(NCN.CancelTurn, Mic.held.id)
        if not okC then print('[NightCityNet] endTurns: cancelling the mic turn threw: ' .. tostring(errC)) end
    end
    Mic.held        = nil
end

--- THE MIC TURN ENDS WITH NOTHING SAID: a tap, a refusal, no speech, a failed recognition. Cancelled
--- before anyone was cut off -- the barge-in is only charged when a transcript is pushed.
function Mic.Drop(id, why)
    if Mic.held and Mic.held.id == id then Mic.held = nil end
    print('[NightCityNet] mic turn ' .. tostring(id) .. ' dropped: ' .. tostring(why))
    if Call.IsTurn(id) then Call.OnError(id, why) end
    NCN.CancelTurn(id)
    forgetTurn(id)
    if _activeTurnId == id then
        _activeTurnId   = nil
        _activeTurnName = ''
    end
end

-- What a turn's speaker is called -> NCN.TurnName. A name has one authority or none.
local turnNameFrom = NCN.TurnName


--- Live breast/butt deform over Boneware, driven from the debug panel. Its Tick MUST run after the
--- facial write, which Clear()s the additive array every driven frame (the DLL's tick, before onUpdate).

-- Edge state for combat.started/.ended. MODULE-LEVEL so teardown can clear it: a stale `true` would
-- swallow the next fight's start event.
local _wasFighting    = false
-- The `vcombat` event's handler, assigned in the registration block where its modules are in scope.
local onVCombat       = nil

-- onUpdate throttles. FILE LOCALS, not the implicit globals these used to be.
-- Browser-edited config: seen/applied generations + how long the seen one has been stable.
local CONFIG_SETTLE  = 1.0   -- seconds of quiet before a rebuild; the panel writes per edit
local _cfgGenClock   = 0.0
local _cfgGenSeen    = -1
local _cfgGenApplied = -1
local _cfgGenSettle  = 0.0
local _cfgGenDead    = false  -- the native is missing; said once, not 2x a second forever
local _cfgGenTried   = -1     -- the last generation we ATTEMPTED; one try each, pass or fail
local _cfgRebuiltFor = -1     -- the reload generation the running host was built from

-- EVERY SETTING THE LUA SIDE OWNS, from a decoded config table. ONE copy, called from onInit and from
-- applyEditedConfig below -- when the browser path re-applied a hand-picked three, the other sixteen
-- keys badged themselves "applied" and kept their load-time values.

-- Assigned where the gates are wired, far below. Forward-declared so applyLuaSettings can reach
-- Configure: a `local Gates` declared after this function would leave the name below a GLOBAL (nil).
local Gates

local function applyLuaSettings(cfg)
    if type(cfg) ~= 'table' then return end

    if type(cfg.ui) == 'table' then
        local ui = cfg.ui
        -- ui.subtitle_seconds is NOT read: unwired, and it used to print a confirmation anyway.
        -- Wiring it needs a decision about what it means -- see data/config.json.
        if type(ui.show_narration) == 'boolean' then
            _showNarration = ui.show_narration
            print('[NightCityNet] show_narration = ' .. tostring(_showNarration))
        end
        if type(ui.subtitle_player_input) == 'boolean' then
            print('[NightCityNet] player subtitle = ' ..
                  tostring(NCN.WritePlayerEcho(ui.subtitle_player_input)))
        end
        -- The DLL reads this at load itself (natives are not up at onInit); this carries an edit.
        if type(ui.input_x) == 'number' and type(ui.input_y) == 'number' then
            NCN.WriteInputBoxPos(ui.input_x, ui.input_y)
            print('[NightCityNet] input pos = ' .. ui.input_x .. ',' .. ui.input_y)
        end
        if type(ui.input_w) == 'number' and type(ui.input_h) == 'number' then
            NCN.WriteInputBoxSize(ui.input_w, ui.input_h)
            print('[NightCityNet] input size = ' .. ui.input_w .. 'x' .. ui.input_h)
        end
        -- The DLL reads this at load too; this carries a panel edit.
        if type(ui.input_pause) == 'boolean' then
            NCN.WriteInputBoxPause(ui.input_pause)
            print('[NightCityNet] input pause = ' .. tostring(ui.input_pause))
        end

        -- Money-request card position: x = px gap from the right edge, y = offset from centre. The DLL reads it at
        -- load itself (natives are not up at onInit); this carries an edit.
        if type(ui.money_card_x) == 'number' and type(ui.money_card_y) == 'number' then
            local wrote = NCN.WritePromptPos(ui.money_card_x, ui.money_card_y)
            print('[NightCityNet] money card pos = ' .. ui.money_card_x .. ',' .. ui.money_card_y
                  .. (wrote and '' or ' (not handed over: the natives are not up -- the DLL read it at load)'))
        end

        -- How long a money transfer's HUD bar runs. Printed as what is IN FORCE, not as what was
        -- asked for -- ui.subtitle_seconds is right above in config.json as the cautionary tale of
        -- a knob that confirmed a value nothing used.
        if ui.transfer_bar_seconds ~= nil then
            print('[NightCityNet] transfer bar = ' ..
                  tostring(Actions.SetTransferBarSeconds(ui.transfer_bar_seconds)) .. 's')
        end
        if type(ui.scene_suppress_tier) == 'number' then
            NCN.SetSceneThreshold(ui.scene_suppress_tier)
            print('[NightCityNet] scene_suppress_tier = ' .. tostring(ui.scene_suppress_tier))
        end
        if type(ui.follow_enabled) == 'boolean' then
            NCN.WriteFollowEnabled(ui.follow_enabled)
            print('[NightCityNet] follow_enabled = ' .. tostring(NCN.FollowEnabled()))
        end
        if type(ui.johnny_appears_when_named) == 'boolean' then
            JohnnyNpc.SetConjure(ui.johnny_appears_when_named)
            print('[NightCityNet] johnny_appears_when_named = ' .. tostring(ui.johnny_appears_when_named))
        end
        if type(ui.elevator_ride) == 'boolean' then
            NCN.WriteLiftRide(ui.elevator_ride)
            print('[NightCityNet] elevator_ride = ' .. tostring(ui.elevator_ride))
        end
        -- (ui.bark_mute_* and bark_census are read natively by NCN_Configure -- rtti/Natives_Bark.cpp.)
        -- Voiced lines (native subtitle/SubtitleFilter + subtitle/SceneLines): repeat window, speaker blacklist,
        -- and how many decided lines the scene window keeps.
        local sf, sfWhy = NCN.ConfigureSubtitleFilter(ui.dialogue_dedup_window, ui.dialogue_blacklist,
                                                      ui.dialogue_turns)
        print(sf and ('[NightCityNet] dialogue filter: dedup %ss, blacklist %d token(s), window %s line(s)')
                         :format(tostring(sf.window), tonumber(sf.blacklistTokens) or 0, tostring(sf.maxTurns))
                  or ('[NightCityNet] dialogue filter NOT configured: ' .. tostring(sfWhy)))
        -- The file-only diagnostic lines (Log.Trace). Printed unconditionally: "your traces are off"
        -- is what you need told when a log looks empty.
        local tr, trc = Log.Configure(ui)
        print(string.format('[NightCityNet] log_trace = %s (console %s) -> %s',
                            tostring(tr), tostring(trc), Log.Stats().path))
    end

    -- HOW MANY BEATS AN NPC-TO-NPC EXCHANGE MAY RUN. Printed unconditionally: "why did they stop"
    -- has to be answerable from the boot lines.
    local rMax = Reply.Configure(type(cfg.conversation) == 'table' and cfg.conversation or nil)
    print(('[NightCityNet] npc_reply_max_beats = %d'):format(rMax))

    -- The locator's sweep of the streamed NPC set -- range is bodies per sweep, period is how often.
    -- The first thing to turn down on a slow machine. Its own section: nested under the `ui` gate it
    -- was unreachable on a config with no ui block.
    if type(cfg.locator) == 'table' then
        local range = type(cfg.locator.scan_range_m) == 'number' and cfg.locator.scan_range_m or 200.0
        local every = type(cfg.locator.sweep_seconds) == 'number' and cfg.locator.sweep_seconds or 2.0
        if not NCN.WriteLocatorScan(range, every) then
            print(('[NCN][locator] the sweep refused scan %s m every %s s -- it keeps its own'):format(range, every))
        end
    end


    -- WHO MAY NOT ANSWER: a machine or an animal with no authored profile (turn/Gates.lua).
    if Gates and Gates.Configure then
        print('[NightCityNet] refuse_non_human = ' .. tostring(Gates.Configure(cfg.conversation)))
    end

    -- Every perception range (sight, hearing, unattended vehicles, acquaintance) is read by the DLL off the config.

    -- How close a follower stands is the DLL's (companion/Spacing); its config load re-arms tick:follow's edge.

    -- Standing a downed companion up again (`down`) is read natively: core/Config, combat/Downed.
    -- The stance itself is the DLL's (Configure hands it `stance`); the group's silence fuse is Lua's.
    ConversationGroup.Configure(cfg.stance)
end

-- Re-read the config (NCN.ReadConfig) and push it back through the SAME path the mod uses at load. NCN.Configure
-- reaches only the DLL's AppConfig, so the Lua-side blocks have to be re-applied by hand -- which is
-- why ConfigApi marks those fields applies="lua".
--
-- `generation` is the counter value this apply is FOR, reported back at the end so the panel can tell
-- "written to disk" from "the running game is using it". Every early return leaves it UNreported: a
-- config that did not apply must keep showing as pending.
local function applyEditedConfig(generation)
    -- Read before the file, like the generation in onInit. nil = cannot ask, so rebuild.
    local reloadGen = NCN.ReadConfigReloadGeneration()
    local rebuild = reloadGen == nil or reloadGen > _cfgRebuiltFor

    -- The DLL's merged view (the defaults with the user file over them): the one reader.
    local raw, why = NCN.ReadConfig()
    if not raw then
        -- Said out loud, or the panel's "game not reading it" is a false diagnosis -- the game reads
        -- fine, it cannot get the file.
        print('[NCN][config] the config could not be read (' .. tostring(why) .. ') -- nothing applied')
        return false
    end

    local okD, cfg = pcall(json.decode, raw)
    if not okD or type(cfg) ~= 'table' then
        print('[NCN][config] the edited config did not parse -- keeping the running settings')
        return false
    end

    -- A ui/locator/conversation/spacing or restart-only edit gains nothing from a ~1.7s host rebuild.
    if rebuild then
        -- THE REBUILD DESTROYS THE OLD BRAIN, and a turn that dies with it never sends its turnEnd -- so
        -- end ours first rather than keep rows for requests the new host has never heard of.
        endTurns()
        local okC, applied = pcall(function() return NCN.Configure() end)
        if not (okC and applied) then
            -- WORSE THAN IT SOUNDS: NCN_Configure calls BuildHost, which destroys the old host BEFORE it
            -- can fail, so "rejected" can mean the mod is now inert rather than unchanged.
            print('[NCN][config] NCN.Configure REJECTED the edited config -- the previous host is already '
                  .. 'torn down, so the mod may now be inert. Fix config.user.json and restart.')
            return false
        end
        if reloadGen then _cfgRebuiltFor = reloadGen end
    end

    -- The LUA blocks -- ui, locator, conversation, perception. Without this half, a browser edit to a
    -- bark toggle or a sight range writes the file, badges itself applied, and changes nothing.
    --
    -- `spacing` without a host rebuild; a deleted block is the shipped defaults, not what is in memory.
    local okSp, whySp = NCN.WriteSpacingConfig(cfg.spacing)
    -- The FEATURES switches the same way: a rebuild for one flag froze the game ~2.7 s.
    local okF, whyF = NCN.WriteFeatures(raw)

    -- pcall'd as a WHOLE: one setter throwing must not take the DLL reconfigure down with it.
    local okL, luaErr = pcall(applyLuaSettings, cfg)
    if not okL then
        -- PARTIAL, so NOT reported as applied. applyLuaSettings has no rollback: the DLL has the edit
        -- and an unknowable subset of the Lua side does not. Staying silent lets the panel time out to
        -- "game not reading it", which is true.
        print('[NCN][config] the Lua-side settings did not apply: ' .. tostring(luaErr)
              .. '  -- the DLL took the edit, ui/perception/locator did NOT. Generation '
              .. tostring(generation) .. ' stays unreported.')
        return false
    end

    -- The DLL still holds the old spacing profiles, so this generation is not applied either.
    if not okSp then
        print('[NCN][config] spacing not applied: ' .. tostring(whySp) .. '  -- generation '
              .. tostring(generation) .. ' stays unreported.')
        return false
    end
    if not okF then
        print('[NCN][config] FEATURES switches not applied: ' .. tostring(whyF) .. '  -- generation '
              .. tostring(generation) .. ' stays unreported.')
        return false
    end

    -- BOTH halves are live, so this generation is genuinely applied. Reported LAST: this is what flips
    -- the panel's field to "applied".
    NCN.ConfigApplied(generation or 0)
    print('[NightCityNet] adult_content = ' .. tostring(NCN.AdultContent()))   -- the DLL's, now rebuilt
    print('[NCN][config] applied edits from the web panel, generation '
          .. tostring(generation) .. (rebuild and ' (host reconfigured)' or ' (Lua settings only, host kept)'))
    return true
end
local _diagClock = 0.0   -- 4 Hz:  the NPC-activity print does a TweakDB + localization lookup

-- ==========================================================================
-- WHO ARE WE TALKING TO? turn/PickTarget (the rules are native, conversation/TargetSelect). Returns
-- (body, why, npcId, room); the npcId comes back with the body because deriving it twice in one frame
-- gives two answers for a re-rolled face.
-- Johnny: his row is named-only, and his name with no body up is the conjure (johnny-conjure.md §3.2).
PickTarget.Init({ Bodies = Bodies, NCN = NCN, Johnny = JohnnyNpc })
local pickTarget = PickTarget.Pick

-- What a turn offers the crowd namer: its target and the room pickTarget already scanned.
-- game-assigned-names.md §3.1.
local function turnBodies(target, rows)
    local bodies = { target }
    for _, r in ipairs(rows or {}) do bodies[#bodies + 1] = r.npc end
    return bodies
end

-- A turn just started with `target`: the conversation is now LIVE, so ConversationEnd starts (or
-- refreshes) its watch. Who V last talked to (targeting rule 3) is the brain's, noted by StartTurn.
--- ALWAYS pass `knownNpcId`. Deriving here is a second ask in the same frame, which answers with a
--- different person for any re-rolled community face -- and this runs after the context build on
--- every V path, so the watch, the diary, the bark mute and the face re-assert were all filed under a
--- third key belonging to nobody. The fallback is for a caller with no id at all.
local function noteTurnStart(target, knownNpcId)
    local id = (type(knownNpcId) == 'string' and knownNpcId ~= '') and knownNpcId or nil
    if id == nil then
        local ok, derived = pcall(NCN.NpcIdOf, target)
        id = (ok and type(derived) == 'string' and derived ~= '') and derived or nil
    end
    if id == nil then return end

    -- NCN.NameOf, not the record label: ConversationEnd hands this to NCN.EndConversation, which writes
    -- the consolidation -- so the label became the NPC's own byline in its diary ("You are the memory
    -- of Joytoy") while the turn said Kayla Khan. Free here -- the id is resolved and the DLL caches.
    local okN, name     = pcall(NCN.NameOf, id, target)
    local okF, follower = pcall(AIControl.IsFollower, target)
    -- A follower ends on SILENCE, a bystander on DISTANCE: a follower never walks away, so the distance
    -- rule would never notice. Backwards, and a companion's conversation never ends at all.
    -- The body by its eid, not a handle: native measures the distance and drops it with the world.
    local eid = require('identity/Eid').Of(target)
    if eid == nil then print('[NightCityNet] conversation watch: no eid for ' .. id .. ' -- it ends as "no body id"') end
    -- Also mutes their vanilla barks natively until the conversation ends (rtti/Natives_Bark.cpp).
    ConversationEnd.Note(id, (okN and name) or '', (okF and follower) and 'follower' or 'npc', eid)
    -- NO FACE RE-ASSERT HERE. A conversation turn is not when an appearance changes -- the community
    -- re-rolls a stationed body on MATERIALISE, so that would be the trigger.

end

--- V ACTUALLY SAID SOMETHING, so they turn round.
---
--- NOT in noteTurnStart, which runs when the input box OPENS: four cancelled boxes spent four
--- whole-body turns on 2026-08-17 21:45 with nothing ever sent. The other four jobs up there
--- (bark mute, appearance, the watch) are right at open; only the turn needs the words.
---
--- Approach still turns them -- that edge is the native ring's (`approach` -> Facing.OnApproach), not this.
--- TurnTo refuses anything within the deadband, not ours, or on a vanilla spot.
local function vSpokeTo(target, requestId)
    if not IsDefined(target) then return end
    local npcId = NCN.ReadTurnNpcId(requestId)   -- just sent, so still live in the brain's table
    ConversationGroup.NoteVSpeech(npcId, target)
    local ok, err = pcall(Facing.TurnTo, target, nil)
    if not ok then print('[NCN][gaze] turn to V failed: ' .. tostring(err)) end
end

local _hostReap  = 0.0  -- seconds since the last orphaned-anim-host sweep (onUpdate, throttled)

-- ==========================================================================
-- ImGui input box state (salvaged from legacy)
-- ==========================================================================

local _uiOpen        = false   -- ImGui window visible?
local _uiText        = ''      -- current content of the text field
local _uiPending     = nil     -- requestId waiting for text submission, or nil
--- WHO V'S OWN TURN IS WITH -- the input box's re-target check, the box-close
--- guard. Scoped to V like `_activeTurnId`, and NOT the answer to "which body does this event belong
--- to": that is targetForTurn(ev), off the event's own id. A handle, not a Bodies.Ref, because it never outlives V's own turn and both
--- teardowns that could strand it nil it explicitly.
local _uiTarget      = nil     -- NPC entity captured at hotkey press

-- ==========================================================================
-- Test-turn helper + module wiring (here, so the locals above are in scope)
-- ==========================================================================

-- No turn while the game runs a scripted scene/dialogue/cutscene -- our TTS would play over its voiced
-- lines. SceneTier >= 2 means a staged scene is active; ambient barks are not detectable
-- (docs/modules/dialogue-aware-playback.md).
-- MAY A TURN HAPPEN AT ALL -> turn/Gates.lua. Three refusals with six callers each, so a fourth entry
-- point either remembered all three or silently skipped one.
Gates = need('turn/Gates')   -- declared above applyLuaSettings, which reads its Configure
Gates.Init({ NCN = NCN,
             -- The "not a person" refusal: the type rule is Perception's, the profile is the loader's.
             Identity = { HasProfile = NCN.HasProfile } })

local sceneBlocksTurn    = Gates.SceneBlocks
-- BOTH BODY REFUSALS, one call. The story's `deceased` fact and the corpse standing in front of V are
-- different questions, and five call sites asking only the first is how the second went unnoticed.
local deceasedBlocksTurn = Gates.Blocks
local menuBlocksTurn     = Gates.MenuBlocks

-- SOMETHING V DID, put to a NAMED NPC as a turn. Same pipeline as a typed line, three differences: the
-- target is given, there is no "You:" HUD echo, and the text is a stage direction ("(hands you 1600
-- eddies)") because it occupies V's turn slot without being speech. Assigned to _eventTurn below,
-- which is what Actions calls.
--
-- Guarded like every entry point: a dead NPC, or a person not free to speak (free-to-speak.md: a scene,
-- a live turn, a voice still sounding, a game line in their mouth) mean no.
--
-- `speech` says who produced `text`. Absent means NOBODY did -- defaulted below, because Brain files
-- a V-attributed line into memory and reads it out in V's voice. A caller that wants V passes
-- kind='player'.
---@return boolean ok, number|string idOrWhy  -- the requestId when started, else why not
local function runEventTurn(target, text, speech)
    if not IsDefined(target) or type(text) ~= 'string' or text == '' then return false, 'no body or no text' end
    if deceasedBlocksTurn(target) then return false, 'they are dead' end
    -- IS THIS NPC FREE -- asked of native, and asked about THEM: per NPC, never one global slot.
    --
    -- RESOLVE ONCE, GATE, THEN BUILD WITH THE ID WE ALREADY HAVE. Two constraints, both got wrong once:
    --   * The identity read (NCN.NpcIdOf) is not idempotent within a frame, so the id must be
    --     derived once and threaded.
    --   * The context build is NOT side-effect-free: it makes the person known and queues an engagement
    --     that ran out. Signals and the sleep break are no longer among them -- the turn's first NCN.PushUserText spends those.
    -- Passing the id into Build satisfies both: one derive, no write before we commit.
    -- THE DEFAULT, here rather than per caller: two of the three wrappers take only (npc, text) and
    -- cannot tag anything. Measured 2026-09-08 21:12 -- a death reaction read out in V's voice.
    local said = { kind = 'direction' }
    if type(speech) == 'table' then
        for k, v in pairs(speech) do said[k] = v end
    end
    local known = said.npcId
    local npcId = (type(known) == 'string' and known ~= '') and known or (NCN.NpcIdOf(target))
    local free, busy = NCN.ReadFreeToSpeak(npcId, target)
    if free == nil then
        -- Could not ask (an older DLL): the gates from before this one.
        print('[NightCityNet] event turn: free-to-speak not asked (' .. tostring(busy) .. ') -- the old gates')
        busy = nil
        if sceneBlocksTurn() then return false, 'a scene is playing' end
        if (npcId ~= nil and npcId ~= '') and NCN.LiveTurnFor(npcId) ~= nil then free, busy = false, 'mid-turn already' end
    end
    if free == false then
        print('[NightCityNet] event turn skipped (' .. tostring(npcId) .. ': ' .. tostring(busy) .. '): ' .. text)
        return false, busy
    end
    -- COMMITTED. Only now does anything get consumed.
    local id = nextId()
    -- The build waits for the crowd namer when the target is new (game-assigned-names.md §5.2), and lands a few
    -- frames on (context-build-native.md §13.8): the caller is told yes now, and a refusal at landing is logged.
    -- An exchange beat that never starts is closed by the exchange's watchdog.
    local function land(ctx, _, body)
        if ctx == nil then return end
        -- Asked again: a greeting and a reaction gated in one frame would both pass and both speak.
        local stillFree, nowBusy = NCN.ReadFreeToSpeak(npcId, body)
        if stillFree == false then
            print('[NightCityNet] event turn id=' .. id .. ' dropped at landing (' .. tostring(nowBusy) .. '): ' .. text)
            return
        end
        local name = turnNameFrom(ctx, body, npcId)
        -- The talk trigger, BEFORE the turn: the line is pushed at once, and Brain waits for a sheet in flight.
        -- Without it every unprompted line was spoken off default.json -- 126 of them 2026-10-10..12.
        local _, roomWhy = NCN.RequestRoom(npcId, body)
        if roomWhy then print('[NCN][persona] event turn: talk trigger not sent: ' .. roomWhy) end
        if not NCN.StartTurn(ctx, id, body) then
            print('[NightCityNet] event turn id=' .. id .. ' refused by the brain: ' .. text)
            return
        end
        -- WHO THIS LINE IS SAID TO. The context carries the addressee's NAME for native's memory
        -- attribution; the ID rides ctx.input and the turn's events echo it back. Absent = V.
        turnStarted(body, said.toNpcId)

        -- AN EVENT TURN IS NOT V'S TURN: taking `_activeTurnId` here meant V's next keypress cancelled
        -- somebody else's unprompted line, and one NPC's event turn blocked another's. Its events find
        -- their way home on their own fields like every turn's.
        --
        -- So noteTurnStart is NOT called -- but one of its jobs is not about V and is re-stated below:
        -- the BODY's barks, needed most here since V has no warning an unprompted line is coming.
        -- Skipped: the ConversationEnd watch (the brain skips an event turn's partner itself), which would conclude V went quiet in
        -- a conversation V never joined.
        local okN, whoName = pcall(NCN.NameOf, npcId, body)
        local muted, muteWhy = NCN.BarkMute(npcId, require('identity/Eid').Of(body) or '', (okN and whoName) or '')
        if muted == nil then print('[NCN][bark] event turn not muted -- ' .. tostring(muteWhy)) end

        NCN.PushUserText(id, text)
        print('[NightCityNet] event turn id=' .. id .. ' -> ' .. name .. ': ' .. text)
    end
    NCN.WhenNamed({ target }, function() NCN.StartContextBuild(target, npcId, 'text', said, land) end)
    -- `true` FIRST, id second: callers test the first as a BOOLEAN (`== true`), which a number fails.
    return true, id
end

-- THE GAME MASTER'S REMOTE ACTS: somebody who is not here texts or rings V (gm-event-cue.md §5).
local GmPhone = need('phone/GmPhone')
GmPhone.Init({ NCN = NCN, Phone = Phone, Call = Call,
               nextId = nextId, gameTime = NCN.GameSeconds })

-- THE VOICE OF THE AV V RIDES IN: a turn with no body (speaker-carriers.md §8a). No face, gaze or barks; the
-- DLL places the voice at the cockpit. Returns the id, or nil.
local function startCarrierTurn(carrier, method)
    if sceneBlocksTurn() then return nil end
    local ctx = NCN.BuildCarrierContext(carrier, method or 'text')
    if not ctx then return nil end
    local id = nextId()
    if not NCN.StartTurn(ctx, id) then
        NCN.ShowWarning('[NightCityNet] StartTurn failed', 5)
        return nil
    end
    _activeTurnId   = id
    _activeTurnName = tostring(carrier.name or carrier.npcId)
    _uiTarget       = nil
    print('[NightCityNet] carrier turn id=' .. id .. ' -> ' .. _activeTurnName)
    return id
end

-- THE TALKJOHNNY KEYS (johnny-conjure.md §3.7): a box or a listen whose line goes to him whatever it says. One local,
-- its fields the parts: `ids` the requests those keys opened (string keys: a transcript's requestId arrives as either).
local JohnnyKey = { ids = {} }
-- The chat box opened over a vanilla dialogue menu: its line goes to the choice matcher, not a turn.
local VanillaChoice = { typed = {} }

--- V's line, on his body: the turn every route to him ends in.
function JohnnyKey.turnOn(ent, line, method)
    local id = nextId()
    -- The slot is taken now, so a turn begun before the build lands supersedes this one.
    _activeTurnId   = id
    _activeTurnName = ''
    _uiTarget       = ent
    NCN.StartContextBuild(ent, JohnnyNpc.KEY, method or 'text', nil, function(ctx, npcId, body)
        if _activeTurnId ~= id then return end
        if ctx == nil then _activeTurnId, _uiTarget = nil, nil; return end
        _activeTurnName = turnNameFrom(ctx, body, npcId)
        _uiTarget       = body
        noteTurnStart(body, npcId)
        if NCN.StartTurn(ctx, id, body) then
            turnStarted(body, nil)
            NCN.PushUserText(id, line)
            vSpokeTo(body, id)
            print('[NightCityNet] Johnny -> turn id=' .. id)
        else
            NCN.ShowWarning('[NightCityNet] StartTurn failed', 5)
        end
    end, true)
end

-- V NAMED JOHNNY AND HE HAS NO BODY YET (johnny-conjure.md §3.3): summon him, hold the line, and run the turn on the
-- body once it is real -- the same turn the re-target branch runs for anybody standing here. One function, called
-- from every site that picks with text in hand. A body that never streams is said once, by the timer.
local function conjureTurn(text, method)
    interruptSpeaking()
    if _activeTurnId ~= nil then
        NCN.CancelTurn(_activeTurnId)
        forgetTurn(_activeTurnId)
        _activeTurnId = nil
    end
    if sceneBlocksTurn() then return false, 'a scene is playing' end
    local held = text   -- nil once delivered or given up, so the timer and onFailed cannot both speak
    local function giveUp(why)
        if held == nil then return end
        held = nil
        print('[NCN][johnny] conjured, but ' .. tostring(why))
        NCN.ShowWarning('Johnny did not come', 5)
    end
    local ok, why = JohnnyNpc.Summon({
        onUp = function(ent)
            if held == nil then return end
            local line = held
            held = nil
            print('[NightCityNet] conjured Johnny')
            JohnnyKey.turnOn(ent, line, method)
        end,
        onFailed = giveUp,
    })
    if not ok then
        held = nil
        NCN.ShowWarning('Johnny did not come: ' .. tostring(why), 5)
        return false, tostring(why)
    end
    Cron.After(6.0, function() giveUp('his body never streamed in (6 s)') end)
    return true
end

--- A TalkJohnny press: an id the send routes to him, or nil (said) when there is no Johnny to bring.
function JohnnyKey.open()
    if not JohnnyNpc.IsUp() then
        local ok, why = JohnnyNpc.Available()
        if not ok then
            print('[NightCityNet] TalkJohnny: no Johnny -- ' .. tostring(why))
            NCN.ShowWarning("Johnny isn't in V's head yet", 4)
            return nil
        end
    end
    local id = nextId()
    JohnnyKey.ids[tostring(id)] = true
    _uiTarget = nil   -- a stale handle would read as "same target" at send
    return id
end

--- The send of a TalkJohnny line: on his body when he is up, else he is brought -- his name is not needed.
function JohnnyKey.send(text, method)
    local body = JohnnyNpc.IsUp() and JohnnyNpc.Body() or nil
    if not body then return conjureTurn(text, method) end
    interruptSpeaking()
    if _activeTurnId ~= nil then
        NCN.CancelTurn(_activeTurnId)
        forgetTurn(_activeTurnId)
        _activeTurnId = nil
    end
    if sceneBlocksTurn() then return false, 'a scene is playing' end
    JohnnyKey.turnOn(body, text, method)
    return true
end

-- Run a text turn against the current look-at NPC. Used by the debug menu's
-- Test-turn button (fires the LLM with no keybind needed).
local function runTextTurn(text)
    if not text or text == '' then
        print('[NightCityNet] Test turn: empty text, ignored.')
        return false, 'empty text'
    end
    -- The one entry point that already HAS the text when it picks, so it gets the full rule set --
    -- rule 1 included: "Panam, hey" reaches Panam wherever the camera points. The id comes back from
    -- pickTarget rather than being re-derived; see the note at its return.
    local target, why, pickedId, room, carrier, conjure = pickTarget(text)
    if carrier then
        if sceneBlocksTurn() then return false, 'a scene is playing' end
        endTurns()
        NCN.ShowPlayerLine(text)
        local id = startCarrierTurn(carrier, 'text')
        if id then NCN.PushUserText(id, text) end
        return id ~= nil, (id == nil) and 'the AV\'s voice would not take the turn' or nil
    end
    if conjure then
        NCN.ShowPlayerLine(text)
        return conjureTurn(text, 'text')
    end
    if not IsDefined(target) or not target:IsNPC() then
        NCN.ShowWarning(PickTarget.NobodyLine(why), 5)
        print('[NightCityNet] Test turn: nobody to talk to.')
        return false, PickTarget.NobodyLine(why)
    end
    if sceneBlocksTurn() then return false, 'a scene is playing' end
    if deceasedBlocksTurn(target) then return false, 'they are dead' end
    endTurns()
    -- Waits for the crowd namer when anybody here is new (game-assigned-names.md §5.2).
    NCN.WhenNamed(turnBodies(target, room), function()
        local id  = nextId()
        _activeTurnId   = id
        _activeTurnName = ''
        _uiTarget       = target
        NCN.StartContextBuild(target, pickedId, 'text', nil, function(ctx, npcId, body)
            if _activeTurnId ~= id then return end
            if ctx == nil then _activeTurnId, _uiTarget = nil, nil; return end
            _activeTurnName = turnNameFrom(ctx, body, npcId)
            _uiTarget       = body
            noteTurnStart(body, npcId)   -- rule 3 (look-away) + start ConversationEnd's watch
            NCN.ShowPlayerLine(text)
            if NCN.StartTurn(ctx, id, body) then
                turnStarted(body, nil)
                NCN.PushUserText(id, text)
                vSpokeTo(body, id)
                print('[NightCityNet] Test turn id=' .. id .. ' sent.')
            else
                NCN.ShowWarning('[NightCityNet] StartTurn failed', 5)
            end
        end, true)
    end)
    return true
end

-- Hand the runner to Actions now that it exists (declared above Actions.Init, which runs at load).
_eventTurn = runEventTurn

--- A SPEAKER'S BODY BY npcId. The classifier's answer lands after `forgetTurn`, so there is no turn
--- row left to read it out of -- and the same lookup aims the head. Searched where the prompt
--- searched, so a body the model was licensed to name is a body we can find.
-- One implementation, Bodies.WithNpcId: the action gate asks the same question and a second copy
-- here is how the two would drift. The holo double is excluded there, which this wants too.
local bodyForNpcId = Bodies.WithNpcId

-- HERE, NOT WITH THE OTHER Init CALLS: Reply's job is to START a turn, and a closure written up there
-- would capture the GLOBAL `_eventTurn` (nil) rather than the local.
-- BodyForName/OnCall are the two things FromDone needs and cannot reach: a name resolves to a body
-- only through a live scan, and a call has nobody standing in the room.
Reply.Init({ NCN = NCN, Bodies = Bodies, EventTurn = runEventTurn,
             ClearSubtitles = NCN.ClearCaptions,
             Groups = ConversationGroup,
             BodyForName = Mentions.BodyForName,
             OnCall = function(id) return Call.IsTurn(id) end,
             BodyForId = bodyForNpcId,
             -- By BODY, never by name: a stranger's label carries commas and the by-name path
             -- splits on them. 'told' is the reason for "their own line named this person".
             Aim = function(speaker, body) return Facing.Aim(speaker, body, 'told') end,
             -- A listener's own place, for a beat that came down a wire.
             Where = function(id)
                 return NCN.ReadPlaceOf(id)
             end,
             -- A wired exchange's opener, filed on both ends at their own places: no turn spoke it.
             Record = function(side, other, text, method)
                 local function placeOf(id)
                     local w = NCN.ReadPlaceOf(id)
                     if type(w) ~= 'table' then return '' end
                     local nm, dt = tostring(w.name or ''), tostring(w.district or '')
                     return (nm ~= '' and dt ~= '') and (nm .. ', ' .. dt) or (nm ~= '' and nm) or dt
                 end
                 local ts = NCN.GameSeconds()
                 local mine = NCN.RecordSceneLine(side.npcId, side.name, side.name, text,
                                                  placeOf(side.npcId), ts, method, other.name)
                 local theirs = NCN.RecordSceneLine(other.npcId, other.name, side.name, text,
                                                    placeOf(other.npcId), ts, method, other.name)
                 if not (mine and theirs) then
                     print(('[NightCityNet][reply] opener filed: caller=%s friend=%s')
                           :format(tostring(mine), tostring(theirs)))
                 end
                 return mine and theirs
             end,
             -- The far side of a phone: no body anywhere. docs/design/npc-exchange-transports.md
             Phone = {
                 OnTurnStart = turnStarted, nextId = nextId,
                 BuildForPhone = NCN.BuildPhoneContext,
                 -- A persisted row or an authored file. (value, known)
                 Known = function(id)
                     local row = NCN.GetPersistedNpc and NCN.GetPersistedNpc(id)
                     if type(row) == 'table' then return true, true end
                     return NCN.HasProfile(id, '')
                 end,
                 -- Call.resolve's two story gates.
                 Reachable = function(_, name)
                     local gate = NCN.ReadStoryGate('', name)
                     if gate.dead then return false, 'the story has killed them' end
                     if gate.away then return false, 'unreachable -- ' .. gate.why end
                     return true
                 end,
             } })

-- AFTER the exchange: the far side gets one turn of their own about V. Subscribes to Reply's close,
-- so it must follow Reply.Init.
FollowUp.Init({ Reply = Reply, BuildForPhone = NCN.BuildPhoneContext, NCN = NCN,
                nextId = nextId, Cron = Cron, Busy = function(id) return NCN.LiveTurnFor(id) ~= nil end,
                EventTurn = runEventTurn, BodyForId = bodyForNpcId,
                -- where V is, for the far side's decision: the district chain ReadWhere already resolves
                VPlace = function() local w = NCN.ReadWhere(); return (type(w) == 'table' and w.chain) or '' end })

-- THE WAKE. Same clock the locator reads, so a departure and the journey it starts cannot disagree about
-- the time. `natives` and `hasCar` stay nil -- Commute.Rows resolves them lazily, which is what keeps
-- Commute.Decide requiring nothing and driveable by a script.
Commute.Init({ gameTime = NCN.GameSeconds })

-- AN ABANDONED JOURNEY INVALIDATES THE WAKE: a traveller contributes no departure, so `nextDueAt` was
-- computed as if they were still in flight. Travel does not know Commute exists -- the canceller is not
-- always the commute system.
Travel.SetOnCancel(function() Commute.ClearDue() end)

-- AND EVERY OTHER WAY A JOURNEY ENDS -- arrived at V, arrived at its destination, abandoned for want of
-- a position. One hook for the lot, since they all invalidate the deadline.
Travel.OnJourneyEnd(function() Commute.ClearDue() end)

-- The lift arrival, for where no road reaches; its walk from the lift is a trip on the mover.
local ArriveIndoors = need('npc/ArriveIndoors')

-- ONE DOOR for "bring somebody to V, or to a place" -- npc/Arrive.lua: street or lift, and which arrival is
-- running. From the street it is a trip in the DLL (v-bubble.md §4c M4).
local Arrive = need('npc/Arrive')
Arrive.Init({
    -- IS THERE A STREET NETWORK ROUND THIS POINT, AND DOES ONE CONNECT: street or lift. Two reads, because "no
    -- roads anywhere" is the badlands and stays unknown, while "roads right there, none walkable" is floor thirty.
    -- A native that could not answer throws, so Arrive's pcall reads it as unknown, never as "none walkable".
    nearestRoad = function(pos, approach)
        local road, why, asked = NCN.ReadBestRoad(pos, 60.0, approach)
        if not asked then error(why) end
        return road, why
    end,
    roadsNear   = function(pos, radius) return NCN.ReadRoadsNear(pos, radius) end,
    sendHere = function(key, seconds)
        local vp
        pcall(function() vp = Game.GetPlayer():GetWorldPosition() end)
        if not vp then return false end
        return (NCN.TravelSendTo(key, vp, { arriveInS = seconds and math.max(1.0, seconds) or nil }))
    end,
    -- ANNOUNCED by the DLL: a cancelled arrival nobody hears leaves the commute wake on a deadline computed
    -- mid-flight, and that key sleeps through its own next departure.
    endTravel = function(key, why) NCN.WriteEndTravel(key, why) end,
    sendToV   = function(key, mode) return NCN.SendToV(key, mode) end,
    sendTo    = function(key, to, goalId) return NCN.TravelSendTo(key, to, { goalId = goalId }) end,
    bodyPos   = function(ent)
        local p
        pcall(function() p = ent:GetWorldPosition() end)
        if not p then return nil end
        local ok, x, y, z = pcall(function() return p.x, p.y, p.z end)
        return (ok and type(x) == 'number') and { x = x, y = y, z = z } or nil
    end,
    observe   = function(key, p)
        NCN.LocatorObserve(key, { x = p.x, y = p.y, z = p.z, src = 'live', asOf = NCN.GameSeconds(), zKnown = true })
    end,
    arrivedWhy = Travel.ARRIVED,
    -- THEY TEXT FROM THE DOORSTEP. Through npc/Actions, which already owns claiming a contact for a
    -- crowd body, refusing one with no baked thread, and telling a pool exhaustion from a missing
    -- bake -- all of which a second copy here would have got wrong. No body to pass: the arrival
    -- holds an id, and Actions.SendMessage takes nil for the puppet.
    -- `actorId` names the sender, so the text is filed as their own line and the room's event names them.
    sendText = function(npcId, text)
        return require('npc/Actions').SendMessage(nil, npcId, text, { actorId = npcId }) == true
    end,
})
Travel.OnJourneyEnd(Arrive.OnJourneyEnd)

-- WHO THEY ARE, for the lift arrival's spawn: without it AIControl falls through to a hardcoded table (one row:
-- panam) and refuses everybody whose recipe is sitting in persisted_npcs.
local _copySpec = function(key)
    local ok, spec = pcall(AIControl.RecipeFor, key)
    if not ok then
        print('[NCN][arrival] recipe lookup failed for ' .. tostring(key) .. ' -- ' .. tostring(spec))
        return nil
    end
    return spec
end


-- THE INDOOR ARRIVAL. The drive-in's three engine questions -- is it streamed, can a person walk out,
-- spawn a body -- pointed at a lift instead of a kerb. The lift lookup is the native node index
-- (NCN.ReadLift* / ReadFrontDoor, rtti/Natives_Interior.cpp), so no offline table of buildings is needed.

ArriveIndoors.Init({
    playerPos = function()
        local p
        pcall(function() p = Game.GetPlayer():GetWorldPosition() end)
        if not p then return nil end
        return { x = p.x, y = p.y, z = p.z }
    end,
    entryCandidates = NCN.ReadLiftEntry,
    -- THE SPOTS FOR A LIFT WE ALREADY HAVE, so the walk-in can fall through to the next lift instead
    -- of teleporting when the chosen one has no reachable lobby. Same dep RoutineMove has had.
    entrySpotsAround = NCN.ReadLiftSpots,
    frontDoor   = function(pos) return NCN.ReadFrontDoor(pos) end,
    describe    = NCN.DescribeLift,
    isStreamed  = function(pos) return NCN.CheckNavStreamed(pos, 5.0) end,
    canWalkFrom = function(a, b)
        local t = NCN.ReadNavTrace(a, b)
        if not t.ok then return false, tostring(t.why or 'no trace') end
        return true
    end,
    -- IS ANYBODY STANDING ON IT. canWalkFrom above is a STATIC navmesh query and cannot see a body (that the
    -- mover refuses an occupied start is a hypothesis: arrival-walk-becomes-warp.md). Returns (free, who) --
    -- `true` ONLY for a spot we positively read as empty; nil = could not ask, which is not taken either.
    -- `key` IS THE ARRIVING PERSON, and their own claim must not refuse them the lobby: two presses
    -- in a row leave the first claim standing, and without this the second read it as an occupant
    -- and logged "somebody is on it (panam (claimed))" about panam.
    spotFree    = NCN.ReadSpotFree,
    -- HOLD IT UNTIL THE BODY IS REAL. CreateEntity is asynchronous, so without this a second arrival
    -- in the same tick reads an empty lobby and takes the spot the first one is about to fill.
    claimSpot   = NCN.WriteSpotClaim,
    spotCensus  = NCN.ReadSpotCensus,
    spotNearest = NCN.ReadSpotNearest,
    releaseSpot = NCN.WriteSpotRelease,
    copySpec    = _copySpec,
    spawnBody   = function(key, opts)   -- a body out of the lift
        local id, why = AIControl.SpawnCopyNearV(key, opts)
        NCN.NoteArrival(id)
        return id, why
    end,
    -- The walk from the lift is a trip on the mover (v-bubble.md §4c M4 step c).
    approach    = function(ent, opts) return Arrive.WalkIn(ent, opts) end,
    -- INSTRUMENT ONLY. Reports the navmesh deck beside the height actually used; nothing reads its
    -- answer. See the [floorz probe] line in ArriveIndoors.
    floorZ      = NCN.ReadFloorZ,
})

-- WHAT THE MODULE ACTUALLY IS, before DebugMenu.Init is called below. If the boot trace stops there
-- with Init's first statement unreached, this says whether the call was nil or the argument table threw.
print(('[NCN][boot] DebugMenu is %s, .Init is %s')
      :format(type(DebugMenu), type(DebugMenu) == 'table' and type(DebugMenu.Init) or 'n/a'))

local _dmDeps = {
    NCN             = NCN,
    -- The GAME clock, for the Schedule panel: a commute deadline is a game-time number, so a readout
    -- against the wall clock would be unreadable and a readout against nothing would be a guess.
    gameTime        = NCN.GameSeconds,
    -- Phase two, drivable by hand: the panel's buttons enter at ActionArgs.Begin, where the [ACTION:]
    -- tag enters, so a button that works IS the tag path working. Without it the only way to see a
    -- resolution is to talk somebody into being hungry.
    ActionArgs      = ActionArgs,
    ConversationEnd = ConversationEnd,  -- live conversations + "end them now" (interaction + flush)
    locationProbe   = LocationProbe, -- "where is Panam when she is not spawned?" (research doc S9)
    AIControl       = AIControl,
    AnimLibrary     = AnimLibrary,
    AnimDouble      = AnimDouble,   -- V's TPP stand-in for poses V's own rig cannot play
    CollisionProbe  = ContactWatch,  -- the panel's name for it: volumes, pairs, tuning, the overlay
    Intimacy        = Intimacy,     -- how a paired scene is going: the arousal bars + the cap tick
    json            = json,
    runTurn         = runTextTurn,
    Call            = Call,         -- the voice-call channel (ring / dial / reply / hang up)
    -- the game's HUD transfer bar (the DLL's): fire one, time one, cancel one
    ProgressBar     = { Run = NCN.RunBar, Cancel = NCN.CancelBar, Current = NCN.CurrentBar },
    -- THE SAME NUMBER A REAL TRANSFER USES. Without this the panel's slider drove only its own demo
    -- bar, and config.json's comment promising live tuning was a lie of exactly the kind that file's
    -- own subtitle_seconds note exists to warn about.
    setTransferBarSeconds = Actions.SetTransferBarSeconds,
    -- The SAME action path the LLM's [ACTION: ...] tag takes -- guards and all. The buttons are a
    -- second CALLER, never a second implementation.
    applyAction     = Actions.Apply,
    -- THE DEBUG PANEL'S FACE, solved every frame by the DLL while the NPC is silent. The id is resolved
    -- once here: the tick has to spot a body that is also a registered speaker (ONE WRITER PER ENTITY).
    setEmotionTarget = function(npc)
        if not IsDefined(npc) then NCN.SetPanelFace('', ''); return end
        local ok, id = pcall(Party.NpcIdOf, npc)
        if not ok then print('[NCN][emo] panel target has no npcId: ' .. tostring(id)) end
        local eid = require('identity/Eid').Of(npc)
        if not eid then print('[NCN][emo] panel target has no readable entity id -- not set'); return end
        if not NCN.SetPanelFace(eid, (ok and type(id) == 'string') and id or '') then
            print('[NCN][emo] panel face not set (the DLL log says why)')
        end
    end,
    -- The System-B probes -- debug/FactProbes.lua. Thin forwards; the panel buttons are unchanged.
    reminderProbe = function() FactProbes.RunReminderProbe() end,
    -- ARMS THE POLL. Armed here rather than at session activate, so it runs only for somebody who
    -- pressed the button that says it watches.
    factWatch     = function()
        FactProbes.Harvest()
        if FactProbes.Snapshot then FactProbes.Snapshot() end
        FactProbes.Arm()
        print('[NCN][factwatch] ARMED -- 62 facts at 4 Hz. Press again to re-snapshot; Stop to disarm.')
    end,
    -- The off switch. An instrument that can only be started runs until the game is restarted.
    factWatchStop = function()
        FactProbes.Disarm()
        print('[NCN][factwatch] disarmed -- the poll costs one boolean from here')
    end,
    factHook      = function() FactProbes.HookSetFact() end,
    factBench     = function() FactProbes.Bench() end,
    -- NPC-to-NPC: "make them talk" opens an exchange like anything else and reads Active() for the
    -- current beat. The GM panel picks its two speakers out of Party -- companions are the pair you can
    -- be sure are both here.
    Reply         = Reply,
    Party         = Party,
    -- The concurrent-conversation test pairs CROWD bodies, and a crowd row carries no npcId --
    -- Bodies.Nearby sets one only on bodies NCN.IsNpcKnown accepts. Derived once at the edge, the way
    -- every other caller of Reply.Open must.
    Identity      = { NpcId = function(body) return (NCN.NpcIdOf(body)) end },
}
print('[NCN][boot] deps table built, calling DebugMenu.Init')
local _okDM, _errDM = pcall(DebugMenu.Init, _dmDeps)
if not _okDM then
    print('[NCN][boot] DebugMenu.Init THREW: ' .. tostring(_errDM))
    error('nightcitynet: DebugMenu.Init -- ' .. tostring(_errDM), 0)
end
-- SUBMIT-TIME RE-TARGET. The box picks its NPC when it OPENS, before a word is typed, so rule 1
-- (addressed-by-name) cannot fire and "hey panam" reaches whoever V was aiming at -- measured: a joytoy
-- answered "Name's not Panam" with Panam standing 1.5m away and in `nearby` the whole time.
--
-- With the text in hand, resolve again: if V named a different PRESENT person, abandon the box's turn
-- and start a fresh one against them. No name, or the same person, is an unchanged push.
-- `method` is 'voice' for a mic transcript and nil (typed) otherwise; a re-targeted turn keeps it.
-- `overMenu` {speaker}: a line said over a vanilla menu that no choice matched -- a fresh turn at the menu's speaker,
-- past the scene gate.
local function submitInputTurn(id, text, method, overMenu)
    if not text or text == '' then return end
    NCN.ShowPlayerLine(text)

    -- THE INTERRUPT IS NOT CHARGED HERE -- native owns it. Brain::StartTurn records that this turn
    -- supersedes the one running for the same NPC and PushUserText pays it, with the REASON attached so
    -- the policy picks the scope and the fade (contracts/TurnStop.h); charging it here too produced two
    -- stops per barge-in. The re-target below is the case native cannot see, and it charges its own.
    --
    -- ...BUT THE CAPTIONS ARE OURS. Native stops the voice; this queue does not follow it down -- with
    -- no clip arriving it waits VOICE_WAIT and reveals the rest of the dead reply on its own estimate.
    --
    -- THE TURN'S OWN NPC, not Speaking.Id(): the slot is released at `done`, seconds before the voice
    -- ends, so the id was nil in exactly the case this exists for. Native stops the same person.
    local spokenBy = NCN.ReadTurnNpcId(id)   -- the box's own turn: filed, not yet started, so live
    if spokenBy then NCN.DropQueuedCaptions({ spokenBy }) end

    -- The slot is released; the turn in it is not. Native ends it -- `turnEnd` if this send superseded
    -- it, `done` if it was for somebody else and they are still talking (Speaking.Forget).
    forgetSpeaking()

    -- A CALL IS NOT RE-TARGETED. pickTarget answers "who in this room did V mean", and on a call the
    -- answer is nobody. Left to run it would find any NPC within 12m, cancel the call turn, and answer
    -- as a stranger on the street while the caller waits on the line.
    if Call.IsTurn(id) then
        NCN.PushUserText(id, text)
        NCN.TracePhone('  <- V said: "' .. text .. '" (turn ' .. tostring(id) .. ')', 'call')
        return
    end

    -- V PREEMPTS. Two NPCs talking to each other is a thing that happens INSIDE V's conversation,
    -- never a thing that replaces it -- so V speaking ends it wherever it got to. Interrupt, not
    -- Close: a beat already generating would otherwise finish into an exchange that is gone.
    local vg = ConversationGroup.VGroup()
    if vg then Reply.Interrupt('V spoke', vg.id) end

    -- A TALKJOHNNY KEY OPENED THIS: the line is his, whatever it names (johnny-conjure.md §3.7).
    if JohnnyKey.ids[tostring(id)] then
        JohnnyKey.ids[tostring(id)] = nil
        JohnnyKey.send(text, method)
        return
    end

    -- Third return is the id pickTarget already derived; see the note at its return.
    local target, why, pickedId, room, carrier, conjure = pickTarget(text)   -- rule 1 can fire now; logs the target

    -- Over a menu V is answering its speaker, whoever the line names or the camera points at.
    if type(overMenu) == 'table' and type(overMenu.speaker) == 'string' and overMenu.speaker ~= '' then
        local want = overMenu.speaker:lower()
        local hit = nil
        for _, c in ipairs(room or {}) do
            local n = tostring(c.name or ''):lower()
            if IsDefined(c.npc) and (n == want or n:sub(1, #want + 1) == want .. ' ') then hit = c; break end
        end
        if hit then
            target, why, pickedId, carrier, conjure = hit.npc, 'menu speaker', hit.npcId, nil, false
            print('[NightCityNet] target: ' .. tostring(hit.name) .. ' (the menu\'s speaker)')
        else
            print('[NightCityNet] menu speaker "' .. overMenu.speaker .. '" not in the room -- the usual pick')
        end
    end

    -- "Johnny, ..." with no Johnny here: he comes, then answers (johnny-conjure.md §3.3).
    if conjure then
        conjureTurn(text, method)
        return
    end

    -- The AV's voice: the box's own turn when it was already theirs, else a fresh one for them.
    if carrier then
        if spokenBy == carrier.npcId and _activeTurnId == id then
            NCN.PushUserText(id, text)
            return
        end
        interruptSpeaking()
        if _activeTurnId ~= nil then
            NCN.CancelTurn(_activeTurnId)
            forgetTurn(_activeTurnId)
            _activeTurnId = nil
        end
        local newId = startCarrierTurn(carrier, method or 'text')
        if newId then
            NCN.PushUserText(newId, text)
            print('[NightCityNet] re-targeted at submit -> ' .. _activeTurnName)
        end
        return
    end

    -- Did the pick move off the NPC the box started against? Compare by entity id.
    local sameTarget = false
    if not overMenu and IsDefined(target) and IsDefined(_uiTarget) then
        local okA, a = pcall(function() return tostring(target:GetEntityID().hash) end)
        local okB, b = pcall(function() return tostring(_uiTarget:GetEntityID().hash) end)
        sameTarget = okA and okB and a == b
    end

    -- Whoever we resolve to is gone / not nameable: keep the turn the box already started.
    if not IsDefined(target) or not target:IsNPC() or sameTarget then
        if _activeTurnId ~= id and not IsDefined(target) then
            -- The box opened on nobody (johnny-conjure.md §3.1) and the line named nobody: say so, never swallow it.
            NCN.ShowWarning(PickTarget.NobodyLine(why), 5)
            print('[NightCityNet] sent to nobody (' .. tostring(why) .. '): "' .. text .. '"')
        elseif _activeTurnId == id then
            NCN.PushUserText(id, text)
            -- `target` WHEN WE HAVE IT: on the sameTarget sub-branch it is the same entity, resolved
            -- THIS frame, where `_uiTarget` is a raw handle held since the box opened -- and IsDefined
            -- passes on a recycled entity slot, which vSpokeTo then drives RTTI calls through.
            -- The other two sub-branches (gone / not an NPC) leave `_uiTarget` the only candidate.
            vSpokeTo(sameTarget and target or _uiTarget, id)
        end
        return
    end

    -- V named someone ELSE who is standing here: drop the box's turn and start the right one.
    --
    -- AND HERE THE INTERRUPT IS CHARGED -- the one case native cannot reach, since a turn for a
    -- different NPC supersedes nobody and whoever is finishing would talk over the answer. Barge-in
    -- semantics: they land the sentence, the rest is dropped.
    interruptSpeaking()
    if _activeTurnId ~= nil then
        NCN.CancelTurn(_activeTurnId)
        forgetTurn(_activeTurnId)
        _activeTurnId = nil
    end
    -- Over a menu the scene is the conversation V is answering: the speaker answers, the choices wait.
    if not overMenu and sceneBlocksTurn() then return end
    if deceasedBlocksTurn(target) then return end

    -- Waits for the crowd namer when anybody here is new (game-assigned-names.md §5.2).
    NCN.WhenNamed(turnBodies(target, room), function()
        local newId = nextId()
        _activeTurnId   = newId
        _activeTurnName = ''
        _uiTarget       = target
        NCN.StartContextBuild(target, pickedId, method or 'text', nil, function(ctx, npcId, body)
            if _activeTurnId ~= newId then return end
            if ctx == nil then _activeTurnId, _uiTarget = nil, nil; return end
            _activeTurnName = turnNameFrom(ctx, body, npcId)
            _uiTarget       = body
            noteTurnStart(body, npcId)   -- rule 3 (look-away) + start ConversationEnd's watch
            if NCN.StartTurn(ctx, newId, body) then
                turnStarted(body, nil)
                NCN.PushUserText(newId, text)
                vSpokeTo(body, newId)
                print('[NightCityNet] re-targeted at submit -> ' .. _activeTurnName)
            else
                NCN.ShowWarning('[NightCityNet] StartTurn failed', 5)
            end
        end, true)
    end)
end

print('[NCN][boot] DebugMenu.Init returned')
-- The chat box, once a frame: the DLL settles cancels and empty sends; a typed line is targeted HERE, with the
-- text in hand, so "hey panam" can pick its addressee -- the box opened before anything was typed.
local function pollInputBox()
    local s = NCN.PollInputBox()
    if not s then return end
    -- Opened over a vanilla menu: the line names one of its choices (voice-picks-vanilla-choice.md §5).
    if VanillaChoice.typed[tostring(s.id)] then
        VanillaChoice.typed = {}
        local ok, why = NCN.StartChoiceText(s.id, s.text)
        if not ok then NCN.ShowWarning('No choice taken (' .. tostring(why) .. ')', 5) end
        return
    end
    submitInputTurn(s.id, s.text)
end
-- WHO IS IN A SCENE, ON WHICH HOST -- one record, replacing tables that could not disagree loudly.
-- Intimacy is the DLL's (its tick, its readout, its end); the panel reads it through intimacy/Intimacy's door.
Intimacy.Init({ Scene = Scene })
Scene.Init()
-- The gate that decides whether a scene may start at all. Below Scene.Init: it asks Scene.CanBegin.
Consent.Init({ Scene = Scene, NCN = NCN })
-- AND SWEEP: a CET reload kills our records while the host ENTITIES live on, and the shared tag is the
-- only handle left on a host whose record is gone. A no-op before a save is loaded.
Scene.ClearAll()
-- Contact and the stall watch are the DLL's tick; this is the panel's door.
ContactWatch.Init({ Lifecycle = Lifecycle })

-- Johnny's placement and leash. Injected rather than required, so a policy module that only decides
-- WHERE he goes does not pull the spawn and animation stacks in at load order.
JohnnyNpc.Init({ AIControl = AIControl, AnimLibrary = AnimLibrary,
                 -- The ground under the spot he is about to stand on. V's own z is only right when
                 -- the floor three metres away matches theirs, and furniture is exactly when it does
                 -- not -- he stood on a table.
                 FloorZ = NCN.ReadFloorZ })

-- The pose, its event and who the body is are the DLL's (anim/PosePerform); the door needs only the scene record.
AnimLibrary.Init({ Scene = Scene })

-- THE STATE GATE'S LUA EXIT HOOKS, registered by their owners here so NpcState requires none of them
-- (lua-cycle-cut.md §2). Adapters, never the raw functions: a hook is called (npc, payload, npcId).
NpcState.SetHook('AnimLibrary.Stop', function(npc)
    -- Prop away, clothes back, host dropped. Stop's own move to Idle is dropped: the live transition owns it.
    if IsDefined(npc) then AnimLibrary.Stop(npc, function(s) print('[NCN][hook] anim: ' .. tostring(s)) end) end
end)
-- Only one call can be live, so this takes no npcId.
NpcState.SetHook('Call.End', function() Call.End('the state machine left the call') end)

-- PHASE TWO OF AN ACTION. Wired AFTER AnimLibrary: the shipped providers ask it whether a verb exists
-- before offering options (docs/design/action-arguments.md). The MECHANISM and the OPTIONS are two
-- modules, so a new kind of thing to pick is a Register() in ArgProviders and no change here.
ActionArgs.Init({
    NCN = NCN, Actions = Actions, Bodies = Bodies,
    -- V IS THE OBJECT, always: the relationship shaping what somebody reaches for in front of V is the
    -- one they have WITH V, and GetRelationship is directional.
    --
    -- THE SECOND RETURN IS LOAD-BEARING: every failure path hands back a POPULATED fallback (stranger /
    -- neutral / not lovers) with known=false, and discarding the flag put "To V they are stranger,
    -- neutral" in the prompt about somebody V has known all game. A read that did not happen produces
    -- no line at all.
    --
    -- THE ONE QUERY FIRST (docs/design/relationship-api.md), because GetRelationship reads the affect
    -- STORE alone: an authored character with no store row came back `stranger` here too, and what
    -- somebody reaches for in front of V is shaped by the rung the STORY gives them. The old call is
    -- the fallback, so a DLL without the native degrades to store-only rather than to nothing.
    RelationFor = function(npcId)
        if NCN.Relationship then
            local name = NCN.NameOf(npcId)
            if name == '' then name = npcId end
            local r, known = NCN.Relationship({ id = npcId, name = name }, { id = 'V', name = 'V' })
            if known and type(r) == 'table' and type(r.aToB) == 'table'
               and r.aToB.familiarity ~= '' then
                return r.aToB
            end
        end
        local rel, known = NCN.GetRelationship(npcId, 'V')
        return known and rel or nil
    end,
})
-- OwnsBody is the ANIM GATE ITSELF, not a copy: the shipped verbs are all animations and Actions.Apply
-- refuses one on a body we do not own, so a crowd NPC saying they are hungry costs a table lookup
-- instead of an LLM round trip.
-- Who may be picked -- a contact, somebody to reach, walk up to, attack -- is the DLL's
-- (NCN.ReadCandidates); only what the DLL cannot see is handed in here.
ArgProviders.Init({ AnimLibrary = AnimLibrary, OwnsBody = Actions.OwnsBody,
                    CallUp = Call.Busy,   -- Reach Out: V's row says a call is already up
                    EyeTell = Actions.PhoneTell, -- ...and the eyes glow while they do, no handset
                    Trades = NCN.TradeCandidates }) -- friend trade: the rows the line is read against
print(('[NCN][args] %d verb(s) can have their argument resolved: %s')
      :format(ArgProviders.Register(ActionArgs), table.concat(ActionArgs.Verbs(), ', ')))


-- ==========================================================================
-- Event dispatch
-- ==========================================================================

-- The NPC display name for a subtitle -> NCN.CaptionName. Only the CALL name is resolved here: a caller
-- is a journal contact with no body, so nothing on the event can answer for one.
local function npcNameForTurn(ev)
    return NCN.CaptionName(Bodies.Get(Bodies.EventRef(ev)), Call.NameForTurn(ev.requestId), ev.npc, ev.npcId)
end

--- WHICH BODY AN EVENT BELONGS TO, looked up from the event's own `bodyEid` (bodies-by-id.md §6). nil
--- when the turn named no body (a call, a text), when that body has left the world, and when the event
--- comes from a world we have left -- its epoch is checked before anything is asked.
local function targetForTurn(ev)
    return Bodies.Get(Bodies.EventRef(ev))
end

-- The queue, the holds and the supersede rule are the DLL's (subtitle/CaptionQueue). Every caption, status and echo.
local function clearSubtitles() NCN.ClearCaptions() end

-- The call channel is fully injected. Wired HERE, below the subtitle helpers: hanging up has to take
-- the caption with the voice, and a local declared further down would inject as nil.
-- WHO CAN REACH WHOM. Above Call.Init because both sides of it are already declared and the phone
-- verbs below read it; it owns nothing and holds no state, so its only requirement is being wired
-- before the first turn.
Contacts.Init({ NCN = NCN })

print('[NCN][boot] AnimLibrary/etc ok, calling Call.Init')
Call.Init({ NCN = NCN,
            ConversationEnd = ConversationEnd,
            nextId = nextId, clearSubtitles = clearSubtitles,
            -- Presence: a caller standing in the room may be told to do a physical thing, and the
            -- body is resolved ONCE and filed so the dispatch cannot pick a different one.
            BodyHere = Bodies.WithNpcId, NoteTurn = notePhoneBody })
-- The selfie: below Actions, whose Init it needs to have run. The DLL decides, composes and shoots (NCN.StartShoot);
-- this sends. Whether a bodiless turn may offer one is the DLL's too (the context build asks it).
Selfie.Init({ NCN = NCN, Actions = Actions, ActionArgs = ActionArgs, Bodies = Bodies })


-- Events about a SPEAKER rather than a turn. AudioOut emits these from a clip, and PlayVocal's clips
-- belong to no turn at all -- there is no id to thread, so the gate below needs an exception.
-- Said once per unknown type: a wiring bug repeats every frame, and a warning that repeats every
-- frame is one nobody reads.
local _unknownEventSaid = {}
local _greetEpochTold = false   -- a greeting with no session epoch to judge it by is said once
local _approachEpochTold = false   -- the same for the ring's approach

-- Execute one event object dispatched from PollEvents. Stale requestIds are ignored rather than
-- treated as errors; the only state keyed off a requestId here is display.
local function dispatchEvent(ev)
    if type(ev) ~= 'table' then return end

    -- WHAT TO DO WITH THIS EVENT is declared per type in turn/EventRoute.lua, not decided here.
    -- The old gate was `requestId == nil` plus a one-entry allow-list, which made a new turnless
    -- type look exactly like an unwired handler -- and native was already lying to it, setting
    -- `requestId = 0` in two places purely to get through ("a decision is not a turn").
    local t = ev.type or ''
    local verdict = EventRoute.Decide(t, ev.requestId ~= nil)
    if verdict == 'ignore' then
        return                                  -- known, deliberately ours to skip (panel telemetry)
    elseif verdict == 'noturn' then
        -- Ordinary: a turn-scoped event that names no turn. Traced, not warned.
        Log.Trace('[NCN][event] dropped, no requestId: ' .. tostring(t))
        return
    elseif verdict == 'unknown' then
        -- THE LOUD ONE. Native emits a type this bridge has never heard of, which is a handler
        -- nobody wrote -- and it is the failure that used to look like silence.
        if not _unknownEventSaid[t] then
            _unknownEventSaid[t] = true
            print('[NightCityNet] event type "' .. tostring(t) .. '" reached the bridge and NOTHING '
                  .. 'handles it. Declare it in cet/turn/EventRoute.lua. (said once)')
        end
        return
    end

    -- Mirror every event into the debug overlay's rolling log.
    DebugMenu.PushEvent(ev)

    if t == 'transcript' then
        -- WHAT V SAID OUT LOUD, into the funnel typed text uses: caption, call routing, re-target by
        -- name, barge-in and vSpokeTo all happen there, once. A failure carries its reason, never text.
        local id = ev.requestId
        if Mic.held and Mic.held.id == id then Mic.held = nil end
        if type(ev.text) == 'string' and ev.text ~= '' then
            submitInputTurn(id, ev.text, 'voice')
        else
            local why = tostring(ev.error or 'no speech')
            JohnnyKey.ids[tostring(id)] = nil
            Mic.Drop(id, why)
            local unheard = ev.why == 'nospeech' or ev.why == 'echo'
            NCN.ShowWarning(unheard and "Didn't catch that" or ('Speech-to-text: ' .. why), 5)
        end

    elseif t == 'choice' then
        -- A line over a vanilla menu was matched and picked, or not (the DLL said which on screen).
        if Mic.held and Mic.held.id == ev.requestId then Mic.held = nil end
        -- No choice is what V said: it is V's own line, answered as any other (voice-picks-vanilla-choice.md §5).
        if ev.turn == true and type(ev.said) == 'string' then
            local menu = NCN.ReadChoiceMenu()   -- still up: nothing was picked
            submitInputTurn(ev.requestId, ev.said, ev.input == 'voice' and 'voice' or nil,
                            { speaker = type(menu) == 'table' and menu.speaker or nil })
        end

    elseif t == 'subtitle' then
        -- A COMMISSIONED LINE WAS SPOKEN. The brain settled the want on this, its first word, and says
        -- so once (`gm`); the topic ring and the reply's mark are still ours.
        if type(ev.gm) == 'table' then
            if NCN.GmSpoken then NCN.GmSpoken(ev.gm.topic, ev.npc, ev.gm.atGame) end
        end
        -- A streamed NPC sentence, queued so lines are read one at a time.
        if ev.text and ev.text ~= '' then
            -- SAYING YOUR NAME IS TELLING V YOUR NAME. Here because this is where the SPOKEN half
            -- arrives -- narration and action tags are stripped before this event, so a stage direction
            -- containing the name cannot trigger disclosure.
            --
            -- BEFORE THE CAPTION IS BUILT: "Name's Kayla" is the line that discloses, so captioning
            -- first labelled the introduction with the label they were introducing themself out of --
            -- V read "Joytoy: Name's Kayla". targetForTurn, not _uiTarget: they may be finishing while
            -- V types at somebody else, and a name said in that tail still counts.
            local spokenBy = targetForTurn(ev)
            if IsDefined(spokenBy) then
                local toId = (type(ev.toNpcId) == 'string' and ev.toNpcId ~= '') and ev.toNpcId or nil
                local toBody
                if toId then
                    pcall(function() toBody = Reply.BodyOf(toId) end)
                    if not IsDefined(toBody) then pcall(function() toBody = Party.BodyOf(toId) end) end
                end
                -- The speaker's group is ConversationGroup's own record; no copy of it rides the turn.
                ConversationGroup.NoteNpcSpeech({
                    requestId = ev.requestId, index = ev.index,
                    body = spokenBy, npcId = ev.npcId,
                    toNpcId = toId, toBody = toBody,
                })
                NCN.NoteSpokenName((NCN.NpcIdOf(spokenBy)), spokenBy, tostring(ev.text))
            end

            -- WHAT THE ADDRESSEE WILL BE ANSWERING -- the spoken half, not `done`.fullText, which still
            -- carries [NARRATION: ...] on a spoken turn. Buffers nothing for a turn V is in.
            Reply.NoteSpoken(ev.requestId, tostring(ev.text), ev.toNpcId)

            -- THE SAME LINE FOR PHASE TWO. Not a duplicate: the buffer above gates on toNpcId and so
            -- holds nothing for a conversation with V, which is exactly when an argument is resolved.
            -- One slot, replaced by the next requestId.
            ActionArgs.NoteSpoken(ev.requestId, tostring(ev.text), ev.npcId, ev.playerLine)

            -- THE SCOPE IS THE EXCHANGE WHERE THERE IS ONE, the requestId otherwise. A new scope clears
            -- the queue and the same scope appends -- right for "V asked something else", wrong for "the
            -- other person answered", since beat 2 is a new requestId in the SAME performance.
            --
            -- `spokenBy` is read above for the disclosure check and handed on rather than looked up
            -- again: it is WHO to hang the bubble over when the overhead surface is in force, and nil
            -- (a body gone, a world we have left) falls back to the banner for that line.
            --
            -- NOT ON A CALL -- the fourth face-to-face behaviour keyed on IsTurn(). With no body the
            -- bubble declines and the line lands on the centre-screen banner, which reads as somebody
            -- standing in the room; the voice is in V's ear and the call card already names them.
            -- Only the CAPTION is dropped: everything above is the "they spoke" edge, not a caption.
            -- Nothing is queued, so a call's lineStart is REFUSED as "no longer queued" -- expected,
            -- not a miss.
            if not Call.IsTurn(ev.requestId) then
                local speakerName = npcNameForTurn(ev)
                -- `turn` + `index` are the identity the lineStart cue names it by.
                -- `npcId` IS THE LANE -- no group id, which answers differently at the two moments of one
                -- turn and split a reply across two bubbles. §6d.
                NCN.QueueCaption(Reply.ScopeFor(ev.requestId, ev.toNpcId, ev.npcId) or ev.requestId,
                                 speakerName .. ': ' .. tostring(ev.text), true,
                                 { body = spokenBy, name = speakerName, npcId = ev.npcId,
                                   turn = ev.requestId, index = ev.index,
                                   lang = ev.lang, original = ev.original })
            end
        end

    elseif t == 'narration' then
        -- What the NPC DID, not what it said. Never voiced (the DLL routes only the spoken half to TTS);
        -- queued rather than shown at once, so "*chuckles*" keeps its place in the performance.
        if _showNarration and ev.text and ev.text ~= '' then
            -- Same scope as the speech it belongs to, or the gesture supersedes the line it was queued
            -- behind. Same body too: a gesture belongs over the head that made it, not on the banner
            -- while the sentence around it is a bubble.
            --
            -- AND THE SAME LANE, which is why nothing here looks one up. This event is emitted before
            -- the sentence it belongs to, so any answer read at this moment is the one from before this
            -- reply: 8 gestures stood beside their own sentence over one head on 2026-09-27. The lane
            -- is `ev.npcId`, the same value the sentence carries. §6d.
            local gestureBy = npcNameForTurn(ev)
            NCN.QueueCaption(Reply.ScopeFor(ev.requestId, ev.toNpcId, ev.npcId) or ev.requestId,
                             gestureBy .. ' *' .. tostring(ev.text) .. '*', false,
                             { body = targetForTurn(ev), name = gestureBy, npcId = ev.npcId })
        end

    elseif t == 'gm' then
        -- THE GAME MASTER DECIDED SOMETHING. Native has already refused what it can (unknown speaker, an
        -- act outside that candidate's can[], an act a refused want covers) and COERCED the rest -- a
        -- target nobody answers to arrives as V, not as a refusal -- so what arrives is dispatchable
        -- or `None`. `None` is the common answer and still arrives as an event:
        -- a tick that emitted nothing would be indistinguishable from a broken loop.
        local gmId, gmTopic, gmTo, gmToId, gmAct = EventRoute.GmWant(ev, print)
        local gmNow = NCN.SessionEpoch()
        if gmId and gmAct ~= 'Speak' then
            -- Somebody not here: V's phone, or nothing. `ev.cue` is their own line when a cue woke this.
            GmPhone.Dispatch(gmAct, gmId, gmTopic, type(ev.cue) == 'string' and ev.cue or nil)
        elseif gmId then
            -- The topic is a DIRECTION, not a line: it occupies V's turn slot as a stage direction and
            -- the chat model writes the words with the persona behind it. A GM that wrote dialogue would
            -- make every NPC sound like the same person.
            --
            -- THE BODY THE DIGEST OFFERED, by the event's eid: nil when they left the world since, or the
            -- reply was read in one we have left. Not a re-scan: a nearest-8 one lost Panam at 12.6 m
            -- behind nearer strangers (2026-10-01).
            local target = Bodies.FromNative(ev.eid, ev.epoch, gmNow)
            if IsDefined(target) then
                -- kind='direction': NOBODY SAID THIS. Without it Brain files the stage direction as a
                -- line V spoke, and every later prompt renders it back as V's dialogue -- when the GM's
                -- whole point is that V did not prompt this.
                -- WHO IT IS FOR rides along, already a NAME (native copies it off the digest that
                -- offered them). `addressee` alone reaches the memory row and later
                -- prompts, NOT this turn's -- no template reads it -- so the name goes in the stage
                -- direction too. That is the only half the speaker's model can see, and it is the
                -- shape debug/panels/Gm.lua already uses.
                -- cause='gm' rides ctx.input into turns.jsonl: other event turns are directions too.
                -- `gm` is the want this turn answers. The brain settles it: `yes` at the first spoken
                -- word, `overtaken` if the turn ends without one (a mimed reply costs the hold only).
                -- The want, stamped NOW: its reply row is filed at this game time, and the digest's
                -- caused-line claim matches the two within a second.
                local gmSpeech = { kind = 'direction', cause = 'gm',
                                   gm = { npcId = gmId, act = 'Speak', topic = gmTopic,
                                          atGame = NCN.GameSeconds() } }
                local aimedAt = (gmToId ~= nil and gmToId ~= gmId) and gmTo or nil
                if aimedAt then gmSpeech.addressee = aimedAt end
                -- NOT toNpcId. That declares a turn to be a BEAT in an exchange Reply never opened,
                -- and OnTurnDone then refuses it with "no exchange open". Reply.lua:167 owns that rule.
                local said, gmWhy = runEventTurn(target, '(something occurs to you about '
                                                  .. (gmTopic ~= '' and gmTopic or 'the moment')
                                                  .. ', and you say it to '
                                                  .. (aimedAt or 'V') .. ')',
                                          gmSpeech)
                -- THE HEAD, BY BODY. Only after the turn is committed, and only on the directed case:
                -- OnTurnStart already wrote V, and 'told' is the reason that moves the feet as well.
                if said and aimedAt then
                    local aimBody = Bodies.FromNative(ev.toEid, ev.epoch, gmNow)   -- a digest candidate too
                    if aimBody then
                        Facing.Aim(target, aimBody, 'told')
                    else
                        print('[NightCityNet][gm] cannot aim at "' .. gmToId .. '" -- no body found')
                    end
                end
                if not said then
                    -- The world moved between the digest and the answer (free-to-speak.md: dropped, not held).
                    -- Telling native is what stops it re-raising the same beat immediately.
                    print('[NightCityNet][gm] ' .. gmId .. ' overtaken -- ' .. tostring(gmWhy))
                    NCN.GmResolve(gmId, 'Speak', 'overtaken')
                end
            else
                print('[NightCityNet][gm] ' .. gmId .. ' is no longer reachable -- dropped')
                NCN.GmResolve(gmId, 'Speak', 'overtaken')
            end
        end

    elseif t == 'emotion' then
        -- THE MODEL'S OWN EXPRESSION, PER SENTENCE. The DLL captures [EMOTION: x] mid-stream and emits it
        -- BEFORE that sentence's audio, so the face changes with the line rather than after the reply.
        -- Same applyEmotion the debug panel uses: loads the rig and clips, sets the emotion on that
        -- npcId's runtime, holds it in the drive loop so it survives the silence afterwards.
        -- targetForTurn is the epoch gate (ids repeat across saves); the DLL takes the body by eid.
        if IsDefined(targetForTurn(ev)) and ev.emotion and ev.emotion ~= '' then
            local ans, why = NCN.SpeakerEmotion(ev.npcId, ev.bodyEid, tostring(ev.emotion), 0.85, ev.requestId)
            Log.Trace(string.format('[NCN][emo] turn %s sentence %s -> %s = %s',
                                    tostring(ev.requestId), tostring(ev.index), tostring(ev.emotion),
                                    ans and (ans.stale and 'stale' or 'applied') or tostring(why)))
        end

    elseif t == 'addressee' and (ev.requestId == 0 or ev.requestId == nil) then
        -- THE CLASSIFIER'S ANSWER, seconds after the turn ended and keyed on the PERSON -- there is
        -- no turn row left to look the speaker up in. It both aims the head and opens the exchange,
        -- and those are the same moment, which is why arriving late costs nothing.
        -- The aim happens INSIDE FromAddressee, off the body it already resolved: doing it here by
        -- NAME split a stranger's comma-bearing label and pointed the head between two people.
        local opened, why = Reply.FromAddressee(ev)
        -- Same rescope as the `done` path: `why` is the pair key when it opened. This route lands
        -- SECONDS after the turn, so the speaker's lines have long since been shown -- but a held
        -- one (no clip, or still queued) would be dropped by the answer just the same.
        if opened then NCN.ChangeCaptionScope(why, nil, ev.npcId) end
        Log.Trace(string.format('[NCN][addressee] %s -> %s (%s) = %s (%s)',
                                tostring(ev.npc), tostring(ev.to), tostring(ev.outcome),
                                tostring(opened), tostring(why)))

    elseif t == 'addressee' then
        -- WHO THIS LINE IS FOR, per sentence; the named one turns to the speaker. `home` = back to whoever
        -- the turn answers (the turn start's aim again); `aim` false = the head is there already.
        -- Not on a call: the other party is not in the room, so their Nearby names are not here.
        local body = targetForTurn(ev)
        if not IsDefined(body) then
            print('[NCN][aim] turn ' .. tostring(ev.requestId) .. ' has no body -- [TO: '
                  .. tostring(ev.to) .. '] dropped')
        elseif ev.to and ev.to ~= '' and not Call.IsTurn(ev.requestId) then
            -- Every TAGGED line is filed by its tag; an untagged one falls back to the turn's addressee.
            if ev.tagged ~= false then ConversationGroup.NoteAddressee(ev.requestId, ev.index, ev.to) end
            local toNpcId = (type(ev.toNpcId) == 'string' and ev.toNpcId ~= '') and ev.toNpcId or nil
            local aimed, why = true, 'already there'
            if ev.aim == false then
                -- filed above; nothing to move
            elseif ev.home == true and toNpcId then
                aimed, why = Facing.OnTurnStart(body, toNpcId)
            else
                aimed, why = Mentions.AimAtNames(body, tostring(ev.to))
            end
            Log.Trace(string.format('[NCN][aim] turn %s sentence %s -> %s = %s (%s)',
                                    tostring(ev.requestId), tostring(ev.index),
                                    tostring(ev.to), tostring(aimed), tostring(why)))
        end

    elseif t == 'lineStart' then
        -- AudioOut, the moment a clip begins. The caption queue already has it, straight from the DLL.
        -- THE WAIT IS OVER THE MOMENT THEY SPEAK. First of the four exits (see VoiceWait's header);
        -- the others are `done`, `error` and the session going away.
        VoiceWait.Hide(ev.npcId)

    elseif t == 'speak' then
        -- The DLL is PLAYING this audio via miniaudio. Claim the speaker's body so its pose can be
        -- pushed for 3D spatialization; the DLL holds it until the queue drains (audioDone).
        --
        -- NOT ON A CALL: the caller is not in the room, so binding a body would spatialize their voice
        -- onto a bystander's head and drive THAT jaw. With no voice target the DLL pushes no pose, which
        -- is what a call wants -- in-ear, not positional.
        local speakerBody = targetForTurn(ev)
        -- Whose facial rig to solve, and the body for the pose push. Both live in the DLL's record because
        -- they are read together every frame, and the id drifting from the body is a shipped bug.
        -- `npc` is the name the turn was started with, NOT the V-facing label: that would key the facial
        -- rig on "Joytoy" for an undisclosed body and lose the pose deltas we ship.
        local facialName = ev.npc
        if IsDefined(speakerBody) and not Call.IsTurn(ev.requestId) then
            local ans, why = NCN.BindSpeaker('voice', ev.npcId, ev.bodyEid, { name = facialName, turn = ev.requestId })
            if not ans then print('[NCN][voice] speaking body not bound -- ' .. tostring(why)) end
            -- A voice with no turn id (the panel's overlap test) names the default runtime instead.
            if (ev.npcId == nil or ev.npcId == '') and facialName and facialName ~= '' then
                NCN.SetFacialCharacter(facialName)
            end
        end

    elseif t == 'audioDone' then
        -- The face's half of this was applied in the DLL as it was emitted (the speaker record).

        -- THE FLOOR IS FREE. An exchange's next beat is generated on `done` but must not SOUND until the
        -- previous speaker has stopped -- text finishes seconds before the audio does.
        Reply.OnAudioDone(ev)

        -- WHOSE audio finished. Unscoped, a ripperdoc two metres away ends the call -- see the
        -- header on Call.OnAudioDone, whose gate 38988b93 left unreachable by dropping this argument.
        Call.OnAudioDone(ev.npcId)   -- fires a hang-up she armed while her last words were playing

    elseif t == 'action' then
        -- WHICH VERB WAS ALREADY DECIDED, in native, against action/ActionCatalog: the event carries
        -- `verb` (a catalog id, '' for an anim pose or an unknown string), `tail` and `needsBody`.
        -- This branch used to hold three more resolutions of the same string -- a hang-up literal,
        -- six selfie spellings and an alias map -- and they had drifted from the table and from each
        -- other. Everything they did is now inside Actions.OnTag. docs/design/action-catalog.md §7
        --
        -- The target captured at turn start, including a turn still FINISHING while V types: if V does
        -- not interrupt, that turn completes and its action is theirs to perform. (Gating on
        -- _activeTurnId dropped it.) The event's body first, then the phone's own record: a phone turn
        -- names no body on its events, and this is the body its menu was built against.
        Actions.OnTag(ev, targetForTurn(ev) or phoneBodyFor(ev.requestId))

    elseif t == 'fightEnded' then
        -- AN ATTACK FIGHT WAS TAKEN BACK, by the DLL's own end check or a Stop: the gun goes away.
        Actions.OnFightEnded(ev)

    elseif t == 'aimLook' then
        -- A native standoff raised or lowered a gun: a follower's follow faces V while it is up
        -- (npc-weapon-aim.md §4.2). The follow is Lua's (AIControl), so this is its door.
        local body = Bodies.FromNative(ev.eid, ev.epoch, NCN.SessionEpoch())
        if IsDefined(body) then AIControl.SetFollowLookAt(body, ev.at == 'V' and Game.GetPlayer() or nil) end

    elseif t == 'reaction' then
        -- A reaction group the DLL released: Lua finds the body and raises the turn (event-reactions.md §3.5).
        local okR, errR = pcall(Reactions.DeliverGroup, ev)
        if not okR then
            print('[NCN][react] group FAILED: ' .. tostring(errR) .. ' -- the memories landed, the turn did not')
        end

    elseif t == 'vcombat' then
        -- V's combat values moved; the DLL owns the fight flag (npc-state.md "V's fight, read natively").
        if onVCombat then onVCombat(ev) end

    elseif t == 'follow' then
        -- tick:follow found a member whose body has left the world; letting go is Lua's (follow-native.md §5).
        if ev.kind == 'free' then
            local body = Bodies.FromNative(ev.eid, ev.epoch, NCN.SessionEpoch())
            if body then
                AIControl.FreeFollower(body)
            else
                print('[NCN][follow] ' .. tostring(ev.npcId) .. ': free asked, body not found this frame -- kept')
            end
        end

    elseif t == 'copy' then
        -- A native copy release finished: the retirement watch and the caller's cleanup (AIControl).
        AIControl.OnCopyEvent(ev)

    elseif t == 'ft' then
        -- The DLL decided a fast travel's followers: a leave, or a rebuild to run (fast-travel-native.md).
        local okF, errF = pcall(AIControl.OnFastTravelEvent, ev)
        if not okF then print('[NCN][ai] fast-travel ' .. tostring(ev.kind) .. ' threw -- ' .. tostring(errF)) end

    elseif t == 'carried' then
        -- The DLL decided somebody V carries is rebuilt, held waiting, or gave up (carried-to-native.md §5b C5).
        require('npc/Rebuild').OnEvent(ev)

    elseif t == 'puppet' then
        -- The reds death and condition hooks, decided in the DLL; the voice and the party mirror are Lua's.
        if ev.kind == 'silence' then
            for _, id in ipairs(type(ev.ids) == 'table' and ev.ids or {}) do Speaking.SilenceFor(id) end
        elseif ev.kind == 'permadeath' and type(ev.npcId) == 'string' and ev.npcId ~= '' then
            Party.Leave(ev.npcId, 'died (permadeath)')
            NCN.ReleaseCarried(ev.npcId, { bodyGone = true })
            print('[NCN][carried] ' .. ev.npcId .. ' died for good (down.crowd_permadeath) -- never rebuilt')
        end


    elseif t == 'double' then
        -- V's stand-in arrived, or never will: the caller's callback (Scene.Double, rtti/Natives_AnimDouble.cpp).
        Scene.Double.OnSettled(ev)

    elseif t == 'approach' then
        -- Somebody came within earshot of V (the native ring, native-ring.md): one of ours turns to look. A body
        -- from a world we left, or one already gone, resolves to nil.
        local now, nowWhy = NCN.SessionEpoch()
        if now == nil and not _approachEpochTold then
            _approachEpochTold = true
            print('[NCN][ring] cannot tell which world an approach is from (' .. tostring(nowWhy) .. ') -- dropping them')
        end
        local body = Bodies.FromNative(ev.eid, ev.epoch, now)
        if body then Facing.OnApproach(body) end

    elseif t == 'greet' then
        -- The native ring decided somebody of ours says hello, and the words (world/Greeting); here the turn
        -- starts as the game master's does. Not toNpcId: that marks a beat of an exchange Reply never opened.
        local now = NCN.SessionEpoch()
        local who = tostring(ev.npcId or ev.eid)
        local body = Bodies.FromNative(ev.eid, ev.epoch, now)
        local toBody = ev.toNpcId ~= 'V' and Bodies.FromNative(ev.toEid, ev.epoch, now) or nil
        if now == nil then
            if not _greetEpochTold then
                _greetEpochTold = true
                print('[NCN][greet] no session epoch -- cannot tell which world a greeting is from; dropping them')
            end
        elseif not IsDefined(body) or (ev.toNpcId ~= 'V' and not IsDefined(toBody)) then
            print('[NCN][greet] ' .. who .. ' -> ' .. tostring(ev.toNpcId) .. ': gone, or from a world we left -- no greeting')
        else
            local speech = { kind = 'direction', cause = 'greeting', addressee = ev.addressee }
            local started, greetWhy = runEventTurn(body, ev.text, speech)
            local said = started == true
            if said and toBody then Facing.Aim(body, toBody, 'told') end
            local apart = tonumber(ev.apartS) or -1
            print('[NCN][greet] ' .. who .. ' -> ' .. tostring(ev.addressee or 'V') .. ', apart '
                  .. (apart < 0 and 'never/unknown' or (math.floor(apart) .. ' game s')) .. ': '
                  .. (said and 'turn started' or ('turn refused -- ' .. tostring(greetWhy))))
        end


    elseif t == 'orders.done' then
        -- A native order list ended (order-queue-native.md §4); its caller's onDone runs.
        NCN.OrdersDone(ev)

    elseif t == 'pose.run' then
        -- A pose's walk, host wait and mount ended in the DLL (anim/PoseRun); its caller's onDone runs.
        NCN.PoseRunDone(ev)

    elseif t == 'call.foreign' then
        -- The DLL joined or adopted a call V dialled on the game's phone (call-watch-native.md §5).
        Call.OnForeign(ev)

    elseif t == 'studio' then
        -- The DLL's holo studio is ready, or never will be (vision/Studio); the Start that asked hears it.
        NCN.StudioDone(ev)

    elseif t == 'shoot' then
        -- One picture ended in the DLL (vision/Shoot); its caller's done runs.
        NCN.ShootDone(ev)

    elseif t == 'ctx.built' then
        -- An in-person context finished over its frames (context-build-native.md §13.8); its turn starts.
        NCN.ContextBuilt(ev)

    elseif t == 'scene.play' then
        -- A paired scene moved on in the DLL (anim/ScenePlay); its caller hears it, and a release finishes in Scene.
        require('anim/Scene').OnPlay(ev)
        NCN.ScenePlayDone(ev)

    elseif t == 'modevent' then
        -- What other mods hear of a scene (rtti/ModEvents.cpp); the CET ones' listeners run here.
        ModEvents.Handle(ev)

    elseif t == 'car.phantom' then
        -- A seat held by a body that is no person, asked to leave by the DLL's car ride (car-ride-native.md §2).
        JohnnyNpc.OnPhantomYield(ev.eid)

    elseif t == 'routine' then
        -- What the native routine tick fired this frame; a world since left is not this one's steps.
        if ev.epoch == nil or ev.epoch == NCN.SessionEpoch() then Routines.Handle(ev.events) end

    elseif t == 'travel' then
        -- The DLL's travel tick: a body to make near V, or a journey it ended (npc-journey-legs.md §8).
        Travel.OnTravelEvent(ev)

    elseif t == 'locator' then
        -- The DLL's sweep handed our copy over to the scene body and took it off the roster (locator-native.md §3):
        -- the rest of the leave, and not rebuilt on the next load. The DLL only sends this for a copy.
        if ev.kind == 'handover' and type(ev.key) == 'string' and (ev.epoch == nil or ev.epoch == NCN.SessionEpoch()) then
            Party.Leave(ev.key, 'handed over to the scene body')
            NCN.StopCarrying(ev.key, 'handed over to the scene body')
        end

    elseif t == 'embody' then
        -- The DLL released a body of ours, or it has gone (npc-journey-legs.md step 5b).
        Embodiment.OnEvent(ev)

    elseif t == 'convoEnd' then
        -- A conversation with V is over, decided and counted natively; the mode, the mute and the face are ours.
        if ev.epoch == nil or ev.epoch == NCN.SessionEpoch() then ConversationEnd.OnEnded(ev) end

    elseif t == 'resolved' then
        -- PHASE TWO CAME BACK, seconds later and after the NPC has probably finished speaking -- which is
        -- the point: say it, then do it. ActionArgs re-checks the pick against the LIVE options and holds
        -- the body as a ref, so a resolution outliving its NPC lands on nothing rather than a freed
        -- pointer.
        --
        -- NOT KEYED ON THE TURN: `requestId` rides along for the log and the panel, but the pick matches
        -- on (npcId, verb) -- the resolution belongs to the PERSON who decided, and a superseded turn
        -- should not lose them their meal.
        ActionArgs.OnResolved(ev)

    elseif t == 'selfie' then
        -- PHASE TWO OF A SELFIE CAME BACK: the five picks and the line. Shoot, then send.
        Selfie.OnEvent(ev)

    elseif t == 'thinking' then
        -- TWO REASONS ARE SHOWN: `waiting = 'voice'` (the brain holds this reply while it clones the
        -- voice, 6.4-10.8 s measured) and 'persona' (it waits for the NPC's persona sheet, up to 8 s,
        -- npc-persona-synthesis.md §4a). VoiceWait owns the bubble and its hide; every exit below calls
        -- it. Ordinary thinking still shows nothing: a marker on every turn would be noise.
        -- `holder` = 'player' when it is V's clone the reply waits on, 'persona' for the sheet.
        if (ev.waiting == 'voice' or ev.waiting == 'persona') and ev.npcId then
            local ok, why = VoiceWait.Show(ev.npcId, targetForTurn(ev), ev.npc, ev.holder)
            if not ok then Log.Trace('[NCN][voicewait] not shown: ' .. tostring(why)) end
        end

    elseif t == 'voice' then
        -- waitEnd comes out of RunTurn's cleanup, which runs on every exit including a cancel -- the
        -- one path with no done/error. The other stages are the panel's; nothing here acts on them.
        if ev.stage == 'waitEnd' and ev.npcId then VoiceWait.Hide(ev.npcId, ev.holder or 'turn') end
        -- ...EXCEPT the one the player has to be told about. Out of credits or a refused key means
        -- every NPC is mute until somebody acts, and until now that was a log line behind a game
        -- that merely looked broken. Native latches it, so this fires once and not once per line.
        if ev.stage == 'nocredit' then
            local msg = tostring(ev.message or 'voice is off')
            print('[NightCityNet] ' .. msg)
            NCN.ShowWarning('[NightCityNet] ' .. msg, 10)
        end

    elseif t == 'done' then
        -- A TURN THAT NEVER SPOKE still owes the bubble a hide: a texted reply, a refusal, an empty
        -- one. `lineStart` covers the spoken case and this covers every other way a turn can end.
        -- The TURN's hold only: its reply can be queued behind V's line while V's clone is running.
        VoiceWait.Hide(ev.npcId, 'turn')
        -- Turn finished cleanly; log fullText if present. Its face edge was applied in the DLL.
        if ev.fullText and ev.fullText ~= '' then
            print('[NightCityNet] Turn ' .. tostring(ev.requestId) .. ' done. ' ..
                  'Full: ' .. tostring(ev.fullText):sub(1, 120))
        end
        -- An SMS reply belongs in the thread, not the HUD. Only `done` carries the whole message --
        -- `sentence` events are the streaming path, and a text arrives at once.
        -- A game-master text lands on its own `done` (phone/GmPhone). A reply to V waits for its thread's
        -- typing beat; the turn already filed it as their line, so the door files nothing.
        GmPhone.OnDone(ev)
        local smsFor = _smsTurns[ev.requestId]
        if smsFor then
            _smsTurns[ev.requestId] = nil
            local text = tostring(ev.fullText or '')
            if text == '' then
                NCN.PhoneAbortWait(smsFor)
            else
                local sent, why = Phone.Text(tostring(ev.npcId or ''), text,
                                             { reply = true, file = false, contactId = smsFor })
                if not sent then
                    NCN.TracePhone('  -> reply to ' .. smsFor .. ' not delivered: ' .. tostring(why))
                    NCN.PhoneAbortWait(smsFor)
                end
            end
        end
        Call.OnDone(ev.requestId, ev.fullText)
        -- WAS THIS SAID TO SOMEBODY? If so they answer, and this call is the whole of "NPC A speaks to
        -- NPC B and B replies". BEFORE forgetTurn, which drops the row carrying the addressee.
        Reply.OnTurnDone(ev)
        -- SOMEBODY WAS SPOKEN TO -> that person answers. Before forgetTurn, which drops the row
        -- Reply reads the speaker from.
        --
        -- The reason is BOUND and logged. Eight of FromDone's nine refusals print nothing, so "the
        -- NPC was addressed and never answered" looked identical to the event never arriving --
        -- which is exactly the hour that went into 'aimed at V' on 2026-08-23.
        -- `whyNot` IS THE PAIR KEY when it opened -- OpenFrom returns (true, key). Handing it to the
        -- captions moves this turn's still-unshown lines onto the exchange's own name, so the
        -- answer arriving under that name appends instead of superseding. Without it the opening
        -- line of every exchange is dropped unseen; with a voice that is invisible, with TTS down it
        -- is the whole greeting.
        local answered, whyNot = Reply.FromDone(ev)
        if answered then
            NCN.ChangeCaptionScope(whyNot, ev.requestId)
        elseif whyNot and whyNot ~= 'aimed at V' then
            Log.Trace('[NCN][reply] turn ' .. tostring(ev.requestId) .. ' nobody answers -- ' ..
                      tostring(whyNot))
        end
        -- UNCONDITIONAL, unlike the two slots below: every turn is filed, so every turn is released. A
        -- row left behind holds a body ref from a session that may be going away.
        forgetTurn(ev.requestId)
        -- Clear active-turn indicator only if this is the request we track
        if ev.requestId == _activeTurnId then
            _activeTurnId   = nil
            _activeTurnName = ''
        end
        -- They finished on their own: V never interrupted, so there is nothing left to cut off.
        if Speaking.Id() == ev.requestId then Speaking.Set(nil) end

    elseif t == 'error' then
        -- The failure path, and the one that would otherwise leave "[NCN: Processing ...]" over a
        -- head for the rest of the session -- nothing expires an overhead line.
        VoiceWait.Hide(ev.npcId)
        local stage = tostring(ev.stage or 'unknown')
        local msg   = tostring(ev.message or 'Unknown error')
        print('[NightCityNet] Error [' .. stage .. ']: ' .. msg)
        -- A provider failure carries what the player can do about it; the raw reason stays in the log.
        if ev.advice then
            NCN.ShowWarning('[NightCityNet] ' .. tostring(ev.advice), 10)
        else
            NCN.ShowWarning('[NightCityNet] Error (' .. stage .. '): ' .. msg, 6)
        end
        -- A failed SMS turn produces no bubble, and the bubble is what stops the typing dots -- so they
        -- would spin for ever on somebody who is never going to answer.
        if _smsTurns[ev.requestId] then
            NCN.PhoneAbortWait(_smsTurns[ev.requestId])
            _smsTurns[ev.requestId] = nil
        end
        GmPhone.OnError(ev.requestId)
        Call.OnError(ev.requestId, msg)
        forgetTurn(ev.requestId)
        if ev.requestId == _activeTurnId then
            _activeTurnId   = nil
            _activeTurnName = ''
        end
        if Speaking.Id() == ev.requestId then Speaking.Set(nil) end

    elseif t == 'turnEnd' then
        -- NATIVE LET THE TURN GO, however it ended: a cancel, a barge-in or a box V backed out of
        -- included. Releasing twice after `done` / `error` already did is a no-op.
        -- A mic turn cancelled while it was being recognised gets no transcript, so it lets go here.
        if Mic.held and Mic.held.id == ev.requestId then Mic.held = nil end
        Log.Trace(('[NCN][turns] turn %s (%s) ended %s, started=%s')
                  :format(tostring(ev.requestId), tostring(ev.npcId), tostring(ev.why),
                          tostring(ev.started)))
        if ev.requestId == _activeTurnId then
            _activeTurnId   = nil
            _activeTurnName = ''
        end
        if Speaking.Id() == ev.requestId then Speaking.Set(nil) end
        forgetTurn(ev.requestId)

    else
        -- Unknown event type -- ignored on purpose.
    end
end

-- ==========================================================================
-- onDraw -- the ImGui text input box (legacy fallback; the DLL's chat box is the shipped path)
-- ==========================================================================
-- onDraw runs on the RENDER thread, where game/script calls race the script VM (wild-pointer CTDs; see
-- debug/DebugMenu.lua). Handlers queue game calls here and onUpdate drains them on the game thread.
local _drawQueue = {}

-- A FUNCTION, NOT A REGISTRATION. CET keeps one onDraw callback per mod and assigns it, so this
-- being its own registerForEvent meant the debug menu's replaced it -- silently, for months. Every
-- draw is dispatched from the ONE handler further down.
local function drawInputBox()
    -- If UI was opened but no NPC detected, close and warn
    if _uiOpen and _uiPending and not IsDefined(_uiTarget) then
        _uiOpen    = false
        _uiPending = nil
        _uiTarget  = nil
        _drawQueue[#_drawQueue + 1] = function() NCN.ShowWarning('NPC Not Detected', 5) end
        return
    end

    if not _uiOpen then return end

    ImGui.SetNextWindowSize(700, 200, ImGuiCond.FirstUseEver)
    if ImGui.Begin('NightCityNet — Enter dialogue') then
        ImGui.Text('Enter your dialogue (press Send when ready)')

        -- InputTextMultiline: returns current text + (ignored) selection
        local newText, _ = ImGui.InputTextMultiline('', _uiText or '', 1000, 600, 50)
        if newText ~= '' then
            _uiText = newText
        end

        local clicked = ImGui.Button('Send', 100, 50)
        if clicked and _uiPending ~= nil then
            local text    = _uiText or ''
            local pending = _uiPending
            if text ~= '' then
                _drawQueue[#_drawQueue + 1] = function()
                    NCN.ShowPlayerLine(text)
                    NCN.PushUserText(pending, text)       -- kick off the turn
                end
            end
            -- Close the box
            _uiOpen    = false
            _uiText    = ''
            _uiPending = nil
        end
    end
    ImGui.End()
end

-- ==========================================================================
-- Debug overlay -- the hotkey and the overlay-open tracking. The DRAWING is in the single onDraw
-- below: CET keeps one callback per event, so a handler of its own would REPLACE the box above
-- rather than coexist with it. The old comment here claimed aggregation and was wrong.
-- ==========================================================================
registerForEvent('onOverlayOpen',  function()
    _overlayOpen = true
    pcall(function() if DebugMenu.SetOverlayOpen then DebugMenu.SetOverlayOpen(true) end end)
end)
registerForEvent('onOverlayClose', function()
    _overlayOpen = false
    pcall(function() if DebugMenu.SetOverlayOpen then DebugMenu.SetOverlayOpen(false) end end)
end)

-- THE ONLY onDraw REGISTRATION BELOW THE BOX ABOVE, AND IT MUST STAY THAT WAY.
--
-- CET KEEPS ONE CALLBACK PER EVENT. `registerForEvent` ASSIGNS -- `m_onDraw = aCallback`,
-- ScriptContext.cpp:58 -- so a second registration silently REPLACES the first. It does not
-- aggregate, whatever the comment above onOverlayOpen used to claim.
--
-- That claim cost a session on 2026-08-20. A third onDraw was added for the collision overlay and
-- the debug window simply stopped appearing: no error, no throw, every OTHER mod's menu still
-- working (each mod is its own script context), and nothing in any log. The DebugMenu registration
-- had in turn been quietly killing the dialogue box's for far longer, which is why nobody noticed --
-- that box is a legacy fallback nobody opens.
--
-- So: ONE handler, dispatching in order. Adding a draw means adding a LINE HERE, never a second
-- registerForEvent. Each call is guarded so one throwing cannot take the others with it.
registerForEvent('onDraw', function()
    -- NO pcall AROUND EITHER OF THESE, and that is deliberate. Both open an ImGui window and close
    -- it themselves, so a pcall spanning them swallows the End on a throw: the window stack then
    -- grows every frame and it surfaces as the game's mouse look dying, never as a Lua error. The
    -- guard has to live INSIDE, around the body between Begin and End -- DebugMenu's panel loop and
    -- ContactWatch.DrawOverlay both do it that way.
    --
    -- A throw here therefore skips what follows for one frame. That is the lesser evil: a frame of
    -- missing dots against a permanently wedged overlay.
    drawInputBox()
    -- Overlay-gated: the debug window only renders while CET's overlay is up.
    if _overlayOpen then DebugMenu.Draw() end
    -- UNGATED: the collision dots mark bodies in the world, so they must be visible while playing.
    -- Draws nothing until the Anim tab switches it on, and touches no game object -- the DLL projected
    -- every point and Tick read them on the game thread, because onDraw is the RENDER thread.
    -- This one IS safe to protect: it balances Begin/End internally and guards its own body, so a
    -- throw escaping it has already left the stack clean.
    local okC, errC = pcall(ContactWatch.DrawOverlay)
    if not okC then print('[NCN][draw] ContactWatch.DrawOverlay threw: ' .. tostring(errC)) end
    -- UNGATED: the cache build runs at the MAIN MENU, where the overlay is not up. Draws nothing
    -- otherwise, and balances its own Begin/End -- see debug/CacheBar.lua.
    local okB, errB = pcall(CacheBar.Draw)
    if not okB then print('[NCN][draw] CacheBar.Draw threw: ' .. tostring(errB)) end
    -- UNGATED: the main menu, before any save. Balances its own Begin/End -- debug/MenuHint.lua.
    local okH, errH = pcall(MenuHint.Draw, _overlayOpen)
    if not okH then print('[NCN][draw] MenuHint.Draw threw: ' .. tostring(errH)) end
    -- UNGATED like the dots: the orbit's marker is watched while playing. Nothing until it runs.
    local okO, errO = pcall(AudioOrbit.DrawOverlay)
    if not okO then print('[NCN][draw] AudioOrbit.DrawOverlay threw: ' .. tostring(errO)) end
    -- UNGATED for the same reason: the probe is watched with the menu closed. Nothing until it runs.
    local okL, errL = pcall(LookProbeView.DrawOverlay)
    if not okL then print('[NCN][draw] LookProbeView.DrawOverlay threw: ' .. tostring(errL)) end
end)

registerHotkey('ToggleDebug', 'Toggle NightCityNet debug menu', function()
    DebugMenu.Toggle()
end)

-- V's gun on the ground: the surrender. The DLL does it all and says a refusal on screen (weapon-drop.md).
registerHotkey('DropWeapon', 'Drop the weapon in your hand (surrender)', function()
    if not Lifecycle.IsActive() then return end
    -- CET hears the raw key while the reds chat box has focus: a G typed into a line is not a drop.
    if NCN.CheckInputBoxOpen() then return end
    local ok, why = NCN.DropHeldWeapon()
    if ok == nil then print('[NCN][drop] could not drop: ' .. tostring(why)) end
end)

-- V MAKES THE MOVE. The same implementation the model's [ACTION: Intimate] reaches -- one dispatch,
-- two callers, which is this file's rule. `byPlayer` skips the consent card: the press IS V's answer.
--
-- WHOEVER V IS AIMING AT, and only that: pickTarget's ladder falls through to the nearest body, which
-- for this verb would start a scene with a passer-by V never looked at.
registerHotkey('IntimateAim', 'Make a move on the NPC in your crosshair', function()
    if NCN.CheckInputBoxOpen() then return end   -- a letter typed into the chat box, not a press
    local target
    pcall(function() target = Bodies.LookedAt() end)
    if not (IsDefined(target) and target:IsNPC()) then
        NCN.ShowWarning('Nobody in your crosshair', 4)
        return
    end
    if deceasedBlocksTurn(target) then return end
    local name = NCN.NameOf((NCN.NpcIdOf(target)), target)
    print('[NightCityNet] IntimateAim -> ' .. tostring(name))
    Actions.Apply('intimate', target, { arg = 'V', byPlayer = true })
end)

-- ==========================================================================
-- Hotkeys
-- ==========================================================================

-- V'S TURN AGAINST SOMEBODY IN THE ROOM, filed and not yet spoken: TalkType opens the box on it,
-- TalkMic listens on it. `inputMethod` is 'text' or 'voice'; `lap` times the steps. Returns the id, or nil.
local function openPlayerTurn(inputMethod, lap)
    -- nil: at key-press the text does not exist yet, so rules 2-5 pick a PROVISIONAL target and rule 1
    -- ("Panam, hey") fires later in submitInputTurn, which re-resolves with the typed text.
    local target, why, pickedId, room, carrier = pickTarget(nil)
    if carrier then
        -- The same handover as a body's, below: whoever is mid-line keeps talking until V sends.
        if _activeTurnId ~= nil then
            cancelSpeaking()
            Speaking.Set(_activeTurnId)
            _activeTurnId   = nil
            _activeTurnName = ''
        end
        lap('target')
        return startCarrierTurn(carrier, inputMethod)
    end
    if not IsDefined(target) or not target:IsNPC() then
        -- NO TARGET IS ALSO AN ESCAPE HATCH: if the widget is still up while Lua thinks it is closed,
        -- this key is the only way out (the box owns input, so Esc is the game's to route).
        if NCN.CheckInputBoxOpen() then
            NCN.CloseInputBox()
            print('[NightCityNet] no target, and the text box was still open -- forced it closed')
            return
        end
        -- NOBODY HERE, BUT JOHNNY CAN BE NAMED INTO BEING (johnny-conjure.md §3.1, §3.5): an id with no turn behind
        -- it. Typed, the box opens on it (the DLL's cancel on an unfiled id is a no-op); spoken, BeginListen files a
        -- listen-only row the transcript leaves through. Either way the send picks with the text in hand.
        if why == 'none' then
            local can, whyNot = JohnnyNpc.Conjurable()
            -- Already standing there: his name must be able to reach him whatever the gate says (he is named-only, so
            -- the press-time pick skips him by design).
            if not can and JohnnyNpc.IsUp() then can = true end
            if can then
                lap('target')
                _uiTarget = nil   -- a stale handle here would read as "same target" at send and swallow the line
                print('[NightCityNet] nobody here -- ' .. tostring(inputMethod) .. ' input on nobody; a name may conjure Johnny')
                return nextId()
            end
            print('[NightCityNet] nobody here, and Johnny is not conjurable: ' .. tostring(whyNot))
        end
        NCN.ShowWarning(PickTarget.NobodyLine(why), 5)
        return
    end
    lap('target')
    if sceneBlocksTurn() then return end
    if deceasedBlocksTurn(target) then return end
    lap('gates')

    -- LET THEM KEEP TALKING. Opening the box is not V speaking (see _speaking): the in-flight turn is
    -- handed over rather than cancelled, and submitInputTurn charges the interrupt only if V sends
    -- something. Esc then costs nothing.
    if _activeTurnId ~= nil then
        -- One slot, so whoever is in it is cut off now -- otherwise that voice runs on with nothing
        -- holding its id, unstoppable by the submit below. (Barely reachable: a press with the box open
        -- SENDS.) The slot carries only the id; the name and body ride the turn's events.
        cancelSpeaking()
        Speaking.Set(_activeTurnId)
        _activeTurnId   = nil
        _activeTurnName = ''
    end

    -- Offered, never waited on: the mic captures from this press. The name is asked again at send
    -- (Brain::PushUserText, game-assigned-names.md §5.3).
    NCN.OfferAll(turnBodies(target, room))
    local id  = nextId()
    lap('handover')
    -- The slot is taken now: the box and the mic open on this id, and the build lands a few frames on
    -- (context-build-native.md §13.8). Esc, a box that would not open or a newer turn there first drop it.
    _activeTurnId   = id
    _activeTurnName = ''
    _uiTarget       = target
    local returned = false   -- a landing inside StartContextBuild comes before the box is asked to open
    NCN.StartContextBuild(target, pickedId, inputMethod, nil, function(ctx, npcId, body)
        if _activeTurnId ~= id then return end
        -- Esc in the window cancels a turn the DLL has not filed, so no turnEnd clears the slot.
        if inputMethod == 'text' and returned and not NCN.CheckInputBoxOpen() then
            print('[NightCityNet] build landed on a closed box -- turn ' .. id .. ' dropped')
            forgetTurn(id)
            _activeTurnId, _activeTurnName, _uiTarget = nil, '', nil
            return
        end
        if ctx == nil or not NCN.StartTurn(ctx, id, body) then
            if ctx ~= nil then NCN.ShowWarning('[NightCityNet] StartTurn failed', 5) end
            if Mic.held and Mic.held.id == id then
                Mic.Drop(id, 'the turn would not start')
            else
                if NCN.CheckInputBoxOpen() then NCN.CloseInputBox() end
                forgetTurn(id)
                _activeTurnId, _activeTurnName, _uiTarget = nil, '', nil
            end
            return
        end
        print('[NightCityNet] StartTurn id=' .. id)
        _activeTurnName = turnNameFrom(ctx, body, npcId)
        _uiTarget       = body
        turnStarted(body, nil)
        noteTurnStart(body, npcId)   -- rule 3 (look-away) + start ConversationEnd's watch
        -- A name pending at the press: the Lua copies (the box's name, diary watch) are refiled once named;
        -- Brain refreshes the prompt and the events' `npc` at send (a judge rated "Joytoy", 2026-09-27).
        -- game-assigned-names.md §5.3.
        if NCN.OfferAll({ body }) then
            NCN.WhenNamed({ body }, function()
                local named = NCN.NameOf(npcId, body)
                if named == '' then return end
                if _activeTurnId == id then _activeTurnName = named end
                ConversationEnd.Note(npcId, named)
            end)
        end
        -- THE TALK TRIGGER: sheets for the target and the people the prompt lists nearby; the DLL holds the
        -- room while a name is on its way. Brain waits for the target's at send. npc-persona-synthesis.md §4a.
        local _, roomWhy = NCN.RequestRoom(npcId, body)
        if roomWhy then print('[NCN][persona] talk trigger not sent: ' .. roomWhy) end
    end, true)
    returned = true
    lap('build')
    -- An older DLL lands in this call: a turn refused there opens no box and no mic.
    if _activeTurnId ~= id then return nil end
    return id
end

-- TalkType: press once to open the text box, again to SEND. Reusing the key means we never need Enter,
-- which the game's dialogue wheel also consumes. Esc still cancels.
registerHotkey('TalkType', 'Talk to NPC (Type / press again to Send)', function()
    -- Already typing? This press is the "Send".
    if NCN.CheckInputBoxOpen() then
        print('[NightCityNet] TalkType (send)')
        NCN.SubmitInputBox()
        return
    end
    if Mic.held then return end   -- one input at a time: the mic key owns this turn until it lands

    print('[NightCityNet] TalkType pressed')

    -- Per-step ms from the press to the box being asked to open; chat-popup.md §5.2.
    local tPress = os.clock()
    local laps, tLap = {}, tPress
    local function lap(name)
        local now = os.clock()
        laps[#laps + 1] = ('%s %.1f'):format(name, (now - tLap) * 1000)
        tLap = now
    end

    -- THE RESCUE OUTRANKS THE MENU GATE. Refusing is right for the player's own menus, but our box has
    -- been seen to flip UI_System.IsInMenu true and leave it there -- and then refusing guarantees they
    -- stay stuck, since the box owns input and this key is all they have left. Unstick is a no-op when
    -- the menu really is someone else's, so this is safe on an ordinary press.
    if menuBlocksTurn() then
        local box = NCN.ReadInputBox()
        print('[NightCityNet] input ' .. tostring(box and box.diag or '(the chat box will not read)'))
        NCN.UnstickInputBox()
        return
    end

    -- ON A CALL, THIS KEY TALKS TO THE PHONE. Everything below picks a body out of the room, so with a
    -- call up V would type "where are you?" and a passer-by would answer while the caller waits.
    local call = Call.Active()
    if call then
        Call.Reply(call.contactId)
        return
    end
    lap('menu+call')

    -- A VANILLA MENU IS UP: the box names one of its choices and never starts a turn (voice-picks-vanilla-choice.md §5).
    local menu, menuWhy = NCN.ReadChoiceMenu()
    if menu then
        local cid = nextId()
        local opened, whyBox = NCN.OpenInputBox(cid)
        if opened then
            VanillaChoice.typed = { [tostring(cid)] = true }
        else
            print('[NightCityNet] TalkType: the box would not open over the choices -- ' .. tostring(whyBox))
        end
        return
    end
    if menuWhy ~= 'no menu' and menuWhy ~= 'missing' and menuWhy ~= 'off' then
        print('[NightCityNet] TalkType: choice menu unread -- ' .. tostring(menuWhy))
    end

    local id = openPlayerTurn('text', lap)
    if not id then return end

    -- The NATIVE in-game text box, not the CET overlay. It pushes the phone's ModalPopup context to
    -- block movement while typing; send -> submitInputTurn, Esc -> cancel. A turn with no box is an orphan
    -- that eats the next press cancelling itself, so it only survives if the box came up.
    local opened, whyBox = NCN.OpenInputBox(id)
    lap('open')
    -- The dot stays on who the box sends to while V types; nil (a carrier, a conjure) draws none.
    if opened then
        local held, whyHold = NCN.WriteTargetDotHold(_uiTarget)
        if not held then print('[NightCityNet] target dot hold not set -- ' .. tostring(whyHold)) end
    end
    print(('[NightCityNet] TalkType ms: %s | total %.1f (opened=%s%s)'):format(
        table.concat(laps, ', '), (os.clock() - tPress) * 1000, tostring(opened), whyBox and (' -- ' .. whyBox) or ''))
    if not opened then
        -- The DLL warns V itself when it could ask; a DLL without the native cannot, so say it here.
        if whyBox and whyBox:find('not a registered native', 1, true) then
            NCN.ShowWarning('[NCN] chat box unavailable -- the DLL is older than this Lua', 6)
        end
        NCN.CancelTurn(id)
        forgetTurn(id)
        _activeTurnId   = nil
        _activeTurnName = ''
    end
end)

--- KEY UP -- or what counts as one. Sends the capture for recognition, or drops a tap.
function Mic.Release()
    local h = Mic.held
    if not h or h.ended then return end
    if os.clock() - h.t0 < Mic.TAP_SEC then
        Mic.Drop(h.id, 'tap')
        return
    end
    h.ended = true
    if not NCN.EndListen(h.id) then
        Mic.Drop(h.id, 'release refused')
        return
    end
    NCN.ShowMessage('...', 3)
end

--- Per frame, behind the Lifecycle gate: a menu opened or the window left while the key is held
--- cancels the listen, and a key held past the cap is released for the player.
function Mic.Tick()
    local h = Mic.held
    if not h or h.ended then return end
    -- The release of a key held into an alt-tab never arrives. Unknown focus is not lost focus.
    local focused, known = NCN.ReadWindowFocus()
    if menuBlocksTurn() then
        Mic.Drop(h.id, 'menu opened')
    elseif known and not focused then
        Mic.Drop(h.id, 'the game window lost focus')
    elseif os.clock() - h.t0 > Mic.MAX_HOLD_SEC then
        Mic.Release()
    end
end

--- The DLL's status when speech-to-text can take a press, else nil with the reason on screen.
function Mic.Status()
    local okS, s = pcall(json.decode, NCN.GetStatus())
    s = (okS and type(s) == 'table') and s or {}
    -- sttRetry: no microphone was found, but THIS press looks again -- plug it in and press, no restart.
    if s.sttReady ~= true and s.sttLoading ~= true and s.sttRetry ~= true then
        NCN.ShowWarning('Speech-to-text is off: ' .. tostring(s.sttReason or 'no status'), 5)
        return nil
    end
    return s
end

-- TalkMic: HOLD to speak, release to send. The transcript lands as a `transcript` event and goes
-- through submitInputTurn like typed text. registerInput, not registerHotkey: only it sees the release.
registerInput('TalkMic', 'Talk to NPC (hold to speak)', function(keypress)
    if not keypress then
        Mic.Release()
        return
    end

    if Mic.held or NCN.CheckInputBoxOpen() then return end   -- one input at a time
    if menuBlocksTurn() then return end
    local s = Mic.Status()
    if not s then return end

    local call = Call.Active()
    local id
    if call then
        id = Call.ReplyByVoice(call.contactId)
        if not id then NCN.ShowWarning('Could not listen on this call', 4) return end
    else
        -- A VANILLA MENU IS UP: what V says picks one of its choices and never starts a turn (voice-picks-vanilla-choice.md §5).
        local cid = nextId()
        local listening, choiceWhy = NCN.StartChoiceListen(cid)
        if listening then
            Mic.held = { id = cid, t0 = os.clock(), ended = false }
            NCN.ShowMessage(s.sttLoading and 'Listening... (speech-to-text still loading)' or 'Listening...', 10)
            return
        end
        if choiceWhy ~= 'no menu' and choiceWhy ~= 'missing' and choiceWhy ~= 'off' then   -- off: the key as before
            print('[NightCityNet] TalkMic: no listen over the choices -- ' .. tostring(choiceWhy))
            if sceneBlocksTurn() then
                NCN.ShowWarning('Could not listen over the choices (' .. tostring(choiceWhy) .. ')', 4)
                return
            end
        end
        id = openPlayerTurn('voice', function() end)
        if not id then return end
        local ok, why = NCN.BeginListen(id)
        if not ok then
            NCN.ShowWarning('Could not start listening (' .. tostring(why or 'refused') .. ')', 4)
            Mic.Drop(id, 'begin refused')
            return
        end
        -- The press fixed who answers: the dot stays on them while V speaks.
        local held, whyHold = NCN.WriteTargetDotHold(_uiTarget)
        if not held then print('[NightCityNet] target dot hold not set -- ' .. tostring(whyHold)) end
    end
    Mic.held = { id = id, t0 = os.clock(), ended = false }
    NCN.ShowMessage(s.sttLoading and 'Listening... (speech-to-text still loading)' or 'Listening...', 10)
end)

-- TALK TO JOHNNY, by key (johnny-conjure.md §3.7): the line is his whatever it says, and he is brought if he is not
-- there -- the mic's "@Johnny". The send is submitInputTurn's, routed by JohnnyKey.ids. Not on a call.
registerHotkey('TalkJohnny', 'Talk to Johnny (Type / press again to Send)', function()
    if NCN.CheckInputBoxOpen() then
        NCN.SubmitInputBox()
        return
    end
    if Mic.held or menuBlocksTurn() or Call.Active() then return end
    local id = JohnnyKey.open()
    if not id then return end
    local opened, whyBox = NCN.OpenInputBox(id)
    if not opened then
        JohnnyKey.ids[tostring(id)] = nil
        print('[NightCityNet] TalkJohnny: the box would not open -- ' .. tostring(whyBox))
    end
end)

registerInput('TalkJohnnyMic', 'Talk to Johnny (hold to speak)', function(keypress)
    if not keypress then
        Mic.Release()
        return
    end
    if Mic.held or NCN.CheckInputBoxOpen() or menuBlocksTurn() or Call.Active() then return end
    local s = Mic.Status()
    if not s then return end
    local id = JohnnyKey.open()
    if not id then return end
    local ok, why = NCN.BeginListen(id)
    if not ok then
        JohnnyKey.ids[tostring(id)] = nil
        NCN.ShowWarning('Could not start listening (' .. tostring(why or 'refused') .. ')', 4)
        Mic.Drop(id, 'begin refused')
        return
    end
    Mic.held = { id = id, t0 = os.clock(), ended = false }
    NCN.ShowMessage(s.sttLoading and 'Listening, Johnny... (speech-to-text still loading)' or 'Listening, Johnny...', 10)
end)

-- ==========================================================================
-- onInit
-- ==========================================================================
print('[NCN][boot] all Init calls done -- registering events')
registerForEvent('onInit', function()
    print('[NightCityNet] Initializing lua-bridge...')


    -- Detect natives (warn once if absent)
    if NCN.CheckNatives() then
        print('[NightCityNet] NCN_* natives detected.')
    else
        print('[NightCityNet] WARNING: NCN_* natives NOT found. ' ..
              'Turn calls will be no-ops. Check DLL load order.')
        -- guard() will emit a HUD warning on first actual call attempt
    end

    -- WHICH GENERATION WE ARE ABOUT TO APPLY -- read BEFORE the file, never after. The panel can write
    -- during load, and a counter read afterwards would record a generation whose content we never saw,
    -- which the first poll then adopts as applied -- the edit silently lost until some later one bumps
    -- the counter. Read first, a write landing between these lines just costs a redundant reconfigure.
    _cfgGenSeen    = NCN.ConfigGeneration() or -1
    _cfgGenApplied = _cfgGenSeen
    _cfgRebuiltFor = NCN.ReadConfigReloadGeneration() or -1

    -- The config as the DLL reads it: config.defaults.json with the user file merged over it. Lua
    -- never opens either -- the user file is outside CET's sandbox, and a second reader is a second merge.
    local configJson, configWhy = NCN.ReadConfig()
    if configJson then
        print('[NightCityNet] config loaded (' .. #configJson .. ' bytes, defaults + user file)')

        -- Read Lua-side UI prefs (the C++ brain ignores the "ui" section).
        local okd, cfgTbl = pcall(json.decode, configJson)
        -- A CONFIG THAT DOES NOT PARSE MUST SAY SO. A decode error and a config with no `ui` section used
        -- to take the same silent path, so every ui setting reverted to its default with nothing in the
        -- log -- which is what one stray escape did to the deployed file for two sessions.
        if not okd then
            print('[NightCityNet] the config FAILED TO PARSE -- every ui setting is running on its '
                  .. 'default: ' .. tostring(cfgTbl))
        elseif type(cfgTbl) ~= 'table' or type(cfgTbl.ui) ~= 'table' then
            print('[NightCityNet] the config has no "ui" section -- ui settings are on defaults')
        end
        -- ui, locator, conversation, perception -- the same call the browser-edit path makes.
        if okd then applyLuaSettings(cfgTbl) end
        MenuHint.Configure(okd and cfgTbl or nil)
    else
        configJson = ''
        print('[NightCityNet] WARNING: the config could not be read (' .. tostring(configWhy)
              .. '); using brain defaults.')
    end

    -- (The name pools are the DLL's: read off TweakDB by its own tick, name-pools-native.md.)

    -- (data/garments.json -- which tier-0 mesh is a full body -- is the DLL's, read on the first hide.)

    -- Paths: the DLL derives the absolute data\ dir from its own module path (CWD-independent, MO2-safe).
    -- A non-standard layout can override it with an absolute "data_dir" in the user file.
    if configJson ~= '' then
        local ok = NCN.Configure()
        if not ok then
            print('[NightCityNet] WARNING: NCN.Configure returned false. ' ..
                  'Check the brain log for the config error.')
        end
        print('[NightCityNet] adult_content = ' .. tostring(NCN.AdultContent()))   -- the DLL's, after Configure
    end

    -- An NPC detached. GATED, because a session teardown detaches every puppet in the world and this
    -- handler reads them -- and the gate DOES shut on a fast travel: Lifecycle.Tick closes on its
    -- player-gone backstop (Lifecycle.lua:89), which is the dominant reason in the live logs.
    --
    -- Dropping the callback while shut is safe for an unrelated reason: deactivate() flips _active BEFORE
    -- any cleanup (Lifecycle.lua:41), so by then Party.Clear and NCN.ForgetHiddenMarks have
    -- emptied the tables this writes and every call here is already a no-op.
    -- SPLIT THREE WAYS. Leaving an interior deletes every body at once, so this runs ~50 times on ONE
    -- frame -- 202 ms measured 2026-09-20. `hook:detach` alone cannot say which of the three it is.
    local function detachStep(name, fn, self)
        local ok, err = pcall(Perf.Wrap, name, fn, self)
        if not ok then print('[NCN][detach] ' .. name .. ' failed: ' .. tostring(err)) end
    end
    -- An agent's lua_eval, through the NCNMcp.Poke hook. No main-chunk local: that table is near 200.
    need('debug/McpConsole').Init()
    need('debug/McpCommands').Init({ runTurn = runTextTurn })
    Observe('ScriptedPuppet', 'OnDetach', Hooks.Named('detach', function(self)
        if self and self:IsA('NPCPuppet') then
            -- A LIVE FIX GOES STALE HERE, not thirty seconds later when kLiveTtlSeconds decays it --
            -- late, in the direction that reads as confident. Filters on the sweep's own eid cache, so a
            -- crowd body that was never ours leaves on a table lookup.
            -- Nothing is read off the handle but its id: a detaching entity's transform can AV past pcall.
            detachStep('detach:locator', function(npc)
                local eid = require('identity/Eid').Of(npc)
                if eid then NCN.WriteBodyDetached(eid) end
            end, self)
            -- NOT FreeFollower: OnDetach also fires when an NPC merely STREAMS OUT, which is what a fast
            -- travel does. FreeFollower means "V let them go" and forgets their npcId, so using it here
            -- would have every loading screen silently dismiss the follower.
            detachStep('detach:follower', AIControl.OnFollowerDetached, self)
        end
    end))

    -- V's own scan, a death, a body going down or getting up: reds wraps into the DLL
    -- (reds/NCNPuppetHooks.reds, native-first.md §6.1). What comes back is the `puppet` event.

    -- WHO IS IN A CAR, from the engine, the moment it happens: the ride is the DLL's (car-ride-native.md), these
    -- only note the child id and the edge. One plain field read -- no handle is touched inside an Observe.
    -- GATED like the rest: a mount edge mid-transition is the old world unloading.
    local LiftEid = require('identity/Eid')
    local function noteMount(evt, mounting)
        local ok, hash = pcall(function() return tostring(evt.request.lowLevelMountingInfo.childId.hash) end)
        if not ok then Log.Trace('[NCN][vehicle] mount edge with a child that would not read -- ' .. tostring(hash)) return end
        NCN.NoteCarMount(LiftEid.Norm(hash) or '', mounting)
    end
    Observe('VehicleComponent', 'OnMountingEvent', Hooks.Gated(function(_, evt) noteMount(evt, true) end))
    Observe('VehicleComponent', 'OnUnmountingEvent', Hooks.Gated(function(_, evt) noteMount(evt, false) end))

    -- V STEPPING INTO A LIFT, FROM THE ENGINE: the ride is the DLL's (lift-ride-native.md), these only note
    -- which cabin and which edge. OnAreaEnter fires for anybody crossing the volume, so V is checked here,
    -- as vanilla does (lift.swift:627-643); an activator we cannot read is nobody's edge.
    -- GATED like the rest: an area edge mid-transition is the world moving, not V walking.
    local function vCrossed(trigger)
        local ok, isV = pcall(function() return EntityGameInterface.GetEntity(trigger.activator):IsPlayer() end)
        if not ok then Log.Trace('[NCN][lift] area edge with an activator that would not read -- ' .. tostring(isV)) end
        return ok and isV == true
    end
    Observe('LiftDevice', 'OnAreaEnter', Hooks.Gated(function(self, trigger)
        if vCrossed(trigger) then NCN.NoteLiftArea(LiftEid.Of(self) or '', 'enter') end
    end))
    Observe('LiftDevice', 'OnAreaExit', Hooks.Gated(function(self, trigger)
        if vCrossed(trigger) then NCN.NoteLiftArea(LiftEid.Of(self) or '', 'exit') end
    end))
    -- THE CABIN STREAMING OUT WITH V IN IT reads to the engine as V leaving (lift.swift:173-182), with no
    -- activator to test; the DLL ignores a detach of a cabin V is not in.
    Observe('LiftDevice', 'OnDetach', Hooks.Gated(function(self)
        NCN.NoteLiftArea(LiftEid.Of(self) or '', 'detach')
    end))

    -- FOLLOWING V THROUGH A FAST TRAVEL is the DLL's: reds/NCNFastTravel.reds hands it the map click, this the
    -- loading screen's end, and what is still Lua comes back as the `ft` event (fast-travel-native.md §1). The end
    -- is here because the engine's blackboard listener goes past a reds wrap; CET's Observe sees it.
    Observe('FastTravelSystem', 'OnLoadingScreenFinished', function(_, finished)
        if finished then
            NCN.NoteFastTravel(false)
            _phone.screenDone = true   -- plain state: the phone restore's second load-over signal
            -- Else the destination's district edge stays live, and the first NPC at the far end is told V
            -- "just walked in". Plain state only, no handle touched.
            NCN.ResetSignals()
        end
    end)

    -- Session end: drop what belongs to the world going away.
    Observe('QuestTrackerGameController', 'OnUninitialize', function()
        if Game.GetPlayer() == nil then
            AIControl.Dispose()
        end
    end)

    -- COMBAT EDGES, off the DLL's `vcombat` event: native polls V's two combat values and owns the
    -- fight flag (npc-state.md "V's fight, read natively"), and raises combat.started / ended itself.
    -- Lua only moves the party.
    onVCombat = function(ev)
        AIControl.ReportPartyCombat(ev)
        local now = type(ev) == 'table' and ev.on == true
        if now == _wasFighting then return end
        _wasFighting = now
        -- NCA's combat enabler: the posture layer follows V into and out of the fight. A seated member's
        -- role for the fight is the DLL's tick:car (car-ride-native.md §1).
        AIControl.PartyPosture(now and 'Combat' or 'Relaxed', now and 'combat' or 'relaxed')
    end

    -- A HUB OF OURS in the game's choice list, and the menu it shows for somebody with V: look at
    -- them, press interact. The hub's overrides keep their pass-through; its input observe and the
    -- menu's trigger are gated (npc-weapon-handoff.md §7b).
    ChoiceHub.Install()
    -- The inventory screen is the DLL's over its reds popup (inventory-screen-native.md); the menu offers its Gear
    -- leaf only when the screen says it is enabled.
    NpcMenu.Init({ ChoiceHub = ChoiceHub, Party = Party, Kit = NCN, Bodies = Bodies,
                   Screen = { IsEnabled = NCN.CheckInvScreenEnabled, Open = NCN.OpenInvScreen } })
    NpcMenu.Install()
    -- "Get in" / "Get out" at an AV of ours, on the same hub; never over the menu (av-flight.md).
    AvDoor.Init({ ChoiceHub = ChoiceHub, NpcMenu = NpcMenu, NCN = NCN })

    -- Signals (V walked into a named place, ...) are the DLL's: reds wraps timestamp a change
    -- (NCNSignals.reds) and the turn READS them at Build (NCN.CollectSignals).

    -- The world workspot nodes bodies mount: reds wraps into the DLL's ring (NCNPuppetHooks.reds).

    -- Per-save memory: TRUE CO-SAVE, each save carrying its own frozen snapshot. GameSession persists a
    -- companion record per save; on SaveData we freeze the working memory DB and stash its id in that
    -- record, on LoadData we restore the snapshot -- so loading a save rolls memory back to that moment.
    -- No record (new game, pre-feature save) restores fresh. docs/modules/save-persistence.md.
    --
    -- StoreInDir enables the companion files ('sessions' ships with deploy.ps1); _snapSeq disambiguates
    -- two saves in the same second.
    local _snapSeq = 0
    pcall(function() GameSession.StoreInDir('sessions') end)

    -- WHICH TEARDOWN STEP KILLED THE PROCESS -- the load-window step trace's twin. A teardown CTD is
    -- uncatchable (pcall never sees a native AV), so the last flushed line names the step. Ungated on
    -- purpose, and a throw is reported rather than swallowed.
    local function tstep(name, fn)
        Log.CrashTrace('[NCN][step] teardown ' .. name)
        local ok, err = pcall(fn)
        if not ok then
            print('[NCN][lifecycle] teardown step "' .. name .. '" FAILED: ' .. tostring(err))
        end
    end

    -- Lifecycle FIRST (its OnLoadData listener must run before ours below), then every subsystem
    -- registers its transition cleanup exactly once. A new per-frame poller or session-bound resource
    -- registers its reset HERE.
    Lifecycle.Init({ GameSession = GameSession })
    Lifecycle.OnDeactivate(function(reason)
        -- A CLICK MADE AGAINST THE OLD WORLD MUST NOT FIRE IN THE NEXT ONE. Entity ids repeat across
        -- saves, so the npcId in a command offered a moment ago can name somebody else entirely.
        tstep('WebActionDrop', WebCommands.Drop)
        -- A bar is a wait somebody holds the other half of: answered while their world is still here.
        tstep('NCN.AbandonBar', NCN.AbandonBar)
        -- An earlier fast travel's "loading screen finished" must not open the next load's phone restore.
        _phone.screenDone = false

        -- WHAT WE ARE LEAVING IN THE WORLD, before anything clears it -- and reading nothing from the
        -- engine. The "Spawning entities" CTDs fire during the NEXT load, while the gate is still closed
        -- and nothing of ours is on the stack, so this line is all the log will have. It answers the
        -- question those dumps keep raising: was a body WE spawned alive in the world torn down?
        tstep('LeavingBehind', function()
            local n, ids = AIControl.LeavingBehind()
            print(string.format('[NCN][leave] %s: leaving %d spawned copy/copies in the world%s',
                                tostring(reason), n, n > 0 and ('  ' .. ids) or ''))
        end)
        -- THE LIFT MACHINE DIES WITH THE WORLD; THE JOURNEY DOES NOT. ArriveIndoors holds handles and waits on
        -- callbacks that can never fire again. OnWorldGone, NOT Cancel: a cancel also ends the trip, which is
        -- CO-SAVED and resumes by itself on load.
        tstep('Arrive.OnWorldGone', function() Arrive.OnWorldGone(reason) end)
        -- Events die with their world in the DLL (Session/End). What is Lua's here is the fight edge.
        tstep('fight.Reset', function()
            _wasFighting = false
        end)
        tstep('ConversationGroup.Reset', ConversationGroup.Reset)
        -- PENDING FREES DIE HERE, AND NOTHING IS FREED: a scheduled DeleteTagged on a world going away is
        -- an engine call at the worst moment. The entities die with their world, so declining costs
        -- nothing. Forgets only; the spawn ledger's rule 4 (core/SpawnLedger).
        tstep('NCN.SpawnDeactivate', NCN.SpawnDeactivate)
        -- (A standoff dies with its world natively: the gunpoint tick forgets its rows at the epoch.)
        -- (A lift ride dies with its world natively: ResetLiftForSession files the riders Idle, unmounting nobody.)
        -- THE ECHO WINDOW DIES WITH ITS WORLD. The transaction machine shadows a completed trade for
        -- 15 seconds so the model cannot tag the same sale twice, and it is keyed on npcId + item --
        -- but entity ids repeat across saves, and os.clock() does not restart with the session. Left
        -- standing, the first honest trade of the next world is refused as an echo and says nothing.
        -- Native table only; no engine calls, no handles (native/src/companion/Trade.h).
        tstep('TradeReset', NCN.TradeReset)
        -- A SHIPPED RECORD WE REWROTE GOES BACK before the world does: a cast member's entries carry
        -- V's gun for the session only, and the next world re-applies them from the rows. Skips any
        -- flat something else changed since, and says so (npc-weapon-handoff.md §6).
        tstep('RestoreCastRecords', function()
            local ok, why = NCN.WriteRecordLoadoutOriginal()
            if not ok then print('[NCN][armory] shipped records not restored -- ' .. tostring(why)) end
        end)
        -- The menu holds the body it is open on. Forget-only; the hub's own hide runs on the widget.
        tstep('NpcMenu.Reset', NpcMenu.Reset)
        tstep('AvDoor.Reset', AvDoor.Reset)
        -- The screen holds a body and a popup on the world going down: close both.
        tstep('ResetInvScreen', NCN.ResetInvScreen)
        -- A PROMISE TO FIRE `arrival` DIES WITH THE JOURNEY IT WAS MADE FOR. `pendingArrival` is a
        -- plain Lua table keyed on npcId and the journey it belongs to is native and co-saved, so a
        -- load leaves the promise standing over a trip that no longer exists -- and entity ids REPEAT
        -- across saves, so the next journey to end under that id fires the old promise, materialising
        -- somebody at a destination from a different save. Forgets only; no engine calls.
        tstep('RoutineTravel.ForgetArrivals', RoutineTravel.ForgetArrivals)
        -- A RELEASE IN FLIGHT DIES WITH THE WORLD THAT WAS HOLDING THE BODY. `pending` is keyed on
        -- npcId and waits for the engine to finish a deferred delete -- across a load that wait can
        -- never be satisfied, and entity ids repeat, so the next world's tick resolves it against
        -- somebody else. Forget-only; it holds no handles. It had no caller at all until now.
        tstep('Embodiment.Forget', Embodiment.Forget)
        -- ...and the debug trip compressor with it, so scaffolding set from a panel in one session can
        -- never quietly ride a GM-fired trip in the next. `leave` and `travel` are both gm-firable.
        tstep('RoutineTravel.SetArriveInS', function() RoutineTravel.SetArriveInS(nil) end)
        -- EVERY live turn: a voice outliving its session holds that session's entity. The speakers and
        -- faces are the DLL's, dropped on NCN_SessionBump's edge (voice-native.md V5).
        tstep('endTurns', endTurns)
        _uiTarget = nil                                      -- old-session entity
        tstep('FactProbes.Disarm', FactProbes.Disarm)
        tstep('DebugMenu.ResetLive',
              function() if DebugMenu.ResetLive then DebugMenu.ResetLive() end end)
        -- The holo studio must not outlive the world, but a dying world takes no engine calls -- so this
        -- FORGETS timers and ids; entities, flags and the feed die with their world (holo-studio.md 2.3).
        tstep('DebugMenu.OnSessionEnd',
              function() if DebugMenu.OnSessionEnd then DebugMenu.OnSessionEnd() end end)
        -- The studio and the shoot forget in the DLL on the epoch (NCN_SessionBump disarms the probe); the
        -- callers' callbacks waiting on them are dropped here.
        tstep('NCN.ForgetStudioCalls', NCN.ForgetStudioCalls)
        tstep('NCN.ResetInputBox', NCN.ResetInputBox)
        tstep('Call.ResetState', function() if Call.ResetState then Call.ResetState() end end)
        tstep('NCN.ResetPrompt', NCN.ResetPrompt)
        -- The conversation watch and the bark mute drop themselves on the session epoch, natively.
        -- The name cache mirrors the per-save persisted_npcs table (frozen names, disclosure bits), so
        -- carrying it would have an NPC in save B answering to a name V was told in save A.
        tstep('NCN.ForgetNames', function() NCN.ForgetNames() end)
        -- Durable rows co-save; their live body projection belongs only to this world.
        tstep('Bodies.Reset', function() NCN.BodyReset() end)
        tstep('AIControl.DeleteCopies', function() AIControl.DeleteCopies() end)
        -- WHO each body IS, same reason: the id belongs to the SPOT, so a surviving row answers with the
        -- previous save's person. (The positions are native and co-saved; Restore clears them.)
        -- (The locator's sweep forgets who each eid is, and any handover mid-flight, on the session epoch.)
        -- (A materialisation mid-flight is the DLL's, cleared there on the session epoch.)
        -- ...and the commute deadline, a GAME-time number belonging to the session we are leaving: carried
        -- into an earlier save it is unreachable and nobody commutes again, into a later one it fires at
        -- once and puts the whole cast on the road. The next tick recomputes it.
        tstep('Commute.ClearDue', function() Commute.ClearDue() end)
        -- (Spot claims are the DLL's, dropped on the session epoch: Natives_Spots.cpp.)
        -- ...and any walk-in retry ladder still counting down. Cron is pumped through a transition,
        -- so a rung armed in the world we are leaving would otherwise fire up to 8s later and spawn
        -- a body against coordinates from that map.
        tstep('RoutineMove.ResetRetries', function() RoutineMove.ResetRetries() end)
        tstep('NCN.PersonaReset', function() NCN.PersonaReset() end)
        -- ...and everything phase two holds: pending picks carry BODY REFS from the world we are leaving,
        -- and its cooldown keys are npcIds that name a different body in the next one -- a late resolution
        -- would dispatch a meal to whoever now holds that id.
        tstep('ActionArgs.Reset', function() ActionArgs.Reset() end)
        -- WHO IS WITH V, dropped HERE and nowhere else. The roster is native so it can survive
        -- AIControl.Dispose, which runs inside a fast-travel loading screen and cannot tell that from a
        -- real load.
        --
        -- UNCONDITIONAL, and measured to be right. A fast travel does NOT reach here: every one of the
        -- five in the 2026-08-29 logs runs start-to-finish with no DEACTIVATED between, and two of
        -- them carried a follower through correctly. Both reasons that DO reach here are loads --
        -- 'session end' x19 and 'player-gone' x14, each followed ~15s later by ACTIVE. Gating this on
        -- the reason was tried and reverted: it kept the roster across all 14 player-gone loads, and
        -- nothing else can purge it (Reconcile leaves an id with no verdict alone, by design), so a
        -- follower from the save you left becomes a party member in the save you load.
        tstep('Party.Clear', function() Party.Clear() end)
        -- ...and every BODY the follow ticks hold: glances in flight, who is in range. A CRASH rather than
        -- a wrong answer -- those tables hold entity HANDLES and the ticks run against the freed world
        -- within frames of the gate reopening (traced at frame 1 and frame 6). Dispose calls the same
        -- function but cannot tell a load from a fast travel, so the clear cannot live only there.
        tstep('AIControl.ForgetBodies', function() AIControl.ForgetBodies() end)
        -- (The pose flags -- mid-animation, asleep -- are the native gaze row's, dropped on the epoch.)
        -- ...and what they were DOING: a state describing a car in the save we are leaving means nothing
        -- in the next, and a stale `Driving` makes the follow upkeep skip somebody forever.
        tstep('NCN.StateClearAll', function() NCN.StateClearAll() end)
        -- ...and any ROUTINE part-way through. The driver's cursor does NOT live in the mode stack, so
        -- ClearAll above cannot reach it -- and since a routine only advances on its own tick, a cursor
        -- keyed to a dead world would never be noticed.
        tstep('Routines.ClearAll', function() Routines.ClearAll() end)
        -- ...and any scene they were IN: a record holds HANDLES to two bodies, and a handle to a deleted
        -- entity still passes IsDefined, so it survives as a live-looking scene nobody is in. The host
        -- goes with it, swept by shared tag because a lost record takes its per-scene tag with it.
        tstep('Scene.ClearAll', function() Scene.ClearAll() end)
        -- (V's stand-in needs no step: the DLL drops it on the session epoch and shows V in the next world.)
        -- (Eye effects and Johnny's shimmer need no step: the DLL's holds carry the session epoch and a stale one is dropped.)
        tstep('Johnny.ForgetSession', function() JohnnyNpc.ForgetSession() end)
        -- (The pose rows and the service-body marks need no step: the DLL's carry the session epoch.)
        -- AND HOLD THE SWEEP OFF THE NEXT WORLD'S FIRST SECONDS. Negative, so the 2s timer has to
        -- climb back to zero first: the reaper DELETES ENTITIES, and a delete while a world is still
        -- streaming in is the shape that arms the next CreateEntity. Nothing here needs reaping that
        -- fast -- an orphaned host costs an entity slot, and the load is the one moment it must not
        -- be paid for.
        _hostReap = -15.0
        -- ...and the hidden-body marks: entity ids repeat across saves.
        tstep('NCN.ForgetHiddenMarks', function() NCN.ForgetHiddenMarks() end)
        -- ...and every marker we drew, of EVERY kind -- not just the people's pins. Nothing
        -- co-saves them, and the NewMappinID behind each belongs to a MappinSystem that is going away.
        tstep('NCN.DropMarkers', NCN.DropMarkers)
        _phoneBodies = {}   -- refs die with the epoch anyway; the rows would just accumulate
        tstep('clearSubtitles', clearSubtitles)
        -- LAST in this callback, so its collect also frees what every step above let go of.
        tstep('McpConsole.ForgetSession', function() require('debug/McpConsole').ForgetSession(reason) end)
        -- "complete", or a FAILED line above it, = the chain finished and the CTD is elsewhere. Anything
        -- else = the line after the last one named is the killer.
        Log.CrashTrace('[NCN][step] teardown complete (' .. tostring(reason) .. ')')
    end)
    -- THE DOWN WINDOW IS ALSO A WINDOW. Dropping on deactivate is not enough: the HTTP thread keeps
    -- serving through the whole load, so a click made DURING it is offered into a slot nothing has
    -- cleared since. Clearing again on the way back in closes that, and costs one native call.
    Lifecycle.OnActivate(WebCommands.Drop)
    Lifecycle.OnActivate(MinimapDate.Reset)

    -- SWEEP FIRST, REGISTERED FIRST. Callbacks run in registration order and this one DELETES: anything
    -- left under a studio or camera tag is debris a crash left behind, and nothing else reclaims it.
    -- Sweeping after another callback has spawned would delete what it just made. The sweep list excludes
    -- the player's vehicle and our companion copies, which survive or are rebuilt elsewhere (core/SpawnLedger).
    Lifecycle.OnActivate(function()
        local swept = NCN.SpawnActivate()   -- a throw is named by Lifecycle's step log
        if swept > 0 then
            print('[NCN][spawned] swept ' .. tostring(swept) .. ' orphaned tag(s) left by a crash')
        end
    end)
    -- Our weather screens, AFTER the sweep: it reclaims their tag, then they are spawned anew.
    do
        local okW, whyW = need('world/WeatherScreens').Init({ Lifecycle = Lifecycle })
        if not okW then print('[NCN][wxscreen] not wired: ' .. tostring(whyW)) end
        local okE, whyE = need('integration/WeatherE3').Init({ Lifecycle = Lifecycle })
        if not okE then print('[NCN][e3] not wired: ' .. tostring(whyE)) end
    end
    -- A RELAUNCH STARTS EVERY SHIPPED RECORD FROM STOCK. What a kept cast member draws is written back
    -- onto their record from the rows -- no body needed, the flat is the claim. After the sweep, before
    -- anything can spawn them (npc-weapon-handoff.md §6).
    -- A NIGHT PAID FOR ON A CROWD ID DIES WITH THE WORLD it was paid in: the id belongs to the spot,
    -- and the next body on it must not inherit it. AFTER the restore (OnLoadData ran before any
    -- activation), or the loaded snapshot brings the live row straight back. A kept NPC's row
    -- survives (engagement.md §5 `lost`). The native falls back to the open time when the clock is
    -- not readable yet.
    Lifecycle.OnActivate(function()
        local lost, why = NCN.SweepEngagements(NCN.GameSeconds())
        if lost == nil then
            if why and not why:find('not registered', 1, true) then print('[NCN][engagement] sweep failed: ' .. why) end
        elseif lost > 0 then
            print(('[NCN][engagement] %d paid night(s) on crowd bodies did not survive the load'):format(lost))
        end
    end)
    Lifecycle.OnActivate(function()
        local n, why = NCN.WriteCastRecords()
        if not n then print('[NCN][armory] cast records not written back at session start -- ' .. tostring(why)) end
    end)
    -- THE COMBAT WATCH'S SCRIPTED CALLBACKS, FROM LUA AND ONLY FROM LUA. The engine calls a listener
    -- only through script functions, so each C++ callback needs a scripted entry and a script-runtime
    -- rebuild -- and that rebuild must not happen inside a running script or from the DLL's own tick
    -- (combat-accounting.md §7.1). The party seam registers a follower's listeners from the tick, so
    -- this has to be in before it: until it is, the tick keeps the roster dirty and retries.
    -- Idempotent -- the DLL answers a second call with `already`.
    Lifecycle.OnActivate(function()
        local p, why = NCN.PrepareCombatListeners()
        if not p then print('[NCN][cwatch] combat accounting off -- ' .. tostring(why))
        elseif p.ready ~= true then print('[NCN][cwatch] C++ callbacks not scripted: ' .. tostring(p.why)) end
    end)
    Lifecycle.OnActivate(function()
        -- WHO IN THIS SAVE IS A PERSON, before anything scans. The proximity scan cannot tell a promoted
        -- crowd body from wallpaper on its own (no personal voiceTag), so it asks this set -- unseeded,
        -- everyone V ever kept is scenery. Not earlier: OnLoadData has just swapped in this save's store.
        NCN.SeedKnownNpcs()

        -- The loaded save's phone, once per activation: _phone.Tick runs it when the load is really over.
        _phone.pending, _phone.since = true, nil

        -- A CALL CANNOT SURVIVE A LOAD: PhoneCallInformation rides the save and the vanilla HUD controller
        -- RE-QUEUES it on OnInitialize, so loading a save made mid-call brings the UI back with no audio,
        -- no turn and nobody driving it. Our state did not ride the save, so this is the only thing that
        -- can clear it. Clean saves do nothing.
        --
        -- GUARDED like every step here: Lifecycle invokes activation callbacks as `pcall(cb)`, so one bare
        -- call throwing takes out everything below it and says nothing.
        pcall(function() Call.ClearStale() end)

        -- NOT FactProbes.Arm(): armed here it cost every player 62 GetQuestsSystem():GetFact() calls
        -- at 4 Hz -- ~248 engine calls a second -- for the whole session. Arming is the Probes panel
        -- button now; the poll stays wired and costs one boolean while disarmed.

        -- WHO IS FOLLOWING? ASK THE GAME. The FOLLOWER ROLE lives on the puppet and survives a load, so
        -- after one we can stand next to somebody the game still calls V's follower while our roster (just
        -- cleared) knows nothing -- and the next fast travel leaves them behind. The reverse happens too:
        -- a quest takes the role back while we hold the record. The engine owns the fact, we own the record.
        pcall(function() AIControl.RediscoverFollowers() end)
    end)

    -- ITS OWN CALLBACK, NOT THE TAIL OF THE ONE ABOVE: as the last statement there, anything that threw
    -- above it took the rebuild down silently (Lifecycle runs callbacks as bare `pcall(cb)`), and the only
    -- symptom minutes later was Summon reporting FAILED for a companion whose row was on disk.
    Lifecycle.OnActivate(function()
        -- Rebuild anyone V was CARRYING, once V is somewhere: early in a load V reads (0,0,0), and a rebuild
        -- there never streams and crashes the next CreateEntity. The DLL waits for that (world/Origin.h).
        if not NCN.ArmRehydrate() then print('[NCN][carried] nobody rebuilt this load -- the DLL could not be asked') end
    end)

    -- REBUILD THE COPY REGISTRY from the engine's tag index. Its own callback, so a throw in either cannot
    -- silently skip the other.
    --
    -- This is the CET-RELOAD case, where the copies are alive and only the Lua table died -- the bug in
    -- copy-glue-native.md §5, where a companion got refiled 'crowd' and the next fast travel dropped
    -- them. After a SAVE load the census is correctly empty and Rehydrate above brings people back.
    --
    -- Retried by the DLL's tick, stopping on a find and never concluding from silence (fast-travel-native.md §4).
    Lifecycle.OnActivate(function()
        if not NCN.StartReacquireCopies() then print('[NCN][copy] reacquire not armed -- the DLL could not be asked') end
    end)

    GameSession.OnSaveData(function(data)
        -- WHERE THE COMPANIONS ARE, and it MUST be above SnapshotSession, which freezes the working DB into
        -- the save. After it, every placement lands in a store the save has stopped reading: the row on
        -- disk keeps the promote-time position and `following` stays 0.
        if not NCN.SaveCarriedPlacements() then print('[NCN][carried] placements NOT filed -- the DLL could not be asked') end

        -- Settle pair time into the same DB before the snapshot freezes it for this save.
        NCN.SettleDay()

        _snapSeq = _snapSeq + 1
        local snapId = tostring(os.time()) .. '_' .. tostring(_snapSeq)
        NCN.SnapshotSession(snapId)     -- freeze working memory -> data/memory/<snapId>.db
        -- SMS text rides that db too (phone_sent / phone_claims), so nothing else is written here.
        -- NOTHING HERE FOR OUTFITS, deliberately. A filed look is a column on `persisted_npcs`, so
        -- SnapshotSession above already froze it into this save. It briefly had its own store and its
        -- own hook on this line; one co-save is right.
        data.ncn_mem = snapId           -- GameSession stores this with the save being written
    end)
    GameSession.OnLoadData(function(data)
        -- Subsystem cleanup already ran via Lifecycle (registered first). This handler only restores this
        -- save's memory snapshot; no data.ncn_mem -> fresh/empty (new game, or a save predating the mod).
        local snapId = data and data.ncn_mem
        NCN.RestoreSession(snapId and tostring(snapId) or '')
        -- The phone's journal writes wait for _phone.Tick: this runs on a job worker mid-load (OnTakeControl),
        -- where no script call belongs (AGENTS.md hazard 4).
        Phone.Reset()
        -- pending too: this can land after activation already ran the restore, and the snap would be lost.
        _phone.snap, _phone.screenDone, _phone.pending = snapId and tostring(snapId) or '', false, true
        -- Outfits need no line here either: RestoreSession above swapped in this save's whole memory
        -- DB, `persisted_npcs` included, and an empty id restores to fresh -- so a save that never
        -- dressed anyone cannot inherit the last one's wardrobe. That guarantee is the co-save's, not
        -- something the wardrobe re-implements.
        -- The loaded save's clock is a fresh baseline: the native sleep clock resets itself on the epoch.
        -- Same for every signal: state refills on load, and loading INSIDE a bar must not announce that V
        -- walked in. One call, whatever is declared (event/Signals rule 3).
        NCN.ResetSignals()
    end)

    -- Console: the native scene window (subtitle/SceneLines) -- what the filter did, and every line held.
    NCNDialogSummary = function()
        local t, why = NCN.ReadSceneLines()
        if not t then return print('[NCN][dlg] scene window unreadable: ' .. tostring(why)) end
        local c = t.counts or {}
        print(('[NCN][dlg] kept=%s  dropped: dup=%s blacklist=%s mutter=%s loading=%s'):format(
            tostring(c.kept), tostring(c.dup), tostring(c.blacklist), tostring(c.mutter), tostring(c.loading)))
    end
    NCNDialogDump = function()
        local t, why = NCN.ReadSceneLines()
        if not t then return print('[NCN][dlg] scene window unreadable: ' .. tostring(why)) end
        local lines = t.lines or {}
        print(('[NCN][dlg] window %d/%s   recorded through seq %s:'):format(#lines, tostring(t.maxTurns),
                                                                           tostring(t.recorded)))
        for i, l in ipairs(lines) do
            local state = l.done and ' saved ' or (l.held and ' held  ' or 'PENDING')
            print(('[NCN][dlg]   %2d. [%s] %-16s %-14s eid=%-12s %s'):format(i, state, tostring(l.speaker),
                                                                            tostring(l.type), tostring(l.eid),
                                                                            tostring(l.text)))
        end
    end

    -- The System-B instruments (fact watch + reminder-timer probe) live in debug/FactProbes.lua. Kept
    -- rather than deleted -- Bench and HookSetFact are general instruments -- but out of this file.
    FactProbes.Init({ FactProbe = FactProbe, NCN = NCN })

    -- Console: the in-game clock + workspot, to verify sleep/skip detection. Call it, skip time, call it
    -- again -- the stamp should jump by the hours skipped. Auto-detection also logs "[NCN][sleep] jump".
    NCNSleepProbe   = function() print('[NCN][sleep] ' .. NCN.SleepProbe()) end

    -- Console: every signal, its age, and WHY it is quiet -- `idle` (no edge since the reset), `said`,
    -- `stale`, `unreadable`, `nothing to say` (detected, but the describe declined; for `area` that is a
    -- district with no leaf). One command for all of them, so a signal that never fires is never
    -- indistinguishable from one that never armed.
    --
    -- The optional npcId answers "would THIS PERSON hear it", a different question once the memo is per
    -- listener -- dropping it silently answers for the anonymous slot.
    NCNSignalProbe  = function(npcId)
        print('[NCN][signal]\n' .. NCN.ProbeSignals(npcId))
    end

    -- THE EVENT CHANNELS. All wired here, because the event TYPE decides which ones a happening uses
    -- (data/event_types.json `channels`) and the door fires them off ONE audience resolution -- two producers
    -- agreeing by hand is how the ring came to deliver a pose from 8.7 km away.
    --
    -- Reactions answers the DLL's released groups (the `reaction` event). Its EventTurn is the same door
    -- Actions and AnimLibrary use, so a beat somebody must answer passes one set of guards (scene,
    -- deceased, already-mid-turn).
    Reactions.Init({
        EventTurn       = function(npc, text, speech)
            if _eventTurn then return _eventTurn(npc, text, speech) end
            return false
        end,
        Party           = Party,
        Bodies          = Bodies,   -- WithNpcId: a non-follower found where they stand
        NCN             = NCN,   -- ReactionRequeue: a group nobody could answer yet goes back
        Facing          = Facing,   -- a row's `to`: the speaker faces who they speak to
        -- NO Hardness: the nerve is resolved per reader by the door.
    })
    -- NO PushEvent ANY MORE. The ring is native's (docs/design/event-bus.md P2) and reaches the
    -- prompt through the door, not through a Lua buffer that rode back in the ctx.
    -- Console: fire a test event at V's spot to verify the pipe. It appears in the memory debug panel for
    -- every named NPC in sight. NCNEmitTestEvent("V tested the event pipe.")
    NCNEmitTestEvent = function(txt)
        local n = NCN.Emit('debug.test', {
            text = (type(txt) == 'string' and txt ~= '') and txt
                   or 'V did something worth remembering.',
        })
        print('[NCN][event] test -> ' .. tostring(n) .. ' witness(es)')
    end

    -- Cutting a vanilla bark is native and reds' (reds/NCNBarkGate.reds asks rtti/Natives_Bark.cpp).
    -- The game master's wake is native, tick:gm, fed by the ring's edges (gm/GmWake, gm-tick-native.md): no subscription here.

    -- The DLL never loaded: say so on screen at the first gameplay, where there is a HUD (install-check.md §5).
    Lifecycle.OnActivate(NCN.WarnIfNativesMissing)

    print('[NightCityNet] lua-bridge init complete.')
end)

-- ==========================================================================
-- onUpdate -- poll events once per frame, dispatch each
-- ==========================================================================

--- ONE STEP MUST NOT TAKE THE FRAME DOWN WITH IT. As a straight sequence of unguarded calls, a throw
--- anywhere deleted every feature BELOW it, silently, every frame, for the rest of the session --
--- measured: BarkGate.Tick started throwing and everything after it stopped, the chat box's poll included, so
--- the chat box never appeared and the log went quiet because those lines are also in here.
---
--- Two things this deliberately does NOT do:
---   * no closure per call. `pcall(fn, a, b)` passes arguments through; `pcall(function() fn(delta) end)`
---     would allocate 60 closures a second per step.
---   * no repeat reporting. A step that throws once throws every frame, which buries what you are
---     reading for and eats the log's rotation budget. Said once, and again when it recovers.
local _stepFailed = {}

--- WHICH STEP KILLED THE PROCESS. A load-time CTD leaves no Lua error and no stack, only the log -- and
--- Log flushes every line, so the last line is the last thing that ran. Naming each step for the first
--- frames after the gate opens turns that into an answer.
---
--- FRAMES, NOT SECONDS: a load stutters, so a wall-clock window covers a different number of steps every
--- time. 120 frames is ~2s at 60fps and ~2400 lines, all into data/steptrace.log and none into the main
--- log -- scaffolding must not be in the file somebody reads to debug ordinary behaviour.
---
--- The counter lives in Log (ArmLoadTrace/LoadTraceTick/LoadTrace) so the modules a step calls into can
--- label their own sub-steps in the same window: the first repro named `AIControl.UpdateTasks`, which is
--- five sub-ticks wearing one name.
local TRACE_FRAMES = 120
local _wasActive   = false

-- HOW OFTEN EACH STEP RUNS, in ONE place, keyed by the same name `step` and Perf use -- so the schedule,
-- the failure report and the profile all say the same word. It replaces hand-rolled
-- `_clock = _clock + delta` accumulators, which hid each rate inside its own module and made the total
-- polling cost unreadable. The ten that predate this still self-throttle correctly; they are just not
-- visible here.
local _stepDue = {}
-- Forward-declared: stepAt calls step, which is defined below it. Assigned with `step = function`, since
-- `function step` would make it a GLOBAL and defeat the declaration.
local step

--- Run `fn` at most `hz` times a second; everything else goes through `step`, which is per frame.
---
--- The budget is DECREMENTED rather than compared against a deadline, so a long frame does not fire a job
--- several times to catch up -- for a poll, the answer it would have got is the answer it gets now.
local function stepAt(hz, name, fn, a, b, delta)
    if fn == nil or type(hz) ~= 'number' or hz <= 0 then return end
    local due = (_stepDue[name] or 0.0) - (delta or 0.0)
    if due > 0.0 then _stepDue[name] = due; return end
    _stepDue[name] = 1.0 / hz
    return step(name, fn, a, b)
end

step = function(name, fn, a, b)
    if fn == nil then return end
    local left = Log.LoadTraceLeft()
    if left > 0 then Log.LoadTrace('[NCN][step] f' .. (TRACE_FRAMES - left) .. ' ' .. name) end
    -- EVERY onUpdate STEP IS TIMED HERE -- they all pass through this one place with a name attached. Off
    -- by default: Perf.Wrap costs one boolean test until enabled. The pcall stays OUTSIDE the timer, so a
    -- throw is reported by the handler below rather than swallowed by the profiler.
    local ok, err = pcall(Perf.Wrap, name, fn, a, b)
    if ok then
        if _stepFailed[name] then
            _stepFailed[name] = nil
            print('[NightCityNet] onUpdate step "' .. name .. '" is working again.')
        end
        return
    end
    if not _stepFailed[name] then
        _stepFailed[name] = true
        print('[NightCityNet] onUpdate step "' .. name .. '" FAILED: ' .. tostring(err)
              .. ' -- it is RETRIED every frame; this is said once, and again when it recovers.')
    end
end

local _hookPerfError
local _hookPerfLive = false
local function runUpdate(delta)
    -- THE GATE IS EVALUATED FIRST, BEFORE ANYTHING RUNS -- the Cron pump below included. Lifecycle.Tick is
    -- where the session epoch is bumped on the paths that fire no GameSession event (its player-gone
    -- backstop, i.e. a quick-load). Pumped above this line, every due Cron callback on that one frame
    -- resolved its body refs against an epoch that had not moved, so Bodies.Get fell through to IsDefined
    -- -- which passes on a reused entity slot -- and the ref bought nothing.
    -- Wrapped rather than step()'d: step discards the return, and this one IS a return value.
    local active = Perf.Wrap('Lifecycle.Tick', Lifecycle.Tick, delta)
    -- The read is an RTTI native: only after Lifecycle.Tick says the script VM is safe. On the
    -- first active frame, drain and discard hooks accumulated while Lua updates were suspended.
    if active and Perf.Enabled() then
        local hookFrame, why = NCN.TakeHookFrame()
        if not hookFrame and why ~= _hookPerfError then
            print('[NCN][perf] native hook frame unavailable: ' .. tostring(why))
            _hookPerfError = why
        end
        if _hookPerfLive and hookFrame then Perf.AttachHookFrame(hookFrame) end
        _hookPerfLive = true
    else
        _hookPerfLive = false
    end

    -- Pure-Lua scheduler, pumped whatever the gate says: the callbacks are our own code and resolve their
    -- own refs, and halting the scheduler during a transition would strand every pending job rather than
    -- letting it retire itself. Two dozen jobs across cet/, several holding bodies.
    step('Cron', Cron.Update, delta)

    -- The debug menu's NO-SESSION sampler, and the only other thing allowed above the gate. RedFS
    -- mounts the archives and builds its path cache at the MAIN MENU, minutes of work finishing
    -- before a save is ever loaded -- so the panel row reporting it sat behind a gate that is shut
    -- for that entire window and said "reading..." throughout, then "idle" once anyone could look.
    --
    -- It is NOT an exception to the rule below. It reads one native that touches no game object, and
    -- it parks itself for three seconds after every ResetLive -- which fires on each deactivation --
    -- so it never runs on a frame where the script VM is being rebuilt. Bridge.IdleTick says why in
    -- full. Nothing else goes here: a sampler that resolves an entity belongs under the gate.
    if DebugMenu.IdleTick then step('DebugMenu.IdleTick', DebugMenu.IdleTick, delta) end
    -- The menu hint: the native menu state and one ConfigSet per tick of its box, no game object.
    step('MenuHint.Tick', MenuHint.Tick, delta)

    -- HARD GATE: everything below touches game state. During a session transition (an in-game load, exit
    -- to menu or desktop) the script VM is being reset, and executing a script function then crashes with a
    -- wild indirect call even from onUpdate -- FOUR identical minidumps, each from a DIFFERENT ungated
    -- caller. So the rule is absolute: no game call above this line or outside this gate. Lifecycle owns
    -- the state -- deactivates on OnLoadData/OnEnd, reactivates after the session-loaded signal plus a
    -- streaming margin, and runs every registered cleanup on each transition.
    --
    -- The EDGE of the gate is where the load-time CTDs land, so it arms the step trace. Read here rather
    -- than from a Lifecycle.OnActivate callback because TRACE_FRAMES is declared with `step`, below every
    -- OnActivate registration in this file.
    if active and not _wasActive then
        -- Into data/steptrace.log, truncated per load, and NOT the main log: 2400 lines of scaffolding is
        -- the right price for naming a CTD and the wrong price for reading anything else.
        Log.ArmLoadTrace(TRACE_FRAMES)
    end
    _wasActive = active
    if not active then return end
    -- First below the gate: eleven native ticks read this stamp as "CET is live", whoever is speaking.
    step('NCN.StampBridge', NCN.StampBridge)
    Log.LoadTraceTick()
    step('Perf.Publish', Perf.Publish)
    step('phone.restore', _phone.Tick)

    -- AI task manager (follow/queue upkeep, calls the game when followers exist). Caption pacing is the DLL's tick.
    step('AIControl.UpdateTasks', AIControl.UpdateTasks, delta)
    -- The choice hub's per-frame reassert, and the menu's look-at check. HERE, on the game thread,
    -- never in onDraw: Dedra's copy of the library writes the blackboard from the render thread.
    step('ChoiceHub', ChoiceHub.Update)
    step('NpcMenu', NpcMenu.Tick, delta)
    step('AvDoor', AvDoor.Tick, delta)   -- after the menu: it yields to an open one
    step('Mic.Tick', Mic.Tick)   -- the mic key: a menu cancels it, a stuck key is released

    -- Whether a conversation ENDED is native's own tick (docs/modules/conversation-end.md).
    step('ConversationGroup', ConversationGroup.Tick, delta)   -- the silence fuse; the stance is tick:stance

    -- HE DOES NOT FOLLOW, so walking away is the only thing that ends him. 4 Hz, one registry
    -- read when he is not up. His leash is his own -- 10m/13m, a FICTION rule about an engram, not
    -- Embodiment's 60/80 proxy for the streamed bubble (johnny-presence.md S4a).
    step('Johnny.Tick', JohnnyNpc.Tick, delta)

    -- ORPHANED ANIM HOSTS. Until every spawn was tagged, one untagged spawn reclaimed every stray
    -- host as a side effect of deleting the world's; nothing does that any more, so this is what
    -- keeps a host from outliving the pose it was built for -- an actor that dies or streams out
    -- mid-animation leaves one behind and no release path ever runs for them.
    --
    -- THROTTLED, because it is an engine query rather than a table read: NCN.ReadOwnedIds per sweep. Two
    -- seconds is far below the cost of a leaked alwaysSpawned entity and far above per-frame.
    _hostReap = (_hostReap or 0) + delta
    if _hostReap >= 2.0 then
        _hostReap = 0
        step('AnimHost.Reap', function()
            -- SCENES FIRST, and the order is the whole point. A pair whose actors both went away
            -- leaves its record standing, and OwnsHostTag reads a live record's host tag as still in
            -- use -- so the host would be held forever. Scene.Reap ends those records; only then can
            -- the host sweep see their hosts as unowned. (Scene.Reap's own header says "called on a
            -- tick" and until now nothing ticked it -- its only caller was Stop's dead-actor branch.)
            if Scene.Reap then Scene.Reap() end
            AIControl.ReapHosts(AnimLibrary.OwnsHostTag)
        end)
    end

    -- The phone call's own signals: pickup, a line that went dead without us, a holocall ride. A call the
    -- GAME placed is the DLL's tick:callwatch. Throttled to 4 Hz inside.
    step('Call', Call.Tick, delta)

    -- Each thread's reply wait (native) and any parked picture that landed. V's compose box is the DLL's tick.
    step('Phone', Phone.Tick, delta)

    -- V texted someone. Same brain, memory and profile as any turn, but with an SMS context (no entity --
    -- they are not here) and a TEXT-ONLY reply.
    local composed = Perf.Wrap('Phone.take', NCN.TakeComposedText)
    if composed then
        -- V's bubble is already sent by the DLL. A REPLY needs a character profile for the contact
        -- ("Panam Palmer" -> PanamPalmer.json -> voiceTag "panam"); without one there is no personality to
        -- answer as, so the text goes unanswered. Intended: the button writes to anyone, only the people we
        -- know write back.
        local name  = NCN.ReadContactName(composed.contactId)
        if name == '' then name = composed.contactId end
        -- ENGINE key first, localized display name last (phone/Messenger's roster): the roster is the
        -- authority, the contact id still works for an accented name, the display name is a last resort.
        local npcId = NCN.ReadContactNpcId(composed.contactId)
        if npcId == '' then npcId = NCN.CanonicalNpcId(composed.contactId) or '' end
        if npcId == '' then npcId = NCN.CanonicalNpcId(name) or '' end
        -- The dead don't text back, and neither does somebody the story has only made UNREACHABLE. Same
        -- silence as a contact with no profile; the trace below says which, so it is not a guess later.
        local gate   = NCN.ReadStoryGate('', name)
        local silent = gate.dead or gate.away

        -- TRACE EVERY STEP beside the send it belongs to ([msg] in the brain log). This block has four ways
        -- to end in silence, and "texted her, got nothing back" has to say WHICH step declined.
        NCN.TracePhone(string.format(
            'TURN? contact="%s" name="%s" -> npcId="%s" deceased=%s unreachable=%s%s',
            tostring(composed.contactId), tostring(name), tostring(npcId), tostring(gate.dead),
            tostring(gate.away), gate.known and '' or ' (the story gate could not be read)'))

        if gate.dead then
            NCN.TracePhone('  -> NO REPLY: the story has killed this character (deceased gate)')
        elseif gate.away then
            NCN.TracePhone('  -> NO REPLY: alive but unreachable -- ' .. gate.why)
        end
        -- ONE lookup, carried: the menu, the turn row and the dispatch all use this body, so a
        -- verb offered because they were standing here cannot land on somebody else.
        local here  = (npcId ~= '') and Bodies.WithNpcId(npcId) or nil
        local ctx   = (npcId ~= '' and not silent)
                      and NCN.BuildPhoneContext(npcId, name, 'sms', nil, nil, nil, here) or nil
        if not ctx then
            NCN.TracePhone(npcId == ''
                and '  -> NO REPLY: no npcId for that name (no character profile answers to it)'
                or  '  -> NO REPLY: BuildForPhone returned nil for npcId=' .. tostring(npcId))
            NCN.PhoneAbortWait(composed.contactId)   -- stop the typing dots; nothing is coming
        else
            local id = nextId()
            _smsTurns[id] = composed.contactId
            notePhoneBody(id, here)   -- carried, so the dispatch uses the body the menu was built on
            if NCN.StartTurn(ctx, id) then
                NCN.PushUserText(id, composed.text)
                -- A text thread is a conversation too: it ends when its pane closes, not by V walking away.
                -- No entity, so no distance rule.
                --
                -- DRAIN THE LATCH FIRST: nobody consumes a close while no text conversation is live, so
                -- opening a thread and leaving WITHOUT texting leaves one set in redscript -- collected on
                -- this conversation's first frame, ending it instantly and counting an interaction.
                if Game and Game.NCN_MsgTakeThreadClosed then pcall(Game.NCN_MsgTakeThreadClosed) end
                ConversationEnd.Note(npcId, name, 'sms')
                NCN.TracePhone('  -> turn ' .. id .. ' sent to the brain as ' .. npcId)
            else
                _smsTurns[id] = nil
                NCN.TracePhone('  -> NO REPLY: StartTurn refused (brain busy or DLL absent)')
                NCN.PhoneAbortWait(composed.contactId)   -- no reply is coming; stop the dots
            end
        end
    end


    -- (How a paired scene is going -- arousal, its readout, its end -- is the DLL's own tick: Natives_IntimacyTick.cpp.)

    -- Where two bodies touch is the DLL's tick; this reads the probe's points and readout for the overlay and panel.
    step('ContactWatch', ContactWatch.Tick, delta)

    -- ROUTINES ARE NATIVE (routine-tick-native.md): the tick and the 4 Hz refresh run in the DLL, and
    -- Lua hears a `routine` event only for a step to carry out or a leaf only Lua can answer.


    -- THE EXCHANGE WATCHDOG, and only that. Beats run on the `done` edge; this exists because a CANCELLED
    -- turn emits no edge at all, so a pair whose beat was cancelled would sit open for the session. If this
    -- is ever what advances a beat, that is a bug.
    step('Reply.Tick', Reply.Tick, delta)

    -- Debug menu game-thread tick: refreshes its live cache and runs queued button actions. Its Draw is on
    -- the RENDER thread and must never call the game.
    if DebugMenu.Tick then step('DebugMenu.Tick', DebugMenu.Tick, delta) end

    -- CONFIG EDITED IN THE BROWSER -> APPLIED HERE. The panel writes config.user.json on its own thread and
    -- bumps a generation; this notices and re-runs the same Configure the mod does at load, so an edit
    -- reaches a running game with no browser->game queue.
    --
    -- SETTLE FIRST: rebuilding the host reopens the memory DB and the LLM clients, so this waits for the
    -- generation to stop moving for CONFIG_SETTLE seconds rather than acting per keystroke.
    -- NOT MOVED ONTO stepAt, deliberately. Its body is a settle state machine over four locals with
    -- an elseif chain; converting the throttle means restructuring it, which is not worth the risk
    -- for a visibility change. Wrapped instead, so Perf can SEE it -- which is all step 0 wanted.
    _cfgGenClock = _cfgGenClock + (delta or 0)
    if _cfgGenClock >= 0.5 then
        _cfgGenClock = 0
        Perf.Wrap('cfgGeneration', function()
        -- nil = the bridge is not there, which is NOT "nothing changed" -- a bare pcall around a missing
        -- wrapper reports the same `false` a quiet generation does, and that made the whole browser->game
        -- path look idle instead of unwired.
        --
        -- Still pcall'd: ConfigGeneration is a NEW wrapper, so an init.lua deployed beside an older
        -- NCNNatives.lua calls a nil field -- and this block is INLINE in onUpdate, where a throw kills
        -- every line below it including NCN.PollEvents, the only thing that re-runs checkNatives(). The
        -- bridge could then never self-heal.
        local okG, gen = pcall(NCN.ConfigGeneration)
        if not okG then gen = nil end
        if gen == nil then
            -- Printed once, though the poll keeps asking: the natives can register a moment after onInit,
            -- and latching the ASKING rather than the printing would make that permanently invisible.
            if not _cfgGenDead then
                _cfgGenDead = true
                print('[NCN][config] the config-generation bridge is missing -- settings edited in '
                      .. 'the web panel will be written to config.user.json but will NOT reach this '
                      .. 'session. Either the DLL predates NCN_ConfigGeneration, or init.lua is newer '
                      .. 'than NCNNatives.lua. Rebuild and redeploy both.')
            end
        elseif _cfgGenApplied < 0 then
            -- FALLBACK ONLY: onInit seeds both counters, so this fires just when the native was unavailable
            -- then and has since appeared. ADOPT rather than apply -- we do not know which generation the
            -- running settings came from, and a spurious full BuildHost (brain, SQLite store, three LLM
            -- clients, POI grid) is the worse guess. Leaving these at -1 made generation 0 look pending and
            -- rebuilt the host ~1.5s into every session.
            _cfgGenSeen, _cfgGenApplied, _cfgGenSettle = gen, gen, 0.0
        elseif gen ~= _cfgGenSeen then
            _cfgGenSeen, _cfgGenSettle = gen, 0.0   -- still moving; wait for it to stop
        elseif _cfgGenSettle >= 0 and _cfgGenSeen ~= _cfgGenApplied and _cfgGenTried ~= _cfgGenSeen then
            _cfgGenSettle = _cfgGenSettle + 0.5
            if _cfgGenSettle >= CONFIG_SETTLE then
                -- ONE ATTEMPT PER GENERATION, and `applied` moves only if it worked. THREE states, because
                -- two are not enough: committing `applied` before the call made every failure exit inert
                -- (a broken config dropped for the session after one log line), and committing only on
                -- success gives a retry storm (a full host rebuild every CONFIG_SETTLE, forever).
                -- `_cfgGenTried` fixes both -- one attempt each, a failure leaves `applied` behind so the
                -- panel keeps reporting it, and the next edit earns a fresh attempt.
                _cfgGenTried = _cfgGenSeen
                if applyEditedConfig(_cfgGenSeen) then
                    _cfgGenApplied = _cfgGenSeen
                end
            end
        end
        end)
    end

    -- THE WEB MAP FEED IS NATIVE (rtti/Natives_World.cpp PumpWorldFeed, off the outfit tick). It used
    -- to be gathered here: a 120 m scan, a position read per body, a JSON string out and straight
    -- back in -- 48.5 ms a call, 183 ms worst, measured 2026-09-20.

    -- THE JOURNAL SWEEP IS NATIVE too (rtti/Natives_Quest.cpp, its own tick): it only ever borrowed
    -- this thread. native-tick.md §5a.3.
    -- The story date beside the minimap. 1 Hz: it changes once a game day, and pushes only then.
    stepAt(1, 'MinimapDate', MinimapDate.Tick, nil, nil, delta)

    -- THE GAME MASTER has no step: native's wake asks and decides; Lua only dispatches its `gm` event.

    -- (Who is around V, and a journey arriving, are the DLL's ticks: tick:locator and the travel tick.)

    -- IS ANYBODY DUE TO LEAVE -- the other half of the travel tick's story: that one notices a journey ending,
    -- this one starts them.
    --
    -- `delta` GATES THE LOOK, NOT THE WAIT. The decision is entirely game time (the game clock runs faster
    -- than the wall and jumps when V sleeps, so a wake summing real time would drift and miss the skip),
    -- but reading that clock costs two RTTI calls and a pcall, and `step` is unthrottled.
    step('Commute.Tick', Commute.Tick, delta)

    -- Drain game calls queued by the dialogue-box onDraw (same rule).
    --
    -- Timed only when it fires; an empty drain would cost two clock reads to measure nothing.
    local hadDraws = #_drawQueue > 0
    if hadDraws then Perf.Begin('drawQueue') end
    while #_drawQueue > 0 do
        local fn = table.remove(_drawQueue, 1)
        pcall(fn)
    end
    if hadDraws then Perf.End('drawQueue') end



    -- A scripted scene starting mid-conversation stops our voice, so it does not play over the game's own
    -- lines. Clearing the turns and the voice target makes it self-limiting. ReadAnyRoomTurn, not
    -- `_activeTurnId`: an event turn never sets that slot, so keying on it let a GM line talk over a scene.
    if (NCN.ReadVoiceBodyLive() or NCN.ReadAnyRoomTurn())
       and NCN.IsSceneActive() then
        print('[NightCityNet] scene started mid-turn -> stopping voice (tier=' ..
              tostring(NCN.SceneTier()) .. ')')
        endTurns()
        NCN.WriteSpeaker('scene_cancel', '')
        clearSubtitles()
    end

    -- Console traces (NPC activity + scene tier, on change only). 4 Hz: NCN.ActivityOf is ~12 RTTI calls and
    -- GetTweakDBFullDisplayName is a heavy TweakDB + localization lookup, which measurably eats frame budget
    -- per frame. 250 ms is plenty for change detection.
    -- Wrapped rather than moved, same reason as cfgGeneration above: Perf could not see this at all,
    -- and it is the 4 Hz GetTweakDBFullDisplayName the audit flagged.
    --
    -- GATED ON THE OVERLAY: it is a diagnostic PRINT, unreadable with the menu shut, and
    -- Bridge._refreshLive samples the same NCN.ActivityOf at the same 4 Hz -- so with the overlay
    -- open the call ran twice per 250 ms for one body.
    _diagClock = _diagClock + (delta or 0)
    if _overlayOpen and _diagClock >= 0.25 then
        _diagClock = 0
        Perf.Wrap('npcActivityTrace', function()
        do
            local okNpc, npc = pcall(Bodies.LastAimed)
            if okNpc and IsDefined(npc) then
                local okA, a = pcall(NCN.ActivityOf, npc)
                if okA and type(a) == 'table' then
                    local nm = 'NPC'
                    local okN, n = pcall(function() return tostring(npc:GetTweakDBFullDisplayName(true)) end)
                    if okN and n and n ~= '' and n ~= 'nil' then nm = n end
                    local sig = nm .. '|' .. tostring(a.summary) .. '|' .. tostring(a.workspotId) ..
                                '|' .. tostring(a.aiCommandCount)
                    if sig ~= _npcDbgSig then
                        _npcDbgSig = sig

                        -- WHO, AND UNDER WHICH KEY. The record label alone cannot be grepped against the
                        -- stores that key on an npcId, and it reads as "NC Resident" for somebody whose
                        -- name we hold.
                        --
                        -- NCN.ExistingName, never NCN.NameOf -- NameOf MINTS a name, and nobody should acquire one
                        -- because a diagnostic looked at them. Resolved here, not beside `nm` above: the
                        -- signature only needs the label, so this costs once per printed line.
                        --
                        -- AND NOT AN ID FOR AN IGNORED BODY, same reason: NpcId mints one, so this line gave
                        -- V's own stand-in an identity just by looking at it and then reported a second
                        -- "NC Resident" in the scene. The ignore guard covers perception, look-at and target
                        -- selection -- it did not cover identity.
                        local who, key = nm, ''
                        local ignored = false
                        pcall(function()
                            ignored = NCN.IsIgnoredBody(npc) == true
                        end)
                        if ignored then
                            -- Still printed -- what the stand-in is doing is what you want in this dump.
                            -- It just is not somebody.
                            who = 'V (stand-in)'
                        else
                            pcall(function()
                                local id = NCN.NpcIdOf(npc)
                                if type(id) == 'string' and id ~= '' then
                                    key = ' (' .. id .. ')'
                                    local held = NCN.ExistingName(id)
                                    if type(held) == 'string' and held ~= '' then who = held end
                                end
                            end)
                        end

                        -- `seat=` earns its place: `vehicle=false` was printed for somebody sitting in a
                        -- DRIVER seat, and the line looked healthy. A seat name cannot be politely wrong.
                        print(('[NCN][npc] %s%s -> %s  (workspot=%s exiting=%s vehicle=%s seat=%s combat=%s aiCmds=%s wsId=%s)')
                            :format(who, key, tostring(a.summary), tostring(a.inWorkspot), tostring(a.workspotExiting),
                                    tostring(a.inVehicle), tostring(a.vehicleSeat or '-'), tostring(a.inCombat),
                                    tostring(a.aiCommandCount), tostring(a.workspotId)))
                    end
                end
            end
        end
        do
            local tier = NCN.SceneTier()
            if tier ~= _sceneDbgTier then
                _sceneDbgTier = tier
                print('[NCN][scene] sceneTier = ' .. tostring(tier) ..
                      (NCN.IsSceneActive() and '  (SCENE ACTIVE -> voice suppressed)' or ''))
            end
        end
        end)
    end

    -- System-B fact-watch poll (self-throttles to 4 Hz; a no-op until armed with a non-empty list).
    step('FactProbes', FactProbes.Poll, delta)

    -- The chat box's result: the DLL handles cancels and empty sends; a typed line comes back for targeting.
    step('NCN.PollInputBox', pollInputBox)

    -- The money card's answer (yes / no), if one is pending. Fires the decision callback -- pay or refuse,
    -- plus the memory -- on the game thread.
    step('NCN.PollYesNo', NCN.PollYesNo)
    -- A HUD bar that ended: its caller's function, on the game thread (the money moves on 'completed').
    step('NCN.PollBar', NCN.PollBar)

    -- ABOVE THE EARLY RETURN, and that is the whole point of where this line sits. An empty event
    -- queue is the ordinary case, so a drain appended after the next line would never run -- and a
    -- panel button that does nothing looks like a dead route, not a misplaced line.
    step('WebCommands', WebCommands.Tick)

    -- The event queue. Non-blocking; returns [] when nothing is pending.
    --
    -- Wrapped: its C++ half is NoteFrame + MergeNames (a SQLite read) + DrainAllJson, every frame.
    local evJson = Perf.Wrap('PollEvents', NCN.PollEvents)
    if evJson == '[]' or evJson == '' then return end

    local ok, events = pcall(json.decode, evJson)
    if not ok then
        print('[NightCityNet] PollEvents decode error: ' .. tostring(events))
        return
    end

    if type(events) ~= 'table' then return end

    -- ONE REGION FOR THE WHOLE DRAIN, not one per event: the count varies per frame, and what a
    -- reader wants is "the frame where events cost 30 ms", not a mean over a variable batch.
    -- One row per event kind: `dispatch` alone says the batch was slow, not which of the nineteen.
    Perf.Begin('dispatch')
    for _, ev in ipairs(events) do
        local kind = (type(ev) == 'table') and tostring(ev.type or '?') or '?'
        local dispatchOk, err = pcall(Perf.Wrap, 'ev:' .. kind, dispatchEvent, ev)
        if not dispatchOk then
            print('[NightCityNet] dispatchEvent error: ' .. tostring(err))
        end
    end
    Perf.End('dispatch')
end

local function runProfiledUpdate(delta)
    -- Frame bookkeeping is part of our Lua callback's cost too. It closes the previous frame
    -- before runUpdate adds this frame's work to the new accumulator.
    Perf.Frame()
    return runUpdate(delta)
end

-- The span is our Lua's share of the frame for the DLL's trace (frame-trace.md §11). A native call, so only
-- while the session is active: the gate below explains the transition crash. A failure is said once.
local _luaSpanError
local function luaSpan(begin)
    if not Lifecycle.IsActive() then return end
    local ok, why = NCN.WriteLuaSpan(begin)
    if not ok and why ~= _luaSpanError and why ~= 'natives not ready' then
        print('[NCN][perf] Lua span not timed: ' .. tostring(why))
        _luaSpanError = why
    end
end

registerForEvent('onUpdate', function(delta)
    luaSpan(true)
    local r = Perf.Wrap('onUpdate', runProfiledUpdate, delta)
    luaSpan(false)
    return r
end)

-- ==========================================================================
-- onShutdown
-- ==========================================================================
registerForEvent('onShutdown', function()
    print('[NightCityNet] Shutting down lua-bridge...')
    -- Log.Uninstall is LAST, so everything below is still captured -- a shutdown is when the last line
    -- matters most.
    endTurns()

    NCN.Shutdown()

    NCN.CloseInputBox()        -- pop the input UI context, or movement stays blocked
    NCN.ClosePrompt()          -- no money card left on the HUD layer
    AIControl.Dispose()
    NCN.BodyEffectStop()       -- every effect the DLL holds, Johnny's unbounded idles too: the world is still up
    NCN.ClearOverheads()       -- our bubbles: nothing in the game expires one

    _uiOpen    = false
    _uiPending = nil
    _uiTarget  = nil

    print('[NightCityNet] lua-bridge shutdown complete.')
    Log.Uninstall()   -- real print back + the file closed, so a reload starts from a known state
end)

-- GetMod('nightcitynet'): what another CET mod may use (mod-events.md §1). Emit is queued for the live tick: a
-- mod's call is not behind our session gate (mod-bundles.md §6).
return { On = ModEvents.On, Off = ModEvents.Off, Emit = NCN.EmitLater }
