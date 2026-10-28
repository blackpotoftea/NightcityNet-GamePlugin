--[[
npc/RoutineTravel.lua -- the routine executor for GOING SOMEWHERE FAR.

A FACADE, NOT A REWRITE, and that is deliberate -- it is the same call npc/Arrive made one layer
down, for the same reason, and its header says it better than this one could: those machines
"earned their shape from a bug that shipped", and merging them would put that coverage at risk to
solve a problem that is about the SEAM. Travel was four machines with no shared door:

    to V, materialised     npc/Arrive  (a native trip from the street, ArriveIndoors from the lift)
    to V, virtual          NCN.TravelSendTo, through npc/Travel
    to a place, virtual    npc/Commute decides, npc/Travel dispatches
    away from V            -- nothing

...and which one a caller talked to depended on facts the caller should not have to know: is there a
body, is V the destination, how far is it. This dispatches; the four keep their tests.

DIRECTION IS NOT A PARAMETER. "To V" and "from V" are the same verb with different destinations --
`to: V` is an arrival, `to: home` is a departure, and no flag is needed to tell them apart. What it
DOES branch on is whether V is the destination, because only that case has a last-few-metres approach
and a double-spawn guard behind it.

EMBODIMENT IS DECIDED, NOT AUTHORED. A template may not demand a body: whether one exists is a fact
about the world, not a choice. npc/Travel refuses a virtual journey for somebody who still has one,
because the dot would walk to the diner while the body stayed standing.

WHAT THIS DOES NOT DO: metro, and it says so out loud rather than walking them instead. The POI kinds
exist (`NCART Station`) and the travel does not.
]]

local RoutineTravel = {}

local D = {}

--- Wire the movers. init.lua calls this once, before RegisterExecutor.
---
--- deps:
---   travelTo(npcId, goal, drive, arriveInS) -> boolean sent, string|nil why   (npc/Travel.To)
---   fire(npcId, routineId, goal)            -> boolean, string               (Routines.Fire)
---   endRoutine(npcId, reason)               -> boolean                       (NCN.RoutineEnd)
---   arrivedWhy                              string                           (Travel.ARRIVED)
function RoutineTravel.Init(deps) D = deps or {} end

local OWNED = { travel = true }

-- WHAT HAPPENS AT THE FAR END. npcId -> {routine, label}, remembered when a trip starts.
--
-- REMEMBERED HERE BECAUSE THE CURSOR WILL BE GONE. `travel` is one step; it reports, the unit ends,
-- and the journey then runs for minutes of game time with nothing holding the goal. Reading it off
-- the cursor on arrival would find nothing, every time. Plain data, no handles -- a journey outlives
-- more than a frame, which is exactly the table hazard 5 is about.
local pendingArrival = {}

-- COMPRESS EVERY TRIP THIS EXECUTOR STARTS, in game seconds. nil is the real ETA and is the default,
-- so this is test scaffolding with an off switch rather than a behaviour: nothing in a shipped path
-- sets it. The Where panel has had the same lever for summons (`arriveInS`) since it shipped;
-- this is the routine-side half, because a routine trip goes through Travel.To and never through it.
local _arriveInS = nil

--- Compress every subsequent routine trip to `seconds` of game time. nil restores the real ETA.
function RoutineTravel.SetArriveInS(seconds)
    local n = tonumber(seconds)
    -- A zero or a negative is not a fast trip, it is an instant one -- and Locator clamps to 1.0
    -- anyway, so accepting it here would report a number the journey never used.
    --
    -- THE UPPER BOUND IS NOT COSMETIC. `tonumber('1e999')` is inf on both runtimes, and an infinite
    -- eta serialises to JSON `null`, which the native reads with j.value("eta", 0.0) OUTSIDE its try
    -- block -- an uncaught type_error in an RTTI call, from a typo in a debug text box. `n == n`
    -- rejects nan, which compares false against every bound including its own.
    if not (n and n == n and n > 0 and n < 86400) then _arriveInS = nil; return nil end
    _arriveInS = n
    return _arriveInS
end

--- What the compressor is set to. nil = off, the real ETA.
function RoutineTravel.ArriveInS() return _arriveInS end

function RoutineTravel.Owns(intent) return OWNED[tostring(intent or '')] == true end

--- HOW they go. Rides on the GOAL, because the goal is already the per-firing payload -- "where" and
--- "how" are one decision, and a second channel for the second half is one more thing to forget.
local function modeOf(goal)
    local m = tostring((type(goal) == 'table' and goal.mode) or 'foot'):lower()
    if m == 'car' or m == 'drive' then return 'car' end
    if m == 'metro' then return 'metro' end
    return 'foot'
