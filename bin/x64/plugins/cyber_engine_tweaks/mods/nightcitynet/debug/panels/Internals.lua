--[[
panels/Internals.lua -- the MOD's own plumbing, not anybody in the world.

Everything here answers a question about us: does this build's type really have that method, do the
two `known` sets agree, where do our native overlays sit. Nothing here is about an NPC -- that is
what every other panel is for, and why this one was called `Dev` and told a reader nothing.

The input box and the money card are game overlays, not part of this panel, so their position is
tuned here and applied the next time they open.
]]

local Internals = {}

local Ui = require('debug/Ui')
local S = Ui.S
local section = Ui.section
local help = Ui.help
local Bridge = require('debug/Bridge')
local _pending = Bridge.pending
local _cfg = require('debug/Cfg')

local _NCN, _ProgressBar, _setTransferSecs
-- The chat box's place as the DLL last answered it, read on the game thread; the why when it would not read.
local _box, _boxWhy, _boxAsked, _boxAt, _boxGen = nil, nil, false, -math.huge, 0
local _card, _cardWhy, _cardAsked, _cardAt, _cardGen = nil, nil, false, -math.huge, 0   -- the yes/no card, the same way
-- Mirrors the native switch, which is ON at boot (DecisionPolicy.h kDecisionsOnByDefault). Not
-- assumed: nil means nobody has asked yet, and Draw asks once so a missing DLL never draws a lie.
local _decisionsOn = nil
local _taskSoakOn = false    -- the AddTask soak; off at every boot
local _taskStatus, _taskProbe   -- last reads of NCN.TaskStatus / NCN.TaskProbeResult

-- The transfer bar's panel state. Declared HERE, above Draw: a local's scope starts after its
-- declaration, so the same names written below would compile to global reads that are nil forever.
local _barHeader  = 'MONEY TRANSFER'
local _barSecs    = 2.5
local _barMoney   = true
local _barId, _barOutcome, _barWhy

