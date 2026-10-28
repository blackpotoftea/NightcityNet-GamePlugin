--[[
npc/Status.lua -- "what is this NPC doing", in one call.

WHY THIS IS ITS OWN MODULE AND NOT A METHOD ON NpcState. `npc/Routines.lua` requires
`npc/NpcState`, one way. Hanging the composed query off NpcState would make NpcState require
Routines and close the loop -- and a Lua `require` cycle hands back a PARTIALLY INITIALISED module
table. Under CET that is the hazard-6 shape: nothing throws, `require` returns nil, and the failure
surfaces hundreds of lines away as "Mod nightcitynet failed to load!" with no cause.

So the join sits one layer up, mirroring what native already does at the RTTI boundary:

      Routines.lua ──> NpcState.lua        (existing, unchanged)
              ▲              ▲
              └──── Status.lua ────┘        (this file; NOTHING requires it)

Nothing requiring this file is the property that keeps the cycle impossible rather than merely
absent today, and cet/tests/test_status.lua asserts it.

THIS OWNS NOTHING. Every field belongs to somebody else -- the mode and the location to
NpcStateStore, the cursor to routine::Store, the roster to Party. A composed view that starts
caching is a second source of truth, and the first thing it does is disagree with the first.

TWO GRAINS, ONE READ. "They are leaving" is a multi-step cursor; "they have left the party and are
walking to the lift" is a step plus a fact. Callers wanted both and had to know which owner held
which, so each of them composed it again -- and the turn context composed neither, which is why an
NPC halfway through `leave` answered as though none of it were happening.
]]

local NCN = require('NCNNatives')

local Status = {}

-- Injected: the body-dependent half. Native has no body and no game clock, so activity ("sitting",
-- "moving or busy with a task") cannot come from there -- see npc-state.md.
local D = {}

--- Wire the body reader. init.lua calls this once. Optional: without it `activity` reads as
--- unknown rather than absent, which is the honest difference between "nobody asked" and "asked
--- and they were doing nothing".
function Status.Init(deps) D = deps or {} end

--- EVERYTHING ABOUT ONE NPC, in one pass.
---
--- Shape (missing keys are ANSWERS, never defaults):
---   npcId
---   state   {mode, phase, label, since, stack[]}   -- always present; untracked reads as Idle
---   where   {indoors, indoorsKnown, region, regionKnown, materialised, materialisedKnown, at}
---           -- absent = never looked; materialisedKnown=false = looked and could not tell
---   routine {id, step, elapsed, hold, done[], available[], steps[]}          -- absent = none live
---   party   boolean
---   ladders {familiarity, sentiment, lover}        -- absent = the store could not be asked
---   activity {label, known}                        -- known=false when there is no body to read
---@return table
function Status.Of(npcId)
    if type(npcId) ~= 'string' or npcId == '' then return {} end

    local s = NCN.NpcStatus(npcId)
    if type(s) ~= 'table' then s = {} end

    -- The native side calls the cursor `routine` and its id `routine.routine`. Flatten that here so
    -- a reader writes `st.routine.id` rather than `st.routine.routine`, which reads like a typo.
    if type(s.routine) == 'table' and s.routine.routine ~= nil then
        s.routine.id = s.routine.routine
        s.routine.routine = nil
    end

    -- THE BODY-DEPENDENT HALF, and it carries `known` because there are two ways to have no answer.
    -- A body we cannot find and a body doing nothing are different facts, and collapsing them is
    -- the absent-is-not-false trap this repo keeps paying for.
    local act = { label = '', known = false }
    if D.activityOf then
        local ok, label, known = pcall(D.activityOf, npcId)
        if ok and type(label) == 'string' then
            act.label = label
            -- A reader that returns no second value is asserting it looked.
            act.known = (known ~= false)
        end
    end
    s.activity = act

    return s
end

--- ONE LINE, for a log or a prompt. Nil when there is nothing worth saying -- an idle NPC with no
--- routine is not news, and a caller should not have to filter empty prose.
---@return string|nil
function Status.Line(npcId)
    local s = Status.Of(npcId)
    if next(s) == nil then return nil end

    local bits = {}
    -- DOWN COMES FIRST: it is the most important true thing about somebody, and the WORD matters --
    -- a corpse and a body V beat are not the same news. Absent when nobody has observed a condition.
    local term = type(s.condition) == 'table' and s.condition.downTerm or nil
    if type(term) == 'string' and term ~= '' then bits[#bits + 1] = term end
    if type(s.routine) == 'table' and s.routine.id then
        -- The STEP is the informative half. "leaving" alone is a mood; "leaving, walking to the
        -- lift" is something the next sentence can be built on.
        if s.routine.step and s.routine.step ~= '' then
            bits[#bits + 1] = ('%s (%s)'):format(tostring(s.routine.id), tostring(s.routine.step))
        else
            bits[#bits + 1] = tostring(s.routine.id)
        end
    end
    if s.party == true then bits[#bits + 1] = 'with V' end
    if type(s.where) == 'table' then
        -- GATED ON `known`, like the indoors line below it. Unqualified, this said "not materialised"
        -- about anyone the 60m observer simply could not reach (§7.1).
        if s.where.materialisedKnown == true then
            if s.where.materialised == false then bits[#bits + 1] = 'not materialised' end
        elseif s.where.materialised == false then
            bits[#bits + 1] = 'no body seen (could not tell)'
        end
        if s.where.indoorsKnown == true then
            bits[#bits + 1] = s.where.indoors and 'indoors' or 'outdoors'
        end
    end
    if type(s.activity) == 'table' and s.activity.known and s.activity.label ~= '' then
        bits[#bits + 1] = s.activity.label
    end
    local mode = type(s.state) == 'table' and s.state.mode or nil
    if mode and mode ~= 'Idle' then bits[#bits + 1] = tostring(mode) end

    if #bits == 0 then return nil end
    return table.concat(bits, ', ')
end

return Status
