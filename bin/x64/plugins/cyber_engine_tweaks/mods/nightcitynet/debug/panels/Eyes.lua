--[[
panels/Eyes.lua -- the gaze workbench for a face the engine has stopped animating.

WHY ITS OWN TAB. On a holo-call body (a copy we spawn ~8.7km from V) the game's facial animgraph
never runs: she does not blink, and no look-at request of any shape moves her eyes. The whole
finding, the evidence and the plan are in docs/design/facial-eye.md -- read that first. What is
left open there is ONE measurement, and it is the reason this panel exists:

  the eye pose bones are HEAD-RELATIVE, and we cannot read the head from Lua.

The arithmetic that does not close: a dormant graph leaves her eye bones at REST, i.e. centred in
the head; the head demonstrably turns onto the lens; centred eyes in a head pointing at the lens
IS eye contact -- and yet she visibly looks past it. So the head look-at must land only PARTLY on
target, and the residual we would have to supply is (angle to the lens) - (angle the head took).
The second term is the unknown.

SlotComponent.GetSlotTransform(slotName, out WorldTransform) -> Bool (orphans.swift:21659) is a
scripted native, so the read needs no C++ at all -- IF a slot resolves on this body at a useful
place. Which slots exist on an NPC is not documented anywhere we have, so step one is to ask.

Everything here is a MEASUREMENT, not a feature. Nothing in this panel changes what a call looks
like; it answers whether option (1) in the design doc is buildable before any of it is built.
]]

local Eyes = {}

local Ui = require('debug/Ui')
local S = Ui.S
local section = Ui.section
local help = Ui.help
local Bridge = require('debug/Bridge')
local _pending = Bridge.pending
local Probe = require('debug/Probe')
local runProbe = Probe.Run
local NCN = require('NCNNatives')
local Geo = require('world/Geo')

-- Draw reads the studio record Bridge sampled; clicks (game thread) write the DLL's studio and resample it.
local function liveStudio() return Bridge.live.studio or {} end
local function liveFace() local f = liveStudio().face; return (f ~= nil and f ~= '') and f or nil end
local function writeStudio(dials)
    local r, why = NCN.WriteStudio(dials)
    Bridge.RefreshStudio()
    if not r then print('[NCN][eyes] ' .. next(dials) .. ' not written: ' .. tostring(why)) end
    return r or {}
end

-- THROUGH Probe.Run, NOT just the panel. Built these to render into the tab and nowhere else, and
-- the first time the answer was wanted the question was "check logs" -- there was nothing to
-- check. A probe exists so somebody ELSE can read the result; on-screen-only output makes that a
-- copy-and-paste job for forty lines of RTTI. Probe.Run prints AND appends to data/probe.log,
-- which is also why it survives the CET console's 5 MiB death.
local _note = ''            -- last probe's headline, echoed in the panel
local _lines = {}           -- ...and its body, so the tab still shows what the log got
local _degPerUnit = '30'    -- the calibration dial, as typed
local _eyeRate    = '300'   -- how fast they travel between aim updates, deg/s

-- THE CANDIDATES. No enumeration API for slot names exists that we know of, so this is a guess
-- list drawn from the rig's own bone names plus the conventional CP2077 spellings. A miss costs a
-- false return; the point is to find out which spelling this body answers to.
local SLOTS = {
    'Head', 'head', 'head_slot', 'HeadSlot',
    'LeftEye', 'RightEye', 'left_eye', 'right_eye', 'Eyes', 'eyes',
    'Neck', 'neck', 'Chest', 'chest',
    'poi_head', 'pla_eyes_tgt', 'pla_head_tgt', 'camera',
}

--- A position, whatever shape it arrives in.
---
--- `WorldTransform.Position` is a WorldPosition -- FIXED POINT, so its .x is itself a struct and
--- not a float, and formatting it straight throws "number expected, got userdata" mid-probe,
--- taking the rest of the report with it. WorldPosition.ToVector4 is the conversion; anything we
--- have not met falls through to tostring so a new shape is VISIBLE rather than fatal.
local function fmtV(v)
    if not v then return '(nil)' end
    local x, y, z = v.x, v.y, v.z
    if type(x) ~= 'number' then
        local ok, v4 = pcall(function() return WorldPosition.ToVector4(v) end)
        if ok and v4 and type(v4.x) == 'number' then x, y, z = v4.x, v4.y, v4.z end
    end
    if type(x) ~= 'number' then return '(' .. tostring(v) .. ')' end
    return ('%.3f, %.3f, %.3f'):format(x, y, z)
