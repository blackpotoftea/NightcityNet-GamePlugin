--[[
debug/Bridge.lua -- the render/game thread seam. THE rule this whole menu is built around.

CET's onDraw runs on the RENDER thread; executing game script functions there races the script VM
and has cost this project five wild-pointer CTDs. So:

  _live     the only data a panel may READ    -- sampled here, on the game thread, in Tick
  _pending  the only way a panel may ACT      -- a click queues a closure, Tick runs it next frame

Both are handed out as tables, by reference, so a panel writes `_pending[#_pending+1] = fn` exactly
as it did when this was one file. ResetLive therefore clears the queue IN PLACE -- replacing it
would leave every panel holding a dead table.
]]

local Bridge = {}

local Lifecycle   = require('Lifecycle')   -- IdleTick's gate; requires nothing under debug/
local Perf        = require('debug/Perf')  -- the sampler is ~20 reads in one row without this
local Bodies      = require('identity/Bodies')
local Eid         = require('identity/Eid')
local Party       = require('npc/Party')
local AnimTarget  = require('debug/AnimTarget')
local animTargetNpc = AnimTarget.animTargetNpc

local _NCN, _json, _AIControl
local _liftWhySaid = false

-- A delayed action: the facial graph needs real time to transition back to idle after ResetFacial,
-- and _pending only buys one frame. Generic because Tick is the only clock this menu has.
local _defer = nil
function Bridge.Defer(fn, seconds)
    _defer = { fn = fn, t = seconds }
end

-- ===================== game-thread tick (onUpdate) =====================
-- _live is the only data Draw may read; _pending is the only way Draw may cause
-- game calls. See the THREADING note in the file header.
local _live = {
    status   = nil,    -- decoded GetStatus table (or nil)
    quest    = '',     -- live quest line
    loc      = '?',    -- live location
    sceneTier = nil,   -- live scene tier int
    npcState = 'none', -- 'stale' | 'none' | 'ok' | 'err'
    npcName  = 'NPC',
    shownName = 'NPC', -- the label a panel shows: our name, else the game's
    aimed    = nil,    -- {eid, epoch, following, owner}: who V last aimed at, all Draw may know of them
    held     = {},     -- [key] = true for every key we hold a body for (the native registry)
    npcErr   = '',
    activity = nil,    -- NCN.ActivityOf table for the last-looked-at NPC

    -- VEHICLES. Sampled HERE, on the game thread, and never in Draw.
    --
    -- I first wrote the "Get in NEAREST car" panel to call Bodies.NearbyObjects() straight from Draw --
    -- which meant a full proximity scan, an IsA per entity, GetRecord and GetLocalizedText, EVERY
    -- FRAME, on the RENDER thread. That is the exact pattern that has already cost this project a
    -- class of wild-pointer CTDs (see the THREADING note in the file header): game calls from onDraw
    -- race the script VM. It also happens to be pure waste -- rescanning 30m of world at 60fps to
    -- render one line of text.
    --
    -- The rule was already written at the top of this block and I broke it within an hour. It is
    -- restated here because the next person to add a panel will be tempted the same way.
    car      = nil,    -- eid of the nearest vehicle; Draw passes it to _pending
    carName  = nil,
    carDist  = nil,
    vInCar   = false,  -- is V sitting in a car?
    npcInCar = false,  -- is the looked-at NPC sitting in a car?
    -- THE LIFT, the DLL's (lift-ride-native.md). `vInLift` nil = the ride could not be read, which the panel
    -- says rather than drawing a confident false.
    vInLift     = nil,
    liftMoving  = false,
    liftRiders  = {},    -- npcId -> phase, for whoever is mounted right now
    liftEnabled = nil,
    animTarget = 'nobody',   -- which NPC the animation buttons resolve to, for the panel to show
    animTargetId = nil,      -- ...their npcId, so Draw can key a routine without resolving a body

    -- SAMPLED WITHOUT A SESSION, unlike everything above it. See IdleTick.
    redfs = nil,       -- NCN.DepotStatus() string, or nil until the first sample lands
    animTargetLive = false,  -- ...and whether there is a body at all, so Draw can say "nobody"
    -- HOW MANY SEATS, and how many are free. Sampled here because SeatInfo probes HasSlot /
    -- IsSlotOccupied per seat -- four game calls a car, which is fine at 4Hz and is exactly the
    -- kind of thing that must never run from Draw.
    seatSummary   = nil,   -- the car V is in ("4 seats (3 passenger), 2 free")
    seatFree      = 0,     -- free seats in that car; drives the "will everyone fit" line
    nearSeatSummary = nil, -- ...and the same for the nearest car in the world

    -- V's eddies. Sampled on the GAME thread (GetItemQuantity is a game call); Draw only reads it.
    money    = 0,

    -- WHO IS WITH V. A decoded copy of the native roster (cet/npc/Party.lua), sampled on the game
    -- thread for the same reason the cars above are: PartyList crosses the RTTI boundary and
    -- decodes JSON, and Draw is the render thread.
    party    = {},

    -- IS THE GAME IN A MENU. Drives the rescue button below: when our text box strands a modal
    -- state the player has no cursor and no key that works, and this panel is all they have left.
    inMenu    = false,
    inputDiag = nil,   -- reds-side text-box state, sampled only while inMenu (it is the suspect)

    -- THE STUDIO AND THE SHOOT, the DLL's (studio-native.md): NCN.ReadStudio's record ({why} when it could not
    -- be read) and NCN.ReadShoot's {busy, keepUp}. The Call, Eyes, Phone and Vision panels draw from these.
    studio = {},
    shoot  = {},
}
local _pending   = {}    -- queued zero-arg closures from Draw clicks
local _liveClock = 999   -- start high so the first Tick refreshes immediately
local LIVE_REFRESH = 0.25

