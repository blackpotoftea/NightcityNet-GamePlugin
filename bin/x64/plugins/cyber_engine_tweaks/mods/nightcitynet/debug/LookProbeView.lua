--[[
debug/LookProbeView.lua -- what the native look-layer probe is doing, drawn in the world.

A marker floats on each of the two targets, and a banner names the step, which looks are live and where
the head measures, so the head can be judged against something. The probe itself is native
(rtti/Natives_LookProbe.cpp); this only reads its status. Shaped on debug/AudioOrbit.lua.
docs/design/npc-attention.md §6.1.
]]

local LookProbeView = {}

local Cron      = require('lib/Cron')
local json      = require('lib/json')
local Lifecycle = require('Lifecycle')
local NCN       = require('NCNNatives')

local TARGETS  = { 'LEFT', 'RIGHT' }   -- the status fields are the lowercase names
local TICK     = 0.033
local POLL     = 0.2    -- the status read; steps are seconds apart
local LINGER   = 4.0    -- how long the last banner stays after the run ends

local _timer, _sincePoll, _endedFor = nil, POLL, nil
local _state            -- the last decoded status
local _markersUp = {}   -- name -> true once dropped
-- Written by step (game thread), read by DrawOverlay (render thread): plain values, one assignment.
local _screen           -- { banner = { lines }, points = { { x, y (NDC, nil off screen), label, live } } }
local _overlayOff = false

local function log(msg) print('[NCN][lookprobe] ' .. msg) end

local function poll()
    local s, why = NCN.ReadLookProbe()
    if not s then return nil, why end
    local ok, t = pcall(json.decode, s)
    if not ok or type(t) ~= 'table' then return nil, 'status would not decode: ' .. tostring(t) end
    return t
end

local function step()
    _sincePoll = _sincePoll + TICK
    if _sincePoll >= POLL then
        _sincePoll = 0.0
        local t, why = poll()
        if not t then return LookProbeView.Stop(why) end
        _state = t
        if t.running then _endedFor = nil else _endedFor = (_endedFor or 0.0) + POLL end
    end
    local t = _state
    if not t then return end
    if _endedFor and _endedFor >= LINGER then return LookProbeView.Stop('run ended') end

    local banner = {
        ('LOOK PROBE  step %s/%s%s'):format(tostring(t.step), tostring(t.of), t.running and '' or '  (ended)'),
        tostring(t.say or ''),
        ('live looks:  A = %s    B = %s'):format((t.heldA ~= nil and t.heldA ~= '') and t.heldA or '-',
                                                (t.heldB ~= nil and t.heldB ~= '') and t.heldB or '-'),
        tostring(t.head or ''),   -- measured: degrees from the body's facing, L/R
    }
    local held = tostring(t.heldA or '') .. ' ' .. tostring(t.heldB or '')
    local points = {}
    for _, name in ipairs(TARGETS) do
        local c = t[name:lower()]
        local p = type(c) == 'table' and { x = c[1], y = c[2], z = c[3] } or nil
        if p and type(p.x) == 'number' and type(p.y) == 'number' and type(p.z) == 'number' then
            if not _markersUp[name] then
                _markersUp[name] = NCN.WriteMarker('ncn_look_probe_' .. name, 'debug', 'Look probe ' .. name,
                                                'a look target', p) == true
                if not _markersUp[name] then log(name .. ' map marker not drawn -- the on-screen label still runs') end
            end
            local live = held:find(name, 1, true) ~= nil
            local label = name .. (live and '  <-- a look is aimed HERE' or '')
            -- NDC with y up, and z <= 0 is behind the lens: AudioOrbit's measured convention.
            local okP, v = pcall(function()
                return Game.GetCameraSystem():ProjectPoint(Vector4.new(p.x, p.y, p.z, 1.0))
            end)
            if okP and v and type(v.x) == 'number' and (type(v.z) ~= 'number' or v.z > 0)
               and math.abs(v.x) <= 1.0 and math.abs(v.y) <= 1.0 then
                points[#points + 1] = { x = v.x, y = v.y, label = label, live = live }
            else
                points[#points + 1] = { label = label .. '  (off screen)', live = live }
            end
        end
    end
    _screen = { banner = banner, points = points }
end

--- Start drawing. Game thread only; stops itself a few seconds after the run ends.
function LookProbeView.Start()
    if _timer then return true end
    _sincePoll, _endedFor, _state, _overlayOff, _markersUp = POLL, nil, nil, false, {}
    _timer = Cron.Every(TICK, step, { name = 'lookprobe:view' })
    return true
end

function LookProbeView.Stop(why)
    if not _timer then return end
    Cron.Halt(_timer); _timer = nil
    _screen = nil
    for name in pairs(_markersUp) do NCN.DropMarker('ncn_look_probe_' .. name) end
    _markersUp = {}
    log('view off (' .. tostring(why or 'panel') .. ')')
end

function LookProbeView.Running() return _timer ~= nil end

local function draw(s, w, h)
    local by = h * 0.12
    for i, line in ipairs(s.banner or {}) do
        ImGui.SetCursorPos(w * 0.5 - 360, by + (i - 1) * 22)
        ImGui.TextColored(1.0, 0.85, 0.2, 1.0, line)
    end
    local row = #(s.banner or {})
    for _, p in ipairs(s.points or {}) do
        local r, g, b = 1.0, 0.85, 0.2
        if p.live then r, g, b = 0.3, 1.0, 0.4 end
        if p.x then
            ImGui.SetCursorPos((p.x * 0.5 + 0.5) * w - 6, (0.5 - p.y * 0.5) * h - 8)
            ImGui.TextColored(r, g, b, 1.0, '(O)')
            ImGui.SetCursorPos((p.x * 0.5 + 0.5) * w + 18, (0.5 - p.y * 0.5) * h - 8)
        else
            ImGui.SetCursorPos(w * 0.5 - 360, by + row * 22)
            row = row + 1
        end
        ImGui.TextColored(r, g, b, 1.0, p.label)
    end
end

--- Render thread, from init.lua's onDraw: ImGui and arithmetic only, the camera was read in step.
--- Begin/End stay outside the pcall -- a swallowed End leaks the window stack (ContactWatch.DrawOverlay).
function LookProbeView.DrawOverlay()
    local s = _screen
    if not s or _overlayOff then return end
    local okR, w, h = pcall(GetDisplayResolution)
    if not okR or type(w) ~= 'number' or w <= 0 or type(h) ~= 'number' or h <= 0 then return end
    ImGui.SetNextWindowPos(0, 0)
    ImGui.SetNextWindowSize(w, h)
    local flags = ImGuiWindowFlags.NoBackground + ImGuiWindowFlags.NoInputs
                + ImGuiWindowFlags.NoDecoration + ImGuiWindowFlags.NoNav
                + ImGuiWindowFlags.NoSavedSettings + ImGuiWindowFlags.NoFocusOnAppearing
    local _, visible = ImGui.Begin('##ncn_lookprobe_overlay', true, flags)
    local okD, errD = true, nil
    if visible then okD, errD = pcall(draw, s, w, h) end
    ImGui.End()
    if not okD then
        _overlayOff = true
        print('[NCN][lookprobe] overlay threw, switched off until the next Start: ' .. tostring(errD))
    end
end

Lifecycle.OnDeactivate(function() LookProbeView.Stop('session ending') end)

return LookProbeView