end

--- The executor. `ev` is the driver's `do` event: npcId, step, intent, hold.
function RoutineTravel.Run(_, npcId, ev)
    if tostring(ev and ev.intent or '') ~= 'travel' then
        return false, 'RoutineTravel does not perform ' .. tostring(ev and ev.intent)
    end
    if not D.goalOf then return false, 'no goal reader wired' end

    local okG, goal = pcall(D.goalOf, npcId)
    if not okG then return false, 'could not read their goal: ' .. tostring(goal) end
    -- NO DESTINATION IS A REFUSAL HERE, unlike `leave`. `travel` is the verb whose entire content is
    -- the destination; firing it without one is a caller mistake, not a quiet ending.
    if type(goal) ~= 'table' or goal.x == nil then
        return false, 'no destination on this firing -- travel needs a goal'
    end

    local mode  = modeOf(goal)
    local label = tostring(goal.label or 'their destination')

    -- NOT BUILT, AND SAID SO. Falling back to walking would turn "the metro is not wired" into "they
    -- walked across the city", which reads as working. Same rule `just_go` follows in leave.json.
    if mode == 'metro' then
        return false, ('no metro travel is built -- %s cannot be reached that way yet'):format(label)
    end

    -- ---- TO V. The one case with a last-few-metres approach and a double-spawn guard behind it.
    if tostring(goal.key) == 'V' then
        if not D.arrive then return false, 'no arrival module wired' end
        -- THE COMPRESSOR ONLY REACHES THE WALK-IN. Arrive.OnFoot takes `seconds`; ByCar and Indoors
        -- drive their own multi-stage machines (road stages, a lift) with no such lever. Said out
        -- loud rather than dropped, because the panel has already printed that it was applied --
        -- and "it compressed and they still took four minutes" is unfindable from the couch.
        if _arriveInS and mode == 'car' then
            print(('[NCN][travel] %s: the %.0fs compressor does not apply to a drive-in -- full ETA')
                  :format(npcId, _arriveInS))
        end
        if mode == 'car' then
            local okA, started = pcall(D.arrive.byCar, npcId)
            if not okA then return false, 'the drive-in failed to start: ' .. tostring(started) end
            if not started then return false, 'the drive-in refused' end
            return true, 'driving in to V'
        end
        -- INDOORS IS A THIRD MODE, not a branch inside the walk: Arrive's own header explains that
        -- "where do they start" is the entire body of the on-foot ladder, so indoors is its own
        -- machine. Unknown reads as outdoors, which is the ordinary case and the safe one -- a
        -- walk-in that should have come via the lift merely looks long.
        local indoors = false
        if D.playerIndoors then
            local okI, v = pcall(D.playerIndoors)
            indoors = okI and v == true
        end
        if indoors then
            if _arriveInS then
                print(('[NCN][travel] %s: the %.0fs compressor does not apply to a lift arrival -- full ETA')
                      :format(npcId, _arriveInS))
            end
            local okA, started = pcall(D.arrive.indoors, npcId)
            if not okA then return false, 'the indoor arrival failed to start: ' .. tostring(started) end
            if not started then return false, 'the indoor arrival refused' end
            return true, 'coming in from the lift to V'
        end
        -- THE ONE ARRIVAL THAT TAKES IT. Arrive.OnFoot(key, seconds) -> NCN.TravelSendTo's `arriveInS`.
        local okA, started = pcall(D.arrive.onFoot, npcId, _arriveInS)
        if not okA then return false, 'the walk-in failed to start: ' .. tostring(started) end
        if not started then return false, 'the walk-in refused' end
        return true, 'walking in to V'
    end

    -- ---- TO A PLACE. Virtual, and npc/Travel owns both the refusal and the logging -- going round
    -- it to NCN.TravelSendTo would be a second door onto the same rule.
    --
    -- AN EMBODIED REFUSAL IS A REAL ANSWER, not a failure to paper over: moving a body across the
    -- city is the embodied executor (npc-routines.md §5) and it is not built. Reported with its
    -- reason so "they did not go" says which of the two it was.
    if not D.travelTo then return false, 'no travel module wired' end
    local okT, sent, why = pcall(D.travelTo, npcId, goal, mode == 'car', _arriveInS)
    if not okT then return false, 'the trip failed to start: ' .. tostring(sent) end
    if not sent then
        return false, ('no trip to %s: %s'):format(label, tostring(why or 'refused'))
    end

    -- WHAT TO DO ON ARRIVAL, if the firing asked for anything. Recorded only once the trip really
    -- started: remembering it for a journey that was refused would fire a routine for somebody who
    -- never left.
    if type(goal.arrive) == 'string' and goal.arrive ~= '' then
        -- THE GOAL RIDES ALONG. `arrival` has to materialise them SOMEWHERE, and by the time
        -- it fires this cursor is long gone -- the trip outlived the unit that started it.
        pendingArrival[npcId] = { routine = goal.arrive, label = label, goal = goal }
    else
        -- A NEW TRIP CLEARS AN OLD PROMISE. Without this, a second journey with no `arrive` would
        -- still fire the first one's routine when it landed, somewhere else entirely.
        pendingArrival[npcId] = nil
    end
    return true, ('on their way to %s%s'):format(label, mode == 'car' and ', driving' or '')