-- The no-session sampler's clock and its post-teardown hold. DECLARED HERE, above ResetLive, because
-- ResetLive arms the hold and a local declared further down would silently be a global there.
-- Reasoning for both: Bridge.IdleTick, at the bottom of this file.
local _idleClock = 999
local _idleHold  = 0.0
local _everActive = false   -- has Lifecycle ever come up this launch? see IdleTick
local _noNatives  = false   -- last sample found no DLL; back off, see IdleTick
local IDLE_REFRESH = 1.0
local IDLE_REFRESH_NO_DLL = 5.0
local IDLE_HOLD_AFTER_RESET = 3.0
-- Seats are sampled on their own, SLOWER clock -- see _refreshVehicles. A dozen game calls per car
-- is the heaviest thing in this sampler and the answer changes on a human timescale, not a frame's.
-- Its own clock, not SLOW_REFRESH's, though both are 1s: this one only advances on a refresh that
-- got past _refreshVehicles' early return, so retuning one does not move the other.
local SEAT_REFRESH = 1.0
local _seatClock = 999

-- SAME ARGUMENT AS THE SEATS, applied to its neighbours: a district name and the nearest parked car
-- do not change between frames. ReadLocation walks the district stack and localizes every parent;
-- the car is a 30 m proximity scan. Both were on the 4 Hz clock for no reason.
local SLOW_REFRESH = 1.0
local _slowClock   = 999
-- _slowCar is an EID, never a handle (hazard 5); ResetLive clears it with the world.
local _slowLoc, _slowCar, _slowCarName, _slowCarDist = nil, nil, nil, nil
local _seatLast, _seatLastNear, _seatLastFree = nil, nil, 0
local _followThrewSaid = false

local function _refreshStudio()
    if not _NCN then return end
    local s, why = _NCN.ReadStudio()
    _live.studio = s or { why = why }
    local sh, shWhy = _NCN.ReadShoot()
    _live.shoot = sh or { why = shWhy }
end

