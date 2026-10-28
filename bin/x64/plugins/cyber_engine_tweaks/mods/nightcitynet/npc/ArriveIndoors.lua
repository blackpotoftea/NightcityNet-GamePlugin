-- ArriveIndoors.lua -- someone arrives at a flat: they come out of the lift and walk to V.
--
-- THE LIFT ARRIVAL, and it exists because a street one cannot do this. A trip to V (the DLL's
-- mover, walk or drive) starts from a ROAD, and a road is exactly what is missing forty
-- floors up. Given V indoors they place a body on the street below and issue a walk that the navmesh
-- refuses, which reads in the log as "no path to V" -- a true sentence about the wrong place.
--
-- So the shape is the same and only the first stage differs: world/Interior picks the lift instead of
-- NCN.ReadBestRoad picking a road, and everything after is the walk-in that already works.
--
--     pick -> validate -> spawn -> approach
--
-- WHAT THIS DELIBERATELY DOES NOT DO: open doors, ride the lift, or model floors. A visitor appears
-- beside the lift on V's own floor -- which is what a player sees when someone comes up to visit --
-- and walks the corridor. Anything more needs the lift's own state machine and buys nothing visible.

local ArriveIndoors = {}

local D = {}

--- deps:
---   playerPos()             -> {x,y,z}|nil
---   entryCandidates(pos, pick) -> spot[]|nil, why, terminal, considered
---                                                       (NCN.ReadLiftEntry)
---   frontDoor(pos)          -> door|nil, name, why      (NCN.ReadFrontDoor)
---   isStreamed(pos)         -> boolean, why              (NCN.CheckNavStreamed)
---   canWalkFrom(a, b)       -> boolean, why              (NCN.ReadNavTrace)
---   copySpec(key)           -> spec|nil                  (AIControl.RecipeFor)
---   spawnBody(key, opts)    -> id|nil                    (npc/AIControl.SpawnCopyNearV)
---   approach(ent, opts)     -> boolean                   (npc/Arrive.WalkIn)
---   describe(terminal)      -> string                    (NCN.DescribeLift)
function ArriveIndoors.Init(deps)
    D = deps or {}
end

local _run = nil

local function log(msg) print('[NCN][indoors] ' .. tostring(msg)) end

-- The same lift by id: the winner and its `considered` row are two decoded tables, never one.
local function sameLift(a, b) return a == b or (a ~= nil and b ~= nil and a.id ~= nil and a.id == b.id) end

-- DEBUG SCAFFOLDING, off by default, session-scoped, cleared by a restart. It exists because the
-- spot is re-searched every firing, so a spawn nobody can stand and watch twice in the same place is
-- the one thing you most want to watch.
--
-- A `spawnInView` OVERRIDE SAT BESIDE IT, REMOVED 2026-08-24: forcing the pop-in changed no warp
-- rate and the arrivals it was added to watch are attributable from the log now that every move line
-- carries a name.
local _pin = nil

--- Pin every indoor spawn to one point. `pos` nil/false clears it.
---@return table|nil pinned
function ArriveIndoors.PinSpawn(pos)
    if type(pos) == 'table' and tonumber(pos.x) and tonumber(pos.y) and tonumber(pos.z) then
        _pin = { x = tonumber(pos.x), y = tonumber(pos.y), z = tonumber(pos.z) }
        log(('spawn pinned to (%.1f, %.1f, %.1f)'):format(_pin.x, _pin.y, _pin.z))
    else
        _pin = nil
        log('spawn pin cleared -- the candidate search picks the spot again')
    end
    return _pin
end

--- Where indoor spawns are pinned, or nil when the search is in charge.
function ArriveIndoors.Pinned() return _pin end

--- Is anything in flight?
function ArriveIndoors.Busy() return _run ~= nil end

--- One line for a panel.
function ArriveIndoors.Describe()
    if not _run then return 'idle' end
    return ('%s: %s'):format(tostring(_run.key), tostring(_run.stage or 'starting'))
end

