--[[
panels/Vehicle.lua -- every vehicle the debug menu spawns: cars and AVs.

Buttons and read-outs only. Each press is one call queued to the game thread; the AV's spawn, seats,
flight, landing, unload and delete are the DLL's (docs/design/av-flight.md). The car rows moved here
from Where unchanged.
]]

local Vehicle = {}

local Ui = require('debug/Ui')
local section, help = Ui.section, Ui.help
local Bridge = require('debug/Bridge')
local _pending = Bridge.pending

local _AIControl, _NCN

local _carRecord = 'Vehicle.v_standard3_thorton_mackinaw_ncu_player'   -- Panam's truck record (owns her livery); editable
local _carAppear = 'thorton_mackinaw_nomad_panams_truck'               -- her decals; blank = record default

local _avRecord = 'Vehicle.av_rayfield_excalibur'
local _riders   = 'Character.Judy, Character.Panam'
local _withV    = false
local _land     = true
local _ahead    = 300
local _read     = nil      -- NCN.ReadAv's last answer
local _readAt   = -1
local _status   = ''

function Vehicle.Init(d)
    _AIControl, _NCN = d.AIControl, d.NCN
end

local function say(line)
    _status = line
    print('[NCN][av] ' .. line)
end

local function refresh()
    local t, why = _NCN.ReadAv()
    _read = t
    if not t then _status = 'read failed -- ' .. tostring(why) end
end