local function _refreshLive()
    -- The keys we hold a body for, as a set: the registry is native, and Draw may not call it.
    local held = {}
    if _NCN and _NCN.HeldKeys then
        for _, k in ipairs((_NCN.HeldKeys())) do held[k] = true end
    end
    _live.held = held
    Perf.Begin('dbg:status')
    if _NCN and _NCN.GetStatus and _json then
        local raw = _NCN.GetStatus()
        if type(raw) == 'string' and raw ~= '' then
            local okd, s = pcall(_json.decode, raw)
            _live.status = (okd and type(s) == 'table') and s or nil
        else
            _live.status = nil
        end
    end
    if _NCN then
        if _NCN.CurrentQuest then
            local okq, q, known = pcall(_NCN.CurrentQuest)
            -- '?' is a journal that would not read; '' is nothing tracked.
            _live.quest = (okq and known ~= false and type(q) == 'string') and q or '?'
        end
        -- Held between slow ticks rather than blanked: a location that flickers to '?' three
        -- refreshes in four is worse than one a second old.
        if _NCN.ReadLocation then
            if _slowClock >= SLOW_REFRESH then
                Perf.Begin('dbg:place')
                local loc = _NCN.ReadLocation()
                _slowLoc = (type(loc) == 'table' and type(loc.line) == 'string' and loc.line ~= '') and loc.line or '?'
                Perf.End('dbg:place')
            end
            _live.loc = _slowLoc
        end
        if _NCN.SceneTier then
            local okt, tier = pcall(_NCN.SceneTier)
            _live.sceneTier = okt and tier or nil
        end
    end
    -- IS THE GAME STUCK IN A MENU? Sampled here because it gates the rescue button, and because
    -- when it matters this panel is the only UI the player can still reach. Above the NPC
    -- early-return: being stuck is precisely when there is no NPC target to refresh.
    local okm2, inMenu = pcall(function()
        local defs = Game.GetAllBlackboardDefs()
        return Game.GetBlackboardSystem():Get(defs.UI_System):GetBool(defs.UI_System.IsInMenu)
    end)
    _live.inMenu = okm2 and inMenu == true
    if _live.inMenu and _NCN and _NCN.ReadInputBox then
        local box, why = _NCN.ReadInputBox()
        _live.inputDiag = box and tostring(box.diag or '') or ('the chat box will not read -- ' .. tostring(why))
    else
        _live.inputDiag = nil
    end

    -- V's balance. Independent of any NPC target, so it lives ABOVE the NPC early-return below --
    -- putting it after would silently freeze the balance the moment V stops looking at an NPC.
    if _NCN and _NCN.GetMoney then
        local okm, m = pcall(_NCN.GetMoney)
        _live.money = (okm and type(m) == 'number') and m or _live.money
    end
    -- Closed BEFORE the two early returns below, or a return leaks the region and the next End
    -- charges the following refresh for this one.
    Perf.End('dbg:status')
    if not (_NCN and _NCN.LastAimed and _NCN.ActivityOf) then
        _live.npcState, _live.aimed = 'stale', nil
        return
    end
    local aimed = _NCN.LastAimed()
    local npc = require('identity/Bodies').OfAimed(aimed)
    if not IsDefined(npc) then
        _live.npcState, _live.activity, _live.aimed = 'none', nil, nil
        return
    end
    -- Draw's whole view of the target: it may not resolve a body or ask the engine (render thread).
    local okF, fol = false, 'AIControl not wired'
    if _AIControl and _AIControl.IsFollower then okF, fol = pcall(_AIControl.IsFollower, npc) end
    if not okF and not _followThrewSaid then
        _followThrewSaid = true
        print('[NCN][dbg] the aimed NPC\'s follow flag is unreadable: ' .. tostring(fol) .. ' (said once)')
    end
    aimed.following = okF and fol == true
    local owner, kind
    if _NCN and _NCN.BodyOwner then owner, kind = _NCN.BodyOwner(aimed.eid) end
    aimed.owner = kind == 'copy' and owner or nil   -- the carried person this body is, for Draw
    _live.aimed = aimed

    Perf.Begin('dbg:npc')
    local okA, a = pcall(_NCN.ActivityOf, npc)
    if okA and type(a) == 'table' then
        _live.npcState, _live.activity = 'ok', a
    else
        _live.npcState, _live.npcErr, _live.activity = 'err', tostring(a), nil
    end
    -- TWO NAMES, SAMPLED TOGETHER, because they disagree and the panel is where that has to be visible.
    --
    -- npcName is the GAME's: GetTweakDBFullDisplayName, shared by every body drawing the record and
    -- observed to change under a stable key. It is diagnostic only -- the panel is the one place it is
    -- allowed to be shown, and no other surface may use it.
    --
    -- ourName is what everything else uses (NCN.NameOf, keyed on the npcId the memory is filed under).
    -- Read on the game thread with the rest of the sample, never per-frame from Draw: this is a TweakDB
    -- + localisation lookup, and the panel header above says why that must not happen in Draw.
    local okN, n = pcall(function() return tostring(npc:GetTweakDBFullDisplayName(true)) end)
    _live.npcName = (okN and n and n ~= '' and n ~= 'nil') and n or 'NPC'

    -- The FALSE form as well. With no fallback, empty means "the engine has never named this body" --
    -- the measurement that decides whether a person-shaped label like "Siena Hunt" is this body's own
    -- name or a tag shared by hundreds. Nothing in CDPR's scripts answers it: the native has no script
    -- body, so it can only be read off a live body.
    local okB, b = pcall(function() return tostring(npc:GetTweakDBFullDisplayName(false)) end)
    _live.npcNameNoFallback = (okB and b and b ~= 'nil') and b or ''

    _live.ourName, _live.ourNameSrc = '', ''
    local okId, id = pcall(_NCN.NpcIdOf, npc)
    if okId and type(id) == 'string' and id ~= '' then
        _live.npcId = id
        local okO, nm, src = pcall(function() return _NCN.NameOf(id, npc) end)
        if okO and type(nm) == 'string' then _live.ourName, _live.ourNameSrc = nm, tostring(src or '') end
    end
    -- What a panel labels them with: our name, the game's only when we have none (a spawned copy's is random).
    _live.shownName = (_live.ourName ~= '') and _live.ourName or _live.npcName
    Perf.End('dbg:npc')
