--[[
npc/Arrive.lua -- BRINGING SOMEBODY TO V, OR TO A PLACE. ONE DOOR.

From the street an arrival is a TRIP in the DLL (v-bubble.md §4c M4): from wherever their record has them,
taking its time, the quickest way they can go -- on foot, by car (walk to it, drive, park, walk in), by
metro. V's bubble makes the body at their dot and the mover walks or drives it in, to a free spot beside V.
Where no road reaches (floor thirty), they come out of a lift (npc/ArriveIndoors) and that walk is a trip on
the mover too (Arrive.WalkIn).

This file owns WHICH arrival is running -- the one piece of state nothing else held -- and the one decision:
street or lift. ONE ARRIVAL AT A TIME: starting one cancels whatever was running.
]]

local Arrive = {}

local ArriveIndoors = require('npc/ArriveIndoors')

local function log(msg) print('[NCN][arrive] ' .. tostring(msg)) end

-- WHAT THEY SAY FROM THE DOORSTEP, and a PLACEHOLDER -- one constant, so replacing it is one edit.
-- It is deliberately plain: this is a notification that somebody is outside, not a line of dialogue,
-- and the LLM never sees it.
local AT_DOOR_TEXT = "I'm outside your door."


-- WHICH ARRIVAL IS RUNNING: 'walk' / 'drive' -- a trip in the DLL is bringing them; 'indoors' -- the lift machine.
local _mode, _who = nil, nil

-- [key] = fn: what the lift's walk asked to hear when it arrives. Session state: a load drops it (OnWorldGone).
local _onArrive = {}

--- The `why` our own cancel ends a journey with. Its `ended` event lands a drain later, after Cancel has
--- cleared everything itself -- and possibly after a new arrival for the same person has started.
Arrive.CANCELLED = 'arrival cancelled'

--- What is happening right now, in one read.
---@return table { mode = 'walk'|'drive'|'indoors'|nil, who = string|nil }
function Arrive.Status()
    return { mode = _mode, who = _who }
end

--- One line, for a panel or a log.
function Arrive.Describe()
    local s = Arrive.Status()
    -- The indoor machine names the stage it is stuck on (no lift, not streamed, no route).
    if ArriveIndoors.Busy() then return ('indoors -- %s'):format(ArriveIndoors.Describe()) end
    if s.mode then return ('%s is on their way'):format(s.who or 'somebody') end
    return 'no arrival in progress'
end

-- The session-scoped half of stopping: the lift machine. Shared by both exits below, which differ ONLY in what
-- they do to the locator journey.
local function stopMachines(why)
    return ArriveIndoors.Cancel(why) == true
end

--- Stop everything: the lift machine and the trip.
---@return boolean stopped  true if anything was running
function Arrive.Cancel(why)
    why = tostring(why or 'cancelled')
    local any = stopMachines(why)
    if _mode then any = true end
    -- The locator journey is the third thing that outlives a cancel, and forgetting it is how a dot
    -- keeps walking toward V for the rest of the session.
    if _who then
        if Arrive._endTravel then pcall(Arrive._endTravel, _who, Arrive.CANCELLED) end
        _onArrive[_who] = nil
    end
    _mode, _who = nil, nil
    if any then log('arrival cancelled: ' .. why) end
    return any
end

--- THE WORLD WENT AWAY -- a load, a new game, V despawning. NOT a cancel, and the difference is the
--- whole point of having two functions.
---
--- WHAT MUST STOP: the indoor machine and the lift's walk callbacks. Their state is Lua-side and holds
--- refs from a world that no longer exists, waiting on callbacks that can never fire.
---
--- WHAT MUST NOT: THE LOCATOR JOURNEY. A walk-in is not session state -- it lives in the native
--- locator's travel_ map, which CO-SAVES, and the DLL's travel tick drives itself entirely off that
--- rather than off anything here. So a journey survives a save/load and resumes on its
--- own, and the arrival fires afterwards with nothing having had to remember it. Ending it here --
--- which one blanket Cancel on deactivate did, briefly -- silently deletes the only arrival mode that
--- was designed to outlive the session.
---
--- `_mode`/`_who` are kept for a walk for the same reason: they are plain strings, they stay true
--- across the load, and clearing them would make Status() report "no arrival" while a dot is still
--- travelling toward V.
---@return boolean stopped
function Arrive.OnWorldGone(reason)
    reason = tostring(reason or 'the world went away')
    local any = stopMachines(reason)
    Arrive.ForgetWalks()   -- an onArrive closes over a body ref from the world that went
    if _mode == 'walk' or _mode == 'drive' then
        -- The journey continues; say so, because a silent survivor is as confusing as a silent loss.
        log(('%s: the walk-in for %s keeps travelling (it is co-saved and resumes on load)')
            :format(reason, tostring(_who)))
        return any
    end
    if _mode then any = true end
    _mode, _who = nil, nil
    if any then log('arrival dropped: ' .. reason) end
    return any
