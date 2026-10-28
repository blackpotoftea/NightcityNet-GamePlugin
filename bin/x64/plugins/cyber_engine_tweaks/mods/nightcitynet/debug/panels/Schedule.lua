--[[
panels/Schedule.lua -- who is due to leave, and making one leave NOW.

WHY ITS OWN TAB. The commute wake fires on the GAME clock: a departure is scheduled minutes or hours
of world time away, and the only other way to see it work is to stand still until an in-game hour
ticks over. That is not a test loop. Everything here answers one of two questions -- "what does the
wake think right now" and "what happens if I make it happen" -- and both have to be askable in the
second after a change, not after a wait.

READ FIRST, THEN FORCE. The top half is a readout with no side effects: the rows Commuters returns,
the deadline the wake is holding, and who is on the road. Most of the bugs this feature has produced
were invisible rather than wrong -- a filter that returned nobody, a trip that never ended, a
traveller following V around the city while reporting `moving` -- and all of them are obvious in a
list and undetectable in play.

BUTTON-SPAWNED, NEVER ON LOAD. Nothing in this file runs unless it is clicked; a panel that starts
sending people on a timer would be scaffolding shipped as a feature.

EVERY GAME CALL GOES THROUGH `_pending`. Panels draw on the RENDER thread and touching the engine
there crashes uncatchably -- Bridge.pending is drained on the update thread. Same rule as every
other panel here.
]]

local Schedule = {}

local Ui = require('debug/Ui')
local section = Ui.section
local help = Ui.help
local Bridge = require('debug/Bridge')
local _pending = Bridge.pending

local Commute = require('npc/Commute')
local Travel  = require('npc/Travel')

local _NCN, _gameTime
local _rows, _note = nil, ''

function Schedule.Init(deps)
    deps = deps or {}
    _NCN      = deps.NCN
    _gameTime = deps.gameTime
end

-- NEVER CALLED FROM Draw. NCN.GameSeconds is a native call into the time system,
-- and Draw runs on the RENDER thread where an engine call is the uncatchable-CTD class this whole
-- panel system exists to route around -- pcall does not catch a native AV. The last read is cached
-- by whatever ran on the update thread, and the readout shows that.
local _lastNow = 0.0

local function now()
    if type(_gameTime) ~= 'function' then return _lastNow end
    local ok, t = pcall(_gameTime)
    _lastNow = (ok and tonumber(t)) or _lastNow
    return _lastNow
end

-- HH:MM of a game-seconds absolute, because "43100" is not a time anybody can check against the sky.
local function clockOf(s)
    s = tonumber(s) or 0
    local d = s % 86400.0
    return ('%02d:%02d'):format(math.floor(d / 3600), math.floor((d % 3600) / 60))
end