function ArriveIndoors.Cancel(why)
    if not _run then return false end
    local run = _run
    log(('cancelled (%s)'):format(tostring(why or 'no reason given')))
    _run = nil
    -- AND THE LOBBY SPOT THEY WERE HOLDING. An abandoned arrival that keeps its claim refuses that
    -- place to whoever replaces it -- which on a double press is the same person arriving.
    if D.releaseSpot and run.key then pcall(D.releaseSpot, run.key) end
    -- THE CALLER IS STILL WAITING. Cancel used to drop the run and return, so an in-flight spawn's
    -- callback found no run, bailed, and the completion callback never fired at all -- leaving
    -- npc/Arrive's mode set and its caller waiting on something that had already been thrown away.
    -- Reported exactly once, through the same latch as every other exit.
    if run.report then run.report(false, ('cancelled (%s)'):format(tostring(why or 'no reason'))) end
    return true
end

--- Bring `key` out of the lift on V's floor and walk them over.
---@return boolean started
--- `opts.pick`   'nearest' (default) or 'furthest' -- which lift on V's floor she comes out of.
--- `opts.toDoor` stop at V's front door instead of walking to V. The door is a PLACE, so she waits
---               outside it rather than at wherever V happens to be standing; when no door can be
---               found this falls back to V and SAYS SO, because silently walking in is the one
---               outcome the caller asked to avoid.
--- `opts.to` / `opts.toName` walk them to a destination of THEIR own instead of to V. Outranks
---               `toDoor`, which is a place derived from where the player is.
function ArriveIndoors.Start(key, onDone, opts)
    onDone = type(onDone) == 'function' and onDone or function() end
    opts = opts or {}
    ArriveIndoors.Cancel('a new indoor arrival was requested')

    -- IDENTITY, NOT EXISTENCE. Every callback below used to ask `if not _run`, which is true for the
    -- WRONG run as readily as the right one. Two presses in a row: the second cancels the first and
    -- installs its own run, then the first spawn's 20s patience expires and its onFailed clears the
    -- SECOND run's state and reports ITS caller's failure. The second spawn then arrives, finds no
    -- run, and returns without walking her anywhere and without reporting -- a body standing by the
    -- lift for the session, under a panel that says no arrival is in progress.
    --
    -- A run compares itself to the module's current one, so a stale callback can only no-op.
    local run = { key = key, stage = 'looking for the lift' }

    -- REPORTED EXACTLY ONCE. fail() is reachable from a synchronous refusal AND from onFailed, and
    -- Cancel now reports too; a latch is cheaper than reasoning about which orderings are possible.
    run.report = function(ok, why, at)
        if run.reported then return end
        run.reported = true
        onDone(ok, why, at)
    end

    local function fail(why)
        if _run == run then _run = nil end
        -- EVERY EXIT GIVES THE SPOT BACK, not just the two spawn callbacks. A claim expires on its
        -- own, so this is not correctness -- it is that a refused arrival holding a lobby place for
        -- eight seconds pushes the NEXT one onto a worse spot, or off the field entirely.
        if D.releaseSpot then pcall(D.releaseSpot, key) end
        log(tostring(why))
        run.report(false, why)
        return false
    end

    local vp = D.playerPos and D.playerPos() or nil
    if not vp then return fail('V has no world position yet') end

    _run = run

    local spots, why, terminal, considered = nil, nil, nil, nil
    if D.entryCandidates then spots, why, terminal, considered = D.entryCandidates(vp, opts.pick) end
    if not spots or #spots == 0 then
        return fail(('no way in: %s'):format(tostring(why or 'no entry point')))
    end
    log(('lift found (%s of %d on this floor) -- %s')
        :format(tostring(opts.pick or 'nearest'), #(considered or { 1 }),
                D.describe and D.describe(terminal) or 'unnamed'))
    -- THE FIELD, NOT JUST THE WINNER. "The lobby lift lost" and "the lobby lift was never seen" read
    -- identically from a line that names only what was chosen.
    -- Described the same way the winner is, so the lines are comparable -- and by SHAFT, since the
    -- ref tail numbers the stop and is identical across every lift in the building.
    for _, c in ipairs(considered or {}) do
        if not sameLift(c, terminal) then
            log(('   ...passed over: %s'):format(D.describe and D.describe(c) or '?'))
        end
    end

    -- WHERE SHE STOPS, decided BEFORE anything is spawned. A door that cannot be found must change
    -- the announcement, not the outcome silently.
    local stopAt, stopName = nil, nil
    -- AN EXPLICIT TARGET OUTRANKS `toDoor`. `toDoor` means "V's front door" -- a place derived from
    -- where the PLAYER is -- while this is a destination of the traveller's own, which is what an
    -- arrival at somewhere other than V needs (npc-virtual-entity.md 5a). Checked first so a caller
    -- passing both gets the one they named rather than the one we inferred.
    if type(opts.to) == 'table' and opts.to.x then
        -- V'S HEIGHT WHEN THE TARGET HAS NONE, NEVER 0.0. This is an INDOOR arrival: everything here
        -- happens on one floor, so the player's z is the honest stand-in and sea level is not. A
        -- fabricated 0.0 puts the target ~100m under a high-rise floor, every candidate ring then
        -- fails `canWalkFrom(c, stopAt)`, and the module aborts blaming a shut front door for a
        -- number we invented. Absent is not zero.
        stopAt   = { x = opts.to.x, y = opts.to.y, z = opts.to.z or vp.z }
        stopName = tostring(opts.toName or 'their destination')
        log(('she will come out of the lift and walk to %s'):format(stopName))
    elseif opts.toDoor then
        local door, dName, dWhy = nil, nil, nil
        if D.frontDoor then door, dName, dWhy = D.frontDoor(vp) end
        if door then
            stopAt, stopName = { x = door.x, y = door.y, z = door.z }, (dName or 'your door')
            log(('she will stop at %s, %.1fm from you -- not coming in')
                :format(stopName, door.dist or 0))
        else
            log(('asked to stop at your door, but none was found (%s) -- she will walk to YOU instead')
                :format(tostring(dWhy)))
        end
    end

    -- THE SPOT IS SEARCHED, NOT ASSUMED. The first attempt used one fixed step towards V and got
    -- "both ends on the navmesh but not connected" -- the point existed, it simply was not in the
    -- same island as the player. A lift lobby has walls; the corridor need not run at V.
    --
    -- BOTH CHECKS PER CANDIDATE, and streaming first because it is the cheaper call. A candidate that
    -- fails either is not a failure of the arrival, it is one ring rejected -- so nothing is reported
    -- until the whole list is exhausted.
    run.stage = 'finding a spot she can walk out of'

    -- EVERY LIFT ON THE FLOOR, NOT JUST THE CHOSEN ONE. `pick` answers "which lift would a visitor
    -- use", which is a different question from "which lift has a lobby the navmesh can reach" -- and
    -- when the winner failed, this gave up on walking altogether and placed her at V. Measured
    -- 2026-08-20: the furthest lift was picked, all 32 of its spots said "the START is off the
    -- navmesh", and the 14m lift that had walked fine minutes earlier was never tried. RoutineMove
    -- has walked the field like this since EntrySpotsAround was split out for exactly this reason.
    -- BOUNDED, because every candidate costs a full navmesh trace (two sphere queries and a path
    -- calculation) and this runs synchronously on the game thread. Unbounded it is 33 spots x every
    -- terminal on the floor, and the worst case is exactly the case this exists for -- nothing
    -- reachable, so every field is walked to exhaustion in one frame.
    local MAX_FIELDS = 3
    local fields = { { term = terminal, spots = spots } }
    if D.entrySpotsAround then
        for _, c in ipairs(considered or {}) do
            if #fields >= MAX_FIELDS then break end
            if not sameLift(c, terminal) then
                local okS, more = pcall(D.entrySpotsAround, c, vp)
                if not okS then
                    log(('could not get spots for %s: %s -- skipping that lift')
                        :format(D.describe and D.describe(c) or '?', tostring(more)))
                elseif type(more) == 'table' and #more > 0 then
                    fields[#fields + 1] = { term = c, spots = more }
                end
            end
        end
    end

    -- WHAT THE OCCUPANCY CHECK CAN SEE, once per arrival. "The spot was free" and "we could not tell"
    -- were the same silence until 2026-08-23 22:10, when a body 0.28m off the spot read as absent and
    -- the next arrival was created on top of it. A count of 0 beside a body you can see standing
    -- there is the whole diagnosis; `unreadable` is a different bug from `0`.
    if D.spotCensus then
        local seen, claims = D.spotCensus()
        log(('spot census: %s of our bodies visible, %d claim(s) held')
            :format(seen == nil and 'UNREADABLE -- every unclaimed spot will read as unknown, never free' or tostring(seen),
                    tonumber(claims) or 0))
    end

    local spot, lastWhy, tried = nil, nil, 0
    local usedTerm = terminal

    -- PINNED: skips the candidate loop ENTIRELY rather than seeding it, because a pin the navmesh
    -- check can still overrule is not a pin -- and a spawn that lands somewhere different each press
    -- is one nobody can stand and watch.
    if _pin then
        spot = { x = _pin.x, y = _pin.y, z = _pin.z }
        log(('spawn point PINNED to (%.1f, %.1f, %.1f) -- candidate search skipped')
            :format(spot.x, spot.y, spot.z))
    end
    -- WHERE IN ITS OWN LIST THE WINNER SAT. `tried` spans every lift now, so reporting it against
    -- one lift's `#spots` reads "candidate 36 of 33".
    local wonAt, wonOf = 0, 0
    for _, field in ipairs(fields) do
      if spot then break end
      usedTerm = field.term
      for idx, c in ipairs(field.spots) do
        tried = tried + 1
        local ok, w = true, nil
        if D.isStreamed then
            ok, w = D.isStreamed(c)
            if not ok then lastWhy = ('not streamed (%s)'):format(tostring(w)) end
        end
        -- CAN THEY ACTUALLY WALK OUT OF IT? Asked BEFORE a body exists, because the alternative is a
        -- person standing in a lobby forever with a log line about pathing.
        -- VALIDATED AGAINST WHERE SHE IS ACTUALLY GOING. Checking the route to V and then walking her
        -- to the door would validate a journey nobody makes -- and the door is the harder target,
        -- being the thing most likely to sit on the far side of a closed door's navmesh seam.
        if ok and D.canWalkFrom then
            ok, w = D.canWalkFrom(c, stopAt or vp)
            if not ok then lastWhy = tostring(w) end
        end
        -- IS ANYBODY STANDING ON IT. The check the other two cannot make: canWalkFrom is a STATIC
        -- navmesh query and knows nothing about bodies, which is why it answered `reachable` on 16 of
        -- 16 arrivals that then refused to move. The engine will not walk a body out of an occupied
        -- spot -- its mover honours collision avoidance and spot reservation -- so the pathfind fails
        -- on dispatch and the locomotion failsafe drops them on V.
        --
        -- MEASURED 2026-08-23: 9 arrivals fired within 15s of another one, ALL NINE warped; every
        -- arrival after a gap walked. The second body was created on the coordinates the first was
        -- still standing on, 0.9m along its walk.
        --
        -- UNKNOWN IS NOT FREE (`occupied == false` only): spawning on an answer we could not get is
        -- the bug itself.
        if ok and D.spotFree then
            local free, who = D.spotFree(c, key)
            if free ~= true then
                ok = false
                lastWhy = ('somebody is on it (%s)'):format(tostring(who or 'could not ask'))
            end
        end
        if ok then spot = c; wonAt, wonOf = idx, #field.spots break end
      end
    end

    -- SAY WHICH LIFT SHE IS ACTUALLY USING when it is not the one announced above, or the log names
    -- the winner of a contest and then walks her out of somewhere else.
    if spot and not sameLift(usedTerm, terminal) then
        log(('...the chosen lift had no reachable lobby -- using %s instead')
            :format(D.describe and D.describe(usedTerm) or 'another lift'))
    end

    -- DELIBERATELY NOT LOAD-BEARING. NCN.ReadFloorZ agreed in game once (2026-10-16, +0.12 m); this reports
    -- what it WOULD have chosen for the spot we picked anyway, so one press says whether it agrees.
    -- It is read-only on purpose -- an unproven height silently steering a spawn is how the last two
    -- placement bugs got in. Promote it once the log shows it agreeing, delete it if it does not.
    if spot and D.floorZ then
        -- PCALLED BECAUSE IT IS UNPROVEN. An instrument that can abort the thing it is measuring is
        -- worse than no instrument: the arrival would fail with a stack trace from the probe and look
        -- like a placement bug. Caught by its own test, which threw here deliberately.
        local ok2, fz, known, how, dz = pcall(D.floorZ, spot.x, spot.y, spot.z)
        if not ok2 then
            log('[floorz probe] threw; ignored (it steers nothing)')
        elseif known then
            log(('[floorz probe] the navmesh deck here is %.2f, we are using %.2f (%s, %+.2fm)')
                :format(fz, spot.z, tostring(how), dz))
        else
            log(('[floorz probe] no deck found in the column at the spot we are using (%.2f)')
                :format(spot.z))
        end
    end

    if not spot then
        -- A CLOSED DOOR IS THE LIKELY CAUSE once EVERY ring has failed. One rejection means a wall;
        -- all of them means the lobby and the flat are separate islands, which is what a shut door
        -- does. The count is reported because "none of 33 worked" and "the only one worked" are
        -- different diagnoses and both would otherwise print the same sentence.
        return fail(('no walkable route to you -- tried %d spot(s) around %d lift(s)%s, last said '
                     .. '"%s". If your door is shut, that is the first thing to try.')
                    :format(tried, #fields,
                            D.entrySpotsAround and '' or ' (only the chosen one -- no '
                                                        .. 'spots-for-a-lift dep wired)',
                            tostring(lastWhy or 'no reason')))
    end
    if wonAt > 1 then
        -- CANDIDATE, not ring: this counts spots (up to 33) within ONE lift's list, and there are
        -- only four rings. THE REASON RIDES ALONG: "candidate 3 of 33" says a spot was skipped and
        -- not why, and the answer that matters -- somebody was standing on it -- is the whole point
        -- of the check above.
        log(('the spot beside the lift was not usable (%s); using candidate %d of %d instead')
            :format(tostring(lastWhy or 'no reason recorded'), wonAt, wonOf))
    end

    -- HOW NEAR THE NEAREST OF OURS ACTUALLY IS, on the spot we chose. The occupancy radius is a
    -- guess; a pass/fail answer can never show the guess is wrong, and on 2026-08-23 22:41 it said
    -- free (correctly, at 1.5m) with the previous arrival ~2m away, and the spawn warped regardless.
    -- Printed on every arrival so the radius is chosen from the spread of these numbers.
    if D.spotNearest then
        local d, who, known = D.spotNearest(spot)
        log(('nearest of ours to the chosen spot: %s%s')
            :format(d and ('%.1fm'):format(d)
                      or (known and 'we own nobody' or 'UNREADABLE'),
                    who and (' (' .. who .. ')') or ''))
    end

    -- HOLD IT UNTIL THE BODY IS REAL. CreateEntity is asynchronous, so a second arrival fired in the
    -- same tick reads an empty lobby and takes this very spot -- which is the measured bug with the
    -- delay removed rather than fixed. The claim expires on its own, so a spawn that never lands
    -- cannot wedge the spot.
    if D.claimSpot then pcall(D.claimSpot, key, spot) end

    run.stage = 'spawning'
    if not D.spawnBody then
        -- AN ABSENT DEP IS NOT AN ENGINE REFUSAL. Reporting it as one sends the reader to a
        -- [NCN][copy] line that was never written.
        return fail('no spawner wired -- npc/AIControl was not injected')
    end

    -- PCALLED, LIKE THE PROBE ALREADY WAS. SpawnCopyNearV calls CreateEntity and DeleteCopies
    -- unguarded, so a throw here escaped into the panel's own pcall and left this module wedged at
    -- stage 'spawning' for the session -- Busy() true, no callback, no way back except a reload.
    -- THE RECIPE, WITHOUT WHICH THIS WAS A PANAM-ONLY FEATURE. AIControl fell back to a hardcoded
    -- table when no spec was passed, and that table had exactly one row. A promoted crowd
    -- NPC has a perfectly good record and appearance in persisted_npcs and was refused anyway --
    -- because nobody handed it over.
    local spec
    if D.copySpec then pcall(function() spec = D.copySpec(key) end) end

    local okSpawn, started = pcall(D.spawnBody, key, {
        at = { pos = { x = spot.x, y = spot.y, z = spot.z } },
        spec = spec,
        -- OUT OF VIEW. A visitor blinking into existence in front of V is the thing the wait exists
        -- to stop. The cost is that watching the spawn point makes it give up after 20s, and the
        -- answer to that is to read the log rather than to force the pop-in.
        spawnInView = false,
        -- EXISTS AND DRAWS. Without this a DES body can be created and answer a position while
        -- nothing is rendered where V is not -- the studio needed the same flag 8.7km out. Measured
        -- 2026-09-18: a made person "spawned" and "landed" by the lift, and there was nobody there.
        alwaysSpawned = true,
        -- NO GLITCH, unlike a street arrival -- and for the opposite reason. Out there the effect is
        -- skipped because nobody could see it; in here it would go off in a room the player is
        -- standing in. Someone stepping out of a lift needs no explaining.
        glitch = false,
        follow = false,
        onSpawned = function(ent)
            -- A STALE RUN CAN ONLY NO-OP. Not `if not _run` -- see the run token above.
            if _run ~= run then return true end
            -- THE BODY IS REAL NOW, so the world read can see it and the note is no longer needed.
            -- Released early rather than left to expire: a claim outliving its body would refuse the
            -- spot to the NEXT arrival for eight seconds after it stopped being true.
            if D.releaseSpot then pcall(D.releaseSpot, key) end
            run.body = ent
            run.stage = 'walking to you'
            -- HANDED STRAIGHT TO Arrive.WalkIn: the walk is a native trip. This module knows about
            -- lifts; it should not learn to walk.
            local ok = false
            if D.approach then
                pcall(function()
                    -- THE CALLER'S "they got there", FORWARDED WITH THE BODY. WalkIn fires
                    -- onArrive with no arguments, so anything that wants to act ON the arriver has
                    -- to be handed it -- and a raw handle cannot be captured here, because this
                    -- closure outlives the walk (hazard 5). A ref resolves to nil in a world we have
                    -- left, and the callback simply does not run.
                    local arrived = nil
                    if opts.onArrive then
                        local ref = require('identity/Bodies').Ref(ent)
                        arrived = function()
                            -- STILL GATED ON THE BODY even though the callback no longer takes one:
                            -- "they got to the door" is a claim about somebody who exists, and a ref
                            -- from a world we have left resolves nil rather than reading a freed
                            -- handle (hazard 5).
                            --
                            -- AND SAID WHEN IT DROPS. This used to cost a sound; it now costs the
                            -- only notification V gets that somebody is outside, and a silent skip
                            -- is indistinguishable from a callback that never fired at all.
                            local body = require('identity/Bodies').Get(ref)
                            if body then opts.onArrive(body)
                            else
                                log(('%s reached the door but their body was gone by then -- '
                                     .. 'nothing announced'):format(tostring(key)))
                            end
                        end
                    end
                    ok = D.approach(ent, { key = tostring(key), name = tostring(key),
                                           to = stopAt, toName = stopName,
                                           onArrive = arrived })
                         ~= false
                end)
            end
            if not ok then
                log('she is here but the walk did not start -- see the [NCN][approach] line above')
            end
            _run = nil
            run.report(true, nil, spot)
            return true
        end,
        onFailed = function(w)
            if _run ~= run then return end
            -- GIVE THE SPOT BACK. It expires anyway, but a refused spawn that holds a lobby place for
            -- eight seconds pushes the next arrival onto a worse one for no reason.
            if D.releaseSpot then pcall(D.releaseSpot, key) end
            fail(('the spawn failed: %s'):format(tostring(w)))
        end,
    })
    if not okSpawn then
        return fail(('the spawner threw: %s'):format(tostring(started)))
    end

    -- nil IS A SYNCHRONOUS REFUSAL -- no DynamicEntitySystem, no usable record, or a point outside
    -- the streamed world. No hook will ever fire, so it is reported here or not at all.
    if not started then
        return fail('the spawn was refused outright -- see the [NCN][copy] line above')
    end
    return true
end

return ArriveIndoors
