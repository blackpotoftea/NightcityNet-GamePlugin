--[[
npc/Commute.lua — "it is nearly time for them to go". Design: docs/design/npc-commute.md.

THE ONE MISSING VERB. A schedule says camp at 09:00 and the Afterlife at 21:00; without this they are
suddenly at the Afterlife when the hour ticks. Everything after departure already ships -- NCN_RoutePath
plans it, StartTravel stores it, Locate interpolates it, the DLL's travel tick notices arrival, Arrive.*
materialises. All that was missing is somebody deciding to leave.

DECIDE IS PURE, AND THAT IS THE WHOLE SHAPE. It takes numbers and returns intents: no natives, no
clock of its own, no engine. Every rule below is arithmetic, so all of it is testable by running a
script -- which is not true of anything inside a tick, where the decision would be welded to five
other jobs and a dozen game calls. Same seam as NpcState (Prepare stages,
hooks touch the engine, Commit applies).

TWO HALVES, AND ONLY ONE OF THEM IS PURE. `Rows` is the fetch -- it crosses to the natives and joins
the car in -- and `Decide` is the arithmetic. The split is why the require sits INSIDE Rows rather
than at the top: importing this file must not drag NCNNatives in, or the claim above stops being true
for every importer, the headless test included.

THE WAKE IS ONE NUMBER. `nextDueAt` is the soonest departure across everybody, so the common tick is
a single comparison rather than a walk over the population -- the property NCN_LocatorAll does not
have (it runs a full Locate per key, every second, to discover that nobody is moving).

GAME SECONDS THROUGHOUT. A departure is a world fact and the clock runs fast: 5km scheduled as 8.1
game-minutes ran in ~77 real seconds. Real-time pacing would make a commute early or late by however
long the player slept.
]]

local Commute = {}

-- Rough pace for the ESTIMATE only. The real ETA is the router's own `seconds`, which beats
-- distance/speed because its cost is TIME -- it will route the long way round to use a fast road,
-- and dividing that route's length by a walking speed claims an arrival nowhere near right
-- (world/Travel.h PlanSend). This is used solely to decide WHEN to start asking.
local SPEED_WALK  = 1.6      -- m/s
local SPEED_DRIVE = 12.0     -- m/s, a city average with lights and turns, not a top speed

-- Leave at least a minute before, and never more than four hours: a lead longer than the gap
-- between slots would have somebody permanently in transit.
local LEAD_MIN = 60.0
local LEAD_MAX = 4 * 3600.0

-- ALREADY THERE IS NOT A COMMUTE. A slot change that does not move them is a change of what they
-- are doing, not where. 10m is inside the noise of any spot coordinate.
local SAME_PLACE_M = 10.0

local function dist(a, b)
    if type(a) ~= 'table' or type(b) ~= 'table' then return nil end
    local dx, dy = (b.x or 0) - (a.x or 0), (b.y or 0) - (a.y or 0)
    return math.sqrt(dx * dx + dy * dy)
end

--- How long before the hour they should set off, for a trip of `metres`.
--- Exposed so a test can pin the clamp rather than re-deriving it.
---@return number seconds
function Commute.Lead(metres, drive)
    local speed = drive and SPEED_DRIVE or SPEED_WALK
    local s = (tonumber(metres) or 0) / speed
    if s < LEAD_MIN then s = LEAD_MIN end
    if s > LEAD_MAX then s = LEAD_MAX end
    return s
end

--- WHY THIS ROW IS NOT LEAVING. Pure, and it mirrors Decide's skips one for one -- Decide may not
--- print (it is the tested pure core), and "0 departures" on its own cannot tell a lost position
--- from a day that sends somebody nowhere from a slot that is simply hours off. Those need
--- completely different fixes, and one restart should be enough to say which.
---
--- Shared by the wake and the panel so the two cannot drift into disagreeing about the same row.
---@return string reason  one line, already formatted for a log
function Commute.WhyNoDeparture(nowGameS, r)
    local now = tonumber(nowGameS) or 0
    if type(r) ~= 'table' then return 'not a row' end
    if r.travelling then return 'already on the road -- Decide will not re-plan them' end

    local nx = r.next
    if type(nx) ~= 'table' or type(nx.inSeconds) ~= 'number' then
        return 'NO NEXT SLOT -- one slot means they stay put (ordinary for most of the bake)'
    end

    local hereTxt = type(r.here) == 'table'
                    and ('%.0f,%.0f'):format(r.here.x or 0, r.here.y or 0) or 'UNKNOWN'
    local nextTxt = ('%.0f,%.0f'):format(nx.x or 0, nx.y or 0)

    local d = dist(r.here, nx)
    if d == nil then
        return ('here=%s next=%s -- NO POSITION, Decide drops them (a locator gap, not a schedule one)')
               :format(hereTxt, nextTxt)
    end
    if d <= SAME_PLACE_M then
        return ('here=%s next=%s %.0fm -- SAME PLACE (<=%.0fm), there is no commute to make')
               :format(hereTxt, nextTxt, d, SAME_PLACE_M)
    end

    local lead     = Commute.Lead(d, r.drive)
    local departAt = now + nx.inSeconds - lead
    return ('here=%s next=%s %.0fm -- leaves in %dm (slot %02d:00, %s, lead %dm). Waiting, not stuck.')
           :format(hereTxt, nextTxt, d, math.floor((departAt - now) / 60),
                   tonumber(nx.hour) or -1, r.drive and 'drives' or 'walks',
                   math.floor(lead / 60))
