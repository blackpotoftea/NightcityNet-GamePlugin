--[[
LightRig.lua -- the studio's light for the next shot, drawn inside panels/Phone: the auto rig or the single
corridor lamp (the A/B control), the key:fill ratio, and what each lamp has now. docs/design/auto-light-rig.md.
The DLL owns all of it; this only writes the switch and reads the record on a press, queued to onUpdate.
]]
local Ui = require('debug/Ui')
local S = Ui.S
local _pending = require('debug/Bridge').pending
local NCN = require('NCNNatives')

local LightRig = {}

local _ratio = 2.0
local _read, _readWhy

local function refresh()
    _read, _readWhy = NCN.ReadLightRig()
    if type(_read) == 'table' and type(_read.ratio) == 'number' then _ratio = _read.ratio end
end

local function write(spec)
    local ok, why = NCN.WriteLightRig(spec)
    if not ok then print('[NCN][light] not written: ' .. tostring(why)) end
    refresh()
end

local function lampLine(l)
    local asked = type(l.asked) == 'table' and l.asked or {}
    local line = ('%s  %s  asked %.0f lm'):format(tostring(l.role), tostring(l.state), tonumber(asked.lumens) or 0)
    if type(l.actual) == 'table' then
        line = line .. ('  has %.0f lm, on=%s, ours=%s'):format(tonumber(l.actual.intensity) or 0, tostring(l.on),
                                                               tostring(l.actual.ours))
    elseif l.actualWhy then
        line = line .. '  unread: ' .. tostring(l.actualWhy)
    end
    if l.why and l.why ~= '' then line = line .. '  (' .. tostring(l.why) .. ')' end
    return line
end

function LightRig.Draw()
    ImGui.Text('Studio light (next shot):')
    ImGui.SameLine()
    if ImGui.Button('auto rig##ncn_light_rig', S(90), 0) then
        _pending[#_pending + 1] = function() write({ mode = 'rig' }) end
    end
    ImGui.SameLine()
    if ImGui.Button('single lamp##ncn_light_single', S(100), 0) then
        _pending[#_pending + 1] = function() write({ mode = 'single' }) end
    end
    ImGui.SameLine()
    if ImGui.Button('read##ncn_light_read', S(60), 0) then _pending[#_pending + 1] = refresh end
    Ui.tip('auto rig = key, fill and rim, metered on a real body; single = the old corridor lamp. ' ..
           'Taken by the next shot. The meter frame is saved as data/vision/light_meter_last.jpg.')
    local v, used = ImGui.SliderFloat('key:fill ratio##ncn_light_ratio', _ratio, 1.0, 8.0)
    if used and type(v) == 'number' and v ~= _ratio then
        _ratio = v
        _pending[#_pending + 1] = function() write({ ratio = v }) end
    end
    if _read == nil then
        if _readWhy then ImGui.Text('not read: ' .. tostring(_readWhy)) end
        return
    end
    local st = type(_read.studio) == 'table' and _read.studio or {}
    ImGui.Text(('next: %s   this shot: %s, plan %s, pass %s%s'):format(tostring(_read.mode), tostring(st.shot),
        tostring(st.plan), tostring(st.pass), st.meter and ' (metered)' or ''))
    for _, l in ipairs(type(_read.lamps) == 'table' and _read.lamps or {}) do ImGui.Text(lampLine(l)) end
end

return LightRig
