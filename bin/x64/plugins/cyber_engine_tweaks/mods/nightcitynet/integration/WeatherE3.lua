--- integration/WeatherE3.lua — E3 Smart Windows (Nexus 7026), when installed, shows OUR weather.
---
--- Its panel's weather is a random TV-news line, a random graph and a sun tinted by the clock
--- (docs/design/weather-window.md §1). Through CET's GetMod('smartWindow') we reach its live windows and,
--- per window: replace its updateWeather with ours (the text and the sun's colour), hide its random
--- graph and draw the next 24 hours as bars in the same place. A window whose panel E3 failed to build
--- is rebuilt with E3's own uninit/initialize (WeatherE3.Repair). No code of theirs is used; when E3 is
--- absent, or renames what we reach for, this does nothing and says so once. E3 1.1 and 1.2 both read.
--- Data: NCN.ReadWeatherScreen() rows (native, Forecast.h ScreenRows). Our weather unknown -> their own
--- update runs and their graph comes back.
local NCN  = require('NCNNatives')
local Cron = require('lib/Cron')

local WeatherE3 = {}

-- Off = no GetMod, no poll, no touch: the switch for telling E3's own failures from ours.
local ENABLED  = true
local POLL_S   = 5.0
local REPAIR_MAX = 3    -- rebuild attempts per E3 window, then leave it be
local REPAIR_GAP = 10.0   -- seconds between attempts: E3's own setup waits 1 s
local BARS     = 'ncn_e3_bars'
-- Their graph's box inside the weather canvas: x -10, y 185, 600 x 50 (read off their layout).
local GRAPH_X, GRAPH_Y, GRAPH_W, GRAPH_H = -10, 185, 600, 50

local COLOR = {
    sunny = { 1.0, 0.76, 0.10 }, cloudy = { 0.62, 0.68, 0.74 }, rain = { 0.30, 0.62, 1.0 },
    storm = { 0.62, 0.45, 1.0 }, sandstorm = { 0.92, 0.56, 0.20 }, acid_rain = { 0.45, 0.95, 0.30 },
    fog = { 0.78, 0.78, 0.88 },
}

-- Once per distinct key: an error is keyed on its own text, so a second, different one is still said.
local _said = {}
local function once(key, s)
    if _said[key] then return end
    _said[key] = true
    print('[NCN][e3] ' .. s)
end
local function fail(what, err) once(what .. ':' .. tostring(err), what .. ' threw: ' .. tostring(err)) end

-- Into the integration list (NCN.ReadIntegrations, /api/integrations). installed nil = could not ask. Declared on
-- first use and until it takes: the natives can register after onInit.
local DECLARE = { name = 'E3 Smart Windows', link = 'https://www.nexusmods.com/cyberpunk2077/mods/7026',
                  uses = 'shows our weather and forecast on its window panels', owner = 'cet/integration/WeatherE3.lua' }
local _declared, _reported = false, nil
local function report(installed, active, status)
    local key = tostring(installed) .. '|' .. tostring(active) .. '|' .. status
    if key == _reported then return end
    if not _declared then _declared = NCN.WriteIntegration('e3', DECLARE) end
    if _declared and NCN.WriteIntegration('e3', { installed = installed, active = active, status = status }) then
        _reported = key
    end
end
WeatherE3.Report = report   -- the test drives it

local function hdr(kind)
    local c = COLOR[kind] or { 0.55, 0.66, 0.70 }
    return HDRColor.new({ Red = c[1], Green = c[2], Blue = c[3], Alpha = 1.0 })
end

--- The native rows, parsed: { now = {kind, temp, label, event, watch}, sev = {...}, hours = {{kind, t}} }.
--- nil when there is no weather (an OFF row, or the native missing).
function WeatherE3.Parse(text)
    if type(text) ~= 'string' or text == '' then return nil end
    local out = { hours = {} }
    for line in text:gmatch('[^\n]+') do
        local f = {}
        for part in (line .. '|'):gmatch('([^|]*)|') do f[#f + 1] = part end
        if f[1] == 'OFF' then return nil
        elseif f[1] == 'NOW' then out.now = { kind = f[2], temp = f[3], label = f[4], event = f[5], watch = f[6] }
        elseif f[1] == 'SEV' then out.sev = { kind = f[2], label = f[3], when = f[4], lasts = f[5] }
        elseif f[1] == 'H' then out.hours[#out.hours + 1] = { kind = f[2], t = tonumber(f[3]) or 0 }
        end
    end
    return out.now and out or nil
end

--- The panel's text, in their box's shape: a line per fact.
function WeatherE3.Text(w)
    local lines = { w.now.label .. '  ' .. w.now.temp }
    if w.now.event and w.now.event ~= '-' then lines[#lines + 1] = w.now.event
    elseif w.now.watch and w.now.watch ~= '-' then lines[#lines + 1] = 'Watch: ' .. w.now.watch end
    if w.sev then
        if w.sev.kind == 'none' then lines[#lines + 1] = w.sev.label
        elseif w.sev.when == 'now' then lines[#lines + 1] = 'Severe now: ' .. w.sev.label .. ', ' .. w.sev.lasts
        else lines[#lines + 1] = 'Next severe: ' .. w.sev.label .. ' ' .. w.sev.when .. ', ' .. w.sev.lasts end
    end
    return table.concat(lines, '\n')
end

local function nameOf(widget)
    local ok, s = pcall(function() return NameToString(widget:GetName()) end)
    if not ok then fail('reading a widget name', s); return nil end
    return s
end

-- Their graph is the one inkCanvas child of the weather canvas that is not ours.
local function showTheirGraph(parent, visible)
    local okN, n = pcall(function() return parent:GetNumChildren() end)
    if not okN then fail('counting the weather canvas children', n); return end
    for i = 0, (n or 0) - 1 do
        local ok, child = pcall(function() return parent:GetWidgetByIndex(i) end)
        if not ok then fail('reading a weather canvas child', child)
        elseif child and child:IsA('inkCanvas') and nameOf(child) ~= BARS then child:SetVisible(visible) end
    end
end

local function drawBars(c, parent, hours)
    local bars = c.__ncnBars
    if not bars then
        bars = inkCanvas.new()
        bars:SetName(CName.new(BARS))
        bars:SetAnchor(inkEAnchor.TopLeft)
        bars:SetMargin(inkMargin.new({ left = GRAPH_X, top = GRAPH_Y, right = 0.0, bottom = 0.0 }))
        bars:Reparent(parent, -1)
        c.__ncnBars = bars
    end
    bars:RemoveAllChildren()
    bars:SetVisible(true)
    if #hours == 0 then return end
    local lo, hi = math.huge, -math.huge
    for _, h in ipairs(hours) do lo = math.min(lo, h.t); hi = math.max(hi, h.t) end
    local span = math.max(hi - lo, 1.0)
    local w = GRAPH_W / #hours
    for i, h in ipairs(hours) do
        local height = 10 + (h.t - lo) / span * (GRAPH_H - 10)
        local r = inkRectangle.new()
        r:SetAnchor(inkEAnchor.TopLeft)
        r:SetMargin(inkMargin.new({ left = (i - 1) * w, top = GRAPH_H - height, right = 0.0, bottom = 0.0 }))
        r:SetSize(Vector2.new({ X = w - 4, Y = height }))
        r:SetTintColor(hdr(h.kind))
        r:Reparent(bars, -1)
    end
end

-- One window, painted with our weather; their own update when we have none.
local function paint(c)
    local w = WeatherE3.Parse(NCN.ReadWeatherScreen())
    local okP, parent = pcall(function() return c.weatherText:GetParentWidget() end)
    if not okP then fail('reading the weather canvas', parent); parent = nil end
    if not w then
        if c.__ncnOrig then c.__ncnOrig(c) end
        if parent then showTheirGraph(parent, true) end
        if c.__ncnBars then c.__ncnBars:SetVisible(false) end
        return
    end
    c.weatherText:SetText(WeatherE3.Text(w))
    if c.sunShape then c.sunShape:SetTintColor(hdr(w.now.kind)) end
    if parent then
        showTheirGraph(parent, false)
        drawBars(c, parent, w.hours)
    end
end

--- One entry of E3's `logic.controllers`: in 1.2 the controller itself (keyed by entity hash), in 1.1
--- `{controller = ...}`. nil for anything else.
function WeatherE3.ControllerOf(entry)
    if type(entry) ~= 'table' then return nil end
    if entry.windowController ~= nil then return entry end
    if type(entry.controller) == 'table' then return entry.controller end
    return nil
end

--- E3 builds a window's panel one second after the window appears and never retries, but the game
--- spawns that layout asynchronously (ComputerInkGameController.InitializeMainLayout ->
--- OnMainLayoutSpawned) and on a load it can arrive later -- then smartWindow.lua:40 fails, the panel
--- is never built and line 85 errors every 5 s (measured 2026-10-03). Once the layout exists, E3's
--- own uninit + initialize builds it. At most REPAIR_MAX tries per window. True when one was started.
function WeatherE3.Repair(c)
    if c.messagesButton ~= nil then return false end          -- built, or not E3's 1.2 shape
    if type(c.initialize) ~= 'function' or type(c.uninit) ~= 'function' then return false end
    if (c.__ncnRepairs or 0) >= REPAIR_MAX then return false end
    local now = os.clock()
    if c.__ncnRepairAt and now - c.__ncnRepairAt < REPAIR_GAP then return false end
    local okL, layout = pcall(function()
        if IsDefined(c.windowController) then return c.windowController:GetMainLayoutController() end
        return nil
    end)
    if not okL then fail('reading an E3 window layout', layout); return false end
    if not layout then return false end                       -- still not there: next poll
    c.__ncnRepairs  = (c.__ncnRepairs or 0) + 1
    c.__ncnRepairAt = now
    local ok, err = pcall(function()
        c:uninit()       -- halts the timers that keep erroring on the missing button
        c:initialize()   -- E3's own setup, now that its layout exists
    end)
    print(('[NCN][e3] an E3 window had no panel (its layout came after E3 looked) -- rebuilt it, try %d%s')
        :format(c.__ncnRepairs, ok and '' or (' -- threw: ' .. tostring(err))))
    return ok
end

-- Every outcome is said, once per distinct answer: a patch that did nothing must say why (measured
-- 2026-10-03: a session with E3's windows up logged nothing at all, and nothing could tell why).
local _lastCount
local function patchAll()
    if type(GetMod) ~= 'function' then
        once('getmod', 'CET GetMod is not available here -- E3 not patched')
        report(nil, nil, 'could not ask: CET GetMod is not available')
        return 0
    end
    local okG, e3 = pcall(GetMod, 'smartWindow')
    if not okG then
        once('getmodErr', 'GetMod(smartWindow) threw: ' .. tostring(e3))
        report(nil, nil, 'could not ask: GetMod threw')
        return 0
    end
    if not e3 then
        once('absent', 'E3 Smart Windows not installed -- nothing to patch')
        report(false, false, 'not installed')
        return 0
    end
    local list = type(e3) == 'table' and e3.logic and e3.logic.controllers
    if type(list) ~= 'table' then
        once('shape', 'E3 Smart Windows found, but not logic.controllers -- a newer E3? not patched')
        report(true, false, 'installed, but not the shape we read (a newer E3?) -- not patched')
        return 0
    end
    local windows, ready, n, rebuilt = 0, 0, 0, 0
    for _, entry in pairs(list) do
        windows = windows + 1
        local c = WeatherE3.ControllerOf(entry)
        if c and not c.weatherText and WeatherE3.Repair(c) then rebuilt = rebuilt + 1 end
        -- Their weather widgets exist a second after the window does; until then, next poll.
        if type(c) == 'table' and c.weatherText then
            ready = ready + 1
            if not c.__ncnPatched then
                c.__ncnOrig = c.updateWeather            -- theirs, found through the class
                -- Per window; their 5 s loop now paints ours. Guarded: an error of ours must not land in E3.
                c.updateWeather = function(self)
                    local ok, err = pcall(paint, self)
                    if not ok then fail('painting an E3 window', err) end
                end
                c.__ncnPatched = true
            end
            local ok, err = pcall(paint, c)
            if ok then n = n + 1 else fail('painting an E3 window', err) end
        end
    end
    local count = ('%d window(s), %d with a weather panel, %d painted, %d rebuilt'):format(windows, ready, n, rebuilt)
    if count ~= _lastCount then
        print('[NCN][e3] ' .. count)
        _lastCount = count
    end
    report(true, n > 0, count)
    return n
end

WeatherE3.PatchAll = patchAll   -- the poll's one step; the test drives it

function WeatherE3.Init(deps)
    local Lifecycle = deps and deps.Lifecycle
    if not Lifecycle then return false, 'no Lifecycle' end
    if not ENABLED then
        print('[NCN][e3] E3 Smart Windows patch is OFF (integration/WeatherE3.lua ENABLED) -- E3 is not touched')
        report(nil, false, 'our patch is switched off (WeatherE3.lua ENABLED)')
        return true
    end
    local timer
    Lifecycle.OnActivate(function()
        if timer then Cron.Halt(timer) end
        _lastCount = nil
        print('[NCN][e3] watching for E3 Smart Windows every ' .. POLL_S .. ' s')
        timer = Cron.Every(POLL_S, function()
            if Lifecycle.IsActive() then
                local ok, err = pcall(patchAll)
                if not ok then fail('the E3 poll', err) end
            end
        end)
    end)
    Lifecycle.OnDeactivate(function()
        if timer then Cron.Halt(timer); timer = nil end
    end)
    return true
end

return WeatherE3
