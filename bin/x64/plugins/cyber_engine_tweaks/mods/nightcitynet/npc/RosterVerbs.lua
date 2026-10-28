--[[
npc/RosterVerbs.lua -- the six things you can ask of a party member by npcId alone.

  Unfollow    the roster row goes, the body stays where it is. They stop walking.
  Unsummon    the body goes, the roster row stays. Summon puts them back.
  Dismiss     body AND dot go. Not undoable; nothing is left to re-embody.
  Summon      rebuild the body from the filed recipe.
  Bring       a body of them in front of V, standing -- kept or cast. The NPC tab's summon.
  GoToLookAt  order them to whatever the crosshair is on.

ONE IMPLEMENTATION, TWO CALLERS -- Actions.lua's rule. All five lived as inline closures in
debug/panels/NpcControl.lua, and each carries a correction a rewrite would lose:

  Summon    Rebuild.Respawn, which selects a kept cast recipe or prepares a promoted clone
  Dismiss   FreeFollower already unsummons and files the veto; repeating either fired the
            fullscreen glitch twice and wrote a second veto over a row that was already gone
  Unfollow  with no body in range, still drop the row -- else no button can reach the member

The web panel's summon route is the second caller (native-body-registry.md §6.1, 5c).

EVERY VERB RETURNS (ok, said), because the callers report differently: the panel logs `said`, the
web route sends it over SSE. A verb that printed for itself would leave the second caller mute.
`ok` is about the ASK where the outcome is unknowable -- NCN_LocatorForget returns void.
]]

local RosterVerbs = {}

-- Resolved per call, not captured: this module is required from the debug panel and from the
-- command drain, and neither can promise init.lua has finished wiring the other.
local function Party() return require('npc/Party') end
local function AIControl() return require('npc/AIControl') end

-- -> body|nil, known. Absent is ordinary: a follower who streamed out has no body and is still a
-- member. UNREADABLE IS NOT ABSENT, though -- a lookup that could not ask must not read as "they are
-- gone", or Unfollow drops a live member's row. The one native lookup (routine-tick-native.md §6).
local function bodyFor(npcId)
    local NCN = require('NCNNatives')
    local eid, why = NCN.BodyEidOf(npcId)
    if why then return nil, false end
    if not eid then return nil, true end
    local epoch = NCN.SessionEpoch()
    return require('identity/Bodies').FromNative(eid, epoch, epoch), true
end

local function cannotLook(npcId)
    return false, ('cannot act on %s -- the body lookup could not ask, so whether they have a body is unknown')
                  :format(npcId)
end

local function bad(npcId)
    return type(npcId) ~= 'string' or npcId == ''
end

--- Stop them following. The body stays exactly where it is.
---@return boolean ok, string said
function RosterVerbs.Unfollow(npcId)
    if bad(npcId) then return false, 'no npcId' end
    -- Free the BODY where there is one: the role, the spawn stub and the community phase all go
    -- back properly. With none, drop the row anyway or the member is unreachable by any button.
    local body, known = bodyFor(npcId)
    if not known then return cannotLook(npcId) end
    if body then
        AIControl().FreeFollower(body)
        return true, npcId .. ' stopped following'
    end
    Party().Leave(npcId, 'stopped following from the debug panel with no body present')
    return true, npcId .. ' dropped from the party (no body was in range to free the role from)'
end

--- The body goes; the roster row stays, so Summon can put them back.
---@return boolean ok, string said
function RosterVerbs.Unsummon(npcId)
    if bad(npcId) then return false, 'no npcId' end
    require('NCNNatives').UnsummonCopy(npcId)   -- behind the glitch, like the player-facing "she leaves"
    return true, 'unsummoned ' .. npcId
end

