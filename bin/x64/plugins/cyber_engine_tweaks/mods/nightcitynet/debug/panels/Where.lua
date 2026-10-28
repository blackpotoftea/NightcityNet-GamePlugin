--[[
panels/Where.lua -- where is an NPC, can they walk there, and where are they while UNSPAWNED.

A spawn point can be ON the navmesh and still unreachable, and an NPC the game has streamed out
still has a position. Both questions are asked here.
]]

local Where = {}

local Ui = require('debug/Ui')
local S = Ui.S
local section = Ui.section
local help = Ui.help
-- The long-form notes live on a hover `(?)` now -- see Ui.tip. help() is for the one line that says
-- what a control is FOR; anything longer costs a line of panel per line of text, permanently.
local tip = Ui.tip
local Bridge = require('debug/Bridge')
local _pending = Bridge.pending

-- The two levers on the indoor arrival. `furthest` is a TEST lever: the garage lift is the nearest in
-- the one flat measured so far, so "nearest" and "the lift a visitor would use" cannot be told apart
-- from a single building. Stopping at the door is what a visitor who has not been invited in does.
local _flatLiftPick   = 'nearest'
local _flatStopAtDoor = true
local Probe = require('debug/Probe')
local probeWrite = Probe.Write

local _AIControl, _NCN, _Bodies, _locationProbe

