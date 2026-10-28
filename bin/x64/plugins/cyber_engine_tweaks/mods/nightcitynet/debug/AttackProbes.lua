--- debug/AttackProbes.lua -- docs/design/npc-attack.md §7: a follower attacks whoever V aims at, and
--- the attitudes around both are read before and after. THESE ACT: a real fight starts.
---
--- §7's presses 1-3, 5, 6 and the reads of press 7. Every read is its own pcall and an unreadable one is
--- said as that.
---
--- A NATIVE CRASH IS NOT A LUA ERROR and pcall cannot catch one, so every native call here is preceded
--- by a flushed `Log.CrashTrace` line: after a crash, the last `[NCN][attack] >` line names the call.
--- The attack press makes only reads already run clean on it (§7), plus a lever's own while it is
--- ticked; the reads never run on a press are the separate Extra. It also starts debug/CombatWatch on
--- both bodies, and Stop ends it.
local AttackProbes = {}

--- 'one' = SetAttitudeTowards, one body towards one body; 'group' = the call `distract` makes.
AttackProbes.MODE = 'one'

-- Hostile plus a threat leaves a follower Relaxed (§7). Levers apart, so a fight can be put down to one:
AttackProbes.FORCE_POSTURE = false   -- SetPosture(Combat), NCA's lever, through its guard
AttackProbes.STOP_FOLLOW   = false   -- stop and cancel the live follow order (ours sets ignoreInCombat = false)

-- A companion enters combat only with a combat command or target, a follower-combat command, or V in
-- combat and a hostile threat (aiAutonomousConditions.swift:135-164).
AttackProbes.COMBAT_TARGET = false   -- a persistent threat + CommandCombatTarget: what a quest combat node leaves
AttackProbes.FOLLOWER_CMD  = false   -- AIFollowerCombatCommand; it REPLACES the follow order, which the upkeep re-sends
-- A companion's target only goes alert: the gate drops every threat on a companion unless the target
-- holds it as its combat target (senseComponent.swift:643-679).
AttackProbes.FIGHT_BACK    = false   -- the same two calls, pointed back: the target's CommandCombatTarget = the attacker

-- The RTTI name, not the script alias: CET has no type 'whandle:GameObject'.
local WREF_OBJECT = 'whandle:gameObject'

local BYSTANDER_M = 25.0
local READ_AFTER = { 1.0, 5.0 }

-- attacker eid -> target eid -> { target = Bodies ref, attitude, mode } or { target, unread = true }:
-- what Stop puts back. The first press on a target wins -- a second would record our own Hostile.
local _prior = {}
-- attacker eid -> { own = true, targets = { [target eid] = Bodies ref } }: whose CommandCombatTarget
-- and threats we hold. Left set, a body stays "commanded" after Stop.
local _armed = {}

local function Bodies() return require('identity/Bodies') end

local function crumb(what) require('Log').CrashTrace('[NCN][attack] > ' .. what) end

-- One native call, named first. -> value, err
local function at(what, fn)
    crumb(what)
    local ok, v = pcall(fn)
    if ok then return v, nil end
    return nil, (tostring(v):gsub('^.-:%d+:%s*', ''))
end

-- The entity-id hash every comparison here rests on. -> string|nil
local function hashOf(e, who)
    return (at('GetEntityID ' .. who, function() return tostring(e:GetEntityID().hash) end))
end

-- The table key for a body (identity/Eid), or nil when its id will not read.
local function keyOf(e, who)
    return (at('Eid.Of ' .. who, function() return tostring(require('identity/Eid').Of(e)) end))
end

-- Bodies.Ref reads the id too.
local function refOf(e, who)
    crumb('Bodies.Ref ' .. who)
    return Bodies().Ref(e)
end