--- Body AND dot. `how` is the roster's own word for how they are kept; 'crowd' changes what we can
--- honestly claim, because the engine will not un-role a crowd record.
---@return boolean ok, string said
function RosterVerbs.Dismiss(npcId, how)
    if bad(npcId) then return false, 'no npcId' end
    how = tostring(how or '')

    -- FreeFollower already unsummons the copy and files the veto; repeating either fired the
    -- fullscreen glitch twice and wrote a second veto over a row that was already gone.
    local body, known = bodyFor(npcId)
    if not known then return cannotLook(npcId) end
    if body then
        AIControl().FreeFollower(body)
    else
        Party().Leave(npcId, 'dismissed from the debug panel with no body present')
        require('NCNNatives').UnsummonCopy(npcId)
    end

    -- Dismiss removes durability; Unsummon alone deliberately retains it.
    require('NCNNatives').ReleaseCarried(npcId, { bodyGone = true })

    -- The dot is why this is a separate verb: the proximity rule reads the LOCATOR, not the roster.
    local forgot = require('NCNNatives').LocatorForget(npcId)

    -- SAY WHAT WE DID, not what the verb is called: a crowd record cannot be un-roled.
    if how == 'crowd' then
        return true, ('dismissed %s -- dot dropped, but the BODY STAYS (the engine will not un-role '
                      .. 'a crowd record) so the sweep will re-file them while they are near V. '
                      .. 'Walk away, or promote+unsummon instead.'):format(npcId)
    end
    -- ASKED, not confirmed: NCN_LocatorForget returns void, so we only know it did not throw.
    return true, ('dismissed %s -- body freed and the dot asked to be forgotten%s')
                 :format(npcId, forgot and '' or ' (the forget could not be asked)')
end

--- Rebuild the body from the filed recipe.
---@return boolean ok, string said
function RosterVerbs.Summon(npcId)
    if bad(npcId) then return false, 'no npcId' end
    -- Carried owns the lifecycle; only a row explicitly marked promoted enters clone preparation.
    local done, why = false, nil
    local okCall = pcall(function()
        -- `byPlayer`: this verb is only ever reached from a button or the web route, so it carries
        -- the one override Respawn honours -- rebuilding somebody who is lying on the ground.
        local ok, reason = require('npc/Rebuild').Respawn(npcId, { byPlayer = true })
        done, why = ok == true, reason
    end)
    if not okCall then return false, 'summon ' .. npcId .. ' threw' end
    if not done then
        return false, 'summon ' .. npcId .. ' FAILED -- ' .. tostring(why or 'Respawn gave no reason')
    end
    return true, 'summoned ' .. npcId
end

--- A body of them in front of V, standing -- a kept NPC, or anyone with a recipe: a sheet, or a
--- `Character.*` record the caller names as the id. Replaces a copy of ours already out.
---@return boolean ok, string said
function RosterVerbs.Bring(npcId)
    if bad(npcId) then return false, 'no npcId' end
    -- A KEPT NPC GOES THROUGH Respawn: it binds the new body to their npcId, so they come back as
    -- themselves -- a bare copy of a promoted body answers to nobody.
    local done, why = false, nil
    local okCall = pcall(function()
        if require('NCNNatives').IsCarried(npcId) then
            local ok, reason = require('npc/Rebuild').Respawn(npcId, { nearV = true, byPlayer = true })
            done, why = ok == true, reason
        else
            -- THE RECIPE BEFORE THE SPAWN LOWERCASES THE KEY: a record is case-sensitive, and it is the
            -- only recipe a roster row with no sheet has. Standing, and gone with the session -- the
            -- spawner's defaults recruit them and keep them across every load, which UNSUMMON cannot undo.
            local copy, reason = AIControl().SpawnCopyNearV(npcId, {
                spec = AIControl().RecipeFor(npcId), follow = false, keep = false })
            done, why = copy ~= nil, reason
        end
    end)
    if not okCall then return false, 'summon ' .. npcId .. ' to V threw' end
    if not done then
        return false, 'summon ' .. npcId .. ' to V FAILED -- ' .. tostring(why or 'the spawn gave no reason')
    end
    return true, 'summoned ' .. npcId .. ' beside V'
end

--- Order them to whatever the crosshair is on. `apply` is Actions.Apply, injected because requiring
--- it here would close a cycle through the action executors.
---@return boolean ok, string said
function RosterVerbs.GoToLookAt(npcId, apply)
    if bad(npcId) then return false, 'no npcId' end
    if type(apply) ~= 'function' then
        return false, 'go to look-at: applyAction not wired -- reload all mods'
    end

    -- SAY WHICH OF THE TWO IS MISSING: an empty crosshair and a streamed-out body both look like a
    -- button that does nothing.
    local body, known = bodyFor(npcId)
    if not known then return cannotLook(npcId) end
    if not body then
        return false, ('go to look-at: %s has no body in range -- nothing to order (summon them first)')
                      :format(npcId)
    end
    local dest
    pcall(function() dest = require('NCNNatives').CrosshairPoint() end)
    if not dest then
        return false, 'go to look-at: the crosshair is on nothing -- aim at a piece of ground and press again'
    end

    apply('move', body, true)   -- force: break them out of a workspot, as every debug button does
    return true, ('go to look-at: ordered %s'):format(npcId)