-- Queued, then the read-out refreshed behind it.
local function ask(what, fn)
    _pending[#_pending + 1] = function()
        local t, why = fn()
        say(what .. (t and ' -- ok' or (' -- ' .. tostring(why))))
        refresh()
    end
end

local function riderList()
    local out = {}
    for name in tostring(_riders):gmatch('[^,%s]+') do out[#out + 1] = name end
    return out
end

local function drawCars()
    ImGui.Text('Cars')
    -- HER CAR. A Vehicle record + APPEARANCE (livery). Default = _ncu_player + panams_truck = the real
    -- driveable Panam truck with her decals. That record has NO default look, so the appearance is
    -- REQUIRED -- blank it and the car spawns invisible.
    ImGui.SetNextItemWidth(Ui.S(360))
    _carRecord = ImGui.InputText('record##ncn_carrec', _carRecord, 128)
    ImGui.SetNextItemWidth(Ui.S(360))
    _carAppear = ImGui.InputText('livery##ncn_carapp', _carAppear, 128)
    if ImGui.Button('Spawn Panam car near V', 0, 0) and _AIControl and _AIControl.SpawnVehicleNearV then
        local rec, app = _carRecord, _carAppear
        _pending[#_pending + 1] = function()
            _AIControl.SpawnVehicleNearV(rec, { appearance = app })
        end
    end
    ImGui.SameLine()
    if ImGui.Button('Delete car', 0, 0) and _AIControl and _AIControl.DeleteVehicles then
        _pending[#_pending + 1] = function() _AIControl.DeleteVehicles() end
    end
    help('Spawn Panam car: her truck ~5 m in front of V, behind the glitch, transient (gone on')
    help('  save/load). record _ncu_player + livery thorton_mackinaw_nomad_panams_truck = decals,')
    help('  turretless, driveable. Other liveries on that record: _saguaro_01, _deathrace_01,')
    help('  _burnt_01. Always-visible fallback: record _02_player, livery BLANK (no Panam decals).')
    help('  AVOID _nomad / _nomad_panam: turret + awful audio once V drives.')
    help('Delete car: removes ONLY cars we spawned (tag-scoped); never a game/quest car.')
end

local function drawAvRow(a)
    local riders = {}
    for _, r in ipairs(a.riders or {}) do
        riders[#riders + 1] = ('%s@%s%s'):format(tostring(r.who), tostring(r.seat),
                                                 r.seated and '' or (r.gaveUp and ' (gave up)' or ' (not yet)'))
    end
    local where = a.at and ('%.0f,%.0f,%.0f'):format(a.at[1], a.at[2], a.at[3]) or '?'
    ImGui.Text(('  %s  %s  %s%s  at %s'):format(tostring(a.eid), tostring(a.record), tostring(a.stage),
               a.phase and (' / ' .. a.phase .. (' %.0fs left'):format(a.left or 0)) or '', where))
    if a.note and a.note ~= '' then ImGui.Text('    ' .. a.note) end
    if a.why and a.why ~= '' then ImGui.Text('    why: ' .. a.why) end
    if #riders > 0 then ImGui.Text('    ' .. table.concat(riders, ', ')) end
    local eid, land, ahead = a.eid, _land, _ahead
    if ImGui.Button('Fly to pin##av' .. eid, 0, 0) then
        ask('fly to the pin', function() return _NCN.FlyAv(eid, { pin = true, land = land }) end)
    end
    ImGui.SameLine()
    if ImGui.Button(('Fly %dm ahead##av%s'):format(ahead, eid), 0, 0) then
        ask('fly ahead', function() return _NCN.FlyAv(eid, { ahead = ahead, land = land }) end)
    end
    ImGui.SameLine()
    if ImGui.Button('Unload##av' .. eid, 0, 0) then
        ask('unload', function() return _NCN.UnloadAv(eid) end)
    end
    ImGui.SameLine()
    if ImGui.Button('Fly off##av' .. eid, 0, 0) then
        ask('fly off', function() return _NCN.DepartAv(eid) end)
    end
    ImGui.SameLine()
    if ImGui.Button('Delete##av' .. eid, 0, 0) then
        ask('delete', function() return _NCN.DeleteAv(eid) end)
    end
end

local function drawAvs()
    ImGui.Text('AVs')
    local records = _read and _read.records or {}
    for i, r in ipairs(records) do
        if i > 1 then ImGui.SameLine() end
        if ImGui.SmallButton(r:gsub('^Vehicle%.', '') .. '##avrec') then _avRecord = r end
    end
    ImGui.SetNextItemWidth(Ui.S(360))
    _avRecord = ImGui.InputText('AV record##ncn_avrec', _avRecord, 128)
    ImGui.SetNextItemWidth(Ui.S(360))
    _riders = ImGui.InputText('riders##ncn_avriders', _riders, 256)
    _withV = ImGui.Checkbox('V too##ncn_avv', _withV)
    ImGui.SameLine()
    _land = ImGui.Checkbox('land at the end##ncn_avland', _land)
    ImGui.SetNextItemWidth(Ui.S(120))
    _ahead = ImGui.InputInt('ahead m##ncn_avahead', _ahead)
    if ImGui.Button('Spawn AV near V', 0, 0) then
        local rec, opts = _avRecord, { riders = riderList(), withV = _withV }
        ask('spawn ' .. rec, function() return _NCN.SpawnAv(rec, opts) end)
    end
    ImGui.SameLine()
    if ImGui.Button('Delete every AV', 0, 0) then
        ask('delete every AV', function() return _NCN.DeleteAv('') end)
    end
    help('riders: npcIds of bodies near V (our copies), or Character.* records spawned for the ride.')
    help('  The AV needs a row in data/av_seats.json; its listed seats are fixed before anyone sits.')
    help('Fly: straight up over the highest roof on the line, across, then down onto a clear spot.')
    if _status ~= '' then ImGui.Text('  ' .. _status) end
    for _, a in ipairs(_read and _read.avs or {}) do drawAvRow(a) end
end

function Vehicle.Draw()
    if not section('Vehicles (cars and AVs we spawn)',
                   'Every vehicle the debug menu puts in the world. The DLL does the work; this only asks.',
                   false) then
        return
    end
    -- The read-out is a native read: queued to the game thread, twice a second while the section is open.
    local now = os.clock()
    if _NCN and _NCN.ReadAv and now - _readAt > 0.5 then
        _readAt = now
        _pending[#_pending + 1] = refresh
    end
    drawCars()
    ImGui.Separator()
    drawAvs()
end

--- Session-scoped: the AVs died with the world.
function Vehicle.OnSessionEnd()
    _read, _status = nil, ''
end

return Vehicle