end

-- One line of a car's seats for the panel: the count, what is free, and which read answered.
local function seatLine(r, why)
    if not r then return 'seats not read: ' .. tostring(why) end
    local total = tonumber(r.total) or 0
    if total == 0 then return 'no seats found (is this a vehicle?)' end
    return ('%d seat%s, %d free [%s]'):format(total, total == 1 and '' or 's', tonumber(r.free) or 0, tostring(r.via))
end

local function _refreshVehicles()
    _live.car, _live.carName, _live.carDist = nil, nil, nil
    _live.vInCar, _live.npcInCar = false, false
    _live.seatSummary, _live.nearSeatSummary, _live.seatFree = nil, nil, 0
    _live.party = {}   -- reset with the rest, so an early return below cannot leave a stale roster
    _live.animTarget = 'nobody'
    _live.vInLift, _live.liftMoving, _live.liftRiders, _live.liftEnabled = nil, false, {}, nil

    if not _AIControl then return end
    local N = _NCN or require('NCNNatives')

    Perf.Begin('dbg:veh')
    -- 1 Hz, not 4: this is a 30 m proximity scan and the answer is "the nearest parked car". An eid,
    -- never a handle: ResetLive drops it on every session boundary, and the DLL finds the car itself.
    if _slowClock >= SLOW_REFRESH then
        Perf.Begin('dbg:veh:scan')
        local r = N.NearbyVehicles(30.0, 0, 0, '')
        local near = type(r) == 'table' and type(r.nearest) == 'table' and r.nearest or nil
        if near and near.eid ~= nil then
            _slowCar, _slowCarName, _slowCarDist = tostring(near.eid), near.name, near.distanceM
        else
            _slowCar, _slowCarName, _slowCarDist = nil, nil, nil
        end
        Perf.End('dbg:veh:scan')
    end
    _live.car, _live.carName, _live.carDist = _slowCar, _slowCarName, _slowCarDist

    local vMount = N.ReadMount('')
    local vCar = vMount and vMount.car or ''
    _live.vInCar = vMount ~= nil and vMount.mounted == true

    -- SEAT COUNTS ARE THE EXPENSIVE SAMPLE, so they do NOT run at the panel's 4Hz: occupancy and
    -- reservation PER SEAT is roughly a dozen game calls a car, and seats change on a human timescale.
    _seatClock = _seatClock + LIVE_REFRESH
    if _seatClock >= SEAT_REFRESH then
        _seatClock = 0
        if _live.car then _live.nearSeatSummary = seatLine(N.ReadSeats(_live.car)) end
        if vCar ~= '' then
            local r, why = N.ReadSeats(vCar)
            _live.seatSummary = seatLine(r, why)
            _live.seatFree    = r and tonumber(r.free) or 0
        end
    else
        -- Keep the last sample rather than blanking: the reset at the top cleared them, and a value
        -- that flickers to '?' eleven frames out of twelve is worse than one a second old.
        _live.seatSummary, _live.nearSeatSummary, _live.seatFree = _seatLast, _seatLastNear, _seatLastFree
    end
    _seatLast, _seatLastNear, _seatLastFree = _live.seatSummary, _live.nearSeatSummary, _live.seatFree

    local npc = Bodies.LastAimed()
    if IsDefined(npc) then
        local m = N.ReadMount(Eid.Of(npc))
        _live.npcInCar = m ~= nil and m.mounted == true
    end

    -- THE LIFT, sampled here because it is a native read and Draw is the render thread.
    local ride, rideWhy = (_NCN or require('NCNNatives')).ReadLiftRide()
    if ride then
        _live.vInLift, _live.liftMoving = ride.inside == true, ride.moving == true
        _live.liftRiders  = type(ride.riders) == 'table' and ride.riders or {}
        _live.liftEnabled = ride.enabled == true
    elseif not _liftWhySaid then
        _liftWhySaid = true
        print('[NCN][lift] the ride will not read -- ' .. tostring(rideWhy) .. ' (said once)')
    end

    -- WHO IS WITH V, from the one place that knows. Not re-derived from the world: a member who is
    -- streamed out is still a member, and no scan can see them.
    -- WHICH NPC the animation buttons would hit, resolved here so Draw can SAY so. A control whose
    -- target is invisible is how "the buttons do nothing" gets reported instead of "they are aimed
    -- at somebody else".
    --
    -- THE ID AND WHETHER THERE IS A BODY, not only the label. animTargetNpc is game-thread only --
    -- Party.List, a BodyOf per member, then FindEntityByID -- and Anim's Routines section called it
    -- straight from Draw. Draw now reads these three and holds no handle.
    local okA, aName, aId, aLive = pcall(function()
        local n, w = animTargetNpc()
        local id
        if IsDefined(n) then pcall(function() id = Party.NpcIdOf(n) end) end
        return w, id, IsDefined(n)
    end)
    _live.animTarget   = (okA and type(aName) == 'string') and aName or 'nobody'
    _live.animTargetId = (okA and type(aId) == 'string' and aId ~= '') and aId or nil
    _live.animTargetLive = (okA and aLive) == true

    Perf.Begin('dbg:party')
    local okP, roster = pcall(Party.List)
    roster = (okP and type(roster) == 'table') and roster or {}

    -- ...and HOW FAR, keyed by npcId. ONE FindEntityByID per member -- the cost is the party, not
    -- the crowd, which is the only reason this is allowed on a 4Hz clock at all (CET Lua is on the
    -- game thread). Skipped entirely when nobody is following. Absent from the result = the entity
    -- does not exist = no distance shown; a stale number would read as a live one.
    if #roster > 0 then
        local okD, dists = pcall(_AIControl.FollowerDistances)
        dists = (okD and type(dists) == 'table') and dists or {}
        for _, m in ipairs(roster) do
            m.distM = dists[m.npcId]
        end
    end

    for _, m in ipairs(roster) do
        -- The STORED condition, written on the status-effect edge: a native lookup, no handle at
        -- 4Hz. Absent stays absent rather than becoming a `?` on every row -- the store only holds a
        -- condition for somebody an edge has fired on, so most members have none and never will.
        m.down = nil
        local okC, s = pcall(_NCN.StateSummary, m.npcId)
        local c = (okC and type(s) == 'table') and s.condition or nil
        if type(c) == 'table' and c.downed == true then
            local term = (c.defeated and 'defeated') or (c.unconscious and 'unconscious')
                         or (c.dead and 'dead') or (c.turnedOff and 'turned off') or 'down'
            m.down = term
        end
    end

    _live.party = roster
    Perf.End('dbg:party')
    Perf.End('dbg:veh')
