--[[
world/VehicleCustody.lua -- LETTING GO OF A CAR WE SPAWNED, without dropping whoever is in it.

    NCN.ReadOwnedIds / DropOwned -- ASK the engine what we put in the world. No policy, shared with the NPC side.
    this     -- the POLICY for cars specifically, which the NPC side must NOT inherit.

Releasing a car and releasing an NPC copy look alike and are not: a car has to be emptied first and
must never go while V is aboard, a copy wants the transition glitch and its registry cleared. Sharing
`NCN.DropOwned` is right; sharing a Release would force each to carry the other's rules.

THE BUG THIS EXISTS FOR IS LIVE ON SHIPPED CODE, and it is reachable the moment anyone rides with V.
`SpawnVehicleNearV` calls `DeleteVehicles()` immediately before `CreateEntity` -- "never stack two of
ours" -- and NOTHING ASKED WHO WAS INSIDE.

    the ride-restore seats a companion into the car on load
    the player presses "Spawn Panam car" again
    -> DeleteTagged despawns the car out from under them

A DESPAWN IS NOT AN UNMOUNT EVENT. `OnVehicleMountEvent` never fires, so the rider stays filed
Driving with a seat reserved and follow suspended, and nothing recovers them: `abortBoarding` only
sweeps `walking_to_car`. They are stuck in a state the world no longer supports.

So the delete grows a precondition, and it is two rules rather than one:

    RIDERS COME OUT FIRST   -- NCN.ExitCar is the event the state machine is waiting for.
    V ABOARD REFUSES        -- outright, no exception. Unmounting the PLAYER is
                               vehicleTransition.swift territory, not AIMountCommand, and yanking V
                               out of a moving car is not a cleanup, it is a bug with a different name.

Stage 3.4/3.5 of docs/design/spawned-vehicle-persistence.md. `Reconcile()` is the other half of that
item and is NOT here: it only means anything once a car actually survives a save, which is gated on
measurement 0 and is not built.
]]

local NCN = require('NCNNatives')   -- what WE put in the world, asked of the engine by tag
local Eid   = require('identity/Eid')   -- ONE entity-id string; see its header for what four cost

local VehicleCustody = {}

-- ONE RELEASE AT A TIME, and this is not tidiness -- an armed second one DELETES THE CAR SOMEBODY
-- JUST SPAWNED. The sequence, reproduced headless:
--
--   press 1, rider aboard  -> Release defers, its timer is armed
--   the rider gets out on their own
--   press 2                -> Release finds nobody, drops, creates car A
--   press 1's timer ticks  -> seats are empty, so it drops... and car A goes with it
--   press 1's onDone       -> creates car B
--
-- The player sees a car appear and vanish. Both presses are inside the <=2s wait, which is one
-- impatient double-click. `_pending` makes a second Release a no-op while one is in flight, and the
-- in-flight one re-checks the flag before its own drop -- so a delete can never outlive the decision
-- that ordered it.
local _pending = false

-- "NOT YET" IS A THIRD ANSWER, and it used to be spelled the same as one of the other two. The
-- deferred path returned `false, nil` -- byte-identical to what a FAILED DeleteTagged returns -- so a
-- caller following the documented contract ("false+nil means wait for onDone") would wait forever on
-- a release that had already finished and failed. Same shape as the absent-is-not-false rule: three
-- outcomes need three spellings.
VehicleCustody.PENDING = 'pending'

-- THE TAG, owned here rather than in AIControl, so there is one spelling of it. AIControl reads it
-- back off this module; four hand-copied spellings of one origin radius once disagreed and rebuilt a
-- companion at the map origin (world/Origin.h).
VehicleCustody.TAG = 'ncn_vehicle'

-- NEVER SWEPT, declared here so the decision sits next to the thing it describes. The spawn ledger
-- reclaims orphaned tags at activation, and this tag names a car THE PLAYER OWNS: it persists on
-- purpose, so sweeping it would delete their summoned vehicle on every single load. Registered
-- explicitly rather than left out, because "not in the list" and "deliberately excluded" have to
-- look different to whoever reads this next.
require('NCNNatives').SpawnRegister(VehicleCustody.TAG, false)

