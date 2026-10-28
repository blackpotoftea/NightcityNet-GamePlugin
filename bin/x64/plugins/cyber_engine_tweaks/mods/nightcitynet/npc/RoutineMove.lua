--[[
npc/RoutineMove.lua -- the routine executor for LEAVING AND ARRIVING: stop following, go virtual, come back.

THE WALKING STEPS ARE NATIVE. `leave_home`, `to_exit` and `walk_away` are picked, walked and settled in
C++ from the routine tick and never reach Lua (rtti/Natives_RoutineWalk.cpp, routine-tick-native.md §11).
What stays here needs Lua's modules: Party, Embodiment, and lifting a routine's hold.

`RegisterExecutor(name, owns, run)` exists so which subsystem performs a step is a property of the
ACTION, not of the routine (npc-routines.md §3a).
]]

local RoutineMove = {}

-- Injected: this file is reached from init.lua's executor registration, which runs before most
-- modules are wired.
local D = {}

--- Wire the movers. init.lua calls this once, before RegisterExecutor.
function RoutineMove.Init(deps) D = deps or {} end

-- The verbs this executor claims. A set, not a list, because `owns` is asked once per dispatch and
-- the anim executor is the fallback for everything else.
local OWNED = {
    leave_party = true,  -- stop following V. FIRST step of leaving, never the last
    go_virtual  = true,  -- release the body; they carry on as a fix on the map
    materialise = true,  -- and back again, at the far end of a journey
}

function RoutineMove.Owns(intent) return OWNED[tostring(intent or '')] == true end

-- HOW OFTEN TO ASK THE WORLD AGAIN before dropping a body on the goal. 4 x 2s = 8s, and both numbers
-- are bounded by what they cost: a dot standing still for 8s is unseen, and a body appearing on V is
-- the outcome this is trying to avoid, so it is worth waiting for. Measured 2026-08-23: the same lift
-- answered "32 waypoints" and "not connected" minutes apart, so the flap is on that scale.
local ROUTE_TRIES, ROUTE_GAP_S = 4, 2.0

-- WHICH WORLD A PENDING RUNG BELONGS TO. Bumped at a session boundary so every ladder armed in the
-- world we are leaving goes quiet -- see retryArrival for why a Cron closure needs one.
local _epoch = 0

--- Orphan every pending walk-in retry. Wired into the teardown beside the other resets.
function RoutineMove.ResetRetries()
    _epoch = _epoch + 1
    return _epoch
end

--- Try the walk-in again, then again, and materialise only when the world keeps saying no.
---
--- SAYS WHICH RUNG IT IS ON, every time. A silent retry is indistinguishable from a hang, and the
--- give-up line has to name how long it waited or "placing them at the goal" reads as the first
--- answer rather than the last.
---
--- NOTHING IS HELD ACROSS THE WAIT but the npcId and the goal table -- no body, no handle (hazard 5).
--- `after` is Cron.After, and init.lua pumps Cron through a transition whatever the session gate
--- says, so a ladder armed before a fast travel would fire against a map we have left. The epoch is the
--- same guard identity/Bodies carries on every ref.
local function retryArrival(npcId, goal, attempt, lastWhy)
    local bornIn = _epoch
    local label = tostring(goal.label or 'their destination')
    print(('[NCN][routine] %s: no walk-in to %s (%s) -- attempt %d of %d, asking again in %.0fs')
          :format(npcId, label,
                  lastWhy and tostring(lastWhy) or 'see the [NCN][arrive] or [NCN][indoors] line above',
                  attempt, ROUTE_TRIES, ROUTE_GAP_S))

    D.after(ROUTE_GAP_S, function()
        -- A LADDER FROM A WORLD WE HAVE LEFT CAN ONLY DO HARM. Silent: a session boundary is not a
        -- failure of this step, and saying so once per pending rung would bury the load.
        if bornIn ~= _epoch then return end
        local okA, started, why = pcall(D.arriveAt, npcId, goal)
        if okA and started then
            print(('[NCN][routine] %s: a route to %s appeared on attempt %d -- walking in after all')
                  :format(npcId, label, attempt + 1))
            return
        end
        if attempt < ROUTE_TRIES then
            -- NOT `okA and why or ...`: a refusal carries no reason of its own, so `why` is nil on the
            -- ordinary path. `a and b or c` cannot carry nil.
            local reason
            if not okA then reason = 'the arrival threw: ' .. tostring(why)
            else reason = why end
            return retryArrival(npcId, goal, attempt + 1, reason)
        end
        -- THE LAST RUNG. A body at the goal is still better than a dot nobody can talk to -- but now
        -- the log says it was the last answer, not the first.
        print(('[NCN][routine] %s: still no walk-in to %s after %d attempts over %.0fs -- placing '
               .. 'them at the goal instead')
              :format(npcId, label, ROUTE_TRIES, ROUTE_TRIES * ROUTE_GAP_S))
        if not D.materialise then
            print(('[NCN][routine] %s: ...except no spawner is wired, so they stay a dot'):format(npcId))
            return
        end
        -- THREE VALUES: pcall's ok, then BOTH of materialise's returns.
        local okM, started2, mWhy = pcall(D.materialise, npcId, goal, nil)
        if not okM or not started2 then
            print(('[NCN][routine] %s: and the fallback spawn failed too: %s')
                  :format(npcId, tostring(okM and mWhy or started2)))
        end
    end)

    return true, ('waiting for a route to %s'):format(label)
