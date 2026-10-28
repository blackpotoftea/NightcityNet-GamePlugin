--[[
debug/MenuHint.lua -- the box pointing a new player at the web panel.

Top centre from game start, in the menu and in game, until DON'T SHOW THIS AGAIN is ticked. Shown
while config.json's `tutorial.menu_hint` is true; the tick writes it false through NCN.ConfigSet.
docs/design/first-run-tutorial.md §2.6.

THREADS. Draw runs on the render thread, so it only records the tick; the write is Tick's, on the
game thread. Tick runs above init.lua's session gate, so it skips a transition (Lifecycle inactive
after having been active): a call through the VM mid-load is unsafe.
]]

local MenuHint = {}

local NCN       = require('NCNNatives')
local Lifecycle = require('Lifecycle')

local _show      = false   -- the flag, read at load
local _url       = 'http://localhost:8477'
local _dismissed = false   -- ticked, waiting for Tick to write it
local _wasActive = false   -- Lifecycle has been active this run
local _dead      = false

-- One strike, like CacheBar: this shares init.lua's single onDraw with the debug menu.
local function bail(err)
    _dead = true
    print('[NCN][hint] menu hint threw, drawing switched OFF for this session: ' .. tostring(err))
end

---@param cfg table  the decoded config.json
function MenuHint.Configure(cfg)
    local t = type(cfg) == 'table' and cfg.tutorial or nil
    -- Absent is not false: a config from before the key shows the box.
    _show = not (type(t) == 'table' and t.menu_hint == false)
    local web  = type(cfg) == 'table' and cfg.web or nil
    local port = type(web) == 'table' and tonumber(web.port) or nil
    _url = 'http://localhost:' .. tostring(port and math.floor(port) or 8477)
end

function MenuHint.Tick()
    -- Never inside a load (Bridge.IdleTick's rule): write only while live, or before the first activation.
    local active = Lifecycle.IsActive()
    if active then _wasActive = true end
    if not active and _wasActive then return end
    if not _dismissed then return end
    _dismissed = false
    local r = NCN.ConfigSet('tutorial.menu_hint', 'false')
    if r and r.ok then
        print('[NCN][hint] menu hint off: tutorial.menu_hint = false')
    else
        print('[NCN][hint] could not save tutorial.menu_hint = false: '
              .. tostring(r and r.error or 'ConfigSet native missing') .. ' -- hidden for this run only')
    end
end

---@param overlayOpen boolean  CET only routes the mouse to ImGui while its overlay is up
function MenuHint.Draw(overlayOpen)
    if _dead or not _show then return end

    local okR, w, h = pcall(GetDisplayResolution)
    if not okR then return bail(w) end
    if type(w) ~= 'number' or w <= 0 or type(h) ~= 'number' or h <= 0 then
        return bail('GetDisplayResolution gave ' .. tostring(w) .. ',' .. tostring(h))
    end

    local ww = w * 0.30
    ImGui.SetNextWindowPos((w - ww) / 2, h * 0.03)
    ImGui.SetNextWindowSize(ww, 0)
    local flags = ImGuiWindowFlags.NoDecoration + ImGuiWindowFlags.NoNav
                + ImGuiWindowFlags.NoSavedSettings + ImGuiWindowFlags.NoFocusOnAppearing
                + ImGuiWindowFlags.NoMove

    -- `true` so CET always calls the real Begin; Begin/End outside the pcall (CacheBar.lua says why).
    local _, visible = ImGui.Begin('##ncn_menu_hint', true, flags)
    local okD, errD = true, nil
    if visible then
        okD, errD = pcall(function()
            ImGui.TextWrapped('To configure NightCityNet, visit ' .. _url)
            local ticked, pressed = ImGui.Checkbox("Don't show this again", false)
            if pressed and ticked then
                _dismissed = true
                _show = false
            end
            if not overlayOpen then
                ImGui.TextWrapped('(Open the Cyber Engine Tweaks overlay to tick it.)')
            end
        end)
    end
    ImGui.End()
    if not okD then bail(errD) end
end

return MenuHint
