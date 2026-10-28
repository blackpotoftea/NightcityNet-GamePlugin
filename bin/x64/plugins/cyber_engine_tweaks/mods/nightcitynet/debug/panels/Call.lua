--[[
panels/Call.lua -- the phone call: the LINE, the vanilla ride, and the PICTURE.

WHY ONE PANEL. These were two, fifteen sections apart: the call buttons lived with the SMS probes
and the studio lived under "Holocall studio" near the top of the window. During a live call the
operator needs both at once -- REFRAME and GAZE from one, APPLY ANIM and the feed from the other --
and the split cost a scroll every time. It also cost correctness: the studio panel's APPLY ANIM had
grown a fallback into the studio's subject read precisely because it only knew its OWN subject and
looked dead during a real call.

WHAT IS NOT HERE ANY MORE. The old panel built a SECOND studio -- its own tags, its own spawn of
room/lights/camera/subject, and its own shot model (dist/height/orbit/pitch/fov) that the shipped
service could not consume. It is gone; this drives the DLL's studio, the one the calls use. The
measurements that only existed in that file are written down in docs/design/holo-studio.md 2.2.

LAYOUT RULE (debug/Ui.lua:56): prose goes in tip(), not stacked help(). One (?) per ROW.

THREADING: Draw is the RENDER thread. Every button enqueues into Bridge.pending and Tick runs it on
the game thread next frame. Nothing here may make a game call at draw time.
]]

local Call = {}

local Ui = require('debug/Ui')
local S = Ui.S
local section = Ui.section
local help = Ui.help
local tip = Ui.tip
local Bridge = require('debug/Bridge')
local _pending = Bridge.pending
local Probe = require('debug/Probe')
local runProbe = Probe.Run
local Cron = require('lib/Cron')

-- The studio is the DLL's (vision/Studio): clicks call NCN.* from _pending, Draw reads Bridge.live.studio.
local NCN        = require('NCNNatives')
local SHOT_ORDER = { 'FACE', 'BUST', 'PAIR', 'BODY', 'HIGH', 'LOW', 'FLAT' }   -- vision/Shot's ShotOrder

local _Call   -- injected (Call.Init)

local _callWho  = 'panam'   -- contact id the call spike rings (same ids as the SMS probes)
local _callAuto = true      -- arm auto-StartCall on the Talking fact (see the 8s rule)
local _callShot = 'FACE'    -- vision/Shot's kDefaultShot

-- Game thread only (a click or a timer): is a studio up, asked of the DLL now.
local function studioUp()
    local s = NCN.ReadStudio()
    return s ~= nil and s.up == true
end
-- Draw: the record Bridge sampled on the game thread.
local function liveStudio() return Bridge.live.studio or {} end

