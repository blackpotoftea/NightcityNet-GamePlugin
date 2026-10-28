--[[
npc/Travel.lua — put somebody on the road, and take them off it. Design: docs/design/npc-commute.md 2.3.

NO DECISIONS IN HERE. Commute.Decide chose who leaves and where to; this turns that into a journey
and says what happened. The split is the same one Decide exists for: a decision made of arithmetic is
testable by running a script, and a dispatcher welded to the decision is testable only by playing the
game until an in-game hour ticks over.

A REFUSAL IS NEVER SILENT. `NCN.TravelSendTo` can decline for four different reasons -- no idea where
they are, no destination, already there, and the store refusing a journey with nowhere to go -- and
from outside they all look the same: nobody moved. Every path through here prints which key, which
mode, how far by road, and why.

CANCEL SHIPS WITH IT, AND THAT IS DELIBERATE. `Commute.Decide`'s first rule is that a journey in
flight is authoritative and is never re-planned -- correct while schedules are static, and the exact
thing that hides a stale trip once routines start rewriting days underneath a traveller
(npc-routines.md 1a: a routine is the thing that produces a Synthesised schedule). Adding the way out
afterwards means unpicking a rule three other places rely on.
]]

local NCN     = require('NCNNatives')
local Geo     = require('world/Geo')

local Travel = {}

-- TOLD WHENEVER A JOURNEY ENDS, however it ends: the commute wake was computed while they were in flight, and the
-- routine and the arrival at their destination wait on it. A list: a slot let a second listener unhook the first.
local _onJourneyEnd = {}