end

--- The unit ended (`ev` = its `ended` event): any hold it justified goes with it. Its walks are the
--- native tick's to drop. `ev.world` = the session is going, so touch nothing.
function RoutineMove.Forget(npcId, ev)
    if type(ev) == 'table' and ev.world then return end

    -- THE HOLD DIES WITH THE ROUTINE THAT JUSTIFIED IT. A hold is written indefinitely -- nothing
    -- times it out -- so with no clearer it outlives its own reason and pins somebody to the spot for
    -- ever, in every save.
    if type(npcId) ~= 'string' or npcId == '' then return end
    local NCN = require('NCNNatives')
    local fix = NCN.LocatorLocate(npcId, NCN.GameSeconds())
    -- A WAIT IS NOT THE ROUTINE'S to lift: V told them to stay, and their deadline ends it (world::kWaitingForV).
    if type(fix) == 'table' and fix.src == 'held' and fix.heldWhy ~= 'waiting for V' then
        NCN.LocatorForget(npcId)
        print(('[NCN][routine] %s: %s ended -- nothing holds them there now')
              :format(tostring(npcId), tostring(fix.heldWhy or 'the routine')))
    end
end

--- The executor. `ev` is the driver's `do` event: npcId, step, intent, hold.
function RoutineMove.Run(_, npcId, ev)
    local intent = tostring(ev and ev.intent or '')

    -- FIRST, AND IT HAS TO BE FIRST. The follow upkeep owns a party member's commands and the
    -- routine cannot out-walk it: only leaving the party stops them being pulled back.
    --
    -- Not in the party is a SUCCESS, not a refusal: leaving is what we wanted and it is already true.
    if intent == 'leave_party' then
        if not D.Party or not D.Party.Leave then return false, 'no party module wired' end
        local ok, was = pcall(D.Party.Is, npcId)
        if ok and was ~= true then return true, 'not following anyone' end
        local okL, left = pcall(D.Party.Leave, npcId, 'they are leaving')
        if not okL then return false, 'could not leave the party: ' .. tostring(left) end
        -- AND NOT REBUILT AFTER A LOAD: they went off on their own day (kept-with-v.md §3). The body
        -- walking away is not ours to delete, so this stops the carrying and nothing else.
        if D.stopCarrying then
            local okC, errC = pcall(D.stopCarrying, npcId, 'a routine took them away')
            if not okC then print('[NCN][routine] ' .. npcId .. ': stop carrying threw -- ' .. tostring(errC)) end
        end
        return true, 'stopped following V'
    end

    -- THE POINT OF THE WHOLE ROUTINE: at the exit the body goes and the person does not. They keep
    -- existing as a fix on the map, which is what "left" means for someone we may meet again.
    --
    -- ONE CALL, AND IT DOES NOT ASK WHAT STATE THEY ARE IN. npc/Embodiment owns "is there a body"
    -- and the deferred-delete wait behind it. RELEASE ONLY -- the journey is `travel`'s step.
    if intent == 'go_virtual' then
        if not D.goVirtual then return false, 'no embodiment module wired' end
        -- AND TAKING THE BODY AWAY WITHDRAWS THE REQUEST, or the sweep hands it straight back on the
        -- next pass -- which is the release-then-respawn loop this whole gate exists to stop.
        pcall(function() require('npc/Embodiment').Unwant(npcId) end)

        -- NEVER TAKE A BODY AWAY FOR A TRIP THAT CANNOT HAPPEN. This verb's only user is travel's
        -- `shed_body`, and `set_off` refuses without a destination -- so a goal-less firing leaves an
        -- invisible person next to V with no journey and no way back.
        if D.goalOf then
            local okG, goal = pcall(D.goalOf, npcId)
            -- A READ THAT THREW IS NOT A READ THAT SAID YES.
            if not okG then
                return false, 'could not read where they were going: ' .. tostring(goal)
            end
            if type(goal) ~= 'table' or goal.x == nil then
                return false, 'nowhere to go -- not taking their body away for a trip that cannot start'
            end
        end

        local started, why = D.goVirtual(npcId, nil)
        if not started then return false, tostring(why or 'could not release the body') end
        -- `why` distinguishes "there was nothing to release" from "it is going now", and both are
        -- successes -- a caller asking for virtual got virtual.
        return true, tostring(why)
    end

    -- THE OTHER HALF OF THE PAIR. A journey ends with a dot sitting on its destination; this is what
    -- turns it back into somebody. WHERE FROM THE GOAL, not from V: `arrival` is fired by the
    -- journey-end hook with the goal that was travelled to.
    if intent == 'materialise' then
        if not D.materialise then return false, 'no embodiment module wired' end
        -- A ROUTINE BRINGING SOMEBODY IS A REASON FOR THEM TO EXIST. Said before the spawn, because
        -- the standing sweep is what finishes the job if this attempt is refused for being early.
        pcall(function() require('npc/Embodiment').Want(npcId, 'arriving') end)
        if not D.goalOf then return false, 'no goal reader wired' end

        local okG, goal = pcall(D.goalOf, npcId)
        if not okG then return false, 'could not read where they were going: ' .. tostring(goal) end
        if type(goal) ~= 'table' or goal.x == nil then
            -- NOT A GUESS. Putting a body down at an unknown place is worse than leaving a dot.
            return false, 'no destination on this firing -- nowhere to put them'
        end

        -- FILE THAT THEY WENT INSIDE, BEFORE ANYTHING ELSE. `home` and `work` resolve from an address,
        -- and the goal lives on a CURSOR that ends five seconds from now -- without this the sweep
        -- concluded outdoors and put them on the pavement outside their own building.
        local gk = tostring(goal.key or '')
        if D.noteWhere and (gk == 'home' or gk == 'work') then
            local okN, nWhy = pcall(D.noteWhere, npcId, { indoors = true, indoorsKnown = true })
            if not okN then
                print(('[NCN][routine] %s: could not record that they went inside: %s')
                      :format(npcId, tostring(nWhy)))
            end
        end

        -- ASKING IS NOT DECIDING. Whether a body may exist is the standing proximity rule's answer
        -- (npc-virtual-entity.md 5a), and this step must not overrule it.
        if D.mayEmbody then
            local okR, action, rWhy = pcall(D.mayEmbody, npcId, goal)
            if okR and action ~= 'materialise' then
                -- SAY WHICH, because "not materialise" is two different outcomes. A success either
                -- way: the unit's job is to arrive, and it arrived.
                local w = tostring(rWhy or '')
                local hasBody = w:find('already has a body', 1, true)
                             or w:find('world owns', 1, true)

                -- HAVING A BODY IS NOT BEING THERE. Spawning is refused here; WALKING still has to happen.
                if hasBody and D.walkTo then
                    local okW = pcall(D.walkTo, npcId, goal)
                    if okW then
                        return true, ('walking to %s'):format(tostring(goal.label or 'their destination'))
                    end
                end

                return true, ('arrived at %s -- %s'):format(
                       tostring(goal.label or 'their destination'),
                       hasBody and w or ('staying a dot: ' .. w))
            end
        end

        -- ARRIVE, DO NOT APPEAR. A body dropped on the destination is a pop-in; the placement ladder
        -- puts them somewhere real in the streamed sector and walks them the last stretch.
        if D.arriveAt then
            local okA, started, why = pcall(D.arriveAt, npcId, goal)
            if not okA then return false, 'the arrival failed to start: ' .. tostring(started) end
            if started then
                return true, ('arriving at %s'):format(tostring(goal.label or 'their destination'))
            end
            -- ASK AGAIN BEFORE GIVING UP, because "no route" is not a standing fact about the world:
            -- the connectivity FLAPS (measured 2026-08-23). The fallback is the last rung, not the first.
            if D.after and ROUTE_TRIES > 0 then
                return retryArrival(npcId, goal, 1, why)
            end
            print(('[NCN][routine] %s: no walk-in to %s (%s) -- placing them at the goal instead')
                  :format(npcId, tostring(goal.label or 'it'),
                          why and tostring(why) or 'see the [NCN][arrive] or [NCN][indoors] line above'))
        end

        local started, why = D.materialise(npcId, goal, nil)
        if not started then return false, tostring(why or 'could not give them a body') end
        -- "already has a body" and "materialising" are both successes.
        return true, ('%s at %s'):format(tostring(why), tostring(goal.label or 'their destination'))
    end

    return false, 'RoutineMove does not perform ' .. intent
end

return RoutineMove
