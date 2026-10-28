--[[
panels/Anim.lua -- play an animation on an NPC, author the spot it happens at, and probe both.

Workspots are the only animation API the game gives us, so "play a clip" is really "put them in a
spot that has that clip baked". The spot-authoring and diagnostics sections are nested inside the
animation section in the window, so they are nested functions here too.
]]

local Anim = {}

local Ui = require('debug/Ui')
local S = Ui.S
local section = Ui.section
local help = Ui.help
local tip = Ui.tip
local Bridge = require('debug/Bridge')
local _live = Bridge.live

-- TEMPORARY (2026-08-18): the dynamic-workspot probe below reads DYN_TEST_WS as its default path
-- and nothing declared it, so it resolved to nil -- luacheck caught it, and in game an empty input
-- box would have called PlayWorkspot(npc, nil) rather than doing nothing visible.
--
-- Declared here as a plain default so the gate passes and the box opens on something real. Verified
-- present in data/anim_library.json. Whoever owns this probe should decide whether the default
-- belongs here at all or should come from the library list.
local DYN_TEST_WS = 'base\\workspots\\common\\ground\\generic__stand_ground_cigarette__smoke__01.workspot'

-- THIS PANEL'S OWN HOSTS. Its three bare probes used to spawn untagged, and an untagged spawn opens
-- by deleting every host that carries the shared tag -- i.e. all of them. Tagged, a probe can only
-- ever take its own. Prefixed with the shared host tag so the load sweep and the reaper still see it
-- as a host (docs/design/parallel-scenes.md).
local PROBE_TAG = 'ncn_anim_host_probe'
-- THE PANEL DROPS THIS ONE, NOT THE REAPER. A probe host is deliberately standing with nobody
-- mounted on it -- which is precisely what the reaper looks for -- so it has to be declared.
require('NCNNatives').ReserveHostTag(PROBE_TAG)
local _pending = Bridge.pending
local _adultOn, _adultAt = false, -1   -- NCN.AdultContent, read on the game thread: never a native from Draw
local _posePick, _posePickAt = false, -1   -- the DLL's mid-scene pose switch, the same way
local Probe = require('debug/Probe')
local probeWrite = Probe.Write
local AnimTarget = require('debug/AnimTarget')
local ItpLine = require('debug/ItpLine')
local animTargetNpc = AnimTarget.animTargetNpc
local animPartnerNpc = AnimTarget.animPartnerNpc
local animPlaceArg = AnimTarget.animPlaceArg
local ANIM_PAIR_MODES = AnimTarget.PAIR_MODES
local ANIM_CAM_MODES = AnimTarget.CAM_MODES
local ANIM_SCOPES = AnimTarget.SCOPES
local ANIM_PLACES = AnimTarget.PLACES
local _cfg = require('debug/Cfg')
local Party = require('npc/Party')
local NCN = require('NCNNatives')
local Routines = require('npc/Routines')
-- At module load, never per frame: a per-frame require cost 0.3 ms/frame once already.
local Status   = require('npc/Status')
local Destination = require('npc/Destination')
local RoutineTravel = require('npc/RoutineTravel')
-- The move trace's switch as last written; this panel draws on the render thread, the DLL is asked on the game one.
local _moveTraceOn  = false
local RoutineRoster = require('debug/RoutineRoster')

-- WHO HAS TO FINISH before the scene winds down. `all_climax` is the shipped default -- both of
-- them -- and the order here is the order of the modes in the combo.
-- READ ONCE, LAZILY: readEndOn asks the DLL for the merged config, which is not a per-frame cost. The cache is
-- the panel's per Cfg's header, and only a write here can move it.
local END_ON_MODES = { 'both must finish', 'either one ends it', 'never (manual stop only)' }
local END_ON_KEYS  = { 'all_climax', 'first_climax', 'manual' }
local _endOnIdx    = nil
local _peakS       = nil   -- intimacy.time_to_peak_s, the pace of a whole scene
local _maxSceneS   = nil   -- intimacy.max_scene_s, the ceiling that ends one

-- Which destination the routine Fire button uses. A panel-local debug pick; the real source is a
-- schedule or the NPC's own reason to go somewhere, and neither exists yet.
-- A FIXED POINT BY DEFAULT, not `home`: the warp is being watched, and a destination that moves --
-- V, or an address that varies by NPC -- means no two firings are comparable. This is the spot in
-- V's flat that 13 measured arrivals were aimed at. Overwrite the box for anything else.
-- ONE COPY, because the two `or DEFAULT_GOAL` fallbacks below would otherwise each hold their own
-- coordinate and the box would disagree with what a nil actually fires.
local DEFAULT_GOAL = 'CUSTOM_SPOT:-1382.3,1274.8,123.2'
local _routineGoal = DEFAULT_GOAL

-- MAY THEY COME IN. Off = arriving at V's own flat stops them at the front door, which is what a
-- visitor does. On = they walk through it to the destination.
local _letInside = false

-- Game seconds to compress a routine trip into. '' is OFF -- the real ETA, which is what ships.
-- A cross-city walk is minutes of game time, so watching leave -> travel -> arrival end to end
-- otherwise means standing about for the middle of it.
local _routineFastS = ''

-- RUNG 1's TEST SURFACE (npc-routines.md §11). Here rather than in its own panel because a routine
-- step IS an animation dispatch, and "why did step 3 skip" is what the "What can they do here?"
-- button next door already answers one level down.
local _routineIds  = {}    -- template ids, filled by Reload
local _routinePick = 1

-- WHO Fire acts on. The look-at latch freezes the moment this overlay opens and can never name a
-- body-less NPC -- which is exactly who `arrival` is for. Entry 1 keeps the old behaviour.
local _routineWho     = { 'aimed at / party' }
local _routineWhoId   = { false }
local _routineWhoPick = 1

local _AIControl, _AnimDouble, _AnimLibrary, _Bodies, _json

-- The drag preview, on the game thread: one queued at a time, reading the latest transform when it runs.
local _previewArgs
local function previewNow()
    if _previewArgs then _AnimLibrary.PreviewAt(_previewArgs[1], _previewArgs[2], animTargetNpc()) end
