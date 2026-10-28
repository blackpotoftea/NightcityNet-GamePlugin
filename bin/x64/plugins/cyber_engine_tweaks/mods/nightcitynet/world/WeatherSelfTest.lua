--- world/WeatherSelfTest.lua — every in-game weather check in one button (Internals → Weather model).
--- Skips game time itself (9 h forward, not undone), checks the service, the forecast, the screen rows,
--- a screen spawn painted by the reds, and DRIVES the sky -- rain, then sunny -- measuring the rain that
--- actually falls; logs `[NCN][wxtest] PASS|FAIL <check>` and one total line. About a minute.
--- Save/load is the one thing it cannot do: that stays a manual load (weather-native-api.md §9).
local NCN           = require('NCNNatives')
local Cron          = require('lib/Cron')
local WeatherScreens = require('world/WeatherScreens')

local WeatherSelfTest = {}

local _running = false

-- GetGameTime's seconds, through the clock native: the same clock the weather steps on.
local function nowSeconds()
    local c = NCN.ReadClock()
    return (c and c.ok and type(c.seconds) == 'number') and c.seconds or nil
end

local function skip(seconds)
    local s = nowSeconds()
    if not s then return false end
    local ok = pcall(function() Game.GetTimeSystem():SetGameTimeBySeconds(math.floor(s + seconds)) end)
    return ok
end

local function screenCount()
    local ids = NCN.ReadOwnedIds('ncn_wxscreen')
    return ids and #ids or nil
end

