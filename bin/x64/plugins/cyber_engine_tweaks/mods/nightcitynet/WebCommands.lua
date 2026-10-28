--[[
WebCommands.lua -- what the panel asked for, done on the thread allowed to do it.

The browser POSTs to /api/action; the HTTP pool may not touch a game object, so it leaves the
command in a slot in the DLL. This takes it once a frame and calls npc/RosterVerbs -- the SAME five
the ImGui panel calls, which is the whole reason they were extracted.

A SLOT, NOT A QUEUE: nobody clicks faster than a frame, and a click made while nothing was draining
(a loading screen) is one we would rather forget than replay into a world that has since changed.
An occupied slot refuses at the route, so the panel is told rather than left guessing.

THE OUTCOME GOES BACK OVER SSE, not over the POST, which answered `queued` and returned long before
this ran. NCN.PanelEvent reaches the browser only, never the game-facing EventQueue, so this needs
no turn event type and no EventRoute entry.

THE VERB NAMES ARE PUBLISHED FROM HERE at init. Only Lua implements them, so only Lua can say what
they are; the panel reads them back from /api/actions instead of hardcoding five strings.
]]

local WebCommands = {}

local Log = require('Log')
-- Hoisted: a require per frame measured 0.359 ms/frame.
local NCN = require('NCNNatives')
local RosterVerbs = require('npc/RosterVerbs')
local Perf = require('debug/Perf')

-- Said once per session, not per frame: a missing native is a stale DLL, and this runs at 60Hz.
local _toldMissing = false

-- Actions.Apply, injected in init.lua exactly as the ImGui panel gets it -- requiring it here would
-- close a cycle through the action executors. Only GoToLookAt needs it.
local _apply = nil
function WebCommands.SetApply(fn) _apply = (type(fn) == 'function') and fn or nil end

-- The second argument each verb wants. Explicit, because they do not agree: Dismiss takes the
-- roster's `how`, GoToLookAt takes the action applier, the rest take nothing.
local function secondArg(verb, cmd)
    if verb == 'dismiss' then return cmd.how end
    if verb == 'gotolookat' then return _apply end
    return nil
end

--- Tell the panel what happened. Never fatal: a failed report must not lose the work that was done.
local function report(id, verb, npcId, ok, said)
    if type(NCN.PanelEvent) ~= 'function' then return end
    pcall(NCN.PanelEvent, {
        type  = 'action',
        id    = id,
        verb  = verb,
        npcId = npcId,
        ok    = ok and true or false,
        said  = tostring(said or ''),
    })
end

--- Publish the verb names to the DLL so /api/actions can serve them.
---@return boolean ok
function WebCommands.PublishVerbs()
    local names = {}
    for name in pairs(RosterVerbs.BY_NAME) do names[#names + 1] = name end
    table.sort(names)   -- a stable list, so the panel's buttons do not reorder between launches
    return NCN.SetActionVerbs(names)
end

-- RETRIED FROM THE TICK, NEVER PUBLISHED AT LOAD. NCNNatives resolves the Game proxy in NCN.Init,
-- and RTTI may register a moment after that again -- so a publish at file scope returns false and
-- the panel draws no buttons for the whole session, which is exactly what happened on the first
-- deploy. This is self-healing: it keeps asking until the native answers, then stops.
local _published, _toldNoPublish = false, false
local _tries = 0
local function publishOnce()
    if _published then return end
    _published = WebCommands.PublishVerbs()
    if _published then return end
    _tries = _tries + 1
    -- Roughly ten seconds of frames. Said ONCE: a panel with no buttons and no line in the log is
    -- indistinguishable from a panel nobody wired up.
    if _tries == 600 and not _toldNoPublish then
        _toldNoPublish = true
        print('[NCN][webcmd] could not publish the verb list -- /api/actions will stay empty and the '
              .. 'panel will draw no buttons (old DLL?)')
    end
end

--- The world is going down. A command offered before a load must not fire after it: entity ids
--- repeat across saves, so the npcId can name somebody else in the next world.
function WebCommands.Drop()
    NCN.ClearWebAction()
end

--- Take the waiting command and run it. Call from onUpdate, ABOVE the early return that skips an
--- empty event queue -- appended after it, this would never run and would look like a dead route
--- rather than a misplaced line.
---@return integer ran  0 or 1
function WebCommands.Tick()
    Perf.Wrap('web:publish', publishOnce)
    if type(NCN.TakeWebAction) ~= 'function' then
        if not _toldMissing then
            _toldMissing = true
            print('[NCN][webcmd] NCN_TakeWebAction is missing -- panel buttons will do nothing')
        end
        return 0
    end

    local cmd = Perf.Wrap('web:take', NCN.TakeWebAction)
    if type(cmd) ~= 'table' then return 0 end

    local verb  = tostring(cmd.verb or ''):lower()
    local npcId = tostring(cmd.npcId or '')
    local fn    = RosterVerbs.BY_NAME[verb]
    local ok, said
    if not fn then
        -- NAMED, so the panel says which verb it does not have rather than going quiet.
        ok, said = false, 'unknown verb: ' .. verb
    else
        -- One statement in the pcall, so a throw has one possible source.
        local okCall, a, b = pcall(fn, npcId, secondArg(verb, cmd))
        if okCall then ok, said = a, b
        else ok, said = false, verb .. ' threw: ' .. tostring(a) end
    end
    report(cmd.id, verb, npcId, ok, said)
    Log.Trace(('[NCN][webcmd] %s %s -> %s'):format(verb, npcId, tostring(said)))
    return 1
end

return WebCommands