-- Cars WE spawned that have a body right now. Bodies, not ids: only something spawned can be sat in.
--
-- KEYED THROUGH Eid, NOT A LOCAL tostring. The first version of this file derived its own id string
-- and was the FIFTH hand-rolled deriver -- the exact thing identity/Eid.lua was written to end. Its
-- header states the rule: "Every table keyed on a body should key on THIS." Two of the four earlier
-- copies disagreed on a `ULL` suffix and a promoted NPC lost her name, memory and voice to it. Both
-- sides here happened to agree, which is how that bug looked right up until the day it did not.
--
-- Eid.Of also carries the IsDefined guard, which its header calls load-bearing rather than
-- defensive: an RTTI read on a dead handle takes the process down UNCATCHABLY, so a pcall around it
-- is decoration.
-- IDS, NOT BODIES, and that is the whole safety story. An EntityID is a value struct with no object
-- behind it, so holding one can never dangle; `id.hash` gives the same string `Eid.Of(entity)` would,
-- without touching the entity at all. The previous version resolved handles just to read an id off
-- them -- an RTTI read on a car that a save load may already have torn down, which is the shape both
-- crash dumps point at (R14 = vehicleCarBaseObject, twice, same instruction).
--
-- Everything downstream only ever does `cars[someEid]`, a string lookup. Nothing here needs a body.
local function ourCars()
    local byEid, n = {}, 0
    for _, id in ipairs(NCN.ReadOwnedIds(VehicleCustody.TAG) or {}) do
        local e = Eid.Norm(id)
        if e ~= '' then byEid[e] = true; n = n + 1 end
    end
    return byEid, n
end

-- The car a body sits in, by the mounting facility (NCN.ReadMount): its eid, '' = mounted in a car nobody can name,
-- nil = on foot -- or unread, with why. `npc` nil = V.
local function rideOf(npc)
    local m, why = NCN.ReadMount(npc == nil and '' or Eid.Of(npc))
    if not m then return nil, why end
    if m.mounted ~= true then return nil end
    return Eid.Norm(m.car or '')
end