end

--- Bring `key` in ON FOOT, `seconds` the trip's length on the game clock (nil: its own pace). The locator does the
--- travelling; V's bubble makes the body and the mover walks it in.
---@return boolean started
function Arrive.OnFoot(key, seconds)
    Arrive.Cancel('a new arrival was requested')
    if not Arrive._sendHere then log('no locator wired -- cannot send anybody'); return false end
    _mode, _who = 'walk', key
    local ok = false
    pcall(function() ok = Arrive._sendHere(key, seconds) ~= false end)
    if not ok then _mode, _who = nil, nil end
    return ok
end

-- A trip to V in the DLL (v-bubble.md §4c M4): from wherever their record has them, `mode` nil = the quickest
-- way, else 'foot' | 'car' | 'metro'. The bubble makes the body and the mover walks or drives it in.
local function sendToV(key, mode)
    if not Arrive._sendToV then return false, 'no trip to V wired' end
    local okC, r, why = pcall(Arrive._sendToV, key, mode)
    if not okC then return false, 'the trip to V threw: ' .. tostring(r) end
    if type(r) ~= 'table' then return false, tostring(why or 'no answer') end
    if r.ok ~= true then return false, tostring(r.why or 'refused') end
    return true, r.mode
end

-- A trip to a place in the DLL, on foot, from wherever their record has them: (ok, why).
local function sendToPlace(key, to, goalId)
    if not Arrive._sendTo then return false, 'no trip to a place wired' end
    local okC, ok, why = pcall(Arrive._sendTo, key, to, goalId)
    if not okC then return false, 'the trip threw: ' .. tostring(ok) end
    return ok == true, why
end

--- Bring `key` in BY CAR: walk to their car, drive, park at the kerb nearest V, walk the rest. `onDone(false, why)`
--- on a refusal; the arrival itself is the journey's end, which every journey-end listener hears.
---@return boolean started
function Arrive.ByCar(key, onDone)
    Arrive.Cancel('a new arrival was requested')
    _mode, _who = 'drive', key
    local ok, why = sendToV(key, 'car')
    if not ok then
        _mode, _who = nil, nil
        log(('%s: no drive to V (%s)'):format(tostring(key), tostring(why)))
        if type(onDone) == 'function' then onDone(false, why) end
    end
    return ok
end

--- Bring `key` IN FROM THE LIFT, for when V is indoors and there is no road to arrive along.
---@return boolean started
--- `opts.pick` = 'nearest'|'furthest' lift; `opts.toDoor` = wait at V's front door, do not come in.
function Arrive.Indoors(key, onDone, opts)
    Arrive.Cancel('a new arrival was requested')
    _mode, _who = 'indoors', key
    return ArriveIndoors.Start(key, function(ok, why, at)
        -- Cleared on both outcomes: ArriveIndoors reports once and is finished either way, and the walk that follows
        -- is a trip on the mover (Arrive.WalkIn), not this machine's.
        _mode, _who = nil, nil
        if type(onDone) == 'function' then onDone(ok, why, at) end
    end, opts)
end