end

--- Every entSlotComponent on the body, BY CLASS. Not by name: the names are per-rig and nothing
--- like the class -- this body carries five (fx_communities_slots, Item_Attachment_Slot, UI_Slots,
--- Breach_Attachment_Slots, jaw), and a name-based lookup for "SlotComponent" finds none of them
--- and reports the component as absent.
local function slotComps(body)
    local out = {}
    local comps
    pcall(function() comps = body:GetComponents() end)
    for _, c in ipairs(comps or {}) do
        local cls, nm = '', '?'
        pcall(function() cls = tostring(c:GetClassName().value) end)
        pcall(function() nm = tostring(c:GetName().value) end)
        if cls == 'entSlotComponent' then out[#out + 1] = { comp = c, name = nm } end
    end
    return out
end

--- Ask the body for every candidate slot and report which answer. This is the whole question:
--- if a head-height slot resolves, design doc option (1) is buildable and cheap; if none do, the
--- residual is unreadable from here and the choice is (2) own the head or (3) zero the orbit.
local function probeSlots()
    _lines = {}
    local function say(s) _lines[#_lines + 1] = s end

    local id = NCN.StudioSubject()
    if not id then
        _note = 'no studio subject -- DIAL first (Phone call tab)'
        say(_note)
        return
    end
    local body
    pcall(function() body = Game.FindEntityByID(id) end)
    if not IsDefined(body) then
        _note = 'subject id is stale -- the body is gone'
        say(_note)
        return
    end

    local comps = slotComps(body)
    if #comps == 0 then
        _note = 'no entSlotComponent on the subject'
        say(_note)
        return
    end
    say(('%d entSlotComponent(s): each is asked for every candidate slot below.'):format(#comps))

    local hits = 0
    for _, sc in ipairs(comps) do
        say(('-- %s'):format(sc.name))
        for _, name in ipairs(SLOTS) do
            local ok, got, wt = pcall(function()
                return sc.comp:GetSlotTransform(CName.new(name))
            end)
            -- CET hands an `out` param back as an extra return, so a Bool native gives (bool, out).
            if ok and got then
                hits = hits + 1
                local pos
                pcall(function() pos = wt and (wt.Position or wt.position) end)
                -- Each hit is wrapped: one unformattable position must not abort the sweep and
                -- lose every other slot's answer with it.
                local shown = '(unreadable)'
                pcall(function() shown = pos and fmtV(pos) or tostring(wt) end)
                say(('     [hit ] %-14s %s'):format(name, shown))
            end
        end
    end
    _note = ('%d slot hits across %d components'):format(hits, #comps)
    say(_note)
    say('(misses are not listed -- the candidate list is a guess and most of it will always miss.)')
    if hits == 0 then
        say('No slot answered on any component. The head transform is not readable this way;')
        say('the remaining head-position candidate on this body is the gameTargetingComponent')
        say('named "Targeting_Head" -- see the components probe.')
    end
end

--- What components does the subject actually have? Run this when the slot probe finds nothing --
--- it is the difference between "wrong slot name" and "no such component", which is exactly the
--- distinction a miss cannot make on its own ([[a-check-that-cannot-fail]]).
local function probeComponents()
    _lines = {}
    local function say(s) _lines[#_lines + 1] = s end

    local id = NCN.StudioSubject()
    local body
    if id then pcall(function() body = Game.FindEntityByID(id) end) end
    if not IsDefined(body) then
        _note = 'no studio subject -- DIAL first'
        say(_note)
        return
    end

    local comps
    pcall(function() comps = body:GetComponents() end)
    if not comps then
        _note = 'GetComponents() unavailable on this body'
        say(_note)
        return
    end
    local n = 0
    for _, c in ipairs(comps) do
        n = n + 1
        local nm, cls = '?', '?'
        pcall(function() nm = tostring(c:GetName().value) end)
        pcall(function() cls = tostring(c:GetClassName().value) end)
        say(('  %-34s %s'):format(nm, cls))
    end
    _note = ('%d components on the subject'):format(n)
    say(_note)
end

--- The Head slot's world transform: position, and the forward its orientation points.
---
--- MEASURED 08-13: `Head` and `Chest` resolve on the `Item_Attachment_Slot` component (Head at
--- 1.62 m above her feet, which is head height). None of the other four slot components answer,
--- and no eye-level slot exists -- so this is the head reading, and there is no finer one.
local function headSlot(body)
    for _, sc in ipairs(slotComps(body)) do
        local ok, got, wt = pcall(function()
            return sc.comp:GetSlotTransform(CName.new('Head'))
        end)
        if ok and got and wt then
            local pos, q
            pcall(function() pos = wt.Position or wt.position end)
            pcall(function() q = wt.Orientation or wt.orientation end)
            return pos, q, sc.name
        end
    end
    return nil, nil, nil
end

--- Rotate an arbitrary local axis by a quaternion. Standard v + 2r(q x v) + 2q x (q x v).
local function quatRotate(q, vx, vy, vz)
    local i, j, k, r = q.i, q.j, q.k, q.r
    if type(i) ~= 'number' then return nil end
    local tx = 2.0 * (j * vz - k * vy)
    local ty = 2.0 * (k * vx - i * vz)
    local tz = 2.0 * (i * vy - j * vx)
    return vx + r * tx + (j * tz - k * ty),
           vy + r * ty + (k * tx - i * tz),
           vz + r * tz + (i * ty - j * tx)
end

-- WHICH LOCAL AXIS IS THE HEAD'S FORWARD? Not +Y. That is the body/light convention, and reading
-- the head slot under it gave facings of -168 and -107 for a subject who faces +Y with her head
-- turned at most 20 degrees -- i.e. an axis error, not a head that had swung round backwards.
--
-- A head bone's axes run with the spine chain, so this is measured rather than assumed: report
-- the facing every candidate axis yields, and the one that lands near the body's own facing is
-- the forward. Same method that settled the light rig's +Y offline.
local AXES = {
    { '+X',  1,  0,  0 }, { '-X', -1,  0,  0 },
    { '+Y',  0,  1,  0 }, { '-Y',  0, -1,  0 },
    { '+Z',  0,  0,  1 }, { '-Z',  0,  0, -1 },
}

--- The angle we would have to supply, IF we could read the head. Prints the geometry we DO know
--- so the numbers are on the record either way: where she stands, where the lens is, and the
--- body-relative angle to it. With a head reading this becomes the residual; without one it is
--- the full angle and option (2) has to cover all of it.
local function probeAngles()
    _lines = {}
    local function say(s) _lines[#_lines + 1] = s end

    local studio = NCN.ReadStudio() or {}
    local rig = studio.rig
    local id = NCN.StudioSubject()
    local body
    if id then pcall(function() body = Game.FindEntityByID(id) end) end
    if not (rig and IsDefined(body)) then
        _note = 'need a live studio -- DIAL first'
        say(_note)
        return
    end

    local p, f
    pcall(function() p = body:GetWorldPosition() end)
    pcall(function() f = body:GetWorldForward() end)
    if not p then
        _note = 'could not read the body position'
        say(_note)
        return
    end
    local facing = (f and (math.abs(f.x) + math.abs(f.y)) > 0.01)
                   and Geo.Yaw(f.x, f.y) or 0.0
    local dx, dy = rig.x - p.x, rig.y - p.y
    local dz = rig.z - (p.z + 1.65)          -- lens vs a nominal eye line
    -- Geo.Yaw already carries the engine's sign convention (forward = -sin,cos), so the delta
    -- goes in as-is. Negating it aimed the bearing back down the far side and reported -159.6
    -- where the shot's own orbit says +20.4.
    local bearing = Geo.Yaw(dx, dy)     -- yaw FROM her TO the lens
    local horiz = (bearing - facing + 180.0) % 360.0 - 180.0
    local vert = math.deg(math.atan(dz, math.sqrt(dx * dx + dy * dy)))

    say(('shot        %s'):format(tostring(studio.shot)))
    say(('body        %s   facing yaw %.1f'):format(fmtV(p), facing))
    say(('lens        %.3f, %.3f, %.3f'):format(rig.x, rig.y, rig.z))
    say(('body -> lens   horizontal %+.1f deg   vertical %+.1f deg'):format(horiz, vert))

    -- THE RESIDUAL. Everything above is knowable without the head; this is the part that decides
    -- how much work the eyes have to do, and it is the last unknown before FacialEye can be
    -- written. Measured FROM the head slot, not the body, so it is the angle her eyes actually
    -- have to cover from where they actually are.
    local hp, hq, hcomp = headSlot(body)
    if not hp then
        say('')
        say('NO Head slot -- residual unmeasurable; the eyes would have to cover the full angle.')
        _note = ('full angle %+.1f deg; no head reading'):format(horiz)
        return
    end
    local hx, hy, hz = hp.x, hp.y, hp.z
    if type(hx) ~= 'number' then
        local okc, v4 = pcall(function() return WorldPosition.ToVector4(hp) end)
        if okc and v4 then hx, hy, hz = v4.x, v4.y, v4.z end
    end
    say('')
    say(('head slot   %s   (on %s)'):format(fmtV(hp), tostring(hcomp)))

    if type(hx) ~= 'number' then return end
    local ex, ey = rig.x - hx, rig.y - hy
    local ez = rig.z - hz
    local toLens = Geo.Yaw(ex, ey)
    local vert2 = math.deg(math.atan(ez, math.sqrt(ex * ex + ey * ey)))
    say(('head -> lens   horizontal %+.1f deg   vertical %+.1f deg'):format(toLens, vert2))

    if not hq then
        say('head orientation unreadable -- residual is the head->lens figure above')
        _note = ('head -> lens %+.1f deg (orientation unreadable)'):format(toLens)
        return
    end
    say('')
    say('head facing, per candidate local axis -- the RIGHT one lands near the body facing')
    say(('(body faces %+.1f, and her head is turned at most ~20 toward the lens):'):format(facing))
    for _, a in ipairs(AXES) do
        local ax, ay = quatRotate(hq, a[2], a[3], a[4])
        if ax and (math.abs(ax) + math.abs(ay)) > 0.01 then
            local yaw = Geo.Yaw(ax, ay)
            local residual = (toLens - yaw + 180.0) % 360.0 - 180.0
            say(('   %s   facing %+7.1f   -> residual %+7.1f'):format(a[1], yaw, residual))
        else
            say(('   %s   (vertical -- no yaw)'):format(a[1]))
        end
    end
    _note = ('head -> lens %+.1f deg; pick the axis whose facing is near %+.1f')
            :format(toLens, facing)
end

function Eyes.Draw()
    if section('Eyes -- gaze workbench (docs/design/facial-eye.md)',
               'MEASUREMENT ONLY. Nothing here changes a call; it answers whether the head angle '
               .. 'can be read, which decides how FacialEye gets built.') then
        help('THE FINDING: on a call body the facial animgraph is DORMANT. She never blinks, and no')
        help('  look-at request moves her eyes. Our additive bone deltas (the TTS mouth) are the only')
        help('  live pipe to that face -- so gaze and blink have to become ours too.')
        help('THE OPEN QUESTION: eye poses are HEAD-relative and Lua cannot read the head. If a slot')
        help('  resolves at head height, that is design-doc option (1) and it is cheap.')

        -- Each runs through Probe.Run so the answer lands in data/probe.log as well as here.
        -- THE DRIVE, AND ITS TWO UNKNOWNS.
        --
        -- OFF by default. Neither number below can be derived -- which local axis is a head bone's
        -- forward, and what a weight of 1.0 buys in degrees, are both properties of the authored
        -- rig -- and getting the axis wrong is not a subtle miss: the real forward lands in the
        -- pitch term, pitch saturates, both `dir_dn` weights go hard over, and her eyes roll down
        -- and STAY there. On screen that reads as her eyes being shut, not as a bad aim. So the
        -- drive arms from here, and turning it off releases the face rather than freezing it.
        -- TWO SWITCHES, because they fail independently. FORCE LOOK takes the eyes at all; AUTO
        -- decides whether they also wander. The aim needs a calibrated basis to be worth
        -- anything; the blink and the re-fixation do not, so you can judge those first.
        -- ON BY DEFAULT and armed automatically when a call binds a face. This is a DISABLE for
        -- testing -- "does the call still look right with the eyes left to the game" -- not the
        -- switch that turns the feature on.
        local live = liveStudio()
        local drive = live.eyeDrive == true
        if ImGui.Button((drive and '[EYES: ours]' or ' eyes: DISABLED ') .. '##ncn_eyedrive',
                        S(180), 0) then
            _pending[#_pending + 1] = function()
                local now = writeStudio({ eyeDrive = not drive }).eyeDrive
                _note = 'FORCE LOOK -> ' .. tostring(now)
                _lines = { _note, now and 'her eyes and lids are ours now -- SCAN BASIS below'
                                      or 'released: the face is back to whatever else drives it' }
            end
        end
        ImGui.SameLine()
        local auto = live.eyeAuto ~= false
        if ImGui.Button((auto and '[AUTONOMY: ON]' or ' autonomy: off ') .. '##ncn_eyeauto',
                        S(160), 0) then
            _pending[#_pending + 1] = function()
                local now = writeStudio({ eyeAuto = not auto }).eyeAuto
                _note = 'autonomy -> ' .. tostring(now)
                _lines = { _note,
                    now and 'she re-fixates and looks away on the conversational schedule'
                        or 'the aim is HELD -- she looks at the lens and nothing wanders' }
            end
        end
        ImGui.SameLine()
        ImGui.Text(drive and '  (default -- a call arms this by itself)'
                          or '  (DISABLED -- she will not blink at all)')

        -- THE SCAN. Six buttons pressed blind is a bad way to find the basis: a wrong axis and a
        -- broken solve look the same on a face. This computes every pair at once and sorts them,
        -- and the right one is simply the small number.
        if ImGui.Button('SCAN BASIS (find the forward axis)##ncn_eyescan', S(280), 0) then
            _pending[#_pending + 1] = function()
                runProbe('EYES: basis scan', function()
                    local r = writeStudio({ scanBasis = true }).scanBasis or {}
                    if r.fwd == nil then
                        _note = 'scan: ' .. tostring(r.why or 'no answer')
                        _lines = { _note }
                        return _lines
                    end
                    local lines = { tostring(r.line),
                        ('picked fwd %d up %d, residual %.1f'):format(r.fwd, r.up, r.residual or -1),
                        'runner-up: ' .. tostring(r.runnerUp) }
                    lines[#lines + 1] = ''
                    lines[#lines + 1] = 'The RIGHT pair is the one with a SMALL residual (~10 deg).'
                    lines[#lines + 1] = 'Her head is already roughly on the lens, so the eyes only'
                    lines[#lines + 1] = 'have to cover what it did not. 70-160 means a wrong axis.'
                    _note = lines[2] or 'scan done'
                    _lines = lines
                    return lines
                end, false)
            end
        end

        -- FORWARD is the one that matters; UP only decides which way is "up" once forward is right.
        local basis = live.basis or {}
        local fwd, up = basis.fwd, basis.up
        -- One axis at a time: the other keeps what the DLL holds. -> fwd, up as it now reads.
        local function setBasis(f, u)
            local b = (NCN.ReadStudio() or {}).basis or {}
            writeStudio({ eyeBasis = { fwd = f or b.fwd or 3, up = u or b.up or 2 } })
            b = (NCN.ReadStudio() or {}).basis or {}
            return b.fwd or -99, b.up or -99
        end
        local AX = { { 1, '+X' }, { -1, '-X' }, { 2, '+Y' }, { -2, '-Y' }, { 3, '+Z' }, { -3, '-Z' } }
        ImGui.Text('  head forward axis:')
        for _, a in ipairs(AX) do
            ImGui.SameLine()
            local on = (fwd == a[1])
            if ImGui.Button((on and ('[' .. a[2] .. ']') or (' ' .. a[2] .. ' '))
                            .. '##ncn_eyefwd' .. a[2], S(44), 0) then
                local sel = a[1]
                _pending[#_pending + 1] = function()
                    local f, u = setBasis(sel, nil)
                    _note = ('head forward -> %d (up %d)'):format(f, u)
                    _lines = { _note,
                        'Watch her eyes: the RIGHT axis makes them travel toward the lens.',
                        'A wrong one sends them hard down or hard sideways and holds them.' }
                end
            end
        end
        ImGui.Text('  head up axis:')
        for _, a in ipairs(AX) do
            ImGui.SameLine()
            local on = (up == a[1])
            if ImGui.Button((on and ('[' .. a[2] .. ']') or (' ' .. a[2] .. ' '))
                            .. '##ncn_eyeup' .. a[2], S(44), 0) then
                local sel = a[1]
                _pending[#_pending + 1] = function()
                    local f, u = setBasis(nil, sel)
                    _note = ('head up -> %d (forward %d)'):format(u, f)
                    _lines = { _note }
                end
            end
        end

        -- DEGREES PER UNIT WEIGHT. Rig-authored and unmeasured: nothing offline says what
        -- `eye_l_dir_out = 1.0` is worth. Turn it until the gaze LANDS on the lens instead of
        -- stopping short of it or overshooting past it.
        ImGui.SetNextItemWidth(S(150))
        local dpu = ImGui.InputText('deg per unit weight##ncn_eyedpu', tostring(_degPerUnit), 8)
        if type(dpu) == 'string' then _degPerUnit = dpu end
        ImGui.SameLine()
        if ImGui.Button('APPLY##ncn_eyedpu_go', S(90), 0) then
            local v = tonumber(_degPerUnit)
            local id = liveFace()
            _pending[#_pending + 1] = function()
                if not (v and v > 0) then _note = 'deg per unit must be a positive number'; return end
                if not id then _note = 'no face bound -- DIAL first'; return end
                local ok = false
                pcall(function() ok = Game.NCN_EyeCalibrate(id, v, 0.0, 0.0) end)
                _note = ('deg/unit -> %.1f on %s (%s)'):format(v, id, ok and 'applied' or 'REFUSED')
                _lines = { _note,
                    'Smaller = the same angle asks for MORE weight, so her eyes travel further.' }
            end
        end
        ImGui.SetNextItemWidth(S(120))
        local rt = ImGui.InputText('eye speed deg/s##ncn_eyerate', tostring(_eyeRate), 8)
        if type(rt) == 'string' then _eyeRate = rt end
        ImGui.SameLine()
        if ImGui.Button('APPLY##ncn_eyerate_go', S(90), 0) then
            local v = tonumber(_eyeRate)
            local id = liveFace()
            _pending[#_pending + 1] = function()
                if not (v and v > 1) then _note = 'speed must be > 1'; return end
                if not id then _note = 'no face bound -- DIAL first'; return end
                local ok = false
                pcall(function() ok = Game.NCN_EyeRateFor(id, v) end)
                _note = ('eye speed -> %.0f deg/s (%s)'):format(v, ok and 'applied' or 'REFUSED')
                _lines = { _note,
                    'The aim only arrives once a second; this is how fast they travel BETWEEN',
                    'those updates. Too low reads as underwater, too high is the snap again.',
                    'A real 4-degree saccade takes 30-40ms, so ~300 is about right.' }
            end
        end
        ImGui.Separator()

        -- ---- MANUAL DRIVE ------------------------------------------------------------------
        -- ABSTRACT AXES ARE A BAD TEST SURFACE. "+X forward, +Z up" tells you nothing about what
        -- the rig does; these ten weights are the rig itself, with no angle, no head transform,
        -- no basis and no calibration in the way. Press "look left" and watch which way she
        -- actually looks -- that is the ground truth every dial above is calibrated AGAINST.
        ImGui.Text('MANUAL -- drive the tracks directly (overrides the aim)')
        local function sendRaw(t)
            local id = liveFace()
            _pending[#_pending + 1] = function()
                if not id then _note = 'no face bound -- DIAL first'; return end
                local ok = false
                pcall(function()
                    ok = Game.NCN_EyeTracksFor(id, t[1], t[2], t[3], t[4], t[5], t[6],
                                               t[7], t[8], t[9], t[10])
                end)
                _note = (t[1] < 0) and 'manual OFF -- back to the aim'
                                    or ('manual: ' .. (t.label or '') .. (ok and '' or '  REFUSED'))
                _lines = { _note }
            end
        end
        -- Order: lIn lOut lUp lDn  rIn rOut rUp rDn  lBlink rBlink
        local W = 1.0
        local POSES = {
            { 'look LEFT',  { 0, W, 0, 0,  W, 0, 0, 0,  0, 0 } },   -- l out + r in
            { 'look RIGHT', { W, 0, 0, 0,  0, W, 0, 0,  0, 0 } },
            { 'look UP',    { 0, 0, W, 0,  0, 0, W, 0,  0, 0 } },
            { 'look DOWN',  { 0, 0, 0, W,  0, 0, 0, W,  0, 0 } },
            { 'centre',     { 0, 0, 0, 0,  0, 0, 0, 0,  0, 0 } },
        }
        for i, p in ipairs(POSES) do
            if i > 1 then ImGui.SameLine() end
            if ImGui.Button(p[1] .. '##ncn_eyepose' .. i, S(95), 0) then
                local t = p[2]; t.label = p[1]; sendRaw(t)
            end
        end
        local LIDS = {
            { 'L eye shut',  { 0, 0, 0, 0,  0, 0, 0, 0,  W, 0 } },
            { 'R eye shut',  { 0, 0, 0, 0,  0, 0, 0, 0,  0, W } },
            { 'both shut',   { 0, 0, 0, 0,  0, 0, 0, 0,  W, W } },
            { 'lids open',   { 0, 0, 0, 0,  0, 0, 0, 0,  0, 0 } },
        }
        for i, p in ipairs(LIDS) do
            if i > 1 then ImGui.SameLine() end
            if ImGui.Button(p[1] .. '##ncn_eyelid' .. i, S(100), 0) then
                local t = p[2]; t.label = p[1]; sendRaw(t)
            end
        end
        if ImGui.Button('MANUAL OFF (back to the aim)##ncn_eyeraw_off', S(230), 0) then
            sendRaw({ -1, 0, 0, 0, 0, 0, 0, 0, 0, 0 })
        end
        help('Each button is ONE named weight at full. If "look LEFT" moves her right, the rig\'s')
        help('  in/out are the other way round and Aim needs its mirror flipped -- which is a')
        help('  different bug from a wrong head axis, and this is the only way to tell them apart.')
        ImGui.Separator()

        if ImGui.Button('PROBE SLOTS', S(140), 0) then
            _pending[#_pending + 1] = function()
                runProbe('EYES: slots on the studio subject', function()
                    probeSlots(); return _lines
                end, false)
            end
        end
        ImGui.SameLine()
        if ImGui.Button('LIST COMPONENTS', S(160), 0) then
            _pending[#_pending + 1] = function()
                runProbe('EYES: components on the studio subject', function()
                    probeComponents(); return _lines
                end, false)
            end
        end
        ImGui.SameLine()
        if ImGui.Button('ANGLE TO LENS', S(150), 0) then
            _pending[#_pending + 1] = function()
                runProbe('EYES: angle from the subject to the lens', function()
                    probeAngles(); return _lines
                end, false)
            end
        end
        help('Every probe here also appends to data/probe.log (in the DEPLOYED mod folder), so the')
        help('  answer can be read without transcribing it off the screen.')

        if _note ~= '' then
            ImGui.TextWrapped('  ' .. _note)
        end
        if #_lines > 0 then
            ImGui.Separator()
            for _, l in ipairs(_lines) do
                ImGui.TextWrapped(l)
            end
        end
    end
end

function Eyes.Init(_)
    -- Nothing injected: reads are Bridge.live.studio, writes are NCN.WriteStudio.
end

return Eyes