--- Runs the steps one after another on Cron; `done(passed, total)` at the end.
function WeatherSelfTest.Run(done)
    if _running then return false, 'already running' end
    _running = true
    local passed, total, ctx = 0, 0, {}
    local function check(ok, what, detail)
        total = total + 1
        if ok then passed = passed + 1 end
        print(('[NCN][wxtest] %s %s%s'):format(ok and 'PASS' or 'FAIL', what, detail and (' -- ' .. detail) or ''))
    end
    local function read() return NCN.ReadWeather() or {} end

    -- Each step returns how long to wait before the next one.
    local steps = {
        function()
            local w = read()
            ctx.h0 = w.hour
            ctx.wasOff = w.why == 'switched off'
            check(w.known == true, 'the weather is known', tostring(w.why or w.kind))
            check(type(w.hour) == 'number', 'it has a game hour', tostring(w.hour))
            check(skip(3600), 'skipped 1 game hour')
            return 2.5
        end,
        function()
            local w = read()
            check(ctx.h0 and w.hour == ctx.h0 + 1, 'one hour later it stepped once', ('%s -> %s'):format(ctx.h0, w.hour))
            check(skip(8 * 3600), 'skipped 8 game hours (a sleep)')
            return 2.5
        end,
        function()
            local w = read()
            check(ctx.h0 and w.hour == ctx.h0 + 9, 'eight hours later it caught up', ('%s -> %s'):format(ctx.h0, w.hour))
            NCN.WriteWeatherOn(false)
            return 1.0
        end,
        function()
            local w = read()
            check(w.known == false and w.why == 'switched off', 'switched off reads as unknown', tostring(w.why))
            NCN.WriteWeatherOn(true)
            return 2.0
        end,
        function()
            local w = read()
            check(w.known == true and ctx.h0 and w.hour == ctx.h0 + 9, 'switched on again, at the current hour',
                  tostring(w.hour))
            local f = NCN.ReadWeatherForecast(168) or {}
            check(f.known == true and f.hours == 168, 'a 7-day forecast', tostring(f.why or f.hours))
            local sum, okDays = 0, type(f.days) == 'table' and #f.days >= 7
            for _, d in ipairs(f.days or {}) do
                for _, n in pairs(d.hoursOf or {}) do sum = sum + n end
                okDays = okDays and type(d.date) == 'string'
            end
            check(okDays and sum == 168, 'its days are dated and hold all 168 hours', ('%d days, %d h'):format(#(f.days or {}), sum))
            local okSpells = true
            for _, s in ipairs(f.severe or {}) do
                okSpells = okSpells and s.startHour <= s.endHour and s.inHours >= 0 and s.hours >= 1
            end
            check(okSpells, 'its severe spells are well formed', tostring(#(f.severe or {})) .. ' spell(s)')
            local text = NCN.ReadWeatherScreen() or ''
            check(text:find('\nNOW|', 1, true) ~= nil, 'the screen data has a now row', text:match('NOW|[^\n]*'))
            ctx.reads = read().screenReads or 0   -- AFTER our own read above, or it alone would pass the paint check
            ctx.before = screenCount()
            ctx.placed = WeatherScreens.PlaceHere()
            check(ctx.placed ~= nil, 'placed a screen in front of V')
            return 5.0
        end,
        function()
            local n = screenCount()
            check(n and ctx.before and n == ctx.before + 1, 'the screen is in the world, under our tag',
                  ('%s -> %s'):format(ctx.before, n))
            local w = read()
            check((w.screenReads or 0) > ctx.reads, 'the reds painted it (it asked for the text)',
                  ('%s -> %s reads'):format(ctx.reads, w.screenReads))
            if ctx.placed then WeatherScreens.Remove(ctx.placed) end
            return 3.0
        end,
        function()
            check(screenCount() == ctx.before, 'removed again', tostring(screenCount()))
            -- The sky has had the whole test to follow; a quest's own weather is a pass that says so.
            local w = read()
            local sky = w.sky or {}
            local held = type(sky.held) == 'string' and sky.held:find('^game weather') ~= nil
            check(sky.on == true and (w.engineRaw == sky.want or held), 'the sky shows our weather',
                  ('engine %s, want %s%s'):format(tostring(w.engineRaw), tostring(sky.want),
                                                  held and (' -- ' .. sky.held) or ''))
            NCN.WriteWeatherSkyOn(false)
            return 2.0
        end,
        function()
            local sky = read().sky or {}
            check(sky.on == false and sky.written == '', 'sky drive off hands the sky back', tostring(sky.held))
            NCN.WriteWeatherSkyOn(true)
            -- Drive the sky by hand and MEASURE it: the state's name is not proof that rain falls.
            check(NCN.WriteWeatherSkyTest('24h_weather_rain', 5.0) == true, 'forced the sky to rain')
            return 20.0
        end,
        function()
            local w = read()
            local rain = tonumber(w.rainIntensity) or -1
            check(w.engineRaw == '24h_weather_rain', 'the engine shows rain', tostring(w.engineRaw))
            check(rain > 0.05, 'rain is actually falling', ('intensity %.2f'):format(rain))
            check(NCN.WriteWeatherSkyTest('24h_weather_sunny', 5.0) == true, 'forced the sky to sunny')
            return 20.0
        end,
        function()
            local w = read()
            local rain = tonumber(w.rainIntensity) or -1
            check(w.engineRaw == '24h_weather_sunny', 'the engine shows sunny', tostring(w.engineRaw))
            check(rain >= 0 and rain < 0.02, 'and the rain has stopped', ('intensity %.2f'):format(rain))
            NCN.WriteWeatherSkyTest('', 0)
            return 3.0
        end,
        function()
            local w = read()
            local sky = w.sky or {}
            local held = type(sky.held) == 'string' and sky.held:find('^game weather') ~= nil
            check(sky.written == sky.want or held, 'released: our driver takes the sky back',
                  ('written %s, want %s'):format(tostring(sky.written), tostring(sky.want)))
            return 0
        end,
    }

    local i = 0
    local function nextStep()
        i = i + 1
        if i > #steps then
            -- Leave the model as found: switched off by weather.enabled stays off.
            if ctx.wasOff then NCN.WriteWeatherOn(false) end
            print(('[NCN][wxtest] %d/%d passed'):format(passed, total))
            _running = false
            if done then done(passed, total) end
            return
        end
        local ok, wait = pcall(steps[i])
        if not ok then
            check(false, 'step ' .. i .. ' threw', tostring(wait))
            wait = 0
        end
        Cron.After(math.max(0.1, wait or 0), nextStep)
    end
    nextStep()
    return true
end

return WeatherSelfTest
