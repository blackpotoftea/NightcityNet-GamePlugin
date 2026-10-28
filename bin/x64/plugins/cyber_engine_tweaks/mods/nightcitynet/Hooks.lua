--[[
Hooks.lua — the session gate for Observe/Override callbacks. Sibling of Lifecycle.lua, and NOT in
lib/: tools/check_lua.ps1 skips lib/ as vendored, and a gate that escapes the gate is a bad joke.

init.lua's onUpdate rule states it and proves it with four minidumps: no game call may run outside
Lifecycle's gate. onUpdate obeys it. HOOK CALLBACKS DID NOT -- and they do not fire on our
schedule, they fire on the engine's, which includes the middle of a load while entities attach and
the script VM is being rebuilt. A native AV there is uncatchable; pcall never sees it. That is the
save-load "Spawning entities" CTD family (2026-08-12 dumps: every crash stack is CET's Lua bridge
-> rtti::Function::InternalCall, no mod frames, ~29% of loads).

    Observe('ScriptedPuppet', 'OnDeath', Hooks.Gated(function(self) ... end))

DROPPING the callback is the point, and it is correct rather than merely safe: the events that
reach us during a transition are the world coming down, not things happening. "An NPC was killed
nearby" for every puppet torn out of a dying session is a lie either way.

OVERRIDES ARE NOT WRAPPED HERE. An Override that returns without calling `wrapped` SUPPRESSES the
vanilla method -- a behaviour change, not a gate -- and the pass-through slice differs between a
static and a method override (a method's `wrapped` takes the declared params only -- passing `self`
lands it in the first one; cost a whole debugging session). Gate those inline, next to the pass-through.

AND THEY ARE TIMED, because a hook does not fire on our schedule and so appears in no onUpdate row.
That blindness has a shape: the handlers that fire per NPC (workspot, detach, status effect,
subtitle) are the only thing in the bridge that scales with how many people are in the room, which
is exactly where "micro stutter in a bar" is reported. Pass a name for the ones worth telling apart;
the rest share `hook:*`, so the named rows always have a denominator beside them.
]]

local Hooks = {}

local Perf = require('debug/Perf')

-- Resolved on first use, not at load: this module is required by hook installers that run before
-- Lifecycle.Init. Holding the table is enough -- IsActive() is read per call, never cached.
local Lifecycle

--- Gated, and pooled into the `hook:*` row.
function Hooks.Gated(fn)
    return Hooks.Named('*', fn)
end

--- Gated, with a Perf row of its own. Two functions rather than an optional trailing argument
--- because the name belongs in front of a multi-line handler, not after its `end`.
---@param name string  the row, rendered as `hook:<name>`
---@param fn function  the handler
function Hooks.Named(name, fn)
    local row = 'hook:' .. name
    return function(...)
        Lifecycle = Lifecycle or require('Lifecycle')
        if not Lifecycle.IsActive() then return end
        return Perf.WrapVA(row, fn, ...)
    end
end

return Hooks
