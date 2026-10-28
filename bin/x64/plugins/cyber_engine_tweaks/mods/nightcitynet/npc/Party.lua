--[[
npc/Party.lua -- WHO IS WITH V. The one place to ask.

The store is NATIVE (native/src/companion/Party.h); this is the Lua face of it. Party.h has the whole
argument, but the two rules that matter at this layer:

  THE ENGINE OWNS THE FACT, THE ROSTER OWNS THE RECORD. AIControl.IsFollower(puppet) is the truth
  about a BODY and only Lua can ask it. The roster is the truth about a PERSON, and it is the only
  half that survives a fast travel -- the handle is a corpse and the community's lists are empty, so
  nothing can be asked, but they are still following. Reconcile is where the two meet.

  A LOST BODY IS NOT A DISMISSAL. Streaming out, a loading screen, a despawn -- none of those mean
  V let them go. Only Leave does.

A MEMBER IS ANYONE. Saul, Mitch and Jackie follow too, and a crowd body of either sex can be
promoted into the party -- so everything here says "they", never "she". The rule is already written
down at debug/DebugMenu.lua:2493 and it applies to every line of this file.

Before this, "who is following" was five tables inside npc/AIControl.lua (followers, followerKeys,
ftPending, summoned, copies), none of them readable from outside it, and the context build re-derived
isFollower every turn for the ONE target -- so the prompt could never say "Panam and Judy are with
you."

NO SECOND COPY. There is deliberately no Lua mirror of the roster: native is the only store, and
without the DLL every call here degrades to "nobody is following", exactly like every other native
feature. A parallel Lua table would be a second copy of the judgement, which is the bug this
codebase keeps paying for (npc/Actions.lua:15).
]]

local Eid            = require('identity/Eid')            -- ONE entity-id string
local NCN             = require('NCNNatives')

local Party = {}