--- WHICH MACHINE, AND WITH WHAT. The one decision this facade exists to own: given a goal, pick the
--- lift or the street and say why. It lived in init.lua's `arriveAt` dep until 2026-08-24 -- forty
--- lines of policy in the WIRING file, which is the one place that should hold none.
---
--- ONE QUESTION, ASKED OF THE NAVMESH: can somebody walk in from a road? Yes, they walk in. No,
--- they cannot get in on foot, so they come from inside.
---
--- THIS REPLACED A CLASSIFICATION. It used to branch on `goal.key` -- V asked whether V was home,
--- `custom_spot` asked the engine or the baked boxes, everything else asked NotionallyIndoors -- and
--- all of it was a PROXY for the question above. The proxy is what kept being wrong: the boxes stop
--- 8.8m short of the room they name, so an arrival INSIDE V's flat was routed to the street machine,
--- which hunted for a road thirty floors up and refused four times running.
---
--- The navmesh needs no classification, no authored data and no per-building edge cases. A
--- ground-floor bar has a path from the pavement through its door; floor thirty does not, because a
--- lift is a DEVICE and not navmesh-traversable.
---
--- UNKNOWN IS NOT "REACHABLE". An unstreamed destination has no navmesh, and calling that "walk in
--- from the street" sends somebody hunting for a road that is not loaded -- the same failure in a
--- new coat. It falls back to the NPC's own record instead.
---@param npcId string
---@param goal table   {x, y, z, key, label, enter}
---@return boolean started
function Arrive.To(npcId, goal)
    if type(goal) ~= 'table' then return false end
    local to   = { x = goal.x, y = goal.y, z = goal.z }
    local name = tostring(goal.label or 'their destination')
    -- NO `goal.key` BRANCH ANY MORE. V, home, work, poi:, custom_spot all asked a different question
    -- and three of them got it wrong; the navmesh answer is the same question for every one of them.

    -- ASK THE NAVMESH, NOT THE MAP. "Can somebody walk in from a road?" is the question that
    -- actually decides this, and the navmesh answers it for every building with no classification,
    -- no authored data and no edge cases: a ground-floor bar has a path through its door, floor
    -- thirty does not, because a lift is a device and not navmesh-traversable.
    local reach, known, why = Arrive.RoadCanReach(to)
    local indoors
    if known then
        indoors = not reach
        log(('%s: %s (%s)'):format(npcId,
            reach and 'a road can reach the destination -- walking in'
                  or 'no road reaches the destination -- they will come from inside',
            reach and 'navmesh' or tostring(why)))
    else
        -- UNKNOWN IS NOT "REACHABLE". An unstreamed destination has no navmesh, and answering
        -- "walk in from the street" there sends somebody hunting for a road that is not loaded --
        -- the failure this replaced, in a new coat. Fall back to what the NPC's own record says.
        indoors = require('npc/Embodiment').NotionallyIndoors(npcId, to)
        log(('%s: could not ask the navmesh (%s) -- falling back to their own record, which says %s')
            :format(npcId, tostring(why), indoors and 'INDOORS' or 'outdoors'))
    end

    -- 'furthest': the lift as far from V as is still walkable, so the approach is visible rather
    -- than a body arriving at the player's elbow.
    local o = { pick = 'furthest' }
    local fromInside   -- the indoors arrival; the walk-in falls back to it, and a refusal can be
                       -- synchronous, so it is defined before the walk-in is asked

    -- V'S FLAT IS NOT SOMEWHERE PEOPLE LET THEMSELVES INTO. Arriving at V's own home they stop at
    -- the front door and wait; walking in uninvited is the outcome nobody wants and the one that
    -- happened by default. `goal.enter` is the invitation.
    --
    -- ONLY AT HOME, not every interior: a bar is a place you walk into, and stopping at its door
    -- would strand everybody on the pavement.
    fromInside = function()
    local atDoor = false
    if goal.enter ~= true then
        local home = require('NCNNatives').ReadHome()
        atDoor = home ~= nil and home.isHome == true
    end

    if atDoor then
        -- AND DELIBERATELY NO `to`. ArriveIndoors gives an explicit target precedence over `toDoor`,
        -- so passing both sends them straight past the door to the spot -- the behaviour this exists
        -- to stop.
        o.toDoor = true
        log(('%s: you are home -- stopping at your door, not coming in (goal.enter would let them)')
            :format(npcId))
        -- AND THEY TEXT, rather than knock. A SOUND STOOD HERE and is parked, not abandoned: the
        -- game event we had was a placeholder that could not be heard from inside the flat, and
        -- proving whether it played at all was impossible -- the pcall reported success either way.
        -- Our own audio bus (NCN.SfxPlay) answers that and takes a gain, so the knock comes back
        -- through there rather than through GameObject.PlaySound.
        --
        -- A text needs no such proof: V either has a message or does not.
        -- PLACEHOLDER WORDING, held in one constant like the sound was.
        o.onArrive = function()
            if not Arrive._sendText then return end
            local ok, sent = pcall(Arrive._sendText, npcId, AT_DOOR_TEXT)
            -- THE REASON, NOT JUST THE VERDICT. On a throw `sent` holds the error and dropping it
            -- makes a nil dep, a missing native and a bad id read identically -- and this is the
            -- only notification V gets that somebody is outside. Actions prints its own refusal
            -- reasons, so `refused` points at a line that already exists.
            local how
            if not ok      then how = 'the send THREW: ' .. tostring(sent)
            elseif sent    then how = 'sent'
            else                how = 'refused -- see the [NightCityNet] send message line above' end
            log(('%s: texted from the door -- %s'):format(npcId, how))
        end
    else
        o.to, o.toName = to, name
    end
    return Arrive.Indoors(npcId, nil, o)
    end

    if indoors then return fromInside() end

    -- FROM THE STREET IT IS A TRIP, from where their record has them, taking its time (v-bubble.md §4c M4): to V the
    -- quickest way they can go, to a place on foot. The bubble makes the body and the mover walks or drives it in --
    -- not a body put 100 m from V the moment they agree.
    Arrive.Cancel('a new arrival was requested')
    if goal.key == 'V' then
        local ok, how = sendToV(npcId, nil)
        if not ok then
            log(('%s: no trip to V (%s)'):format(npcId, tostring(how)))
            return false
        end
        _mode, _who = (how == 'car') and 'drive' or 'walk', npcId
        log(('%s: on their way to V by %s'):format(npcId, tostring(how)))
        return true
    end
    local ok, why = sendToPlace(npcId, to, tostring(goal.key or 'place'))
    if ok then
        _mode, _who = 'walk', npcId
        log(('%s: on their way to %s'):format(npcId, name))
        return true
    end
    -- THE NAVMESH CAN SAY YES AND THE STREET STILL REFUSE (a deck road by V's flat, 2026-09-18): a refused trip is
    -- the indoors answer arriving late, so it becomes one instead of nobody coming.
    log(('%s: no trip to %s (%s) -- they come from inside instead'):format(npcId, name, tostring(why)))
    return fromInside()
end

--- The walk from where a body stands -- out of a lift, or a routine's body already out -- on the mover: to `opts.to`
--- (a trip to the place `opts.goalId`, default 'door'), else to V. `opts.onArrive()` when the trip ends arrived.
---@return boolean started
function Arrive.WalkIn(ent, opts)
    opts = opts or {}
    local key = tostring(opts.key or '')
    if key == '' then return false end
    local p = Arrive._bodyPos and Arrive._bodyPos(ent) or nil
    if not p then
        log(('%s: no position for the walk in -- they stay where they stand'):format(key))
        return false
    end
    if Arrive._observe then Arrive._observe(key, p) end   -- the trip leaves from the body, not an older record
    local ok, why
    if opts.to then ok, why = sendToPlace(key, opts.to, tostring(opts.goalId or 'door')) else ok, why = sendToV(key, 'foot') end
    if not ok then
        log(('%s: no walk in from here (%s)'):format(key, tostring(why)))
        return false
    end
    _onArrive[key] = type(opts.onArrive) == 'function' and opts.onArrive or nil
    log(('%s: walking in on the mover, to %s%s'):format(key, opts.to and tostring(opts.goalId or 'the door') or 'V',
                                                         _onArrive[key] and ' -- an arrival callback waits' or ''))
    return true
end

function Arrive.ForgetWalks() _onArrive = {} end

--- A journey ended (Travel.OnJourneyEnd): the street arrival is over, and the lift's walk's onArrive on a real arrival.
function Arrive.OnJourneyEnd(key, why)
    -- Our own cancel's echo: Cancel already cleared it, and `_who` may be a newer trip's by now.
    if why == Arrive.CANCELLED then return end
    -- Over however it ended: a later Cancel must not end this person's next, unrelated trip.
    if key == _who and (_mode == 'walk' or _mode == 'drive') then _mode, _who = nil, nil end
    local fn = _onArrive[key]
    _onArrive[key] = nil
    if not fn then return end
    log(('%s: their trip ended (%s) -- the walk in\'s callback'):format(tostring(key), tostring(why)))
    if tostring(why) ~= tostring(Arrive._arrivedWhy or 'arrived at destination') then
        log(('%s: their walk in ended without arriving (%s) -- nothing announced'):format(tostring(key), tostring(why)))
        return
    end
    local ok, err = pcall(fn)
    if not ok then log(('%s: the arrival callback threw: %s'):format(tostring(key), tostring(err))) end
end

-- HOW FAR TO LOOK FOR ANY ROAD AT ALL: not a spot to stand, whether a street network EXISTS round the point. Too
-- tight and a megabuilding reads the same as open badlands -- and only the badlands must answer "unknown".
local REACH_R = 250.0

--- CAN SOMEBODY WALK IN FROM THE STREET? The question that decides street or lift. (value, known): an unstreamed
--- destination has no navmesh, so "no road path" there is not an answer, and `known` false is the cue to fall back.
---   no roads anywhere near    -> unknown (open badlands is not an interior)
---   roads near, none walkable -> they cannot walk in (floor thirty: a lift is a device, not navmesh)
---   a road with a route       -> they walk in
---@param dest table {x,y,z}
---@return boolean|nil canReach, boolean known, string|nil why
function Arrive.RoadCanReach(dest)
    if type(dest) ~= 'table' or not dest.x then return nil, false, 'no destination' end
    if not (Arrive._nearestRoad and Arrive._roadsNear) then return nil, false, 'no road reader wired' end
    local okN, roads, rWhy = pcall(Arrive._roadsNear, dest, REACH_R)
    if not okN then return nil, false, 'the road search threw: ' .. tostring(roads) end
    if roads == nil and rWhy then return nil, false, 'the road search could not ask: ' .. tostring(rWhy) end
    if type(roads) ~= 'table' or #roads == 0 then
        return nil, false, ('no road node within %.0fm of the destination'):format(REACH_R)
    end
    -- BestRoad traces its own candidates and returns nil when every road near is unroutable.
    local okR, street, why = pcall(Arrive._nearestRoad, dest, nil)
    if not okR then return nil, false, 'the road trace threw: ' .. tostring(street) end
    if type(street) == 'table' then return true, true, nil end
    return false, true, tostring(why or 'roads near, none with a walkable route')
end

--- Wire what this door needs: the trips in the DLL, the locator's ending, the road reader, the text from the door.
function Arrive.Init(deps)
    deps = deps or {}
    -- nearestRoad(pos, approach) -> road|nil, why (NCN.ReadBestRoad) and roadsNear(pos, r) -> roads (NCN.ReadRoadsNear).
    Arrive._nearestRoad = deps.nearestRoad
    Arrive._roadsNear   = deps.roadsNear
    Arrive._sendHere  = deps.sendHere
    Arrive._endTravel = deps.endTravel
    -- sendToV(key, mode) -> reply | nil, why (NCN.SendToV): the trip to V by the quickest way, or by `mode`.
    Arrive._sendToV   = deps.sendToV
    -- sendTo(key, to, goalId) -> ok, why (NCN.TravelSendTo): a trip to a place, on foot.
    Arrive._sendTo    = deps.sendTo
    -- bodyPos(ent) -> {x,y,z}|nil and observe(key, pos): the lift's walk leaves from where the body stands.
    Arrive._bodyPos   = deps.bodyPos
    Arrive._observe   = deps.observe
    Arrive._arrivedWhy = deps.arrivedWhy
    -- sendText(npcId, text) -> boolean -- have the arriver text V from the doorstep. Absent, it is
    -- simply skipped: the arrival is the feature and the notification is decoration.
    Arrive._sendText = deps.sendText
end

return Arrive