end

--- The decision. PURE -- hand it rows, get intents.
---
--- row = {
---   key        = 'panam',                       -- the locator key
---   travelling = false,                         -- is a journey already in flight
---   drive      = true,                          -- NCN_NpcHasCar; affects the ESTIMATE only
---   here       = { x=, y=, z= },                -- where they are now
---   next       = { x=, y=, z=, hour=, inSeconds= },  -- NCN_LocatorNextSlot; nil = none
--- }
---
---@param nowGameS number  absolute game seconds
---@param rows table
---@return table { departures = { {key, to, drive, metres, lead} ... }, nextDueAt = number|nil }
function Commute.Decide(nowGameS, rows)
    local now = tonumber(nowGameS) or 0
    local out = { departures = {}, nextDueAt = nil }
    if type(rows) ~= 'table' then return out end

    for _, r in ipairs(rows) do
        repeat
            if type(r) ~= 'table' or type(r.key) ~= 'string' or r.key == '' then break end

            -- A JOURNEY IN FLIGHT IS AUTHORITATIVE. Re-planning restarts the trip and re-rolls the
            -- ETA, and in play the result is indistinguishable from a journey working -- which is
            -- exactly why this rule is the one worth a mutation test.
            if r.travelling then break end

            -- NO NEXT SLOT IS THE ORDINARY ANSWER, not a failure: one slot means they stay there,
            -- and that is every character in the shipped bake except Kerry. Never log it.
            local nx = r.next
            if type(nx) ~= 'table' or type(nx.inSeconds) ~= 'number' then break end

            local d = dist(r.here, nx)
            if d == nil then break end
            if d <= SAME_PLACE_M then break end

            local lead = Commute.Lead(d, r.drive)
            -- Leave so they ARRIVE at the hour, rather than setting off at it.
            local departAt = now + nx.inSeconds - lead

            if departAt <= now then
                out.departures[#out.departures + 1] = {
                    key    = r.key,
                    to     = { x = nx.x, y = nx.y, z = nx.z },
                    drive  = r.drive and true or false,
                    metres = d,
                    lead   = lead,
                    hour   = nx.hour,
                }
            elseif out.nextDueAt == nil or departAt < out.nextDueAt then
                out.nextDueAt = departAt
            end
        until true
    end

    return out
end

--- The rows for `Decide`, fetched and JOINED. One native crossing for the population, one per
--- surviving row for the car.
---
--- THE ROW SOURCE IS A FILTER, NOT A ROSTER. NCN_LocatorCommuters answers "who has more than one
--- place to be", which is a fact about the data. The version of this that loops over the NPCs V has
--- kept is smaller, and it silently excludes Kerry -- who has a real authored day and would simply
--- never move, with no error and nothing to notice. docs/design/npc-commute.md 2.2b.
---
--- `drive` IS THE JOIN, AND THE PART THAT CAN FAIL QUIETLY. The locator knows schedules and nothing
--- about cars; PersonaForge knows cars and nothing about schedules. Forget to stitch them and Decide
--- reads nil, falls back to walking pace, and computes a driver's lead at 1.6 m/s instead of 12 --
--- so they set off hours early and arrive on time, which in play looks like the feature working.
--- REQUIRED LAZILY, NOT AT THE TOP. This file's header promises Decide touches nothing, and a
--- top-level require('NCNNatives') would make that false for every importer -- including the headless
--- test, whose whole point is that the decision runs without the game.
---@param nowGameS number
---@param natives table|nil  injected for tests; NCNNatives when absent
---@param hasCar fun(key:string):boolean|nil  injected for tests; natives.NpcHasCar when absent
---@return table rows
function Commute.Rows(nowGameS, natives, hasCar)
    local NCN = natives
    if NCN == nil then
        local ok, m = pcall(require, 'NCNNatives')
        NCN = ok and m or nil
    end

    local raw = (NCN and NCN.LocatorCommuters) and NCN.LocatorCommuters(nowGameS) or {}
    if type(raw) ~= 'table' then return {} end

    local ask = hasCar or (NCN and NCN.NpcHasCar)
    local rows = {}
    for _, r in ipairs(raw) do
        if type(r) == 'table' and type(r.key) == 'string' and r.key ~= '' then
            -- A REFUSAL IS NOT A CAR. HasCar is a hash over the id, so it cannot fail -- but the
            -- native can be absent on an old DLL, and `false` is the honest answer there: walking is
            -- the slower estimate, so it departs EARLIER rather than late.
            local drive = false
            if ask then
                local ok, v = pcall(ask, r.key)
                drive = (ok and v) and true or false
            end
            rows[#rows + 1] = {
                key        = r.key,
                travelling = r.travelling and true or false,
                drive      = drive,
                here       = r.here,
                next       = r.next,
            }
        end
    end
    return rows
