--[[
npc/Embodiment.lua -- IS THERE A BODY, and make there not be one. One owner for a question every
travel caller was answering itself.

WHY THIS EXISTS. "Virtual or materialised" leaked into every caller that wanted somebody to go
somewhere: npc/Travel refuses an embodied traveller, npc/RoutineMove had to release a body and then
wait for the engine to finish, and npc/RoutineTravel simply gave up when it found one. Three modules,
three partial answers, and the state question in front of a caller that only wanted a journey.

    Embodiment.GoVirtual(npcId, onDone)   -- idempotent. Already virtual? Done, nothing happened.

THE WAIT IS THE HARD HALF, and it is why this is a module rather than a helper. `DeleteCopies`
clears our registry synchronously but the engine's `DeleteTagged` is DEFERRED -- spawn is async for
the same reason and AIControl polls `IsSpawned` for it. So between "delete requested" and "body
gone" there are frames in which:

  * `CopyIdOf` already answers nil, and
  * the puppet is still in `GetNPCsAroundObject`,

which makes `NCN.ReadBodiesFor` file our own corpse as `src='world'` -- and every caller that tests
for a body then concludes the COMMUNITY owns it. Measured: `Travel.To` refusing with "the world owns
their body" about a body we had just deleted ourselves. `onDone` fires when the body is really gone,
so no caller has to know any of that.

A BODY THE WORLD OWNS IS A REFUSAL, NOT A FAILURE. Deleting a community singleton takes the game's
own NPC away (npc-virtual-entity.md §3.6). That is a real answer about who that character is, and
callers get it as one.

THE RELEASE IS THE DLL'S (rtti/Natives_Presence.cpp, npc-journey-legs.md step 5b): who we want, the
release for distance, the filing, the delete and the watch until the body is gone. This file asks for
a release, hears the `embody` events, and keeps the spawn half of the sweep until step 5 ports it.
]]

local NCN = require('NCNNatives')

local Embodiment = {}

local D = {}

--- Wire the engine half. init.lua calls this once.
function Embodiment.Init(deps) D = deps or {} end

-- RELEASES WE ASKED FOR: lower(npcId) -> onDone, until the DLL says the body is gone. Plain data.
local pending = {}

-- A point for a log line: x,y,z to a tenth, from a table or a Vector4.
local function xyz(p)
    local ok, s = pcall(function() return ('%.1f,%.1f,%.1f'):format(p.x, p.y, p.z or 0) end)
    return ok and s or '?'
end

-- WHO WE ACTUALLY WANT IN THE WORLD is the DLL's (Natives_Presence.cpp). Proximity is not a request:
-- the sweep once spawned anyone whose stored position was near V, and Judy appeared in V's flat
-- unasked (2026-08-21). Every honest reason is something we did -- summoned them, a routine is
-- bringing them, they are in the party, a scene needs them.

--- SAY WE WANT SOMEBODY IN THE WORLD. Until this is called the sweep will not spawn them, however
--- close they are.
---@param npcId string
---@param why string|nil  short, for the log: 'summoned', 'arriving', 'party', 'scene'
function Embodiment.Want(npcId, why)
    if type(npcId) ~= 'string' or npcId == '' then return false end
    return NCN.WriteWanted(npcId, tostring(why or 'asked for'), true) ~= nil
end

--- AND WE ARE DONE WITH THEM. Does NOT remove the body -- releasing is GoVirtual's job and a caller
--- may well want them left standing. This only stops the sweep re-spawning them.
function Embodiment.Unwant(npcId)
    if type(npcId) ~= 'string' or npcId == '' then return false end
    return NCN.WriteWanted(npcId, '', false) == true
end

--- Why we want them, or nil.
function Embodiment.WantedFor(npcId)
    if type(npcId) ~= 'string' or npcId == '' then return nil end
    return NCN.ReadWanted(npcId)
end