end

-- NOT `bodyFor`: its 60 m sweep is the kind of read that filters out a body on the ground.
local function memberBody(npcId)
    local ok, body = pcall(function() return Party().BodyOf(npcId) end)
    return ok and body or nil
end

--- DEBUG: put a member on the ground, so the hold and the stand-up are testable without a firefight.
---@return boolean ok, string said
function RosterVerbs.PutDown(npcId)
    if bad(npcId) then return false, 'no npcId' end
    local body = memberBody(npcId)
    if not body then return false, npcId .. ' has no body to put down' end
    local ok, why = require('NCNNatives').WriteDown(body)
    return ok, (ok and (npcId .. ' is down -- ') or (npcId .. ' not downed: ')) .. tostring(why)
end

--- Back on their feet. The follow upkeep re-commands them on its next pass; nothing to re-issue.
---@return boolean ok, string said
function RosterVerbs.GetUp(npcId)
    if bad(npcId) then return false, 'no npcId' end
    local body = memberBody(npcId)
    if not body then return false, npcId .. ' has no body to get up' end
    local ok, why = require('NCNNatives').WriteStandUp(body)
    if ok then return true, npcId .. ' is getting up -- cleared ' .. tostring(why) end
    -- NO EFFECT LEFT IS NOT THE SAME AS STANDING, and the message must not claim it is: measured
    -- 2026-09-15 00:20:52, Panam flat on the ground with every down effect already cleared. The
    -- refusal is right (a resurrect on a body with nothing on it is a free full heal); what it has
    -- to say is which of the two this is.
    if why == 'they were not down' then
        return false, npcId .. ': no down effect left to clear. If they are still on the ground the '
                            .. 'BODY is stuck, not the state -- Unsummon then Summon'
    end
    return false, npcId .. ' stayed down: ' .. tostring(why)
end

-- DEBUG SCAFFOLDING (gm-digest-native.md D3c): every condition the state guard reads, applied to one
-- member in turn, read natively and in Lua, and the gate asked -- so the guard is tested without a
-- firefight. No AndroidTurnOff: taking it off does not switch an android back on (vanilla applies
-- AndroidTurnOn), and `turnedOff` is a plain method read the first sweeps already proved.
local SWEEP = {
    { name = 'standing',            record = nil,                                    want = '' },
    { name = 'DefeatedWithRecover', record = 'BaseStatusEffect.DefeatedWithRecover', want = 'downed' },
    { name = 'Unconscious',         record = 'BaseStatusEffect.Unconscious',         want = 'downed' },
}
local SWEEP_SETTLE_S, SWEEP_RECOVER_S = 2.0, 4.0
local _sweeping = false
local _sweepGen = 0          -- bumped by a session end: a callback from an older sweep stops itself
local _sweepHooked = false