end
-- Called from init.lua's OnLoadData: drop everything that may reference the
-- old session (NPC handles in the activity cache, queued button closures).
function Bridge.ResetLive()
    for i = #_pending, 1, -1 do _pending[i] = nil end
    _defer = nil
    _live.status, _live.activity = nil, nil
    _live.npcState, _live.npcName, _live.shownName, _live.aimed = 'none', 'NPC', 'NPC', nil
    _live.held = {}
    _live.quest, _live.loc, _live.sceneTier = '', '?', nil
    _live.party = {}
    _live.studio, _live.shoot = {}, {}
    -- THE CAR TOO, and the slow cache behind it: ids repeat across saves, so an eid from the world we
    -- left would name somebody else's car. 999 forces a rescan on the next refresh rather than a hold.
    _live.car, _live.carName, _live.carDist = nil, nil, nil
    _slowCar, _slowCarName, _slowCarDist = nil, nil, nil
    _slowLoc, _slowClock = nil, 999
    _live.nearSeatSummary = nil
    _liveClock = 999
    -- NOT _live.redfs. Everything else here is about the world we are leaving; the depot is a fact
    -- about the INSTALL and outlives every session, so clearing it would blank the row on each load
    -- for no reason -- and IdleTick, which refills it, is the one sampler that keeps running.
    --
    -- BUT PARK THAT SAMPLER. This runs on every deactivation, which is the exact window in which the
    -- script VM is being rebuilt and any call through it is unsafe. IdleTick is the one thing still
    -- ticking then, so this is where it is told to wait.
    _idleHold = IDLE_HOLD_AFTER_RESET