--- WHO OWNS THE BODY, if there is one. THE single entry point for that question -- Locator, the
--- presence sweep and the location record all read it rather than deriving an answer of their own.
---@return string state  'virtual' | 'ours' | 'world'
---@return boolean known  false = we could not ask; the state is a guess, not a fact
function Embodiment.State(npcId)
    if type(npcId) ~= 'string' or npcId == '' then return 'virtual', false end

    -- OURS FIRST and cheaply: a registry read plus one FindEntityByID, no scan.
    if D.ownCopyId then
        local ok, mine, live = pcall(D.ownCopyId, npcId)
        if not ok then return 'virtual', false end
        if mine then
            if live then return 'ours', true end
            -- ASKED FOR, NOT ARRIVED. Answering 'ours' here told Materialise they already had a body
            -- and told GoVirtual there was one to delete -- and deleting a never-spawned entity arms
            -- the next CreateEntity for that key to take the engine down (AIControl:932).
            -- `known = false` is the point: every caller already refuses to act on it, so they wait.
            return 'virtual', false
        end
    end

    -- THEN THE WORLD. Absent a reader we cannot claim there is no body -- only that we did not look.
    if not D.bodiesFor then return 'virtual', false end
    local ok, rows = pcall(D.bodiesFor, npcId)
    if not ok or type(rows) ~= 'table' then return 'virtual', false end
    for _, b in ipairs(rows) do
        if b.src == 'world' then return 'world', true end
        if b.src == 'ours' then return 'ours', true end
    end
    return 'virtual', true
end

--- MAKE THEM VIRTUAL. Idempotent: somebody who already is comes back done, having had nothing done
--- to them.
---
--- `onDone(ok, why, changed)` fires when the body is REALLY gone -- not when the delete was asked
--- for. `changed` is false when there was nothing to release, so a caller can tell "it worked" from
--- "it was already true" without asking a second question.
---
--- Returns (started, why) for the refusals that are knowable now. A `false` here means onDone will
--- never fire.
function Embodiment.GoVirtual(npcId, onDone)
    if type(npcId) ~= 'string' or npcId == '' then return false, 'no npcId' end

    local state, known = Embodiment.State(npcId)
    if state == 'virtual' then
        -- UNKNOWN IS NOT VIRTUAL, and this is the one place that distinction bites: acting on it
        -- would report success for somebody whose body we simply could not see, and the caller would
        -- start a journey that leaves them standing.
        if not known then return false, 'could not tell whether they have a body' end
        if onDone then pcall(onDone, true, 'already virtual', false) end
        return true, 'already virtual'
    end
    if state == 'world' then
        return false, 'the world owns that body, not us -- it cannot be released'
    end

    -- THE DLL FILES WHERE THEY GOT TO BEFORE THE BODY GOES, deletes it, and watches the deferred
    -- delete; `embody` `released` says when it is really gone (OnEvent).
    local r, err = NCN.WriteRelease(npcId, 'asked')
    if r == nil then return false, 'could not release the body: ' .. tostring(err) end
    if r.ok ~= true then return false, tostring(r.why or 'the release was refused') end
    if r.changed == false then
        if onDone then pcall(onDone, true, 'already virtual', false) end
        return true, 'already virtual'
    end
    pending[npcId:lower()] = onDone or false
    return true, 'releasing'
end

--- THE DLL'S RELEASE, heard. `deleted`: the delete was asked for -- the location record stops saying
--- materialised. `released`: the body is gone, or never went.
function Embodiment.OnEvent(ev)
    if type(ev) ~= 'table' or type(ev.key) ~= 'string' or ev.key == '' then return end
    local epoch = NCN.SessionEpoch and NCN.SessionEpoch() or nil
    if type(ev.epoch) == 'number' and epoch ~= nil and ev.epoch ~= epoch then return end
    if ev.kind == 'deleted' then
        if D.setWhere then
            -- KNOWN: the release has completed, so this is a fact rather than a failed look.
            pcall(D.setWhere, ev.key, { materialised = false, materialisedKnown = true,
                                        indoorsKnown = false, regionKnown = false, region = '' })
        end
    elseif ev.kind == 'released' then
        local k = ev.key:lower()
        local onDone = pending[k]
        pending[k] = nil
        if onDone then pcall(onDone, ev.ok == true, tostring(ev.why or ''), ev.ok == true) end
    end
end