end

-- ---------------------------------------------------------------------------------------------
-- THE WAKE.

-- Injected once, so Tick takes no arguments and the whole thing is drivable from a test.
local _deps = {}

-- Last row count the wake reported, so the count is logged on a CHANGE rather than every tick.
-- -1, not 0: a first look that genuinely finds nobody must still say so once.
local _lastRowCount = -1

-- WHEN THERE IS NOBODY TO SEND, ASK AGAIN IN A WHILE RATHER THAN NEVER OR CONSTANTLY. `Decide`
-- returns no deadline when nothing is pending, and treating that as "check every tick" throws away
-- the one property the wake exists for. A promotion can add a commuter at any moment, so the answer
-- also cannot be "never". 15 game-minutes is far below the gap between any two slots.
local IDLE_RECHECK = 15 * 60.0

--- `dt` GATES HOW OFTEN WE LOOK AT THE CLOCK. It does NOT measure the wait -- that is still entirely
--- game time, which is the whole point. The distinction matters because reading the clock is not
--- free: NCN.GameSeconds is a native call into the time system, and onUpdate's `step` is not
--- throttled, so an ungated Tick spends ~60 engine calls a second to re-answer a question whose
--- answer changes every few game-MINUTES.
---
--- COSTS NOTHING IN CORRECTNESS. A sleep or a wait is noticed up to one real second late, which at
--- the world clock's rate is not a unit anybody can perceive, and the deadline comparison is
--- unchanged: still `now >= dueAt` in GAME seconds, so a skip of any size is caught whole.
local LOOK_PERIOD = 1.0
local _lookClock  = 0.0

--- @param deps table { gameTime = fun():number, natives = table|nil, hasCar = fun|nil, travel = table|nil }
function Commute.Init(deps)
    _deps = type(deps) == 'table' and deps or {}
    _deps.dueAt = nil
    -- LOOK ON THE NEXT TICK, not one second into the new session. A fresh Init means the world
    -- changed; carrying the previous session's accumulation would be arbitrary either way.
    _lookClock = LOOK_PERIOD
end

--- FORGET THE DEADLINE. Three callers, and the second and third are the ones that get missed:
---   * a session load -- the stored deadline belongs to another playthrough's clock, and a save made
---     before it fires would otherwise put the whole cast on the road at once;
---   * an ARRIVAL -- a traveller contributes no departure, so the wake was computed as if they were
---     still in flight. Land at 00:10 with the wake at 06:00 and their 03:00 departure is slept through;
---   * a CANCEL -- same reasoning, which is why Travel.SetOnCancel points here.
function Commute.ClearDue() _deps.dueAt = nil end

--- The deadline, for a debug readout. nil = nothing pending.
function Commute.DueAt() return _deps.dueAt end

