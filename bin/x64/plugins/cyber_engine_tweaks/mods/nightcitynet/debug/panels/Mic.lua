--[[
panels/Mic.lua -- the microphone: what listens, and what happens to NPC voices while it does.

Every control writes the config (stt.*) through the DLL, the same keys the web panel's Settings page shows.
A write rebuilds the brain's host, so a line playing at that moment is cut. docs/design/mic-input.md.
]]

local Mic = {}

local _cfg = require('debug/Cfg')
local Ui = require('debug/Ui')
local S, section, help = Ui.S, Ui.section, Ui.help
local Bridge = require('debug/Bridge')
local _pending = Bridge.pending

local _mic    -- config.json's stt.* as last read; nil = read on the next draw
local _gain   -- the slider's value while dragging; written on release, never per frame

function Mic.Init(_) end

function Mic.Draw()
    if not section('Microphone', 'Speech-to-text, and the NPC voice dip while the mic key is held.') then
        return
    end
    if _mic == nil then
        _mic = _cfg.readMic()
        _gain = _mic.gain
    end

    ImGui.Text('  listening: ' .. tostring(_mic.backend)
               .. (_mic.backend == 'none' and '  (off -- set it on the web panel\'s setup page)' or ''))
    ImGui.Text('  device:    ' .. (_mic.device ~= '' and _mic.device or 'Windows default'))
    ImGui.Separator()

    local nd = ImGui.Checkbox('Lower NPC voices while the mic key is held##ncn_micduck', _mic.duck)
    if type(nd) == 'boolean' and nd ~= _mic.duck then
        _pending[#_pending + 1] = function()
            if _cfg.writeMicDuck(nd) then print('[NCN][mic] stt.duck_voices -> ' .. tostring(nd)) end
            _mic = nil
        end
    end
    help('Off by default. On speakers our own voice leaks into the recording; with headphones it cannot.')

    ImGui.SetNextItemWidth(S(300))
    local ng = ImGui.SliderFloat('volume while held##ncn_micgain', _gain, 0.0, 1.0, '%.2f')
    if type(ng) == 'number' then _gain = ng end
    -- On release: every write rebuilds the host, and a drag would rebuild it every frame.
    if ImGui.IsItemDeactivatedAfterEdit() == true then
        local g = _gain
        _pending[#_pending + 1] = function()
            if _cfg.writeMicDuckGain(g) then print(('[NCN][mic] stt.duck_gain -> %.2f'):format(g)) end
            _mic = nil
        end
    end
    help('Used only when the box above is ticked. 0 silences, 1 changes nothing. Saved on release.')
end

return Mic
