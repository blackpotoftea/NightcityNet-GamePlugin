--[[
npc/Routines.lua -- the Lua executors for the native routine driver (native/src/core/Routines.h).

Native decides and ticks; the walking and gunpoint steps, the no-body refusal, the explain lines and every
condition leaf are native too. What stays here is what only Lua can do: run a `do` through the executor that
claims its intent (anim, move, travel). The rest of a routine is NCN.Routine*. docs/design/routine-tick-native.md.
]]

local NCN        = require('NCNNatives')
local Bodies     = require('identity/Bodies')
local Log        = require('Log')

local Routines = {}

-- An ordered list, not a map: the first executor that CLAIMS the intent runs it, and the last one
-- registered (owns = nil) is the fallback. Injected by init.lua: the executors reach things that reach here.
local _executors = {}

--- `owns(intent) -> bool`, or nil to claim everything; `run(body, npcId, ev) -> ok, why`.
--- `ended(npcId, ev)` is optional: the unit's `ended` event, or {world = true} with no npcId at a session end.
function Routines.RegisterExecutor(name, owns, run, ended)
    if type(name) ~= 'string' or type(run) ~= 'function' then return end
    -- A mistyped `ended` is a nil field that would be skipped forever; checked at the seam, not trusted.
    if ended ~= nil and type(ended) ~= 'function' then
        print(('[NCN][routine] executor %s passed a %s as its `ended` callback -- ignoring it')
              :format(name, type(ended)))
        ended = nil
    end
    _executors[#_executors + 1] = { name = name, owns = owns, run = run, ended = ended }
end

local function executorFor(intent)
    for _, e in ipairs(_executors) do
        if e.owns == nil then return e.run, e.name end
        local ok, claims = pcall(e.owns, intent)
        if ok and claims then return e.run, e.name end
    end
    return nil, nil
end

--- The driver is waiting on its leaves: asking is what makes the DLL fill them, every one of them its own.
function Routines.Resolve()
    for npcId, keys in pairs(NCN.RoutineWanted()) do
        if type(keys) == 'table' and #keys > 0 then
            print(('[NCN][routine] %s: %d leaf(s) came back for Lua, which answers none -- they stay Unknown')
                  :format(tostring(npcId), #keys))
        end
    end
end

-- The unit is over: every executor hears it, since a watch armed three steps ago may still hold something.
local function tellExecutors(npcId, ev)
    for _, e in ipairs(_executors) do
        if type(e.ended) == 'function' then
            local ok, err = pcall(e.ended, npcId, ev)
            if not ok then
                print(('[NCN][routine] %s could not clear up after %s: %s')
                      :format(tostring(e.name), tostring(npcId), tostring(err)))
            end
        end
    end
end

--- Run one event from the tick.
function Routines.Dispatch(ev)
    if type(ev) ~= 'table' then return end
    local npcId = ev.npcId or ''
    if npcId == '' then return end
    if ev.e == 'ended' then
        Log.Trace(('[NCN][routine] %s finished %s -- %s'):format(npcId, tostring(ev.routine), tostring(ev.reason)))
        tellExecutors(npcId, ev)
        return
    end
    if ev.e ~= 'do' then return end

    -- Native posts a `do` only for a body it found (or an intent that makes one); a handle gone since is said.
    local body = Bodies.OfNpcId(npcId)
    local bodyless = ev.intent == 'materialise' or ev.intent == 'go_virtual'
    if not IsDefined(body) and not bodyless then
        NCN.RoutineReport(npcId, ev.step, false, 'their body went before the step could start')
        return
    end
    local fn = executorFor(ev.intent)
    if type(fn) ~= 'function' then
        NCN.RoutineReport(npcId, ev.step, false, 'nothing here can perform ' .. tostring(ev.intent))
        return
    end
    local ok, why = fn(body, npcId, ev)
    Log.Trace(('[NCN][routine] %s %s/%s -> %s (%s)'):format(npcId, tostring(ev.routine), tostring(ev.step),
              ok and 'started' or 'refused', tostring(why)))
    if not ok then NCN.RoutineReport(npcId, ev.step, false, why or 'it did not start') end
end

--- What the native tick fired, from init.lua's dispatch. A `resolve` lands before any dispatch this frame.
function Routines.Handle(events)
    if type(events) ~= 'table' or #events == 0 then return end
    for _, ev in ipairs(events) do
        if ev.e == 'resolve' then Routines.Resolve(); break end
    end
    for _, ev in ipairs(events) do
        -- One throwing step must not cost the others their frame.
        local ok, err = pcall(Routines.Dispatch, ev)
        if not ok then print('[NCN][routine] dispatch error: ' .. tostring(err)) end
    end
end

--- Start one -> ok, reason. Every leaf is answered first: the first tick lands at once and judges the steps.
--- `force` skips the `when` guard only; `goal` ({key, label, x, y, z}) rides on the cursor.
function Routines.Fire(npcId, routineId, nested, force, goal)
    NCN.RoutineAllLeaves(npcId, routineId)
    if not IsDefined(Bodies.OfNpcId(npcId)) then
        print(('[NCN][routine] %s is not in the world -- %s will skip every step that needs a body')
              :format(tostring(npcId), tostring(routineId)))
    end
    local ok, reason = NCN.RoutineFire(npcId, routineId, nested == true, force == true, goal)
    if not ok then
        print('[NCN][routine] ' .. tostring(npcId) .. ' cannot start ' .. tostring(routineId) .. ': ' .. tostring(reason))
    end
    return ok, reason
end

--- Why is this not running: every leaf answered, then the native judges it and logs the `[why]` lines.
--- Returns the table, for the panel.
function Routines.Explain(npcId, routineId, asForced)
    NCN.RoutineAllLeaves(npcId, routineId)
    if not IsDefined(Bodies.OfNpcId(npcId)) then
        print('[NCN][why] NO BODY for ' .. tostring(npcId) .. ' -- every leaf that needs one reads "could not ask"')
    end
    local x = NCN.RoutineExplain(npcId, routineId, asForced ~= false)
    print('[NCN][why] ' .. tostring(routineId) .. ' on ' .. tostring(npcId) .. ': '
          .. (x and 'the answer is in the brain log ([why] lines)' or 'no answer'))
    return x
end

--- A genuine session boundary, the same call site as NCN.StateClearAll: executors forget everything.
function Routines.ClearAll()
    local ok = NCN.RoutineReset()
    tellExecutors(nil, { world = true })
    return ok
end

return Routines