--- GIVE THEM A BODY, at `at` = {x, y, z}. The inverse of GoVirtual and deliberately the same shape:
--- idempotent, and `onDone(ok, why, changed)` fires when the body really EXISTS rather than when one
--- was asked for.
---
--- ASYNC IN BOTH DIRECTIONS. A spawn streams in over the next moment exactly as a delete drains out
--- of one, so a caller that acted on the return value would command a body that is not there yet --
--- the mirror of the bug that made a trip start while the old body was still standing.
---
--- OUR COPY, NOT THE COMMUNITY'S NPC, and that is not a limitation to engineer around: the game owns
--- a named character's entity and gates its presence on a baked spot (the copy path in AIControl
--- exists for exactly this). We place the same set we can release, which is what keeps the pair
--- symmetric -- and identity is continuous anyway, because everything keys on voiceTag rather than
--- EntityID: a copy IS that person to voice, memory, persona and AI.
---
--- Returns (started, why). `false` means onDone will never fire.
function Embodiment.Materialise(npcId, at, onDone)
    if type(npcId) ~= 'string' or npcId == '' then return false, 'no npcId' end
    if type(at) ~= 'table' or tonumber(at.x) == nil or tonumber(at.y) == nil then
        return false, 'nowhere to put them'
    end

    local state, known = Embodiment.State(npcId)
    if state ~= 'virtual' then
        -- ALREADY EMBODIED IS A SUCCESS. Spawning a second body for somebody who has one is the
        -- double-Panam this codebase already guards against elsewhere; asking for a body and finding
        -- one is what the caller wanted.
        if onDone then pcall(onDone, true, 'already has a body', false) end
        return true, 'already has a body'
    end
    -- UNKNOWN IS NOT VIRTUAL, the same way round as GoVirtual: spawning on a guess is how a second
    -- body appears beside the first.
    if not known then return false, 'could not tell whether they already have a body' end

    if not D.spawnAt then return false, 'no spawn module wired' end

    -- ON THE MESH, OR NOT AT ALL. A body is placed at a POINT, and the record's point is wherever the
    -- clock left a dot -- interpolated along a 2D road survey, carrying its departure's height. Put a
    -- person there unchecked and they stand in the air, in a wall, or on a roof.
    --
    -- SNAPPED, NOT MERELY CHECKED. `CheckPathTo` returns the mesh point it settled on, and taking it
    -- is the same rule `leave` had to learn: walking to the point we ASKED about, rather than the one
    -- the navmesh APPROVED, is a refusal on dispatch that reads as a body standing still.
    --
    -- ASKED FROM V, so the point being PLACED is the one that gets snapped: CheckPathTo snaps its
    -- destination, i.e. whichever end goes second.
    --
    -- THE CALLER GROUNDS THE z BEFORE ASKING. A record's height comes off a 2D survey and is
    -- routinely a hundred metres out -- which is why the distance test above ignores z entirely --
    -- and a 3m snap sphere aimed at that number misses the mesh for every dot that has travelled.
    -- GROUNDED HERE, because the sweep never did it and the header above says somebody must. A dot's
    -- z comes off a 2D survey and is routinely a hundred metres out -- which is exactly why the gap
    -- test is 2D -- so trusting it for PLACEMENT after distrusting it for DISTANCE is how Judy was
    -- spawned at z=23.6 while V stood at z=123: five metres away on the map, a hundred below the
    -- floor, and invisible (2026-08-20).
    --
    -- V'S HEIGHT, and only when they are close enough that one floor is the honest assumption -- the
    -- same stand-in ArriveIndoors uses for an indoor target with no z. Further out we have no better
    -- number than the record's, and inventing one would put somebody through a roof.
    -- TIGHT ON PURPOSE: V on a balcony with somebody on the street 50m out is a REAL height gap and
    -- must be left alone. Within a few metres horizontally it is the same room, and a floor's worth
    -- of drop is a bad number rather than a basement.
    local SAME_ROOM_M, FLOOR_M = 12.0, 3.0
    if D.playerPos then
        local okV, vp = pcall(D.playerPos)
        if okV and type(vp) == 'table' and type(vp.z) == 'number' and type(at) == 'table' then
            local dx, dy = (at.x or 0) - (vp.x or 0), (at.y or 0) - (vp.y or 0)
            local flat = math.sqrt(dx * dx + dy * dy)
            local drop = math.abs((at.z or 0) - vp.z)
            if flat <= SAME_ROOM_M and drop > FLOOR_M then
                -- zKnown, OR THIS IS THROWN AWAY. snapTo keeps a height only when it was MEASURED
                -- off a body and otherwise asks NCN.ReadGroundZ, which reasons from wherever this dot
                -- interpolated to. The old read put the ROAD first: the street a hundred metres below.
                -- That is where 23.6 came from. V's z IS measured: it was read off V's own body.
                at = { x = at.x, y = at.y, z = vp.z, zKnown = true }
                print(('[NCN][body] %s: their record height was %.0fm off V\'s -- placing them on '
                       .. 'V\'s floor instead'):format(tostring(npcId), drop))
            end
        end
    end

    local dest = at
    if D.snapTo then
        local okS, path = pcall(D.snapTo, at)
        if not okS then return false, 'could not ask the navmesh: ' .. tostring(path) end
        -- THE SNAP IS THE QUESTION, NOT THE ROUTE. `ok` means "V can walk there", which is a
        -- different thing from "somebody can stand there" -- and it is false for a zero-length query
        -- (a goal of V is V's own position) and for anywhere V cannot currently reach. Refusing on it
        -- blocked every arrival. `status` already separates the two: `no-path` means the point
        -- snapped and only the route failed; `off-navmesh` means no mesh was found at all.
        local snapped = type(path) == 'table' and path.dest ~= nil
                        and not tostring(path.status or ''):find('off%-navmesh')
        if not snapped then
            -- Spawning anyway is how a body ends up inside geometry, and a dot is at least honest
            -- about where we think they are.
            return false, ('no navmesh at their position (%s; spot %s)')
                          :format(tostring(type(path) == 'table' and path.status or 'no answer'), xyz(at))
        end

        -- AND CAN THEY ACTUALLY GET TO V FROM THERE. Navmesh says "somebody could stand here", which
        -- is not "somebody could WALK from here to you" -- the garage under a megabuilding is a real
        -- floor with real navmesh and no route up without the lift. That is where Judy was put: four
        -- metres away on the map, a hundred below, on perfectly good navmesh (2026-08-20).
        --
        -- CheckPathTo already computes this and the answer was being discarded. It is asked FROM V,
        -- so `ok` means "V can walk there" -- which is the same connectivity question.
        --
        -- THE EXEMPTION THAT MADE THIS UNUSABLE BEFORE: a spawn essentially ON V is a zero-length
        -- query and the engine reports no path for it. That is not a disconnected point, it is no
        -- question at all -- so only judge a point far enough away to have a route worth having.
        if type(path) == 'table' and path.ok == false and D.playerPos then
            local okV, vp = pcall(D.playerPos)
            if okV and type(vp) == 'table' then
                local d = path.dest or {}
                local dx, dy = (d.x or 0) - (vp.x or 0), (d.y or 0) - (vp.y or 0)
                if math.sqrt(dx * dx + dy * dy) > 3.0 then
                    return false, ('nothing walkable between there and V (%s; spot %s, snapped %s, V %s) -- a '
                                   .. 'body there could stand but never reach you')
                                  :format(tostring(path.status or 'no route'), xyz(at), xyz(d), xyz(vp))
                end
            end
        end
        dest = path.dest
    end

    -- THREE VALUES: pcall's ok, then BOTH of spawnAt's returns. Binding two collapsed six distinct
    -- refusals into one bare nil, and the reason -- which the [NCN][copy] line had all along -- never
    -- left the log. "The spawn was refused outright" was true of an unpromoted crowd body, an
    -- unstreamed point, a busy holo studio and a missing Codeware alike.
    -- `dest`, NOT `at` -- the point the navmesh approved, which is the whole reason for the snap.
    local ok, id, refusal = pcall(D.spawnAt, npcId, dest, function(spawned, why)
        if onDone then pcall(onDone, spawned == true, why or (spawned and 'materialised' or 'failed'),
                             spawned == true) end
    end)
    if not ok then return false, 'could not ask for a body: ' .. tostring(id) end
    -- A NIL RETURN IS A REFUSAL ON THE SPOT -- nothing was created and no hook will ever fire, which
    -- is one of the three ways SpawnCopyNearV reports and the one a caller most easily misses.
    if id == nil then
        return false, 'the spawn was refused: ' .. tostring(refusal or 'no reason given')
    end

    -- THEY HAVE A BODY AGAIN, so the location record must stop saying otherwise -- everything reading
    -- it would go on answering as though there were nobody to look at.
    if D.setWhere then
        -- NOT known: the spawn was ACCEPTED, not arrived. Claiming otherwise here would put E1's lie
        -- back into the record after taking it out of State -- `onDone` is what confirms a body.
        pcall(D.setWhere, npcId, { materialised = true, materialisedKnown = false,
                                   indoorsKnown = false, regionKnown = false, region = '' })
    end

    -- AND WHERE THEY NOW ARE. Without this the locator still holds the point they were a dot at, so
    -- the 1Hz sweep measures the body against a position on the other side of the city and deletes
    -- what it just created: spawned beside V, "V is 323m away -- back to a dot" six seconds later.
    --
    -- zKnown, because this is a spot a body was actually placed on -- the one height that is real.
    if D.observeAt then
        -- BOUND. The store REFUSES a live fix with no timestamp without throwing, and the clock read
        -- that supplies it can fail on its own -- so a silent refusal here leaves the fix at the old
        -- dot and the next sweep deletes the body we just made, with nothing naming the cause.
        local okO, wrote = pcall(D.observeAt, npcId, dest)
        if not okO or wrote == false then
            print(('[NCN][body] %s: the locator did NOT take their new position (%s) -- the sweep '
                   .. 'will measure them from the old dot')
                  :format(tostring(npcId), okO and 'refused' or tostring(wrote)))
        end
    end
    return true, 'materialising'
end

-- ---------------------------------------------------------------------------
-- THE STANDING RULE: proximity owns the body. npc-virtual-entity.md §5a.
-- ---------------------------------------------------------------------------

-- 60m matches the travel tick's materialise ring -- a proxy for the streamed bubble, never measured.
-- The release edge is the DLL's, 20m further out so the edge cannot flicker (world/Presence.h).
local NEAR_M = 60.0

-- WHICH REGION KINDS ARE SOMEWHERE YOU CANNOT BE SEEN INSIDE. `location` is deliberately absent: the
-- 99 rows carrying it are named outdoor places as often as buildings, so treating them as interiors
-- would strand people invisible across half the city -- the failure this function's default guards
-- against. Curated by bake_regions.py; kinds today are v_apartment / venue / location / nil.
local INSIDE_KINDS = { v_apartment = true, venue = true }

--- Is this point inside a BAKED box? That is the whole of it, and the name is a promise the data
--- cannot keep: it answers "does a `regions.json` box of kind v_apartment/venue contain this point",
--- NOT "is this point indoors". The two disagree, routinely.
---
--- The boxes come from tools/bake_regions.py, derived from where the interior MESH NODES are -- the
--- game's own interior volumes are not recoverable (degenerate Bounds map-wide, and the outlines
--- export as 2x2x2m placeholders). So an under-covering box is a BAKE bug, not missing authoring.
---
--- IT IS NOT THE ENGINE'S ANSWER. `Game.IsEntityInInteriorArea` is (the DLL's IndoorsOfBody),
--- and it is right where this is wrong -- but it takes an ENTITY. There is no point-based interior
--- native: the `IsPointIn*` family is safe area, pursuit zone, prevention area, restrict-movement
--- area, and none of them means indoors. So a question about a COORDINATE has only the boxes, and
--- the baked boxes stop short of the rooms they name.
---
--- Measured 2026-08-24 17:03, V standing in their own flat at (-1399.6, 1274.0, 123.1):
---     indoors     true    (the engine)
---     region box  NONE    no authored box contains this point
--- vs_apartment_h10 runs x[-1389.1 .. -1374.4] y[1264.2 .. 1279.2] -- V was 8.8m west of it. On that
--- disagreement an arrival was routed to the STREET machine, which hunted for a road thirty floors
--- up and refused four times. Two other bugs today came off the same box: npc-virtual-entity.md §5a.
---
--- SO: use this only where a coordinate is all there is. If you hold the entity, call
--- `Embodiment.IsIndoors(pos, ent)` instead -- it asks the engine and falls back here.
---
--- `NotionallyIndoors` asks a different and larger question ("does this PERSON have an inside to be
--- in") and consults durable state first, which is right for an address they walked into and wrong
--- for a coordinate somebody typed.
---@return boolean inside, boolean known   known=false ONLY when the region index could not be asked
function Embodiment.IsMappedInterior(pos)
    if not (D.regionAt and type(pos) == 'table') then return false, false end
    local ok, region = pcall(D.regionAt, pos)
    if not ok then return false, false end
    -- A READ THAT FOUND NO BOX IS AN ANSWER, not a failure: nothing mapped contains this point, and
    -- unmapped means outdoors -- the same default NotionallyIndoors documents.
    if type(region) ~= 'table' then return false, true end
    return INSIDE_KINDS[tostring(region.kind or '')] == true, true
end

--- IS THIS POINT INDOORS -- the question everything actually wants, asked the best way available.
---
--- THE ENGINE OUTRANKS THE BOXES, always. `Game.IsEntityInInteriorArea` is the game's own answer and
--- ours is 2,929 baked rectangles that stop short of the rooms they name. Pass the body standing
--- on the point and the boxes are never consulted.
---
--- THE BOXES ARE THE FALLBACK, NOT THE AUTHORITY. They remain because a virtual NPC is a dot: there
--- is no entity to ask about, and no point-based interior native exists to ask instead.
---@param pos table    the point
---@param ent any|nil  the body standing on it, when there is one
---@return boolean inside, boolean known, string how   how = 'engine' | 'boxes'
function Embodiment.IsIndoors(pos, ent)
    if ent ~= nil and D.entityIndoors then
        local okE, inside, known = pcall(D.entityIndoors, ent)
        -- A THROW FALLS THROUGH TO THE BOXES rather than answering: the engine refusing to say is
        -- not the engine saying no, and "outdoors" is the answer that routes an arrival to a street
        -- thirty floors up.
        if okE and known then return inside == true, true, 'engine' end
    end
    local inside, known = Embodiment.IsMappedInterior(pos)
    return inside, known, 'boxes'
end

-- THE INTERIOR GATE, SWITCHABLE. Off by default = the gate is live, which is what ships.
--
-- IT IS THE MAP THAT IS WRONG, NOT THE RULE. `sameInterior` compares baked boxes, so a point
-- the box does not cover reads as the street. Measured 2026-08-24 15:14: V stood at x=-1397.9 in
-- their own flat while vs_apartment_h10 stops at -1389.1, so an arrival 15m away across one room
-- was refused as "a building we cannot enter". Bypassing is a way to keep testing past that; it is
-- not a fix, and with it on an NPC arriving home while V is outside pops onto the pavement.
-- The refactor this is waiting for: npc-virtual-entity.md §5a.
local _skipInterior = false

--- Debug: stop refusing a body because V is in a different mapped interior. Session-scoped.
function Embodiment.SetSkipInteriorGate(on) _skipInterior = on == true; return _skipInterior end

--- Is the interior gate currently bypassed?
function Embodiment.SkipInteriorGate() return _skipInterior end

--- IS THIS SOMEBODY NOTIONALLY INDOORS, where there is no inside to stand in?
---
--- SOMEBODY AT HOME MUST NOT APPEAR ON THE PAVEMENT when V walks past their building. The game has
--- no interior for that address, so a body at the address's coordinates stands in the STREET outside
--- it -- which is worse than being unseen, because it is visibly wrong. They become real when they
--- LEAVE, which `leave` already does by walking them to a mapped exit.
---
--- NOT THE SAME QUESTION AS `Arrive.Indoors`. That asks whether *V* is indoors, to choose a lift over
--- a street. This asks whether the *NPC* has an inside to be in. Both are needed; neither answers the
--- other.
---
--- UNMAPPED DEFAULTS TO OUTDOORS, and deliberately: materialising somebody who was really inside is
--- merely EARLY, while refusing somebody who was really outside strands them invisible for good. Same
--- way round as the DLL's `IndoorsOfBody`, whose failure "merely looks like a long walk".
---@return boolean indoors, boolean known
function Embodiment.NotionallyIndoors(npcId, at)
    -- THE DURABLE RECORD FIRST, and it has to be first: every other source here is TRANSIENT. The
    -- goal kind lives on a routine cursor, and `arrival` ends five seconds after it lands -- so the
    -- gate held for exactly that long and then the 1Hz sweep, seeing no cursor, put them on the
    -- pavement outside their own building. Delayed by five seconds is not prevented.
    --
    -- WRITTEN BY WHOEVER PUT THEM INSIDE (npc/RoutineMove files it on arrival), because "they went
    -- in" is a fact about the world that outlives the unit that produced it.
    if D.whereOf then
        local okW, w = pcall(D.whereOf, npcId)
        if okW and type(w) == 'table' and w.indoorsKnown == true then
            return w.indoors == true, true
        end
    end

    -- THE GOAL SAYS SO BY ITS OWN KIND. `home` and `work` resolve from an ADDRESS record, and an
    -- address is a building interior -- no geometry lookup can beat knowing what was asked for.
    if D.goalKindOf then
        local ok, kind = pcall(D.goalKindOf, npcId)
        if ok and type(kind) == 'string' and (kind == 'home' or kind == 'work') then
            return true, true
        end
    end

    -- THEN THE MAPPED INTERIORS. regions.json boxes, baked from interior mesh nodes.
    --
    -- BY `kind`, NOT AN `interior` FLAG: there is no such field on any row (checked -- 2,929 rows,
    -- kinds are v_apartment / venue / location / nil). Testing for one is dead code that also
    -- ASSERTS "outdoors, known" on every successful read, which is the confident-wrong answer.
    -- ONE OWNER FOR "is this point inside": IsMappedInterior. It returns (value, known), so a read
    -- that found no enclosing box answers `false, true` -- unmapped means outdoors, per the default
    -- this function documents -- and only an unaskable index falls through to the `false, false`
    -- below.
    if D.regionAt and type(at) == 'table' then
        local inside, known = Embodiment.IsMappedInterior(at)
        if known then return inside, true end
    end

    return false, false
end

--- THE BUILDING V IS STANDING IN IS NOT ONE WE CANNOT ENTER. Same mapped box = same place, so a
--- body there is a walk across the room, not a spawn through a wall. Unknown stays false, which
--- keeps the refusal: we decline to place somebody inside geometry we could not check.
local function sameInterior(at, vpos)
    if not (D.regionAt and type(at) == 'table' and type(vpos) == 'table') then return false end
    local okA, ra = pcall(D.regionAt, at)
    local okV, rv = pcall(D.regionAt, vpos)
    if not (okA and okV and type(ra) == 'table' and type(rv) == 'table') then return false end

    -- IT MUST BE AN INTERIOR, and `key` alone does not say so. 2,929 rows share 303 keys, and an
    -- outdoor point resolves to its DISTRICT row -- Districts.Coastview is a single 2658 x 2658m box.
    -- Worse, NotionallyIndoors can answer true from the goal's KIND (home/work) before any region is
    -- read, so without this the pair "NPC whose home is in Coastview" + "V outdoors in Coastview"
    -- matched on a district key and put them on the pavement outside their own building -- precisely
    -- what this refusal exists to stop.
    if not INSIDE_KINDS[tostring(ra.kind or '')] then return false end

    -- THEN the box, not the kind: two different flats are both `v_apartment` and are not one room.
    local ka = tostring(ra.key or '')
    return ka ~= '' and ka == tostring(rv.key or '')
end

--- RECONCILE ONE NPC AGAINST V. The whole of "should there be a body right now", in one place.
---
--- THIS REPLACES A DECISION MADE IN THREE PLACES that could not disagree loudly: the journey tick
--- materialised travellers near V, `arrival` spawned at a destination, and whatever summoned somebody
--- spawned them too. None of them ran for an NPC who was simply STANDING somewhere virtual, which is
--- why a dot that had finished travelling could never become a body however close V walked.
---
--- THE SPAWN HALF. The release half is the DLL's 1 Hz sweep (npc-journey-legs.md step 5b).
---@param npcId string
---@param at table    where the record says they are
---@param vpos table  V, now
---@return string action  'materialise' | 'none'
---@return string why
--- `byRoutine` = the caller IS the routine running them, so the "a routine owns this body" guard is
--- about itself and must not fire. The sweep passes nothing and keeps the guard.
function Embodiment.Reconcile(npcId, at, vpos, byRoutine)
    if type(npcId) ~= 'string' or npcId == '' then return 'none', 'no npcId' end
    if type(at) ~= 'table' or type(vpos) ~= 'table' then return 'none', 'no position' end

    -- 2D. The road survey is 2D and a journey carries its DEPARTURE's height on every vertex but the
    -- last, so a dot's z is routinely a hundred metres wrong -- a 3D gap would refuse somebody
    -- standing in the same street on the strength of a number nobody ever measured.
    local dx, dy = (at.x or 0) - (vpos.x or 0), (at.y or 0) - (vpos.y or 0)
    local gap = math.sqrt(dx * dx + dy * dy)

    -- THE CHEAP HALF OF `State` FIRST, AND ONLY IT. `State` is a registry read (free) followed by
    -- BodiesFor -- a GetNPCsAroundObject scan plus a locator read, per row, per second. A dot four
    -- kilometres away should never pay for that scan; somebody we own still answers 'already has a
    -- body', which an arrival reads to walk them in.
    local mine = false
    if D.ownCopyId then
        local okM, m = pcall(D.ownCopyId, npcId)
        mine = (okM and m) and true or false
    end
    if not mine and gap > NEAR_M then return 'none', 'nowhere near V' end

    -- A RELEASE IN FLIGHT IS A DECISION ALREADY TAKEN, and the engine's delete is deferred -- so
    -- without this the sweep hands a body back to somebody `leave` just released. Not covered by the
    -- journey check below: `shed_body` runs BEFORE `set_off`, so there is no journey yet.
    if NCN.ReadReleasing(npcId) then return 'none', 'a release is already in flight' end

    -- A LIVE ROUTINE OWNS THEIR BODY. `travel` sheds it, waits for the engine to finish, then sets
    -- off -- and between those the release has completed, so the pending guard above has already
    -- closed while the trip has not yet started. The sweep filled that gap by handing the body
    -- straight back, and `set_off` then refused with "embodied": the trip cancelled by the thing
    -- meant to be helping it. Whoever is running a routine decides; this only speaks for nobody.
    -- NOT WHEN THE ROUTINE IS THE ONE ASKING. `arrival` IS a routine, so it hit its own guard and
    -- refused to give anybody a body -- "staying a dot: a routine is running them", about itself.
    if D.hasRoutine and not byRoutine then
        local okR, running = pcall(D.hasRoutine, npcId)
        if okR and running == true then return 'none', 'a routine is running them' end
    end

    -- A TRIP IN FLIGHT IS NOT OURS TO INTERRUPT. A commuter is kept virtual on purpose (a trip whose
    -- `goalId` is not 'player') because materialising one mid-route would end the
    -- journey hundreds of metres short. Give them a body here and V gets a statue nobody commands
    -- while the dot walks on without them -- then it is deleted again at 80m.
    if D.isTravelling then
        local okT, moving = pcall(D.isTravelling, npcId)
        if okT and moving == true then return 'none', 'they are mid-journey' end
    end

    local state, known = Embodiment.State(npcId)
    -- UNKNOWN IS NOT A LICENCE TO ACT. Spawning on a guess is how a second body appears beside the
    -- first; releasing on one takes away somebody the world owns.
    if not known then return 'none', 'could not tell whether they have a body' end

    if state == 'world' then
        -- NOT OURS TO PLACE OR REMOVE. The community owns this character's body.
        return 'none', 'the world owns their body'
    end

    if state == 'virtual' and gap <= NEAR_M then
        local indoors, iKnown = Embodiment.NotionallyIndoors(npcId, at)
        if indoors and iKnown and not sameInterior(at, vpos) then
            if not _skipInterior then
                return 'none', 'they are inside a building we cannot enter'
            end
            -- SAID EVERY TIME, because a body appearing where the rule says it should not is a
            -- mystery for whoever reads this log next unless the bypass names itself.
            print(('[NCN][embody] %s: interior gate BYPASSED (debug) -- spawning anyway')
                  :format(tostring(npcId)))
        end
        return 'materialise', ('V is %.0fm away (%s, %ss old)')
                              :format(gap, tostring(at.src or '?'), tostring(at.ageS or '?'))
    end

    -- A BODY OF OURS FAR FROM V IS THE DLL'S TO RELEASE (Natives_Presence.cpp), with these guards
    -- ported: world/Presence.cpp ShouldRelease.
    return 'none', (state == 'ours') and 'already has a body' or 'already a dot'
end

-- THE SWEEP IS THE DLL'S (Natives_Presence.cpp, npc-journey-legs.md step 5c): a wanted dot near V gets
-- a body there, a few a tick, and a body of ours far from V goes back to a dot. Reconcile and
-- Materialise stay for a routine that asks about its own person (RoutineMove's arrival).

--- Stop waiting -- the world went away under it.
-- `wanted` GOES WITH THEM. It is a list of people we asked for in a world that is now gone; carried
-- across, it would spawn the last session's guests into the next one the moment V walked near their
-- stored position -- which is the shape of the bug the request gate was added to stop.
function Embodiment.Forget()
    pending = {}
    NCN.WritePresenceReset()
end

return Embodiment
