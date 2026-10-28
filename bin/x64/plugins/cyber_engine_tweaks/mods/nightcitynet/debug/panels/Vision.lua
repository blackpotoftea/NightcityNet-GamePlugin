--[[
panels/Vision.lua -- grab the screen, which is where NPC vision comes from
(docs/design/npc-vision.md).

Desktop path is measured green: 4K in 35 ms warm, 16 ms to a 111 KB 1024 px JPEG. Only the game can
answer whether WGC returns a frame in EXCLUSIVE fullscreen, which is what this button is for.

In the result line: "** CAPTURE BORDER NOT SUPPRESSED **" kills the feature (§4), and the timing is
worker-thread latency, not dropped frames.

The capture takes the whole monitor, so GRAB NOW photographs this menu. GRAB IN 3 s is for a clean
frame -- press it and close the overlay.
]]

local Vision = {}

local Ui = require('debug/Ui')
local S = Ui.S
local section = Ui.section
local help = Ui.help
local Bridge = require('debug/Bridge')
local Log = require('Log')
local NCN = require('NCNNatives')
local _pending = Bridge.pending
local _live = Bridge.live
local _json

-- THE SEQUENCE IS THE DLL'S (vision/Shoot): arm, build, stop, wait, copy, tear down, disarm. This panel
-- picks who and in what pose. done(ok, text) on the `shoot` event. -> started; a refusal is traced.
local function shoot(req, done)
    local token, why = NCN.StartShoot(req, done)
    if not token then Log.Trace('[vision]', 'shoot refused:', tostring(why)) end
    return token ~= nil
end
-- Game thread: is the studio claimed, and by what. A failed read is busy -- never stop what we cannot see.
local function studioInUse()
    local use, known = NCN.ReadStudioUse()
    if not known then return true, 'the studio could not be asked' end
    return use ~= '', use
end
local function stopIdleStudio()
    local s = NCN.ReadStudio()
    if s and s.up == true then NCN.StopStudio() end
end

local SHOT_ORDER = { 'FACE', 'BUST', 'PAIR', 'BODY', 'HIGH', 'LOW', 'FLAT' }   -- vision/Shot's ShotOrder
local _subject = 'panam'   -- who the lens is pointed at
local _anim = ''           -- the pose to hold, '' for none
local _shot = 'FACE'       -- a SHOT_ORDER entry
-- 'here' is the one worth pressing twice: the studio is a lit box, and a selfie usually wants a
-- world behind it. It only works near V -- the target holds what the streaming system holds.
local PLACES = { 'studio', 'here' }
local _place = 'studio'
local _wear = ''           -- a wardrobe category or intent; '' leaves them as they are
local _emotion = ''        -- an emotion name; '' sets none
local _lookLens = true     -- eyes on the lens is what makes it read as a selfie
-- Which target the capture takes, and how the HDR one is graded. Both are runtime knobs because
-- both are questions you answer by LOOKING at the result (npc-selfie.md).
local _outFmt, _outFlags = '10', '1'
-- THE LOOK, and it is ONE pipeline: exposure -> curve -> encode, plus a per-destination trim in
-- stops. It lives in the DLL (native/src/vision/Look.h) and every capture path goes through it --
-- the sweep, the capture, the photo, the model frame. These fields are the whole transform; there
-- is no second grade anywhere else.
-- The defaults here mirror the DLL's fitted ones (native/src/vision/Look.h): solved against a
-- screen grab of the engine's own resolve of this camera, matching its lit-skin level, its
-- skin-to-backdrop ratio and its hair hue at once.
local _exposure, _white, _photoEV = '0.70', '4.0', '-2.0'
local _lift = '0.35'                       -- 0 = the curve's own toe, 1 = none (Reinhard's)
local _gainR, _gainG, _gainB = '1.00', '0.95', '0.75'   -- the white balance, in linear
-- 'clip' is not a look, it is the BASELINE: no tonemap, clamp and encode. The camera's target is
-- linear half-float with values well past 1.0, so there is no "raw" 8-bit picture to fall back to
-- -- this is the closest thing, and what everything above 1.0 clipping actually costs is visible
-- in it rather than argued about. 'hill' vs 'aces' is a HUE difference, not a taste one: the
-- per-channel fit keeps whichever channel is largest, which turned hair blue.
local CURVES = { 'hill', 'aces', 'reinhard', 'clip' }
local _curve = 'hill'