local function sweepTerms(t)
    local out = {}
    for _, k in ipairs({ 'dead', 'defeated', 'unconscious', 'turnedOff', 'spawnedDown' }) do
        out[#out + 1] = k .. '=' .. ((t[k] == nil) and '?' or tostring(t[k]))
    end
    return table.concat(out, ' ')
end

-- One case, read two ways: the native guard and the gate. Returns the summary word for it.
local function sweepRead(npcId, case)
    local body = memberBody(npcId)
    if not body then
        print(('[NCN][guard-sweep] %s: no body'):format(case.name))
        return 'NO BODY'
    end
    local eid = require('identity/Eid').Of(body)
    local guard, why, answer = require('NCNNatives').ReadGuard(eid)
    local okG, can, reason = pcall(require('NCNNatives').StateCan, npcId, 'Dialogue', eid)
    local nat = (type(answer) == 'table' and type(answer.terms) == 'table') and answer.terms or {}
    local misses = (type(answer) == 'table' and type(answer.misses) == 'table') and table.concat(answer.misses, '; ') or ''
    print(('[NCN][guard-sweep] %s: native guard=%s combat=%s %s%s | gate Dialogue=%s (%s)')
        :format(case.name, guard == nil and ('nil -- ' .. tostring(why)) or ('%q'):format(guard),
                tostring(type(answer) == 'table' and answer.combat), sweepTerms(nat),
                misses ~= '' and (' misses: ' .. misses) or '',
                okG and tostring(can) or 'threw', tostring(reason)))
    if case.want == nil then return 'report' end
    return (guard == case.want) and 'ok' or ('FAIL (native ' .. tostring(guard) .. ', want ' .. case.want .. ')')
end

--- DEBUG: run SWEEP on one member, one case every few seconds, and log a summary. Panel-only.
---@return boolean ok, string said
function RosterVerbs.GuardSweep(npcId)
    if bad(npcId) then return false, 'no npcId' end
    if _sweeping then return false, 'a guard sweep is already running' end
    if not memberBody(npcId) then return false, npcId .. ' has no body to sweep' end
    if not StatusEffectHelper then return false, 'StatusEffectHelper is nil' end
    local Cron = require('lib/Cron')
    local StandUp = require('NCNNatives').WriteStandUp
    local Lifecycle = require('Lifecycle')
    if not _sweepHooked then
        _sweepHooked = true
        -- A load or a quit mid-sweep: every pending step belongs to the world going away.
        Lifecycle.OnDeactivate(function() _sweepGen = _sweepGen + 1; _sweeping = false end)
    end
    _sweeping = true
    _sweepGen = _sweepGen + 1
    local gen = _sweepGen
    local results = {}
    local function stop(why)
        if gen == _sweepGen then _sweeping = false end
        print('[NCN][guard-sweep] STOPPED: ' .. why .. ' -- so far: ' .. table.concat(results, ', '))
    end
    -- Every timed step: dropped for an older sweep or a session that is not live, and a throw stops the
    -- sweep rather than leaving it "already running" until a restart (Cron halts a timer that throws).
    local function later(s, fn)
        Cron.After(s, function()
            if gen ~= _sweepGen then return end
            if not Lifecycle.IsActive() then stop('the session is not live'); return end
            local ok, err = pcall(fn)
            if not ok then stop('threw: ' .. tostring(err)) end
        end)
    end
    local function step(i)
        local case = SWEEP[i]
        if case == nil then
            _sweeping = false
            print('[NCN][guard-sweep] done: ' .. table.concat(results, ', '))
            return
        end
        if case.record then
            local body = memberBody(npcId)
            if not body then stop(npcId .. ' has no body to apply ' .. case.name .. ' to'); return end
            local okA, errA = pcall(function()
                return StatusEffectHelper.ApplyStatusEffect(body, TweakDBID.new(case.record))
            end)
            if not okA then print(('[NCN][guard-sweep] %s: apply threw: %s'):format(case.name, tostring(errA))) end
        end
        later(SWEEP_SETTLE_S, function()
            results[#results + 1] = case.name .. ' ' .. sweepRead(npcId, case)
            if case.record then
                local b = memberBody(npcId)
                if not b then
                    stop(('could not take %s off -- %s has no body now and may still carry it'):format(case.record, npcId))
                    return
                end
                local okR, errR = pcall(function()
                    return StatusEffectHelper.RemoveStatusEffect(b, TweakDBID.new(case.record))
                end)
                if not okR then print(('[NCN][guard-sweep] %s: remove threw: %s'):format(case.name, tostring(errR))) end
                local okP, _, said = pcall(StandUp, b)   -- the stand-up's own (ok, why); "not down" is fine here
                print(('[NCN][guard-sweep] %s: cleanup -- %s'):format(case.name, okP and tostring(said) or 'the stand-up threw'))
            end
            later(case.record and SWEEP_RECOVER_S or 0.1, function() step(i + 1) end)
        end)
    end
    step(1)
    return true, npcId .. ': guard sweep started (' .. #SWEEP .. ' cases, see [NCN][guard-sweep] in the log)'
end

--- Every verb, by the name a caller sends over the wire. The web route's allow-list.
RosterVerbs.BY_NAME = {
    unfollow   = RosterVerbs.Unfollow,
    unsummon   = RosterVerbs.Unsummon,
    dismiss    = RosterVerbs.Dismiss,
    summon     = RosterVerbs.Summon,
    bring      = RosterVerbs.Bring,
    gotolookat = RosterVerbs.GoToLookAt,
    -- `putdown` is DELIBERATELY ABSENT. It is scaffolding, the panel is its only door, and the web
    -- routes are CSRF-open -- putting a companion on the floor is an act, not a probe.
    getup      = RosterVerbs.GetUp,
}

return RosterVerbs
