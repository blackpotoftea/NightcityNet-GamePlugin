--[[
debug/AudioOrbit.lua -- a test voice that circles V, with a map marker riding on it.

Hears the spatializer with no NPC involved: pan, distance falloff, and the facing cone (`facing`).
The source is the newest TTS clip, replayed whenever it ends. docs/design/voice-directivity.md §0.
]]

local AudioOrbit = {}

local Cron      = require('lib/Cron')
local Geo       = require('world/Geo')
local Lifecycle = require('Lifecycle')
local NCN       = require('NCNNatives')

local SPEAKER = 'ncn_audio_orbit'   -- the voice slot's owner; no body, no face
local MARKER  = 'ncn_audio_orbit'
local TICK    = 0.033
local REPLAY_GAP = 0.5              -- a clip just queued may not show in ActiveSpeakers yet

-- bearing is degrees off V's facing, Geo's convention: 0 front, +90 left, 180 behind, -90 right.
AudioOrbit.opts = { radius = 3.0, period = 8.0, height = 1.6, relative = true, facing = 'omni' }

-- Which way the test voice points. 'omni' sets no direction, so the cone never applies.
AudioOrbit.FACINGS = { 'omni', 'toward V', 'away', 'along' }

local _timer, _paused, _bearing = nil, false, 0.0
local _lastT   -- os.clock() of the previous step; nil at Start
local _sinceReplay, _clip, _status = REPLAY_GAP, nil, 'stopped'
-- Written by step (game thread), read by DrawOverlay (render thread): plain numbers, one assignment.
local _screen   -- { x, y (NDC, or nil when off screen), label }
local _overlayOff = false   -- one strike: a throwing onDraw would otherwise log every frame

local function log(msg) print('[NCN][orbit] ' .. msg) end

local function side(b)
    b = (b + 180.0) % 360.0 - 180.0
    if math.abs(b) <= 30 then return 'front' end
    if math.abs(b) >= 150 then return 'behind' end
    return b > 0 and 'left' or 'right'
end

local function step()
    local player = Game.GetPlayer()
    if not IsDefined(player) then return AudioOrbit.Stop('no player') end
    local feet, fwd = player:GetWorldPosition(), player:GetWorldForward()
    local o = AudioOrbit.opts
    local facing = o.relative and Geo.Yaw(fwd.x, fwd.y) or 0.0
    -- Measured, not TICK: Cron fires at most once a frame, so below 30 fps a fixed step slows the lap.
    local now = os.clock()
    local dt = math.min(now - (_lastT or now), 0.25)
    _lastT = now
    if not _paused then
        _bearing = (_bearing + 360.0 * dt / math.max(o.period, 0.5)) % 360.0
    end
    local t = math.rad(facing + _bearing)
    local p = { x = feet.x - math.sin(t) * o.radius, y = feet.y + math.cos(t) * o.radius,
                z = feet.z + o.height }

    _sinceReplay = _sinceReplay + dt
    local live = NCN.ActiveSpeakers()
    if type(live) == 'table' and not live[SPEAKER] and _sinceReplay >= REPLAY_GAP then
        _sinceReplay = 0.0
        local res = NCN.PlayTestClip(SPEAKER)
        if not tostring(res):match('^spk_') then return AudioOrbit.Stop('no clip: ' .. tostring(res)) end
        if res ~= _clip then log('source ' .. res) end
        _clip = res
    end
    local dir
    if o.facing == 'toward V' then dir = { x = math.sin(t), y = -math.cos(t), z = 0.0 }
    elseif o.facing == 'away' then dir = { x = -math.sin(t), y = math.cos(t), z = 0.0 }
    elseif o.facing == 'along' then dir = { x = -math.cos(t), y = -math.sin(t), z = 0.0 }
    end
    NCN.SetSpeakerPlace(SPEAKER, { x = p.x, y = p.y, z = feet.z }, p, dir)
    NCN.MoveMarker(MARKER, p)
    local b = (_bearing + 180.0) % 360.0 - 180.0
    _status = ('%s %+.0f deg (%s), %.1f m, facing %s, %s'):format(_paused and 'parked' or 'orbiting',
              b, side(b), o.radius, o.facing, tostring(_clip))

    -- NDC with y up, and z <= 0 is behind the lens: ContactWatch's measured convention.
    local label = ('VOICE %+.0f deg %s  %.1f m  facing %s'):format(b, side(b), o.radius, o.facing)
    local okP, v = pcall(function()
        return Game.GetCameraSystem():ProjectPoint(Vector4.new(p.x, p.y, p.z, 1.0))
    end)
    if okP and v and type(v.x) == 'number' and (type(v.z) ~= 'number' or v.z > 0)
       and math.abs(v.x) <= 1.0 and math.abs(v.y) <= 1.0 then
        _screen = { x = v.x, y = v.y, label = label }
    else
        _screen = { label = label .. '  (off screen)' }
    end
