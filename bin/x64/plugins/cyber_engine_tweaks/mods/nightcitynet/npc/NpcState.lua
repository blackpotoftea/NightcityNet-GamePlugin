-- npc/NpcState.lua -- runs the gate's Lua exit hooks between NCN.StatePrepare and NCN.StateCommit.
-- Everything else about state is NCN.State*. This stays Lua exactly as long as the hooks' owners do:
-- AnimLibrary, Call and Vehicles (docs/design/npc-state.md §"The API"). The owners register their hooks
-- (init.lua), so this requires none of them -- docs/design/lua-cycle-cut.md §2.

local NCN             = require('NCNNatives')

local NpcState = {}

-- The names the gate hands back that only Lua serves (native/src/core/NpcState.cpp). Any other name is served
-- natively on commit (a conversation, a routine, a standoff).
local LUA_HOOKS = { ['AnimLibrary.Stop'] = true, ['Call.End'] = true }

-- Registered by the owners. A hook is called `fn(npc, payload, npcId)`.
local H = {}

--- An owner's exit hook. A name the gate does not hand Lua is refused: it would never run.
function NpcState.SetHook(name, fn)
    if not LUA_HOOKS[name] then
        print('[NCN][state] SetHook: "' .. tostring(name) .. '" is not a hook Lua serves -- ignored')
        return false
    end
    if type(fn) ~= 'function' then return false end
    H[name] = fn
    return true
end

local function eidOf(npc)
    if not IsDefined(npc) then return '' end
    return require('identity/Eid').Of(npc) or ''
end

-- WHOSE HOOKS ARE RUNNING RIGHT NOW, by npcId. See NpcState.RunHooks.
local _inHooks = {}

-- In order, stopping at the FIRST failure: a transition that half-happened is worse than one that did not.
-- `npcId` is the third argument because neither the body nor the payload says who this is.
local function runHooks(npcId, list, npc, payload)
    for _, name in ipairs(list or {}) do
        local fn = H[name]
        if fn then
            local ok, err = pcall(fn, npc, payload, npcId)
            if not ok or err == false then
                return false, name .. (ok and '' or (': ' .. tostring(err)))
            end
        elseif LUA_HOOKS[name] then
            -- Nobody registered it: the teardown it stands for would silently not happen.
            return false, name .. ': no hook registered'
        end
        -- Any other name is served natively on commit, not a failure.
    end
    return true
end

--- Run a hook list for a staged transition. A nested move for the same npcId meanwhile is dropped:
--- AnimLibrary.Stop ends in To(Idle), which would overwrite the outer transition's one staged slot.
function NpcState.RunHooks(npcId, list, npc, payload)
    if type(list) ~= 'table' or #list == 0 then return true end
    -- A list with nobody to run it for is a caller bug; `true` would report a teardown that never ran.
    if type(npcId) ~= 'string' or npcId == '' then
        return false, 'no npcId -- ' .. #list .. ' hook(s) had nobody to run for'
    end
    if _inHooks[npcId] then return true end
    _inHooks[npcId] = true
    -- Cleared on every path: a flag left set would freeze this NPC's state for the session.
    local fine, ok, failed = pcall(runHooks, npcId, list, npc, payload)
    _inHooks[npcId] = nil
    if not fine then return false, 'hook runner: ' .. tostring(ok) end
    return ok, failed
end

--- CHANGE MODE. Returns ok, reason. `finalPhase` is where the hooks really landed when that differs
--- from `phase`; `nest` asks for a layer (see Push).
function NpcState.To(npcId, mode, phase, payload, npc, finalPhase, nest)
    if type(npcId) ~= 'string' or npcId == '' then return false, 'no npcId' end

    -- A hook moving the person whose hooks these are: the transition in flight owns the outcome.
    if _inHooks[npcId] then
        return true, 'subsumed -- the transition running these hooks owns where they end up'
    end

    local p = NCN.StatePrepare(npcId, mode, phase, payload, eidOf(npc), nest)
    if not (p and p.ok) then
        local why = (p and p.reason) or 'refused'
        print('[NCN][state] ' .. npcId .. ' cannot go to ' .. tostring(mode) .. ': ' .. why)
        return false, why
    end

    local ok, failed = NpcState.RunHooks(npcId, p.exitHooks, npc, payload)
    if ok then ok, failed = NpcState.RunHooks(npcId, p.entryHooks, npc, payload) end
    if not ok then
        NCN.StateAbort(npcId, 'hook failed: ' .. tostring(failed))
        return false, 'hook failed: ' .. tostring(failed)
    end

    -- Prepare already answered `natives missing` when the DLL is absent, so false here is real.
    if NCN.StateCommit(npcId, finalPhase or phase) == false then
        print('[NCN][state] ' .. npcId .. ': commit found nothing staged for ' .. tostring(mode))
        return false, 'nothing staged to commit'
    end
    return true
end

--- LAYER a mode on whatever they are doing; NCN.StatePop puts them back. Where the gate permits no
--- layer this is `To`.
function NpcState.Push(npcId, mode, phase, payload, npc)
    return NpcState.To(npcId, mode, phase, payload, npc, nil, true)
end

--- Back to Idle. Never refused -- "stop what you are doing" must always be reachable.
function NpcState.Idle(npcId, npc)
    return NpcState.To(npcId, 'Idle', '', {}, npc)
end

return NpcState