--- ONE COMPARISON IN THE COMMON CASE. Everything expensive is behind it.
---
--- READS THE CLOCK, NEVER ACCUMULATES dt. `nextDueAt` is a GAME-time deadline and the game clock
--- runs several times faster than the wall and jumps outright when V sleeps or waits. A tick that
--- summed real dt would drift against it constantly and miss a skip entirely -- and a skip is
--- precisely when several departures come due at once.
---
--- A JUMP NEEDS NO SPECIAL CASE, which is worth stating because it looks like it should. After a
--- skip `now` is already past the deadline, so this fires on the next tick and `Decide` recomputes
--- against the new clock; and a journey that was in flight across the skip has its eta behind it, so
--- the DLL's travel step completes it at its destination. Both fall out of reading the clock rather than
--- counting.
function Commute.Tick(dt)
    _lookClock = _lookClock + (tonumber(dt) or 0)
    if _lookClock < LOOK_PERIOD then return end
    _lookClock = 0.0

    local clock = _deps.gameTime
    if type(clock) ~= 'function' then return end
    local ok, now = pcall(clock)
    now = (ok and tonumber(now)) or nil
    if not now then return end

    -- ZERO IS NOT A TIME, AND THIS MUST COME FIRST. NCN.GameSeconds falls back to 0 when
    -- the time system cannot answer -- during a load, mostly. Taken at face value it is midnight of
    -- day zero, which runs a full Decide against hour 0; and placed AFTER the guard below it would
    -- also throw away a perfectly good deadline on the way past, which is how this was written first.
    if now <= 0 then return end

    -- A CLOCK THAT WENT BACKWARDS is a load, not a wait -- left alone the deadline is unreachable.
    -- ANY backwards step counts: the deadline is only ever set from `now` and capped at
    -- IDLE_RECHECK, so it can never legitimately sit further ahead than that. The previous test
    -- (`now < dueAt - 86400`) could not fire at all, for the same reason.
    if _deps.dueAt and _deps.dueAt > now + IDLE_RECHECK then _deps.dueAt = nil end
    if _deps.dueAt and now < _deps.dueAt then return end

    local rows = Commute.Rows(now, _deps.natives, _deps.hasCar)
    local plan = Commute.Decide(now, rows)

    local travel = _deps.travel
    if travel == nil then
        local okT, m = pcall(require, 'npc/Travel')
        travel = okT and m or nil
    end

    -- WHAT THE WAKE DECIDED, WHEN IT DECIDED ANYTHING. Only on a wake that had rows to think about:
    -- an empty world ticks all day and must stay silent. Without it "rows exist, nobody left" and
    -- "it is simply not time yet" read identically -- and the first is a bug, the second is the
    -- feature working. Travel.To logs its own refusals, so this only has to cover the gap before it.
    -- THE CLOCK IT USED, because the panel reports a different row count from this same call and the
    -- only input that can differ is the time. The panel keeps its last good read when the clock
    -- cannot be asked (Schedule.lua's now()), so a stale one looks exactly like a live one; printing
    -- both makes them comparable rather than arguable.
    --
    -- AND WHY EACH ROW STAYED. The diagnosis lives HERE and not only in the panel, because the panel
    -- is the path that returns zero rows -- a reason printed there would never run in the case that
    -- needs it. Only on a wake that had rows: an empty world ticks all day and must stay silent.
    -- ON THE EDGE, NOT EVERY TICK. Printing only when rows EXIST was the first shape and it hid the
    -- case that matters: with nobody to move, "the wake found nobody" and "the wake never ran" are
    -- the same silence, and after a load that is exactly the question. Printing every tick instead
    -- fills the log at 0.4 Hz forever. So: say it when the count CHANGES, which is once per
    -- transition and is the only moment it carries news.
    local hh = math.floor((now % 86400) / 3600)
    local mm = math.floor((now % 3600) / 60)
    if #rows ~= _lastRowCount then
        _lastRowCount = #rows
        print(('[NCN][commute] wake at %02d:%02d: %d commuter row(s)%s'):format(
              hh, mm, #rows,
              #rows == 0 and ' -- nobody has a day with two different places' or ''))
    end

    if #rows > 0 then
        print(('[NCN][commute] wake at %02d:%02d: %d row(s), %d departure(s)'):format(
              hh, mm, #rows, #plan.departures))

        if #plan.departures == 0 then
            for _, r in ipairs(rows) do
                print(('[NCN][commute]   %s: %s'):format(
                      tostring(r.key), Commute.WhyNoDeparture(now, r)))
            end
        end
    end

    for _, d in ipairs(plan.departures) do
        if travel and travel.To then
            travel.To(d.key, d.to, { drive = d.drive, why = ('slot %s'):format(tostring(d.hour)) })
        end
    end

    -- A CAP, NOT AN ALTERNATIVE. Written as `nextDueAt or (now + IDLE_RECHECK)` the recheck only
    -- applied when nothing at all was pending -- so the moment ONE row had a deadline the wake
    -- committed to that time and could not notice anything that changed the plan in between. Three
    -- ways that loses a departure outright, all silent:
    --
    --   * THE DAY ROLLS OVER. A row whose `next` is where they already are contributes no deadline
    --     (SAME_PLACE_M). At midnight that slot becomes a real journey -- and nobody looks until
    --     whatever far-off time another row set.
    --   * A PROMOTION ADDS A COMMUTER. ApplySchedule can write a day at any moment; the new row's
    --     departure is inside somebody else's deadline and is simply not seen.
    --   * A DEPARTURE IS REFUSED. Travel.To declines an embodied NPC -- the ordinary case for
    --     somebody walking with V -- and that slot contributes nothing. V walks away five seconds
    --     later and we do not look again for hours.
    --
    -- npc-commute.md 2.1 names four things that can change the answer; only "a journey ends" and "a
    -- session loads" have edges. The cap covers the other two without inventing a signal for them.
    local due = plan.nextDueAt
    local cap = now + IDLE_RECHECK
    _deps.dueAt = (due and due < cap) and due or cap
end

return Commute