-- EVERY step goes to nightcitynet-lua.log as [vision]. The native already logs its own outcome to
-- the brain log, and that was not enough: a press that never reached the native, a native that
-- answered "busy", and a poll chain killed by a session reset all looked identical from the couch --
-- nothing in any log said the button had been touched. Grep: `[vision]` in both logs.
local function trace(...) Log.Trace('[vision]', ...) end

local _note = 'nothing grabbed yet'
-- A stale generation drops its countdown step, so a second press REPLACES the first. Without it
-- both chains share Bridge's one-drain-per-Tick and halve: 2 presses = 6.0 s, 5 = 14.9 s.
local _gen = 0
local _maxEdge = '1024'   -- longest edge of the JPEG; 0 = keep the full frame
local _quality = '82'     -- jpeg quality 1..100

-- One poll per frame, so this is a frame count: ~10 s at 60 fps. Long enough for a 205 ms first
-- grab, short enough that a wedged worker says so.
local MAX_POLLS = 600

-- ~3 s at 60 fps. Frame-counted, not Bridge.Defer: Defer holds ONE slot for the whole menu and
-- panels/Facial.lua already uses it, so an emotion click would silently cancel a grab you have
-- already looked away from.
local DELAY_FRAMES = 180

-- Waits for the SCREEN grab's answer. The lens shots wait in the DLL, which holds the studio up until it lands.
local function poll(n)
    return function()
        local line = ''
        local ok = pcall(function() line = Game.NCN_VisionPoll() or '' end)
        if not ok then
            _note = 'NCN_VisionPoll threw -- old DLL?'
            trace('poll THREW at frame', n)
            return
        end
        if line ~= '' then
            _note = line
            trace('done after', n, 'frames:', line)
            return
        end
        if n >= MAX_POLLS then
            _note = 'no answer after ' .. n .. ' frames -- the worker never finished'
            trace('TIMEOUT after', n, 'frames -- the worker never finished')
            return
        end
        _pending[#_pending + 1] = poll(n + 1)
    end
end

-- Queued onto the game thread, never called from Draw: Draw is the RENDER thread (debug/Bridge.lua).
-- `describe` picks the native: Grab writes the JPEG and stops, Describe also asks the vision model
-- and puts its answer in the poll line.
-- kind: nil = grab only, 'scene', or 'actor'. `vars` is the actor prompt's own variables.
local function grab(edge, quality, describe, kind, vars)
    return function()
        local r = ''
        local ok = pcall(function()
            if kind == 'actor' then
                local payload = (_json and _json.encode(vars or {})) or '{}'
                r = Game.NCN_VisionDescribeAs('actor', payload, edge, quality) or ''
            elseif describe then
                r = Game.NCN_VisionDescribe(edge, quality) or ''
            else
                r = Game.NCN_VisionGrab(edge, quality) or ''
            end
        end)
        trace(kind or (describe and 'scene' or 'grab'), 'edge=' .. tostring(edge),
              'q=' .. tostring(quality), '->', (r == '' and '<no answer>' or r))
        if not ok or r == '' then
            _note = 'the vision native did not answer -- is the deployed DLL this build?'
            return
        end
        if r == 'busy' then
            _note = 'a grab is already running'
            return
        end
        -- Whitelist, not "neither empty nor busy": the native already answers "failed" too.
        if r ~= 'started' then
            _note = 'grab refused: ' .. r
            trace('REFUSED:', r)
            return
        end
        _note = 'grabbing ...'
        _pending[#_pending + 1] = poll(1)
    end
end

-- Runs on the game thread, one step per Tick, and re-queues itself. See DELAY_FRAMES.
local function countdown(n, edge, quality, gen, describe)
    return function()
        if gen ~= _gen then
            trace('countdown gen', gen, 'dropped at frame', n, '-- a newer press owns the timer')
            return
        end
        if n <= 1 then
            grab(edge, quality, describe)()
            return
        end
        _note = 'grabbing in ' .. math.ceil(n / 60) .. ' s -- CLOSE THE OVERLAY'
        _pending[#_pending + 1] = countdown(n - 1, edge, quality, gen, describe)
    end
end


function Vision.Draw()
    if section('Vision — grab the screen', 'the picture a vision model would be given') then
        -- SINGLE ASSIGNMENT. CET's InputText returns (text, selected); wrapping it in tonumber()
        -- passes the bool as `base` and throws, killing this panel and every one below it.
        local edgeText = ImGui.InputText('longest edge px##ncn_vis_edge', _maxEdge, 8)
        if type(edgeText) == 'string' then _maxEdge = edgeText end
        local qText = ImGui.InputText('jpeg quality##ncn_vis_q', _quality, 8)
        if type(qText) == 'string' then _quality = qText end
        help('1024 px is the model-sized frame (~110 KB). 0 keeps the full 3840x2160 -- that is the')
        help('  stored-photo path, ~1.1 MB, not something to send an LLM every turn.')

        -- The native clamps quality but not maxEdge, and EncodeJpeg only downscales on > 0, so a
        -- typed -1 would silently write the full frame.
        local e = math.floor(tonumber(_maxEdge) or 1024)
        if e ~= e then e = 1024 end   -- NaN compares false against both bounds; LuaJIT parses "nan"
        if e < 0 then e = 0 elseif e > 8192 then e = 8192 end
        local qq = math.floor(tonumber(_quality) or 82)
        if qq < 1 then qq = 1 elseif qq > 100 then qq = 100 end

        -- The press itself is traced HERE, on the render thread, before anything is queued: a press
        -- that never produced a queued closure is otherwise invisible in every log.
        if ImGui.Button('GRAB NOW##ncn_vis_now', S(150), 0) then
            _gen = _gen + 1          -- and a pending countdown stands down
            _note = 'grabbing ...'
            trace('PRESS grab now, edge=' .. e, 'q=' .. qq, 'gen=' .. _gen)
            _pending[#_pending + 1] = grab(e, qq, false)
        end
        ImGui.SameLine()
        if ImGui.Button('GRAB IN 3 s##ncn_vis_delay', S(150), 0) then
            _gen = _gen + 1
            _note = 'grabbing in 3 s -- CLOSE THE OVERLAY'
            trace('PRESS grab in 3s, edge=' .. e, 'q=' .. qq, 'gen=' .. _gen)
            _pending[#_pending + 1] = countdown(DELAY_FRAMES, e, qq, _gen, false)
        end
        help('GRAB NOW photographs this menu with everything else -- the capture takes the whole')
        help('  monitor. Use the delayed one for a clean frame of the game.')

        if ImGui.Button('DESCRIBE NOW##ncn_vis_desc', S(150), 0) then
            _gen = _gen + 1
            _note = 'grabbing + describing ...'
            trace('PRESS describe now, edge=' .. e, 'q=' .. qq, 'gen=' .. _gen)
            _pending[#_pending + 1] = grab(e, qq, true)
        end
        ImGui.SameLine()
        if ImGui.Button('DESCRIBE IN 3 s##ncn_vis_descdelay', S(150), 0) then
            _gen = _gen + 1
            _note = 'describing in 3 s -- CLOSE THE OVERLAY'
            trace('PRESS describe in 3s, edge=' .. e, 'q=' .. qq, 'gen=' .. _gen)
            _pending[#_pending + 1] = countdown(DELAY_FRAMES, e, qq, _gen, true)
        end
        help('DESCRIBE also asks llm.vision_model and prints its answer below -- 1.6-12 s, so the')
        help('  poll runs on while you wait. The PICTURE is only viewable in the browser panel.')

        -- The ACTOR prompt writes a recognition record for ONE person. Our frame is the whole
        -- screen rather than a render of one body (which is how OmniSight does it), so the prompt
        -- has to be TOLD which person -- that is what the looked-at NPC's name is for here.
        local who = _live.shownName or 'NPC'
        if ImGui.Button('DESCRIBE LOOKED-AT NPC##ncn_vis_actor', S(230), 0) then
            _gen = _gen + 1
            _note = 'describing ' .. who .. ' ...'
            trace('PRESS describe actor:', who, 'edge=' .. e, 'q=' .. qq, 'gen=' .. _gen)
            _pending[#_pending + 1] = grab(e, qq, true, 'actor', {
                subject = 'the person in the middle of the frame -- the game calls them ' .. who,
            })
        end
        ImGui.SameLine()
        ImGui.Text(who)
        help('Look at them FIRST, then press. The name is only a pointer -- the prompt is told never')
        help('  to put a name in its answer, so what comes back is a description, not an identity.')

        ImGui.Separator()
        -- The lens at V's own camera: what V sees, without the HUD. Queued: a click is the render thread.
        if ImGui.Button('CAPTURE V\'S VIEW (lens)##ncn_lens_vview', S(220), 0) then
            _pending[#_pending + 1] = function()
                local from, fwd
                local okC, errC = pcall(function()
                    from, fwd = Game.GetTargetingSystem():GetDefaultCrosshairData(Game.GetPlayer())
                end)
                if not okC then print('[NCN][vision] GetDefaultCrosshairData threw: ' .. tostring(errC)) end
                if not (from and fwd) then _note = 'capture: no crosshair data'; return end
                local rig = require('world/Geo').LensAt({ x = from.x, y = from.y, z = from.z },
                    { x = from.x + fwd.x * 10, y = from.y + fwd.y * 10, z = from.z + fwd.z * 10 }, 0.0)
                if not rig then _note = 'capture: could not aim'; return end
                rig.fov = 70.0
                local ok = shoot({ lensAt = rig, kind = 'capture', use = 'a picture' },
                    function(done, text) _note = (done and 'saved: ' or 'FAILED: ') .. tostring(text) end)
                _note = ok and 'capturing V\'s view ...' or 'refused -- the lens is busy'
                trace('PRESS capture V view ->', _note)
            end
        end
        help('A JPEG in data/vision (MO2 overwrite); the path appears here when it lands.')

        ImGui.Separator()
        -- THE LENS, and the panel is only a CALLER of it: the sequence is the DLL's shoot. What is left here
        -- is who, in what pose.
        ImGui.Text('NPC-eye lens -- a picture of one NPC, nothing on screen')
        local subjText = ImGui.InputText('who##ncn_lens_npc', _subject, 48)
        if type(subjText) == 'string' then _subject = subjText end
        local animText = ImGui.InputText('pose (blank = none)##ncn_lens_anim', _anim, 64)
        if type(animText) == 'string' then _anim = animText end
        if ImGui.BeginCombo('shot##ncn_lens_shot', _shot) then
            for _, name in ipairs(SHOT_ORDER) do
                if ImGui.Selectable(name, name == _shot) then _shot = name end
            end
            ImGui.EndCombo()
        end

        -- THE REST OF THE SHOOT (docs/design/npc-selfie.md): where, in what, feeling what.
        if ImGui.BeginCombo('place##ncn_lens_place', _place) then
            for _, name in ipairs(PLACES) do
                if ImGui.Selectable(name, name == _place) then _place = name end
            end
            ImGui.EndCombo()
        end
        local wearText = ImGui.InputText('wear (blank = as they are)##ncn_lens_wear', _wear, 32)
        if type(wearText) == 'string' then _wear = wearText end
        local emoText = ImGui.InputText('emotion (blank = none)##ncn_lens_emo', _emotion, 32)
        if type(emoText) == 'string' then _emotion = emoText end
        local lookAtLens = ImGui.Checkbox('eyes on the lens##ncn_lens_look', _lookLens)
        if type(lookAtLens) == 'boolean' then _lookLens = lookAtLens end
        help('place: "studio" is the lit box; "here" stands them 2.5 m in front of you, facing you,')
        help('  with the real world behind them -- and it only works NEAR V, because the target')
        help('  holds what is streamed. wear: formal / relaxed / default / undress / sleep.')

        -- One request, built once: the two buttons differ only in what they ask to come back.
        local function request(kind)
            return { npc = _subject, shot = _shot, anim = _anim, place = _place,
                     wear = (_wear ~= '' and _wear or nil),
                     emotion = (_emotion ~= '' and _emotion or nil),
                     look = (_lookLens and 'lens' or 'player'),
                     kind = kind, edge = e, quality = qq }
        end
        local function fire(kind, verb)
            trace('PRESS lens ' .. verb .. ':', _subject, _shot, _anim, _place, _wear, _emotion)
            _note = 'lens: ' .. verb .. ' ' .. _subject .. ' ...'
            local req = request(kind)
            _pending[#_pending + 1] = function()   -- a click is the render thread
                local started = shoot(req, function(ok, text) _note = (ok and '' or 'FAILED: ') .. tostring(text) end)
                if not started then _note = 'refused -- a shot is already in flight, or no NPC named' end
            end
        end

        -- THE ONE EXPERIMENT THAT CAN MOVE THE CTD. Six crashes in a row have landed 0.5-0.8 s
        -- after `[NCN][spawned] freed ncn_studio_svc` -- the engine destroying the RTT camera and
        -- the copied body. Nothing of ours runs at the fault; our whole contribution is causing
        -- that create/destroy cycle ~25 times a session (docs/design/npc-vision.md 8.4.3).
        --
        -- Keeping the lens up removes the cycle without removing the camera, which is the only way
        -- to tell those two apart: take ten shots with this on. Crash rate collapses -> it is the
        -- teardown, and the fix is to POOL the studio instead of rebuilding it per photo. Still
        -- crashes -> it is the camera existing at all, and the spawn recipe is where to look.
        --
        -- IT IS NOT A SHIPPING MODE. While it is on the studio stays claimed, so the studio's use
        -- refuses every NPC spawn in the game -- release it with the Call panel's TEAR DOWN.
        local liveShoot = _live.shoot or {}
        local keptUp = liveShoot.keepUp == true
        local keepUp = ImGui.Checkbox('KEEP THE LENS UP between shots##ncn_lens_keepup', keptUp)
        if type(keepUp) == 'boolean' and keepUp ~= keptUp then
            _pending[#_pending + 1] = function()
                local r, why = NCN.WriteShoot({ keepUp = keepUp })
                if not r then trace('keep-up not written:', tostring(why)) end
                Bridge.RefreshStudio()
            end
            trace('keep-up ->', tostring(keepUp))
            _note = keepUp and 'lens stays up -- the studio is CLAIMED until you TEAR DOWN'
                            or 'lens tears down per shot (normal)'
        end
        help('The CTD A/B: six crashes have landed within a second of the studio being freed.')
        help('  On = no teardown between shots. Take ten, and see whether it still happens.')
        help('  While on, every NPC spawn in the game is refused -- TEAR DOWN in the Call panel.')

        if liveShoot.busy == true then ImGui.Text('a shot is in flight ...') end
        if ImGui.Button('CAPTURE##ncn_lens_cap', S(150), 0) then fire('capture', 'capturing') end
        ImGui.SameLine()
        if ImGui.Button('DESCRIBE##ncn_lens_desc', S(150), 0) then
            fire('describe_actor', 'describing')
        end
        ImGui.SameLine()
        -- EVERY candidate, one JPEG each, format in the filename. This is how the output was
        -- identified in the first place.
        --
        -- AND IT HAS ANSWERED THE SDR QUESTION: NO. Swept 2026-08-15 at 1024 with the feed up --
        -- 41 candidates, and the fmt 24 / 26 / 28 ones are purple static and rainbow garbage. The
        -- camera's picture exists ONLY in fmt 10, the linear HDR intermediate, so the tonemap is
        -- ours to do (native/src/vision/Look.h) and there is no graded copy to switch to. Kept
        -- because it is how that gets re-checked after a game patch, not because it is still open.
        if ImGui.Button('SWEEP (every candidate)##ncn_lens_sweep', S(190), 0) then
            fire('sweep', 'sweeping')
        end
        help('CAPTURE writes the chosen target. SWEEP writes EVERY candidate as')
        help('  rtt_NN_fmtF_flG.jpg -- open them and see which format holds the picture.')
        help('  DESCRIBE asks the vision model what the LENS sees, not the screen.')
        help('  Both need a camera ALREADY DRAWING -- use the one-press button below instead.')

        -- ONE PRESS, WHOLE EXPERIMENT. The buttons above answer nothing on their own: a sweep with
        -- no studio built photographs an empty target set, which reads exactly like "there is no
        -- SDR target" -- the thing being measured. Getting a real answer meant BUILD STUDIO in the
        -- Call panel, SHOW VISION FEED here, then SWEEP, in that order, and any slip produced a
        -- confident wrong result. The lens already sequences build -> draw -> quiesce -> job ->
        -- teardown for every photo; the sweep is just another job.
        if ImGui.Button('SHOOT + SWEEP (one press, answers the SDR question)##ncn_lens_shootsweep',
                        S(360), 0) then
            _pending[#_pending + 1] = function()
                -- A STUDIO ALREADY UP IS THE COMMON CASE, not an error. Looking at the holo feed
                -- leaves one running, and the shoot then refuses with "the studio would not start
                -- -- is one already up?" -- which is accurate, unactionable, and cost a whole test
                -- round: four presses, four refusals, no files, and the only sweep on disk was a
                -- day old. Stop the standing studio and take the shot.
                --
                -- STOP IT RATHER THAN SWEEP IT. The copy gate wants the camera quiesced; copying a
                -- render target the camera is still drawing into is the crash this probe was built
                -- around. So the answer is never "sweep the live one".
                -- The use, NOT `up`. `up` answers "is a body standing there", which is false for
                -- the whole window between Start committing and the subject streaming in -- and it
                -- says nothing about WHO holds the studio. Stopping one mid-holo-call would hang up
                -- on the player to run a diagnostic, which is never the right trade.
                local busy, why = studioInUse()
                if busy then
                    _note = 'the studio is busy with ' .. tostring(why) .. ' -- not touching it'
                    trace(_note)
                    return
                end
                stopIdleStudio()
                local started = shoot({
                    npc = 'panam', shot = 'FACE', look = 'lens', kind = 'sweep',
                }, function(ok, why)
                    _note = ok and ('swept -- ' .. tostring(why)) or ('sweep FAILED: ' .. tostring(why))
                    trace('shoot+sweep ->', _note)
                end)
                if not started then
                    _note = 'lens refused -- see the log; a studio may still be up'
                    trace(_note)
                end
            end
        end
        help('Builds the studio, points the camera at Panam, waits for it to draw, then writes')
        help('  EVERY target as rtt_NN_fmtF_flG.jpg and tears down. fmt 10 = the HDR one we')
        help('  tonemap; a graded picture in fmt 28 means we can stop tonemapping entirely.')

        -- CALIBRATION: one frame, both pipelines, so the difference can be measured.
        if ImGui.Button('CALIBRATE (feed on screen + our copy, same frame)##ncn_lens_calib',
                        S(360), 0) then
            _pending[#_pending + 1] = function()
                local busy, why = studioInUse()
                if busy then
                    _note = 'the studio is busy with ' .. tostring(why); trace(_note); return
                end
                stopIdleStudio()
                -- THE HOLO FEED, not the vision one. This opened the VISION atlas first time out
                -- and the screen grab photographed a MAGENTA square -- our own "image drew nothing"
                -- placeholder -- because the vision dtex never receives pixels. The holo dtex does,
                -- which is why the call video looks right, and it is the only place the engine's
                -- resolved copy of our camera can be seen.
                --
                -- It must stay up through the shot: the point is to photograph the ENGINE's
                -- rendering of this camera at the same instant we copy the camera's own target.
                local fed = ''
                pcall(function() fed = Game.NCN_HoloViewOpen(512.0, true) or '' end)
                trace('calibrate: feed ->', (fed ~= '' and fed or 'NCN_HoloViewOpenAtlas missing'))
                local started = shoot({
                    npc = 'panam', shot = 'FACE', look = 'lens', kind = 'calibrate',
                }, function(ok, why2)
                    _note = (ok and 'calibrated -- ' or 'calibrate FAILED: ') .. tostring(why2)
                    trace('calibrate ->', _note)
                end)
                if not started then _note = 'lens refused -- see the log' end
            end
        end
        help('Opens the vision feed, then shoots. The screen grab catches the ENGINE\'s tonemapped')
        help('  version of the same frame our readback copies raw -- the difference between the two')
        help('  files IS the transform we are currently guessing at. Leave the feed visible.')

        -- WHICH target counts as the output. fmt 10 = the HDR intermediate we tonemap; 28 = the
        -- resolved sRGB one with the game's own grade already applied.
        local fmtText = ImGui.InputText('output fmt##ncn_vis_outfmt', _outFmt, 8)
        if type(fmtText) == 'string' then _outFmt = fmtText end
        ImGui.SameLine()
        local flagText = ImGui.InputText('flags##ncn_vis_outflags', _outFlags, 8)
        if type(flagText) == 'string' then _outFlags = flagText end
        ImGui.SameLine()
        if ImGui.Button('set output##ncn_vis_setout', S(110), 0) then
            local fm, fl = math.floor(tonumber(_outFmt) or 10), math.floor(tonumber(_outFlags) or 1)
            _pending[#_pending + 1] = function()
                local r = ''
                pcall(function() r = Game.NCN_VisionOutput(fm, fl) or '' end)
                _note = r ~= '' and r or 'NCN_VisionOutput missing -- old DLL?'
                trace('output match ->', _note)
            end
        end
        help('fmt 10 / flags 1 = the HDR target, and it is the ONLY one that holds the picture --')
        help('  measured 08-15, the fmt 24/26/28 candidates are noise. There is no graded copy of')
        help('  this camera to switch to, so the look below is the whole grade.')

        -- THE LOOK -- the WHOLE transform, in one row, because it is one pipeline in the DLL.
        -- Live: press `set look`, take another shot, judge it. No rebuild, no restart.
        local exText = ImGui.InputText('exposure##ncn_vis_exp', _exposure, 8)
        if type(exText) == 'string' then _exposure = exText end
        ImGui.SameLine()
        if ImGui.BeginCombo('curve##ncn_vis_curve', _curve) then
            for _, name in ipairs(CURVES) do
                if ImGui.Selectable(name, name == _curve) then _curve = name end
            end
            ImGui.EndCombo()
        end
        -- THE WHITE POINT IS REINHARD'S AND NOBODY ELSE'S. Shown only under that curve: it was
        -- offered for a fortnight after ACES replaced it, so the one knob an operator reached for
        -- to fix a washed-out photo had nothing behind it.
        if _curve == 'reinhard' then
            local wpText = ImGui.InputText('white##ncn_vis_white', _white, 8)
            if type(wpText) == 'string' then _white = wpText end
        end
        -- HOW MUCH TOE TO GIVE BACK. What put real black in the picture, and far too much of it:
        -- the studio backdrop fell below luma 8 where the engine holds it at ~10 with detail.
        ImGui.SetNextItemWidth(S(70))
        local liftText = ImGui.InputText('lift##ncn_vis_lift', _lift, 8)
        if type(liftText) == 'string' then _lift = liftText end
        ImGui.SameLine()
        -- THE WHITE BALANCE, and it is why the hair went blue: the engine's grade is warm and ours
        -- was not, so our shadows kept the blue rim light while the highlights went orange.
        ImGui.SetNextItemWidth(S(50))
        local grText = ImGui.InputText('##ncn_vis_gr', _gainR, 6)
        if type(grText) == 'string' then _gainR = grText end
        ImGui.SameLine()
        ImGui.SetNextItemWidth(S(50))
        local ggText = ImGui.InputText('##ncn_vis_gg', _gainG, 6)
        if type(ggText) == 'string' then _gainG = ggText end
        ImGui.SameLine()
        ImGui.SetNextItemWidth(S(50))
        local gbText = ImGui.InputText('gain R/G/B##ncn_vis_gb', _gainB, 6)
        if type(gbText) == 'string' then _gainB = gbText end

        -- The SMS bubble's own exposure, in stops, and the only per-destination number there is.
        ImGui.SetNextItemWidth(S(70))
        local evText = ImGui.InputText('photo EV (SMS bubble)##ncn_vis_photoev', _photoEV, 8)
        if type(evText) == 'string' then _photoEV = evText end
        ImGui.SameLine()
        if ImGui.Button('set look##ncn_vis_setlook', S(110), 0) then
            -- A PATCH, so a field left blank or mistyped falls back to the SHIPPING value rather
            -- than to some other number that then gets blamed on the pipeline.
            local patch = string.format(
                '{"exposure":%.4f,"curve":"%s","white":%.3f,"lift":%.4f,' ..
                '"gain":[%.4f,%.4f,%.4f],"photoEV":%.4f}',
                tonumber(_exposure) or 0.70, _curve, tonumber(_white) or 4.0,
                tonumber(_lift) or 0.35, tonumber(_gainR) or 1.00, tonumber(_gainG) or 0.95,
                -- Every fallback here is the SHIPPING value, not a neutral one: a mistyped field
                -- must land back on the default rather than on some third number that then gets
                -- blamed on the pipeline. (The same slip in the Phone panel's tint made its own
                -- A/B answer backwards.)
                tonumber(_gainB) or 0.75, tonumber(_photoEV) or -2.0)
            _pending[#_pending + 1] = function()
                local r = ''
                pcall(function() r = Game.NCN_VisionLook(patch) or '' end)
                _note = r ~= '' and r or 'NCN_VisionLook missing -- old DLL?'
                trace('look ->', _note)
            end
        end
        help('One pipeline: gain -> exposure -> curve -> lift -> encode, then the photo trim.')
        help('  curve: hill (default, grades in AP1 -- the hue-correct one) | aces (per channel,')
        help('  turns dark hair blue) | reinhard (uses white) | clip = NO tonemap at all.')
        help('  lift 0..1 hands the toe back: 0 crushes the backdrop to black, 1 is Reinhard.')
        help('  gain is the white balance in LINEAR -- 1/0.95/0.75 is the engine\'s warmth, fitted.')
        help('  photo EV shifts ONLY the PNG a message paints; it takes effect on the NEXT shot.')

        -- THE LAST PICTURE, NOT A LIVE ONE. This binds an inkImage to the VISION atlas and puts it
        -- on screen -- and the lens it belongs to is gone by the time any shot returns, because
        -- the shoot tears the studio down as its last step. So what this shows is whatever the target
        -- last held, which is still the fastest way to answer "did the camera draw anything at
        -- all" when a capture comes back black.
        --
        -- It answered the question it was built for: the lens DOES draw with nothing displaying
        -- its target (measured 2026-08-14, feed off, Panam in colour). Kept as a fault-finder.
        if ImGui.Button('SHOW VISION FEED##ncn_vis_feed', S(180), 0) then
            _pending[#_pending + 1] = function()
                local r = ''
                local ok = pcall(function()
                    r = Game.NCN_HoloViewOpenAtlas(512.0, 'ncn\\vision\\ncn_vision_atlas.inkatlas') or ''
                end)
                _note = (ok and r ~= '') and ('feed: ' .. r)
                    or 'NCN_HoloViewOpenAtlas missing -- reds needs a FULL restart to recompile'
                trace('show vision feed ->', _note)
            end
        end
        ImGui.SameLine()
        if ImGui.Button('HIDE FEED##ncn_vis_feedoff', S(120), 0) then
            _pending[#_pending + 1] = function()
                pcall(function() Game.NCN_HoloViewClose() end)
                _note = 'feed closed'
                trace('hide vision feed')
            end
        end
        help('Shows what the capture target LAST held -- the lens is torn down when a shot ends, so')
        help('  this is never live. A TEST surface: the shipping path draws nothing on screen.')
        ImGui.Separator()
        -- WHAT IS LEFT BY HAND: the two that only READ. The by-hand arm/capture/disarm went with
        -- the sequence -- a capture pressed out of order is the thing that killed the process, and
        -- there is no reason to keep a button for it now that one call does the whole safe order.
        ImGui.Text('probe state:')
        if ImGui.Button('STATUS##ncn_rtt_status', S(110), 0) then
            _pending[#_pending + 1] = function()
                local r, why = NCN.VisionRtt('status')
                _note = r or why
                trace('rtt status ->', _note)
            end
        end
        ImGui.SameLine()
        -- The unhook, kept because it is the one thing worth being able to do out of band: it
        -- restores the vtable and releases the targets, and a run that died mid-sequence is the
        -- case where you want that by hand.
        if ImGui.Button('DISARM##ncn_rtt_off', S(110), 0) then
            _pending[#_pending + 1] = function()
                local r, why = NCN.VisionRtt('disarm')
                _note = r or why
                trace('rtt disarm ->', _note)
            end
        end
        help('Read `placed`/`committed` as well as `matched`: zero across them means the hook never')
        help('  fired, which is NOT the same as "no texture". `quiesced` is the copy gate.')

        ImGui.Separator()
        ImGui.TextWrapped(_note)
        help('The JPEG lands in the DEPLOYED mod folder as data/vision/last.jpg, overwritten each')
        help('  grab, and the same line is written to the brain log as [vision].')
    end
end

function Vision.Init(deps)
    _json = deps and deps.json   -- the actor prompt's vars go over as a JSON string
end

-- A session reset clears Bridge's queue mid-countdown, and the note it leaves is a PROMISE
-- ("grabbing in 3 s") that would otherwise stand forever.
function Vision.Reset()
    _gen = _gen + 1
    _note = 'nothing grabbed yet'
end

return Vision