end

--- Start circling. Game thread only.
function AudioOrbit.Start()
    if _timer then return true end
    local player = Game.GetPlayer()
    if not IsDefined(player) then return false, 'no player' end
    local feet = player:GetWorldPosition()
    if not NCN.WriteMarker(MARKER, 'debug', 'Audio orbit', 'spatial audio test source',
                        { x = feet.x, y = feet.y, z = feet.z + AudioOrbit.opts.height }) then
        log('marker not drawn -- the sound still runs')
    end
    _sinceReplay, _clip, _overlayOff, _lastT = REPLAY_GAP, nil, false, nil
    _timer = Cron.Every(TICK, step, { name = 'audio:orbit' })
    log(('start r=%.1f period=%.1fs h=%.1f relative=%s'):format(AudioOrbit.opts.radius,
        AudioOrbit.opts.period, AudioOrbit.opts.height, tostring(AudioOrbit.opts.relative)))
    return true
end

function AudioOrbit.Stop(why)
    if not _timer then return end
    Cron.Halt(_timer); _timer = nil
    _screen = nil
    NCN.StopVoiceFor(SPEAKER)
    NCN.DropMarker(MARKER)
    _status = 'stopped (' .. tostring(why or 'panel') .. ')'
    log(_status)
end

function AudioOrbit.Running() return _timer ~= nil end
function AudioOrbit.Paused() return _paused end
function AudioOrbit.SetPaused(p) _paused = p == true end
function AudioOrbit.Bearing() return (_bearing + 180.0) % 360.0 - 180.0 end
function AudioOrbit.SetBearing(deg) _bearing = (tonumber(deg) or 0.0) % 360.0 end
function AudioOrbit.Status() return _status end

local function drawMarker(s, w, h)
    if s.x then
        ImGui.SetCursorPos((s.x * 0.5 + 0.5) * w - 6, (0.5 - s.y * 0.5) * h - 8)
        ImGui.TextColored(1.0, 0.85, 0.2, 1.0, '(O)')
        ImGui.SetCursorPos((s.x * 0.5 + 0.5) * w + 18, (0.5 - s.y * 0.5) * h - 8)
    else
        ImGui.SetCursorPos(w * 0.5 - 120, h * 0.85)
    end
    ImGui.TextColored(1.0, 0.85, 0.2, 1.0, s.label)
end

--- Render thread, from init.lua's onDraw: ImGui and arithmetic only, the camera was read in step.
--- Begin/End stay outside the pcall -- a swallowed End leaks the window stack (ContactWatch.DrawOverlay).
function AudioOrbit.DrawOverlay()
    local s = _screen
    if not s or _overlayOff then return end
    local okR, w, h = pcall(GetDisplayResolution)
    if not okR or type(w) ~= 'number' or w <= 0 or type(h) ~= 'number' or h <= 0 then return end
    ImGui.SetNextWindowPos(0, 0)
    ImGui.SetNextWindowSize(w, h)
    local flags = ImGuiWindowFlags.NoBackground + ImGuiWindowFlags.NoInputs
                + ImGuiWindowFlags.NoDecoration + ImGuiWindowFlags.NoNav
                + ImGuiWindowFlags.NoSavedSettings + ImGuiWindowFlags.NoFocusOnAppearing
    local _, visible = ImGui.Begin('##ncn_orbit_overlay', true, flags)
    local okD, errD = true, nil
    if visible then okD, errD = pcall(drawMarker, s, w, h) end
    ImGui.End()
    if not okD then
        _overlayOff = true
        print('[NCN][orbit] overlay threw, switched off until the next Start: ' .. tostring(errD))
    end
end

Lifecycle.OnDeactivate(function() AudioOrbit.Stop('session ending') end)

return AudioOrbit
