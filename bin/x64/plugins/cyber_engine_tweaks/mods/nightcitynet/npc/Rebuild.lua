--[[
npc/Rebuild.lua -- the body work for the people V carries, acting on what the DLL decides
(docs/design/carried-to-native.md §5b C5). It decides nothing: whether somebody is rebuilt, where, and
following or riding is NCN_PlanCarriedRespawn's; what a load does is NCN_RehydrateCarried's, which
answers with `carried` events. This spawns, seats and hands the events to their owners; the release is
NCN.ReleaseCarried.
]]

local NCN     = require('NCNNatives')
local Eid     = require('identity/Eid')
local Bodies  = require('identity/Bodies')

local Rebuild = {}

local function AI() return require('npc/AIControl') end

-- A slow load outlasts the spawn poll before the body attaches (measured 2026-09-28 19:17): re-ask by
-- id, never by handle (hazard 5), until it takes; a new world ends it. A rider is reseated after.
local REJOIN_EVERY_S, REJOIN_FOR_S = 2.0, 30.0
local _rejoin = {}   -- npcId -> the retry timer

-- Every body of theirs around V, said before a rebuild adds one -- at one body too, so "none" and "never ran" differ.
local function sayBodies(npcId)
    local bodies, why = NCN.ReadBodiesFor(npcId)
    if bodies == nil then print('[NCN][dup] ' .. npcId .. ': bodies not read -- ' .. tostring(why)) return end
    local parts = {}
    for _, b in ipairs(bodies) do
        parts[#parts + 1] = ('%s(eid=%s%s)'):format(b.src, tostring(b.eid), b.distM and (', %.0fm'):format(b.distM) or '')
    end
    print(('[NCN][dup] %s: %d %s before the rebuild %s'):format(npcId, #bodies, #bodies == 1 and 'body' or 'bodies',
                                                                table.concat(parts, '  ')))
end

local function stopJoining(npcId)
    if _rejoin[npcId] ~= nil then require('lib/Cron').Halt(_rejoin[npcId]) end
    _rejoin[npcId] = nil
end

local function keepJoining(npcId, seat)
    stopJoining(npcId)
    local Cron = require('lib/Cron')
    local epoch, waited, joined = Bodies.Epoch(), 0.0, false
    local function done() stopJoining(npcId) end
    _rejoin[npcId] = Cron.Every(REJOIN_EVERY_S, function()
        waited = waited + REJOIN_EVERY_S
        if Bodies.Epoch() ~= epoch then return done() end
        local body
        local okB, errB = pcall(function()
            local id = AI().GetCopyId(npcId)
            if id ~= nil then body = Game.FindEntityByID(id) end
        end)
        if not okB then print('[NCN][carried] ' .. npcId .. ': body lookup threw -- ' .. tostring(errB)) end
        if not joined then
            if require('npc/Party').Is(npcId) then
                joined = true
            elseif IsDefined(body) then
                local okM, res = pcall(AI().MakeFollower, body)
                joined = okM and res == true
                if joined then
                    print(('[NCN][carried] %s joined the party %.0fs after the spawn gave up -- the load '
                           .. 'had not settled'):format(npcId, waited))
                end
            end
        end
        if joined then
            if not seat then return done() end
            if not IsDefined(body) then return end
            local okS, seated = pcall(seat, body)
            if not okS then print('[NCN][carried] ' .. npcId .. ': reseating threw -- ' .. tostring(seated)) end
            if not okS or seated == true then return done() end
        end
        if waited >= REJOIN_FOR_S then
            done()
            print(('[NCN][carried] %s: %s in %.0fs -- Summon from the panel'):format(npcId,
                  joined and 'joined but never got back in the car' or 'the body never became a follower',
                  REJOIN_FOR_S))
        end
    end)
end

--- Rebuild one carried person (was Carried.Respawn). opts { fromLoad, nearV ("summon to V"),
--- byPlayer (the player asked by name: overrides the downed refusal, nothing else) }.
---@return boolean ok, string|nil why
function Rebuild.Respawn(npcId, opts)
    if type(npcId) ~= 'string' or npcId == '' then return false, 'no npcId' end
    npcId = npcId:lower()
    opts = opts or {}
    local plan, pwhy = NCN.PlanCarriedRespawn(npcId, {
        fromLoad = opts.fromLoad == true, nearV = opts.nearV == true, byPlayer = opts.byPlayer == true })
    if not plan then
        print('[NCN][carried] ' .. npcId .. ': NOT rebuilt -- ' .. tostring(pwhy))
        return false, pwhy
    end
    if plan.ok ~= true then
        print('[NCN][carried] ' .. npcId .. ': NOT rebuilt -- ' .. tostring(plan.why))
        return false, plan.why
    end
    sayBodies(npcId)
    stopJoining(npcId)   -- a rebuild replaces the copy an earlier retry was asking for

    -- A kept cast member's shipped record; a promoted person's clone, re-minted if a relaunch dropped it.
    local spec = plan.recipe
    if not spec then
        local why
        spec, why = NCN.CopySpec(npcId)
        if not spec then print('[NCN][carried] ' .. npcId .. ': no promoted recipe -- ' .. tostring(why)) end
    end
    if not spec then return false, 'their row has no spawn recipe' end

    local AIControl = AI()
    local rideSeat, seatWaits = plan.rode and (plan.seat or '') or '', 0
    local seatThem = plan.rode and function(entity)
        local vMount = NCN.ReadMount('')
        local vehicle = vMount and vMount.car or ''
        if vehicle == '' then
            -- V's car streams in behind the load screen too; only a loaded world's absence counts.
            local loaded, known = require('Lifecycle').IsLoaded()
            if not loaded and known then return false end
            seatWaits = seatWaits + 1
            if seatWaits < 8 then return false end
            print('[NCN][carried] ' .. npcId .. ': V has no vehicle to restore their seat in')
            return true
        end
        local driving = false
        if rideSeat ~= '' then
            local info = NCN.ReadSeats(vehicle)
            driving = info ~= nil and info.driver ~= '' and info.driver == rideSeat
        end
        -- The seat comes back; the drive ORDER does not -- nothing co-saves where they were going.
        if driving then
            print('[NCN][carried] ' .. npcId .. ': back at the wheel, but the drive order did not '
                  .. 'survive the save -- they will sit until told where to go')
        end
        local r, why = NCN.EnterCar(Eid.Of(entity), vehicle, driving, rideSeat, true, false)
        if not (type(r) == 'table' and r.ok == true) then
            print('[NCN][carried] ' .. npcId .. ': not back in their seat -- ' .. tostring(r and r.why or why))
        end
        return type(r) == 'table' and r.ok == true
    end or nil

    local at = type(plan.at) == 'table'
               and { pos = { x = plan.at.x, y = plan.at.y, z = plan.at.z }, rot = plan.at.rot } or nil
    local copyId = AIControl.SpawnCopyNearV(npcId, {
        spec = spec, at = at, follow = plan.follow == true, dist = 2.0, onSpawned = seatThem,
        onFailed = plan.follow == true and function(why)
            if type(why) == 'string' and why:find('MakeFollower', 1, true) then keepJoining(npcId, seatThem) end
        end or nil,
    })
    if not copyId then
        print('[NCN][carried] ' .. npcId .. ': could not respawn')
        return false, 'the spawn was refused'
    end
    if plan.rode then NCN.WriteCarriedSeatUsed(npcId, true) end
    if not AI().BindCopy(Eid.Norm(copyId.hash), npcId, false) then
        print('[NCN][carried] ' .. npcId .. ': respawned but could not bind the new body')
    end
    local where = at and string.format('(%.1f, %.1f, %.1f)', at.pos.x, at.pos.y, at.pos.z)
                  or (plan.rode and 'beside V for their saved ride' or 'beside V')
    print(('[NCN][carried] %s respawned %s -- %s'):format(npcId, where, plan.follow and 'following' or 'standing'))
    return true
end

-- STOPPING CARRYING SOMEBODY is the DLL's: NCN.ReleaseCarried(npcId, { bodyGone }) (promote-native.md §5 4d-2).

-- A LOAD is the DLL's: NCN.ArmRehydrate, from init.lua's OnActivate, once V is placed; `carried` events follow.

--- The `carried` event: one to rebuild, a waiter to hold, or somebody who gave up waiting.
function Rebuild.OnEvent(ev)
    if type(ev) ~= 'table' or type(ev.npcId) ~= 'string' or ev.npcId == '' then return end
    -- From a world we have left: acting on it would rebuild or release this save's row under the same id.
    local now = type(NCN.SessionEpoch) == 'function' and NCN.SessionEpoch() or nil
    if type(ev.epoch) == 'number' and now ~= nil and ev.epoch ~= now then
        print(('[NCN][carried] %s: a %s from the last world is dropped'):format(ev.npcId, tostring(ev.kind)))
        return
    end
    if ev.kind == 'respawn' then
        local ok, err = pcall(Rebuild.Respawn, ev.npcId, { fromLoad = ev.fromLoad == true, nearV = ev.nearV == true })
        if not ok then print('[NCN][carried] rebuild threw -- ' .. tostring(err)) end
    elseif ev.kind == 'wait' then
        require('npc/Party').OnCarriedWait(ev)
    elseif ev.kind == 'gaveup' then
        require('npc/Party').OnCarriedGaveUp(ev)
    end
end

return Rebuild