local function idOf(e)
    crumb('id of a body')
    local ok, id = pcall(function() return require('npc/Party').NpcIdOf(e) end)
    if ok and type(id) == 'string' and id ~= '' then return id end
    local okE, eid = pcall(function() return require('identity/Eid').Of(e) end)
    return 'eid ' .. tostring(okE and eid or '?')
end

-- A plain value: a group name, a bool, a number.
local function show(v, err)
    if err then return 'UNREAD (' .. err .. ')' end
    return v == nil and 'nil' or tostring(v)
end

-- An enum the call is declared to return, and only that: EnumInt on anything else is not a question
-- worth putting to CET.
local function showEnum(v, err)
    if err or v == nil or type(v) ~= 'userdata' then return show(v, err) end
    crumb('EnumInt')
    local ok, n = pcall(EnumInt, v)
    return ok and ('%s [%s]'):format(tostring(v), tostring(n)) or tostring(v)
end

local function groupOf(e, who)
    return at('GetAttitudeGroup ' .. who, function() return e:GetAttitudeAgent():GetAttitudeGroup() end)
end

local function towards(a, b, what)
    return at('GetAttitudeTowards ' .. what, function() return a:GetAttitudeAgent():GetAttitudeTowards(b:GetAttitudeAgent()) end)
end