end

-- Overlay visibility, pushed from init.lua's onOverlayOpen/Close. The live
-- cache only refreshes while the overlay is actually open -- no point paying
-- ~20 game calls 4x/s for a window nobody is looking at.
local _overlayOpen = false
function Bridge.SetOverlayOpen(b)
    _overlayOpen = (b == true)
    if _overlayOpen then _liveClock = 999 end  -- refresh immediately on open
end
-- Called from init.lua's onUpdate handler (game thread, only while gameplay is
-- settled -- see the _dlgArmed gate there). Drains one queued button action per
-- frame and refreshes the live cache a few times per second.
function Bridge.Tick(delta, visible)
    if #_pending > 0 then
        local act = table.remove(_pending, 1)
        local ok, err = pcall(act)
        if not ok then print('[NCN] debug action failed: ' .. tostring(err)) end
    end
    -- Time-delayed action (emotion reset -> apply). _pending only buys ONE frame, and the facial
    -- graph needs real time to transition back to idle after ResetFacial -- an apply that lands a
    -- frame later is swallowed while it is still in the old state.
    if _defer then
        _defer.t = _defer.t - (tonumber(delta) or 0)
        if _defer.t <= 0 then
            local fn = _defer.fn
            _defer = nil
            local ok, err = pcall(fn)
            if not ok then print('[NCN][emo] deferred apply failed: ' .. tostring(err)) end
        end
    end
    if not (_overlayOpen and visible) then return end
    _liveClock = _liveClock + (tonumber(delta) or 0)
    if _liveClock >= LIVE_REFRESH then
        _liveClock = 0
        -- Advanced BEFORE both, reset AFTER both: the two samplers each read it, so resetting
        -- inside either would leave the other on last second's answer forever.
        _slowClock = _slowClock + LIVE_REFRESH
        pcall(_refreshLive)
        pcall(_refreshVehicles)   -- game thread. Draw reads _live.car and NEVER scans for itself.
        local okS, errS = pcall(_refreshStudio)
        if not okS then print('[NCN] debug studio read failed: ' .. tostring(errS)) end
        if _slowClock >= SLOW_REFRESH then _slowClock = 0 end
    end