--- LET THE CAR GO. Disembarks OUR FOLLOWERS out of it first, and refuses outright while V is aboard.
---
--- FOLLOWERS ONLY, DELIBERATELY -- an earlier version of this header claimed "anyone mounted in one
--- of ours" and that was both untrue and undesirable. The loop walks Party.Bodies(), so a body that
--- is not ours to command is never yanked out of a seat: pulling a stranger out of a car is not
--- cleanup, it is us reaching into somebody else's business.
---
--- The residual risk is stated rather than papered over: we have no read for "who else is in this
--- car", so a non-follower seated in one of ours is invisible here and would go with it. Nothing in
--- the mod seats a non-follower (EnterVehicle is only called on roster members), so it is unreachable
--- today -- but it is unreachable by CALLER DISCIPLINE, not by a guard, and that distinction is
--- exactly what stops being true when somebody adds the next caller.
---
--- REFUSES RATHER THAN FORCING, on V. The caller's options are then honest ones -- get out, or do not
--- delete -- instead of a "cleanup" that teleports the player out of a car they are driving.
---
--- SENDING THE UNMOUNT IS NOT THE SAME AS THEM BEING OUT, and that distinction cost a companion.
--- The first version called ExitVehicle, logged "disembarked (ok)" -- which only means the AI command
--- was accepted -- and dropped the car in the same tick. With isInstant=false they were still walking
--- out of the door. Panam went with the car; the party screen then showed her in the roster and
--- nowhere in the world, because the ROW survives and the body does not. Measured 19:39:11.
---
--- So: instant exit, then WAIT for the seats to actually empty, then drop.
---
--- `onDone(ok, refusal)` fires SYNCHRONOUSLY when nobody had to move -- the common case, and what
--- keeps SpawnVehicleNearV able to return an id -- and asynchronously when it had to wait.
---@param why string|nil  what this release is for, for the log line
---@param onDone fun(ok: boolean, refusal: string|nil)|nil
---@return boolean|string ok, string|nil refusal
---        true = done. false + a reason = refused. VehicleCustody.PENDING = deferred, wait for onDone.
function VehicleCustody.Release(why, onDone)
    local Party     = require('npc/Party')
    local function finish(ok, refusal)
        _pending = false
        if onDone then pcall(onDone, ok, refusal) end
        return ok, refusal
    end

    -- A RELEASE IS ALREADY WAITING FOR A SEAT TO EMPTY. Starting a second one arms a delete that will
    -- land after this one's car is built and take it with it.
    if _pending then
        local refusal = 'a release is already in flight'
        print('[NCN][car] release REFUSED (' .. tostring(why or 'no reason given') .. ') -- ' .. refusal)
        if onDone then pcall(onDone, false, refusal) end
        return false, refusal
    end

    local cars, n = ourCars()
    if n == 0 then
        -- NOTHING SPAWNED IS NOT NOTHING TAGGED. A car streamed out has no body to find here but is
        -- still ours and still has to go, so the drop runs either way.
        return finish(NCN.DropOwned(VehicleCustody.TAG), nil)
    end

    -- V FIRST, because the refusal must happen before anybody is pulled out of a seat. Refusing
    -- halfway through would leave the companions standing in the road AND the car still there.
    -- The facility, never `player:GetMountedVehicle()`: that read returns nil for a seated occupant, and
    -- this is the one check that must never be wrong. Unread refuses too -- never despawn on a guess.
    local vCar, vWhy = rideOf(nil)
    local vRefusal = (vCar == nil and vWhy and ('V\'s seat did not read: ' .. tostring(vWhy)))
                     or (vCar == '' and 'V is in a car we cannot identify')
                     or (vCar and cars[vCar] and 'V is sitting in it')
                     or nil
    if vRefusal then
        local refusal = vRefusal
        print('[NCN][car] release REFUSED (' .. tostring(why or 'no reason given') .. ') -- ' .. refusal)
        return finish(false, refusal)
    end

    -- EVERY RIDER OUT, and through ExitCar rather than a despawn, because the exit is what the
    -- state machine is listening for. A despawn leaves them filed Driving forever.
    --
    -- The facility, never GetMountedVehicle: the shortcut returns nil for a seated passenger, so this
    -- loop found zero riders ("disembark: 0 out" with two aboard, 2026-08-02 19:10:45).
    -- SEATED SOMEWHERE WE CANNOT NAME -- or unread? REFUSE: we are about to DESPAWN a car, and "in a car,
    -- unidentified" cannot be treated as "not in ours" without gambling somebody's body on it.
    local seated = {}
    for npcId, npc in pairs(Party.Bodies()) do
        local ride, rwhy = rideOf(npc)
        seated[npcId] = ride
        if ride == '' or (ride == nil and rwhy) then
            local refusal = tostring(npcId) .. (ride == '' and ' is in a car we cannot identify'
                                                 or (' -- their seat did not read: ' .. tostring(rwhy)))
            print('[NCN][car] release REFUSED (' .. tostring(why or 'no reason given') .. ') -- '
                  .. refusal .. '. Not gambling their body on it.')
            return finish(false, refusal)
        end
    end

    local riders, emptied = {}, 0
    for npcId, npc in pairs(Party.Bodies()) do
        local ride = seated[npcId]
        if ride and cars[ride] then
            -- INSTANT. The polite exit takes seconds and the car is about to stop existing.
            local r, ewhy = NCN.ExitCar(Eid.Of(npc), true)
            local ok = type(r) == 'table' and r.ok == true
            riders[#riders + 1] = npcId      -- the ID, never the handle -- see stillAboard below
            emptied = emptied + 1
            print(('[NCN][car] release: %s was in our car -- unmount sent (%s)')
                  :format(tostring(npcId), ok and 'ok' or ('refused: ' .. tostring(r and r.why or ewhy))))
        end
    end

    -- STILL IN THE SEAT? A sent command is not a vacated seat. Anyone left is checked each tick and
    -- the car goes only once they are all out -- or once the wait runs out, which is logged rather
    -- than swallowed, because dropping an occupied car destroys the body and leaves the roster row
    -- pointing at nobody. That is the failure this whole function exists to prevent.
    --
    -- NPC IDS IN THE CLOSURE, NOT HANDLES, AND THE BODIES ARE RE-FETCHED EVERY TICK. The first
    -- version captured the puppet handles and re-read them at 10 Hz for up to two seconds -- through
    -- the exact window where the world is tearing entities down, which is when this runs. A handle
    -- two seconds old is a promise about the past; Party.Bodies re-resolves per call and its own
    -- header argues the same point for the same reason.
    local function stillAboard()
        local live = Party.Bodies()
        for _, id in ipairs(riders) do
            local npc = live[id]
            if IsDefined(npc) then
                local ride = rideOf(npc)
                if ride and cars[ride] then return true end
            end
        end
        return false
    end

    if emptied > 0 and stillAboard() then
        _pending = true                -- cleared by finish(), or by the abort branch below
        local Cron, waited, timer = require('lib/Cron'), 0.0, nil
        timer = Cron.Every(0.1, function()
            waited = waited + 0.1
            local out = not stillAboard()
            if not out and waited < 2.0 then return end
            Cron.Halt(timer)
            if not out then
                _pending = false
                -- NAME WHO IS OUT AND WHO IS NOT. On an abort the car stays, so anyone who DID leave
                -- was pulled out for nothing -- the mirror of the failure the V-first ordering exists
                -- to avoid. They are not stranded (the car is still there and boarding re-seats them
                -- when V gets in), but it is a real cost and a silent one would be worse: the log has
                -- to say who moved, or the next reader sees "car stays" and assumes nothing happened.
                local stuck = {}
                local live = Party.Bodies()
                for _, id in ipairs(riders) do
                    local npc = live[id]
                    local ride = IsDefined(npc) and rideOf(npc) or nil
                    if ride and cars[ride] then stuck[#stuck + 1] = tostring(id) end
                end
                print(('[NCN][car] release ABORTED (%s): %d of %d rider(s) still seated after %.1fs '
                       .. '(%s) -- the car STAYS. Dropping it would delete them. The other(s) are out '
                       .. 'and can re-board.')
                      :format(tostring(why or 'no reason given'), #stuck, #riders, waited,
                              table.concat(stuck, ', ')))
                if onDone then pcall(onDone, false, 'riders would not leave the car') end
                return
            end
            local ok = NCN.DropOwned(VehicleCustody.TAG)
            print(('[NCN][car] release (%s): %d car(s), %d rider(s) out after %.1fs -- %s')
                  :format(tostring(why or 'no reason given'), n, emptied, waited,
                          ok and 'dropped' or 'DeleteTagged FAILED'))
            finish(ok, nil)        -- clears _pending, then answers
        end)
        return VehicleCustody.PENDING, nil   -- see the constant: NOT the same as a refusal
    end

    local dropped = NCN.DropOwned(VehicleCustody.TAG)

    -- ALWAYS SAY SOMETHING. This used to print only when it moved a rider or failed, so the ordinary
    -- case -- a car dropped with nobody in it -- left NO line at all. That is indistinguishable in a
    -- log from "the release never ran", and it cost exactly that confusion on 2026-08-02: a spawn at
    -- 19:28:39 with no release line was read as the fix not being deployed, when a silent success
    -- looks the same. A precondition nobody can see running is one nobody can trust.
    print(('[NCN][car] release (%s): %d car(s), %d rider(s) out -- %s')
          :format(tostring(why or 'no reason given'), n, emptied,
                  dropped and 'dropped' or 'DeleteTagged FAILED'))
    return finish(dropped, nil)
end

return VehicleCustody