-- npcId -> the EntityID OBJECT, kept from when there was a live puppet to ask.
--
-- This is what makes a member's position knowable WITHOUT a proximity scan: Game.FindEntityByID
-- hands back the live entity wherever it is, at any distance, so "how far away are they" never
-- depends on them being inside some radius we picked. An EntityID is a value, not a handle -- it
-- stays valid as a Lua value after the entity is destroyed, and a crowd body that streams back in
-- returns under the SAME id (measured: 10002718, out and back inside a second).
--
-- The same trick AIControl.entityIds already plays for the fast-travel recovery ("her EntityID,
-- while she still has a body to ask"), generalised from voiceTag-keyed characters to every member.
--
-- Lua-side, so a CET reload empties it while the native roster survives. That is the one case the
-- scan fallback in AIControl.ReacquireBodies exists for.
local bodyRef = {}

-- WHO V HAS LET GO, this session. Not a cache -- a VETO.
--
-- The engine cannot take the AIFollowerRole off a crowd record (see AIControl.clearFollowRole), so
-- releasing one leaves the role in place. RediscoverFollowers asks the engine who is following and
-- would immediately re-recruit exactly the people V just dismissed. This set is what stops that, and
-- it is why "stop following" no longer has to mean deleting the body.
--
-- Session-scoped like the roster: a new save has never dismissed anybody.
local released = {}

--- The canonical key for this body: the same npcId memory, facts, affect and voice file under.
--- The DLL owns the derivation (NCN.NpcIdOf); this only falls back when it cannot answer.
function Party.NpcIdOf(npc)
    if not IsDefined(npc) then return nil end

    local id = NCN.NpcIdOf(npc)
    if type(id) == 'string' and id ~= '' then return id end

    -- NO voiceTag FALLBACK. It used to return the raw tag here, which skips BOTH gates the real
    -- resolver applies: rule 0 (a crowd body may not claim a voiceTag) and rule 1's personal-tag test.
    -- That is the path a Jig-Jig body took to resolve as `johnny`, write into Johnny Silverhand's store
    -- and speak in his cloned voice. Identity.Derive already has a loud, correct fallback for a missing
    -- native; a second quiet one here could only ever disagree with it, and it disagreed unsafely.
    --
    -- Eid.Of, NOT a raw tostring: the native mints `anon_9001439` (NormalizeEntityId strips), so an
    -- unstripped `anon_9001439ULL` here is a SECOND npcId for the same body -- and npcId is the memory,
    -- facts, affect, voice and graph-node key at once. This is the split MergeUllKeys() had to repair
    -- after the fact; deriving it the one way is how it stops happening.
    local e = Eid.Of(npc)
    if e then return 'anon_' .. e end

    return nil
end

-- ONE eid string for the whole mod (identity/Eid.lua) -- this derived its own, unstripped.
local eidHashOf = Eid.Of

local function now()
    return NCN.GameSeconds()
end

--- Drop this person's body reference. For DEPARTURE only (Leave, Reconcile) -- never for a
--- stream-out, which KEEPS it precisely so the same body can be found again when it returns.
local function forgetBody(npcId)
    bodyRef[npcId] = nil
end

-- JOINING IS WHAT KEEPS THEM ACROSS A LOAD (kept-with-v.md §2), whatever spawned the body. The rule
-- is native; the record comes from the recipe ladder, which is Lua's.
local function fileWithV(npcId, how, name)
    if how ~= 'copy' or not NCN.PartyFileWithV then return end
    local spec
    local okR, errR = pcall(function() spec = require('npc/AIControl').RecipeFor(npcId) end)
    if not okR then print('[NCN][party] ' .. npcId .. ': recipe read threw -- ' .. tostring(errR)) end
    spec = type(spec) == 'table' and spec or {}
    local said, known = NCN.PartyFileWithV(npcId, how, spec.record, spec.appearance, spec.displayName or '')
    if not known then
        print('[NCN][party] ' .. npcId .. ': NCN_PartyFileWithV missing -- they will not survive a load')
    elseif said == 'filed' or said == 'carried' then
        NCN.WriteCarriedFollow(npcId:lower(), true)
        NCN.BindOrigin(npcId)
        print(('[NCN][party] %s is with V now -- they come back after a load'):format(npcId))
    elseif said:find('^refused') then
        print(('[NCN][party] %s (%s) not kept with V -- %s'):format(tostring(name), npcId, said))
    end
end

--- They are with V now. `how` says which spawn mechanism owns the body: 'borrowed' (the community
--- singleton), 'copy' (ours, via DynamicEntitySystem) or 'crowd' (a body that was already standing
--- there). Returns npcId, isNew -- isNew is false when they were already a member, so a caller can
--- announce a join exactly once. The follow upkeep tick and the fast-travel recovery both re-send
--- MakeFollower; neither is an arrival.
function Party.Join(npc, how, name)
    local npcId = Party.NpcIdOf(npc)
    if not npcId then return nil, false end

    -- Also the moment they pick up a NEW body -- the fast-travel recovery and a copy respawn both
    -- come back through here. Overwriting is the whole of it now: one entry per person, so a body
    -- they no longer wear cannot be left behind to answer for them.
    local eid = eidHashOf(npc)
    pcall(function() bodyRef[npcId] = npc:GetEntityID() end)

    -- THEIR NAME IF THEY HAVE ONE, the record label if not.
    --
    -- NCN.ExistingName is a pure read -- cache, then the frozen row -- so this cannot be the thing
    -- that decides they are called anything. NCN.NameOf would MINT a name, and a person should not
    -- acquire one because they started following V. In practice a follower has been talked to, so
    -- the name is already frozen and this finds it; the label ("Citizen", "Joytoy") is the honest
    -- answer only for somebody nobody has named yet.
    if type(name) ~= 'string' or name == '' then
        name = NCN.ExistingName(npcId) or ''
    end
    if name == '' then name = NCN.BodyName(npc) end

    released[npcId] = nil   -- asked to follow again: the earlier dismissal is spent

    local isNew = NCN.PartyAdd(npcId, name, how or 'crowd', eid or '', now())

    -- ARRIVALS ARE WORTH ONE LINE, and only arrivals. The follow upkeep and the fast-travel recovery
    -- both re-send MakeFollower every tick, so printing on every Join would bury the log -- `isNew`
    -- is exactly the "this is the first time" signal, and it is why PartyAdd returns it.
    --
    -- Until now only FAILURE spoke here, so a roster that quietly filed somebody under the wrong key
    -- looked identical to one that worked. That is how a crowd follower keyed on a shared "citizen"
    -- bank tag went a whole session unnoticed: nothing wrong was printed, because nothing was.
    if isNew then
        print(('[NCN][party] +%s (%s) as %s -- %d in the party')
              :format(name ~= '' and name or '?', npcId, how or 'crowd', Party.Count()))
        fileWithV(npcId, how, name)
    end
    -- WALKING WITH V IS A REASON TO EXIST. The presence sweep will not give anybody a body unless
    -- something asked for them, and joining the party is one of the four things that ask.
    pcall(function() require('npc/Embodiment').Want(npcId, 'party') end)
    return npcId, isNew
end

--- V let them go. The ONLY way out of the roster from our side (the other is Reconcile, when the
--- engine says the role is gone). Takes an npcId or a puppet.
---
--- Records the VETO too: whatever the engine still believes about the AIFollowerRole on that body,
--- V has decided, and rediscovery must not undo it.
function Party.Leave(who, why)
    local npcId = type(who) == 'string' and who or Party.NpcIdOf(who)
    if not npcId then return false end

    forgetBody(npcId)
    released[npcId] = true
    -- AND LEAVING ENDS IT. Not a release -- the body stays where it is and somebody may still want
    -- it -- but the sweep stops treating "near V" as a standing invitation to rebuild them.
    pcall(function() require('npc/Embodiment').Unwant(npcId) end)
    return NCN.PartyRemove(npcId, why or '', now())
end

--- A waiter from the save, already back on the roster natively (carried-to-native.md §5b C5): their dot
--- is held at the spot, and they are wanted so the sweep gives them a body there when V comes near.
function Party.OnCarriedWait(ev)
    NCN.WriteHoldWaiting(ev.npcId, { x = ev.x, y = ev.y, z = ev.z }, tonumber(ev['until']) or 0)
    local okW, errW = pcall(function() require('npc/Embodiment').Want(ev.npcId, 'party') end)
    if not okW then print('[NCN][party] ' .. ev.npcId .. ': want threw -- ' .. tostring(errW)) end
end

--- THEY GAVE UP WAITING (was Carried.lua's gaveUp): the DLL said whose wait ran out, on a load or at its
--- deadline. Off the roster, not rebuilt, and they remember it. A body still standing there stays until
--- V is far enough for the sweep to take it -- it is not deleted in front of anyone.
function Party.OnCarriedGaveUp(ev)
    local npcId = ev.npcId
    local AIControl = require('npc/AIControl')
    local body
    if ev.bodyless ~= true then
        pcall(function()
            local id = AIControl.GetCopyId(npcId:lower())
            if id ~= nil then body = Game.FindEntityByID(id) end
        end)
        if not IsDefined(body) then pcall(function() body = Party.BodyOf(npcId) end) end
        if IsDefined(body) then pcall(function() AIControl.EndWait(body) end) end
    end
    local place
    if type(ev.x) == 'number' then
        local r, why = NCN.ReadRegionAt(ev.x, ev.y, ev.z)
        if r == nil then print('[NCN][party] where they waited did not read -- ' .. tostring(why)) end
        if r and r.found and type(r.name) == 'string' and r.name ~= '' then place = 'for them in ' .. r.name end
    end
    pcall(function() Party.Leave(npcId, 'gave up waiting for V') end)
    if ev.bodyless == true or not IsDefined(body) then
        NCN.ReleaseCarried(npcId, { bodyGone = true })
        -- HOME FROM THE WAIT SPOT, the way a released body goes (npc-journey-legs.md step 5b).
        local spot = type(ev.x) == 'number' and { x = ev.x, y = ev.y, z = ev.z } or nil
        local went, how = NCN.WriteSendHome(npcId, spot, 'gave up waiting')
        if not went then
            NCN.LocatorForget(npcId)   -- the DLL forgets on its own refusal; this covers a door that could not answer
            print(('[NCN][party] %s not sent home (%s) -- back to their schedule'):format(npcId, tostring(how)))
        end
    else
        NCN.StopCarrying(npcId, 'gave up waiting')
        -- A body still standing goes home when the DLL releases it once V is far.
        NCN.LocatorForget(npcId)
    end
    -- The cue wakes the game master, whose ask needs whether V's phone reaches them (gm-event-cue.md §4).
    if not NCN.PushPhoneReach(npcId) then print('[NCN][party] phone reach for ' .. tostring(npcId) .. ' was not told') end
    local okE, errE = pcall(function()
        NCN.Emit('npc.gave_up_waiting', { npc = npcId, npcName = ev.name or npcId, place = place or 'for them' })
    end)
    if not okE then print('[NCN][party] gave-up event threw -- ' .. tostring(errE)) end
    print(('[NCN][party] %s gave up waiting for V and went back to their day'):format(npcId))
end

--- Has V dismissed this person? Rediscovery asks before re-recruiting anybody the engine still
--- flags as a follower.
function Party.WasReleased(npcId)
    return type(npcId) == 'string' and released[npcId] == true
end

--- They may be recruited again -- a fresh, deliberate "follow me" clears the veto.
function Party.ClearRelease(npcId)
    if type(npcId) == 'string' then released[npcId] = nil end
end

--- The body despawned -- a stream-out, a loading screen, a plain OnDetach. THEY ARE STILL
--- FOLLOWING. Takes the EntityID hash string, because the one caller is the detach hook and the
--- puppet there must not be asked anything else. Unknown hash = not one of ours = no-op.
---
--- THE INDEX ENTRY STAYS. A stream-out is not a change of body: the same EntityID comes back a
--- moment later (measured -- a crowd follower detached and re-attached inside one second, keeping
--- id 10002718). Forgetting the hash here made that unrecoverable, because nothing re-derives it:
--- there is an OnDetach hook and no OnAttach, so the link was severed permanently and the party
--- read as "no body in the world" while they stood next to V. MemberAt is how the link is repaired,
--- and it needs this entry to still be here.
function Party.BodyGone(eidHash)
    if type(eidHash) ~= 'string' or eidHash == '' then return false end
    local npcId = Party.MemberAt(eidHash)
    if not npcId then return false end
    return NCN.PartySetBody(npcId, '', now())
end

--- Is this EntityID hash one of ours, and whose?
---
--- The one caller that matters is the OnDetach hook, which has a dying puppet and may ask it for
--- nothing but its EntityID -- an RTTI read on an invalid handle inside an Observe hook is an
--- uncatchable AV, not a pcall-able error. So the question has to be answerable from a hash alone,
--- and it is: bodyRef already holds each member's EntityID, and comparing hashes over a party of
--- one to three costs less than the second index this used to keep in step with the first.
function Party.MemberAt(eidHash)
    if type(eidHash) ~= 'string' or eidHash == '' then return nil end
    for npcId, eid in pairs(bodyRef) do
        local h
        pcall(function() h = tostring(eid.hash) end)
        if h == eidHash then return npcId end
    end
    return nil
end

--- THEY HAVE A BODY AGAIN. The other half of BodyGone, and the reason it exists separately from
--- Join: a crowd body that streams back in is the SAME person with the SAME EntityID, and no
--- MakeFollower runs for it. Join covers the cases where a new body is minted (the fast-travel
--- recovery, a copy respawn); this covers the far more common one where the old body simply
--- returned.
function Party.BodyBack(npcId, npc)
    if type(npcId) ~= 'string' or npcId == '' then return false end
    local eidHash = eidHashOf(npc)
    if not eidHash then return false end
    pcall(function() bodyRef[npcId] = npc:GetEntityID() end)
    return NCN.PartySetBody(npcId, eidHash, now())
end

--- THIS MEMBER'S LIVE BODY, or nil when they have none in the world right now.
---
--- Resolved from the stored EntityID, so it works AT ANY DISTANCE and costs one lookup -- no
--- proximity scan, no radius. If this returns nil the entity genuinely does not exist: the game
--- streamed it out and destroyed it, and there is no position to report because there is nothing
--- there. That is the only honest "we cannot say where they are".
function Party.BodyOf(npcId)
    local eid = bodyRef[npcId]
    if not eid then return nil end
    local h
    pcall(function() h = Game.FindEntityByID(eid) end)
    return IsDefined(h) and h or nil
end

--- Do we still hold an EntityID for this member? FALSE means we cannot resolve them at all, which
--- is a different problem from "the body is streamed out" and needs a different cure.
---
--- It happens for one reason: bodyRef is Lua state and a CET "reload all mods" wipes it, while the
--- native roster survives. So after a reload every member is unresolvable and would read as bodiless
--- forever. AIControl.ReacquireBodies watches for this and rebuilds the ref from the one thing that
--- DID survive -- the roster's own bodyEid -- by matching it against nearby bodies.
function Party.NeedsRef(npcId)
    return type(npcId) == 'string' and npcId ~= '' and bodyRef[npcId] == nil
end

-- No Party.Stance. WHAT a member is doing is NpcState's question, not the roster's -- stance was a
-- poor-man's mode field, and having two answers to "are they in a car" is how this whole area got
-- expensive. The roster answers WHO IS WITH V and nothing else; cet/npc/NpcState.lua answers the rest.
-- (The native still carries a stance column, unused, until the store's shape is revised.)

--- Is this person with V? IDENTITY, not body -- true for a follower who is streamed out, which is
--- the whole reason the roster exists. Ask AIControl.IsFollower instead when the question is
--- really "does this puppet have the role right now".
function Party.Is(who)
    local npcId = type(who) == 'string' and who or Party.NpcIdOf(who)
    if not npcId then return false end
    return NCN.PartyIs(npcId)
end

--- EVERY MEMBER WHO HAS A BODY RIGHT NOW, as {npcId = puppet}. The replacement for AIControl's
--- `followers` handle cache.
---
--- A cache of handles had to be kept in step with the world and could not be: it went stale the
--- moment a body streamed out, and three separate bugs came from reading it afterwards (a car that
--- seated nobody, a distance column that said "no body" for everyone, a follower who silently
--- stopped being commanded). This asks instead, and cannot be stale.
---
--- Cost is the party, not the crowd: one FindEntityByID per member, and a party is one to three
--- people. Somebody streamed out is simply absent -- which is the honest answer and the one every
--- caller wanted from the cache anyway.
function Party.Bodies()
    local out = {}
    for _, m in ipairs(Party.List()) do
        local npc = Party.BodyOf(m.npcId)
        if IsDefined(npc) then out[m.npcId] = npc end
    end
    return out
end

--- The roster, oldest member first: {npcId, name, how, stance, bodyEid, hasBody, since, lastSeen}.
---
--- The name is RE-READ here, not served from what was stored at join. A crowd body joins as
--- "Citizen" and is named a moment later -- V talks to them, or they are promoted -- and a row
--- frozen at join time would go on saying Citizen for the rest of the session while the log, the
--- subtitle and their own dialogue all used the real name. NCN.ExistingName is a pure read (a cache
--- hit for anyone already named), so this costs a table lookup per member and never mints a name.
function Party.List()
    local rows = NCN.PartyList()
    for _, m in ipairs(rows) do
        local named = NCN.ExistingName(m.npcId)
        if named then m.name = named end
    end
    return rows
end

function Party.Count() return NCN.PartyCount() end

--- One member's row, or nil. `how` ('borrowed' | 'copy' | 'crowd') is the field worth asking for:
--- it decides what may be done to that body -- whether it can be re-roled, whether it survives a
--- fast travel, and how it should leave when V dismisses them.
function Party.Get(npcId)
    if type(npcId) ~= 'string' or npcId == '' then return nil end
    for _, m in ipairs(Party.List()) do
        if m.npcId == npcId then return m end
    end
    return nil
end

--- Hand the engine's verdict to the roster for the bodies we could actually SEE.
--- `verdicts` is {npcId = boolean}. An id left out is LEFT ALONE -- no body means no verdict, and a
--- follower who merely walked out of scan range must not be dropped for being out of sight.
--- Returns the npcIds dropped, so the caller can say so out loud.
function Party.Reconcile(verdicts)
    local dropped = NCN.PartyReconcile(verdicts or {}, now())
    for _, npcId in ipairs(dropped) do forgetBody(npcId) end
    return dropped
end

--- A GENUINE session boundary: a load, or exit to menu. NOT a teardown and NOT a fast travel --
--- the roster surviving a loading screen is the point of storing it natively.
function Party.Clear()
    bodyRef, released = {}, {}
    return NCN.PartyClear()
end

return Party