end

-- ===================== the no-session tick =====================
-- THE ONE THING Bridge.Tick CANNOT DO: run when there is no session.
--
-- Everything above assumes a loaded game, so init.lua calls Bridge.Tick BELOW its `if not active`
-- gate -- correctly, because the queue it drains runs buttons that touch NPCs, and that gate is what
-- four minidumps bought. But RedFS mounts the archives and fills its path cache at the MAIN MENU,
-- before any session exists, and that is a job that can run for minutes. The one row written to
-- report it sat behind that gate, so it read "reading..." for the whole window it existed for and
-- said "idle" by the time anyone could see it.
--
-- WHAT MAY GO IN HERE, and the bar is high: a read that touches no game object, no entity handle and
-- no engine system -- so a session boundary cannot make its answer stale or its handle dangling.
-- NCN.DepotStatus qualifies because it reads RedFS and our own DLL statics and nothing else. If you
-- are tempted to add something that resolves an entity, it belongs in _refreshLive instead, and the
-- reason is hazard 5 in AGENTS.md, not taste.
-- GATED ON LIFECYCLE, NOT A TIMER. Safe to call when it has never activated (the boot main menu,
-- where the build runs) or while it is active; never in between, which is a load or a quit -- the
-- window where the script VM is rebuilt and any call through it is a wild indirect call. A 3s hold
-- was the first attempt and a save load is 20-60s, so it sampled tens of times inside that window.
--
-- No `visible` parameter, unlike Tick: what reads this draws without the overlay.
function Bridge.IdleTick(delta)
    local dt = tonumber(delta) or 0
    if Lifecycle.IsActive() then
        _everActive = true
    elseif _everActive then
        return   -- was active, is NOT: a transition. Nothing may cross the VM here.
    end
    if _idleHold > 0 then
        _idleHold = _idleHold - dt
        return
    end
    _idleClock = _idleClock + dt
    -- SLOWER WITH NO DLL: guard() re-scans ~290 native names whenever they are missing, so a broken
    -- install would pay that sweep every second. A working one latches and never reaches it.
    if _idleClock < (_noNatives and IDLE_REFRESH_NO_DLL or IDLE_REFRESH) then return end
    _idleClock = 0
    -- Named failures, never nil: NCN.DepotStatus tells "no DLL" from "not registered" from "threw",
    -- and a row that silently goes blank is the thing this whole block exists to stop.
    local ok, st = pcall(function() return _NCN and _NCN.DepotStatus() end)
    if ok and type(st) == 'string' and st ~= '' then
        _live.redfs = st
        _noNatives = false
    elseif not ok then
        _live.redfs = 'status call threw: ' .. tostring(st)
        _noNatives = false
    else
        _live.redfs = 'no natives (DLL missing, or not loaded yet)'
        _noNatives = true
    end
end

Bridge.live, Bridge.pending = _live, _pending
Bridge.Refresh = _refreshLive
-- After a click's write: the next frame draws what the DLL now says, not the 0.25 s old record.
Bridge.RefreshStudio = _refreshStudio

function Bridge.Init(d)
    _NCN, _json = d.NCN, d.json
    _AIControl = d.AIControl
    AnimTarget.Init(d)
end

return Bridge
