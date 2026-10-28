--[[
anim/ContactWatch.lua -- the door onto the DLL's contact watch (anim/ContactWatch, rtti/Natives_ContactTick.cpp).

Measuring is the DLL's own tick: which scenes measure, every slot and rig read, the named pairs, the feed into
body sound and the gauge. What stays here is what only CET can do -- the overlay, painted with ImGui on the
render thread from points the DLL projected -- and the panel's switches. docs/design/body-collision.md.

THE SPLIT IS LOAD-BEARING. onDraw is the RENDER thread, and a native from there is this repo's one uncatchable crash
class: Tick (game thread) reads the points and the probe's snapshot into plain tables; DrawOverlay and the panel
read only those.
]]

local ContactWatch = {}

local NCN = require('NCNNatives')
local Eid = require('identity/Eid')

local SNAPSHOT_S = 0.25         -- the panel's readout; the dots are read every frame while drawing

local TOUCHING, GROIN, SHAFT, FACE, HOT = 6, 3, 4, 5, 1   -- the DLL's tints (anim/ContactWatch.h)

local _forced   = false
local _bailed   = false         -- the overlay threw: Tick switches the probe off, on the game thread
local _frame    = nil           -- this frame's projected points: written by Tick, read by DrawOverlay
local _snap     = {}            -- ReadContactProbe's last answer
local _since    = SNAPSHOT_S

local function refresh()
    local s, why = NCN.ReadContactProbe()
    if s then _snap = s; _forced = s.forced == true; return end
    if _snap.why ~= why then print('[NCN][collision] probe unreadable: ' .. tostring(why)) end
    _snap = { why = why }
end

--- deps.Lifecycle: Tick stops with the world, so without this the last frame stays painted through a load.
function ContactWatch.Init(deps)
    local lc = deps and deps.Lifecycle
    if lc then lc.OnDeactivate(function() _frame, _snap = nil, {} end) end
    refresh()
end

--- Game thread, behind the Lifecycle gate. Nothing but two reads; the measuring is the DLL's.
function ContactWatch.Tick(dt)
    if _bailed then _bailed = false; ContactWatch.SetForced(false) end
    _since = _since + (tonumber(dt) or 0)
    if _since >= SNAPSHOT_S then _since = 0; refresh() end
    if not _forced then _frame = nil; return end
    _frame = NCN.ReadContactDots()
end

function ContactWatch.SetForced(on)
    local r = NCN.WriteContactProbe(on)
    _forced = r == true
    if not _forced then _frame = nil end
    refresh()
    return _forced
end
function ContactWatch.IsForced() return _forced end
function ContactWatch.Pairs() return _snap.pairs or {} end
function ContactWatch.Last() return _snap.last end
function ContactWatch.Consumers() return _snap.consumers end
function ContactWatch.Wanted() return _snap.wanted == true end
function ContactWatch.Tuning() return _snap.tuning or {} end
function ContactWatch.AuthoredOnly() return _snap.authoredOnly ~= false end
function ContactWatch.SetAuthoredOnly(on)
    local r = NCN.WriteContactAuthoredOnly(on)
    refresh()
    return r
end
function ContactWatch.SetWanted(on) return NCN.WriteContactWanted(on) end
function ContactWatch.Tune(key, value)
    local ok = NCN.WriteContactTune(key, value)
    refresh()
    return ok == true
end
function ContactWatch.Dump() return NCN.DumpContactTune() end

--- One shot on a body: the capsule axis and the hips' axes, into the brain log.
function ContactWatch.Calibrate(body)
    local eid = body and Eid.Of(body)
    if not eid then print('[NCN][collision] calibrate: no body'); return end
    if not NCN.CalibrateContact(eid) then print('[NCN][collision] calibrate: ' .. eid .. ' is not here') end
end

-- ---------------------------------------------------------------------------------------------
-- THE RENDER THREAD. Arithmetic and ImGui only. Begin/End are NOT inside a pcall: a pcall spanning them swallows the
-- End on a throw, the window stack grows every frame, and the game's mouse look dies.

local function drawDots(pts, w, h)
    for _, p in ipairs(pts) do
        local sx = (p.x * 0.5 + 0.5) * w      -- NDC, y up: measured by the switch-on calibration line
        local sy = (0.5 - p.y * 0.5) * h
        if sx > 0 and sx < w and sy > 0 and sy < h then
            ImGui.SetCursorPos(sx - 3, sy - 3)
            if     p.t == TOUCHING then ImGui.TextColored(1.0, 1.0, 1.0, 1.0, '@')
            elseif p.t == GROIN    then ImGui.TextColored(0.3, 1.0, 0.3, 1.0, 'O')
            elseif p.t == SHAFT    then ImGui.TextColored(1.0, 1.0, 0.2, 1.0, 'O')
            elseif p.t == FACE     then ImGui.TextColored(1.0, 0.4, 1.0, 1.0, 'O')
            elseif p.t == HOT      then ImGui.TextColored(1.0, 0.3, 0.3, 1.0, 'o')   -- follower, rig
            else                        ImGui.TextColored(0.3, 0.6, 1.0, 1.0, 'o')   -- lead, rig
            end
        end
    end
end

function ContactWatch.DrawOverlay()
    if not _forced then return end
    local pts = _frame
    if not pts or #pts == 0 then return end
    -- One strike and the drawing stops: a throw here takes CET's aggregated overlay down, checkbox included.
    local function bail(err)
        _forced, _bailed = false, true
        print('[NCN][collision] overlay threw, drawing switched OFF to keep the CET menu usable: ' .. tostring(err))
    end
    -- A sandbox global returning a TUPLE; ImGui.GetDisplaySize does not exist in CET.
    local okR, w, h = pcall(GetDisplayResolution)
    if not okR then return bail(w) end
    if type(w) ~= 'number' or w <= 0 or type(h) ~= 'number' or h <= 0 then
        return bail('GetDisplayResolution gave ' .. tostring(w) .. ',' .. tostring(h))
    end
    ImGui.SetNextWindowPos(0, 0)
    ImGui.SetNextWindowSize(w, h)
    local flags = ImGuiWindowFlags.NoBackground + ImGuiWindowFlags.NoInputs + ImGuiWindowFlags.NoDecoration
                + ImGuiWindowFlags.NoNav + ImGuiWindowFlags.NoSavedSettings + ImGuiWindowFlags.NoFocusOnAppearing
    -- (open, shouldDraw): `open` passed true so CET always calls the real Begin and the End below balances it.
    local _, visible = ImGui.Begin('##ncn_collision_overlay', true, flags)
    local okD, errD = true, nil
    if visible then okD, errD = pcall(drawDots, pts, w, h) end
    ImGui.End()
    if not okD then bail(errD) end
end

return ContactWatch