--- `fn(key, why)`; `why` is `Travel.ARRIVED` for a trip that completed, a cancellation reason otherwise.
function Travel.OnJourneyEnd(fn)
    if type(fn) ~= 'function' then return false end
    _onJourneyEnd[#_onJourneyEnd + 1] = fn
    return true
end

--- The one `why` worth matching on: every other ending is an abandonment.
Travel.ARRIVED = 'arrived at destination'

--- Replaces every listener, so a test can reset the list between cases.
function Travel.SetOnJourneyEnd(fn)
    _onJourneyEnd = {}
    if type(fn) == 'function' then _onJourneyEnd[1] = fn end
end

--- The DLL's `travel` event: `ended` -- arrived, stopped, cancelled, sent home -- is told to every listener, ONE
--- pcall each so a throwing one costs the others nothing. An event from a world we have left is dropped.
function Travel.OnTravelEvent(ev)
    if type(ev) ~= 'table' or type(ev.key) ~= 'string' or ev.key == '' or ev.kind ~= 'ended' then return end
    local epoch = NCN.SessionEpoch()
    if type(ev.epoch) == 'number' and epoch ~= nil and ev.epoch ~= epoch then return end
    local why = tostring(ev.why or 'ended')
    for _, fn in ipairs(_onJourneyEnd) do
        local ok, err = pcall(fn, ev.key, why)
        if not ok then print(('[NCN][travel] a journey-end listener threw for %s: %s'):format(ev.key, tostring(err))) end
    end
end

-- WHO TO TELL WHEN A TRIP IS ABANDONED. Cancelling invalidates the commute wake: `nextDueAt` was the
-- soonest departure across a world in which this journey was still running, and a traveller
-- contributes no departure of their own. Left alone, the tick sleeps through whatever they were going
-- to do next -- the same silent hole an arrival opens (npc-commute.md 5.5 step 2).
--
-- A HOOK RATHER THAN A CALL, because the canceller is not always Commute. A routine ending is the
-- case this exists for, and Travel must not have to know which system asked.
local _onCancel = nil

--- @param fn fun(key:string, why:string)|nil
function Travel.SetOnCancel(fn) _onCancel = (type(fn) == 'function') and fn or nil end

-- Metres along the polyline actually taken, which is not the straight line and not what was asked
-- for -- the router will detour onto a fast road and a report of the request would hide that.
local roadMetres = Geo.PathMetres

--- Send `key` to `dest`. Returns false and a reason rather than throwing; a commute that cannot start
--- is an ordinary outcome, not an error.
---
--- `opts.drive` picks the road graph over a walking pace -- it comes from NCN_NpcHasCar and affects
--- the ROUTE, where Commute.Lead used it only for an estimate.
---@param key string
---@param dest table  {x,y,z}
--- `opts.arriveInS` compresses the trip to that many GAME seconds regardless of distance. Absent is
--- the real ETA and is what ships; it exists because a cross-city trip is minutes of game time and
--- the whole leave -> travel -> arrival arc cannot otherwise be watched in one sitting.
---@param opts table|nil  {drive=bool, why=string, arriveInS=number|nil}
---@return boolean ok, string|nil reason
function Travel.To(key, dest, opts)
    if type(key) ~= 'string' or key == '' then return false, 'no key' end
    if type(dest) ~= 'table' then return false, 'no destination' end
    opts = opts or {}

    local mode = opts.drive and 'drive' or 'walk'

    -- ALREADY MOVING IS NOT A FAILURE, and it must not restart the trip: re-aiming re-rolls the ETA
    -- and in play a restarted journey is indistinguishable from a journey working. Decide refuses to
    -- plan one, and this is the second door onto the same rule -- the routine engine will not be
    -- calling through Decide.
    if NCN.LocatorJourney(key) then
        print(('[NCN][travel] %s: already travelling -- left alone'):format(key))
        return false, 'already travelling'
    end

    -- A VIRTUAL JOURNEY FOR SOMEBODY WHO HAS A BODY IS A SPLIT BRAIN. The journey becomes the answer
    -- -- Locate's top rung interpolates it -- while the body stands exactly where it was. The dot
    -- walks to the diner, the person does not, and nothing anywhere reports a problem.
    --
    -- IT HAS NEVER BITTEN because every previous caller of SendTo is a SUMMON: "come to V", for
    -- somebody far away and unembodied. Commute is the first caller that can send a person standing
    -- in front of you.
    --
    -- REFUSED RATHER THAN HANDLED, deliberately and for now. Moving an embodied NPC is the embodied
    -- executor (`NCN.SendMove`, npc-routines.md 5), and going virtual instead would mean removing
    -- their body -- which is not ours to remove when the community owns it. Both are real work; a
    -- named refusal is not, and it turns "Kerry did not walk" into a line that says why.
    --
    -- 200m, because that is BodiesFor's scan radius around V. Beyond it nobody can watch the
    -- discrepancy, so "no body" and "no body worth caring about" are the same answer.
    local bodies = NCN.ReadBodiesFor(key) or {}
    if #bodies > 0 then
        local world = 0
        for _, b in ipairs(bodies) do if b.src == 'world' then world = world + 1 end end
        -- SAY WHICH, because the two have different fixes. A body we own could be released; one the
        -- community owns could not, and that is the case that decides the executor question.
        local kind = (world > 0) and 'the world owns their body' or 'we own a body for them'
        print(('[NCN][travel] %s: not sent -- %s (%d nearby), and a virtual trip would leave it standing')
              :format(key, kind, #bodies))
        return false, 'embodied'
    end

    -- 'place', NOT the default 'player'. A commute has a destination of its own, and the travel
    -- step re-aims a 'player' journey at V every tick -- which for a trip to the diner means following V
    -- around the city instead, for ever, reporting `moving` throughout.
    local fastS = tonumber(opts.arriveInS)
    local ok, why = NCN.TravelSendTo(key, dest, { drive = opts.drive == true, arriveInS = fastS, goalId = 'place' })
    if not ok then
        print(('[NCN][travel] %s: refused (%s) for %s'):format(key, tostring(why or 'no reason given'), mode))
        return false, why or 'refused'
    end

    -- REPORT THE TRIP THAT EXISTS, not the one requested. Reading the journey back means the distance
    -- and the ETA are the router's own answer; printing the arguments instead would look identical
    -- when the straight-line fallback silently replaced the route.
    local j = NCN.LocatorJourney(key)
    local m = j and roadMetres(j.path) or 0.0
    -- SAY WHEN IT WAS COMPRESSED. The metres are real either way, so a fast trip and a real one
    -- print identically -- and then the arrival looks like a teleport nobody asked for.
    print(('[NCN][travel] %s -> %.0f,%.0f by %s: %.0fm of road%s%s')
          :format(key, dest.x or 0, dest.y or 0, mode, m,
                  fastS and (', COMPRESSED to %.0f game-s'):format(fastS) or '',
                  opts.why and (' (' .. tostring(opts.why) .. ')') or ''))
    return true, nil
end

--- Abandon a journey in flight. False when they were not travelling, which is the ordinary answer.
---
--- THE NOT-A-TELEPORT PART IS THE DLL'S (`NCN.WriteStopTravel`, world/TravelEnd): a journey IS the position
--- while it runs, so ending one without filing where it had got to drops them back down the road.
---
--- What this adds is who to tell.
---@param key string
---@param why string|nil  recorded in the log; a cancellation that reads like an arrival is a bug
---@return boolean ok, string|nil reason
function Travel.Cancel(key, why)
    if type(key) ~= 'string' or key == '' then return false, 'no key' end

    local ok, reason = NCN.WriteStopTravel(key, why or 'cancelled')
    if not ok then return false, reason end

    print(('[NCN][travel] %s: journey ABANDONED (%s)'):format(key, tostring(why or 'no reason given')))
    if _onCancel then pcall(_onCancel, key, tostring(why or '')) end
    return true, nil
end

return Travel