-- Nearest body of `group` to `near`, other than the ones named. Scanned from V, the way the mod always
-- scans; crowd included, since a civilian target's group IS the crowd.
local function nearestOf(group, near, skip)
    local V = Game.GetPlayer()
    local ents = at('GetEntitiesAroundObject from V', function() return V:GetEntitiesAroundObject(BYSTANDER_M, Game['TSF_NPC;']()) end)
    crumb(('scanning %d bodies for group %s'):format(type(ents) == 'table' and #ents or 0, tostring(group)))
    local best, bestD = nil, nil
    for _, e in pairs(ents or {}) do
        local okH, h = pcall(function() return tostring(e:GetEntityID().hash) end)
        if IsDefined(e) and okH and not skip[h] then
            local okG, g = pcall(function() return e:GetAttitudeAgent():GetAttitudeGroup() end)
            if okG and g ~= nil and tostring(g) == tostring(group) then
                local okD, d = pcall(function() return Vector4.Distance(e:GetWorldPosition(), near:GetWorldPosition()) end)
                if okD and d and (not bestD or d < bestD) then best, bestD = e, d end
            end
        end
    end
    return best, bestD
end

-- Who `owner`'s behaviour tree holds in one of its object arguments: `mark` when it is `expect`,
-- somebody else by id, or nobody.
local function argHolder(owner, name, expect, mark)
    local v, err = at('GetBehaviorArgument ' .. name, function()
        return FromVariant(owner:GetAIControllerComponent():GetBehaviorArgument(CName.new(name)))
    end)
    if err then return 'UNREAD (' .. err .. ')' end
    if not IsDefined(v) then return 'nobody' end
    local h = hashOf(v, name .. ' holder')
    if h ~= nil and h == hashOf(expect, 'the one expected') then return mark end
    return idOf(v)
end

-- The argument we set, and whom the tree actually picked: the second is "are they fighting them".
local function combatReads(attacker, target, L)
    L('attacker: combat target argument=%s  picked=%s',
      argHolder(attacker, 'CommandCombatTarget', target, 'the target'), argHolder(attacker, 'CombatTarget', target, 'the target'))
end

local function fightBackReads(attacker, target, L)
    L('target: combat target argument=%s  picked=%s',
      argHolder(target, 'CommandCombatTarget', attacker, 'the attacker'), argHolder(target, 'CombatTarget', attacker, 'the attacker'))
end

-- Point `owner`'s CommandCombatTarget at `who`; nil clears it. `what` names the crumbs. -> err or nil
local function setCombatTarget(owner, who, what)
    local variant, vErr = at('ToVariant ' .. WREF_OBJECT .. what, function() return ToVariant(who, WREF_OBJECT) end)
    if vErr then return vErr end
    if variant == nil then return 'ToVariant gave nothing' end
    local _, err = at('SetBehaviorArgument CommandCombatTarget' .. what, function()
        owner:GetAIControllerComponent():SetBehaviorArgument(CName.new('CommandCombatTarget'), variant)
    end)
    return err
end

--- The readout, before or after: only calls the mod already makes elsewhere, and the lever's own
--- reads while a lever is ticked. -> lines
function AttackProbes.Read(attacker, target, tag)
    local out = {}
    local function L(fmt, ...) out[#out + 1] = ('[%s] '):format(tag or 'read') .. fmt:format(...) end
    if not IsDefined(attacker) then L('no attacker body'); return out end
    if not IsDefined(target) then L('no target body'); return out end
    local V = Game.GetPlayer()
    local gA, gAerr = groupOf(attacker, 'attacker')
    local gT, gTerr = groupOf(target, 'target')
    L('attacker %s group=%s state=%s', idOf(attacker), show(gA, gAerr),
      showEnum(at('GetHighLevelStateFromBlackboard', function() return attacker:GetHighLevelStateFromBlackboard() end)))
    L('target   %s group=%s', idOf(target), show(gT, gTerr))
    L('attacker->target=%s  target->attacker=%s',
      showEnum(towards(attacker, target, 'attacker->target')), showEnum(towards(target, attacker, 'target->attacker')))
    L('follow command live=%s', show(at('LiveCommand follow', function()
        return require('NCNNatives').ReadLiveCommand(attacker, 'AIFollowTargetCommand') ~= nil
    end)))
    if AttackProbes.FOLLOWER_CMD then
        L('follower-combat command live=%s', show(at('LiveCommand follower combat', function()
            return require('NCNNatives').ReadLiveCommand(attacker, 'AIFollowerCombatCommand') ~= nil
        end)))
    end
    if AttackProbes.COMBAT_TARGET or AttackProbes.FOLLOWER_CMD then combatReads(attacker, target, L) end
    if AttackProbes.FIGHT_BACK then fightBackReads(attacker, target, L) end

    local skip = {}
    for i, e in ipairs({ attacker, target, V }) do
        local h = hashOf(e, ('skip %d'):format(i))
        if h then skip[h] = true end
    end
    if gT ~= nil then
        local by, d = nearestOf(gT, target, skip)
        if by then
            L("bystander %s (target's group, %.0fm) -> attacker=%s", idOf(by), d or -1,
              showEnum(towards(by, attacker, 'bystander->attacker')))
        else
            L("no other body of the target's group within %.0fm of V", BYSTANDER_M)
        end
    end
    if gA ~= nil then
        local mate, d = nearestOf(gA, attacker, skip)
        if mate then
            L("mate %s (attacker's group, %.0fm) -> target=%s", idOf(mate), d or -1, showEnum(towards(mate, target, 'mate->target')))
        end
        local gV = groupOf(V, 'V')
        if gV ~= nil and tostring(gV) == tostring(gA) then
            L("V is in the attacker's group: V -> target=%s", showEnum(towards(V, target, 'V->target')))
        end
    end
    L('heat stage=%s', showEnum(at('GetHeatStage', function()
        return Game.GetScriptableSystemsContainer():Get('PreventionSystem'):GetHeatStage()
    end)))
    L('safe: V NoCombat=%s zone=%s',
      show(at('ObjectHasStatusEffectWithTag NoCombat', function()
          return StatusEffectSystem.ObjectHasStatusEffectWithTag(V, CName.new('NoCombat'))
      end)),
      show(at('PlayerStateMachine.Zones', function()
          return V:GetPlayerStateMachineBlackboard():GetInt(GetAllBlackboardDefs().PlayerStateMachine.Zones)
      end)))
    -- The gate's third way in: a companion fights whenever V does.
    L('V combat=%s (1 = in combat)', show(at('PlayerStateMachine.Combat', function()
        return V:GetPlayerStateMachineBlackboard():GetInt(GetAllBlackboardDefs().PlayerStateMachine.Combat)
    end)))
    return out
end

--- The reads nothing else in the mod makes: the group relation, the threat list, the safe area and
--- both bodies' combat arguments. Press 7's question is partly whether CET reaches them at all. -> lines
function AttackProbes.ReadExtra(attacker, target)
    local out = {}
    local function L(fmt, ...) out[#out + 1] = '[extra] ' .. fmt:format(...) end
    if not IsDefined(attacker) then L('no attacker body'); return out end
    if not IsDefined(target) then L('no target body'); return out end
    local V = Game.GetPlayer()
    local gA, gT = groupOf(attacker, 'attacker'), groupOf(target, 'target')
    if gA ~= nil and gT ~= nil then
        L('groups relation %s -> %s = %s', tostring(gA), tostring(gT),
          showEnum(at('AttitudeSystem.GetAttitudeRelation', function()
              return Game.GetAttitudeSystem():GetAttitudeRelation(gA, gT)
          end)))
    end
    L("target in attacker's threat list=%s", show(at('IsThreatInThreatList', function()
        return TargetTrackingExtension.IsThreatInThreatList(attacker, target, false, true)
    end)))
    for _, pair in ipairs({ { 'V', V }, { 'attacker', attacker }, { 'target', target } }) do
        L('in safe area: %s=%s', pair[1], show(at('IsPointInSafeArea ' .. pair[1], function()
            return Game.GetSafeAreaManager():IsPointInSafeArea(pair[2]:GetWorldPosition())
        end)))
    end
    combatReads(attacker, target, L)
    fightBackReads(attacker, target, L)
    return out
end

-- The readout again after each delay, off refs: seconds pass, and a load may come between.
local function readLater(attacker, target, what)
    local aRef, tRef = refOf(attacker, 'attacker'), refOf(target, 'target')
    for _, s in ipairs(READ_AFTER) do
        require('lib/Cron').After(s, function()
            local a, t = Bodies().Get(aRef), Bodies().Get(tRef)
            require('debug/Probe').Run(('%s +%.0fs'):format(what, s), function()
                if not (a and t) then return { 'a body is gone -- nothing to read' } end
                return AttackProbes.Read(a, t, ('+%.0fs'):format(s))
            end, false)
        end)
    end
end

--- The attacker on the target, the MODE's way. -> lines
function AttackProbes.Attack(attacker, target)
    if not IsDefined(attacker) then return { 'no attacker body -- is the follower streamed in?' } end
    if not IsDefined(target) then return { 'no target -- aim at an NPC, then open the menu' } end
    local hA = hashOf(attacker, 'attacker')
    if hA ~= nil and hA == hashOf(target, 'target') then return { 'the attacker is the target -- aim at somebody else' } end
    local mode = AttackProbes.MODE == 'group' and 'group' or 'one'
    local out = AttackProbes.Read(attacker, target, 'before')
    -- Before anything acts, so the first hit is heard; the probe then enrols whoever the fight touches.
    for _, l in ipairs(require('debug/CombatWatch').Watch({ attacker, target })) do out[#out + 1] = l end

    local was, wasErr = towards(attacker, target, 'attacker->target (for Stop)')
    local key, tkey = keyOf(attacker, 'attacker'), keyOf(target, 'target')
    if key and tkey then
        local per = _prior[key] or {}
        if not per[tkey] then
            per[tkey] = wasErr and { target = refOf(target, 'target'), unread = true }
                or { target = refOf(target, 'target'), attitude = was, mode = mode }
        end
        _prior[key] = per
    end

    local _, setErr = at(mode == 'group' and 'SetAttitudeTowardsAgentGroup hostile' or 'SetAttitudeTowards hostile', function()
        local own, their = attacker:GetAttitudeAgent(), target:GetAttitudeAgent()
        if mode == 'group' then own:SetAttitudeTowardsAgentGroup(their, own, EAIAttitude.AIA_Hostile)
        else own:SetAttitudeTowards(their, EAIAttitude.AIA_Hostile) end
    end)
    out[#out + 1] = ('[act] %s attitude -> hostile: %s'):format(mode == 'group' and 'group' or 'one-to-one',
                     setErr and ('THREW ' .. setErr) or 'set')
    local started, startErr = at('TryStartCombatWithTarget', function()
        return AIActionHelper.TryStartCombatWithTarget(attacker, target)
    end)
    out[#out + 1] = '[act] TryStartCombatWithTarget -> ' .. show(started, startErr)

    -- Merged, never replaced: a later press must not forget an argument an earlier one set.
    local armed = (key and _armed[key]) or { targets = {} }

    -- A quest's Combat Threat node with a live body: its tracker call, with q202 border run's values
    -- (aiInjectCombatThreatCommand.swift:95), then the argument SetCommandCombatTarget writes (:240).
    if AttackProbes.COMBAT_TARGET then
        local _, tErr = at('AddThreat persistent', function()
            attacker:GetTargetTrackerComponent():AddThreat(target, true, target:GetWorldPosition(), 1.0, 0.0, true)
        end)
        out[#out + 1] = '[force] persistent threat: ' .. (tErr and ('THREW ' .. tErr) or 'added')
        local aErr = setCombatTarget(attacker, target, '')
        out[#out + 1] = '[force] combat target argument: ' .. (aErr and ('THREW ' .. aErr) or 'set')
        if not aErr then armed.own = true end
    end
    -- The argument first: it is what the gate asks (senseComponent.swift:662), on every later hit too.
    if AttackProbes.FIGHT_BACK then
        local aErr = setCombatTarget(target, attacker, ' on the target')
        out[#out + 1] = "[force] target's combat target argument: " .. (aErr and ('THREW ' .. aErr) or 'set to the attacker')
        local _, tErr = at('AddThreat persistent on the target', function()
            target:GetTargetTrackerComponent():AddThreat(attacker, true, attacker:GetWorldPosition(), 1.0, 0.0, true)
        end)
        out[#out + 1] = "[force] target's persistent threat: " .. (tErr and ('THREW ' .. tErr) or 'added')
        -- Either one landing is something Stop has to take back.
        if tkey and (not aErr or not tErr) then armed.targets[tkey] = refOf(target, 'target') end
    end
    if key and (armed.own or next(armed.targets)) then _armed[key] = armed end

    if AttackProbes.STOP_FOLLOW then
        local follow = require('NCNNatives').ReadLiveCommand(attacker, 'AIFollowTargetCommand')
        if follow then
            local done = require('NCNNatives').CancelCommand(attacker, follow)
            out[#out + 1] = '[force] follow order: ' .. (done and 'stopped and cancelled' or 'the cancel failed')
        else
            out[#out + 1] = '[force] no live follow order to stop'
        end
    end
    if AttackProbes.FOLLOWER_CMD then
        local _, cErr = at('SendCommand AIFollowerCombatCommand', function()
            local cmd = AIFollowerCombatCommand.new()
            cmd.combatCommand = true
            attacker:GetAIControllerComponent():SendCommand(cmd)
        end)
        out[#out + 1] = '[force] follower-combat command: ' .. (cErr and ('THREW ' .. cErr) or 'sent -- it replaces the follow order')
    end
    if AttackProbes.FORCE_POSTURE then
        crumb('SetPosture Combat')
        local applied, from = require('NCNNatives').WritePosture(attacker, 'Combat')
        out[#out + 1] = ('[force] posture -> Combat: %s'):format(applied and ('from ' .. tostring(from)) or tostring(from))
    end
    crumb('attack done')
    if wasErr then out[#out + 1] = '[act] the prior attitude would not read -- Stop cannot put it back' end
    if not (key and tkey) then out[#out + 1] = '[act] an id would not read -- Stop cannot find this attack' end
    readLater(attacker, target, 'ATTACK')
    return out
end

--- Threats cleared, both commands taken back, the attitude put back, posture relaxed through
--- SetPosture's guard. -> lines
function AttackProbes.Stop(attacker)
    if not IsDefined(attacker) then
        -- A downed follower is deleted; the watch on their fight must still end.
        local out = { 'no attacker body -- nothing to take back on them' }
        for _, l in ipairs(require('debug/CombatWatch').Forget()) do out[#out + 1] = l end
        return out
    end
    local out = {}
    local _, cErr = at('ClearThreats', function() attacker:GetTargetTrackerComponent():ClearThreats() end)
    out[#out + 1] = '[stop] ClearThreats: ' .. (cErr and ('THREW ' .. cErr) or 'done')
    local key = keyOf(attacker, 'attacker')
    local armed = key and _armed[key] or nil
    if armed and armed.own then
        local aErr = setCombatTarget(attacker, nil, ' none')
        out[#out + 1] = '[stop] combat target argument: ' .. (aErr and ('THREW ' .. aErr) or 'cleared')
    end
    for _, ref in pairs(armed and armed.targets or {}) do
        local t = Bodies().Get(ref)
        if t then
            local aErr = setCombatTarget(t, nil, ' none on the target')
            out[#out + 1] = "[stop] target's combat target argument: " .. (aErr and ('THREW ' .. aErr) or 'cleared')
            local _, tErr = at('ClearThreats on the target', function() t:GetTargetTrackerComponent():ClearThreats() end)
            out[#out + 1] = "[stop] target's threats: " .. (tErr and ('THREW ' .. tErr) or 'cleared')
        else
            out[#out + 1] = "[stop] a target is gone -- its combat target left as it is"
        end
    end
    if key then _armed[key] = nil end
    local fcmd = require('NCNNatives').ReadLiveCommand(attacker, 'AIFollowerCombatCommand')
    if fcmd then
        local done = require('NCNNatives').CancelCommand(attacker, fcmd)
        out[#out + 1] = '[stop] follower-combat command: ' .. (done and 'stopped and cancelled' or 'the cancel failed')
    end
    local per = key and _prior[key] or nil
    local restored = {}
    if not per or next(per) == nil then
        out[#out + 1] = '[stop] no attack on file for them -- attitude left as it is'
    else
        for _, p in pairs(per) do
            local target = Bodies().Get(p.target)
            if not target then
                out[#out + 1] = '[stop] the target is gone -- attitude left as it is'
            elseif p.unread then
                out[#out + 1] = '[stop] the prior attitude never read -- attitude left as it is'
            else
                local _, rErr = at('attitude back', function()
                    local own, their = attacker:GetAttitudeAgent(), target:GetAttitudeAgent()
                    if p.mode == 'group' then own:SetAttitudeTowardsAgentGroup(their, own, p.attitude)
                    else own:SetAttitudeTowards(their, p.attitude) end
                end)
                out[#out + 1] = ('[stop] attitude back to %s (%s): %s'):format(showEnum(p.attitude), p.mode,
                                 rErr and ('THREW ' .. rErr) or 'set')
                restored[#restored + 1] = target
            end
        end
        _prior[key] = nil
    end
    crumb('SetPosture Relaxed')
    local applied, was = require('NCNNatives').WritePosture(attacker, 'Relaxed')
    out[#out + 1] = ('[stop] posture -> Relaxed: %s'):format(applied and ('from ' .. tostring(was)) or tostring(was))
    for _, t in ipairs(restored) do readLater(attacker, t, 'STOP') end
    for _, l in ipairs(require('debug/CombatWatch').Forget()) do out[#out + 1] = l end
    return out
end

return AttackProbes