local _dumpType  = 'workWorkspotSystem'  -- RTTI type to reflect (NCN.DumpType)
local _saveName  = ''                    -- the save the Saves section loads or deletes, by folder name
local _wx = { read = nil, asked = false }   -- the weather's last NCN.ReadWeather; one table, one upvalue
local _crowd = { read = nil, asked = false }   -- the crowd owner's last NCN.ReadCrowd
function Internals.Draw()
    -- =========================================================================================
    -- RTTI — the authoritative answer to "does type X actually have method Y on THIS build?"
    -- Every probe above exists because we guessed at a method name and were wrong. This is how
    -- you stop guessing.
    -- =========================================================================================
    -- ON AT EVERY BOOT since 2026-09-25, and deliberately not a config key: this lets a second model
    -- replace the action the character's own reply asked for, so turning it OFF must be one click
    -- and never a rebuild. docs/design/jev-decisions.md
    if section('Typed decisions',
               'A typed call runs beside the reply and can replace its [ACTION:] tag when it is '
               .. 'confident. On by default; the tag stands whenever it declines.') then
        -- ASKED ONCE, NOT ASSUMED. The panel has no idea what the DLL booted with -- and a box drawn
        -- from a guess is how a write-only switch read ON with nothing being asked (audit, 09-24).
        if _decisionsOn == nil then
            _decisionsOn = false   -- claim it, so the queued read below is not queued every frame
            _pending[#_pending + 1] = function()
                _decisionsOn = (_NCN and _NCN.ReadDecisions and _NCN.ReadDecisions()) == true
            end
        end
        local want = ImGui.Checkbox('Decide actions##ncndec', _decisionsOn == true)
        if want ~= _decisionsOn then
            _decisionsOn = want
            _pending[#_pending + 1] = function()
                local got = _NCN and _NCN.SetDecisions and _NCN.SetDecisions(want)
                -- TAKES BACK WHAT IS IN FORCE: a missing native answers false, and the box must show
                -- the switch the game really has, not the one we asked for.
                _decisionsOn = got == true
                print('[NCN][dec] typed decisions ' .. (_decisionsOn and 'ON' or 'off'))
            end
        end
        -- ...AND RE-READ ON DEMAND, because the game can change it without us: a config reload from
        -- the web panel builds a new Brain, and a write-only box kept drawing the old state.
        if ImGui.Button('Re-read##ncndecr', S(90), 0) then
            _pending[#_pending + 1] = function()
                _decisionsOn = (_NCN and _NCN.ReadDecisions and _NCN.ReadDecisions()) == true
            end
        end
        ImGui.SameLine()
        ImGui.Text(_decisionsOn and 'the game says ON' or 'the game says off')
        help('Every turn logs both the decision and the tag the reply wrote, so disagreements\n'
             .. 'are countable from turns.jsonl while this is on.')
    end

    -- docs/design/weather-native-api.md §8: on at boot, read-only (drives no sky, no prompt line).
    if section('Weather model',
               'The native weather model: stepped on the game hour, kept in the co-save, logged in '
               .. 'every turn as ctx.world.air. Off = it stops stepping and reads unknown.') then
        -- STATES, NOT ACTIONS: these were buttons labelled with what a click would do ("Sky drive off"),
        -- which read as the state. Each box shows what the game reports, asked once and after every change.
        if _wx.read == nil and not _wx.asked then
            _wx.asked = true
            _pending[#_pending + 1] = function() _wx.read = _NCN and _NCN.ReadWeather and _NCN.ReadWeather() end
        end
        local r = _wx.read or {}
        local modelOn = r.why ~= 'switched off'
        local skyOn   = not (r.sky and r.sky.on == false)
        local wantModel = ImGui.Checkbox('Weather model on##ncnwxmodel', modelOn)
        if wantModel ~= modelOn then
            _pending[#_pending + 1] = function()
                local got = _NCN and _NCN.WriteWeatherOn and _NCN.WriteWeatherOn(wantModel)
                print('[NCN][weather] model ' .. (wantModel and 'on' or 'off') .. (got and '' or ' -- native missing'))
                _wx.read = _NCN and _NCN.ReadWeather and _NCN.ReadWeather()
            end
        end
        ImGui.SameLine()
        local wantSky = ImGui.Checkbox('Sky follows our weather##ncnwxsky', skyOn)
        if wantSky ~= skyOn then
            _pending[#_pending + 1] = function()
                local got = _NCN and _NCN.WriteWeatherSkyOn and _NCN.WriteWeatherSkyOn(wantSky)
                print('[NCN][weather] sky drive ' .. (wantSky and 'on' or 'off') .. (got and '' or ' -- native missing'))
                _wx.read = _NCN and _NCN.ReadWeather and _NCN.ReadWeather()
            end
        end
        help('Weather model: our weather is stepped every game hour. Off = it stops and reads unknown.\n'
             .. 'Sky follows: the game\'s sky is set to our weather. Off = the game\'s own weather cycle\n'
             .. 'comes back; our model keeps running. Both are on at every game start.')
        if ImGui.Button('Read##ncnwxr', S(90), 0) then
            _pending[#_pending + 1] = function() _wx.read = _NCN and _NCN.ReadWeather and _NCN.ReadWeather() end
        end
        ImGui.SameLine()
        if ImGui.Button('Reseed##ncnwxs', S(90), 0) then
            _pending[#_pending + 1] = function()
                local got = _NCN and _NCN.ReseedWeather and _NCN.ReseedWeather(-1)
                print('[NCN][weather] reseed ' .. tostring(got))
                _wx.read = _NCN and _NCN.ReadWeather and _NCN.ReadWeather()
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Forecast 7d##ncnwxf', S(110), 0) then
            _pending[#_pending + 1] = function()
                local f = _NCN and _NCN.ReadWeatherForecast and _NCN.ReadWeatherForecast(168)
                if not f or f.known ~= true then
                    print('[NCN][weather] forecast: ' .. tostring(f and f.why or 'native missing'))
                    return
                end
                for _, d in ipairs(f.days or {}) do
                    print(string.format('[NCN][weather] %s  %-10s %.0f..%.0f C', tostring(d.date or d.day),
                        tostring(d.main), tonumber(d.tempMin) or 0, tonumber(d.tempMax) or 0))
                end
                for _, s in ipairs(f.severe or {}) do
                    print(string.format('[NCN][weather] severe %s in %sh for %sh', tostring(s.kind),
                        tostring(s.inHours), tostring(s.hours)))
                end
                for _, s in ipairs(f.events or {}) do
                    print(string.format('[NCN][weather] event %s in %sh for %sh', tostring(s.kind),
                        tostring(s.inHours), tostring(s.hours)))
                end
            end
        end
        -- ON ITS OWN ROW, between separators: it sat beside the sky switch and a mis-click switched the
        -- drive off two seconds into a run (2026-10-03, 15:28:56), failing the test it was running.
        ImGui.Separator()
        -- Every in-game weather check at once; results are [NCN][wxtest] lines in the log. Skips 9 game hours.
        if ImGui.Button('Run weather self-test##ncnwxst', S(260), 0) then
            _pending[#_pending + 1] = function()
                local ok, why = require('world/WeatherSelfTest').Run()
                if not ok then print('[NCN][wxtest] not started: ' .. tostring(why)) end
            end
        end
        ImGui.Separator()
        -- Weather screens (weather-window.md): placed where V stands, facing V; saved for every session.
        if ImGui.Button('Place screen here##ncnwxp', S(150), 0) then
            _pending[#_pending + 1] = function()
                local i, why = require('world/WeatherScreens').PlaceHere()
                print('[NCN][wxscreen] place: ' .. (i and ('screen ' .. i) or tostring(why)))
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Turn nearest##ncnwxt', S(120), 0) then
            _pending[#_pending + 1] = function()
                local i, why = require('world/WeatherScreens').FlipNearest()
                print('[NCN][wxscreen] turn: ' .. (i and ('screen ' .. i) or tostring(why)))
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Remove nearest##ncnwxd', S(130), 0) then
            _pending[#_pending + 1] = function()
                local i, why = require('world/WeatherScreens').RemoveNearest()
                print('[NCN][wxscreen] remove: ' .. (i and ('screen ' .. i) or tostring(why)))
            end
        end
        local w = _wx.read
        if w == nil then
            ImGui.Text('not read (or the native is missing)')
        elseif w.known ~= true then
            ImGui.Text('unknown: ' .. tostring(w.why) .. '   engine: ' .. tostring(w.engine))
        else
            local a, o = w.air or {}, w.outlook or {}
            ImGui.Text(string.format('%s %.1f C  %s seed %s hour %s   engine: %s', tostring(w.kind),
                tonumber(a.tempC) or 0, tostring(w.version), tostring(w.seed), tostring(w.hour), tostring(w.engine)))
            ImGui.Text(string.format('event %s (day %s, %sh left)   watch %s',
                o.event ~= '' and tostring(o.event) or '-', tostring(o.eventDay), tostring(o.eventHoursLeft),
                o.watch ~= '' and tostring(o.watch) or '-'))
        end
    end

    -- docs/design/crowd-density.md §2: off at boot. The test wants are source 'panel', 10 game minutes.
    if section('Crowd',
               'The crowd owner: every source\'s want for people and cars, combined and applied. '
               .. 'Off = the game\'s own crowd, whatever is asked.') then
        if _crowd.read == nil and not _crowd.asked then
            _crowd.asked = true
            _pending[#_pending + 1] = function() _crowd.read = _NCN and _NCN.ReadCrowd and _NCN.ReadCrowd() end
        end
        local r = _crowd.read or {}
        local on = r.on == true
        local want = ImGui.Checkbox('Crowd owner on##ncncrowdon', on)
        if want ~= on then
            _pending[#_pending + 1] = function()
                local got = _NCN and _NCN.WriteCrowdOn and _NCN.WriteCrowdOn(want)
                print('[NCN][crowd] switch ' .. (want and 'on' or 'off') .. (got and '' or ' -- native missing'))
                _crowd.read = _NCN and _NCN.ReadCrowd and _NCN.ReadCrowd()
            end
        end
        local function ask(label, people, carsOff, clearM, placed, quiet)
            if ImGui.Button(label, S(110), 0) then
                _pending[#_pending + 1] = function()
                    local got = _NCN and _NCN.WriteCrowdWant
                        and _NCN.WriteCrowdWant('panel', people, carsOff, clearM, placed, quiet, 600, 'debug panel')
                    print('[NCN][crowd] want: ' .. (got == '' and 'taken' or tostring(got or 'native missing')))
                    _crowd.read = _NCN and _NCN.ReadCrowd and _NCN.ReadCrowd()
                end
            end
        end
        ask('Empty##ncncrowd0', 0.0, true, 60, true, 1.0)
        ImGui.SameLine()
        ask('Half##ncncrowdh', 0.5, false, 0, false, 0.5)
        ImGui.SameLine()
        ask('Busy x2##ncncrowd2', 2.0, false, 0, false, 0)
        ImGui.SameLine()
        if ImGui.Button('Drop##ncncrowdd', S(80), 0) then
            _pending[#_pending + 1] = function()
                local had = _NCN and _NCN.DropCrowdWant and _NCN.DropCrowdWant('panel')
                print('[NCN][crowd] drop: ' .. tostring(had))
                _crowd.read = _NCN and _NCN.ReadCrowd and _NCN.ReadCrowd()
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Read##ncncrowdr', S(80), 0) then
            _pending[#_pending + 1] = function() _crowd.read = _NCN and _NCN.ReadCrowd and _NCN.ReadCrowd() end
        end
        if _crowd.read == nil then
            ImGui.Text('not read (or the native is missing)')
        else
            local t, a = r.target or {}, r.applied or {}
            ImGui.Text(string.format('target people x%.2f%s   applied %s%s', tonumber(t.people) or 1,
                t.carsOff and ', no cars' or '', a.people ~= nil and string.format('x%.2f', a.people) or 'game\'s own',
                a.carsHeld and ', cars stopped' or ''))
            for _, w in ipairs(r.wants or {}) do
                ImGui.Text(string.format('  %s: x%.2f%s, %.0f s left -- %s', tostring(w.source),
                    tonumber(w.people) or 1, w.carsOff and ', no cars' or '', tonumber(w.leftS) or -1, tostring(w.why)))
            end
            local c = r.clear
            if c then
                ImGui.Text(string.format('clear %.0f m: %d crowd, %d ours, %d/%d seen, %d gone (%d this world)%s',
                    tonumber(t.clearM) or 0, c.crowd or 0, c.ours or 0, c.seen or 0, c.rayed or 0, c.gone or 0,
                    c.goneTotal or 0, c.why and (' -- ' .. tostring(c.why)) or ''))
            end
            if r.error then ImGui.Text('error: ' .. tostring(r.error)) end
        end
    end

    -- docs/design/game-thread-tasks.md §8 step 3. Every line printed here lands in nightcitynet-lua.log.
    if section('Game-thread tasks (AddTask)',
               'Work any thread posts, run on the game thread. Time the scan through it; soak it '
               .. 'across a save load and no task may run in the wrong world.') then
        if ImGui.Button('Time scan##ncntaskscan', S(110), 0) then
            _pending[#_pending + 1] = function()
                if not _NCN then return end
                local said, why = _NCN.TaskProbeScan()
                print('[NCN][tasks] probe scan: ' .. tostring(said or why))
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Refresh##ncntaskread', S(90), 0) then
            _pending[#_pending + 1] = function()
                if not _NCN then return end
                local st, whyS = _NCN.TaskStatus()
                local pr, whyP = _NCN.TaskProbeResult()
                _taskStatus, _taskProbe = st, pr
                if st then
                    local soak = st.soak or {}
                    print(('[NCN][tasks] tick=%s drains=%s ran=%s dropped=%s expired=%s threw=%s carried=%s '
                           .. 'waiting=%s last=%q soak on=%s posted=%s ran=%s wrongWorld=%s')
                        :format(tostring(st.tick), tostring(st.drains), tostring(st.ran), tostring(st.dropped),
                                tostring(st.expired), tostring(st.threw), tostring(st.carried),
                                tostring(st.waiting), tostring(st.lastFailed), tostring(soak.on),
                                tostring(soak.posted), tostring(soak.ran), tostring(soak.wrongWorld)))
                else
                    print('[NCN][tasks] status: ' .. tostring(whyS))
                end
                if pr then
                    print(('[NCN][tasks] scan outcome=%s bodies=%s returned=%s taskUs=%s scanUs=%s factsUs=%s '
                           .. 'raysUs=%s roundTripMs=%s why=%q')
                        :format(tostring(pr.outcome), tostring(pr.bodies), tostring(pr.returned),
                                tostring(pr.taskUs), tostring(pr.scanUs), tostring(pr.factsUs),
                                tostring(pr.raysUs), tostring(pr.roundTripMs), tostring(pr.why)))
                elseif whyP then
                    print('[NCN][tasks] probe result: ' .. tostring(whyP))
                end
            end
        end
        local want = ImGui.Checkbox('Soak (a task every 100 ms)##ncntasksoak', _taskSoakOn == true)
        if want ~= _taskSoakOn then
            _taskSoakOn = want
            _pending[#_pending + 1] = function()
                if not _NCN then _taskSoakOn = false; return end
                local running, why = _NCN.TaskProbeSoak(want)
                _taskSoakOn = running == true
                print('[NCN][tasks] soak ' .. (_taskSoakOn and 'ON' or 'off') .. (why and (': ' .. why) or ''))
            end
        end
        if _taskStatus then
            local soak = _taskStatus.soak or {}
            ImGui.Text(('tick %s  ran %s  dropped %s  expired %s  threw %s  waiting %s')
                :format(tostring(_taskStatus.tick), tostring(_taskStatus.ran), tostring(_taskStatus.dropped),
                        tostring(_taskStatus.expired), tostring(_taskStatus.threw), tostring(_taskStatus.waiting)))
            ImGui.Text(('soak posted %s  ran %s  wrong world %s')
                :format(tostring(soak.posted), tostring(soak.ran), tostring(soak.wrongWorld)))
        end
        if _taskProbe then
            ImGui.Text(('scan %s: %s bodies, task %s us, round trip %s ms')
                :format(tostring(_taskProbe.outcome), tostring(_taskProbe.bodies),
                        tostring(_taskProbe.taskUs), tostring(_taskProbe.roundTripMs)))
        end
        help('wrong world must stay 0. Across a load, dropped/expired rise and nothing runs late.')
    end

    if section('RTTI dump', 'Does type X really have method Y on this build? Ask the game, do not guess.') then
        ImGui.SetNextItemWidth(S(300))
        local dt = ImGui.InputText('##ncn_dumptype', _dumpType or '', 128)
        if type(dt) == 'string' then _dumpType = dt end
        ImGui.SameLine()
        if ImGui.Button('Dump RTTI', 0, 0) then
            local typeName = _dumpType or ''
            _pending[#_pending + 1] = function()
                if not (_NCN and _NCN.DumpType) then return end
                local s = _NCN.DumpType(typeName)
                print('[NCN] --- RTTI dump: ' .. tostring(typeName) .. ' ---')
                if s == nil or s == '' then
                    print('[NCN] (empty — DLL not loaded or type not found)')
                else
                    for ln in tostring(s):gmatch('[^\n]+') do print('[NCN] ' .. ln) end
                end
                print('[NCN] --- end RTTI dump ---')
            end
        end
        help('e.g. gameMappinSystem, questQuestsSystem, gameEntityStubComponentPS')
    end

    -- =========================================================================================
    -- LAYOUT — the native input box, which is a game overlay and not part of this panel.
    -- =========================================================================================
    if section('Input box layout', 'Move/resize the native text box. Applied on next open — press TalkType to see it.') then
        -- The DLL holds the place: read on the game thread every few seconds, written there too, never from the draw.
        -- An ask that never came back (a load cleared the queue) is asked again rather than awaited.
        if _boxAsked and os.clock() - _boxAt >= 10.0 then _boxAsked = false end
        if not _boxAsked and os.clock() - _boxAt >= 2.0 then
            _boxAsked, _boxAt = true, os.clock()
            local gen = _boxGen
            _pending[#_pending + 1] = function()
                local b, why = _NCN.ReadInputBox()
                -- A write since this read was queued is newer than what it answers: keep the slider's value.
                if b and gen == _boxGen then _box, _boxWhy = b, nil elseif not b then _boxWhy = tostring(why) end
                _boxAt, _boxAsked = os.clock(), false
            end
        end
        if _box then
            local px, py = math.floor(tonumber(_box.x) or 0), math.floor(tonumber(_box.y) or 0)
            -- X/Y are a px OFFSET from screen centre (+y = down); 0,0 = dead centre. The DLL clamps to 960/540.
            local nx = ImGui.DragInt('X offset##ncnx', px, 5, -960, 960)
            local posDone = ImGui.IsItemDeactivatedAfterEdit() == true
            local ny = ImGui.DragInt('Y offset##ncny', py, 5, -540, 540)
            posDone = posDone or ImGui.IsItemDeactivatedAfterEdit() == true
            if nx ~= px or ny ~= py then
                _box.x, _box.y, _boxGen = nx, ny, _boxGen + 1
                -- No re-read here: one queued behind a drag would land a stale place and jump the slider back.
                _pending[#_pending + 1] = function() _NCN.WriteInputBoxPos(nx, ny) end
            end
            -- Saved on release, not per frame: a config apply re-reads ui.input_x/y, so an unsaved place reverts.
            if posDone then
                local sx, sy = _box.x, _box.y
                _pending[#_pending + 1] = function() _cfg.writeInputPos(sx, sy) end
            end
            local pw, ph = math.floor(tonumber(_box.w) or 770), math.floor(tonumber(_box.h) or 88)
            local nw = ImGui.DragInt('Width##ncnw', pw, 5, 300, 3200)
            local sizeDone = ImGui.IsItemDeactivatedAfterEdit() == true
            local nh = ImGui.DragInt('Height##ncnh', ph, 2, 72, 400)
            sizeDone = sizeDone or ImGui.IsItemDeactivatedAfterEdit() == true
            if nw ~= pw or nh ~= ph then
                _box.w, _box.h, _boxGen = nw, nh, _boxGen + 1
                _pending[#_pending + 1] = function() _NCN.WriteInputBoxSize(nw, nh) end
            end
            if sizeDone then
                local sw, sh = _box.w, _box.h
                _pending[#_pending + 1] = function() _cfg.writeInputSize(sw, sh) end
            end
            local pz = _box.pause == true
            local npz = ImGui.Checkbox('Pause the game while it is open##ncnpause', pz)
            if npz ~= pz then
                _box.pause, _boxGen = npz, _boxGen + 1
                _pending[#_pending + 1] = function()
                    _NCN.WriteInputBoxPause(npz)
                    _cfg.writeInputPause(npz)   -- setOrWarn: a refused write must not go unprinted
                end
            end
        else
            ImGui.Text(_boxWhy and ('the chat box will not read -- ' .. _boxWhy) or 'reading the chat box...')
        end
    end

    -- =========================================================================================
    -- LAYOUT — the money-request card (an NPC asking V for eddies). Side-anchored HUD widget.
    -- =========================================================================================
    if section('Money card layout', 'Move the yes/no money card. Applied on next open — use "NPC asks V (prompt)" above.') then
        -- The DLL holds the place: read and written on the game thread, never from the draw (as the chat box).
        if _cardAsked and os.clock() - _cardAt >= 10.0 then _cardAsked = false end
        if not _cardAsked and os.clock() - _cardAt >= 2.0 then
            _cardAsked, _cardAt = true, os.clock()
            local gen = _cardGen
            _pending[#_pending + 1] = function()
                local c, why = _NCN.ReadPrompt()
                if c and gen == _cardGen then _card, _cardWhy = c, nil elseif not c then _cardWhy = tostring(why) end
                _cardAt, _cardAsked = os.clock(), false
            end
        end
        if _card then
            local px, py = math.floor(tonumber(_card.x) or 80), math.floor(tonumber(_card.y) or 0)
            -- X = px gap from the RIGHT screen edge; Y = px vertical offset from centre (+down).
            local nx = ImGui.DragInt('Right gap##ncnmpx', px, 5, 0, 1600)
            local ny = ImGui.DragInt('Y offset##ncnmpy', py, 5, -900, 900)
            if nx ~= px or ny ~= py then
                _card.x, _card.y, _cardGen = nx, ny, _cardGen + 1
                _pending[#_pending + 1] = function() _NCN.WritePromptPos(nx, ny) end
            end
        else
            ImGui.Text(_cardWhy and ('the card will not read -- ' .. _cardWhy) or 'reading the card...')
        end
    end

    -- =========================================================================================
    -- THE HUD PROGRESS BAR -- the game's own, driven by the DLL (NCN.RunBar, phone/HudBar).
    --
    -- The third game overlay tuned from this panel, and the one with the most to see: the offline
    -- harness proves the write ORDER and the 0.96 threshold, but it cannot tell us whether the
    -- blackboard route renders at all, whether the skin's enum Variant lands, or what a
    -- given duration FEELS like. All three want a button, not a restart each.
    -- =========================================================================================
    if _ProgressBar and _ProgressBar.Run then
        if section('HUD transfer bar', 'Fire the game\'s own progress bar. Money skin = the eddie icon.') then
            ImGui.SetNextItemWidth(S(260))
            local h = ImGui.InputText('Header##ncnbarh', _barHeader or '', 64)
            if type(h) == 'string' then _barHeader = h end
            help('Blank + Money uses LocKey#47982, the header the game types by itself.')

            -- ONE NUMBER, NOT TWO. This slider sets the length a REAL money transfer runs for, not
            -- just the demo below it -- otherwise you tune the feel here and the game keeps the boot
            -- value. Pure Lua on both sides, so it is safe from Draw.
            local slid = ImGui.SliderFloat('Seconds##ncnbars', _barSecs or 2.5, 0.5, 15.0)
            if type(slid) == 'number' and slid ~= _barSecs then
                -- Takes back what is IN FORCE, so a value Actions refuses shows the one really used.
                _barSecs = _setTransferSecs and _setTransferSecs(slid) or slid
            end
            _barMoney = ImGui.Checkbox('Money skin##ncnbarm', _barMoney ~= false)

            if ImGui.Button('Run bar', S(110), 0) then
                local header, secs = _barHeader or '', _barSecs or 2.5
                local money = _barMoney ~= false
                _pending[#_pending + 1] = function()
                    _barOutcome = 'running...'
                    local id, why = _ProgressBar.Run({
                        header = header, duration = secs,
                        kind   = money and 'money' or 'neutral',
                        onDone = function(o) _barOutcome = o end,
                    })
                    _barId = id
                    if not id then
                        _barOutcome = 'refused'
                        _barWhy = tostring(why)
                        print('[NCN][bar] refused: ' .. tostring(why))
                    else
                        _barWhy = nil
                    end
                end
            end
            ImGui.SameLine()
            -- The half a screenshot cannot show: a cancel must play the FAILED outro, not coast into
            -- the green one. Press it late in a long bar and watch which text lands.
            if ImGui.Button('Cancel', S(110), 0) then
                -- ONLY THE PANEL'S OWN BAR. Cancel(nil) ends whatever of OURS is running, so a bare
                -- press while an NPC's approved transfer is mid-flight would settle it as cancelled:
                -- V never charged, and the NPC left remembering a transfer that did not go through.
                local id = _barId
                if id == nil then
                    print('[NCN][bar] this panel has no bar running -- not cancelling anybody else\'s')
                else
                    _pending[#_pending + 1] = function()
                        if not _ProgressBar.Cancel(id) then print('[NCN][bar] that bar had already ended') end
                    end
                end
            end

            -- NO GAME CALL HERE. Draw runs on the RENDER thread (debug/Bridge.lua's header: _live is
            -- the only data a panel may read, _pending the only way it may act), and IsBusy reaches
            -- the blackboard system. Current() is a plain Lua upvalue read, so it is safe.
            ImGui.Text(('run: %s   last: %s'):format(
                tostring(_ProgressBar.Current() or '-'),
                tostring(_barOutcome or '-') .. (_barWhy and (' (' .. _barWhy .. ')') or '')))
        end
    end

    -- THE GAME'S SAVES, from the DLL (docs/design/save-control.md). Every answer is printed; the main
    -- menu state needs no button -- the DLL logs each change as `[save] menu state a -> b`.
    if section('Saves', 'Menu state, the save list, and save / load / delete by the save\'s folder name.') then
        local function run(label, fn)
            _pending[#_pending + 1] = function()
                local r, why = fn()
                print('[NCN][save] ' .. label .. ': ' .. (r == nil and ('FAILED -- ' .. tostring(why))
                      or (type(r) == 'table' and require('lib/json').encode(r) or tostring(r))))
            end
        end
        if ImGui.Button('Menu state##ncnsvst', S(110), 0) then run('menu state', _NCN.ReadMenuState) end
        ImGui.SameLine()
        if ImGui.Button('Count##ncnsvcn', S(70), 0) then run('count', _NCN.ReadSaveCount) end
        ImGui.SameLine()
        if ImGui.Button('Can save?##ncnsvcs', S(90), 0) then run('can save', _NCN.ReadCanSave) end
        if ImGui.Button('List (newest 5)##ncnsvls', S(130), 0) then
            run('list', function()
                local t, why = _NCN.ReadSaves()
                if not t then return nil, why end
                local top = {}
                for i = 1, math.min(5, #(t.rows or {})) do top[i] = t.rows[i].name .. ' L' .. tostring(t.rows[i].level) end
                return ('%d saves, skipped %d: %s'):format(#(t.rows or {}), #(t.skipped or {}), table.concat(top, ', '))
            end)
        end
        ImGui.SameLine()
        if ImGui.Button('Quick save##ncnsvqs', S(100), 0) then run('quick save', function() return _NCN.WriteSave('quick', '') end) end
        ImGui.SameLine()
        if ImGui.Button('Manual save##ncnsvms', S(100), 0) then run('manual save', function() return _NCN.WriteSave('manual', '') end) end
        local name, changed = ImGui.InputText('save name##ncnsvnm', _saveName, 64)
        if changed and type(name) == 'string' then _saveName = name end
        if ImGui.Button('Load it##ncnsvld', S(90), 0) then
            local n = _saveName
            run('load ' .. n, function() return _NCN.WriteSaveLoad(n) end)
        end
        ImGui.SameLine()
        if ImGui.Button('DELETE it##ncnsvdl', S(90), 0) then
            local n = _saveName
            run('delete ' .. n, function() return _NCN.WriteSaveDelete(n) end)
        end
        help('Load and delete ask the engine for a fresh list first and act on the index the name has then. '
             .. 'DELETE removes the game save for real.')
    end

end


function Internals.Init(d)
    _NCN = d.NCN
    _ProgressBar = d.ProgressBar
    _setTransferSecs = d.setTransferBarSeconds   -- absent = the slider drives only the demo bar
end

return Internals