-- The lab subject, for a studio brought up WITHOUT a call (photos, framing work, Track B).
local _subjectKey = 'panam'
-- THE LOD TEST, kept: vanilla's holocall actor is never a free-standing puppet -- the studio holds
-- 90 worldAISpotNodes and the call's .scene drives the body as a performer. Blank means a
-- free-standing idle, which is a DIFFERENT test, and leaving it blank by accident is how a run
-- silently changed two variables at once. The call pose a real call mounts (vision/Studio's default anim):
-- `stand_idle` is the wait action's head-down idle now, and filmed her looking at the floor.
local _animId = 'call_stand_ground_stand_around_02'
local _home                 -- where V stood before GO TO STUDIO

-- Default-off regression controls for the room teardown CTD: the panel owns the timer and the
-- operator owns the start. STOP and the session boundary retire it.
local STRESS_CYCLES = 15
local STRESS_ISOLATE_CYCLES = 30
local STRESS_FEED_S = 1.0
local STRESS_GAP_S = 2.0
local _stressGen, _stressDone, _stressTimer, _stressRunning = 0, 0, nil, false
local _stressMode

-- The quest-phase route to the GAME'S OWN body (holo-studio.md 4). Parked, not deleted: it is the
-- only path to the real, story-outfitted singleton, and nothing in Track B depends on it.
local FACT_CALL, FACT_ALIVE = 'ncn_holo_call', 'ncn_holo_alive'
local FACT_BODY = 'ncn_holo_body'
local _bodyTimer
--- CDPR's own studio marker -- where the QUEST PHASE stages its body, 20m from ours. The only
--- place to stand to look at a body we did not spawn and hold no handle to.
local VANILLA_MARKER = { x = 5894.173, y = 6135.749, z = 0.035 }

-- THE PANEL'S OWN RECORD, not just the last line. This was one string: press three buttons and the
-- first two answers were gone, with the rest in a log behind an alt-tab. A short ring keeps them
-- where the buttons are.
local _log = {}
local LOG_MAX = 6

--- Every button's answer: into the ring AND into the brain log under `chan`, so calls, the holo ride
--- and texts stay on ONE timeline in the order they happened.
local function note(chan, line)
    line = tostring(line)
    _log[#_log + 1] = line
    while #_log > LOG_MAX do table.remove(_log, 1) end
    NCN.TracePhone(line, chan)
end
local function trace(line)      note('call', line) end
local function holoTrace(line)  note('holo', line) end
local function studioTrace(line) note('studio', line) end

--- The ring, at the bottom of the section that writes it. Render-only.
---
--- The header draws even when the ring is empty, so the (?) sits in the same place every frame --
--- a tooltip that moves once a button is pressed is a tooltip nobody finds.
local function drawLog()
    ImGui.Separator()
    ImGui.Text('  log:')
    tip('log',
        'The last ' .. tostring(LOG_MAX) .. ' answers. Everything here ALSO goes to the brain log',
        '(nightcitynet-brain.log) under [call] / [holo] / [studio], beside the texts\' [msg] lines --',
        'one phone, one timeline, in the order it happened.',
        '',
        'Also watch for: vanilla VO. We drive the same fact vanilla call scenes listen on; they are',
        'quest-gated so nothing should answer, but if Panam starts talking on her own, that is why.')
    if #_log == 0 then
        help('(nothing yet)')
        return
    end
    for i = 1, #_log do ImGui.TextWrapped('  ' .. _log[i]) end
end

-- ---- vanilla holocall ride (holo-studio.md 1) ------------------------------------------------
-- The fact IS the call: ring, pickup HUD, staged lit body, held open by a content-free scene
-- until the end fact. The Call.lua integration needs the pickup/reject/ring-out/hang-up SIGNALS;
-- this watcher turns them into logged fact transitions.
local _holoWho, _holoFam = 'panam', 'holo'   -- contact stem + which trigger family was last rung
local _holoTimer, _holoSeen, _holoT0

local function holoEntry(who)
    return NCN.HoloCastEntry(who)
end

-- Every fact the integration could hang on, polled for TRANSITIONS only. The first sweep stays
-- quiet about zeros so the log starts at the ring, not with a dozen "x = 0" lines.
local function holoWatch(who)
    if _holoTimer then Cron.Halt(_holoTimer); _holoTimer = nil end
    local e = holoEntry(who)
    local facts = { 'holo_setup_active', 'holo_setup_started', 'holo_setup_ended' }
    for _, fam in ipairs({ 'holo', 'audio' }) do
        local fe = e and e[fam]
        for _, edge in ipairs({ 'start', 'end' }) do
            local f = fe and fe[edge]
            if f then
                facts[#facts + 1] = f
                facts[#facts + 1] = f:gsub('_activate$', '')
                if edge == 'start' then facts[#facts + 1] = f:gsub('_activate$', '_count') end
            end
        end
    end
    _holoSeen, _holoT0 = {}, os.clock()
    _holoTimer = Cron.Every(0.2, function()
        local qs = Game.GetQuestsSystem()
        if not qs then return end
        for _, f in ipairs(facts) do
            local v = '?'
            pcall(function() v = tostring(qs:GetFactStr(f)) end)
            if _holoSeen[f] ~= v then
                -- nil-to-'0' on the first sweep is "nothing happened yet", not a transition
                if _holoSeen[f] ~= nil or v ~= '0' then
                    holoTrace(('t+%5.1fs  %s = %s'):format(os.clock() - _holoT0, f, v))
                end
                _holoSeen[f] = v
            end
        end
        if os.clock() - _holoT0 > 180.0 then
            holoTrace('watch: 180s cap, stopping')
            Cron.Halt(_holoTimer)
            _holoTimer = nil
        end
    end)
    holoTrace(('WATCH: %d facts for "%s" (0.2s poll, transitions only, 3min cap)'):format(#facts, who))
end

-- ---- the quest-phase route (parked) -----------------------------------------------------------
--- Did the GAME actually put a puppet on the studio spot? "Phase never started" and "phase started
--- and staged nothing" are indistinguishable from the fact write alone.
local function watchBody()
    if _bodyTimer then Cron.Halt(_bodyTimer) end
    local waited = 0.0
    _bodyTimer = Cron.Every(1.0, function()
        waited = waited + 1.0
        local b = '?'
        pcall(function() b = tostring(Game.GetQuestsSystem():GetFactStr(FACT_BODY)) end)
        if b == '1' then
            Cron.Halt(_bodyTimer); _bodyTimer = nil
            studioTrace(('BODY SPAWNED -- quest-side check, t+%.0fs'):format(waited))
        elseif waited >= 30.0 then
            Cron.Halt(_bodyTimer); _bodyTimer = nil
            studioTrace('NO BODY after 30s -- Activate ran but the quest system never saw a puppet')
        end
    end)
end

local function setCallFact(v)
    local qs = Game.GetQuestsSystem()
    if not qs then studioTrace('no QuestsSystem'); return end
    pcall(function() qs:SetFactStr(FACT_CALL, v) end)
    -- Read back the write AND the canary the chain head sets -- "phase never started" and
    -- "condition never fired" are indistinguishable without it (holocall-pipeline-map 9.4.1).
    local got, alive, studio, hold = '?', '?', '?', '?'
    local mutex, started = '?', '?'
    pcall(function() got = tostring(qs:GetFactStr(FACT_CALL)) end)
    pcall(function() alive = tostring(qs:GetFactStr(FACT_ALIVE)) end)
    pcall(function() studio = tostring(qs:GetFactStr('ncn_holo_studio')) end)
    pcall(function() hold = tostring(qs:GetFactStr('ncn_holo_hold')) end)
    -- Vanilla's staging mutexes: our gate waits on BOTH being 0. Either stuck at 1 with hold=0
    -- means the gate is blocked, not broken (leaked save fact, or a live vanilla call).
    pcall(function() mutex = tostring(qs:GetFactStr('holo_setup_active')) end)
    pcall(function() started = tostring(qs:GetFactStr('holo_setup_started')) end)
    studioTrace(('holo entry: %s=%s  alive=%s  hold=%s  studio=%s  active=%s  started=%s%s'):format(
        FACT_CALL, got, alive, hold, studio, mutex, started,
        alive == '1' and '' or '  -- phase NEVER STARTED (stale archive, or attach broken)'))
    if v == 1 then watchBody()
    elseif _bodyTimer then Cron.Halt(_bodyTimer); _bodyTimer = nil end
end

-- ---- the studio, driven through the SERVICE ---------------------------------------------------
--- The subject whose pose/feed the lab buttons act on: the live call's if there is one, else the
--- one this panel brought up. ONE accessor, because the old panel's two-subject confusion is
--- exactly what made APPLY ANIM look dead during a call.
local function subjectId() return NCN.StudioSubject() end

--- IS THE BODY STILL THERE? The studio's `up` cannot answer this: it reads `_subjectKey ~= nil`,
--- which is set at Start and stays set whether or not a body exists behind it. So it never goes
--- false when the subject is culled, and the studio's own guard reports POSITION drift and stays
--- silent when there is no position to read at all.
---
--- That leaves "they were not in the feed" and "they were culled" producing identical evidence,
--- which is the exact ambiguity that cost a round before this watcher existed the first time.
--- BOTH EDGES are counted, because a loss-only log reads a flicker as a single despawn: three or
--- more flips means streaming in and out, not a one-way despawn.
---
--- Cached into plain locals for Draw, which may make no game calls.
local _watchTimer, _subjHere, _subjFlips, _watchAge, _subjSeen
local WATCH_EVERY = 2.0
--- How long a body gets to ATTACH before this calls it a failed spawn. SpawnCopyNearV polls for
--- IsSpawned AND IsAttached at 0.25s with 5s of patience, so anything under that is merely early.
local WATCH_ARRIVE = 12.0

local function startSubjectWatch()
    if _watchTimer then Cron.Halt(_watchTimer) end
    _subjHere, _subjFlips, _watchAge, _subjSeen = nil, 0, 0.0, false
    _watchTimer = Cron.Every(WATCH_EVERY, function()
        _watchAge = _watchAge + WATCH_EVERY
        local id = subjectId()

        -- NO ID YET IS THE NORMAL FIRST STATE, not a teardown. `_subjectId` is written in
        -- SpawnCopyNearV's onSpawned, which lands after our first tick -- so halting here (as the
        -- first cut of this did) blanked the row two seconds in, and took the readout away in
        -- EXACTLY the case it exists for: a spawn that never attached while the service still
        -- reports UP, because IsUp is only `_subjectKey ~= nil`.
        if not id then
            if not studioUp() then
                Cron.Halt(_watchTimer); _watchTimer = nil   -- genuinely down; nothing to watch
                return
            end
            _subjHere = false          -- claimed but not present: the honest reading
            if not _subjSeen and _watchAge >= WATCH_ARRIVE then
                studioTrace(('NO SUBJECT after %.0fs -- the spawn never attached. The studio still '
                             .. 'holds its claim and reports UP, so TEAR DOWN before rebuilding.')
                            :format(_watchAge))
                Cron.Halt(_watchTimer); _watchTimer = nil
            end
            return
        end

        local here = false
        pcall(function() here = IsDefined(Game.FindEntityByID(id)) end)
        -- Flips count only once a body has actually been seen: the claimed-but-absent opening is
        -- not a change, it is the wait.
        if _subjSeen and here ~= _subjHere then
            _subjFlips = _subjFlips + 1
            studioTrace(('subject %s at t+%.0fs (%d change%s)%s'):format(
                here and 'BACK' or 'GONE', _watchAge, _subjFlips, _subjFlips == 1 and '' or 's',
                _subjFlips >= 3 and '  -- 3+ flips: streaming in and out, not a despawn' or ''))
        end
        if here then _subjSeen = true end
        _subjHere = here
    end)
end

local function stopSubjectWatch()
    if _watchTimer then Cron.Halt(_watchTimer); _watchTimer = nil end
    _subjHere, _subjFlips, _watchAge, _subjSeen = nil, 0, 0.0, false
end

local function buildStudio(onReady)
    -- REFUSES RATHER THAN REBUILDING, unlike the old lab panel, whose BUILD opened with a teardown
    -- so it could be pressed repeatedly. Not copied: Stop() frees a claim through the spawn ledger's
    -- generation-and-wait machinery, and an immediate Start behind it races that free -- the class
    -- of bug that quarantines a tag and leaves the next CreateEntity armed to die. An extra press
    -- is cheaper than a spawn race.
    --
    -- NOTE the refusal can also fire with NO BODY in the world: IsUp is `_subjectKey ~= nil`, set
    -- at Start whether or not the lens ever streamed. That is a real state -- a half-built studio
    -- still holds the claim -- and TEAR DOWN is still the way out of it.
    if studioUp() then
        studioTrace('a studio is already up (or half-up) -- TEAR DOWN first, then BUILD. '
                    .. 'To change only the framing, press REFRAME instead.')
        return
    end
    local r = NCN.StartStudio({
        stems = { _subjectKey },
        shot = _callShot,
        -- PASSED RAW, empty string included: '' is the panel asking for NO workspot (the
        -- free-standing LOD test), which the service now distinguishes from an absent key.
        anim = _animId,
    }, function(up, why)
        studioTrace('studio ' .. (up and 'READY' or 'NOT READY') .. ': ' .. tostring(why))
        if onReady then onReady(up, why) end
    end)
    local ok = r ~= nil and r.ok == true
    studioTrace(('BUILD "%s" shot %s anim %s -> %s'):format(
        _subjectKey, _callShot,
        (_animId ~= '' and _animId or '(none -- free-standing idle, no workspot)'),
        ok and 'starting' or 'REFUSED (see the line above)'))
    if ok then startSubjectWatch() end
    return ok
end

local function tearDownStudio(deletePart)
    stopSubjectWatch()
    pcall(function() Game['NCN_HoloViewClose']() end)
    NCN.StopStudio(deletePart)
    studioTrace('torn down (forced-visible off, camera off, tagged entities '
                .. (deletePart and ('deleted: ' .. deletePart .. ' only)') or 'deleted)'))
end

local function stopStress(tearDown)
    _stressGen = _stressGen + 1
    if _stressTimer then Cron.Halt(_stressTimer); _stressTimer = nil end
    local wasRunning = _stressRunning
    local total = _stressMode == 'feed' and STRESS_CYCLES or STRESS_ISOLATE_CYCLES
    if tearDown and studioUp() then tearDownStudio() end
    if wasRunning then studioTrace(('stress STOPPED after %d/%d cycle(s)'):format(
                                   _stressDone, total)) end
    _stressDone, _stressRunning, _stressMode = 0, false, nil
end

local stressCycle
stressCycle = function(gen)
    if gen ~= _stressGen then return end
    local cycle = _stressDone + 1
    local total = (_stressMode ~= 'feed') and STRESS_ISOLATE_CYCLES or STRESS_CYCLES
    local started = buildStudio(function(up, why)
        if gen ~= _stressGen then return end
        if not up then
            studioTrace(('stress cycle %d NOT READY -- stopped: %s'):format(cycle, tostring(why)))
            stopStress(false)
            return
        end
        if _stressMode == 'feed' then
            local ok, res = pcall(function() return Game['NCN_HoloViewOpen'](512.0, true) end)
            studioTrace(ok and ('stress feed: ' .. tostring(res))
                            or 'stress feed open FAILED -- stopped')
            if not ok then stopStress(true); return end
        else
            studioTrace('stress no-feed: widget never opened')
        end
        _stressTimer = Cron.After(STRESS_FEED_S, function()
            if gen ~= _stressGen then return end
            _stressTimer = nil
            local deletePart = _stressMode == 'lens-only' and 'lens'
                            or _stressMode == 'room-only' and 'room'
                            or nil
            tearDownStudio(deletePart)
            _stressDone = cycle
            studioTrace(('stress cycle %d/%d complete'):format(cycle, total))
            if cycle >= total then
                studioTrace('stress COMPLETE')
                stopStress(false)
                return
            end
            _stressTimer = Cron.After(STRESS_GAP_S, function()
                _stressTimer = nil
                stressCycle(gen)
            end)
        end)
    end)
    if not started then
        studioTrace(('stress cycle %d build REFUSED -- stopped'):format(cycle))
        stopStress(false)
    end
end

local function startStress(mode)
    if _stressRunning then studioTrace('stress already running -- press STOP first'); return end
    if studioUp() then
        studioTrace('stress REFUSED -- TEAR DOWN the current studio first')
        return
    end
    _stressGen = _stressGen + 1
    _stressDone, _stressRunning, _stressMode = 0, true, mode
    local total = mode ~= 'feed' and STRESS_ISOLATE_CYCLES or STRESS_CYCLES
    studioTrace(('stress START: %d build/%s/teardown cycles'):format(
                total, mode == 'feed' and 'feed' or mode:upper()))
    stressCycle(_stressGen)
end

local pooledFeedCycle
pooledFeedCycle = function(gen)
    if gen ~= _stressGen then return end
    local cycle = _stressDone + 1
    local ok, res = pcall(function() return Game['NCN_HoloViewOpen'](512.0, true) end)
    if not ok then
        studioTrace(('pooled feed cycle %d open FAILED -- stopped'):format(cycle))
        stopStress(false)
        return
    end
    studioTrace(('pooled feed cycle %d/%d open: %s'):format(
                cycle, STRESS_ISOLATE_CYCLES, tostring(res)))
    _stressTimer = Cron.After(STRESS_FEED_S, function()
        if gen ~= _stressGen then return end
        _stressTimer = nil
        pcall(function() Game['NCN_HoloViewClose']() end)
        _stressDone = cycle
        studioTrace(('pooled feed cycle %d/%d closed -- no entity freed'):format(
                    cycle, STRESS_ISOLATE_CYCLES))
        if cycle >= STRESS_ISOLATE_CYCLES then
            studioTrace('pooled feed COMPLETE -- studio intentionally remains up')
            stopStress(false)
            return
        end
        _stressTimer = Cron.After(0.25, function()
            _stressTimer = nil
            pooledFeedCycle(gen)
        end)
    end)
end

local function startPooledFeedStress()
    if _stressRunning then studioTrace('stress already running -- press STOP first'); return end
    if not studioUp() then
        studioTrace('pooled feed REFUSED -- BUILD STUDIO first; this mode never creates or frees one')
        return
    end
    _stressGen = _stressGen + 1
    _stressDone, _stressRunning, _stressMode = 0, true, 'pooled'
    studioTrace(('pooled feed START: %d open/close cycles, no entity frees')
                :format(STRESS_ISOLATE_CYCLES))
    pooledFeedCycle(_stressGen)
end

local function goToStudio()
    local p = Game.GetPlayer()
    if not IsDefined(p) then studioTrace('no player'); return end
    -- LAND LOOKING AT THE SUBJECT, not at a corner of an empty box. The room is 17m across and
    -- arriving at its centre facing +Y put you staring at a wall with the person behind you.
    -- The subject spawns at a known point facing +Y, so the drop is that point shifted along -Y.
    --
    -- FALLS BACK TO CDPR'S MARKER, which is the whole point of having a fallback: the quest-phase
    -- route (ACTIVATE HOLO) stages the GAME's own body on THEIR spot, and we hold no handle to it.
    -- Refusing unless our own studio is up would make that route unreachable on foot -- which is
    -- what it was for one commit.
    local s = NCN.ReadStudio()
    local feet, src = s and s.feet, 'subject'
    if not feet then feet, src = VANILLA_MARKER, 'vanilla studio marker (no studio of ours is up)' end
    pcall(function() _home = p:GetWorldPosition() end)
    local tx, ty, tz = feet.x, feet.y - 2.5, feet.z + 1.0
    pcall(function()
        Game.GetTeleportationFacility():Teleport(p,
            Vector4.new(tx, ty, tz, 1.0), EulerAngles.new(0.0, 0.0, 0.0))
    end)
    studioTrace(('teleported to %.1f %.1f %.1f, facing the %s -- RETURN goes back')
                :format(tx, ty, tz, src))
    studioTrace('  you WILL fall: our rebuilt room has no working collision.')
end

local function goHome()
    if not _home then studioTrace('no saved position -- GO TO STUDIO first'); return end
    pcall(function()
        Game.GetTeleportationFacility():Teleport(Game.GetPlayer(),
            Vector4.new(_home.x, _home.y, _home.z, 1.0), EulerAngles.new(0.0, 0.0, 0.0))
    end)
    studioTrace('returned')
end

function Call.Draw()
    -- =========================================================================================
    -- PHONE CALL — spike 1. Can we ring, HOLD, and hang up with no .scene behind it?
    --
    -- The channel lives in cet/phone/Call.lua; these buttons are just a way in. The few raw
    -- Game.NCN_Call* calls left are the probes (State / a bare StartCall) that deliberately poke
    -- the game side without the module's bookkeeping.
    -- =========================================================================================
    if not section('Phone call (ring / hold / hang up)',
                   'Drive a voice call from script alone. Needs a FULL restart -- redscript only recompiles then.') then
        return
    end

    -- LuaJIT 2.1 is Lua 5.1: table.unpack may be nil.
    local _unpack = table.unpack or unpack   -- luacheck: ignore 143
    local function callNative(fn, ...)
        if not (Game and Game[fn]) then
            trace(fn .. ' missing -- old build, needs a FULL game restart')
            return nil
        end
        local args = { ... }
        local ok, res = pcall(function() return Game[fn](_unpack(args)) end)
        if not ok then
            trace(fn .. ' threw: ' .. tostring(res))
            return nil
        end
        return res
    end

    -- ---- who, and how the pickup behaves ------------------------------------------------------
    ImGui.SetNextItemWidth(S(200))
    local cw = ImGui.InputText('contact id##ncn_callwho', _callWho or '', 64)
    if type(cw) == 'string' then _callWho = cw end
    ImGui.SameLine()
    local ca = ImGui.Checkbox('auto-answer -> StartCall##ncn_callauto', _callAuto)
    if type(ca) == 'boolean' then _callAuto = ca end
    tip('auto-answer -> StartCall',
        'THE TEST that decides the whole design: answer, let auto-StartCall fire, then sit on',
        'the call for 60s+. If it holds with no .scene anywhere, the channel is real and the',
        'rest is wiring.',
        '',
        'THE 8s RULE: the failsafe is armed at the RING and pickup does NOT cancel it. Untick',
        'this, answer the call, and do nothing -> it hangs up on its own ~8s after the ring.',
        'That is the failure the orchestrator must never reproduce, so watch it once on purpose.')

    ImGui.SameLine()
    -- THE A/B THIS EXISTS FOR. Our studio is the default for an incoming call now; the ride is
    -- what CDPR staged. Ring the SAME character both ways on one save -- that side-by-side is the
    -- only way to judge whether our copy reads as cheap next to their real one, and it is the one
    -- question the switch was made without an answer to.
    --
    -- Plain table read (Call.RideVanilla returns a flag), so it is render-thread safe; the WRITE
    -- is enqueued like every other.
    local rideNow = false
    pcall(function() rideNow = _Call and _Call.RideVanilla and _Call.RideVanilla() or false end)
    local rv = ImGui.Checkbox('ride vanilla##ncn_ridevanilla', rideNow == true)
    if type(rv) == 'boolean' and rv ~= rideNow then
        _pending[#_pending + 1] = function()
            if not (_Call and _Call.SetRideVanilla) then
                trace('ride toggle: Call module not wired -- reload all mods')
                return
            end
            trace('incoming calls now use ' ..
                  (_Call.SetRideVanilla(rv) and 'VANILLA\'s holocall (staged characters only)'
                                            or 'OUR studio'))
        end
    end
    tip('ride vanilla',
        'OFF (default): an incoming RING uses our studio -- any character, our card, our framing,',
        'no story side effects.',
        '',
        'ON: a character CDPR staged rings as a real vanilla holocall instead -- their ring, their',
        'pickup HUD, the real story-outfitted singleton under their lighting. Better looking for',
        'the ~60 they staged, and it costs: the ride takes holo_setup_active, the global mutex all',
        '68 vanilla holocall phases respect (a leaked one rides the save and deadlocks every',
        'holocall in the game), and it bumps that character\'s real holo_<name>_calls_v_start_count.',
        '',
        'A character with no staging falls through to our ring either way -- the switch never costs',
        'anyone their call.',
        '',
        'THIS IS THE A/B: ring the same character with it off, then on, on one save. Whether our',
        'copy reads as cheap beside their real body is the open question behind the default.')

    -- ---- the gate: who the story refuses, and why ---------------------------------------------
    -- THE DEAD, ON A BUTTON. The deceased gate is the one refusal that cannot be tested by
    -- typing a wrong id (that is the no-profile path), and both of these are real vanilla
    -- contacts that survive their owner -- `jackie_dead` is the game's own id, not ours.
    -- Pick one and RING: it must refuse before the phone rings at all.
    ImGui.Text('  gate: ')
    ImGui.SameLine()
    if ImGui.Button('jackie_dead##ncn_callwho_j', S(110), 0) then _callWho = 'jackie_dead' end
    ImGui.SameLine()
    if ImGui.Button('evelyn##ncn_callwho_e', S(90), 0) then _callWho = 'evelyn' end
    ImGui.SameLine()
    if ImGui.Button('panam##ncn_callwho_p', S(90), 0) then _callWho = 'panam' end
    ImGui.SameLine()
    if ImGui.Button('Why? (story gate)', S(160), 0) then
        local who = _callWho
        _pending[#_pending + 1] = function()
            runProbe('STORY GATE for contact "' .. tostring(who) .. '"', function()
                local out = {}
                local name = NCN.ReadContactName(who)
                if name == '' then name = who end
                local npcId = NCN.ReadContactNpcId(who)
                out[#out+1] = ('contact  = %s'):format(who)
                out[#out+1] = ('name     = %s'):format(name)
                out[#out+1] = ('npcId    = %s'):format(npcId ~= '' and npcId or '(none -- default persona)')
                local gate = NCN.ReadStoryGate('', name)
                out[#out+1] = ('dead = %s  away = %s %s%s'):format(tostring(gate.dead), tostring(gate.away), gate.why,
                                                                   gate.known and '' or ' (COULD NOT READ)')
                local names = NCN.StoryFacts() or {}
                out[#out+1] = ('world_state references %d facts; those currently NON-ZERO:'):format(#names)
                local any = false
                for _, fn in ipairs(names) do
                    local f = NCN.ReadQuestFact(fn)
                    if f and f.known and f.value ~= 0 then
                        any = true
                        out[#out+1] = ('    %s = %d'):format(fn, f.value)
                    end
                end
                if not any then out[#out+1] = '    (none -- this save has no story facts set)' end
                return out
            end, false)
        end
    end
    tip('gate: jackie_dead / evelyn / panam / Why?',
        'DEAD CONTACTS: jackie_dead and evelyn are both real vanilla contacts whose owner the',
        'story has killed. RING or DIAL either one and it must refuse BEFORE the phone rings --',
        'look for "NO CALL: the story has killed this character" in the brain log. It is a',
        'different refusal from a bad id, which fails as "no profile answers to it".',
        '',
        'NOTE this gate is OURS: calling them from the GAME\'s own phone still plays whatever',
        'vanilla has for them: the adopt lane only takes a call it can RUN, and a dead contact',
        'fails that check, so we neither adopt it nor stage anyone for it.',
        '',
        'Why?: the deceased answer is three lookups deep (contact id -> display name -> name',
        'key -> world_state block -> a fact that must be BOTH referenced and set). This prints',
        'the whole chain plus every story fact currently non-zero, so "the rule is missing" and',
        '"the fact is 0 in this save" stop looking identical.')

    -- ---- the line: ring it, hold it, hang it up -----------------------------------------------
    ImGui.Text('  line: ')
    ImGui.SameLine()
    if ImGui.Button('RING', S(90), 0) then
        local who, auto, shot = _callWho, _callAuto, _callShot
        _pending[#_pending + 1] = function()
            -- Through Call.Ring: it registers the pending call so the PICKUP starts the
            -- conversation on its own. The raw native rings a phone nobody is behind.
            if auto and _Call then
                -- THE SHOT TRAVELS WITH THE RING, same as DIAL. It did not, and this is the lane
                -- the "ride vanilla" A/B exists to compare -- so the picker silently did nothing
                -- on exactly the button the comparison is made with.
                _Call.Ring(who, 'npc', { shot = shot })
                startSubjectWatch()   -- ...and the readout arms here too, not only on a dial
            else
                local r = callNative('NCN_CallRing', who, auto)
                if r ~= nil then trace(r) end
            end
        end
    end
    ImGui.SameLine()
    if ImGui.Button('DIAL (V calls)', S(120), 0) then
        local who, shot = _callWho, _callShot
        _pending[#_pending + 1] = function()
            if not _Call then
                trace('Call module not wired -- reload all mods')
                return
            end
            _Call.Dial(who, { shot = shot })
            -- ARM THE PRESENCE WATCH HERE TOO. A dialled video call brings the same studio up by
            -- another door, and the readout was the thing the old panel could not do during a
            -- call. It self-stops if this dial takes the voice lane and no studio appears.
            startSubjectWatch()
        end
    end
    ImGui.SameLine()
    if ImGui.Button('StartCall', S(90), 0) then
        _pending[#_pending + 1] = function()
            trace('StartCall -> ' .. tostring(callNative('NCN_CallStart')))
        end
    end
    ImGui.SameLine()
    if ImGui.Button('EndCall', S(90), 0) then
        _pending[#_pending + 1] = function()
            -- Through Call.End, not NCN_CallEnd directly: hanging up the WIDGET without
            -- closing the CONVERSATION leaves the turn's lines sitting unprocessed. It falls
            -- back to the bare native only if a call was never started from Lua.
            if _Call and _Call.End('player hung up') then return end
            trace('EndCall -> ' .. tostring(callNative('NCN_CallEnd')) .. '  (no Lua call was live)')
        end
    end
    ImGui.SameLine()
    if ImGui.Button('State', S(90), 0) then
        _pending[#_pending + 1] = function()
            local r = callNative('NCN_CallState')
            if r ~= nil then trace(r) end
        end
    end
    tip('RING / DIAL / StartCall / EndCall / State',
        'RING: queues IncomingCall as <contact> -> V, on OUR ring, with our studio bringing up a',
        'picture while it rings (tick "ride vanilla" above for CDPR\'s instead). An id that does',
        'not resolve is REFUSED, not rung -- the HUD would null-deref on it (CTD). Use the SMS',
        '"enumerate contacts" ids.',
        '',
        'DIAL: V calls them, framed with whatever shot the "Holo studio" section below is set to',
        '(the studio holds that preference, so it applies even with that section collapsed).',
        '',
        'StartCall / EndCall are the raw natives, deliberately kept: they poke the game side',
        'without the module\'s bookkeeping. EndCall still prefers Call.End when a Lua call is',
        'live -- hanging up the WIDGET without closing the CONVERSATION leaves the turn\'s',
        'lines sitting unprocessed.',
        '',
        'State: what the GAME thinks -- the talking fact plus the live PhoneCallInformation.')

    -- ---- the turn: what she says, and what V says back ----------------------------------------
    -- SPEAK is deliberately its own button rather than auto-firing on the answer: this step
    -- proves ONE thing -- our TTS plays on a live call -- and folding it into the answer
    -- would test the orchestrator at the same time. Press it once the call is up.
    ImGui.Text('  turn: ')
    ImGui.SameLine()
    if ImGui.Button('Say a line (LLM + TTS)', S(190), 0) then
        local who = _callWho
        _pending[#_pending + 1] = function()
            if not _Call then
                trace('Call module not wired -- reload all mods')
                return
            end
            trace('turn requested for ' .. tostring(who))
            _Call.Speak(who)
        end
    end
    ImGui.SameLine()
    if ImGui.Button('Reply (type)', S(140), 0) then
        local who = _callWho
        _pending[#_pending + 1] = function()
            if not _Call then
                trace('Call module not wired -- reload all mods')
                return
            end
            _Call.Reply(who)
        end
    end
    tip('Say a line / Reply (type)',
        'Say a line: a real brain turn with input.method="call" -- AUDIBLE, but no subtitle and',
        'no narration (nobody is standing there to read one). Same memory and profile as a',
        'text; the model is told only that V picked up, never why they were called.',
        '',
        'Reply (type): opens the native text box against a call turn so V can answer. THE OPEN',
        'QUESTION -- the call HUD eats PhoneInteract/PhoneReject, so the box may take no keys',
        'while a call is up. If nothing types, that IS the result; the fallback is voice or a',
        'fixed choice set. Type, then press TalkType again to send (Enter is not the key).')

    drawLog()
end

--- THE PICTURE. Everything that acts on a live studio, whether a call put it up or BUILD did.
function Call.DrawStudio()
    if not section('Holo studio (the picture: build / frame / aim)',
                   'Drives the DLL\'s studio (vision/Studio) -- the SAME studio a video call uses. Nothing here exists until BUILD or DIAL.') then
        return
    end

    -- ---- what is up ---------------------------------------------------------------------------
    -- Reads cached state only: Bridge's studio record and the watcher's subject line. Draw makes no game calls.
    local live = liveStudio()
    local up, shotNow = live.up == true, live.shot
    Ui.statusLine('studio:   ', up == true,
                  'UP  (shot ' .. tostring(shotNow or '?') .. ')',
                  'down -- BUILD STUDIO, or DIAL a video call')
    -- CLAIMED vs PRESENT. The line above is the service's bookkeeping; this one is whether a body
    -- is actually there. They disagree exactly when it matters: a subject that never streamed, or
    -- one that got culled out from under a studio still reporting UP.
    if _watchTimer then
        local age, flips = _watchAge or 0, _subjFlips or 0
        local plural = (flips == 1) and '' or 's'
        Ui.statusLine('subject:  ', _subjHere == true,
                      ('present  (t+%.0fs, %d change%s)'):format(age, flips, plural),
                      -- "not there yet" and "was there and went" are different answers; only the
                      -- second is a culling report.
                      _subjSeen and ('GONE  (t+%.0fs, %d change%s)'):format(age, flips, plural)
                                 or ('waiting to attach  (t+%.0fs)'):format(age))
    end

    -- ---- build / tear down --------------------------------------------------------------------
    ImGui.SetNextItemWidth(S(140))
    local sk = ImGui.InputText('subject##ncn_subj', _subjectKey, 64)
    if type(sk) == 'string' then _subjectKey = sk end
    ImGui.SameLine()
    ImGui.SetNextItemWidth(S(140))
    local an = ImGui.InputText('anim id##ncn_anim', _animId, 64)
    if type(an) == 'string' then _animId = an end

    ImGui.Text('  studio:')
    ImGui.SameLine()
    if ImGui.Button('BUILD STUDIO', S(130), 0) then
        _pending[#_pending + 1] = buildStudio
    end
    ImGui.SameLine()
    if ImGui.Button('SHOW FEED', S(110), 0) then
        _pending[#_pending + 1] = function()
            -- 512px. The feed is OUR 1024 render target shown at half size; the caller picks
            -- where it lands (NCNCallVideo.reds on a call, this view in the lab).
            local ok, res = pcall(function() return Game['NCN_HoloViewOpen'](512.0, true) end)
            studioTrace(ok and ('feed: ' .. tostring(res))
                            or 'NCN_HoloViewOpen missing -- reds needs a FULL game restart')
        end
    end
    ImGui.SameLine()
    if ImGui.Button('TEAR DOWN', S(110), 0) then
        _pending[#_pending + 1] = tearDownStudio
    end
    ImGui.SameLine()
    -- ON THE FLY: perform the current id on the LIVE subject -- no teardown, no respawn. The
    -- library's own transition logic handles the switch, and a refusal prints its reason.
    if ImGui.Button('APPLY ANIM', S(110), 0) then
        local id = _animId
        _pending[#_pending + 1] = function()
            local sid = subjectId()
            if not sid then
                studioTrace('APPLY ANIM: no subject up -- BUILD STUDIO first (or dial a video call)')
                return
            end
            local body
            pcall(function() body = Game.FindEntityByID(sid) end)
            if not IsDefined(body) then
                studioTrace('APPLY ANIM: subject id held but no body behind it')
                return
            end
            if id == '' then studioTrace('APPLY ANIM: blank id -- nothing to perform'); return end
            local threwOk, ok, msg = pcall(function()
                return require('anim/AnimLibrary').Perform(body, id,
                    function(s) studioTrace('    anim: ' .. tostring(s)) end)
            end)
            studioTrace(('APPLY ANIM "%s": %s'):format(id,
                (not threwOk) and ('THREW -- ' .. tostring(ok))
                or (ok and 'switched' or ('REFUSED -- ' .. tostring(msg)))))
        end
    end
    ImGui.SameLine()
    -- WHAT IS ACTUALLY DRAWN, which nothing outside the renderer will tell you: a body served as its
    -- baked PROXY carries ONE mesh component, a full one carries a dozen named garments.
    if ImGui.Button('MESHES', S(90), 0) then
        _pending[#_pending + 1] = function()
            local sid = subjectId()
            if not sid then
                studioTrace('MESHES: no subject up -- BUILD STUDIO first (or dial a video call)')
                return
            end
            local body
            pcall(function() body = Game.FindEntityByID(sid) end)
            if not IsDefined(body) then
                studioTrace('MESHES: subject id held but no body behind it')
                return
            end
            local look, why = require('NCNNatives').ReadLook(require('identity/Eid').Of(body))
            if not look then studioTrace('MESHES: the component walk did not answer -- ' .. tostring(why)); return end
            -- EMPTY vs UNREAD are opposite claims, and `read` exists to keep them apart.
            if not look.read then
                studioTrace('MESHES: GetComponents gave no answer -- not "no meshes", NO READING'); return
            end
            local comps = look.components or {}
            studioTrace(('MESHES: appearance "%s", %d component(s)'):format(tostring(look.appearanceName), #comps))
            local n = 0
            for _, c in ipairs(comps) do
                if c.mesh ~= '' then
                    n = n + 1
                    local path, known = '', false
                    pcall(function()
                        path, known = require('NCNNatives').MeshPathOf(c.mesh)
                    end)
                    studioTrace(('    %s %s  %s%s'):format(c.enabled and 'on ' or 'OFF',
                        tostring(c.name), (path ~= '' and path or ('hash ' .. c.mesh)),
                        known and '' or '  (path unknown)'))
                end
            end
            studioTrace(('MESHES: %d mesh-bearing component(s)'):format(n))
        end
    end
    ImGui.SameLine()
    -- THE PROXY IS A COMPONENT, not a streaming state: the 18 real meshes stay loaded beside it with
    -- their enable flag off. So this is a toggle, not a reload -- and it is a TEST, not the fix. If
    -- the engine re-asserts proxy mode on the next tick we will see it in the next MESHES read.
    if ImGui.Button('UNPROXY', S(100), 0) then
        _pending[#_pending + 1] = function()
            local sid = subjectId()
            if not sid then studioTrace('UNPROXY: no subject up -- BUILD STUDIO first'); return end
            local body
            pcall(function() body = Game.FindEntityByID(sid) end)
            if not IsDefined(body) then
                studioTrace('UNPROXY: subject id held but no body behind it'); return
            end
            local comps
            local okC = pcall(function() comps = body:GetComponents() end)
            -- NO ANSWER IS NOT AN EMPTY BODY. Toggling nothing and reporting success would read as
            -- "the proxy is not a component", which is the opposite of what we just measured.
            if not okC or not comps then
                studioTrace('UNPROXY: GetComponents gave no answer -- nothing toggled'); return
            end
            local proxied, restored, refused = 0, 0, 0
            for _, comp in ipairs(comps) do
                local mesh = ''
                pcall(function() mesh = (tostring(comp.mesh.hash):gsub('ULL$', '')) end)
                if mesh:match('^%d+$') and mesh ~= '0' then
                    local nm, path = '', ''
                    pcall(function() nm = NameToString(comp.name) end)
                    pcall(function() path = (require('NCNNatives').MeshPathOf(mesh)) end)
                    -- BY NAME **OR** PATH: an unresolved hash yields '' and would otherwise read as
                    -- "not a proxy", switching the proxy back on as if it were a garment.
                    local isProxy = (nm == 'AppearanceProxyMesh')
                                 or (path:find('\\proxy\\', 1, true) ~= nil)
                    local okT = pcall(function() comp:Toggle(not isProxy) end)
                    if not okT then refused = refused + 1
                    elseif isProxy then proxied = proxied + 1
                    else restored = restored + 1 end
                end
            end
            studioTrace(('UNPROXY: proxy off x%d, real meshes on x%d, refused x%d -- press MESHES '
                         .. 'again to see whether it held'):format(proxied, restored, refused))
        end
    end
    tip('BUILD STUDIO / SHOW FEED / TEAR DOWN / APPLY ANIM / MESHES / UNPROXY',
        'BUILD spawns the room, the camera and the subject out of bounds, through the same',
        'service a video call uses -- so what you tune here is what a call gets. The room carries',
        'its own 24 lights; there is nothing else to place.',
        '',
        'SHOW FEED puts the render on screen. TEAR DOWN removes every one of them. Nothing here',
        'exists until you press BUILD, and nothing survives TEAR DOWN.',
        '',
        'APPLY ANIM mounts a workspot on the LIVE subject without rebuilding -- type a new id,',
        'press, watch the feed. Blank = free-standing idle, which is a DIFFERENT test.',
        '',
        'MESHES lists what the live subject is actually built from. One mesh component means the',
        'engine is serving the baked proxy; a dozen named garments means the full body. Log only.',
        '',
        'UNPROXY switches the AppearanceProxyMesh off and the real meshes on. Mr. Hands spawns with',
        'all 18 of his off and the proxy on, and HIS proxy ships with no textures. Press MESHES',
        'after to see whether the engine let it stick.',
        '',
        'Needs ncn_holo.archive + ncn_holo_studio.archive mounted -- full restart only.')

    ImGui.Text('  teardown regression:')
    ImGui.SameLine()
    if ImGui.Button('LOOP x15##ncn_stressstudio', S(110), 0) then
        _pending[#_pending + 1] = function() startStress('feed') end
    end
    ImGui.SameLine()
    if ImGui.Button('NO FEED x30##ncn_stressnofeed', S(130), 0) then
        _pending[#_pending + 1] = function() startStress('no-feed') end
    end
    ImGui.SameLine()
    if ImGui.Button('LENS ONLY x30##ncn_stresslens', S(140), 0) then
        _pending[#_pending + 1] = function() startStress('lens-only') end
    end
    ImGui.SameLine()
    if ImGui.Button('ROOM ONLY x30##ncn_stressroom', S(145), 0) then
        _pending[#_pending + 1] = function() startStress('room-only') end
    end
    ImGui.SameLine()
    if ImGui.Button('POOLED FEED x30##ncn_stresspooled', S(150), 0) then
        _pending[#_pending + 1] = startPooledFeedStress
    end
    if ImGui.Button('STOP LOOP##ncn_stressstop', S(110), 0) then
        _pending[#_pending + 1] = function() stopStress(_stressMode ~= 'pooled') end
    end
    ImGui.SameLine()
    local stressTotal = _stressMode == 'feed' and STRESS_CYCLES or STRESS_ISOLATE_CYCLES
    ImGui.Text(_stressRunning and ('running ' .. tostring(_stressDone) .. '/' .. stressTotal)
                                    or 'off')
    tip('LOOP x15 / NO FEED x30 / LENS ONLY x30 / ROOM ONLY x30 / POOLED FEED x30 / STOP LOOP',
        'Repeats the exact live repro: BUILD, wait for READY, SHOW FEED for one second, TEAR DOWN,',
        'then leave two seconds for deferred frees before rebuilding. It stops on a refusal, after',
        '15 cycles, on STOP, or at the session boundary.',
        '',
        'NO FEED runs 30 full build/teardown cycles but never creates the feed widget. POOLED FEED',
        'requires a studio already up and opens/closes only the widget 30 times; it creates and frees',
        'no entities and deliberately leaves the studio up. LENS ONLY builds without a feed, then',
        'deletes the camera while retaining each room. ROOM ONLY mirrors it: it deletes the room',
        'while retaining each disabled camera. Restart after either isolation run.',
        'STOP leaves only a pooled studio up.',
        'Isolation modes intentionally accumulate the retained half; restart after running one.')

    -- ---- framing ------------------------------------------------------------------------------
    -- THE SHOT. A wrong one costs a press instead of a restart: pick, REFRAME, and if the feed is
    -- black go to FLAT -- the one rig with an in-game measurement behind it -- to tell a bad
    -- placement from a dead camera.
    --
    -- Bracketed label rather than PushStyleColor, per Mind.lua: an unproven ImGui binding throws on
    -- the RENDER thread and takes the whole panel with it. The ##id must carry the name too --
    -- ImGui keys on the part AFTER the hashes, so a shared suffix would make them all one button.
    ImGui.Text('  shot: ')
    for _, name in ipairs(SHOT_ORDER) do
        ImGui.SameLine()
        local label = (_callShot == name) and ('[' .. name .. ']') or (' ' .. name .. ' ')
        if ImGui.Button(label .. '##ncn_callshot_' .. name, S(58), 0) then
            _callShot = name
            -- THE STUDIO OWNS THE PREFERENCE, not this panel: a DIAL from anywhere else then
            -- frames the same way, instead of the framing depending on which panel was open.
            _pending[#_pending + 1] = function()
                NCN.WriteStudio({ defaultShot = name })
                Bridge.RefreshStudio()
            end
        end
    end
    ImGui.SameLine()
    if ImGui.Button('REFRAME (live)', S(130), 0) then
        local shot = _callShot
        _pending[#_pending + 1] = function()
            local r = NCN.WriteStudio({ reframe = shot })
            Bridge.RefreshStudio()
            if r and r.reframe == true then
                studioTrace('studio reframed -> ' .. shot)
            else
                studioTrace('REFRAME refused: no studio is up (BUILD or DIAL first)')
            end
        end
    end
    tip('shot / REFRAME (live)',
        'Framing is the thing most likely to come up wrong on a dial, and the point of the',
        'picker is that a wrong one costs a press instead of a restart.',
        '',
        'The pick is remembered by the STUDIO, so the next call framed with no explicit shot',
        'uses it too.',
        '',
        'REFRAME REPLACES the lens rather than turning it. Runtime aiming does work (the',
        '"cannot be aimed" reading of 08-12 was a yaw sign error), but the spawn-time aim is the',
        'path with a clean on-screen measurement behind it, and it is the shape vanilla uses --',
        'their camera is a fixed world node.')

    -- ---- aim: the two bisects -----------------------------------------------------------------
    -- What is holding her eyes, and whether the look-at reaches this body at all. Both cost a
    -- press and neither needs a restart, which is what makes them measurements rather than fixes
    -- nobody checked.
    ImGui.Text('  aim:  ')
    ImGui.SameLine()
    if ImGui.Button('FACE BIND: toggle##ncn_facebind', S(170), 0) then
        _pending[#_pending + 1] = function()
            if not (_Call and _Call.FaceBound) then
                studioTrace('Call module not wired -- reload all mods')
                return
            end
            local bound, live = _Call.FaceBound()
            if not live then
                studioTrace('FACE BIND: no video call is up (DIAL first)')
                return
            end
            local ok, why = _Call.SetFaceBind(not bound)
            studioTrace('FACE BIND -> ' .. tostring(why) .. (ok and '' or '  (REFUSED)'))
        end
    end
    ImGui.SameLine()
    if ImGui.Button('GAZE: swing to V##ncn_gazeswing', S(150), 0) then
        _pending[#_pending + 1] = function()
            local s = NCN.ReadStudio()
            if not (s and s.up == true) then
                studioTrace('GAZE swing: no studio is up (BUILD or DIAL first)')
                return
            end
            local r = NCN.WriteStudio({ gazeAt = s.gazeTarget == 'player' and 'lens' or 'player' })
            Bridge.RefreshStudio()
            studioTrace('GAZE swing -> ' .. tostring(r and r.gazeAt))
        end
    end
    ImGui.SameLine()
    if ImGui.Button(('eyes part: %s##ncn_gazeeyes'):format(tostring(live.gazeEyes ~= false)),
                    S(150), 0) then
        _pending[#_pending + 1] = function()
            local s = NCN.ReadStudio()
            local r = NCN.WriteStudio({ gazeEyes = not (s and s.gazeEyes == true) })
            Bridge.RefreshStudio()
            local now = r and r.gazeEyes == true
            studioTrace('gaze Eyes part -> ' .. tostring(now)
                  .. (now and '  -- her eyes should come ONTO the lens on an angled shot'
                           or '  -- back to head-only: eyes should miss by the orbit angle'))
        end
    end
    tip('FACE BIND / GAZE: swing to V / eyes part',
        'FACE BIND -- our facial solver and the engine\'s eye-led look-at both write the same',
        'bones on a video call. Toggle it off and watch her eyes: if they find the lens with',
        'the face unbound, the solver is what was holding them, and the fix belongs there',
        'rather than in the gaze. Costs the TTS mouth while it is off, which is why it is a',
        'toggle and not a setting.',
        '',
        'GAZE: swing to V -- whether the look-at reaches this body at all. V is kilometres away',
        'in another direction, so pointing her there is the biggest angular change available.',
        'WATCH HER HEAD, not her eyes. (08-12: her head turns -- so the look-at reaches her,',
        'and the aim point is what was wrong, not the mechanism.)',
        '',
        'eyes part -- measured 08-12: her head comes round onto an off-axis lens correctly and',
        'her gaze misses it by the orbit angle, because bodyPart = "Eyes" names the leading',
        'part but only a LookAtPartRequest carries `suppress`, the authority to override the',
        'workspot clip animating her eyes straight out of her body. FLAT looked right only',
        'because its orbit is 0, so that error is zero. OFF reproduces the bug on a live call.')

    -- ---- go and look at it yourself -----------------------------------------------------------
    ImGui.Text('  visit:')
    ImGui.SameLine()
    if ImGui.Button('GO TO STUDIO', S(130), 0) then
        _pending[#_pending + 1] = goToStudio
    end
    ImGui.SameLine()
    if ImGui.Button('RETURN', S(90), 0) then
        _pending[#_pending + 1] = goHome
    end
    ImGui.SameLine()
    -- PARKED ROUTE, kept on one row and clearly labelled. See holo-studio.md 4.
    if ImGui.Button('ACTIVATE HOLO##ncn_holoact', S(130), 0) then
        _pending[#_pending + 1] = function() setCallFact(1) end
    end
    ImGui.SameLine()
    if ImGui.Button('DEACTIVATE##ncn_holodeact', S(110), 0) then
        _pending[#_pending + 1] = function() setCallFact(0) end
    end
    tip('GO TO STUDIO / RETURN / ACTIVATE HOLO / DEACTIVATE',
        'GO TO STUDIO teleports V into the room to look at the lighting and the pose with their',
        'own eyes -- the feed cannot show you where the lens is standing. RETURN goes back to',
        'where you were. You WILL fall: our rebuilt room has no working collision.',
        '',
        'ACTIVATE HOLO is the PARKED quest-phase route (holo-studio.md 4): it flips our gate so',
        'the GAME spawns its own panam_holo body on the studio workspot -- the real, story-',
        'outfitted singleton rather than our copy. It is kept because that is the only path to',
        'that body; nothing in the shipped studio depends on it, and a community body is',
        'population-culled at range no matter what the quest side does.',
        '',
        'The readback prints holo_setup_active / holo_setup_started -- vanilla\'s global staging',
        'mutexes. Either stuck at 1 with hold=0 means the gate is BLOCKED, not broken (a leaked',
        'save fact, or a live vanilla call).')

    drawLog()
end

--- THE VANILLA RIDE (holo-studio.md 1). RAW triggers, none of our gates, no studio, no camera --
--- the ring, the pickup HUD and the staged lit body are all CDPR's.
function Call.DrawRide()
    if not section('Vanilla holocall (the ride: pickup / reject / ring-out / hang-up)',
                   'Fires holo_<stem>_calls_v_start_activate raw and logs every fact transition to the brain log [holo].') then
        return
    end
    -- The ride writes the SAME ring and the same log as the call section above, under its own
    -- [holo] tag: one phone, one timeline.
    local trace = holoTrace   -- luacheck: ignore 431

    ImGui.SetNextItemWidth(S(200))
    local hw = ImGui.InputText('holo contact stem##ncn_holowho', _holoWho or '', 64)
    if type(hw) == 'string' then _holoWho = hw end

    local function ring(fam)
        local who = tostring(_holoWho or ''):lower()
        _pending[#_pending + 1] = function()
            _holoFam = fam
            holoWatch(who)   -- instrumentation armed BEFORE the fire
            -- Through the CHANNEL, not a raw fact: HoloCall marks the call OURS, and the
            -- conversation (typing + voice) attaches when the line goes live.
            if _Call and _Call.HoloCall then
                if not _Call.HoloCall(who, fam) then
                    trace('HoloCall refused -- see the [call] lines above')
                end
            else
                trace('Call.HoloCall missing -- reload all mods')
            end
        end
    end

    if ImGui.Button('RING (holo video)', 0, 0) then ring('holo') end
    ImGui.SameLine()
    if ImGui.Button('RING (audio only)', 0, 0) then ring('audio') end
    ImGui.SameLine()
    if ImGui.Button('END (fact)', 0, 0) then
        local who, fam = tostring(_holoWho or ''):lower(), _holoFam
        _pending[#_pending + 1] = function()
            -- A ride in flight hangs up through the channel (End fires the end fact AND
            -- closes the conversation); the raw fact stays as the fallback for a call fired
            -- outside the channel.
            if _Call and _Call.Busy and _Call.Busy() then
                _Call.End('panel END')
                trace('END: hung up through the channel')
                return
            end
            local e = holoEntry(who)
            local fe = e and e[fam]
            if not (fe and fe['end']) then
                trace(('no %s end fact for "%s"'):format(fam, who))
                return
            end
            local ok = pcall(function() Game.GetQuestsSystem():SetFactStr(fe['end'], 1) end)
            trace(('END %s: SetFactStr(%s, 1) -> %s'):format(fam, fe['end'],
                                                            ok and 'written' or 'THREW'))
        end
    end
    ImGui.SameLine()
    if ImGui.Button('WATCH STOP', 0, 0) then
        if _holoTimer then Cron.Halt(_holoTimer); _holoTimer = nil; trace('watch stopped') end
    end
    tip('RING (holo video) / RING (audio only) / END (fact) / WATCH STOP',
        'THE FIVE RUNS the integration needs (one RING each, from anywhere in the city):',
        '  1  answer and just listen -- canned VO or silence?',
        '  2  reject the call',
        '  3  ignore the ring (~6s timeout)',
        '  4  answer, then hang up via the HUD',
        '  5  answer, then END (fact)',
        'After each: which facts moved, and does a re-RING work.',
        '',
        'HYPOTHESIS to confirm: holo_setup_started=1 IS the pickup moment; a reject/ring-out',
        'leaves it 0 and clears holo_setup_active by itself.',
        '',
        'The watcher polls every fact the integration could hang on at 0.2s, logs TRANSITIONS',
        'only with t+ offsets, and caps itself at 180s.')

    drawLog()
end

--- The session boundary FORGETS; it never undoes (holo-studio.md 2.3). A dying world takes NO
--- engine calls -- every Game.GetXxxSystem() stub reads the world pointer off the GameInstance and
--- AVs once it is null, and pcall catches none of it; both 08-11 CTDs were exactly that. Halting a
--- Cron timer is pure Lua and is the one thing this path MAY do.
---
--- The studio's own entities are the DLL's, dropped by NCN_SessionBump.
--- What is ours is the two watchers: a fact poller that survives into the next session logs 180s of
--- noise that LOOKS like the new session's facts.
function Call.OnSessionEnd()
    stopStress(false)
    if _holoTimer then Cron.Halt(_holoTimer); _holoTimer = nil end
    if _bodyTimer then Cron.Halt(_bodyTimer); _bodyTimer = nil end
    stopSubjectWatch()   -- Cron.Halt + table writes only; no engine call on this path
    _home = nil
end

function Call.Init(d)
    d = d or {}
    _Call = d.Call
end

return Call