end
local function queuePreview(aid, spot)
    _previewArgs = { aid, spot }
    for _, f in ipairs(_pending) do if f == previewNow then return end end
    _pending[#_pending + 1] = previewNow
end
local _Intimacy
local _CollisionProbe
local _NCN                      -- the native bridge; nil until Init, like every dep above
-- EMPTY, NOT A PATH. We ship no audio, and a machine-local default baked into a deployed Lua file
-- is the same class of value as a deploy destination (hazard 9) -- it would be wrong for everyone
-- but its author, while looking authoritative. Type a pack root here; nothing persists it yet.
local _sfxRoot = ''
local _sfxWhy  = ''             -- why the last button did nothing, shown rather than swallowed
-- ISOLATION SWITCH. Set false and the whole collision block below vanishes from the panel, so
-- "is the missing Debug window caused by the collision UI" is one flag and one deploy, not a bisect.
local COLLISION_UI = true

-- Workspot-HOST probe (CyberScript archive): spawn the invisible host at the copy's feet
-- and play a clip on her. Proves spawn->PlayInDeviceSimple->SendJumpToAnimEnt end to end.
local function resolvePanamCopy(line)
    local id = _AIControl and _AIControl.GetCopyId and _AIControl.GetCopyId('panam')
    local npc
    if id then pcall(function() npc = Game.FindEntityByID(id) end) end
    if not IsDefined(npc) then line('no spawned Panam copy -- summon her first'); return nil end
    return npc
end

local function hostSpawnAtPanam()
    local out = { '', '=== host: spawn at panam ===' }
    local function line(s) out[#out + 1] = tostring(s); print('[NCN] ' .. tostring(s)) end
    local npc = resolvePanamCopy(line)
    if npc then
        local pos
        pcall(function() pos = npc:GetWorldPosition() end)
        -- Orientation from her FACING (forward vector -> yaw -> quat): GetWorldOrientation
        -- on a DES-spawned puppet reported identity, so the host ignored her rotation.
        local rot
        pcall(function()
            local fwd = npc:GetWorldForward()
            if fwd then
                local yaw
                local okH = pcall(function() yaw = Vector4.Heading(fwd) end)
                if not okH or type(yaw) ~= 'number' then
                    yaw = math.deg(math.atan2(-fwd.x, fwd.y))
                end
                rot = EulerAngles.new(0, 0, yaw):ToQuat()
                line(('host yaw from her facing: %.0f deg'):format(yaw))
            end
        end)
        if pos then
            -- NOT WHILE ANYTHING IS ANIMATING. The guard used to ask SceneRunning, which counts
            -- SCENE records only -- so three solo-posed NPCs sailed past it and this probe took all
            -- three hosts. Ask the engine how many hosts are standing instead: solo, paired and the
            -- studio's all carry the shared tag, so one question covers every case.
            --
            -- nil is NOT zero. NCN.ReadOwnedIds answers nil for "could not ask", and treating that as "none
            -- standing" is how the guard would wave through the one case it exists to stop.
            local hosts = NCN.ReadHosts()
            if hosts == nil then
                line('cannot tell what is animating right now -- not spawning a bare host')
                return
            end
            if #hosts > 0 then
                line(('%d host(s) already standing -- stop what is animating first (this probe is '
                      .. 'tagged, but a bare host next to a live one is still confusing)'):format(#hosts))
                return
            end
            -- TAGGED, like every other spawner. An untagged one opens with DeleteTagged(shared) and
            -- every host carries that -- so this probe used to delete the world's hosts on its way in.
            local hid = _AIControl.SpawnAnimHost(pos, rot, { tag = PROBE_TAG })
            line(hid and 'host spawning at her feet -- give it a second, then press a play button'
                     or 'SpawnAnimHost failed (see console)')
        else
            line('could not read her position')
        end
    end
    probeWrite(out)
end

local _hostProp = nil   -- {item=..., slot=...} currently in her hand, so switch/stop can clean up

local function hostDetachProp(npc, line)
    if _hostProp then
        local _, diag = NCN.DetachProp(npc, _hostProp.item, _hostProp.slot)
        line('prop off: ' .. tostring(diag))
        line('removed prop ' .. _hostProp.item)
        _hostProp = nil
    end
end

local function hostPlayOnPanam(comp, clip, label, prop)
    return function()
        local out = { '', '=== host: ' .. label .. ' ===' }
        local function line(s) out[#out + 1] = tostring(s); print('[NCN] ' .. tostring(s)) end
        local npc = resolvePanamCopy(line)
        if npc then
            local isFol = false
            pcall(function() isFol = _AIControl.IsFollower(npc) end)
            if isFol then
                line('freeing her from FOLLOW for the test (re-enable afterwards).')
                pcall(function() _AIControl.FreeFollower(npc) end)
            end
            hostDetachProp(npc, line)   -- switching animation drops the previous prop
            if prop then
                local okP, diagP = NCN.AttachProp(npc, prop.item, prop.slot)
                line(('prop %s -> %s: %s'):format(prop.item, prop.slot, diagP or tostring(okP)))
                _hostProp = prop
            end
            local ok, diag = NCN.PlayHost(npc, comp, clip, PROBE_TAG)
            line(diag)
            if ok then line('watch her: pose change = host route WORKS. "Host: stop" releases her.') end
        end
        probeWrite(out)
    end
end

-- PRAYING, and the choice is the test: it is nothing like the smoke workspot the pool starts on, so
-- a success cannot be the placeholder showing through. Present in data/pose_workspots.tsv.
local DYN_TEST_WS   = 'base\\workspots\\church\\ground\\generic__stand_ground__pray__01.workspot'

-- Spot resource -> our host slot: sit-at-spot plays the spot's OWN workspot when we
-- carry it. Extend by adding slots in tools/make_anim_host_mod.py.
local SPOT_TO_SLOT = {
    ['generic__sit_barstool_bar_lean_front_can__drink__02'] = 'ncn_sit_barstool',
    ['generic__sit_couch_lean_back__watch_poledancing__01'] = 'ncn_sit_couch',
}
local function slotForSpot(ws)
    for pat, comp in pairs(SPOT_TO_SLOT) do
        if tostring(ws):find(pat, 1, true) then return comp end
    end
    return nil
end

-- THE placement-free furniture flow: nearest FREE sitting spot WE carry the resource for,
-- she WALKS there (AIMoveToCommand), then the host spawns on the spot's AUTHORED transform
-- and plays the spot's OWN workspot -- CDPR's alignment + entry animation, zero math of ours.
local function hostSitAtSpot()
    local out = { '', '=== host: sit at indexed spot ===' }
    local function line(s) out[#out + 1] = tostring(s); print('[NCN] ' .. tostring(s)) end
    local npc = resolvePanamCopy(line)
    if not npc then probeWrite(out); return end

    local pos
    pcall(function() pos = npc:GetWorldPosition() end)
    if not pos then line('could not read her position'); probeWrite(out); return end

    local raw
    pcall(function() raw = Game.NCN_WorkspotSpotsNear(pos.x, pos.y, pos.z, 25.0, 24) end)
    local okJ, spots = pcall(function() return _json.decode(raw) end)
    if not okJ or type(spots) ~= 'table' then line('index query failed'); probeWrite(out); return end

    local busy = {}
    do
        for _, r in ipairs(require('NCNNatives').WorkspotNodeCaptures()) do
            if r.hash and not r.free then busy[(tostring(r.hash):gsub('ULL', ''))] = true end
        end
    end

    local pick, comp
    for _, s in ipairs(spots) do
        local c = slotForSpot(s.ws)
        if c and not busy[s.id] then pick, comp = s, c; break end
    end
    if not pick then
        line('no free spot nearby whose resource we carry (need barstool-drink or couch-watch here)')
        probeWrite(out); return
    end

    local d = math.sqrt((pos.x - pick.x)^2 + (pos.y - pick.y)^2 + (pos.z - pick.z)^2)
    line(('spot id=%s  %.1fm  slot=%s'):format(pick.id, d, comp))
    line('resource: ' .. tostring(pick.ws))
    line(('spot at (%.2f, %.2f, %.2f) -- exact authored transform'):format(pick.x, pick.y, pick.z))

    local isFol = false
    pcall(function() isFol = _AIControl.IsFollower(npc) end)
    if isFol then
        line('freeing her from FOLLOW (re-enable afterwards).')
        pcall(function() _AIControl.FreeFollower(npc) end)
    end

    -- Walk her to the spot first, then host + mount. MoveTo is the proven command.
    local dest = Vector4.new(pick.x, pick.y, pick.z, 1.0)
    local sent, sendWhy = NCN.SendMove(npc, dest, 1.0, 'walk')
    line(sent and 'walking them over...' or ('the walk did not go out: ' .. tostring(sendWhy)))

    local Cron = require('lib/Cron')
    local Bodies = require('identity/Bodies')
    -- A REF, resolved on every tick. This is the longest fuse in the debug tree: a 12s walk poll that
    -- then nests a 5s host poll, and nothing cancels a Cron job at a session boundary -- so a load
    -- during either one kept reading, and then COMMANDING, a body from the world we left.
    local ref = Bodies.Ref(npc)
    local waited = 0.0
    local timer
    timer = Cron.Every(0.25, function()
        waited = waited + 0.25
        local her = Bodies.Get(ref)
        if not her then Cron.Halt(timer); print('[NCN] walk abandoned: she is not in this world'); return end
        local herPos
        pcall(function() herPos = her:GetWorldPosition() end)
        local dd = herPos and math.sqrt((herPos.x - pick.x)^2 + (herPos.y - pick.y)^2) or 99
        if dd < 1.6 or waited >= 12.0 then
            Cron.Halt(timer)
            if dd >= 1.6 then print('[NCN] walk timed out at %.1fm -- mounting anyway (slide covers it)') end
            _AIControl.SpawnAnimHost(dest, Quaternion.new(pick.qi, pick.qj, pick.qk, pick.qr),
                                     { tag = PROBE_TAG })
            local waited2 = 0.0
            local t2
            t2 = Cron.Every(0.25, function()
                waited2 = waited2 + 0.25
                local body = Bodies.Get(ref)
                if not body then Cron.Halt(t2); return end
                if _AIControl.HostReady(PROBE_TAG) then
                    Cron.Halt(t2)
                    local _, diag = NCN.PlayHost(body, comp, nil, PROBE_TAG)
                    print('[NCN] ' .. tostring(diag))
                    probeWrite({ tostring(diag), 'watch her: authored sit on real furniture.' })
                elseif waited2 >= 5.0 then
                    Cron.Halt(t2)
                    print('[NCN] host did not spawn within 5s (ncn_anim_host.archive deployed + restarted?)')
                    probeWrite({ 'host did not spawn within 5s' })
                end
            end)
        end
    end)
    probeWrite(out)
end

local function hostStopPanam()
    local out = { '', '=== host: stop ===' }
    local function line(s) out[#out + 1] = tostring(s); print('[NCN] ' .. tostring(s)) end
    local npc = resolvePanamCopy(line)
    if npc and _AnimLibrary and _AnimLibrary.Stop then
        -- Route through AnimLibrary.Stop so detachActive kills the action's world VFX (shower steam)
        -- + props + redress, not just the host. HostStop alone leaves the standalone emitter running.
        _AnimLibrary.Stop(npc, line)
    elseif npc then
        hostDetachProp(npc, line)
        -- PROBE_TAG, not the body's own. This button releases a body the PROBE mounted, and the
        -- probe spawned under its own tag -- so HostStop(npc) derived ncn_anim_host_<eid>, dropped a
        -- tag nothing had ever spawned under, left the probe host standing, and said "host deleted".
        local dropped = NCN.StopHost(npc, PROBE_TAG)
        line(dropped and 'released + probe host deleted' or 'released (no probe host to delete)')
    else
        -- OUR PROBE HOST, not every host in the world. With no body to release, this branch used to
        -- reach for DeleteAnimHost and take whatever else was animating with it.
        NCN.DropHost(PROBE_TAG)
        line('probe host deleted (no copy to release)')
    end
    probeWrite(out)
end

function Anim.Draw()
    -- =========================================================================================
    -- ANIMATIONS — data-driven from data/anim_library.json (ncn_anim_host.archive). One button
    -- per manifest action, run on the SPAWNED PANAM COPY through AnimLibrary.Perform -- the same
    -- code path the LLM [ACTION:] route will use. Add an animation = add a manifest row + rerun
    -- tools/make_anim_host_mod.py + deploy (full restart). Open by default: this is a feature.
    -- =========================================================================================
    if section('Animations (smoke / sit / dance / ...)',
               'Play authored animations on whoever you are aiming at, else a party member, '
               .. 'else the Panam copy.', true) then
        if not (_AnimLibrary and _AnimLibrary.Actions) then
            ImGui.Text('AnimLibrary not wired -- reload all mods.')
        else
            local acts = _AnimLibrary.Actions()
            if #acts == 0 then
                ImGui.Text('0 actions loaded -- data/anim_library.json missing or unparsable.')
                ImGui.Text('(archive needs a FULL restart; the manifest just needs Reload.)')
            else
                -- Single-actor grid (skip synced -- those need two actors, below).
                local single, synced = {}, {}
                for _, a in ipairs(acts) do
                    if a.kind == 'synced' then synced[#synced + 1] = a else single[#single + 1] = a end
                end
                -- SAY WHO. The buttons used to be hardwired to the Panam copy and silent about
                -- it, so pressing one with anybody else selected looked like a broken feature.
                ImGui.Text('target: ' .. tostring(_live.animTarget or 'nobody')
                           .. '   (aim at an NPC to change it)')

                -- THE TWO CONTROLS YOU REACH FOR CONSTANTLY, AT THE TOP. Both used to sit below
                -- ~1000 lines of button grid and the whole authoring block, which meant
                -- scrolling past everything to stop an animation or reload the manifest -- the
                -- two things done most often while testing.
                if ImGui.Button('STOP / release', S(130), 0) then
                    _pending[#_pending + 1] = function()
                        -- Release whoever is aimed at AND their actual partner -- StopSynced
                        -- looks the pair up itself, so the second actor cannot be guessed wrong.
                        local lead = animTargetNpc()
                        if not IsDefined(lead) then lead = Game.GetPlayer() end
                        _AnimLibrary.StopSynced(lead, nil, function(s) print('[NCN][anim] ' .. tostring(s)) end)
                        local v = Game.GetPlayer()
                        if IsDefined(_AnimLibrary.SyncedPartner(v)) then
                            _AnimLibrary.StopSynced(v, nil, function(s) print('[NCN][anim] ' .. tostring(s)) end)
                        end
                        -- RELEASE THE STAND-IN TOO, and unconditionally: the double is not part
                        -- of any pair the library knows about, and the failure it prevents is an
                        -- invisible V left standing in the room. Cleanup is a no-op when there
                        -- is nothing to clean, so STOP is always safe to press.
                        if _AnimDouble then
                            pcall(function() _AnimDouble.Cleanup() end)
                        end
                    end
                end
                ImGui.SameLine()
                if ImGui.Button('Reload manifest', S(130), 0) then
                    local n, err = _AnimLibrary.Reload()
                    print('[NCN][anim] reload: ' .. (n and (tostring(n) .. ' actions') or tostring(err)))
                end

                -- WHERE, for every button below (single-actor AND paired). 'auto' leaves the
                -- manifest in charge; the rest force it, so the same pose can be tried in place
                -- and then on a bed without editing data.
                ImGui.Text('Location:'); ImGui.SameLine(); ImGui.SetNextItemWidth(S(150))
                local li = ImGui.Combo('##anim_place', (_live.animPlaceIdx or 1) - 1,
                                       ANIM_PLACES, #ANIM_PLACES)
                if type(li) == 'number' then _live.animPlaceIdx = li + 1 end
                local placeArg = animPlaceArg(_live.animPlaceIdx)
                if placeArg and placeArg ~= 'here' then
                    ImGui.SameLine()
                    ImGui.Text(('(needs a %s within reach, else it plays in place)'):format(placeArg))
                end

                -- 29 buttons at 120px over 4 columns was 8 rows of wall. 5 narrower columns
                -- halves the height without truncating any id.
                ImGui.Text(string.format('%d actions.  * = walks them to furniture first.', #single))
                for i, a in ipairs(single) do
                    local label = a.id .. (a.place == 'furniture' and ' *' or '')
                    if ImGui.Button(label .. '##anim', S(104), 0) then
                        local id = a.id
                        _pending[#_pending + 1] = function()
                            local npc, who = animTargetNpc()
                            if not IsDefined(npc) then
                                print('[NCN][anim] nobody to act on -- aim at an NPC, or have '
                                      .. 'somebody in the party')
                                return
                            end
                            print('[NCN][anim] target: ' .. tostring(who))
                            local _, msg = _AnimLibrary.Perform(npc, id, function(s)
                                print('[NCN][anim] ' .. tostring(s)); probeWrite({ '[anim] ' .. tostring(s) })
                            end, { place = placeArg })
                            print('[NCN][anim] ' .. id .. ': ' .. tostring(msg))
                        end
                    end
                    if (i % 5) ~= 0 and i < #single then ImGui.SameLine() end
                end

                -- Two-actor (synced): the NPC you aim at plus V or the next party member with a body.
                -- Which side each plays is the cast's. Rows with no mod, or switched off, are hidden.
                local availSynced = {}
                for _, a in ipairs(synced) do
                    if _AnimLibrary.RequiredModAvailable(a) and not _AnimLibrary.Withheld(a) then
                        availSynced[#availSynced + 1] = a
                    end
                end
                -- =====================================================================
                -- SEX AND PAIRED ANIMATIONS: who, the poses, the settings, the running scene, and
                -- the debug tools last.
                ImGui.Separator()
                -- THE SEX PART ONLY WITH ADULT CONTENT ON. Off, the pose list already drops every
                -- intimate row (AnimLibrary.Withheld), so what stays is the non-sex pairs.
                if os.clock() - _adultAt > 1.0 then
                    _adultAt = os.clock()
                    _pending[#_pending + 1] = function() _adultOn = require('NCNNatives').AdultContent() end
                end
                local adultOn = _adultOn
                if adultOn then
                    ImGui.TextColored(1.0, 0.75, 0.4, 1.0, 'SEX & PAIRED ANIMATIONS -- two people, one pose')
                else
                    ImGui.TextColored(1.0, 0.75, 0.4, 1.0, 'PAIRED ANIMATIONS -- two people, one pose')
                    ImGui.SameLine(); ImGui.Text('(sex poses hidden: adult content is off)')
                end
                local drawPairDebug, drawContactSound   -- assigned below, drawn at the bottom
                if #availSynced > 0 then
                    -- WHO is in the pair. The cast picks who takes which side (NCN.ReadCast).
                    ImGui.Text('Who:'); ImGui.SameLine(); ImGui.SetNextItemWidth(S(150))
                    local pi = ImGui.Combo('##anim_pair', (_live.animPairIdx or 1) - 1,
                                           ANIM_PAIR_MODES, #ANIM_PAIR_MODES)
                    if type(pi) == 'number' then _live.animPairIdx = pi + 1 end
                    local pairMode = ANIM_PAIR_MODES[_live.animPairIdx or 1]
                    -- Where V watches from -- see ANIM_CAM_MODES. Nothing to do with the NPCs'
                    -- heads: those keep glancing whichever camera is chosen.
                    ImGui.SameLine()
                    ImGui.Text('Camera:'); ImGui.SameLine(); ImGui.SetNextItemWidth(S(110))
                    local ci = ImGui.Combo('##anim_cam', (_live.animCamIdx or 1) - 1,
                                           ANIM_CAM_MODES, #ANIM_CAM_MODES)
                    if type(ci) == 'number' then _live.animCamIdx = ci + 1 end
                    local camMode = ANIM_CAM_MODES[_live.animCamIdx or 1]
                    local camArg = (camMode == 'free look' and 'free')
                                or (camMode == 'orbit' and 'orbit')
                                or (camMode == 'roam' and 'roam') or nil
                    if camArg == 'orbit' or camArg == 'roam' then ItpLine.Draw(_pending) end
                    -- THE PAIR'S DEBUG TOOLS, drawn at the bottom of the section under their own header
                    -- (drawPairDebug below) -- defined here because they sit beside what they probe.
                    drawPairDebug = function()
                    -- STALL WATCH. A pair whose contact stops moving is logged as [stall] and kicked.
                    local stallOn = NCN.ReadStallWatch() == true
                    local stallWant = select(1, ImGui.Checkbox('kick a stuck pair##anim_stall', stallOn))
                    if stallWant ~= stallOn then
                        _pending[#_pending + 1] = function() NCN.WriteStallWatch(stallWant) end
                    end
                    tip('No contact pair moving for 0.2 s is a stuck pose: its clips are rebuilt,',
                        'then 0.5 s later its loop goes back to its start. Each kick is a [stall]',
                        'line in the brain log. On from load (synced-freeze.md).')
                    local kickOn = NCN.ReadStallKick() == true
                    local kickWant = select(1, ImGui.Checkbox('kicks (off: only logged)##anim_kick', kickOn))
                    if kickWant ~= kickOn then
                        _pending[#_pending + 1] = function() NCN.WriteStallKick(kickWant) end
                    end
                    local paceOn = NCN.ReadIntimacyPace() == true
                    local paceWant = select(1, ImGui.Checkbox('intimacy pace##anim_pace', paceOn))
                    if paceWant ~= paceOn then
                        _pending[#_pending + 1] = function() NCN.WriteIntimacyPace(paceWant) end
                    end
                    tip('The pose glides slower or quicker with the gauge (intimacy-system.md 6.3).',
                        'Off puts every scene back at the shipped speed.')
                    end   -- drawPairDebug

                    -- CONTACT AND BODY SOUND, one section: the cues are what the contacts are measured for.
                    drawContactSound = function()
                    -- COLLISION. Draws each actor's ragdoll volumes and names the deepest overlap.
                    -- Guarded like the button above: a panel newer than init.lua has a nil dep.
                    --
                    -- COLLISION_UI = false REMOVES THIS BLOCK ENTIRELY -- the isolation switch for
                    -- "is the missing Debug window mine or not". Nothing below runs, so if the window
                    -- is still gone with this off, the cause is somewhere else.
                    if COLLISION_UI then
                    -- DRAWING only. The measuring itself is production now and the SCENE decides
                    -- whether it runs (the DLL's ContactWatch::WantsContact); this forces volumes for whatever
                    -- is on screen, including poses production skips.
                    local colliding = _CollisionProbe and _CollisionProbe.IsForced()
                    local want = select(1, ImGui.Checkbox('draw contact volumes##anim_collide',
                                                          colliding or false))
                    if want ~= (colliding or false) then
                        _pending[#_pending + 1] = function()
                            if not _CollisionProbe then
                                print('[NCN][collision] not wired -- deploy init.lua too'); return
                            end
                            _CollisionProbe.SetForced(want)
                        end
                    end
                    -- ALL THREE PAIRS, SIMULTANEOUSLY. They are independent -- shaft/face and
                    -- face/groin are routinely both in contact at once -- so the old readout, built
                    -- on the single DEEPEST overlap, could only ever show whichever was winning and
                    -- made the others look like they were not firing.
                    local pairs_ = _CollisionProbe and _CollisionProbe.Pairs()
                    if pairs_ and pairs_[1] then
                        for _, p in ipairs(pairs_) do
                            if p.touching then
                                ImGui.TextColored(1.0, 0.45, 0.35, 1.0,
                                    ('  %s %s  CONTACT %.3fm'):format(p.dir, p.pair, p.depth))
                            else
                                ImGui.TextColored(0.55, 0.55, 0.55, 1.0,
                                    ('  %s %s  clear   %.3fm'):format(p.dir, p.pair, p.depth))
                            end
                        end
                    end

                    -- The engine's debug draw is inert in a retail build, so the capsule axis and the
                    -- anchor bone are measured instead of looked at. One shot, into the log.
                    if ImGui.Button('calibrate capsules##anim_collide_cal', S(150), 0) then
                        _pending[#_pending + 1] = function()
                            if not _CollisionProbe then
                                print('[NCN][collision] not wired -- deploy init.lua too'); return
                            end
                            local npc = animTargetNpc()
                            _CollisionProbe.Calibrate(npc)
                        end
                    end
                    -- ONLY THE THREE WE AUTHOR, on by default. With the rig's 22 in play the deepest
                    -- contact is always a thigh against a shin and the dots that matter are lost in
                    -- forty others.
                    if _CollisionProbe and _CollisionProbe.AuthoredOnly then
                        local only = _CollisionProbe.AuthoredOnly()
                        local wantOnly = select(1, ImGui.Checkbox(
                            'groin/shaft/face only##anim_collide_only', only))
                        if wantOnly ~= only then
                            _pending[#_pending + 1] = function()
                                _CollisionProbe.SetAuthoredOnly(wantOnly)
                            end
                        end
                        help('On: the rig\'s 22 ragdoll volumes are still READ (the face comes off '
                             .. 'the head box, the body frame needs four slots) but take no part in '
                             .. 'collision, drawing or the log. So "no contact" means the three we '
                             .. 'author did not meet -- which is the statement worth making.')
                    end

                    -- LIVE SIZES. These three volumes are the only numbers in the system somebody
                    -- has to JUDGE -- the rig's are CDPR's and measured. A restart per guess is the
                    -- difference between tuning them and not. `bake` prints them to paste back.
                    if _CollisionProbe and _CollisionProbe.Tuning then
                        local t = _CollisionProbe.Tuning()
                        local KNOBS = {
                            { 'shaftFwd',    'shaft reach (m)' },
                            { 'shaftLen',    'shaft half-length (m)' },
                            { 'shaftRadius', 'shaft radius (m)' },
                            -- SIGNED. Both of these sit BELOW the Hips bone, which is at the pelvis
                            -- centre -- so a knob clamped at zero cannot reach the right value at
                            -- all. That was the bug, not the default.
                            { 'shaftUp',     'shaft height (m, -lower)', 0.002, -0.30, 0.30 },
                            { 'shaftPitch',  'shaft pitch (deg, -down)', 1.0, -90.0, 90.0 },
                            { 'groinFwd',    'groin forward (m)' },
                            { 'groinUp',     'groin height (m, -lower)', 0.002, -0.30, 0.30 },
                            { 'groinRadius', 'groin radius (m)' },
                            { 'faceFwd',     'mouth forward (m)' },
                            { 'faceUp',      'mouth up/down (m)', 0.002, -0.30, 0.30 },
                            { 'faceRadius',  'mouth radius (m)' },
                        }
                        for _, k in ipairs(KNOBS) do
                            ImGui.SetNextItemWidth(S(120))
                            -- Pitch is degrees and signed, so it carries its own step and range;
                            -- everything else is metres clamped to something anatomical.
                            local nv = select(1, ImGui.DragFloat(
                                k[2] .. '##ncn_col_' .. k[1], t[k[1]],
                                k[3] or 0.002, k[4] or 0.0, k[5] or 0.60))
                            if nv ~= t[k[1]] then
                                local key, val = k[1], nv
                                _pending[#_pending + 1] = function()
                                    _CollisionProbe.Tune(key, val)
                                end
                            end
                        end
                        if ImGui.Button('bake sizes to log##ncn_col_dump', S(150), 0) then
                            _pending[#_pending + 1] = function() _CollisionProbe.Dump() end
                        end
                        help('Drag while a scene runs and watch the "clear gap" shrink in the brain log '
                             .. '([colltrace], opt-in: log.tags "all,colltrace"). '
                             .. 'The gap IS the tuning signal: it says how much further the shaft has '
                             .. 'to reach. Then press bake and paste the line into anim/ContactWatch.h '
                             .. '-- nothing here persists across a restart, by design.')
                    end

                    help('Two spheres and a line per volume, drawn by the ENGINE (a CET panel '
                         .. 'cannot draw a line at all). The volumes are CDPR\'s own ragdoll set '
                         .. 'read off the live rig -- 22 of them, nothing authored by us. Only the '
                         .. 'bones that carry a slot can be placed yet; the count is logged per '
                         .. 'body. Read-only, 10 Hz, and the depths go to the brain log as [colltrace].')
                    end   -- COLLISION_UI

                    -- BODY SOUND. Beside the collision block because it is the other half of it:
                    -- these cues are what those contacts are measured FOR. Load points the bus at a
                    -- pack root (we ship no audio), warm decodes, play auditions one cue at V.
                    ImGui.Separator()
                    ImGui.Text('Body sound:')
                    do
                        local st = _NCN and _NCN.SfxStatus()
                        if not st then
                            ImGui.Text('no sfx natives -- the DLL is older than this panel')
                        else
                            ImGui.Text(string.format('device %s   pack %s   %d/%d sounding',
                                       tostring(st.device), st.pack ~= '' and st.pack or '(none)',
                                       st.sounding or 0, st.slots or 0))
                            -- THE TWO COUNTERS, because the once-per-cue log line cannot show
                            -- either symptom: a doubled cue and a single one produce the same one
                            -- line. `played` climbing at twice the stroke rate is the doubling;
                            -- `dropped` leaving zero is the pool starving. `measuring` names the
                            -- SOUND consumer specifically: the OR'd gate went permanently true when
                            -- arousal became a reader, so printing it would say yes on an install
                            -- with no pack -- which is the case this line exists to diagnose.
                            local cons = _CollisionProbe and _CollisionProbe.Consumers
                                         and _CollisionProbe.Consumers() or nil
                            ImGui.Text(string.format('played %d   dropped %d   measuring %s',
                                       st.played or 0, st.dropped or 0,
                                       cons and tostring(cons.sound) or '?'))
                            if st.busy then ImGui.Text('working: ' .. tostring(st.job)) end
                            -- The reason is shown, never swallowed: "no such cue", "still warming"
                            -- and "no device" are different problems and a silent button names none.
                            if st.error and st.error ~= '' then
                                ImGui.TextColored(1, 0.5, 0.3, 1, st.error)
                            end
                            if _sfxWhy ~= '' then ImGui.Text('last play: ' .. _sfxWhy) end

                            _sfxRoot = select(1, ImGui.InputText('pack root##ncn_sfx_root',
                                                                 _sfxRoot, 200))
                            if ImGui.Button('load##ncn_sfx_load', S(70), 0) then
                                _pending[#_pending + 1] = function()
                                    local ok, why = _NCN.SfxLoadPacks(_sfxRoot)
                                    -- `ok` means THE WORKER STARTED, not that a pack resolved --
                                    -- the walk finishes later and can find nothing. So nothing is
                                    -- armed from here: ContactWatch derives it from the loaded
                                    -- pack, which is the fact that actually matters.
                                    _sfxWhy = ok and 'loading' or ('load: ' .. tostring(why))
                                end
                            end
                            ImGui.SameLine()
                            if ImGui.Button('warm all##ncn_sfx_warm', S(80), 0) then
                                _pending[#_pending + 1] = function()
                                    local ok, why = _NCN.SfxWarm(nil)
                                    _sfxWhy = ok and 'warming' or ('warm: ' .. tostring(why))
                                end
                            end
                            ImGui.SameLine()
                            if ImGui.Button('stop##ncn_sfx_stop', S(60), 0) then
                                _pending[#_pending + 1] = function() _NCN.SfxStopAll() end
                            end

                            -- ITS OWN FADER, not the voice one: that exists to lift a quiet TTS
                            -- source, and a recorded pack would sit ~8 dB over speech on it. Above
                            -- 1 is allowed on purpose -- a quietly recorded pack has to be able to
                            -- reach speech, and nothing downstream caps it.
                            local g = select(1, ImGui.SliderFloat('sfx volume##ncn_sfx_vol',
                                                                  st.gain or 1.0, 0.0, 4.0))
                            if g and math.abs(g - (st.gain or 1.0)) > 0.001 then
                                _pending[#_pending + 1] = function() _NCN.SfxGain(g) end
                            end
                            help('Live, and NOT persisted -- audio.sfx_volume in config.json is '
                                 .. 'what survives a restart. Find the number here, put it there.')

                            for _, c in ipairs(st.cues or {}) do
                                local label = string.format('%s##ncn_sfx_p_%s', c.cue, c.cue)
                                if ImGui.Button(label, S(120), 0) then
                                    local cue = c.cue
                                    _pending[#_pending + 1] = function()
                                        -- At V, because the listener is V's head: a cue at the
                                        -- origin is inaudible, which is the failure this proves.
                                        local p = Game.GetPlayer()
                                        local w = IsDefined(p) and p:GetWorldPosition() or nil
                                        local ok, why = _NCN.SfxPlay(cue, w and w.x or 0,
                                                                     w and w.y or 0, w and w.z or 0,
                                                                     1.0, 0)
                                        _sfxWhy = ok and (cue .. ' played')
                                                      or (cue .. ': ' .. tostring(why))
                                    end
                                end
                                ImGui.SameLine()
                                ImGui.Text(string.format('%d takes  %s', c.takes or 0,
                                           c.warm and 'warm' or 'cold'))
                            end
                        end
                        help('We ship NO audio. Point this at a pack root on disk -- the walk and '
                             .. 'the decode both run off the game thread, so load and warm return '
                             .. 'at once and the status line above is how you see them finish.')
                    end
                    end   -- drawContactSound

                    -- Resolve the pair the same way for a single action and for a sequence.
                    local function syncedPair()
                        local npc, npcWho = animTargetNpc()
                        if not IsDefined(npc) then
                            return nil, nil, 'no NPC -- aim at one, or have somebody in the party'
                        end
                        -- V FIRST, so a pose the cast leaves as given anchors at V's feet as it always did.
                        if pairMode == 'V + NPC' then
                            return Game.GetPlayer(), npc, nil, 'V', npcWho
                        end
                        local follower, fWho = animPartnerNpc(npc)
                        if not IsDefined(follower) then
                            return nil, nil, 'no second actor -- a synced action needs TWO people. '
                                             .. 'Recruit another, summon the copy, or pick "V + NPC".'
                        end
                        return npc, follower, nil, npcWho, fWho
                    end

                    -- V CANNOT PLAY THESE, so V ALWAYS PLAYS THROUGH THE DOUBLE -- the same rule the
                    -- [ACTION: Intimate] path follows. Paired animations are authored for TPP rigs and
                    -- V is an FPP puppet: forced, the rig deforms (docs/research/v-in-paired-animations.md).
                    local function isV(e) return NCN.CheckIsV(e) end

                    -- ONE ROUTE TO A PAIR, for every button that needs two actors -- `go(a, b, report)`
                    -- receives them with V already swapped for a stand-in when that is wanted.
                    --
                    -- THE SEQUENCE BUTTON COMES THROUGH HERE TOO. It used to call syncedPair itself,
                    -- so with the double switched ON a single pose used a stand-in while a sequence
                    -- of the same poses ran on V's own FPP rig -- measured 12:18, `lead=V[eid=1ULL]`.
                    -- One setting, two behaviours, directly under a comment claiming otherwise.
                    --
                    -- The spawn is ASYNC (the body has to stream in), which is why this takes the
                    -- play as a callback rather than returning a pair.
                    local function withSyncedPair(tag, go)
                        local lead, follower, err, leadWho, fWho = syncedPair()
                        if err then print('[NCN][anim] ' .. err); return end
                        local function report(s)
                            print('[NCN][anim] ' .. tostring(s))
                            probeWrite({ '[' .. tag .. '] ' .. tostring(s) })
                        end
                        if _AnimDouble and (isV(lead) or isV(follower)) then
                            report(('%s + %s -- V plays through a double'):format(
                                tostring(leadWho), tostring(fWho)))
                            local ok, why = _AnimDouble.Start(function(body)
                                if isV(lead) then go(body, follower, report)
                                else go(lead, body, report) end
                            end, function(reason)
                                print('[NCN][anim] double failed: ' .. tostring(reason))
                            end, report)
                            if not ok then print('[NCN][anim] double: ' .. tostring(why)) end
                            return
                        end
                        print(('[NCN][anim] %s: %s + %s'):format(tag, tostring(leadWho), tostring(fWho)))
                        go(lead, follower, report)
                    end

                    local function playSynced(id, opts)
                        withSyncedPair('synced', function(a, b, report)
                            local _, msg = _AnimLibrary.PerformSynced(a, b, id, report, opts)
                            print('[NCN][anim] ' .. id .. ': ' .. tostring(msg))
                        end)
                    end

                    ImGui.Text(('Poses (%d) -- %s + %s; who takes which side is the cast\'s:'):format(
                        #availSynced, tostring(_live.animTarget or 'nobody'),
                        (pairMode == 'V + NPC') and 'V' or 'the nearest other body'))
                    for i, a in ipairs(availSynced) do
                        if ImGui.Button(a.id .. '##synced', S(118), 0) then
                            local id = a.id
                            _pending[#_pending + 1] = function()
                                playSynced(id, { place = placeArg, camera = camArg })
                            end
                        end
                        -- 39 poses at 150px over 3 columns was 13 rows. Four narrower columns
                        -- brings it to 10 and still fits `ponc_missionary_01`.
                        if (i % 4) ~= 0 and i < #availSynced then ImGui.SameLine() end
                    end
                    -- TWO CAUSES, NAMED APART: a missing mod and a pose we switched off (a pack, or
                    -- adult content) are different problems with different fixes.
                    local noMod, withheld = 0, 0
                    for _, a in ipairs(synced) do
                        if not _AnimLibrary.RequiredModAvailable(a) then noMod = noMod + 1
                        elseif _AnimLibrary.Withheld(a) then withheld = withheld + 1 end
                    end
                    if noMod > 0 then
                        ImGui.Text(('(%d more hidden -- required mod not loaded)'):format(noMod))
                    end
                    if withheld > 0 then
                        ImGui.Text(('(%d more hidden -- switched off: a pack, or adult content)'):format(withheld))
                    end

                    -- SEQUENCE: run a whole category back to back on one pair, one pose every
                    -- `hold` seconds, re-mounting on the host the first step anchored.
                    ImGui.Separator()
                    _live.animSeqHold = ImGui.SliderFloat('hold (seconds)##seq',
                                                          _live.animSeqHold or 12.0, 2.0, 60.0)
                    _live.animSeqLoop = select(1, ImGui.Checkbox('loop##seq', _live.animSeqLoop or false))
                    -- Group the available synced ids by their id prefix (ponc_missionary_01 ->
                    -- "missionary"), so each category is one button.
                    local cats, catOrder = {}, {}
                    for _, a in ipairs(availSynced) do
                        local cat = a.id:match('^ponc_(%a+)_%d+$') or 'other'
                        if not cats[cat] then cats[cat] = {}; catOrder[#catOrder + 1] = cat end
                        cats[cat][#cats[cat] + 1] = a.id
                    end
                    ImGui.Text('Sequence a whole category on the pair:')
                    for i, cat in ipairs(catOrder) do
                        if ImGui.Button(('%s (%d)##seq'):format(cat, #cats[cat]), S(150), 0) then
                            local ids = cats[cat]
                            _pending[#_pending + 1] = function()
                                withSyncedPair('seq', function(a, b, report)
                                    local _, msg = _AnimLibrary.PerformSyncedSequence(a, b, ids, {
                                        hold = _live.animSeqHold, loop = _live.animSeqLoop,
                                        place = placeArg, camera = camArg, report = report,
                                    })
                                    print('[NCN][anim] sequence ' .. cat .. ': ' .. tostring(msg))
                                end)
                            end
                        end
                        if (i % 3) ~= 0 and i < #catOrder then ImGui.SameLine() end
                    end
                end

                -- ------------------------------------------------------------------------
                -- HOW IT IS GOING. The BARS are not here -- they are a native ink card
                -- (reds/NCNIntimacyHud.reds), because they are a thing to watch WHILE a scene plays
                -- and nobody is looking at the debug overlay then. What stays here is the authoring
                -- half: which pose, whether the model can rate it, and the controls.
                --
                -- THE CAP TICK ON THE CARD IS THE OBSERVATION: start `embrace` and the fill must STOP
                -- at the white mark. If it walks past, the rates in anim_library.json are wrong and
                -- nothing built on top of them is worth writing.
                if adultOn then
                ImGui.Separator()
                do
                    -- WHO HAS WHAT, AND WHO LEADS (the DLL's cast settings). Anatomy picks the sides; the
                    -- role only breaks a tie, and V's role wins over the NPC's.
                    ImGui.Text('Who has a penis, who leads:')
                    local NCN = require('NCNNatives')
                    local ROLES, ROLE_LABELS = { '', 'dom', 'sub' }, { 'unset', 'dominant', 'submissive' }
                    local function roleRow(key, label)
                        local set = NCN.ReadCastSetting(key)
                        if not set then ImGui.Text(label .. ': settings unread (old DLL?)'); return end
                        local hasP = set.penis == true
                        local p = select(1, ImGui.Checkbox(label .. ' has a penis##pen_' .. key, hasP))
                        if p ~= hasP then NCN.WritePenisFlag(key, p) end
                        ImGui.SameLine()
                        local idx = 1
                        for i, r in ipairs(ROLES) do if r == set.role then idx = i end end
                        ImGui.SetNextItemWidth(S(120))
                        local pick = ImGui.Combo('##role_' .. key, idx - 1, ROLE_LABELS, #ROLE_LABELS)
                        if type(pick) == 'number' and pick + 1 ~= idx then NCN.WriteLeadRole(key, ROLES[pick + 1]) end
                    end
                    local castSession = (NCN.ReadCastSetting('V') or {}).session
                    roleRow('V', 'V')
                    if ImGui.Button('Pick target NPC##role', 0, 0) then
                        _pending[#_pending + 1] = function()
                            local npc = animTargetNpc()
                            local key = IsDefined(npc) and _AnimLibrary.ActorKeyOf(npc) or nil
                            _live.roleKey = (key ~= 'V') and key or nil
                            _live.roleName = _live.roleKey and _AnimLibrary.ActorNameOf(npc) or nil
                            _live.roleGen = castSession
                        end
                    end
                    -- A pick from a world we have left names somebody else's eid now.
                    if _live.roleKey and _live.roleGen ~= castSession then
                        _live.roleKey, _live.roleName = nil, nil
                    end
                    if _live.roleKey then
                        ImGui.SameLine()
                        roleRow(_live.roleKey, tostring(_live.roleName or _live.roleKey))
                    else
                        ImGui.SameLine(); ImGui.Text('(no NPC picked)')
                    end
                end
                ImGui.Separator()
                ImGui.Text('Scene settings:')
                local ist = _Intimacy and _Intimacy.State and _Intimacy.State() or nil
                ImGui.Text('Intimacy: ' ..
                           tostring(_Intimacy and _Intimacy.Status and _Intimacy.Status() or 'not wired'))
                if _Intimacy and _Intimacy.SetHud then
                    -- THE OFF SWITCH. A readout that cannot be turned off is a readout in every
                    -- screenshot; and if the card ever misbehaves this is how it stops.
                    local was = _Intimacy.HudEnabled()
                    local on = select(1, ImGui.Checkbox('show the HUD card##int', was))
                    if on ~= was then _pending[#_pending + 1] = function() _Intimacy.SetHud(on) end end
                end
                if _AnimLibrary and _AnimLibrary.SceneCameraModes then
                    -- Which camera [ACTION: Intimate] takes. The combo above this one feeds the
                    -- panel's OWN buttons; an action has no operator to read it.
                    local modes = _AnimLibrary.SceneCameraModes()
                    local cur = _AnimLibrary.SceneCamera()
                    local idx = 1
                    for i, m in ipairs(modes) do if m == cur then idx = i end end
                    ImGui.Text('Scene camera (actions):'); ImGui.SameLine()
                    ImGui.SetNextItemWidth(S(110))
                    local pick = ImGui.Combo('##int_cam', idx - 1, modes, #modes)
                    if type(pick) == 'number' and modes[pick + 1] ~= cur then
                        local okC, now = _AnimLibrary.SetSceneCamera(modes[pick + 1])
                        print('[NCN][anim] scene camera -> ' .. tostring(now)
                              .. (okC and '' or ' (refused)'))
                    end
                end
                do
                    -- ASK V FIRST. Off by default: today's behaviour is that the gate passing IS the
                    -- start. On, the money card asks and nothing mounts until V presses Y.
                    local Actions = require('npc/Actions')
                    if Actions.SetAskPlayerFirst then
                        local cur = Actions.AskPlayerFirst()
                        local want = select(1, ImGui.Checkbox('ask V before a scene starts##int', cur))
                        if want ~= cur then Actions.SetAskPlayerFirst(want) end
                    end
                end
                if _AnimLibrary and _AnimLibrary.SetModelPosePicking then
                    -- Off by default: given 44 unlabelled ids the chat model re-picks the pose it is
                    -- already in. The resolver is unaffected.
                    -- The DLL's switch: read and written on the game thread, never a native from Draw.
                    if os.clock() - _posePickAt > 1.0 then
                        _posePickAt = os.clock()
                        _pending[#_pending + 1] = function() _posePick = _AnimLibrary.ModelPosePicking() end
                    end
                    local cur = _posePick
                    local want = select(1, ImGui.Checkbox('chat model may change pose mid-scene##int',
                                                          cur))
                    if want ~= cur then
                        _posePick = want
                        _pending[#_pending + 1] = function() _posePick = _AnimLibrary.SetModelPosePicking(want) end
                    end
                end

                -- HOW LONG A SCENE TAKES. `time_to_peak_s` is the seconds from nothing to a climax at
                -- full stimulation, so it IS the pace of the whole scene -- every other rate in the
                -- model divides by it. 180 is three minutes of thrusting before anybody finishes.
                -- READ THE LIVE VALUE, never a literal. Anchored to a default, the first nudge
                -- writes that default back and silently undoes whatever was configured.
                if _peakS == nil then _peakS = _cfg.readTimeToPeak() end
                ImGui.SetNextItemWidth(S(240))
                local np = ImGui.SliderFloat('seconds to climax##ncn_peak', _peakS, 20.0, 300.0, '%.0fs')
                if type(np) == 'number' and math.abs(np - _peakS) > 0.5 then
                    _peakS = np
                    -- Written to config, which the DLL re-reads on its generation poll: this applies
                    -- live AND is what the next launch starts with.
                    _pending[#_pending + 1] = function()
                        local r = _NCN and _NCN.ConfigSet
                                  and _NCN.ConfigSet('intimacy.time_to_peak_s',
                                                     tostring(math.floor(np)))
                        -- A refusal answers nil or {ok=false}. Re-read rather than keep showing a
                        -- value that never landed, which is the same lie the anchor above was.
                        if not (r and r.ok) then _peakS = nil end
                    end
                end
                ImGui.SameLine()
                ImGui.Text('(the pace; strokes buy the seconds, so a still pose buys none)')

                -- THE CEILING, AND IT IS THE ONE THAT ACTUALLY ENDS THINGS. The gauge climbs on
                -- strokes now, so a scene that is not being driven never finishes on its own -- this
                -- is what stops it. Reaching it does NOT grant a climax; it just ends the animation.
                if _maxSceneS == nil then _maxSceneS = _cfg.readMaxScene() end
                ImGui.SetNextItemWidth(S(240))
                local nm = ImGui.SliderFloat('scene timeout##ncn_maxscene', _maxSceneS,
                                             30.0, 600.0, '%.0fs')
                if type(nm) == 'number' and math.abs(nm - _maxSceneS) > 0.5 then
                    _maxSceneS = nm
                    _pending[#_pending + 1] = function()
                        local r = _NCN and _NCN.ConfigSet
                                  and _NCN.ConfigSet('intimacy.max_scene_s',
                                                     tostring(math.floor(nm)))
                        if not (r and r.ok) then _maxSceneS = nil end
                    end
                end
                ImGui.SameLine()
                ImGui.Text('(ends it there, climax or not; paused time is not spent)')

                -- WHEN IT ENDS ITSELF. The model's condition, written to config.json and picked up
                -- by the generation poll a second or two later -- so this both applies live and is
                -- what the next launch starts with.
                if _endOnIdx == nil then
                    local cur = _cfg.readEndOn()
                    _endOnIdx = 1
                    for i, k in ipairs(END_ON_KEYS) do if k == cur then _endOnIdx = i end end
                end
                ImGui.Text('Ends when:'); ImGui.SameLine(); ImGui.SetNextItemWidth(S(210))
                -- Combo returns a TUPLE (index, changed); reading it as one value writes `true`
                -- into the index and the list picks nothing forever.
                local ei = ImGui.Combo('##int_endon', _endOnIdx - 1, END_ON_MODES, #END_ON_MODES)
                if type(ei) == 'number' and (ei + 1) ~= _endOnIdx then
                    _endOnIdx = ei + 1
                    local key = END_ON_KEYS[_endOnIdx]
                    _pending[#_pending + 1] = function()
                        -- The verdict is PRINTED: a refused write leaves the combo showing a mode
                        -- the model is not using, which is the one failure that looks like nothing.
                        if _cfg.writeEndOn(key) then
                            print('[NCN][intimacy] ends when: ' .. key
                                  .. ' -- live within a second or two, and kept for next launch')
                        else
                            _endOnIdx = nil    -- re-read: show what is actually in the file
                        end
                    end
                end
                tip('Whose climax winds the scene down. Both is the default.',
                    'After the condition is met the scene plays out its afterglow',
                    '(intimacy.afterglow_s) and THEN tears itself down: both',
                    "unmounted, redressed, and V's stand-in removed.",
                    '"never" waits for STOP -- but intimacy.max_scene_s (900s) still',
                    'winds it down regardless, so nothing runs forever unattended.',
                    'Writes intimacy.end_on -- so it holds for the next launch too.')
                ImGui.Separator()
                ImGui.Text('Running scene:')
                if not ist then
                    ImGui.Text('  no scene running.')
                else
                    ImGui.Text(('  stage %s   %0.0fs   speed %.2fx   pose %s'):format(
                        tostring(ist.stage), tonumber(ist.elapsed) or 0,
                        tonumber(ist.speed) or 1.0,
                        tostring((ist.pose ~= '' and ist.pose) or '-')))
                    for _, act in ipairs(ist.actors or {}) do
                        -- The numbers in text as well as on the card: the card is for watching, this
                        -- is for reading a value off while authoring rates.
                        -- NAME AND KEY BOTH, here and only here: the card shows the name, but while
                        -- authoring you need the key that the rates and the facts are filed under.
                        ImGui.Text(('  %s (%s) [%s]  %.3f / cap %.2f  stim %.2f%s'):format(
                            tostring(act.name or act.npcId), tostring(act.npcId), tostring(act.side),
                            tonumber(act.arousal) or 0, tonumber(act.cap) or 0,
                            tonumber(act.stim) or 0,
                            (tonumber(act.climaxes) or 0) > 0
                                and ('   climaxed x' .. tostring(act.climaxes)) or ''))
                    end
                    -- THE REFUSAL IS PRINTED. Nudge returns false in afterglow, where the model
                    -- integrates nothing -- and a button that reports nothing looks identical to a
                    -- button that worked, which is how twenty presses went into a scene that was
                    -- already over (2026-08-19). The DLL log carries the reason.
                    local function nudge(which, act)
                        if not act then return end
                        if not _Intimacy.Nudge(act.npcId, 0.10, 'panel') then
                            print(('[NCN][intimacy] nudge %s refused -- stage is %s. Nothing moves '
                                   .. 'past a climax unless "Ends when" is set to never.')
                                  :format(which, tostring(ist.stage)))
                        end
                    end
                    if ImGui.Button('Nudge A +0.10##int', S(140), 0) then
                        nudge('A', (ist.actors or {})[1])
                    end
                    ImGui.SameLine()
                    if ImGui.Button('Nudge B +0.10##int', S(140), 0) then
                        nudge('B', (ist.actors or {})[2])
                    end
                end
                end   -- adultOn: the settings and the running scene
                -- LAST, AND FOLDED: the tools for chasing a freeze, then a missing contact or a cue.
                ImGui.Separator()
                if drawPairDebug and ImGui.CollapsingHeader('Debug: freeze watch, anim culling##ncn_pair_dbg') then
                    drawPairDebug()
                end
                if adultOn and drawContactSound
                   and ImGui.CollapsingHeader('Contact & body sound##ncn_contact_sound') then
                    drawContactSound()
                end
            end
            -- ============================================================================
            -- SPOT AUTHORING. Pick a spot, decide which animations belong there, and turn each
            -- one until it reads right. Saved to data/anim_placements.json.
            --
            -- The transform is a JUDGEMENT, not a measurement: the host is spawned on the spot's
            -- own transform, so the furniture's rotation is already applied and what is left is
            -- how the POSE should sit in the room.
            --
            -- Everything is keyed on the KIND of spot (bed / chair / sofa / shower / ...), so it
            -- is authored once and holds on every piece of that furniture in the city.
            ImGui.Separator()
            if section('Spot authoring (spot -> tag anims -> move/turn -> chain -> save)',
                       'Tag which animations suit a kind of spot, place them, and chain them.',
                       true) then
                if ImGui.Button('Find furniture near me (all 4 sources)##auth', 0, 0) then
                    _pending[#_pending + 1] = function()
                        local who = animTargetNpc()
                        if not IsDefined(who) then who = Game.GetPlayer() end
                        -- All three sources, not just the live index: our placed apartment
                        -- coordinates (shower/toilet/couch/bed) and NIF markers have no
                        -- workspot path, and those are exactly the ones worth authoring.
                        -- 10m: the furniture you are standing at, not the whole apartment.
                        _live.authSpots = _AnimLibrary.AuthoringSpots(who, 10.0)
                        _live.authIdx = 1
                        -- BY SOURCE AS WELL AS KIND. Grouping by kind alone hides where a spot
                        -- came from, and an unrecognised one lands in `ground` -- so a whole
                        -- source can vanish into one bucket and look like it never ran.
                        local byKind, bySource = {}, {}
                        for _, s in ipairs(_live.authSpots) do
                            local k = tostring(s.kind or '?')
                            local src = tostring(s.source or '?')
                            byKind[k] = (byKind[k] or 0) + 1
                            bySource[src] = (bySource[src] or 0) + 1
                        end
                        local function summarise(t)
                            local parts = {}
                            for k, n in pairs(t) do parts[#parts + 1] = ('%s x%d'):format(k, n) end
                            table.sort(parts)
                            return table.concat(parts, ', ')
                        end
                        print(('[NCN][auth] %d spot(s) in range'):format(#_live.authSpots))
                        print('[NCN][auth]   by source: ' .. summarise(bySource))
                        print('[NCN][auth]   by kind:   ' .. summarise(byKind))
                    end
                end
                ImGui.SameLine()
                if ImGui.Button('Reload file##auth', 0, 0) then
                    local n = _AnimLibrary.LoadPlacements()
                    print(('[NCN][auth] placements reloaded (%d authored actions)'):format(n or 0))
                end
                ImGui.SameLine()
                if ImGui.Button('SAVE##auth', 0, 0) then
                    local ok, where = _AnimLibrary.SavePlacements()
                    print('[NCN][auth] ' .. (ok and ('saved -> ' .. tostring(where))
                                                or ('SAVE FAILED: ' .. tostring(where))))
                end

                -- PLAY IT THERE. One helper for every button in this panel: releases whatever the
                -- pair is doing (the pin is what is being re-authored), then performs the pose at
                -- the SELECTED spot rather than wherever the actors happen to stand. The lead is
                -- whoever you are aiming at, the follower a party member or the nearest body.
                -- NO STOP-THEN-REPLAY. The old version released the pair and re-performed 0.4s
                -- later, which DESTROYED THE HOST and built a new one every single time -- and
                -- the actors were mounted in that host across the gap. The log before the
                -- 00:56 crash shows 13 of those cycles in 20 seconds. PerformSynced already
                -- re-anchors on an explicit spot, and reuses a host standing in the right place,
                -- so performing straight over the live one is both correct and far less churn.
                local function authPlay(aid, spot)
                    _pending[#_pending + 1] = function()
                        local lead = animTargetNpc()
                        if not IsDefined(lead) then
                            print('[NCN][auth] aim at an NPC to be the lead'); return
                        end
                        local follower = _AnimLibrary.SyncedPartner(lead) or animPartnerNpc(lead)
                        if not IsDefined(follower) then
                            print('[NCN][auth] no second actor -- recruit one, summon the copy, '
                                  .. 'or stand next to somebody'); return
                        end
                        local _, msg = _AnimLibrary.PerformSynced(lead, follower, aid,
                            function(s) print('[NCN][auth] ' .. tostring(s)) end,
                            { spot = spot })
                        print(('[NCN][auth] %s: %s'):format(aid, tostring(msg)))
                    end
                end

                local spots = _live.authSpots or {}
                if #spots == 0 then
                    ImGui.Text('No spots scanned yet -- stand near furniture and press Scan.')
                else
                    -- 1. WHICH SPOT.
                    local names = {}
                    for i, s in ipairs(spots) do
                        names[i] = ('%.0fm  [%s] %s  (%s)'):format(
                            s.dist or 0, tostring(s.kind or '?'),
                            tostring(s.label or s.ws), tostring(s.source or 'ai-spot'))
                    end
                    ImGui.SetNextItemWidth(S(360))
                    local si = ImGui.Combo('##auth_spot', (_live.authIdx or 1) - 1, names, #names)
                    if type(si) == 'number' then _live.authIdx = si + 1 end
                    local spot = spots[_live.authIdx or 1]
                    if spot then
                        -- Everything below is keyed on the spot's KIND, not this one spot: what
                        -- you author for a bed holds for every bed.
                        local kind, matched = spot.kind, spot.kindMatched
                        if kind == nil then kind, matched = _AnimLibrary.SpotKind(spot.ws) end
                        ImGui.Text(('kind: %s%s     source: %s     ws: %s'):format(
                            tostring(kind), matched and '' or '  (unrecognised -> ground)',
                            tostring(spot.source or 'ai-spot'), tostring(spot.ws)))

                        -- Re-file it. Always available, not just for unrecognised spots: a spot
                        -- can land in `ground` because nothing matched, or in the wrong kind
                        -- because a substring was too greedy, and both want the same fix.
                        ImGui.Text(matched and 'File this resource as:' or 'Nothing matched. File it as:')
                        ImGui.SameLine()
                        ImGui.SetNextItemWidth(S(150))
                        local kinds = _AnimLibrary.SpotKinds()
                        local ki = ImGui.Combo('##auth_learn', (_live.authLearnIdx or 1) - 1,
                                               kinds, #kinds)
                        if type(ki) == 'number' then _live.authLearnIdx = ki + 1 end
                        ImGui.SameLine()
                        if ImGui.Button('teach##auth_learn', 0, 0) then
                            _pending[#_pending + 1] = function()
                                local want = kinds[_live.authLearnIdx or 1]
                                local ok, leaf = _AnimLibrary.LearnKind(spot.ws, want)
                                print(('[NCN][auth] %s: "%s" now counts as %s')
                                      :format(ok and 'learned' or 'FAILED', tostring(leaf),
                                              tostring(want)))
                                _live.authSpots = nil   -- stale kinds; rescan to see the new one
                            end
                        end
                        help('Adds this spot\'s resource name to that kind, for this spot and every '
                             .. 'other one using it. Rescan after. Press SAVE to keep it.')

                        -- MOVE THE SPOT ITSELF (data/ncn_spots.json). A different fix from the pose
                        -- offsets below, and choosing the wrong one costs you the other: a bad
                        -- ANCHOR -- coordinate at the bed's edge, yaw 90 degrees out -- is inherited
                        -- by every action that resolves here, so correcting it per-pose means
                        -- dialling the same error back out of each one separately. Move the anchor
                        -- once and sleep, nap and the whole bed chain all follow it.
                        --
                        -- Only OUR OWN rows are editable. An AI-spot is the game's node and a NIF
                        -- marker lives in NIF's project file; both are read-only to us, so the block
                        -- is absent rather than disabled for them.
                        if spot.source == 'placed' and spot.placedIdx then
                            local row = _AnimLibrary.PlacedSpot(spot.placedIdx)
                            if row then
                                ImGui.Separator()
                                ImGui.Text(('SPOT "%s"  (action: %s)'):format(
                                    tostring(row.label or '?'), tostring(row.action)))
                                -- WORLD frame, unlike the pose editor below (right/fwd/up in the
                                -- spot's frame). This is the frame the file stores, so the numbers
                                -- here are the numbers on disk -- ctrl+click a field to type a
                                -- coordinate rather than dragging one 0.01 at a time.
                                local cur = { x = tonumber(row.x) or 0, y = tonumber(row.y) or 0,
                                              z = tonumber(row.z) or 0,
                                              yaw = tonumber(row.yaw) or 0 }
                                local sMoved, sDone = false, false
                                local function sdrag(label, field, step, width)
                                    ImGui.PushItemWidth(S(width or 96))
                                    local v, ch = ImGui.DragFloat(label, cur[field], step,
                                                                  -99999, 99999, '%.2f')
                                    ImGui.PopItemWidth()
                                    if type(v) == 'number' then cur[field] = v end
                                    sMoved = sMoved or (ch == true)
                                    sDone  = sDone  or (ImGui.IsItemDeactivatedAfterEdit() == true)
                                end
                                sdrag('yaw##sp_yaw', 'yaw', 0.5, 110); ImGui.SameLine()
                                sdrag('X##sp_x', 'x', 0.01);           ImGui.SameLine()
                                sdrag('Y##sp_y', 'y', 0.01);           ImGui.SameLine()
                                sdrag('Z##sp_z', 'z', 0.01)
                                if sMoved then
                                    row = _AnimLibrary.SetPlacedSpot(spot.placedIdx, cur) or row
                                    -- Keep the SCANNED COPY in step. It is what the paired-pose
                                    -- buttons hand to PerformSynced as opts.spot, and a stale copy
                                    -- would send the pair to where the bed used to be.
                                    spot.x, spot.y, spot.z = row.x, row.y, row.z
                                    local q = EulerAngles.new(row.roll or 0, row.pitch or 0,
                                                              row.yaw or 0):ToQuat()
                                    spot.qi, spot.qj, spot.qk, spot.qr = q.i, q.j, q.k, q.r
                                end
                                -- REPLAY ON RELEASE, never per frame -- rebuilding the host every
                                -- drag tick is the churn that preceded the 00:56 crash (see authPlay
                                -- above). One cycle per adjustment, same rate the pose editor
                                -- already settled on.
                                --
                                -- STOP FIRST, and it has to be a real stop: Perform bails early with
                                -- "already sleeping" when the body's own workspot label matches the
                                -- action's tags, so replaying without it silently leaves them at the
                                -- OLD coordinate and the drag looks like it did nothing. The delay
                                -- is for the same reason -- the puppet still reports the workspot
                                -- for a frame or two after HostStop.
                                if sDone then
                                    _pending[#_pending + 1] = function()
                                        local npc = animTargetNpc()
                                        if not IsDefined(npc) then
                                            print('[NCN][auth] spot moved -- aim at an NPC to see it')
                                            return
                                        end
                                        local aid = row.action
                                        local Cron = require('lib/Cron')
                                        local Bodies = require('identity/Bodies')
                                        local ref = Bodies.Ref(npc)   -- resolved when it fires
                                        _AnimLibrary.Stop(npc)
                                        Cron.After(0.4, function()
                                            local body = Bodies.Get(ref)
                                            if not body then return end
                                            -- No opts.spot: single-actor Perform re-resolves through
                                            -- the DLL's spot search, which reads the book just edited. The
                                            -- move is live with no save and no reload.
                                            local _, msg = _AnimLibrary.Perform(body, aid,
                                                function(s) print('[NCN][auth] ' .. tostring(s)) end)
                                            print(('[NCN][auth] %s: %s'):format(tostring(aid),
                                                                                tostring(msg)))
                                        end)
                                    end
                                end
                                if ImGui.Button('SAVE spots##auth_sp', 0, 0) then
                                    _pending[#_pending + 1] = function()
                                        local ok, where = _AnimLibrary.SavePlacedSpots()
                                        print('[NCN][auth] ' .. (ok
                                            and ('spots saved -> ' .. tostring(where)
                                                 .. '   (this is the DEPLOYED copy -- copy it back '
                                                 .. 'into the repo or the next deploy overwrites it)')
                                            or ('SPOT SAVE FAILED: ' .. tostring(where))))
                                    end
                                end
                                ImGui.SameLine()
                                if ImGui.Button('Revert spots##auth_sp', 0, 0) then
                                    _pending[#_pending + 1] = function()
                                        local n = _AnimLibrary.LoadPlacedSpots()
                                        _live.authSpots = nil    -- coords are stale; rescan
                                        print(('[NCN][auth] reloaded %d spot(s) from disk -- '
                                               .. 'unsaved moves discarded, rescan'):format(n or 0))
                                    end
                                end
                                help('Moves the SPOT -- the anchor EVERY action at this furniture '
                                     .. 'resolves to (data/ncn_spots.json). World coordinates, the '
                                     .. 'same numbers the file stores; ctrl+click to type one. '
                                     .. 'Release to replay. The per-pose offsets below are the '
                                     .. 'narrower fix: one animation sitting wrong on an anchor '
                                     .. 'that is otherwise right.')
                            end
                        end

                        -- THE ANIMATION LIST IS SHOWN EITHER WAY. You cannot tell what a spot is
                        -- from a resource path -- you have to play something there and look. So an
                        -- unrecognised spot still gets play and edit; only the two kind-keyed
                        -- boxes (tag, chain) need it named first.
                        do
                            -- Read once per frame, not per row: each is a call into the DLL.
                            local chain = _AnimLibrary.ChainFor(kind)
                            local forKind = _AnimLibrary.ActionsForKind(kind)
                            local tagSet, chainSet = {}, {}
                            for _, id in ipairs(forKind) do tagSet[id] = true end
                            for _, id in ipairs(chain and chain.steps or {}) do chainSet[id] = true end
                            local spotKey = _AnimLibrary.SpotKey(spot)
                            ImGui.Text(('%d tagged for "%s"; chain has %d step(s)'):format(
                                #forKind, kind, chain and #chain.steps or 0))
                            help('left box = this animation suits this furniture. '
                                 .. 'right box = include it in the chain that runs there, in tick order.')

                            -- Paired poses only: the single-actor rows have the furniture tuner.
                            for _, a in ipairs(_AnimLibrary.Actions()) do
                                if a.kind == 'synced' and _AnimLibrary.RequiredModAvailable(a) then
                                    local tagged = tagSet[a.id] == true
                                    local nv = ImGui.Checkbox('##tag_' .. a.id, tagged)
                                    if type(nv) == 'boolean' and nv ~= tagged then
                                        _AnimLibrary.TagAction(a.id, kind, nv)
                                    end
                                    ImGui.SameLine()
                                    local inCh = chainSet[a.id] == true
                                    local cv = ImGui.Checkbox('##chain_' .. a.id, inCh)
                                    if type(cv) == 'boolean' and cv ~= inCh then
                                        _AnimLibrary.ChainStep(kind, a.id, cv)
                                    end
                                    ImGui.SameLine()
                                    local pl = _AnimLibrary.PlacementFor(a.id, kind, spotKey)
                                    ImGui.Text(('%s   %+.0f deg  xyz %+.2f %+.2f %+.2f')
                                               :format(a.id, pl.yaw, pl.x, pl.y, pl.z))
                                    ImGui.SameLine()
                                    if ImGui.Button('edit##p_' .. a.id, S(46), 0) then
                                        _live.authAction = a.id
                                    end
                                    ImGui.SameLine()
                                    if ImGui.Button('play##r_' .. a.id, S(46), 0) then
                                        _live.authAction = a.id
                                        authPlay(a.id, spot)
                                    end
                                end
                            end

                            -- 3. MOVE AND TURN THE PICKED ONE, AND SEE IT.
                            local aid = _live.authAction
                            if aid then
                                ImGui.Separator()
                                -- SCOPE. Beds are not interchangeable -- height, width, which side
                                -- is open -- so the same pose often needs its own offset on THIS
                                -- bed. Most specific wins at play time.
                                local spotKey = _AnimLibrary.SpotKey(spot)
                                ImGui.Text('applies to:'); ImGui.SameLine()
                                ImGui.SetNextItemWidth(S(190))
                                local sci = ImGui.Combo('##auth_scope', (_live.authScopeIdx or 1) - 1,
                                                        ANIM_SCOPES, #ANIM_SCOPES)
                                if type(sci) == 'number' then _live.authScopeIdx = sci + 1 end
                                local scope = ANIM_SCOPES[_live.authScopeIdx or 1]
                                local eKind = (scope ~= 'everywhere') and kind or nil
                                local eSpot = (scope == 'this spot only') and spotKey or nil
                                help('everywhere = the animation carries this offset wherever it '
                                     .. 'plays; this kind = only on this furniture type; this spot '
                                     .. 'only = just this one piece.')

                                local pl = _AnimLibrary.PlacementFor(aid, kind, spotKey)
                                ImGui.Text(('Editing "%s" on %s [%s]:  yaw %+.0f   x %+.2f  y %+.2f  z %+.2f')
                                           :format(aid, tostring(kind), scope,
                                                   pl.yaw, pl.x, pl.y, pl.z))

                                -- Nudge, then re-play so the change is visible at once. Stop
                                -- first: the pair is pinned, and the pin is what is being
                                -- re-authored.
                                -- DRAG, DON'T CLICK. Same shape Native Interactions uses for its
                                -- own placement editor (interactionUI.lua:87): DragFloat to
                                -- scrub, and apply on RELEASE via IsItemDeactivatedAfterEdit.
                                --
                                -- Applying on release is not just ergonomics. Re-playing on every
                                -- change tore the host down and rebuilt it per click -- the log
                                -- before the 00:56 crash has 13 spawn/destroy cycles in 20s, with
                                -- actors mounted across them. One cycle per adjustment instead.
                                local cur = _AnimLibrary.PlacementFor(aid, eKind, eSpot)
                                local moved, done = false, false
                                local function drag(label, field, step, width)
                                    ImGui.PushItemWidth(S(width or 92))
                                    local v, ch = ImGui.DragFloat(label, cur[field], step,
                                                                  -9999, 9999, '%.2f')
                                    ImGui.PopItemWidth()
                                    if type(v) == 'number' then cur[field] = v end
                                    moved = moved or (ch == true)
                                    done = done or (ImGui.IsItemDeactivatedAfterEdit() == true)
                                end
                                drag('yaw##dy', 'yaw', 0.5, 110); ImGui.SameLine()
                                drag('right##dx', 'x', 0.005);    ImGui.SameLine()
                                drag('fwd##dyy', 'y', 0.005);     ImGui.SameLine()
                                drag('up##dz', 'z', 0.005)
                                if moved then
                                    _AnimLibrary.SetPlacement(aid, eKind, eSpot, cur)   -- live, cheap
                                    -- Shove the live host to the new transform as you drag. No
                                    -- re-mount, so no churn; if the mounted bodies do not follow
                                    -- the device, the re-play on release lands them properly.
                                    -- WHOSE host is being dragged. Without the body the tag is nil
                                    -- and resolves to an arbitrary host -- so a slider drag
                                    -- teleported whichever posed NPC happened to be listed first.
                                    queuePreview(aid, spot)
                                end
                                if done then
                                    print(('[NCN][auth] %s [%s] -> yaw %+.1f  xyz %+.2f %+.2f %+.2f')
                                          :format(aid, scope, cur.yaw, cur.x, cur.y, cur.z))
                                    authPlay(aid, spot)   -- see it at THIS spot, once
                                end
                                if ImGui.Button('reset this transform##ty', 0, 0) then
                                    _pending[#_pending + 1] = function()
                                        _AnimLibrary.SetPlacement(aid, eKind, eSpot,
                                                                  { yaw = 0, x = 0, y = 0, z = 0 })
                                        print(('[NCN][auth] %s [%s] transform reset'):format(aid, scope))
                                    end
                                end
                                help('Drag a field to scrub; the pose re-plays when you let go. '
                                     .. 'Press SAVE when it reads right.')
                            else
                                ImGui.Text('Press "edit" on an animation above to move or turn it.')
                            end

                            -- 4. THE CHAIN FOR THIS KIND.
                            ImGui.Separator()
                            if chain then
                                ImGui.Text(('Chain on %s: %s'):format(kind,
                                           table.concat(chain.steps, ' -> ')))
                                ImGui.SetNextItemWidth(S(200))
                                local h = ImGui.SliderFloat('hold (seconds)##auth_hold',
                                                            chain.hold or 12, 2.0, 60.0)
                                if type(h) == 'number' then _AnimLibrary.SetChainHold(kind, h) end
                                if ImGui.Button('Play this chain##auth_run', 0, 0) then
                                    _pending[#_pending + 1] = function()
                                        local lead = animTargetNpc()
                                        local follower = IsDefined(lead) and animPartnerNpc(lead) or nil
                                        if not (IsDefined(lead) and IsDefined(follower)) then
                                            print('[NCN][auth] need two actors to run a chain'); return
                                        end
                                        local c = _AnimLibrary.ChainFor(kind)
                                        -- The first step places the pair at THIS spot; the rest
                                        -- run on that anchor, which is what a chain means.
                                        local _, msg = _AnimLibrary.PerformSyncedSequence(
                                            lead, follower, c.steps,
                                            { hold = c.hold, spot = spot, report = function(s)
                                                print('[NCN][auth] ' .. tostring(s)) end })
                                        print('[NCN][auth] chain ' .. kind .. ': ' .. tostring(msg))
                                    end
                                end
                            else
                                ImGui.Text(('No chain on %s yet -- tick the right-hand box on the '
                                            .. 'animations that should run there, in order.'):format(kind))
                            end
                        end
                    end
                end
            end

            -- DIAGNOSTICS. Three read-only probes, collapsed by default: they answer questions
            -- ("what is this NPC doing", "what does the raw index see here", "what angle is that
            -- spot authored at") rather than doing anything, and they used to sit between the
            -- authoring block and the controls, pushing both apart.
            ImGui.Separator()
            if section('Diagnostics (read-only probes)',
                       'Ask what is playing, what the AI-spot index sees, and a spot\'s raw angle.',
                       false) then
            -- ANY WORKSPOT, NO BAKE. A path rather than a picker: 3,468 vanilla workspots are in
            -- data/pose_workspots.tsv and typing one is faster than any list this panel could hold.
            -- (The RETARGET probe that proved the write is gone -- it answered its one question on
            -- 08-18 and this button is what the answer became.)
            ImGui.SetNextItemWidth(S(330))
            -- InputText RETURNS A TUPLE and the text is the FIRST; taking the second turns the
            -- field into a boolean, which is this codebase's own history.
            local wv = ImGui.InputText('workspot path##dynws', _live.dynWs or DYN_TEST_WS, 200)
            if type(wv) == 'string' then _live.dynWs = wv end
            if ImGui.Button('PLAY it on the target (pool, no bake)##dynplay', S(330), 0) then
                _pending[#_pending + 1] = function()
                    local out = { '', '=== dynamic workspot ===' }
                    local function line(s)
                        out[#out + 1] = tostring(s); print('[NCN][dynws] ' .. tostring(s))
                    end
                    local npc = animTargetNpc()
                    if not IsDefined(npc) then npc = resolvePanamCopy(line) end
                    if IsDefined(npc) then
                        if not _AIControl.HostReady(PROBE_TAG) then
                            local pos; pcall(function() pos = npc:GetWorldPosition() end)
                            if pos then
                                _AIControl.SpawnAnimHost(pos, nil, { tag = PROBE_TAG })
                                line('host spawning -- press again in a second')
                            else
                                line('could not read their position')
                            end
                        else
                            local ok, diag = NCN.PlayHostWorkspot(npc, _live.dynWs or DYN_TEST_WS,
                                                nil, PROBE_TAG)
                            line(diag)
                            local used, total = NCN.ReadHostSlots()
                            line(('pool: %d/%d held'):format(used, total))
                            if ok then line('they should be doing it NOW -- nothing was rebuilt.') end
                        end
                    end
                    probeWrite(out)
                end
            end
            tip('PLAY any workspot',
                'Drives AnimHost.PlayWorkspot: claims one of eight generic components, points it at',
                'the path above at runtime, mounts the target on it. No manifest row, no archive',
                'rebuild, no restart -- that is the whole point.',
                '',
                'Any of the 3,468 paths in data/pose_workspots.tsv works. The default is a PRAY',
                'workspot, deliberately nothing like the smoke one the pool starts on, so a success',
                'cannot be the placeholder showing through.',
                '',
                'Press once with no host to spawn one, again to play. "pool: N/8 held" says how many',
                'slots are out; a body that leaves releases its own.')
            -- READ THE ANGLE OFF A SPOT THAT WORKS. A PoNC AI-spot placed with World Builder
            -- plays clean, so its authored transform is the reference: dump the raw quaternion
            -- AND its yaw for every indexed spot around you, and compare with what we hand the
            -- host. (Orientation explains FACING, not a T-pose -- a T-pose is nothing bound.)
            if ImGui.Button('Dump spot angles here', S(190), 0) then
                _pending[#_pending + 1] = function()
                    local who = animTargetNpc()
                    if not IsDefined(who) then who = Game.GetPlayer() end
                    local pos; pcall(function() pos = who:GetWorldPosition() end)
                    if not pos then print('[NCN][spots] no position'); return end
                    local raw
                    pcall(function()
                        raw = Game.NCN_WorkspotSpotsNear(pos.x, pos.y, pos.z, 15.0, 24)
                    end)
                    local ok, spots = pcall(function() return require('lib/json').decode(raw) end)
                    if not ok or type(spots) ~= 'table' then
                        print('[NCN][spots] index query failed'); return
                    end
                    local lines = { ('%d spot(s) within 15m of %s:'):format(#spots, tostring(who)) }
                    for _, s in ipairs(spots) do
                        local n2 = (s.qi or 0) ^ 2 + (s.qj or 0) ^ 2 + (s.qk or 0) ^ 2 + (s.qr or 0) ^ 2
                        local yaw = 'n/a'
                        if n2 > 1e-6 then
                            pcall(function()
                                yaw = ('%.1f'):format(
                                    Quaternion.new(s.qi, s.qj, s.qk, s.qr):ToEulerAngles().yaw)
                            end)
                        end
                        lines[#lines + 1] = ('  %.1fm  yaw=%s  q=(%.4f,%.4f,%.4f,%.4f) |q|=%.3f  %s')
                            :format(math.sqrt((s.x - pos.x) ^ 2 + (s.y - pos.y) ^ 2),
                                    yaw, s.qi or 0, s.qj or 0, s.qk or 0, s.qr or 0,
                                    math.sqrt(n2), tostring(s.ws))
                    end
                    for _, l in ipairs(lines) do print('[NCN][spots] ' .. l) end
                    probeWrite(lines)
                end
            end
            ImGui.SameLine()
            -- DETECT: what animation is the NPC you're aiming at (or the copy) currently playing?
            -- Reports OUR triggered action first, else the live workspot read (tags + Codeware clip).
            if ImGui.Button('What is it playing?', 0, 0) then
                _pending[#_pending + 1] = function()
                    local npc = animTargetNpc()
                    if not IsDefined(npc) then print('[NCN][anim] aim at an NPC (or summon the copy)'); return end
                    local w = _AnimLibrary.WhatIsPlaying(npc)
                    local act = require('NCNNatives').ActivityOf(npc)
                    local lines = { '', '=== what is it playing ===' }
                    if w then
                        lines[#lines+1] = ('source=%s  label=%s  id=%s  anim=%s  tags=[%s]'):format(
                            tostring(w.source), tostring(w.label), tostring(w.id),
                            tostring(w.animName), w.tags and table.concat(w.tags, ',') or '')
                        if w.source == 'vehicle' then
                            lines[#lines+1] = ('  vehicle=%s  seat=%s  driver=%s'):format(
                                tostring(w.vehicle), tostring(w.seat), tostring(w.isDriver))
                        end
                    else
                        lines[#lines+1] = 'nothing detected (not in a workspot, no triggered action)'
                    end
                    if act then lines[#lines+1] = 'activity summary: ' .. tostring(act.summary) end
                    for _, l in ipairs(lines) do print('[NCN][anim] ' .. l) end
                    probeWrite(lines)
                end
            end
            ImGui.SameLine()
            -- AVAILABLE HERE: the region-gated action vocabulary for this NPC -- self actions always,
            -- furniture/placed actions only when a matching spot is within range (AnimLibrary.
            -- AvailableActions -- the same list a future LLM turn would be offered). Hint = why it's
            -- offered (placed:<label> / NIF:<name> / spot nearby / in place).
            if ImGui.Button('What can they do here? (state + gate + spots)', 0, 0) then
                _pending[#_pending + 1] = function()
                    -- NO NPC NEEDED. What a place affords is a fact about the place, measured
                    -- from V when nobody is aimed at. An NPC only adds THEIR gate and THEIR
                    -- partner -- which is exactly the extra the answer gains when there is one.
                    local npc = animTargetNpc()
                    -- THE WHOLE PICTURE, not just the offer. What is available is the short half;
                    -- the useful half is what is NOT, and why, because that is the only thing
                    -- that tells you whether the environment, the state or the manifest is what
                    -- is missing.
                    local acts, gateWhy, rejected = _AnimLibrary.AvailableActions(npc, { all = true })

                    local npcId, st
                    pcall(function() npcId = Party.NpcIdOf(npc) end)
                    -- Get, NOT Summary: Summary drops the payload, and the payload is the half that
                    -- says WHICH pose and WITH WHOM. Without it a stale pose or a partner recorded
                    -- as a deleted stand-in both read as a healthy "Anim/mounted".
                    st = npcId and NCN.StateGet(npcId)

                    local lines = { '', '=== WHAT CAN BE DONE HERE ===' }
                    if IsDefined(npc) then
                        lines[#lines+1] = ('who: %s   state: %s/%s   depth=%s'):format(
                            tostring(npcId or '(unkeyed body)'),
                            tostring(type(st) == 'table' and st.mode or 'Idle'),
                            tostring(type(st) == 'table' and st.phase or ''),
                            tostring(type(st) == 'table' and st.depth or 0))
                        local pl = (type(st) == 'table') and st.payload or nil
                        if type(pl) == 'table' then
                            local p = (type(pl.partner) == 'table') and pl.partner or nil
                            lines[#lines+1] = ('  pose: %s side=%s   partner: %s%s'):format(
                                tostring(pl.id or '(none)'), tostring(pl.side or '-'),
                                p and tostring(p.name or '?') or '(none)',
                                p and (' [id=' .. tostring(p.npcId or 'nil')
                                       .. (p.isV and ' isV' or '') .. ']') or '')
                        end
                    else
                        lines[#lines+1] = 'who: nobody aimed at -- measured from V, so this is what '
                                          .. 'the PLACE affords (no state gate, no synced actions)'
                    end

                    lines[#lines+1] = ('-- available (%d) --'):format(#acts)
                    for _, e in ipairs(acts) do
                        -- Distance only for furniture: a self action happens where they stand,
                        -- and printing 0.0m for it would read as an object at their feet.
                        lines[#lines+1] = ('   %-18s %-7s %s'):format(
                            tostring(e.id),
                            e.dist and ('%.1fm'):format(e.dist) or '',
                            e.hint and ('(' .. e.hint .. ')') or '')
                    end
                    if #acts == 0 and gateWhy then
                        lines[#lines+1] = '   (the gate refused every action: ' .. tostring(gateWhy) .. ')'
                    elseif #acts == 0 then
                        lines[#lines+1] = '   (none -- aim an NPC, and stand near a spot)'
                    end

                    -- GROUPED BY REASON, RAREST FIRST. Ungrouped this was 43 lines of which 39 read
                    -- "two-actor: no second actor here" -- every synced action failing the same
                    -- way, burying the four that said something about this room. The rare reason
                    -- is always the interesting one, so it goes at the top and the bulk collapses.
                    if rejected and #rejected > 0 then
                        local byWhy, order = {}, {}
                        for _, e in ipairs(rejected) do
                            if not byWhy[e.why] then byWhy[e.why] = {}; order[#order+1] = e.why end
                            local g = byWhy[e.why]
                            g[#g+1] = e.id
                        end
                        table.sort(order, function(a, b) return #byWhy[a] < #byWhy[b] end)
                        lines[#lines+1] = ('-- NOT available (%d) --'):format(#rejected)
                        for _, why in ipairs(order) do
                            local ids = byWhy[why]
                            if #ids <= 8 then
                                lines[#lines+1] = ('   %s (%d): %s'):format(why, #ids, table.concat(ids, ', '))
                            else
                                lines[#lines+1] = ('   %s (%d): %s, ...'):format(
                                    why, #ids, table.concat({ ids[1], ids[2], ids[3] }, ', '))
                            end
                        end
                    end

                    -- THE OBSERVATIONS THIS SIDE SENDS, not a verdict. Which verbs they withhold
                    -- is the DLL's call now (Brain::ResolveAvailableActions) -- a panel deciding
                    -- that for itself would be the third copy of a rule that already cost us two.
                    -- The final menu is one line in nightcitynet-brain.log: "[actions] offered:".
                    if npcId then
                        local w, whyW = NCN.ReadActionWorld(IsDefined(npc) and require('identity/Eid').Of(npc) or '', npcId)
                        if w then
                            lines[#lines+1] = ('-- world facts sent to the prompt --')
                            lines[#lines+1] = ('   inVehicle=%s  carHere=%s  followEnabled=%s  downed=%s%s'):format(
                                tostring(w.inVehicle), tostring(w.carHere), tostring(w.followEnabled),
                                tostring(w.downed), (w.gate ~= '' and ('  gate=' .. tostring(w.gate)) or ''))
                        else
                            lines[#lines+1] = ('-- world facts would not read: %s --'):format(tostring(whyW))
                        end
                    end

                    for _, l in ipairs(lines) do print('[NCN][anim] ' .. l) end
                    probeWrite(lines)
                end
            end
            help('What is it playing? = detection: OUR triggered action, else workspot tags/clip. Aim at any NPC.')
            help('What can they do here? = the FULL discovery result for THIS PLACE: what can be done, '
                 .. 'what cannot and why (no spot in range / gate refused / mod missing). Needs no NPC -- '
                 .. 'measured from V. Aim at one to add their state gate and the sheet verbs.')

            -- WHICH PROPS ACTUALLY RENDER. `eat` and `drink` mime because those manifest rows carry
            -- no `prop`, and the only thing missing is knowing which vanilla item ids appear in a
            -- hand. There is no offline source for that (AMM's db has no items table), so it is a
            -- question you can only ask a real body -- see probe/PropProbe.lua.
            ImGui.Separator()
            ImGui.SetNextItemWidth(S(150))
            local fv = ImGui.InputText('family filter##propprobe', _live.propOnly or '', 64)
            if type(fv) == 'string' then _live.propOnly = fv end
            ImGui.SameLine()
            if ImGui.Button('Probe props##propprobe', 0, 0) then
                _pending[#_pending + 1] = function()
                    local PropProbe = require('probe/PropProbe')
                    local npc = animTargetNpc()
                    local only = (_live.propOnly ~= '' and _live.propOnly) or nil
                    local ok, msg = PropProbe.Scan(npc, { only = only, report = function(s)
                        print('[NCN][prop] ' .. tostring(s)); probeWrite({ '[prop] ' .. tostring(s) })
                    end })
                    if not ok then print('[NCN][prop] ' .. tostring(msg)) end
                end
            end
            ImGui.SameLine()
            if ImGui.Button('Stop##propprobe', 0, 0) then
                _pending[#_pending + 1] = function()
                    local PropProbe = require('probe/PropProbe')
                    PropProbe.Stop(); print('[NCN][prop] stopped')
                end
            end
            ImGui.SameLine()
            -- The shortlist, after the fact. A scan that found six hits buried them in 170 lines of
            -- console; this is the six.
            if ImGui.Button('Show hits##propprobe', 0, 0) then
                _pending[#_pending + 1] = function()
                    local PropProbe = require('probe/PropProbe')
                    local hits = PropProbe.Rendered()
                    local lines = { '', ('=== PROPS THAT RENDERED (%d) ==='):format(#hits) }
                    for _, r in ipairs(hits) do
                        -- The SLOT is the actionable column: it is what a manifest `prop` row has to
                        -- name, and for most consumables it is NOT the one that was asked for.
                        lines[#lines+1] = ('   %-34s %-24s %-28s %s%s'):format(
                            tostring(r.item), tostring(r.family or ''),
                            tostring(r.renderedIn or '?'),
                            r.workspotSynced == true and '[workspot-synced] ' or '',
                            r.appearance and ('app=' .. r.appearance) or '')
                    end
                    if #hits == 0 then
                        lines[#lines+1] = '   (none -- run the probe first, or nothing rendered)'
                    end
                    for _, l in ipairs(lines) do print('[NCN][prop] ' .. l) end
                    probeWrite(lines)
                end
            end
            help('Probe props = give the aimed NPC every harvested vanilla consumable in turn and ask '
                 .. 'the HAND slot whether anything actually appeared (GetItemInSlot, not the attach '
                 .. 'bool -- a record with nothing to draw transacts fine and leaves an empty hand). '
                 .. 'Nothing is left on the body. Filter by family ("food", "drink", "HotDog") or '
                 .. 'leave blank for all 170. Rows land in data/prop_probe.json.')
            end   -- Diagnostics section

            -- SCAN HERE: one unified location report, replacing the separate NIF-markers /
            -- actions-here / scan-spots buttons. Three sections:
            --   1. actions the aimed NPC can do here (self + furniture with a nearby spot)
            --   2. every interaction spot physically around -- runtime-detected worldAISpotNodes
            --      (any mod OR vanilla, via the DLL's sector hooks), classified by workspot path
            --   3. user-placed NIF markers (the JSON reader), nearest first
            -- UNCLASS = a workspot path no furniture action matches yet; extend that action's
            -- `match` from the path shown HERE (read live), never by dumping a mod archive.
            if ImGui.Button('Scan here', 0, 0) then
                _pending[#_pending + 1] = function()
                    local npc = (_Bodies and _Bodies.LastAimed
                                 and _Bodies.LastAimed()) or nil
                    local who = IsDefined(npc) and npc or Game.GetPlayer()
                    local pos; pcall(function() pos = who:GetWorldPosition() end)
                    local lines = { '', ('=== SCAN HERE (from %s) ==='):format(
                        IsDefined(npc) and 'aimed NPC' or 'V') }

                    -- 1. available actions (needs an NPC; the copy/aim target).
                    if IsDefined(npc) then
                        local acts, gateWhy = _AnimLibrary.AvailableActions(npc)
                        lines[#lines+1] = ('-- available actions (%d) --'):format(#acts)
                        for _, e in ipairs(acts) do
                            lines[#lines+1] = ('   %-16s %s'):format(
                                tostring(e.id), e.hint and ('(' .. e.hint .. ')') or '')
                        end
                        if gateWhy then lines[#lines+1] = '   (gate refused: ' .. tostring(gateWhy) .. ')' end
                    else
                        lines[#lines+1] = '-- available actions -- (aim at an NPC for this section)'
                    end

                    -- 2. AI-SPOT INDEX ONLY -- worldAISpotNodes caught by the sector hook. Zero
                    -- here is normal indoors: apartment furniture is mostly NOT an AI spot,
                    -- which is exactly why placed coordinates and NIF markers exist. The
                    -- authoring panel's own scan covers all four sources; this one is the raw
                    -- index, so a 0 tells you the index is empty, not that the room is.
                    local spots = _AnimLibrary.ScanSpots(who, 20.0, 48)
                    lines[#lines+1] = ('-- AI-spot index within 20m (%d) --'):format(#spots)
                    for _, e in ipairs(spots) do
                        lines[#lines+1] = ('   %-10s %3.0fm %-3s %s'):format(
                            e.action or 'UNCLASS', e.dist or 0, e.interior and 'int' or 'ext',
                            tostring(e.ws))
                    end

                    -- 3. user-placed NIF markers WITHIN RANGE (25m -- a marker across the map is
                    -- noise here). The status line still reports the global total for sanity.
                    lines[#lines+1] = '-- NIF markers (<=25m; ' ..
                        tostring(select(2, pcall(function() return Game.NCN_NifStatus() end))) .. ' total) --'
                    if pos then
                        local raw
                        pcall(function() raw = Game.NCN_NifInteractionsNear(pos.x, pos.y, pos.z, 25.0, 24) end)
                        local okJ, list = pcall(function() return _json.decode(raw) end)
                        if okJ and type(list) == 'table' then
                            if #list == 0 then lines[#lines+1] = '   (none within 25m)' end
                            for _, e in ipairs(list) do
                                lines[#lines+1] = ('   %-22s -> %-10s %4.0fm "%s"'):format(
                                    tostring(e.module),
                                    tostring((e.action and e.action ~= '') and e.action or '<unmapped>'),
                                    tonumber(e.dist) or 0, tostring(e.name))
                            end
                        end
                    end

                    for _, l in ipairs(lines) do print('[NCN][anim] ' .. l) end
                    probeWrite(lines)
                end
            end
            help('Scan here = one report: actions the NPC can do + every interaction spot nearby ' ..
                 '(runtime, any mod, classified by path) + NIF markers. Aim at an NPC for section 1. ' ..
                 'UNCLASS = a workspot path to add to an action match, read live (no mod dump).')

            -- FURNITURE OFFSET TUNER. A generic workspot rarely lands exactly on a specific bed/
            -- chair -- nudge the play position in the SPOT's frame (right/forward/up) and re-play
            -- until it lines up, then bake the printed value into place_offset in the manifest.
            if _AnimLibrary.LastFurnitureAction and _AnimLibrary.LastFurnitureAction() then
                local fid = _AnimLibrary.LastFurnitureAction()
                local o = _AnimLibrary.GetTune(fid)
                ImGui.Separator()
                ImGui.Text(('Tune "%s"  place_offset = {x=%.2f, y=%.2f, z=%.2f}'):format(fid, o.x, o.y, o.z))
                local function nudgeReplay(dx, dy, dz)
                    _pending[#_pending + 1] = function()
                        local m = _AnimLibrary.Nudge(fid, dx, dy, dz)
                        print(('[NCN][anim] %s place_offset -> {x=%.2f, y=%.2f, z=%.2f}'):format(fid, m.x, m.y, m.z))
                        local npc = animTargetNpc()
                        if IsDefined(npc) then _AnimLibrary.Perform(npc, fid, function(s) print('[NCN][anim] ' .. tostring(s)) end) end
                    end
                end
                local S10 = S(46)
                ImGui.Text('right/left:'); ImGui.SameLine()
                if ImGui.Button('+X##t', S10, 0) then nudgeReplay( 0.1, 0, 0) end; ImGui.SameLine()
                if ImGui.Button('-X##t', S10, 0) then nudgeReplay(-0.1, 0, 0) end
                ImGui.Text('fwd/back: '); ImGui.SameLine()
                if ImGui.Button('+Y##t', S10, 0) then nudgeReplay(0,  0.1, 0) end; ImGui.SameLine()
                if ImGui.Button('-Y##t', S10, 0) then nudgeReplay(0, -0.1, 0) end
                ImGui.Text('up/down:  '); ImGui.SameLine()
                if ImGui.Button('+Z##t', S10, 0) then nudgeReplay(0, 0,  0.1) end; ImGui.SameLine()
                if ImGui.Button('-Z##t', S10, 0) then nudgeReplay(0, 0, -0.1) end
                if ImGui.Button('reset offset##t', 0, 0) then _AnimLibrary.ClearTune(fid); print('[NCN][anim] tune cleared for ' .. fid) end
                help('Nudge 0.1m in the SPOT frame + re-play. Bake the printed value into place_offset.')
            end

        end
    end

    -- =========================================================================================
    -- ROUTINES — a named group of actions, fired as one unit. npc-routines.md §11 rung 1.
    --
    -- THE DRIVER IS IN THE DLL. This panel only fires, ends and READS -- it never advances a step
    -- and never picks one. Same containment the GM has: one decision-maker per question.
    --
    -- The per-step table is the point of the section, not the buttons: "0 eligible steps" without
    -- which steps there were and which requirement failed is a check that cannot fail.
    -- =========================================================================================
    if section('Routines (fire a whole unit, and watch it step)',
               'Fires an authored routine on whoever you are aiming at. The DLL owns the cursor '
               .. 'and the step clock; this only starts, stops and reads.', false) then
        -- READ, NOT RESOLVED. animTargetNpc is game-thread only -- Party.List, a BodyOf per member,
        -- then Game.FindEntityByID -- and calling it here ran all of that every frame this section
        -- was open, on the render thread. Bridge samples both at 4 Hz; the buttons key on npcId.
        local npcId  = _live.animTargetId
        local haveNpc = _live.animTargetLive

        -- The Perf toggle lived here while the routine tick was the thing being chased. It is a
        -- whole-frame tool, so it moved to the web panel's Performance Metrics pane -- the question it
        -- answers is not about animation.
        if #_routineIds == 0 then
            ImGui.Text('No templates listed yet -- press Reload.')
        end
        if ImGui.Button('Reload templates', 0, 0) then
            _pending[#_pending + 1] = function()
                local r = NCN.RoutineLoad()
                _routineIds = (type(r) == 'table' and type(r.ids) == 'table') and r.ids or {}
                _routinePick = math.min(_routinePick, math.max(#_routineIds, 1))
                print(('[NCN][routine] %d template(s) loaded'):format(
                    (type(r) == 'table' and tonumber(r.loaded)) or 0))
                -- ONE LINE PER FILE: "routines are broken" and "party.json unlocks a step that does
                -- not exist" are different problems.
                for _, e in ipairs((type(r) == 'table' and r.errors) or {}) do
                    print('[NCN][routine] ' .. tostring(e))
                end
            end
        end

        if #_routineIds > 0 then
            ImGui.SameLine()
            ImGui.SetNextItemWidth(S(120))
            -- ImGui.Combo RETURNS A TUPLE, second value `changed`, not the index. Reading it as one
            -- number is how a panel below this one stops drawing (cet-imgui-returns-tuples).
            local picked = ImGui.Combo('##routinepick', _routinePick - 1, _routineIds, #_routineIds)
            if type(picked) == 'number' then _routinePick = picked + 1 end
        end

        -- GAME THREAD: Rows() is a native read plus a player position. Same deferral as Reload.
        if ImGui.Button('Refresh who', 0, 0) then
            _pending[#_pending + 1] = function()
                local who, ids = { 'aimed at / party' }, { false }
                -- THE RESOLVER OWNS WHO EXISTS. Locator contributes live distance and promoted NPCs;
                -- it does not decide whether an authored character is eligible for arrival.
                local rows = {}
                local roster = _NCN and _NCN.ProfileRoster and _NCN.ProfileRoster() or nil
                local vp
                pcall(function() vp = Game.GetPlayer():GetWorldPosition() end)
                local located = _NCN.LocatorRows(vp)
                rows = RoutineRoster.Merge(roster, located, function(key)
                    return (_NCN.ExistingName(key))
                end)
                local noRecipe = 0
                for _, r in ipairs(rows) do
                    local key = tostring(r.key or '')
                    if key ~= '' then
                        local nm
                        nm = _NCN.ExistingName(key)
                        nm = nm or r.name
                        -- THE SAME RECIPE GATE AS EMBODIMENT. A private shipped-table/Promote check
                        -- drifted the picker from arrivals and hid authored sheet recipes.
                        local canBody, asked = false, true
                        local okA, a, known = pcall(function() return _AIControl.HasRecipe(key) end)
                        if okA and known ~= false then canBody = (a == true) else asked = false end
                        if asked and not canBody then noRecipe = noRecipe + 1 end
                        who[#who + 1] = (nm or key)
                                        .. (r.dist and (' -- %.0fm'):format(r.dist) or '')
                                        .. (canBody and ''
                                            or (asked and '  [no body recipe]' or '  [could not ask]'))
                        ids[#ids + 1] = key
                    end
                end
                _routineWho, _routineWhoId = who, ids
                _routineWhoPick = math.min(_routineWhoPick, #who)
                print(('[NCN][routine] %d resolvable NPC(s) to fire on, %d with no body recipe '
                       .. '(arrival skips every step for those)'):format(#ids - 1, noRecipe))
            end
        end
        ImGui.SameLine()
        ImGui.SetNextItemWidth(S(210))
        -- Combo returns a TUPLE; reading it as one number stops every panel below this drawing.
        local pickedWho = ImGui.Combo('##routinewho', _routineWhoPick - 1, _routineWho, #_routineWho)
        if type(pickedWho) == 'number' then _routineWhoPick = pickedWho + 1 end

        -- AN EXPLICIT PICK BEATS THE LATCH, and needs no body: Fire keys on npcId alone.
        local pickedId = _routineWhoId[_routineWhoPick]
        if type(pickedId) == 'string' and pickedId ~= '' then npcId, haveNpc = pickedId, true end

        local chosen = _routineIds[_routinePick]
        if not haveNpc then
            ImGui.Text('Aim at an NPC, or pick one above.')
        elseif not npcId then
            -- The driver keys on npcId and nothing else. Saying so beats a refusal from the DLL that
            -- reads like the routine was wrong.
            ImGui.Text('That body has no npcId -- nothing to key a cursor on.')
        else
            -- NAMED AND SOURCED. Three arrivals fired on a passer-by the latch was holding, and this
            -- line was the only thing on screen that could have said so.
            local tgtName = _NCN.ExistingName(npcId)
            ImGui.Text(('target: %s%s  (%s)'):format(tostring(npcId),
                       tgtName and (' -- ' .. tgtName) or '',
                       (type(pickedId) == 'string') and 'picked' or 'aimed/party'))
            -- BESIDE THE BUTTON THAT NEEDS IT: an indoor summon is what warps, and it is fired from
            -- here. Off by default -- ~19 RTTI reads per position sample on every move order in
            -- the world is not something to leave running.
            local mpOn = _moveTraceOn
            local mpWant = select(1, ImGui.Checkbox('trace moves##movepolicy', mpOn))
            if mpWant ~= mpOn then
                _pending[#_pending + 1] = function() _moveTraceOn = NCN.WriteMoveTrace(mpWant) == true end
            end
            tip('The [NCN][cmd] move trace (brain log): six position samples per walk (0.1s to 4s), each',
                'with the locomotion policy -- pathfail, destCalc, action, dist -- and the command state.',
                'It is what tells a WALK from a TELEPORT, and every line carries the walker\'s name.',
                'OFF BY DEFAULT because it is ~19 RTTI reads per sample on the native tick -- ~115',
                'engine calls per order -- on EVERY move in the world. On to investigate, off to play.')


            -- THE GATE THAT REFUSES A BODY when V is in a different mapped interior. Here because
            -- this is where arrivals are fired from, and it is the reason one reports success and
            -- nobody appears.
            local _Emb = require('npc/Embodiment')
            local igOn = _Emb.SkipInteriorGate() == true
            local igWant = select(1, ImGui.Checkbox('bypass interior gate##interiorgate', igOn))
            if igWant ~= igOn then
                _pending[#_pending + 1] = function() _Emb.SetSkipInteriorGate(igWant) end
            end
            tip('OFF (ships): an NPC whose destination is inside a mapped interior gets no body',
                'unless V is in that SAME interior -- else they would appear on the pavement',
                'outside their own front door. The arrival still reports success; it stays a dot.',
                'ON: spawn anyway, and log that the gate was bypassed.',
                'Turn it on when the log says "inside a building we cannot enter" and you can SEE',
                'that it is wrong -- the baked boxes under-cover, and vs_apartment_h10 stops 8.8m short',
                'of where V stands in their own flat. Session-scoped: back to off on a restart.')

            -- THE SPOT MOVES EVERY FIRING -- ~33 candidates per lift and the winner varies -- so
            -- without this there is no spawn you can stand and watch twice in the same place.
            local _AI = require('npc/ArriveIndoors')
            local pinned = _AI.Pinned()
            local pinWant = select(1, ImGui.Checkbox('pin the spawn point##pinspawn', pinned ~= nil))
            if pinWant ~= (pinned ~= nil) then
                _pending[#_pending + 1] = function()
                    if not pinWant then _AI.PinSpawn(nil); return end
                    -- WHERE V IS STANDING NOW. Walk to the lift, tick this, and every arrival comes
                    -- out of that exact spot -- rather than whichever of ~33 candidates wins today.
                    local p
                    pcall(function() p = Game.GetPlayer():GetWorldPosition() end)
                    if not p then print('[NCN][indoors] no player position -- pin not set'); return end
                    _AI.PinSpawn({ x = p.x, y = p.y, z = p.z })
                end
            end
            if pinned then
                ImGui.SameLine()
                ImGui.Text(('(%.1f, %.1f, %.1f)'):format(pinned.x, pinned.y, pinned.z))
            end
            tip('OFF (ships): the lift lobby is searched every firing -- ~33 candidates per lift, and',
                'the winner varies. ON: pin it to where V stands RIGHT NOW, and skip the search.',
                'Stand at the lift, tick this, walk away, then fire. The navmesh check is skipped',
                'too, so a pin on an unwalkable spot will simply fail to walk.')


            -- FORCED, because this is the debug button: it skips the `when` guard only. "It is the
            -- wrong time of day" is never the answer you want here; "there is no chair in this room"
            -- still is, and the table below shows which step refused.
            if chosen and ImGui.Button('Fire##routine', S(70), 0) then
                _pending[#_pending + 1] = function()
                    -- WHERE THIS FIRING IS TAKING THEM. A debug pick, deliberately: the real source
                    -- is a schedule or the NPC's own reason to be somewhere, and neither exists yet.
                    -- Resolved rather than hardcoded so the button exercises the same path they will.
                    local goal, gWhy = Destination.Resolve(npcId, _routineGoal or DEFAULT_GOAL)
                    if not goal then
                        print(('[NCN][routine] no goal (%s) -- firing without one'):format(tostring(gWhy)))
                    end
                    -- THE INVITATION, and it rides on the GOAL rather than on this firing: the native
                    -- stores the goal object verbatim and hands it back whole, so the flag survives
                    -- Fire -> RoutineMove -> arriveAt without a DLL change.
                    if goal and _letInside then goal.enter = true end
                    -- SET EVERY TIME, including to nil: clearing the box has to turn it back off,
                    -- and a compressor left on from a firing ten minutes ago is exactly the kind of
                    -- scaffolding that gets mistaken for a bug in the travel itself.
                    local fast = RoutineTravel.SetArriveInS(_routineFastS)
                    if fast then
                        print(('[NCN][routine] trips compressed to %.0f game-s (debug)'):format(fast))
                    end
                    -- Fire resolves the whole leaf set itself, so the first step is judged against a
                    -- full bag rather than waiting out the 4 Hz slot.
                    local ok, why = Routines.Fire(npcId, chosen, false, true, goal)
                    print(('[NCN][routine] fire %s on %s -> %s%s%s'):format(
                        chosen, npcId, tostring(ok), ok and '' or (' (' .. tostring(why) .. ')'),
                        goal and (' | goal: ' .. tostring(goal.label)) or ''))
                end
            end
            ImGui.SameLine()
            -- The destination the Fire button will use. Free text so `poi:bar` and `work` are one
            -- keystroke apart -- Destination.Resolve names the form it did not understand.
            -- WIDTH SET, unlike before: with no SetNextItemWidth this took ImGui's default (0.65 of
            -- the window), and adding a second box to the row pushed End##routine -- the only stop
            -- control -- off the right edge.
            ImGui.SetNextItemWidth(S(180))
            _routineGoal = select(1, ImGui.InputTextWithHint('##routinegoal',
                                                            'home | work | V | poi:bar | CUSTOM_SPOT:x,y,z',
                                                            _routineGoal or DEFAULT_GOAL, 64))
            if ImGui.IsItemHovered() then
                ImGui.SetTooltip('Where the arrival walks them.\n'
                    .. 'CUSTOM_SPOT:-1382.3,1274.8,123.2 pins it to that exact point,\n'
                    .. 'so it stays put whether you stand there or watch from the lift.')
            end
            ImGui.SameLine()
            -- STAND WHERE THEY SHOULD END UP AND PRESS IT. Typing a coordinate means reading one out
            -- of a log line and retyping it, which is how the destination and the place being
            -- watched drift apart without anybody noticing.
            if ImGui.Button('dest = here##goalhere', 0, 0) then
                _pending[#_pending + 1] = function()
                    local p
                    pcall(function() p = Game.GetPlayer():GetWorldPosition() end)
                    if not p then print('[NCN][routine] no player position -- destination unchanged'); return end
                    _routineGoal = ('CUSTOM_SPOT:%.1f,%.1f,%.1f'):format(p.x, p.y, p.z)
                    print(('[NCN][routine] destination set to %s'):format(_routineGoal))
                end
            end
            tip('Write where V is standing RIGHT NOW into the box, as CUSTOM_SPOT:x,y,z.',
                'Walk to the spot they should end up on, press this, then walk away and Fire.',
                'It sets the DESTINATION -- "pin the spawn point" above sets where they START.')
            ImGui.SameLine()
            _letInside = select(1, ImGui.Checkbox('let them in##letinside', _letInside == true))
            tip('OFF (default): arriving at V\'s OWN FLAT, they stop at the front door and wait.',
                'A visitor does not let themselves in, and walking through it was the old default.',
                'ON: they come inside and walk to the destination.',
                'Only applies at home -- a bar or a shop is a place you walk into, and stopping at',
                'its door would leave everybody on the pavement.')
            ImGui.SameLine()
            -- HOW LONG THE TRIP MAY TAKE, in game seconds. Empty is off, and off is what ships --
            -- applied on Fire below rather than on edit, so the box is the switch and there is no
            -- second place holding a stale value.
            ImGui.SetNextItemWidth(S(70))
            _routineFastS = select(1, ImGui.InputTextWithHint('##routinefast', 'ETA', _routineFastS or '', 8))
            if ImGui.IsItemHovered() then
                ImGui.SetTooltip('Compress the journey to this many GAME seconds.\n'
                    .. 'Empty = the real ETA (a home trip is ~500m of road).\n'
                    .. 'Applies to travel fired from here, including via leave.')
            end
            ImGui.SameLine()
            -- WHY NOT? -- the whole answer in one press, straight to the log. No fire, no restart:
            -- it resolves every leaf the template mentions and prints the guard, the exit, every
            -- step, and the bag that decided them. This is what stops the one-bug-per-restart loop.
            if chosen and ImGui.Button('Why not?##routine', S(90), 0) then
                -- AS FORCED, because the Fire button beside it forces. Judged the other way it
                -- reported "wrong time of day" for a guard this panel never applies.
                _pending[#_pending + 1] = function() Routines.Explain(npcId, chosen, true) end
            end
            ImGui.SameLine()
            if ImGui.Button('End##routine', S(70), 0) then
                _pending[#_pending + 1] = function()
                    print('[NCN][routine] end -> ' .. tostring(NCN.RoutineEnd(npcId, 'debug panel')))
                end
            end

            -- ---- GUNPOINT ------------------------------------------------------------------
            -- HERE AND NOT IN A PANEL OF ITS OWN: this is the one place a routine is fired at a
            -- picked-or-aimed NPC, and `shakedown` is fired by the same button as everything else.
            -- What it adds is the switch and a readout, because a standoff is the one routine step
            -- that points a loaded weapon at V and its state is not in the cursor.
            -- The standoff is native (rtti/Natives_Gunpoint.cpp): one read a frame, no game reads behind it.
            local _NCN    = require('NCNNatives')
            local gunRead = _NCN.GunpointRead() or { enabled = false, live = {} }
            ImGui.Separator()
            local gunOn   = gunRead.enabled == true
            local gunWant = select(1, ImGui.Checkbox('arm gunpoint##gunpoint', gunOn))
            if gunWant ~= gunOn then
                -- Off stands everybody down, natively: live standoffs behind a switch reading OFF are a bug report.
                _pending[#_pending + 1] = function() _NCN.GunpointSetEnabled(gunWant) end
            end
            tip('OFF (ships). A routine or panel standoff is refused with "gunpoint is switched off" until this is on,',
                'and `shakedown` refuses with it. Turning it OFF stands down everyone still holding.',
                'THIS POINTS A WEAPON AT V: they draw, then the native weapon aim holds it on you.',
                'Nobody turns hostile -- no attitude is touched. Session-scoped: off again on a restart.')

            -- HOLD-UPS (docs/design/holdup-robbery.md): who is held. The switch is holdup.enabled, the
            -- panel's FEATURES card.
            local hold = _NCN.HoldupRead() or { enabled = false, live = {}, freeze = {} }
            ImGui.Text(('hold-ups: %s (holdup.enabled)'):format(hold.enabled and 'on' or 'off'))
            local fz = hold.freeze or {}
            ImGui.Text(('freeze: %s, %d body(ies)'):format(fz.locked and 'locked by the draw' or 'ready',
                                                          tonumber(fz.n) or 0))
            for id, h in pairs(hold.live or {}) do
                ImGui.Text(('held: %s by %s, %.0fs'):format(tostring(id), tostring(h.robber), tonumber(h.heldS) or 0))
            end

            -- THE GUN-ARM PROBE (docs/design/npc-weapon-aim.md §2): the game's RightHand look, no animation.
            local function armProbe(preset)
                _pending[#_pending + 1] = function()
                    local npc = _Bodies and _Bodies.LastAimed
                                and _Bodies.LastAimed() or nil
                    if not IsDefined(npc) then
                        print('[NCN][lookprobe] no NPC targeted -- aim at one, then open the menu')
                        return
                    end
                    require('npc/Facing').EndGaze(npc)
                    local ok, why = require('NCNNatives').StartArmProbe(require('identity/Eid').Of(npc), preset)
                    print(ok and ('[NCN][lookprobe] arm run armed (' .. preset .. ') -- close the menu')
                          or ('[NCN][lookprobe] arm run not started -- ' .. tostring(why)))
                    if ok then require('debug/LookProbeView').Start() end
                end
            end
            if ImGui.Button('Arm aim probe: handgun (108s)##gunarm', S(210), 0) then
                armProbe('LookatPreset.Corpo_Handgun_Arms_LootAt')
            end
            ImGui.SameLine()
            if ImGui.Button('1-hand##gunarm', S(60), 0) then
                armProbe('LookatPreset.Corpo_Handgun_Right_Arm_LootAt')
            end
            ImGui.SameLine()
            if ImGui.Button('rifle##gunarm', S(60), 0) then
                armProbe('LookatPreset.Corpo_Rifle_Arms_LootAt')
            end
            ImGui.SameLine()
            if ImGui.Button('Stop##gunarm', S(60), 0) then
                _pending[#_pending + 1] = function()
                    local was, why = require('NCNNatives').StopLookProbe()
                    print('[NCN][lookprobe] stop: ' .. (was == nil and tostring(why)
                          or (was and 'asked' or 'nothing was running')))
                end
            end
            ImGui.SameLine()
            if ImGui.Button('Print log##gunarm', S(80), 0) then
                _pending[#_pending + 1] = function()
                    local s, why = require('NCNNatives').ReadLookProbe()
                    print('[NCN][lookprobe] ' .. tostring(s or why))
                end
            end
            -- BY HAND: one arm look, nudged 5 degrees at a time, to read the limit off by eye.
            local presets = { 'LookatPreset.Corpo_Handgun_Arms_LootAt', 'LookatPreset.Corpo_Handgun_Right_Arm_LootAt',
                              'LookatPreset.Corpo_Rifle_Arms_LootAt' }
            local presetNames = { 'handgun 2-hand', 'handgun 1-hand', 'rifle' }
            _live.armPick = _live.armPick or 1
            _live.armDeg  = _live.armDeg or 0
            local function armTo(deg)
                _live.armDeg = deg
                local preset = presets[_live.armPick]
                _pending[#_pending + 1] = function()
                    local npc = _Bodies and _Bodies.LastAimed
                                and _Bodies.LastAimed() or nil
                    if not IsDefined(npc) then
                        print('[NCN][lookprobe] no NPC targeted -- aim at one, then open the menu')
                        return
                    end
                    local ok, why = require('NCNNatives').WriteArmManual(require('identity/Eid').Of(npc), preset, deg)
                    if not ok then print('[NCN][lookprobe] manual arm refused -- ' .. tostring(why)) end
                end
            end
            if ImGui.Button(presetNames[_live.armPick] .. '##gunarm_pick', S(120), 0) then
                _live.armPick = _live.armPick % #presets + 1
            end
            ImGui.SameLine()
            if ImGui.Button('<< 5 left##gunarm_l', S(80), 0) then armTo(_live.armDeg - 5) end
            ImGui.SameLine()
            if ImGui.Button('5 right >>##gunarm_r', S(80), 0) then armTo(_live.armDeg + 5) end
            ImGui.SameLine()
            if ImGui.Button('arm off##gunarm_off', S(70), 0) then
                _live.armDeg = 0
                _pending[#_pending + 1] = function() require('NCNNatives').ClearArmManual() end
            end
            ImGui.SameLine()
            if ImGui.Button((_live.ubAim and 'aim: ON' or 'aim: off') .. '##gunarm_ub', S(70), 0) then
                local on = not _live.ubAim
                _live.ubAim = on
                _pending[#_pending + 1] = function()
                    local npc = _Bodies and _Bodies.LastAimed
                                and _Bodies.LastAimed() or nil
                    if not IsDefined(npc) then
                        print('[NCN][lookprobe] no NPC targeted -- aim at one, then open the menu')
                        return
                    end
                    local ok, why = require('NCNNatives').WriteUpperBodyAim(require('identity/Eid').Of(npc), on)
                    if not ok then print('[NCN][lookprobe] aim animation refused -- ' .. tostring(why)) end
                end
            end
            ImGui.SameLine()
            local d = _live.armDeg
            ImGui.Text(d == 0 and 'arm: straight ahead' or ('arm: %d %s'):format(math.abs(d), d < 0 and 'LEFT' or 'RIGHT'))

            -- THE WEAPON AIM ITSELF (npc-weapon-aim.md): arm, head and body on V, native. Draw first.
            if ImGui.Button('Hold gun on me##weaponaim', S(130), 0) then
                _pending[#_pending + 1] = function()
                    local npc = _Bodies and _Bodies.LastAimed
                                and _Bodies.LastAimed() or nil
                    if not IsDefined(npc) then
                        print('[NCN][aim] no NPC targeted -- aim at one, then open the menu')
                        return
                    end
                    local ok, why = require('npc/WeaponAim').Hold(npc, Game.GetPlayer())
                    print(ok and ('[NCN][aim] held (' .. tostring(why) .. ') -- walk around them')
                          or ('[NCN][aim] refused -- ' .. tostring(why)))
                end
            end
            ImGui.SameLine()
            if ImGui.Button('Lower##weaponaim', S(70), 0) then
                _pending[#_pending + 1] = function()
                    local npc = _Bodies and _Bodies.LastAimed
                                and _Bodies.LastAimed() or nil
                    if not IsDefined(npc) then return end
                    local was = require('npc/WeaponAim').Lower(npc)
                    print('[NCN][aim] lower: ' .. (was and 'lowered' or 'nothing was held'))
                end
            end
            tip('The real weapon aim: draw their weapon first (hub menu), then Hold. The arm and head',
                'follow you; past the hold\'s reach (handgun 30 R / 35 L, rifle 10 R / 15 L) the body',
                'turns, unless one of Lua\'s queued orders is running on them. A FOLLOWER is not turned:',
                'their follow faces you instead, and the arm holds at the limit. Lines are [aim] in the log.')

            tip('Points the targeted NPC\'s GUN ARM with the game\'s own arm look, no animation.',
                'Give them a drawn weapon first. 0-8s: arm right and back. 8-20s: arm right, then a',
                'head look left on top -- does the gun stay? 23-43s: the arm follows V -- walk around them.',
                '46-79s: STAND STILL -- the arm sweeps 0 to 180 degrees right in 15 degree steps (its reach).',
                '78-106s: the same to the LEFT, 15 to 165 -- note the step where the arm hits the body.')

            local held = type(gunRead.live) == 'table' and gunRead.live or {}
            if next(held) ~= nil then
                for who, h in pairs(held) do
                    ImGui.Text(('gunpoint: %s  %s  %.1fs  %d rule(s)%s'):format(
                        tostring(who), tostring(h.rung), tonumber(h.held_s) or 0,
                        tonumber(h.rules) or 0, h.approaching and '  [walking in]'
                                                or h.drawing and '  [drawing]' or ''))
                end
                if ImGui.Button('Stand down##gunpoint', S(100), 0) then
                    _pending[#_pending + 1] = function()
                        for who in pairs(held) do _NCN.GunpointRelease(who, 'the panel said stand down') end
                    end
                end
                ImGui.SameLine()
                -- THE FLAG A MUGGING WOULD LATCH, without a mugging. `shakedown`'s third rule reads
                -- `flag:paid`, and this is how that rule is exercised with no money system wired.
                if ImGui.Button('Latch paid##gunpoint', S(100), 0) then
                    _pending[#_pending + 1] = function()
                        print(('[NCN][gunpoint] latch paid on %s -> %s')
                              :format(tostring(npcId), tostring(_NCN.GunpointLatch(npcId, 'paid', true))))
                    end
                end
            end

            -- Live every frame the section is open: one native call returning a struct the DLL
            -- already has, with no game reads behind it.
            local g = NCN.RoutineGet(npcId)
            ImGui.Separator()

            -- THE WHOLE ANSWER FIRST, the cursor underneath. The detail below is routine-only, so
            -- reading this section told you they were on `to_the_exit` and not whether they had left
            -- the party or still had a body -- facts from two other owners. Status.Of reads all of
            -- them in ONE pass, which is also the only way the line cannot describe two moments.
            local line = Status.Line(npcId)
            ImGui.Text('status: ' .. (line or 'idle, nothing running'))
            ImGui.Separator()
            if type(g) ~= 'table' or not g.routine then
                ImGui.Text('not running a routine')
            else
                ImGui.Text(('%s / %s   %.1fs / %.0fs   depth=%d  dispatched=%d'):format(
                    tostring(g.routine), tostring(g.step ~= '' and g.step or '(between steps)'),
                    tonumber(g.elapsed) or 0, tonumber(g.hold) or 0,
                    tonumber(g.depth) or 1, tonumber(g.dispatched) or 0))
                -- THE DENOMINATOR, always: how many steps there were, not just which one ran.
                ImGui.Text(('steps: %d   on_fail: %s   driver: %s'):format(
                    tonumber(g.total) or 0, tostring(g.onFail), tostring(g.driver)))
                for _, st in ipairs(g.steps or {}) do
                    local why = tostring(st.why or '')
                    ImGui.Text(('  %-12s %-9s %-8s %s'):format(
                        tostring(st.id), tostring(st.state), tostring(st.verdict),
                        why ~= '' and ('-- ' .. why) or ''))
                end
            end
        end
    end
end

function Anim.Init(d)
    _AIControl, _AnimDouble, _AnimLibrary, _Bodies, _json = d.AIControl, d.AnimDouble, d.AnimLibrary, require('identity/Bodies'), d.json
    _Intimacy    = d.Intimacy
    _CollisionProbe = d.CollisionProbe
    _NCN            = d.NCN
end

return Anim