local _locRef   = '#panam'
local _locEntry = 'panam'
local _summonPhase = 'default'   -- CDPR's own idle slot; the only phase we ever write
-- Johnny's spawn moved to panels/Johnny.lua -- he is an exception to this machinery rather than a
-- case of it (his own record, his own effect palette), and fifteen Johnny-only buttons do not
-- belong in front of somebody looking for a crowd extra.
-- A PIN AND A BODY ARE NOT THE SAME REACH, which is why the spawn button below is a measurement and
-- not just a convenience. A pin is drawn by the map from a coordinate and works at any distance; a
-- body has to STREAM IN, and 60 m is the only figure anybody has trusted (Locator's
-- MATERIALISE_DIST) -- assumed, never measured. The slider now drives both, so the log finally says
-- which distances actually place a body.
local _rsDist   = 150            -- road-spawn distance: 3/4 of the ~200m streaming edge
local _rsLast               -- the last pick, so the panel shows it without re-rolling a new one
local _rsPoll               -- the live "did the copy stream in" Cron id; one at a time
local _fixRows = {}              -- EntityLocator rows, rendered by Draw (plain strings only)
-- One row per key the locator can answer for, sorted by distance from V. `src` is the column that
-- matters: it says whether the coordinate is a live read, a sighting, or an authored guess.
local function fixList()
    _fixRows = {}
    local function panel(s) _fixRows[#_fixRows + 1] = tostring(s) end
    if not (_NCN and _NCN.LocatorAll) then panel('locator natives missing') return end

    local t = require('NCNNatives').GameSeconds()
    local vp
    pcall(function() vp = Game.GetPlayer():GetWorldPosition() end)
    local rows = require('NCNNatives').LocatorRows(vp)

    -- The calendar beside the raw clock, so a wrong anchor or a dead stamp shows here.
    local date = require('NCNNatives').CalendarDate()
    local day = (date and date.known) and date.long or ('no date: ' .. tostring(date and date.why or 'clock unwired'))
    local hdr = ('locator: %s   (t=%ds  %s)'):format(_NCN.LocatorStatus(), math.floor(t), day)
    panel(hdr)
    panel(('  %-26s %-10s %-7s %8s %-26s %s'):format('key', 'src', 'body', 'age', 'x,y,z', 'from V'))

    local out = { '', '=== ' .. hdr .. ' ===' }
    for i, r in ipairs(rows) do
        -- An authored guess has no asOf, so its age is meaningless rather than zero -- say so.
        local age = (r.src == 'schedule') and '-' or ('%.0fs'):format(r.ageS or 0)
        -- WHOSE BODY answered. "panam  live  57m" is unreadable without it: her, or the copy we
        -- spawned? Blank for anything that did not come from a live body.
        local s = ('  %-26s %-10s %-7s %8s %-26s %s'):format(
            tostring(r.key), tostring(r.src), r.body or '-', age,
            ('%.0f,%.0f,%.0f'):format(r.x or 0, r.y or 0, r.z or 0),
            r.dist and ('%.0fm'):format(r.dist) or '?')
        out[#out + 1] = s
        if i <= 14 then panel(s) end
    end
    if #rows > 14 then panel(('  ...(+%d more in probe.log)'):format(#rows - 14)) end
    if #rows == 0 then panel('  (nothing -- no schedule loaded and nothing observed)') end
    probeWrite(out)
    print('[NCN] ' .. hdr)
end

-- Feed the locator what the engine can currently see, then re-list. This is what makes the panel
-- self-demonstrating: the streamed-in rows flip schedule -> live, and decay back to last_seen once
-- past the TTL without anyone touching them again.
local function fixObserveVisible()
    -- SEEN vs TRACKED is the number that matters: a busy street is ~115 bodies and about three of
    -- them have an identity that outlives the session. The gap is the durability gate working.
    -- The ms split says whether this can ever go on a timer.
    local r, why = require('NCNNatives').WriteLocatorSweep()
    if type(r) ~= 'table' then
        print('[NCN][locator] the sweep did not run -- ' .. tostring(why))
    else
        print(('[NCN][locator] %d bodies around V, %d trackable, %d taken  '
               .. '(query %.1f + scan %.1f + write %.1f ms;  %d id misses, %d cached;  %d duplicate bodies)')
              :format(r.seen or 0, r.tracked or 0, r.took or 0, (tonumber(r.usQuery) or 0) / 1000.0,
                      r.msScan or 0, r.msWrite or 0, r.idMisses or 0, r.cached or 0, r.dupes or 0))
    end
    fixList()
end

-- Start a walk from wherever the locator currently places them to wherever V is standing. The
-- distance is the point: from the Aldecaldo camp this is kilometres, so the dot should take real
-- minutes and be watchable the whole way.
local function fixSendHere(key, fastS)
    local player
    pcall(function() player = Game.GetPlayer() end)
    if not IsDefined(player) then return end
    local okV, vpos = pcall(player.GetWorldPosition, player)
    if not okV or not vpos then return end

    local from = _NCN.LocatorLocate(key, _NCN.GameSeconds())
    -- GAME seconds when fast: a duration the router keeps, not a pace over the straight line.
    local ok, why = _NCN.TravelSendTo(key, vpos, { arriveInS = fastS and math.max(1.0, fastS) or nil })
    if not ok then
        print('[NCN][locator] ' .. key .. ' is not going anywhere: ' .. tostring(why))
        return
    end
    local j = _NCN.LocatorJourney(key)
    local mins = j and ((j.eta - j.departT) / 60.0) or 0
    print(('[NCN][locator] %s set off from %s (%.0f,%.0f) -- ETA %.1f game-minutes')
          :format(key, tostring(from and from.src or '?'),
                  from and from.x or 0, from and from.y or 0, mins))
    fixList()
end

-- WHAT DOES V OWN: the garage is the durable half of a vehicle key (`veh:v:<record>`). NCN.ReadGarage.
local function fixGarage()
    _fixRows = {}
    local function panel(s) _fixRows[#_fixRows + 1] = tostring(s) end

    local NCN = _NCN or require('NCNNatives')
    local allR, allWhy = NCN.ReadGarage(false)
    local unR, unWhy = NCN.ReadGarage(true)
    if not allR then panel('  catalogue not read: ' .. tostring(allWhy)) end
    if not unR then panel('  owned not read: ' .. tostring(unWhy)) end
    local all = allR and allR.cars or {}
    local unlocked = unR and unR.cars or {}

    -- BY RECORD, NOT BY NAME. Six catalogue entries share the name "Turbo", so a name-keyed lookup
    -- marked every one of them owned the moment V owned any -- which is how this panel first claimed
    -- V owned cars they do not have.
    local have = {}
    for _, v in ipairs(unlocked) do have[v.record] = true end

    local hdr = ('garage: %d in the catalogue, %d OWNED'):format(#all, #unlocked)
    panel(hdr)

    -- V'S CARS FIRST and in full: the catalogue is 620 rows of things V does not own, and the only
    -- rows this feature will ever track are these.
    local out = { '', '=== ' .. hdr .. ' ===', '--- OWNED ---' }
    for _, v in ipairs(unlocked) do
        local s = ('  %-22s %s'):format(v.name, v.record)
        panel(s); out[#out + 1] = s
    end
    out[#out + 1] = '--- CATALOGUE (not owned) ---'
    local shown = 0
    for _, v in ipairs(all) do
        if not have[v.record] then
            out[#out + 1] = ('  %-22s %s'):format(v.name, v.record)
            shown = shown + 1
        end
    end
    panel(('  ...and %d catalogue entries V does not own (probe.log)'):format(shown))

    -- The one V is sitting in, which is the other end of the same question: a car we can see NOW is
    -- what makes a parked-car sighting possible later.
    local m = NCN.ReadMount('')
    if m and m.mounted == true then
        local line = ('  in vehicle now: %s (%s, %s)'):format(tostring(m.name or '?'),
                     m.car ~= '' and m.car or 'a car we cannot name', tostring(m.seat))
        panel(line); out[#out + 1] = line
    end
    probeWrite(out)
    print('[NCN][veh] ' .. hdr)
end

-- ---------------------------------------------------------------------------
-- PATHING TEST -- is there an NPC-walkable path between two points?
--
-- The summon/follow work needs this: a spawn point can be ON the navmesh yet UNREACHABLE (behind a
-- locked door, across a gap), and only a path query tells the two apart. Capture A and B, then ask.
-- Runs on the game thread via _pending; Draw only reads _path (see the THREADING note in the header).
--
-- API verified against core/systems/navigationSystem.swift + cyberpunk/ai/aiNavigationSystem.swift:
--   NavigationSystem:FindPointInSphereOnlyHumanNavmesh(c, r, NavGenAgentSize.Human, false)
--       -> NavigationFindPointResult { status: worldNavigationRequestStatus, point: Vector4 }
--   NavigationSystem:CalculatePathOnlyHumanNavmesh(a, b, NavGenAgentSize.Human, tolerance)
--       -> ref<NavigationPath> { path: [Vector4], CalculateLength() }  (null / empty => no path)
--   Per-NPC ("can THIS npc walk it"): AINavigationSystem:CalculatePathForCharacter(a, b, tol, npc)
--       + FindPointInSphereForCharacter(c, r, npc).
-- ---------------------------------------------------------------------------
local _path = { a = nil, b = nil, lines = { 'set A and B, then Test' } }

local function pathVec(v)
    if not v then return '(unset)' end
    return string.format('%.1f, %.1f, %.1f', v.x, v.y, v.z)
end

local function pathNavStatus(st)
    if st == worldNavigationRequestStatus.OK then return 'OK' end
    if st == worldNavigationRequestStatus.InvalidStartingPosition then return 'InvalidStartingPosition' end
    if st == worldNavigationRequestStatus.InvalidEndPosition then return 'InvalidEndPosition' end
    if st == worldNavigationRequestStatus.OtherError then return 'OtherError' end
    return tostring(st)
end

-- Capture a point into _path[slot] ('a' or 'b'). src: 'player' = V's feet, 'npc' = the aimed NPC.
-- Game-thread only (GetPlayer/GetWorldPosition): call from a _pending closure, never Draw.
local function pathCapture(slot, src)
    local pos
    if src == 'npc' then
        local npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
        if not IsDefined(npc) then print('[NCN][path] capture ' .. slot .. ': aim at an NPC first'); return end
        pcall(function() pos = npc:GetWorldPosition() end)
    else
        local pl = Game.GetPlayer()
        if IsDefined(pl) then pcall(function() pos = pl:GetWorldPosition() end) end
    end
    if pos then
        _path[slot] = pos
        print(string.format('[NCN][path] %s = (%s)  [%s]', slot:upper(), pathVec(pos), src))
    else
        print('[NCN][path] capture ' .. slot .. ': no position')
    end
end

-- byNpc=false: generic Human navmesh (the classic OnlyHumanNavmesh query).
-- byNpc=true : the LOOKED-AT NPC's own agent (ForCharacter) -- the true "can THIS npc walk it".
-- Game-thread only; enqueue from Draw.
local function pathRunTest(byNpc)
    local out = {}
    local function say(s) out[#out + 1] = s; print('[NCN][path] ' .. s) end

    local a, b = _path.a, _path.b
    if not a or not b then _path.lines = { 'set BOTH A and B first' }; print('[NCN][path] set BOTH A and B first'); return end

    local npc
    if byNpc then
        npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
        if not IsDefined(npc) then
            _path.lines = { 'byNPC mode: aim at an NPC first' }
            print('[NCN][path] byNPC mode: aim at an NPC first'); return
        end
    end

    say(string.format('A=(%s)  B=(%s)  mode=%s', pathVec(a), pathVec(b), byNpc and 'aimed NPC agent' or 'human navmesh'))

    local nav
    local okNav = pcall(function() nav = byNpc and Game.GetAINavigationSystem() or Game.GetNavigationSystem() end)
    if not okNav or not nav then say('no navigation system'); _path.lines = out; return end

    -- 1) snap each endpoint to the navmesh -- a bad path result may just be a bad point.
    local function snap(p, label)
        local ok, r = pcall(function()
            if byNpc then return nav:FindPointInSphereForCharacter(p, 2.0, npc) end
            return nav:FindPointInSphereOnlyHumanNavmesh(p, 2.0, NavGenAgentSize.Human, false)
        end)
        if ok and r then
            local onNav = (r.status == worldNavigationRequestStatus.OK)
            say(string.format('%s on navmesh: %s (%s)', label, tostring(onNav), pathNavStatus(r.status)))
            return onNav
        end
        say(label .. ' snap ERROR: ' .. tostring(r))
        return false
    end
    local aOk = snap(a, 'A')
    local bOk = snap(b, 'B')

    -- 2) the actual question.
    local ok, path = pcall(function()
        if byNpc then return nav:CalculatePathForCharacter(a, b, 0.5, npc) end
        return nav:CalculatePathOnlyHumanNavmesh(a, b, NavGenAgentSize.Human, 0.5)
    end)
    if not ok then
        say('CalculatePath ERROR: ' .. tostring(path))
    elseif IsDefined(path) then
        local n = 0;   pcall(function() n = #path.path end)
        local len = 0; pcall(function() len = path:CalculateLength() end)
        if n > 0 then say(string.format('WALKABLE -- %d waypoints, %.1fm', n, len))
        else say('NOT walkable -- path object returned but 0 waypoints') end
    else
        say('NOT walkable -- no path (endpoints not connected on the navmesh)')
    end

    if not aOk or not bOk then say('NOTE: an endpoint is OFF the navmesh -- fix the point, then a "no path" is real') end
    _path.lines = out
end

function Where.DrawPathing()

    if section('Pathing (navmesh walkability)',
               'Is there an NPC-walkable path between two points? Capture A and B, then Test.') then
        -- Draw only READS _path and enqueues; every nav query runs in Tick (game thread).
        ImGui.Text('  A: ' .. pathVec(_path.a))
        ImGui.SameLine()
        if ImGui.Button('A <- player##path', 0, 0) then _pending[#_pending + 1] = function() pathCapture('a', 'player') end end
        ImGui.SameLine()
        if ImGui.Button('A <- aimed NPC##path', 0, 0) then _pending[#_pending + 1] = function() pathCapture('a', 'npc') end end

        ImGui.Text('  B: ' .. pathVec(_path.b))
        ImGui.SameLine()
        if ImGui.Button('B <- player##path', 0, 0) then _pending[#_pending + 1] = function() pathCapture('b', 'player') end end
        ImGui.SameLine()
        if ImGui.Button('B <- aimed NPC##path', 0, 0) then _pending[#_pending + 1] = function() pathCapture('b', 'npc') end end

        ImGui.Separator()
        if ImGui.Button('Test (human navmesh)##path', 0, 0) then
            _pending[#_pending + 1] = function() pathRunTest(false) end
        end
        ImGui.SameLine()
        if ImGui.Button('Test (aimed NPC)##path', 0, 0) then
            _pending[#_pending + 1] = function() pathRunTest(true) end
        end
        ImGui.SameLine()
        if ImGui.Button('Swap A/B##path', 0, 0) then
            _pending[#_pending + 1] = function() _path.a, _path.b = _path.b, _path.a end
        end
        help("human navmesh = generic Human agent; aimed NPC = that NPC's own agent (CalculatePathForCharacter).")
        help('Walk to a spot and capture it, or grab the aimed NPC. Snap to navmesh runs first: an')
        help('  endpoint OFF the navmesh makes any path verdict meaningless.')

        -- SEE THE ROUTE, not just the verdict. "no walkable route" is a word; the waypoints are the
        -- evidence, and WHERE THE LINE STOPS is the diagnosis -- a path that climbs away from V is a
        -- different problem from one that never leaves the start.
        ImGui.Separator()
        if ImGui.Button('Draw A->B on the map##path', 0, 0) then
            _pending[#_pending + 1] = function()
                if not (_path.a and _path.b) then print('[NCN][navpath] set BOTH A and B first') return end
                local t, why = require('NCNNatives').ShowNavPath(_path.a, _path.b)
                if not t then print('[NCN][navpath] ' .. tostring(why)) end
            end
        end
        ImGui.SameLine()
        if ImGui.Button('V -> nearest road##path', 0, 0) then
            _pending[#_pending + 1] = function()
                local t, why = require('NCNNatives').ShowNearestRoad()
                if not t then print('[NCN][navpath] ' .. tostring(why)) end
            end
        end
        -- "Where would she spawn?" USED TO LIVE HERE and does not any more -- it is in the
        -- EntityLocator section, beside "Panam: come here", because that is where the arrival is
        -- driven from. A debug tool in a section its user never opens is a tool that does not exist.
        --
        -- NEVER SameLine AFTER help(). It renders a TextDisabled widget, so the next SameLine welds
        -- the following button onto the HELP LINE instead of the button row above it -- which is how
        -- "All roads near V" ended up sitting on a sentence. Help text closes a row; it never starts
        -- one.
        if ImGui.Button('All roads near V##path', 0, 0) then
            _pending[#_pending + 1] = function()
                local t, why = require('NCNNatives').ShowRoadsNear(60.0)
                if not t then print('[NCN][navpath] ' .. tostring(why)) end
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Clear route##path', 0, 0) then
            _pending[#_pending + 1] = function()
                print(('[NCN][navpath] %s markers cleared'):format(tostring(require('NCNNatives').DropNavMarkers())))
            end
        end
        help('"Where would she spawn?" marks where the arrival WOULD put her, and pins EVERY')
        help('  candidate bearing with its height, so a refusal is a place you can go and stand on.')
        help('Drops one map marker per waypoint, numbered along the route, plus END. The road height')
        help('  is read on ITS OWN deck, so a street above or below V is placed where it really is.')

        ImGui.Separator()
        for _, ln in ipairs(_path.lines or {}) do ImGui.Text('  ' .. ln) end
    end
end
-- The roof check's rays, cast by the DLL. Draw only reads; the cast runs from _pending.
local _cover = { 'cast over V, or aim at an NPC first' }

local function coverRow(r)
    if type(r) ~= 'table' then return '?' end
    local verdict = (r.known ~= true) and ('unknown -- ' .. tostring(r.why)) or (r.covered and 'covered' or 'open')
    local roof = r.height and ('  roof %.1fm %s \'%s\''):format(r.height, tostring(r.group), tostring(r.material)) or ''
    local from = tonumber(r.fromV) and ('  %.0fm from V'):format(r.fromV) or ''
    local cost = tonumber(r.us) and ('  %dus'):format(r.us) or ''
    return ('%s: %s, %d/%d hit%s%s%s'):format(tostring(r.id), verdict, r.hits or 0, r.valid or 0, roof, from, cost)
end

local function coverProbe(withNpc)
    local eid = ''
    if withNpc then
        local npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
        eid = require('identity/Eid').Of(npc) or ''
        if eid == '' then _cover = { 'aim at an NPC first' }; return end
    end
    local res, why = _NCN.CoverProbe(eid)
    if not res then _cover = { 'probe failed: ' .. tostring(why) }; print('[NCN][cover] ' .. tostring(why)); return end
    local lines = {}
    if res.why then lines[#lines + 1] = 'no cast: ' .. tostring(res.why) end
    if res.player then lines[#lines + 1] = 'V: ' .. tostring(res.player) end
    if res.body then lines[#lines + 1] = 'NPC: ' .. tostring(res.body) end
    for _, r in ipairs(res.rows or {}) do lines[#lines + 1] = coverRow(r) end
    for _, l in ipairs(lines) do print('[NCN][cover] ' .. l) end
    _cover = lines
end

function Where.DrawCover()
    if section('Roof over V / NPC (overhead cover)',
               'Five rays straight up. Every ray is in nightcitynet-brain.log under [cover].') then
        if ImGui.Button('Cast over V##cover', 0, 0) then _pending[#_pending + 1] = function() coverProbe(false) end end
        ImGui.SameLine()
        if ImGui.Button('Cast over V + aimed NPC##cover', 0, 0) then _pending[#_pending + 1] = function() coverProbe(true) end end
        ImGui.SameLine()
        if ImGui.Button('Tick status##cover', 0, 0) then
            _pending[#_pending + 1] = function()
                local st, why = _NCN.CoverStatus()
                if not st then _cover = { 'status failed: ' .. tostring(why) }; return end
                local lines = { ('tick=%s sweeps=%s rays=%s%s'):format(tostring(st.tick), tostring(st.sweeps),
                    tostring(st.rays), st.why and ('  why: ' .. tostring(st.why)) or '') }
                -- What it costs, per caller: the turn read is on the prompt's path, the tick every 250 ms.
                for _, who in ipairs({ 'turn', 'tick', 'probe' }) do
                    local c = type(st.cost) == 'table' and st.cost[who] or nil
                    if type(c) == 'table' then
                        lines[#lines + 1] = ('cost %-5s %s casts, avg %sus, max %sus, last %sus'):format(who,
                            tostring(c.casts), tostring(c.avgUs), tostring(c.maxUs), tostring(c.lastUs))
                    end
                end
                for id, r in pairs(st.rows or {}) do
                    r.id = id
                    lines[#lines + 1] = coverRow(r) .. ('  age %.1fs'):format((tonumber(r.ageMs) or 0) / 1000)
                end
                for _, l in ipairs(lines) do print('[NCN][cover] ' .. l) end
                _cover = lines
            end
        end
        help('Stand somewhere, cast, read the verdict. Material names come straight from the engine.')
        ImGui.Separator()
        for _, l in ipairs(_cover) do ImGui.Text('  ' .. l) end
    end
end

function Where.DrawUnspawned()
    -- LOCPROBE: where is a named NPC when she is NOT spawned?
    --
    -- Panam is a singleton the quest system MOVES (docs/research/npc-identity-and-location.md):
    -- ONE community entry, 166 phases, and she only exists as a puppet when a quest activates her
    -- AND the player is inside a distance gate. So "where is Panam" cannot be answered by looking
    -- for her entity -- most of the time there is not one. The game answers it for itself through
    -- the SAVE-PERSISTED stub PS, and the probe walks that vanilla chain, printing every link so a
    -- broken CET binding is visible in the log rather than a silent nil.
    if section('Probes: where is an NPC while UNSPAWNED?',
               'Panam only exists as a body when a quest spawns her. Her POSITION is saved anyway -- read it.') then
        ImGui.SetNextItemWidth(S(140))
        _locRef = ImGui.InputText('node ref##ncn_locref', _locRef or '#panam', 64)
        ImGui.SameLine()
        ImGui.SetNextItemWidth(S(120))
        _locEntry = ImGui.InputText('entry##ncn_locentry', _locEntry or 'panam', 64)
        ImGui.SameLine()
        if ImGui.Button('Find (unspawned)', 0, 0) and _locationProbe then
            local ref, entry = _locRef, _locEntry
            _pending[#_pending + 1] = function() _locationProbe.Run(ref, entry) end
        end
        help('UNSPAWNED route. Steps 1-3 are PROVEN: the spawner EntityID derived live from #panam')
        help('  is 11284313788165891607 — exactly the community id extracted from the archives.')
        help('  GetFixedEntityIdsFromSpawnerEntityID returns EMPTY while she is not spawned, which')
        help('  is why the button below exists.')

        ImGui.Separator()
        -- THE EXPERIMENT THAT ACTUALLY SETTLES IT.
        --
        -- The unspawned route hands us entityLocalPosition with nothing to check it against --
        -- we would be staring at three numbers guessing whether they are world-space. "Compare
        -- it to the camp spot" only works if she happens to be STANDING on her authored spot; if
        -- she is anywhere else a mismatch tells us nothing (is the field local, or has she just
        -- moved?). That is a coin flip with extra steps, not an experiment.
        --
        -- With her SPAWNED we have GROUND TRUTH -- the entity's real world position -- so the
        -- probe computes the delta and states the conclusion instead of leaving it to the eye.
        if ImGui.Button('Find (spawned, in front)', 0, 0) and _locationProbe then
            _pending[#_pending + 1] = function()
                local npc = _Bodies and _Bodies.LastAimed
                            and _Bodies.LastAimed()
                _locationProbe.RunOnNpc(npc)
            end
        end
        help('PROVEN: entityLocalPosition IS world space (delta 0.00 against her real position).')
        help('  Her EntityID is dynamic/TRANSIENT (10634) — not save-stable, so voiceTag stays the key.')

        ImGui.Separator()
        -- The community route. RunOnNpc proved the POSITION mechanism, but the Panam it measured
        -- was a SCENE-spawned actor (stub spawnerID = her own id, entryName EMPTY) -- not the
        -- community singleton. So the spawner never created her, and that is why the fixed-id
        -- lookup came back empty. Ask the COMMUNITY instead. Same wrapper carries
        -- SetCommunityPhase, which is the SUMMON lever (doc §8.4 option B).
        if ImGui.Button('Community info', 0, 0) and _locationProbe
           and _locationProbe.RunCommunity then
            local ref = _locRef
            _pending[#_pending + 1] = function() _locationProbe.RunCommunity(ref) end
        end
        ImGui.SameLine()
        -- WHERE IS SHE -- all of her. A named character is not ONE body:
        --   the community singleton (what we summon), a SCENE-minted copy (mq055's apartment
        --   Panam -- proven: empty stub entryName, transient EntityID), the holocall projection.
        -- Borrowing stops us fighting the quest over the COMMUNITY body. It does NOT stop a scene
        -- minting its own. So this asks the community AND scans the world, and shouts if it finds
        -- more than one.
        if ImGui.Button('Where is she? (all copies)', 0, 0) and _locationProbe and _locationProbe.WhereIs then
            local ref, entry = _locRef, _locEntry
            _pending[#_pending + 1] = function() _locationProbe.WhereIs(ref, entry) end
        end
        ImGui.SameLine()
        -- Every spawn spot she has, and how many resolve to a position RIGHT NOW (= streamed).
        -- The "visible" count is exactly whether the nearest-authored-spot fallback can work here.
        if ImGui.Button('List spawn spots', 0, 0) and _locationProbe and _locationProbe.SpotDump then
            local ref, entry = _locRef, _locEntry
            _pending[#_pending + 1] = function() _locationProbe.SpotDump(ref, entry) end
        end
        ImGui.SameLine()
        -- SPAWN-DISTANCE TEST: SetCommunityPhase to the nearest resolvable spot. Then WhereIs.
        -- "resolves" (wide range) != "spawns a body" (tighter presence gate) -- this finds the gate.
        if ImGui.Button('Summon at nearest spot (writes!)', 0, 0)
           and _locationProbe and _locationProbe.SummonNearest then
            local ref, entry = _locRef, _locEntry
            _pending[#_pending + 1] = function() _locationProbe.SummonNearest(ref, entry) end
        end
        help('List spawn spots: every authored spawn point across ALL her phases, deduped, with how')
        help('  many resolve to a position now (streamed) vs off-map — and the nearest to V.')
        help('Summon at nearest spot: List first, then this SetCommunityPhases to the nearest')
        help('  resolvable spot. Press WhereIs after — did a body appear? That is the spawn-gate test.')

        help('Asks Codeware\'s WorldStateSystem for the #panam COMMUNITY: is it active, what phases')
        help('  does it have, and which EntityIDs does it own — then reads each one\'s persisted')
        help('  position. Read-only: it does not activate or move anybody.')

        ImGui.Separator()
        -- COPY PATH (fast-travel-follow). The real singleton cannot be placed at an arbitrary point
        -- (docs/research/singleton-arbitrary-spawn.md), so spawn a FRESH-id copy at V via Codeware's
        -- DynamicEntitySystem: transient (gone on save/load), tagged so we can delete exactly ours.
        -- Identity stays "panam" because everything keys on voiceTag, not EntityID.
        if ImGui.Button('Spawn Panam copy near V (follows)', 0, 0)
           and _AIControl and _AIControl.SpawnCopyNearV then
            local entry = _locEntry
            _pending[#_pending + 1] = function() _AIControl.SpawnCopyNearV(entry) end
        end
        ImGui.SameLine()
        if ImGui.Button('Unsummon copy (glitch)', 0, 0) and _NCN then
            local entry = _locEntry
            _pending[#_pending + 1] = function() _NCN.UnsummonCopy(entry) end
        end
        ImGui.SameLine()
        if ImGui.Button('Test glitch', 0, 0) and _AIControl and _AIControl.PlayTransitionGlitch then
            _pending[#_pending + 1] = function() _AIControl.PlayTransitionGlitch(0.7) end
        end
        help('Spawn copy: a fresh-id Panam ~2 m in front of V that follows, popped in BEHIND the')
        help('  transition glitch. Not the singleton -- a copy by EntityID, but "panam" to voice/memory/AI.')
        help('Unsummon copy (glitch): deletes ours behind the same glitch. Test glitch: fires it alone.')

        -- Her car's spawn moved to panels/Vehicle.lua with every other vehicle we put in the world.

        ImGui.Separator()
        -- THE ONLY THING IN THIS PANEL THAT WRITES TO GAME STATE.
        --
        -- Borrow the singleton (research doc §8.4 B) rather than spawn a second Panam: the quest
        -- system never ASKS for her, it just takes, so the hand-back is automatic and
        -- double-Panam is impossible by construction. We only ever write the IDLE phase --
        -- `default` is CDPR's own "no quest wants her" slot, confirmed live as a real phase name
        -- — so we are writing the slot the game itself writes when it has nothing for her.
        --
        -- Release is right next to it because "lose every tie" is the design, not an afterthought:
        -- if a quest wants her, we let go, and the quest always wins.
        _summonPhase = _summonPhase or 'default'
        ImGui.SetNextItemWidth(S(140))
        _summonPhase = ImGui.InputText('phase##ncn_summon', _summonPhase, 64)
        ImGui.SameLine()
        if ImGui.Button('Summon here (writes!)', 0, 0) and _locationProbe and _locationProbe.Summon then
            local ref, entry, ph = _locRef, _locEntry, _summonPhase
            _pending[#_pending + 1] = function() _locationProbe.Summon(ref, entry, ph) end
        end
        ImGui.SameLine()
        if ImGui.Button('Clear probe log', 0, 0) and _locationProbe and _locationProbe.ClearLog then
            _pending[#_pending + 1] = function() _locationProbe.ClearLog() end
        end
        ImGui.SameLine()
        -- CAN WE ADD A PHASE AT RUNTIME? SetCommunityPhase can only pick from the 166 CDPR
        -- authored. If we can ADD one, we can put her anywhere -- and the engine's OWN schedule
        -- opens up: communityPhaseTimePeriod carries { hour, spotNodeRefs }, hourly, so a
        -- day's routine is DATA in one phase rather than a clock we run ourselves.
        --
        -- PhaseRead is read-only. PhaseAdd writes: it appends a phase called "ncn_test" whose
        -- spot is COPIED from default_newcamp, then activates it. If she appears at the camp via
        -- OUR phase name, runtime phase addition works -- and we proved it without needing a new
        -- spot node, which keeps the two unknowns separate.
        if ImGui.Button('Read phases', 0, 0) and _locationProbe and _locationProbe.PhaseProbe then
            local ref, entry = _locRef, _locEntry
            _pending[#_pending + 1] = function() _locationProbe.PhaseProbe(ref, entry, false) end
        end
        ImGui.SameLine()
        if ImGui.Button('Add phase (writes!)', 0, 0) and _locationProbe and _locationProbe.PhaseProbe then
            local ref, entry = _locRef, _locEntry
            _pending[#_pending + 1] = function() _locationProbe.PhaseProbe(ref, entry, true) end
        end
        ImGui.SameLine()
        if ImGui.Button('Release (undo summon)', 0, 0) and _locationProbe and _locationProbe.Release then
            local ref, entry = _locRef, _locEntry
            _pending[#_pending + 1] = function() _locationProbe.Release(ref, entry) end
        end
        help('SAVE FIRST. SetCommunityPhase + ActivateCommunity on the #panam community entry.')
        help('  Release = ResetCommunity: puts it back the way the game had it.')
        help('  She still has to STREAM IN, and vanilla gates her presence on player distance —')
        help('  so activating her far away may not produce a body until you go to the phase spot.')
    end
end
function Where.DrawLocator()
    -- =========================================================================================
    -- WHERE IS EVERYONE (EntityLocator). The section above asks about ONE unspawned NPC through
    -- the community system; this asks the locator about ALL of them, and every answer carries
    -- the rung it came from. Nothing feeds the locator automatically yet -- that is what the
    -- Observe button is for, and what this panel exists to judge.
    -- =========================================================================================
    if section('NPC world location (EntityLocator)',
               'Where is everyone, and how do we know: live read / sighting / authored guess.',
               true) then
        if ImGui.Button('Where is everyone?', 0, 0) then
            _pending[#_pending + 1] = fixList
        end
        ImGui.SameLine()
        if ImGui.Button('Observe what V can see', 0, 0) then
            _pending[#_pending + 1] = fixObserveVisible
        end
        ImGui.SameLine()
        if ImGui.Button('Forget sightings', 0, 0) then
            _pending[#_pending + 1] = function()
                if _NCN and _NCN.LocatorClear then _NCN.LocatorClear() end
                fixList()
            end
        end

        -- SEND SOMEBODY WHO IS NOT LOADED. Panam starts from wherever the locator places her --
        -- her camp, if nothing has been observed -- and walks. Nothing simulates the walk: the
        -- dot is a function of the clock, and the 1Hz tick only watches for arrival.
        if ImGui.Button('Panam: come here (~10s)', 0, 0) then
            -- 80 GAME seconds, which is roughly ten real ones -- the world clock runs several
            -- times faster than the wall. The walking-pace version is the one below.
            _pending[#_pending + 1] = function() fixSendHere('panam', 80.0) end
        end
        ImGui.SameLine()
        if ImGui.Button('Panam: walk here (real pace)', 0, 0) then
            _pending[#_pending + 1] = function() fixSendHere('panam') end
        end
        -- A NEW ROW. Five buttons on one SameLine run does not fit: ImGui clips the overflow off the
        -- window edge, where it is invisible AND unclickable AND silent. That already cost a session
        -- once this week -- see the note on "Where would she spawn?" in DrawPathing.
        --
        -- THE SAME ARRIVAL WITH A CAR IN THE MIDDLE: a trip to V by car (walk, drive, walk).
        if ImGui.Button('Panam: drive here', 0, 0) then
            _pending[#_pending + 1] = function()
                require('npc/Arrive').ByCar('panam', function(ok, why)
                    if not ok then print('[NCN][arrive] did not start: ' .. tostring(why)) end
                end)
            end
        end
        ImGui.SameLine()
        if ImGui.Button("V's garage", 0, 0) then
            _pending[#_pending + 1] = fixGarage
        end
        -- WHAT IS HAPPENING RIGHT NOW, in one line. An arrival is four things in sequence (travel,
        -- place, drive, approach) and until this existed the only way to know which one you were in
        -- was to read the log while it scrolled. Draw-safe: both calls are plain table reads.
        -- WHAT IS HAPPENING RIGHT NOW, from ONE read. This used to ask two modules and guess which
        -- answer outranked the other, and the Stop beside it had to call both cancels plus the
        -- locator -- with a comment explaining why, which is the tell that the seam was wrong rather
        -- than the panel. npc/Arrive owns "is anybody arriving" now.
        do
            local line
            pcall(function() line = require('npc/Arrive').Describe() end)
            ImGui.Text('  ' .. tostring(line or 'arrival state unavailable'))
            ImGui.SameLine()
            if ImGui.Button('Stop arrival##loc', 0, 0) then
                _pending[#_pending + 1] = function()
                    require('npc/Arrive').Cancel('stopped from the panel')
                end
            end
        end

        -- ARRIVE AT THE FLAT. The third arrival mode: when V is indoors, somebody cannot walk in off
        -- a street or be driven to a kerb -- they have to come out of the lift and along the hall.
        --
        -- IT IS A PROBE TODAY, under the name it will keep. Every piece except one is already built
        -- (NCN.ReadHome for "is V in a flat", SpawnCopyNearV{at} for the placement, CheckPathTo
        -- for the route, a trip on the mover for the walk) -- the missing piece is WHERE THE LIFT IS,
        -- and nothing in the game answers that directly. Device scanning is measured dead: 0 hits in
        -- a room full of them.
        --
        -- So this reports what the engine actually has here rather than assuming a class name. The
        -- sector hook already walks every node and discards all but the AI spots; NodeClassesNear
        -- reports what the rest of them ARE. Stand in the flat, press it, read the list, and the
        -- filter becomes a fact instead of a guess.
        -- WHAT IS AROUND ME -- the discovery tool, and the only one here that needs nothing named
        -- first. Everything else in this panel matches something a person already identified from an
        -- inspector; this one reads the room back in its own words.
        if ImGui.Button('What is around me?##loc', 0, 0) then
            _pending[#_pending + 1] = function()
                local pv
                pcall(function() pv = Game.GetPlayer():GetWorldPosition() end)
                if not pv then print('[NCN][what] no player position') return end
                local res = _NCN and _NCN.NodeCatalogue
                            and _NCN.NodeCatalogue(pv.x, pv.y, pv.z, 25.0, 40)
                if not res then
                    print('[NCN][what] NCN_NodeCatalogue is absent -- the DLL predates it '
                          .. '(needs a FULL restart).')
                    return
                end
                print(('[NCN][what] within 25m: %d kind(s) named, from %d node(s) of which %d had '
                       .. 'readable refs'):format(#(res.rows or {}),
                       tonumber(res.scanned) or 0, tonumber(res.resolved) or 0))
                if (tonumber(res.resolved) or 0) == 0 then
                    -- ZERO RESOLVED IS NOT AN EMPTY ROOM. It means no text came back at all, which is
                    -- a fact about the resolver and none whatsoever about this place.
                    print('[NCN][what] nothing resolved a ref -- the resolver is not working here, '
                          .. 'which says NOTHING about what is in this room.')
                    return
                end
                for _, r in ipairs(res.rows or {}) do
                    print(('    %-28s x%-4d %5.1fm  %-26s %s')
                          :format(tostring(r.kind), tonumber(r.count) or 0, r.dist or 0,
                                  tostring(r.cls or '?'), tostring(r.sample or '')))
                end
            end
        end
        tip('What is around me?',
            'Names nothing in advance. Groups every authored thing within 25m by KIND and reports\n'
            .. 'the vocabulary this place uses -- which is what a filter for furniture, doors,\n'
            .. 'lifts or anything else gets written out of.\n\n'
            .. 'The counts are load-bearing: 0 resolved means no text was readable at all, which\n'
            .. 'is a fact about the resolver and not about the room.')

        -- THE TWO LEVERS, above the button that uses them, because a toggle read after the press is a
        -- toggle nobody can tell is on.
        local doorChanged
        _flatStopAtDoor, doorChanged = ImGui.Checkbox('stop at my door##loc', _flatStopAtDoor)
        if doorChanged then
            print(('[NCN][flat] she will %s'):format(
                _flatStopAtDoor and 'WAIT AT THE DOOR' or 'walk all the way to you'))
        end
        ImGui.SameLine()
        local liftChanged
        local wantFurthest = (_flatLiftPick == 'furthest')
        wantFurthest, liftChanged = ImGui.Checkbox('use the FURTHEST lift##loc', wantFurthest)
        if liftChanged then
            _flatLiftPick = wantFurthest and 'furthest' or 'nearest'
            print(('[NCN][flat] she will come out of the %s lift on your floor')
                  :format(_flatLiftPick))
        end
        tip('stop at my door',
            'She walks to your front door and waits there instead of coming in.\n'
            .. 'The door is a PLACE, so she stands outside it rather than next to wherever you '
            .. 'happen to be. If no door can be found she walks to YOU and the log says so.')
        tip('use the FURTHEST lift',
            'A test lever, not a preference. The garage lift is the nearest one in the starting '
            .. 'flat, so "nearest" and "the lift a visitor would use" look identical from one '
            .. 'building. This forces the other one so they can be told apart.')

        if ImGui.Button('Panam: come to my flat##loc', 0, 0) then
            _pending[#_pending + 1] = function()
                local pv
                pcall(function() pv = Game.GetPlayer():GetWorldPosition() end)
                if not pv then print('[NCN][flat] no player position') return end

                -- SHE ACTUALLY ARRIVES, and the survey below runs afterwards regardless.
                --
                -- This button reported on lifts and doors for several rounds without ever bringing
                -- anybody -- every part identified, nothing built. The arrival goes FIRST so a press
                -- that half-works still produces the thing that was asked for, and the survey stays
                -- because when the arrival refuses ("no lift within 120m") the list underneath is the
                -- evidence for why.
                -- THE THROW IS KEPT. This used to declare `whyStart` and never assign it, so any error
                -- inside the arrival printed "refused to start" with no reason and the text was lost.
                local okStart = false
                local ranOk, err = pcall(function()
                    okStart = require('npc/Arrive').Indoors('panam', function(ok, why)
                        if not ok then print('[NCN][flat] she did not make it: ' .. tostring(why)) end
                    end, { pick = _flatLiftPick, toDoor = _flatStopAtDoor }) ~= false
                end)
                if not ranOk then
                    print('[NCN][flat] the indoor arrival THREW: ' .. tostring(err))
                elseif not okStart then
                    print('[NCN][flat] the indoor arrival refused to start -- see the [NCN][indoors] '
                          .. 'line above for which stage')
                end

                local h = require('NCNNatives').ReadHome()
                local home = h ~= nil and h.isHome == true
                print(('[NCN][flat] V at (%.1f, %.1f, %.1f) -- IsPlayerHome=%s')
                      :format(pv.x, pv.y, pv.z, tostring(home)))

                -- THE LIFT, BY NAME AND ON THIS FLOOR.
                --
                -- Identified from the World Inspector 2026-08-06, in V's own megabuilding:
                --   {lift_terminal_}2  ElevatorFloorTerminal  the call button, one per floor
                --   {lift_}1           LiftDevice             the car itself, wherever it is parked
                -- Both are worldDeviceNode, and both carry a debugName -- which only became readable
                -- once it was read as a String rather than a CName.
                --
                -- THE FIRST PROBE MISSED THEM FOR ONE REASON ONLY: debugName was read as a CName
                -- instead of a String, so every node came back nameless. Both terminals were in
                -- those 15 devices. (I blamed the 40m radius first; the garage lift is 15m from V's
                -- own door, so the radius was never the problem. Worth recording -- a plausible
                -- second explanation is how a fixed bug gets credited to the wrong change.)
                --
                -- IDENTITY CANNOT SEPARATE THE TWO LIFTS. Entrance and garage share a debugName
                -- ({lift_terminal_}2) AND a sourcePrefabHash (16191886299103249503); only the node
                -- ref differs, and node refs are not readable from here. So POSITION decides -- which
                -- is the right rule regardless: she comes out of whichever lift is nearest.
                --
                -- SAME FLOOR MATTERS MORE THAN DISTANCE. A megabuilding stacks identical terminals
                -- every few metres of height, so the nearest one in 3D can easily be the floor below
                -- -- and the lift CAR sits at whatever level it was left at (the garage one reads
                -- z=29 while V is at z=123), which is why cars are reported and never used as a spot.
                -- KEYED ON THE .ent TEMPLATE, NOT ON A NAME. debugName came back as binary rubbish
                -- (see ReadStringProp) and RedHotTools' "{lift_terminal_}2" turns out to be node-ref
                -- syntax rather than an authored field. The template hash is what a node cannot lie
                -- about: the game needs it to spawn the thing.
                --
-- MEASURED IN V'S FLAT 2026-08-06 -- the garage terminal at (-1379.4, 1289.5, 124.5), 14.8m
                -- out, matching the World Inspector to the decimetre:
                --     base\gameplay\devices\elevators\terminals\elevator_floor_terminal_1.ent
                --
                -- AND IT IS THE SAME TEMPLATE CITY-WIDE. Confirmed against a lift in Japan Town
                -- (loc_sts_wbr_jpn_12), a different district and a different building: same terminal
                -- .ent. So this one hash answers "is this a lift call button" ANYWHERE, which the
                -- other candidates cannot:
                --     sourcePrefabHash  differs per building  (16191886..., 47248545...)
                --     the lift CAR .ent differs per lift type (megabuilding_lift_1 vs common_lift)
                --     nodeId            is unique per node -- it names ONE, never a kind
                -- ASKED, NOT REIMPLEMENTED. This block used to run its own copy of the lift search --
                -- its own SAME_FLOOR_M (4.0 against the module's window), no height rule at all, and
                -- no idea the "furthest lift" toggle existed. So the LIFT marker below could be
                -- dropped on a different terminal than the one Panam actually walked out of, and the
                -- floor list underneath was computed off that wrong terminal. A survey that disagrees
                -- with the thing it is surveying is worse than no survey.
                local N = require('NCNNatives')   -- the lift doors: NCN.ReadLift* (rtti/Natives_Interior.cpp)
                local terminal, termWhy, consideredLifts = N.ReadLiftTerminal(pv, _flatLiftPick)
                if terminal then
                    print(('[NCN][flat] LIFT TERMINAL (%s of %d on your floor): %s at '
                           .. '(%.1f, %.1f, %.1f), z%+.1f')
                          :format(tostring(_flatLiftPick), #(consideredLifts or {}),
                                  N.DescribeLift(terminal), terminal.x, terminal.y,
                                  terminal.z, (terminal.z or 0) - pv.z))
                    for _, c in ipairs(consideredLifts or {}) do
                        if c.id ~= terminal.id then
                            print(('    also on this floor: %s'):format(N.DescribeLift(c)))
                        end
                    end

                    -- WHICH FLOOR, from the lift's own stops. The heights are CDPR's, so this is the
                    -- building's real floor spacing rather than a number we picked.
                    local idx, dz, floors, fWhy, fTrunc = N.ReadLiftFloorOf(pv, terminal)
                    if floors then
                        -- "at least", when the native capped: a tall shaft loses its far stops to the
                        -- row cap, and printing the capped number as a total is the silent kind of
                        -- wrong -- a 65-stop lift reporting 64 looks like a fact.
                        print(('[NCN][flat] this lift serves %s%d floor(s); you are on stop %d of %d '
                               .. '(%.1fm off its terminal height)')
                              :format(fTrunc and 'AT LEAST ' or '', #floors, idx or 0, #floors,
                                      dz or 0))
                        for i, f in ipairs(floors) do
                            print(('    stop %-2d z=%7.1f  %s%s'):format(
                                i, f.z or 0, (f.ref or ''):match('[^/]+$') or '?',
                                (i == idx) and '   <-- you' or ''))
                        end
                    else
                        print('[NCN][flat] could not list the lift floors: ' .. tostring(fWhy))
                    end

                    -- IS THE FLOOR MARKER A NODE WE CAN ALREADY SEE?
                    --
                    -- The elevator's own floor table (LiftController.GetFloorMarker) hands back a
                    -- NodeRef per floor, and lift.swift teleports between floors with exactly that --
                    -- TeleportToNode, no height maths, standing height included. It is a better
                    -- placement than any spot we compute. The obstacle is that reading it needs the
                    -- device's persistent state, and device scanning is measured dead here.
                    --
                    -- BUT A MARKER IS A NODE. If CDPR authored it inside the lift's prefab it shares
                    -- the ref segment, which means the index can see it AND its position -- no device,
                    -- no streamed entity. This dump answers that from one press: everything in the
                    -- lift's prefab, unfiltered, with its class. If markers are in here, the ring
                    -- search is replaceable.
                    local seg = N.ReadPrefabSegment(terminal.ref)
                    local all = seg and _NCN and _NCN.NodesByRef
                                and _NCN.NodesByRef(seg, terminal.x, terminal.y, terminal.z, 200.0, 64)
                    if all then
                        print(('[NCN][flat] everything authored in "%s": %d row(s) '
                               .. '(%d node(s) scanned, %d had readable refs)')
                              :format(tostring(seg), #(all.rows or {}),
                                      tonumber(all.scanned) or 0, tonumber(all.resolved) or 0))
                        for _, r in ipairs(all.rows or {}) do
                            print(('    %-26s z=%7.1f  %s'):format(
                                tostring(r.cls or '?'), r.z or 0,
                                (r.ref or ''):match('[^/]+$') or '?'))
                        end
                    elseif seg then
                        print('[NCN][flat] NodesByRef is absent -- the DLL predates it (full restart).')
                    end
                    require('NCNNatives').WriteMarker('ncn_flat_lift', 'debug', 'LIFT',
                        ('%s -- she comes out here'):format(N.ReadLiftName(terminal)), terminal)
                else
                    -- The module's own reason, not a guess. It separates "terminals here but none on
                    -- your floor" from "no terminal at all", which want different responses.
                    print('[NCN][flat] no lift: ' .. tostring(termWhy))
                end

                -- THE FRONT DOOR OF WHICHEVER APARTMENT THIS IS -- matched on the AUTHORED REF.
                --
                -- A door cannot be found by KIND: its debugName is "{single_door}" and its template is
                -- single_door.ent, both shared by every door in the game. The ref is the one field
                -- that says WHICH -- "q001_door_v_flat", "apartment_door" -- and the native now reads
                -- it back out of the engine's own debug table (EntityID::ToStringDEBUG, the same call
                -- RedHotTools displays refs with).
                --
                -- SO THIS IS A RULE, NOT A REGISTRY. It was a table of precomputed FNV1a64 node ids,
                -- one row per apartment, each needing a trip through the World Inspector to add. A
                -- substring covers flats nobody has stood in, which is the entire point -- a debug
                -- probe that only works in rooms already visited proves nothing about the next one.
                --
                -- ASKED, NOT REIMPLEMENTED -- same reason as the lift above. This was a verbatim
                -- second copy of Interior.DOOR_PATTERNS and its matching loop, which is precisely the
                -- drift the move into world/Interior was meant to end: a probe that reports a
                -- different door than the arrival walks to is worse than no probe.
                local myDoor, myDoorName, doorWhy = N.ReadFrontDoor(pv)
                if myDoor then
                    print(('[NCN][flat] FRONT DOOR -- %s: %.1fm away at (%.1f, %.1f, %.1f)  ref=%s')
                          :format(myDoorName, myDoor.dist or 0, myDoor.x, myDoor.y, myDoor.z,
                                  myDoor.ref or '?'))
                    require('NCNNatives').WriteMarker('ncn_flat_door', 'debug', 'FRONT DOOR',
                        myDoorName .. ' -- she comes in here', myDoor)
                else
                    print('[NCN][flat] ' .. tostring(doorWhy))
                end

                local rows = _NCN and _NCN.NodeClassesNear
                             and _NCN.NodeClassesNear(pv.x, pv.y, pv.z, 40.0, 40) or nil
                if not rows then
                    print('[NCN][flat] NCN_NodeClassesNear is absent -- the DLL predates it, so a '
                          .. 'FULL game restart is needed (RED4ext does not hot-reload)')
                    return
                end
                if #rows == 0 then
                    -- Not "no nodes here": the index only holds sectors that were streamed while
                    -- the hooks were armed, so an empty answer can mean the hooks never installed.
                    print('[NCN][flat] no nodes indexed within 40m. Either nothing is streamed here '
                          .. 'or the sector hooks did not arm -- check the boot log for '
                          .. '"world-node index".')
                    return
                end
                print(('[NCN][flat] %d node class(es) within 40m, commonest first:'):format(#rows))
                for _, r in ipairs(rows) do
                    print(('    %-42s x%-5d nearest %.1fm at (%.1f, %.1f, %.1f)')
                          :format(tostring(r.cls), r.n or 0, r.dist or 0, r.x or 0, r.y or 0, r.z or 0))
                end
                -- THE CANDIDATES, PINNED. Measured in V's flat 2026-08-06: 15 worldDeviceNode within
                -- 40m, and a lift terminal is a device. A coordinate in a log cannot be matched to
                -- the thing on the wall in front of you; a pin can. Walk to each and the lift names
                -- itself -- which is how the class filter stops being a guess.
                -- THE THINGS THEMSELVES, NAMED. worldDeviceNode carries a `deviceClassName` CName,
                -- so a lift terminal says what it is -- which is the difference between "15 devices,
                -- go and walk to each pin" and reading the answer off one line.
                --
                -- THREE CLASSES, because the lift might not be a device node at all: entity and
                -- smart-object nodes are the plausible alternatives, and asking all three now costs
                -- one press instead of three.
                local Pins = require('NCNNatives')
                for i = 1, 24 do Pins.DropMarker(('ncn_flat_dev%d'):format(i)) end
                local pinned = 0
                for _, cls in ipairs({ 'worldDeviceNode', 'worldSmartObjectNode', 'worldEntityNode' }) do
                    local rows = _NCN.NodesOfClassNear
                                 and _NCN.NodesOfClassNear(cls, pv.x, pv.y, pv.z, 40.0, 40)
                    if rows and #rows > 0 then
                        -- NAMED ONES FIRST, and unnamed ones only counted: 318 entity nodes with no
                        -- label are scenery, and printing them all buries the row that matters.
                        -- NAMED, OR AT LEAST IDENTIFIED. An authored debugName is often stripped;
                        -- the .ent hash never is, because the game needs it to spawn the thing. So a
                        -- row with only a template is still worth printing -- it is exact, and two
                        -- lifts in two buildings share it.
                        local named, blank = {}, 0
                        for _, r in ipairs(rows) do
                            if (r.label and r.label ~= '') or (r.tmpl and r.tmpl ~= '0') then
                                named[#named + 1] = r
                            else
                                blank = blank + 1
                            end
                        end
                        print(('[NCN][flat] %s: %d within 40m -- %d identified, %d anonymous')
                              :format(cls, #rows, #named, blank))
                        for _, r in ipairs(named) do
                            -- THE REF IS THE READABLE ONE, so it goes last and unabbreviated: it is
                            -- the line a new apartment's pattern gets copied out of. The .ent hash
                            -- stays because it is what identifies a KIND across buildings, and it
                            -- survives on nodes whose ref the game has no text for.
                            print(('    %-34s %5.1fm at (%.1f, %.1f, %.1f)  tmpl=%s  %s')
                                  :format(r.label, r.dist or 0, r.x or 0, r.y or 0, r.z or 0,
                                          tostring(r.tmpl),
                                          (r.ref and r.ref ~= '') and r.ref or '(no ref)'))
                            if pinned < 24 then
                                pinned = pinned + 1
                                Pins.WriteMarker(('ncn_flat_dev%d'):format(pinned), 'debug',
                                             (r.label ~= '' and r.label) or ('tmpl ' .. tostring(r.tmpl)),
                                             ('%.1fm from you, z%+.1f'):format(r.dist or 0,
                                                                               (r.z or 0) - pv.z), r)
                            end
                        end
                    end
                end
                if pinned == 0 then
                    -- NOTHING NAMED. Two very different reasons, and the null result cannot tell
                    -- them apart: the field is not REFLECTED (so it was never readable and the tool
                    -- was wrong), or it is reflected and genuinely empty (a fact about the data).
                    -- So enumerate what the class actually exposes rather than guessing a third
                    -- property name.
                    print('[NCN][flat] nothing carried a name. Enumerating what these classes really '
                          .. 'expose, since a generated header describes MEMORY and only REFLECTED '
                          .. 'properties can be read by name:')
                    for _, cls in ipairs({ 'worldDeviceNode', 'worldEntityNode' }) do
                        local props = _NCN.ClassProps and _NCN.ClassProps(cls) or nil
                        if not props then
                            print(('    %s: NCN_ClassProps unavailable (older DLL)'):format(cls))
                        elseif #props == 0 then
                            print(('    %s: no reflected properties at all'):format(cls))
                        else
                            print(('    %s: %d reflected propert(ies)'):format(cls, #props))
                            for _, p in ipairs(props) do
                                print(('        %-30s %-28s [on %s]')
                                      :format(tostring(p.name), tostring(p.type), tostring(p.on)))
                            end
                        end
                    end
                else
                    print(('[NCN][flat] %d named node(s) pinned. Which one is the lift?'):format(pinned))
                end
            end
        end
        tip('Panam: come to my flat',
            'The third arrival mode: out of the lift and along the hall, for when V is indoors.',
            '',
            'RIGHT NOW IT IS A PROBE, under the name it will keep.',
            '',
            'Everything but one piece is already built -- IsPlayerHome for "is V in a flat", the',
            'spawner for the placement, NCN.CheckPath for the route, a trip on the mover for the walk.',
            'The missing piece is WHERE THE LIFT IS, and nothing answers that directly: scanning for',
            'devices is measured dead, 0 hits in a room full of them.',
            '',
            'So it prints what the engine actually has here. Stand in the flat, press it, and read',
            'which node class the lift is -- then the filter is a fact rather than a guess.')

        tip('Panam: drive here',
            'A trip to V by car, in the DLL (v-bubble.md §4c M4): from where her record has her,',
            'she walks to her car, drives, parks at the kerb nearest you, and walks the rest to a',
            'free spot beside you. Her body comes when your bubble reaches her. Refused when she',
            'has no car of her own. Cancel journey stops this too.')

        ImGui.Separator()
        -- WHERE WOULD WE PUT A BODY. The rows above answer "where is this thing"; this asks the
        -- other half of the same question -- where COULD one go -- and it belongs beside them
        -- because both are positions with a provenance, and both are read off the road graph.
        --
        -- PIN FIRST, SPAWN LATER. A spawn that lands wrong is a car in a wall and a reload; a pin
        -- that lands wrong costs nothing and is legible from across the city. The slider stops at
        -- 200 -- the streaming edge -- because past it CreateEntity returns id 0 and says nothing.
        ImGui.SetNextItemWidth(S(220))
        local _rsPrev = _rsDist
        _rsDist = ImGui.SliderInt('distance (m)##ncn_rsdist', _rsDist, 20, 200)
        -- A road-spawn probe's distance only: an arrival's body comes at its own dot, where V's bubble reaches it.
        if _rsDist ~= _rsPrev then print(('[NCN][roadspawn] probe distance %d m'):format(_rsDist)) end

        -- THE ARRIVAL'S OWN TOOLS, BESIDE THE BUTTON THAT DRIVES IT.
        --
        -- These were in the Pathing section, which is not where anybody sending Panam is looking:
        -- the workflow is set the distance, press "come here", and ask where she would land. Three
        -- of them sat behind a collapsed header nobody had a reason to open, so the answer to "why is
        -- there no marker" was a button the person asking had never seen. Put the instrument next to
        -- the thing it measures.
        --
        -- ONE LONG BUTTON PER ROW. ImGui does not wrap a SameLine run: a label that reaches past the
        -- window's right edge is clipped, unclickable, and silent -- it looks exactly like a broken
        -- feature, which is what happened to this one.
        if ImGui.Button('Pin spawn candidates##loc', 0, 0) then
            _pending[#_pending + 1] = function()
                local pv
                pcall(function() pv = Game.GetPlayer():GetWorldPosition() end)
                if not pv then print('[NCN][arrive] no player position') return end
                local v = { x = pv.x, y = pv.y, z = pv.z }
                local want = _rsDist

                -- Walk-gated from V: only a point a person could walk from to V counts.
                local pt, why, tried = require('NCNNatives').ReadRoadAlong(v, want, nil, true)

                -- PIN EVERY CANDIDATE, NOT JUST THE WINNER. The one it picks is only interesting
                -- next to the ones it did not; a single pin cannot show why an overpass beat the
                -- street on V's own deck.
                local Pins = require('NCNNatives')
                for i = 1, 8 do Pins.DropMarker(('ncn_arrive_cand%d'):format(i)) end
                Pins.WriteMarker('ncn_arrive_you', 'debug', 'YOU', 'where you are standing', v)
                -- THE ROAD THE DISTANCE IS MEASURED FROM. Without it "100m along the road" is a
                -- number with no origin on the map, and the pin it produced looks arbitrary.
                local st = tried and tried.start
                if st then
                    Pins.WriteMarker('ncn_arrive_start', 'debug', 'ROAD START',
                        ('the road you are beside -- %.0fm %s, z%+.1f; the %dm is measured from here')
                        :format(st.distM or 0, st.compass or '?', st.dzM or 0, want), st)
                end
                for i, c in ipairs(tried or {}) do
                    local won = pt and c.order == pt.order
                    Pins.WriteMarker(('ncn_arrive_cand%d'):format(i), 'debug',
                        ('%s %s (%.0fm road)'):format(won and 'WOULD SPAWN' or ('#' .. i),
                                                      c.compass or '?', c.roadM or 0),
                        ('%.0fm straight, z=%.1f (%+.1f vs you) from the %s -- %s'):format(
                            c.straightM or 0, c.z or 0, (c.z or 0) - v.z, c.zHow or '?',
                            won and ('walkable, %.0fm walk'):format(c.walkM or 0)
                                or tostring(c.refusedWhy or 'not reached')),
                        c)
                end

                if not pt then
                    print(('[NCN][arrive] would NOT spawn: %s -- %d candidate(s) pinned anyway')
                          :format(tostring(why), #(tried or {})))
                    return
                end
                print(('[NCN][arrive] would spawn %.0fm of road %s -- %.0fm straight, z=%.1f (%s), '
                       .. '%.0fm walk back to V; %d candidate(s) pinned')
                      :format(pt.roadM, pt.compass or '?', pt.straightM, pt.z, pt.zHow or '?',
                              pt.walkM or 0, #(tried or {})))
            end
        end
        help('Pin spawn candidates = runs the arrival\'s own search at the slider distance and pins')
        help('  EVERY bearing it found, each with its height vs yours and why it was refused.')
        help('  Spawns nothing -- it only shows you where "come here" would have put her.')

        -- DOES A PIN DRAW AT ALL? A registered pin can still draw nowhere (the variant once did that),
        -- so this drops one at V's feet with the same call: "no marker" becomes two questions.
        if ImGui.Button('Test pin at me##mk', 0, 0) then
            _pending[#_pending + 1] = function()
                local pv
                pcall(function() pv = Game.GetPlayer():GetWorldPosition() end)
                if not pv then print('[NCN][marker] no player position') return end
                local ok, why = require('NCNNatives').WriteMarker('ncn_marker_selftest', 'debug', 'PIN TEST',
                    'dropped at V -- open the map', { x = pv.x, y = pv.y, z = pv.z })
                print(('[NCN][marker] self-test pin at (%.1f, %.1f, %.1f): %s. OPEN THE MAP.')
                      :format(pv.x, pv.y, pv.z, ok and 'registered' or ('refused -- ' .. tostring(why))))
            end
        end
        ImGui.SameLine()
        if ImGui.Button('List pins##mk', 0, 0) then
            _pending[#_pending + 1] = function()
                local up, why = require('NCNNatives').ReadMarkers()
                if not up then print('[NCN][marker] could not ask -- ' .. tostring(why)) return end
                print(('[NCN][marker] %d up:'):format(#up))
                for _, m in ipairs(up) do
                    print(('  %s [%s] %s -- %s'):format(m.key, m.kind, m.who, m.note))
                end
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Clear pins##mk', 0, 0) then
            _pending[#_pending + 1] = function()
                print(('[NCN][marker] cleared %d'):format(require('NCNNatives').DropMarkers()))
            end
        end
        help('Test pin at me = the decisive check: a pin on ground you are standing on. If THAT does')
        help('  not draw, nothing about the arrival is worth reading yet. List pins = what reds holds')
        help('  vs what Lua thinks it put up; the two disagreeing is its own answer.')
        -- WHERE IS V. Every height source we have is local to V and describes the deck V stands on,
        -- so indoors they all confidently answer about the wrong one -- which is why this button sits
        -- next to the road-spawn tools. The same native as Probes' "Where are we?" and MCP's probe_where.
        if ImGui.Button('Where am I?', 0, 0) then
            _pending[#_pending + 1] = function()
                Probe.Run('where is V', function()
                    local lines, why = require('NCNNatives').ProbeWhere('')
                    return lines or { 'probe_where: ' .. tostring(why) }
                end, false)
            end
        end
        help('Every location source with a status + a verdict. Same probe as Probes -> "Where are we?".')
        ImGui.SameLine()
        if ImGui.Button('Markers up?', 0, 0) then
            _pending[#_pending + 1] = function()
                local up, why = require('NCNNatives').ReadMarkers()
                print('[NCN][marker] ' .. (up and (#up .. ' up') or ('could not ask -- ' .. tostring(why))))
            end
        end
        -- STAND SOMEBODY ON THE PIN, because a coordinate in a log is not evidence that a body can
        -- be put there facing the right way. This is the first thing that checks the pick against
        -- the actual world: is she ON the road, is she pointing along it, is the height right.
        --
        -- USES THE SLIDER, WHICH MEANS THIS IS ALSO THE SPAWN-CEILING EXPERIMENT. Nobody has ever
        -- measured how far from V CreateEntity will still place a body; SPAWN_SAFE_M below is the
        -- figure the arrival path assumes, not one anybody checked.
        --
        -- THE TWO FAILURE SHAPES ARE NOT EQUALLY SAFE, and the difference decides what to do next:
        --   id 0 back            -- refused outright, nothing was created. Harmless; AIControl says so
        --                          with the coordinate (AIControl.lua:403-409).
        --   valid id, never spawns -- an entity EXISTS at a point that will not stream. This is the
        --                          dangerous one: our copies carry a tag, deletion is tag-scoped, and
        --                          DeleteCopies on a never-spawned entity puts the NEXT CreateEntity
        --                          for that key into an access violation (three minidumps, one
        --                          address -- AIControl.lua:275-291).
        -- Forgetting the registry entry does NOT defuse that, because the tag is on the entity rather
        -- than in our table. So the only honest handling is to NOTICE it and say so before the player
        -- presses Remove her -- which is what the poll below is for.
        -- DISTANCE ALONG OUR ROAD GRID, not a straight line in a random direction.
        --
        -- This used RoadSpawn's random pin (deleted 2026-10-15), which picked a bearing at random and measured the SEPARATION
        -- from V -- so "150m" was 150m of open air, and which street it landed on was luck. The
        -- number on that slider is meant to be how far she has to WALK, so it is measured along the
        -- road graph now (NCN.ReadRoadAlong: the road V is beside, clamped by the streaming
        -- bubble), which is the same call the real arrival uses. One distance, one meaning.
        if ImGui.Button('Stand Panam on a road spawn', 0, 0)
           and _AIControl and _AIControl.SpawnCopyNearV then
            local dist = _rsDist
            _pending[#_pending + 1] = function()
                local pv
                pcall(function() pv = Game.GetPlayer():GetWorldPosition() end)
                if not pv then print('[NCN][roadspawn] no player position') return end
                local pick, why = require('NCNNatives').ReadRoadAlong({ x = pv.x, y = pv.y, z = pv.z }, dist)
                if not pick then
                    print('[NCN][roadspawn] ' .. tostring(why))
                    return
                end
                print(('[NCN][roadspawn] %.0fm of road %s -- %.0fm straight, z=%.1f from the %s%s')
                      :format(pick.roadM, pick.compass or '?', pick.straightM, pick.z,
                              pick.zHow or '?', pick.clamped and ', CLAMPED at the bubble' or ''))
                require('NCNNatives').DropNavMarkers()
                require('NCNNatives').WriteMarker('ncn_navpath_road', 'debug',
                    ('ROAD SPAWN (%.0fm)'):format(pick.roadM),
                    ('%.0fm straight, %s'):format(pick.straightM, pick.compass or '?'), pick)
                _rsLast = pick
                -- NO zGuessed GATE HERE ANY MORE. PointAlongRoad does not guess: it answers from the
                -- height BAKE (which needs nothing streamed) or a cast, and returns nil with a reason
                -- when neither can. `zHow` above says which one gave the number.
                --
                -- AND CreateEntity IS LET THROUGH TO DECIDE. Whether the engine will place a body a
                -- hundred metres out has never actually been tested -- every failure so far has been
                -- one of OUR checks refusing first. id 0 is the engine's answer and it is the one
                -- thing that settles it.
                local id = _AIControl.SpawnCopyNearV('panam', {
                    at = { pos = { x = pick.x, y = pick.y, z = pick.z } },
                    follow = false,   -- STANDING THERE is the test; a follower walks out of its own pin
                    keep = false,     -- a probe, not a summon: no row, nothing rebuilt on the next load
                })
                if not id then return end   -- refused (id 0 / no spec); AIControl already said why

                -- DID IT ACTUALLY ARRIVE. AIControl's own poll gives up quietly at 5s and reports a
                -- timeout; what it does not do is tell you that the timeout LEFT SOMETHING BEHIND.
                -- At this distance that is the whole experiment, so watch it out to 25s and be
                -- explicit about which state we ended in.
                local Cron = require('lib/Cron')
                local des
                pcall(function() des = Game.GetDynamicEntitySystem() end)
                if not des then
                    print('[NCN][roadspawn] no DynamicEntitySystem (Codeware missing?) -- she was '
                          .. 'spawned, but nothing here can watch whether she streams in.')
                    return
                end
                -- ONE POLL AT A TIME. A second press spawns a new copy for the same key, which drops
                -- the first; a surviving timer would then be watching an id nothing owns and would
                -- report the crash warning below for a body that was replaced on purpose.
                if _rsPoll then Cron.Halt(_rsPoll) end
                local reach, waited = pick.dist or 0, 0.0
                _rsPoll = Cron.Every(1.0, function(t)
                    -- EVERY EXIT STOPS THE TIMER BEFORE IT PRINTS. A bad format argument in one of
                    -- these messages would otherwise throw past the Halt and leave this running for
                    -- the rest of the session, re-throwing every second: Cron.Update does not guard
                    -- the callback. Halting by the timer's OWN id, not the upvalue, so a stale
                    -- callback can only ever cancel itself.
                    local function stop()
                        Cron.Halt(t.id)
                        if _rsPoll == t.id then _rsPoll = nil end
                    end
                    waited = waited + 1.0
                    local spawned = false
                    pcall(function() spawned = des:IsSpawned(id) end)
                    if spawned then
                        stop()
                        print(('[NCN][roadspawn] SPAWNED at %.0fm -- the ceiling is at least this far.')
                              :format(reach))
                        return
                    end
                    -- GONE WHILE WE WERE WATCHING. "Remove her", or any respawn for this key, drops
                    -- the registry entry -- and that is the BAD ending, not an escape from it: what
                    -- was deleted is a copy we never saw stream in, which is exactly the state that
                    -- arms the next CreateEntity. Feature-detected as ONE condition: a build without
                    -- GetCopyId knows nothing about removal, which is not the same as having seen one.
                    if require('NCNNatives').HeldBody('panam') ~= require('identity/Eid').Norm(id.hash) then
                        stop()
                        print(('[NCN][roadspawn] the copy was REMOVED at %.0fm before it ever streamed '
                               .. 'in. Do not spawn panam again this session -- deleting a '
                               .. 'never-spawned copy crashes the next CreateEntity for that key '
                               .. '(AIControl.lua:275-298). Restart the game.'):format(reach))
                        return
                    end
                    if waited >= 25.0 then
                        stop()
                        print(('[NCN][roadspawn] NEVER STREAMED IN at %.0fm -- the ceiling is below '
                               .. 'that, or this particular point sits in a sector that never '
                               .. 'streamed.'):format(reach))
                        print('[NCN][roadspawn] DO NOT press "Remove her" and DO NOT spawn panam again '
                              .. 'this session -- deleting a never-spawned copy crashes the next '
                              .. 'CreateEntity for that key (AIControl.lua:275-298). Restart the game.')
                    end
                end)
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Remove her', 0, 0) and _NCN then
            _pending[#_pending + 1] = function() _NCN.UnsummonCopy('panam') end
        end
        tip('Stand Panam on a road spawn',
            'Picks a point at the SLIDER distance, pins it, and puts a NON-following Panam copy on it.',
            '',
            'Walk over and check the three things the log cannot: is she on the roadway, is she',
            'facing along it, is she at the right height.',
            '',
            'It also MEASURES THE SPAWN CEILING -- the log says SPAWNED or NEVER STREAMED IN within 25s.',
            '',
            'ON "NEVER STREAMED IN": do NOT press Remove her, and do NOT spawn panam again.',
            'Deleting a never-spawned copy crashes the next spawn for that key. Restart instead.',
            'Remove her is safe in the SPAWNED case, which is the one you will normally be in.')

        if _rsLast then
            ImGui.Text(('  (%.0f, %.0f, %.0f)  %.0fm of road  height from the %s'):format(
                _rsLast.x or 0, _rsLast.y or 0, _rsLast.z or 0, _rsLast.roadM or 0, tostring(_rsLast.zHow or '?')))
        end

        ImGui.Separator()
        help('src ranks worst->best: schedule < parked < placed < virtual < live.')
        tip('Reading this list',
            'src ranks worst->best:  schedule < parked < placed < virtual < live',
            '',
            '"parked" is where they were standing when they stopped being a body -- exact, and it',
            'does NOT decay: nothing moves a virtual NPC but us or their own schedule.',
            '"placed" is our own copy, standing where we put it.',
            '',
            'A live read DECAYS to parked after 30 game-seconds -- press "Where is everyone?"',
            'again after a while and watch a row drop a rung without anything else changing.',
            '',
            'Toggle camp moves Panam 4km: `default` (old Badlands camp) vs `default_newcamp`.')

        for _, l in ipairs(_fixRows) do ImGui.Text(l) end
    end
end


function Where.Init(d)
    _AIControl, _NCN, _Bodies, _locationProbe = d.AIControl, d.NCN, require('identity/Bodies'), d.locationProbe
end

return Where