-- READ-ONLY. Asks the same native the wake asks, with the same clock, so what is listed is exactly
-- what Decide will be handed on its next tick -- not a re-derivation that could differ.
local function refresh()
    local t = now()
    local rows = Commute.Rows(t, _NCN, _NCN and _NCN.NpcHasCar)
    _rows = rows
    _note = ('%d commuter row(s) at %s'):format(#rows, clockOf(t))
    print(('[NCN][sched] %s'):format(_note))
    for _, r in ipairs(rows) do
        local nx = r.next or {}
        print(('[NCN][sched]   %-24s %s -> %02d:00 (%s) %s'):format(
              r.key, r.travelling and 'TRAVELLING' or 'here',
              tonumber(nx.hour) or -1, clockOf(t + (tonumber(nx.inSeconds) or 0)),
              r.drive and 'drives' or 'walks'))

        -- The wake's own reason, not a second copy of it. `here` in the line above is a fixed word
        -- for "not travelling", not a report that we know where they are.
        print(('[NCN][sched]     %s'):format(Commute.WhyNoDeparture(t, r)))
    end
end

-- SEND THE FOLLOWER ON A REAL COMMUTE, which is the one thing the schedule half cannot arrange on
-- demand: a commuter row needs a two-place day, and if nobody has one there is nothing to press.
-- This aims the SAME executor at a fixed point, so "does the journey work" stops being answered by
-- "nobody was scheduled".
--
-- THE BODY IS RELEASED FIRST, and that is the whole reason this is more than one call. Travel.To
-- REFUSES an embodied NPC on purpose -- a virtual journey for somebody who has a body is a split
-- brain: the dot walks to the diner while the person stands in front of you, and nothing reports a
-- problem. Its own header names the two ways out, and for a body WE own the honest one is to release
-- it. NCN.UnsummonCopy is that release, it is reversible (Summon brings them back), and it is exactly
-- the case the refusal calls "a body we could release".
--
-- Only for `how == 'copy'`. A borrowed or crowd body belongs to the community and is not ours to
-- remove; those keep the refusal, which is the correct answer rather than a missing feature.
local function sendFollowerAway()
    local okP, Party = pcall(require, 'npc/Party')
    if not okP then print('[NCN][sched] no roster'); return end

    local rows = Party.List and Party.List() or {}
    if #rows == 0 then print('[NCN][sched] nobody is following -- nothing to send'); return end

    local m   = rows[1]
    local key = m.npcId
    local who = m.name or key

    local player
    pcall(function() player = Game.GetPlayer() end)
    if not IsDefined(player) then print('[NCN][sched] no player'); return end
    local okV, vpos = pcall(player.GetWorldPosition, player)
    if not okV or not vpos then print('[NCN][sched] no player position'); return end
    local dest = { x = vpos.x, y = vpos.y + 400.0, z = vpos.z }

    if m.how == 'copy' then
        if not _NCN then print('[NCN][sched] no natives wired -- the copy stays'); return end
        print(('[NCN][sched] %s: releasing our copy first -- a virtual trip with a body standing '
               .. 'there is a split brain. Summon brings them back.'):format(who))
        _NCN.UnsummonCopy(key)
    else
        print(('[NCN][sched] %s is held as %s -- that body is not ours to remove, so Travel.To will '
               .. 'refuse it as embodied. That refusal is the right answer, not a bug.')
              :format(who, tostring(m.how)))
    end

    -- AFTER the despawn has had a frame. The unsummon hides the delete behind a glitch and runs it
    -- 0.3s out, so sending in the same tick still sees the body and refuses.
    require('lib/Cron').After(0.8, function()
        local ok, why = Travel.To(key, dest, { why = 'debug: send the follower away' })
        if not ok then
            print(('[NCN][sched] %s did not set off: %s'):format(who, tostring(why)))
            return
        end
        print(('[NCN][sched] %s is on the road. They stay VIRTUAL the whole way -- watch for '
               .. '"arrived at their destination".'):format(who))
    end)
end

function Schedule.Draw()
    if section('Commute -- who is due to leave',
               'The rows the wake will be handed, the deadline it is holding, and who is moving.',
               true) then

        if ImGui.Button('Refresh rows', 0, 0) then
            _pending[#_pending + 1] = refresh
        end
        ImGui.SameLine()
        -- FORCE ONE WAKE. Not "send everybody": Tick runs the real decision, so this shows what the
        -- feature would do at this moment rather than what a shortcut would do.
        if ImGui.Button('Run the wake now', 0, 0) then
            _pending[#_pending + 1] = function()
                Commute.ClearDue()      -- the deadline is one of two things that make it a no-op
                -- ...AND THE LOOK-GATE IS THE OTHER. Tick only reads the clock once a real second,
                -- and this queue is drained EARLIER in the same onUpdate than Tick's own step -- so
                -- `Tick()` with no dt could never fire, and the refresh below printed the pre-wake
                -- world while the real wake happened up to a second later. A whole second of dt
                -- forces the look here, where the result can be shown.
                Commute.Tick(1e6)
                refresh()
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Clear deadline', 0, 0) then
            _pending[#_pending + 1] = function() Commute.ClearDue() end
        end
        -- A NEW ROW: four buttons on one SameLine run clip off the window edge, where they are
        -- invisible AND unclickable AND silent (Where.lua paid for that once already).
        if ImGui.Button('Send the follower away (test the journey)', 0, 0) then
            _pending[#_pending + 1] = sendFollowerAway
        end
        help('Releases our copy of them, then sends them on a real journey to a fixed point 400m '
             .. 'north. Tests the EXECUTOR without needing anybody to be scheduled. Summon on the '
             .. 'party row brings them back.')

        -- `_lastNow`, NOT now(): reading the clock here would be an engine call on the render thread.
        -- Whatever last ran on the update thread -- Refresh, a send, a stop -- left the current time
        -- behind, so this is at worst one interaction stale and it is never a game call.
        local due = Commute.DueAt()
        ImGui.Text(('wake: %s      as of: %s'):format(
                   due and clockOf(due) or 'nothing pending', clockOf(_lastNow)))
        help('The wake is a GAME-time deadline. It does not count real seconds, so it survives a '
             .. 'sleep or a wait -- the clock simply lands past it.')

        if _note ~= '' then ImGui.Text(_note) end

        for _, r in ipairs(_rows or {}) do
            local nx = r.next or {}
            ImGui.Text(('%-22s %s  -> %02d:00  %s'):format(
                       r.key, r.travelling and '[on the road]' or '[here]',
                       tonumber(nx.hour) or -1, r.drive and 'drives' or 'walks'))
            ImGui.SameLine()
            -- ONE NAMED PERSON, NOW. The wake would wait for their lead time; this skips only the
            -- WAITING, not the decision -- it still goes through Travel.To, so every refusal the
            -- real path can give (already travelling, has a body, no route) shows up here too.
            if ImGui.Button('Send now##' .. r.key, 0, 0) then
                local key, to, drive = r.key, nx, r.drive
                _pending[#_pending + 1] = function()
                    local ok, why = Travel.To(key, to, { drive = drive, why = 'debug button' })
                    print(('[NCN][sched] send %s: %s'):format(key, ok and 'away' or tostring(why)))
                    refresh()
                end
            end
            ImGui.SameLine()
            if ImGui.Button('Stop##' .. r.key, 0, 0) then
                local key = r.key
                _pending[#_pending + 1] = function()
                    local ok, why = Travel.Cancel(key, 'debug button')
                    print(('[NCN][sched] stop %s: %s'):format(key, ok and 'stopped' or tostring(why)))
                    refresh()
                end
            end
        end

        -- WHO IS ACTUALLY MOVING, asked of the store rather than remembered here. A Lua-side list
        -- would be wrong after a load: journeys co-save and nothing in Lua remembers them.
        if ImGui.Button('Who is travelling?', 0, 0) then
            _pending[#_pending + 1] = function()
                local moving = (_NCN and _NCN.LocatorTravellers) and _NCN.LocatorTravellers() or {}
                print(('[NCN][sched] %d travelling'):format(#moving))
                for _, k in ipairs(moving) do
                    local j = _NCN.LocatorJourney and _NCN.LocatorJourney(k) or nil
                    print(('[NCN][sched]   %-24s eta %s  goal %s'):format(
                          k, j and clockOf(j.eta) or '?', (j and j.goalId) or '?'))
                end
            end
        end
        help('A journey with goal "place" is a commute and is never re-aimed. "player" is a summon '
             .. 'and follows V. Nothing else distinguishes them.')
    end
end

return Schedule