end

--- A JOURNEY ENDED. Fires what the firing asked for, and only on a real arrival.
---
--- `why` DECIDES, and it has to: every other ending is an abandonment -- stopped, no position,
--- materialised near V -- and firing the destination's routine for a trip that was cancelled would
--- start somebody's evening at the bar because they were interrupted on the way to it.
---@param key string
---@param why string|nil
function RoutineTravel.OnJourneyEnd(key, why)
    local p = pendingArrival[key]
    if not p then return false end
    -- CLEARED ON EVERY ENDING, not only the successful one: a cancelled trip's promise is spent
    -- too, and leaving it would fire on whatever journey happened next.
    pendingArrival[key] = nil

    if tostring(why) ~= tostring(D.arrivedWhy or 'arrived at destination') then
        print(('[NCN][travel] %s did not reach %s (%s) -- not starting %s')
              :format(key, tostring(p.label), tostring(why), tostring(p.routine)))
        return false
    end
    -- NAME WHERE THEY LANDED, while something still knows: the journey carries coordinates, not
    -- WHICH place, and the cursor holding the goal is about to end. Without this the locator answers
    -- "what is nearest", which on their own doorstep is a metro station 124m off. Home and work
    -- only -- a `poi:bar` is a bar, not a place they have a relationship with.
    local gk = tostring((type(p.goal) == 'table' and p.goal.key) or '')
    if D.notePlace and (gk == 'home' or gk == 'work') then
        -- THREE VALUES: pcall's own status, THEN the (ok, why) the call returns. Bind two and a
        -- returned `false` reads as success, so every refusal is invisible.
        local okP, stored, pWhy = pcall(D.notePlace, key, gk)
        if not okP then
            print(('[NCN][travel] %s: could not record that they are at their %s: %s')
                  :format(key, gk, tostring(stored)))
        elseif not stored then
            print(('[NCN][travel] %s: not recorded as being at their %s -- %s')
                  :format(key, gk, tostring(pWhy or 'no reason given')))
        end
    end

    if not D.fire then return false end

    -- THE TRIP IS OVER, SO THE UNIT WAITING ON IT IS OVER. `set_off` holds 60s as a BACKSTOP for a
    -- journey nobody reports, not as a duration -- but nothing ended the cursor when the journey
    -- really ended, so `travel` stayed live for the rest of that hold and the driver's second-fire
    -- gate refused `arrival` every single time: "they are already running 'travel'".
    --
    -- ENDED HERE RATHER THAN CHAINED WITH `then`, which would be the obvious fix and is wrong: a
    -- chain fires on any natural ending, and a CANCELLED trip ends naturally too. That would start
    -- somebody's evening at the bar because they were interrupted on the way to it. This line is
    -- past the ARRIVED check above, so only a real arrival reaches it.
    if D.endRoutine then
        local okE, ended = pcall(D.endRoutine, key, 'arrived -- the journey this unit was waiting on is over')
        if not okE then
            print(('[NCN][travel] %s: could not end the travel unit: %s'):format(key, tostring(ended)))
        end
    end

    -- THREE RETURNS, NOT TWO. Routines.Fire answers (started, why); binding only `ok, started` put
    -- the BOOLEAN where the reason belonged and dropped the refusal string on the floor -- so a
    -- guard refusing printed "-> arrival refused" with nothing saying which guard. Harmless while
    -- nothing set goal.arrive; now every place arrival runs this line.
    local ok, started, why = pcall(D.fire, key, p.routine, p.goal)
    if not ok then
        print(('[NCN][travel] %s arrived but %s could not be started: %s')
              :format(key, tostring(p.routine), tostring(started)))
        return false
    end
    print(('[NCN][travel] %s arrived at %s -> %s %s'):format(
          key, tostring(p.label), tostring(p.routine),
          started and 'started' or ('refused: ' .. tostring(why or 'no reason given'))))
    return started and true or false
end

--- Forget a promise -- the world went away under it.
function RoutineTravel.ForgetArrivals() pendingArrival = {} end

return RoutineTravel
