--[[
identity/Bodies.lua — a reference to a live body that CANNOT outlive its session.

WHY THIS EXISTS
  A CET entity handle is only meaningful inside the world that made it. Store one in a Lua table,
  load a different save, and the next tick reads freed memory -- and `IsDefined` does not save you:
  it answers "is this slot occupied", not "is this the body I stored". A deleted entity's slot is
  reused, so the check passes and hands back somebody else's memory (anim/AnimDouble.lua:236,
  written from a real crash).

  Four minidumps on 2026-08-04 were that, all at the same engine call site -- an object resolving its
  own persistent state through a GameInstance pointer that had already been freed. Two of them were
  traced to the exact tick: `AIControl.TickGaze` at 18:12:59 (frame 1 after the gate reopened) and
  `AIControl.TickAttention` at 18:26:50 (frame 6, its first 4 Hz pass). Different tables, one bug.

  Before this module the rule "a table may not outlive the world its handles came from" was enforced
  by ~20 hand-written clears in init.lua's OnDeactivate, and every new per-body cache had to remember
  to join that list. Nothing checked. The crash was always the one nobody added.

THE RULE, and it is the whole design
  A ref carries the EPOCH it was minted in. `Get` compares epochs BEFORE it touches the engine, so a
  ref from a previous session resolves to nil without a single native read -- safe in any state,
  including mid-teardown. The epoch is bumped in exactly one place: Lifecycle's deactivate, which
  already owns every transition entrance (OnClean / OnLoadData / OnEnd).

  That also answers the half a clear cannot: entity ids REPEAT across saves, so a table that is
  cleared and refilled can still be re-keyed to a different person. An epoch-stamped ref cannot.

  Clears do not disappear, they stop being load-bearing. A per-body table nobody remembered to clear
  now holds refs that no longer resolve -- a small leak the next clear reclaims, not a CTD.

WHAT A CALLER MAY HOLD
  The ref. Never the handle: `Bodies.Get` is the only thing that hands one out, and what it hands out
  is good for the CURRENT FRAME. Same rule the Observe hooks already follow.

PURE enough for cet/tests: `IsDefined` is consulted only when the CET global exists, exactly as
identity/Eid.lua does, so a plain table stands in for a body.
]]

local Eid = require('identity/Eid')
local Perf = require('debug/Perf')   -- counts Get: what a lookup-at-use would cost (bodies-by-id.md §7 P3)

local Bodies = {}

-- Starts at 1, not 0: `ref.epoch ~= _epoch` must fail for a table that was never stamped at all
-- (a hand-built { eid = ... } with no epoch reads as nil, and nil ~= 1).
local _epoch = 1

-- id -> the body in the world NOW, or nil (init.lua installs Game.FindEntityByID). With one, a ref holds
-- the EntityID and never the handle: a handle we keep is what kept a deleted body resolving
-- (docs/design/bodies-by-id.md §2, measured 2026-10-01). Without one -- the headless tests -- refs keep
-- the handle they were minted from, as before.
local _find, _idOf = nil, nil
local _findThrew = false

--- The session counter. Anything minted under a different value is dead.
function Bodies.Epoch() return _epoch end

--- How a ref finds its body at use: `fn(EntityID) -> body|nil`, and `idOf(eidString) -> EntityID|nil`
--- for a ref built from an id that arrived as a string (EventRef). Installed once at load, before any Ref.
function Bodies.SetFinder(fn, idOf)
    _find = (type(fn) == 'function') and fn or nil
    _idOf = (type(idOf) == 'function') and idOf or nil
end

--- A ref to the body a turn event names (`bodyEid`, `bodyEpoch`, stamped by the brain from ctx.body).
--- nil when the event names none. Resolve it with Get, like any ref: a load in between reads as gone.
function Bodies.EventRef(ev)
    if type(ev) ~= 'table' or type(ev.bodyEid) ~= 'string' or ev.bodyEid == '' then return nil end
    local id = _idOf and _idOf(ev.bodyEid) or nil
    return { eid = ev.bodyEid, epoch = tonumber(ev.bodyEpoch), id = id }
end

--- The body a NATIVE event names by `eid`, this frame: nil unless the native session it was read in
--- (`epochThen`) is the one live now (`epochNow`, NCN.SessionEpoch). Ids repeat across saves.
function Bodies.FromNative(eid, epochThen, epochNow)
    if type(eid) ~= 'string' or eid == '' then return nil end
    if epochNow == nil or tonumber(epochThen) ~= epochNow then return nil end
    return Bodies.Get(Bodies.EventRef({ bodyEid = eid, bodyEpoch = _epoch }))
end

--- The epoch-stamped body a context names, for the brain to echo back on the turn's events (EventRef).
function Bodies.ContextBody(entity)
    local eid = entity ~= nil and Eid.Of(entity) or nil
    if not eid then return nil end
    return { eid = eid, epoch = _epoch }
end

--- Bumped by Lifecycle.deactivate, and nowhere else. Every outstanding ref dies here, at once,
--- without this module knowing who holds them -- which is the point.
--- `native`: the DLL's session epoch after its own bump (core/Session.h), so one number means one world on both
--- sides. Without it (an old DLL, a test) the counter still moves: a ref must never outlive its world.
function Bodies.Bump(native)
    local n = tonumber(native)
    _epoch = (n ~= nil and n > _epoch) and n or (_epoch + 1)
    return _epoch
end

-- FINDING a body by npcId is native now: NCN.BodyEidOf, then FromNative (routine-tick-native.md §6).

--- Mint a reference to a body. nil only when there is no body to reference: no entity at all, or one
--- the engine has already dropped.
---
--- THE ID IS BEST-EFFORT, and refusing to mint without one was wrong. What makes a ref safe is the
--- EPOCH, not the id -- the id is a convenience for keying tables. An entity whose id cannot be read
--- right now (mid-stream-in, or a GetEntityID that throws) is still a body we can hold and resolve
--- safely, and refusing it silently killed the feature instead: a paired-animation sequence stopped
--- on step one with "an actor is gone" about an actor standing right there. "Could not read the id"
--- is not "there is no body".
---
--- Callers that need the id must therefore handle a nil `Bodies.Key(ref)` -- NudgeFollow is the
--- worked example.
---@param entity any  a ScriptedPuppet/Entity, or a test stub exposing GetEntityID()
---@return table|nil  { eid = string|nil, epoch = int, id = EntityID } or, with no finder or no id, `h = entity`
function Bodies.Ref(entity)
    if entity == nil then return nil end
    if IsDefined and not IsDefined(entity) then return nil end
    local eid = Eid.Of(entity)
    if _find and eid and eid ~= '' and eid ~= '0' then
        local okI, id = pcall(function() return entity:GetEntityID() end)
        if okI and id ~= nil then return { eid = eid, epoch = _epoch, id = id } end
    end
    -- No finder, or an id that cannot be read right now: the handle is the only way back to it.
    return { eid = eid, epoch = _epoch, h = entity }
end

--- The handle, for THIS FRAME, or nil.
---
--- Order is load-bearing. The epoch test is pure Lua and comes first, so a ref from the world we left
--- never reaches IsDefined -- which would pass on a reused slot and hand back the wrong body's
--- memory. Everything after it is the ordinary "is this body still here" question.
---@param ref table|nil
---@return any|nil
function Bodies.Get(ref)
    if type(ref) ~= 'table' then return nil end
    if ref.epoch ~= _epoch then return nil end
    Perf.Begin('Bodies.Get')
    local h = ref.h
    if ref.id ~= nil and _find then
        -- Asked of the world each time: a deleted body is not found, a streamed-out one comes back.
        local okF, found = pcall(_find, ref.id)
        if okF then
            h = found
        elseif not _findThrew then
            _findThrew = true
            print('[NCN][bodies] the finder threw, so refs read as gone: ' .. tostring(found))
        end
    end
    local live = h ~= nil and (not IsDefined or IsDefined(h))
    Perf.End('Bodies.Get')
    if not live then return nil end
    return h
end

--- The entity id, for a table KEY. Survives the epoch deliberately: ids are how rows are filed, and a
--- caller that keys on this then resolves through Get gets the id's stability and the epoch's safety
--- at once. Returns nil for a ref that never had one.
function Bodies.Key(ref)
    if type(ref) ~= 'table' then return nil end
    return ref.eid
end

--- Same BODY, same session. Two refs to one body minted either side of a load are NOT the same body:
--- the id repeats, the person behind it need not.
function Bodies.Same(a, b)
    if type(a) ~= 'table' or type(b) ~= 'table' then return false end
    return a.eid ~= nil and a.eid == b.eid and a.epoch == b.epoch
end

-- ---- BODIES THE NATIVES NAME (targeting-native.md §4a): one native read, its eids as this frame's bodies. ----

-- Held after first use: a CET require is ~0.25 ms even when loaded, and the Talk panel reads LookedAt per draw.
local _NCN
local function NCN()
    if _NCN == nil then _NCN = require('NCNNatives') end
    return _NCN
end

-- A native eid as a live body this frame, or nil; a lookup that THREW is said once per tag, not taken as gone.
local _rowSaid = {}
local function bodyOfEid(eid, tag)
    local id, whyId = Eid.Raw(tostring(eid))
    local okF, found = false, whyId
    if id ~= nil then okF, found = pcall(Game.FindEntityByID, id) end
    if not okF and not _rowSaid[tag] then
        _rowSaid[tag] = true
        print('[NCN][' .. tag .. '] a native row could not become a body (' .. tostring(eid) .. ': '
              .. tostring(found) .. ') -- said once')
    end
    return (okF and IsDefined(found)) and found or nil
end

local _lookSaid = {}
--- LookedAt() -> the NPC V is pointing at, or nil: nobody in the cone and in sight, or it could not be asked
--- (said once per reason). The rule is world/LookAtPick.
function Bodies.LookedAt()
    local r, why = NCN().ReadLookAt(false)
    if type(r) ~= 'table' or not r.known then
        local w = tostring(r and r.why or why)
        if not _lookSaid[w] then
            _lookSaid[w] = true
            print('[NCN][lookat] who V is pointing at could not be asked -- ' .. w)
        end
        return nil
    end
    if type(r.eid) ~= 'string' or r.eid == '' then return nil end
    return bodyOfEid(r.eid, 'lookat')
end

local _shownSaid = false
--- Shown(speaker) -> {{body, label, known, name, roleWord, id, alsoLabel}}: the room this speaker's prompt showed,
--- as this frame's bodies, so a [TO:] resolves against what the model read. The room is the DLL's (world/Mentions),
--- dropped when the world changes; {} when never built or unread (said once).
function Bodies.Shown(speaker)
    local eid = IsDefined(speaker) and Eid.Of(speaker) or nil
    if eid == nil or eid == '' then return {} end
    local rows, why = NCN().ReadShownNearby(eid)
    if rows == nil then
        if not _shownSaid then
            _shownSaid = true
            print('[NCN][nearby] the room a prompt showed would not read -- ' .. tostring(why) .. ' (said once)')
        end
        return {}
    end
    local out = {}
    for _, r in ipairs(rows) do
        local body = bodyOfEid(Eid.Norm(tostring(r.eid or '')), 'shown')
        if body then
            out[#out + 1] = { body = body, label = r.label, known = r.known == true, name = r.name,
                              roleWord = r.roleWord, id = r.id,   -- npcId, or a crowd row's bodyId
                              alsoLabel = (type(r.alsoLabel) == 'string' and r.alsoLabel ~= '') and r.alsoLabel
                                          or nil }
        end
    end
    return out
end

--- OfAimed(a) -> the body of an NCN.LastAimed sample this frame; nil once they left or the world changed.
function Bodies.OfAimed(a)
    if type(a) ~= 'table' then return nil end
    return Bodies.FromNative(a.eid, a.epoch, NCN().SessionEpoch())
end

--- LastAimed() -> the last NPC V aimed at, this frame. Game thread only.
function Bodies.LastAimed()
    return Bodies.OfAimed(NCN().LastAimed())
end

--- NearbyObjects(radius, kind, max, requireSight) -> {{obj, name, kind, cls, distanceM}}, nearest first.
--- kind 'vehicle' | 'npc' | 'device' | 'other' | nil; the scan and the classing are NCN_ReadNearbyObjects'.
function Bodies.NearbyObjects(radius, kind, max, requireSight)
    local N = NCN()
    local rows, why = N.ReadNearbyObjects(radius or 30.0, kind, max or 12, requireSight)
    if not rows then
        print('[NCN][objects] the nearby-object scan did not answer -- ' .. tostring(why))
        return {}
    end
    local out = {}
    for _, r in ipairs(rows) do
        local obj = bodyOfEid(r.eid, 'objects')
        if obj then
            local name = r.name
            if r.kind == 'npc' then   -- a person is named by our resolver; the record name is for things
                local label = N.BodyName(obj)
                if label ~= '' then name = label end
            end
            out[#out + 1] = { obj = obj, kind = r.kind, name = name, cls = r.cls, distanceM = r.distanceM }
        end
    end
    return out
end

local _scanRefusals, _scanSaid = 0, false
--- ScanRefusals() -> how many Nearby scans the native refused. The print is said once; this keeps counting.
function Bodies.ScanRefusals() return _scanRefusals end

local function nameOr(s) return (type(s) == 'string' and s ~= '') and s or nil end
local function crowdRow(r) return { distanceM = r.distanceM, bodyId = r.bodyId } end
local function withBodies(rows, cache, shape)
    local out = {}
    for _, r in ipairs(rows or {}) do
        local b = cache[r.eid]
        if b == nil then b = bodyOfEid(r.eid, 'nearby') or false; cache[r.eid] = b end
        if b then
            local row = shape(r)
            row.npc = b
            out[#out + 1] = row
        end
    end
    return out
end

--- Nearby(radius, max, exclude, origin, los, includeHidden) -> people, crowdSeen, bodies, everyone, visible, sighted:
--- who is around `origin` (world::NearbyOf; the returns are targeting-native.md §4a's). A refused scan is ({}, nil…).
function Bodies.Nearby(radius, max, exclude, origin, los, includeHidden)
    radius, max = radius or 15.0, max or 5
    local player = Game.GetPlayer()
    if not IsDefined(player) then return {} end
    local anchor = IsDefined(origin) and origin or player
    local okPos, at = pcall(function() return anchor:GetWorldPosition() end)   -- a caller's handle may be dead
    if not okPos or not at then return {} end
    local excludeId = IsDefined(exclude) and Eid.Of(exclude) or nil
    local seeHidden = (includeHidden == true and '*') or (type(includeHidden) == 'string' and includeHidden) or ''

    Perf.Begin('nearby:classify')
    Perf.Begin('cls:native')
    local n
    local okN, raw = pcall(NCN().NearbyNpcs, radius, max, at.x, at.y, at.z, excludeId or '', los == true, seeHidden)
    if okN and type(raw) == 'string' and raw ~= '' then
        local okJ, res = pcall(require('lib/json').decode, raw)
        if okJ and type(res) == 'table' and res.ok == true and type(res.nearby) == 'table' then n = res.nearby end
    end
    Perf.End('cls:native')
    Perf.End('nearby:classify')

    if n == nil then
        _scanRefusals = _scanRefusals + 1
        if not _scanSaid then
            _scanSaid = true
            print('[NCN][nearby] the native classify did not answer -- this scan finds NOBODY. A '
                  .. 'missing or stale DLL, not an empty street. Said once; count in the Dev panel.')
        end
        return {}, nil, nil, nil, nil, false
    end

    Perf.Begin('nearby:bodies')
    local cache = {}
    local people = withBodies(n.people, cache, function(r)
        return { name = nameOr(r.name), npcId = r.npcId, attitude = r.attitude or 'unknown', distanceM = r.distanceM }
    end)
    local bodies  = n.bodies  and withBodies(n.bodies, cache, crowdRow) or nil
    local visible = n.visible and withBodies(n.visible, cache, crowdRow) or nil
    local everyone = withBodies(n.everyone, cache, function(r)
        return { distanceM = r.distanceM, npcId = nameOr(r.npcId), name = nameOr(r.name), bodyId = r.bodyId,
                 bodySettled = r.bodySettled == true }
    end)
    everyone.full = n.everyoneFull == true
    Perf.End('nearby:bodies')
    return people, n.crowdSeen, bodies, everyone, visible, n.sighted == true
end

--- OfNpcId(npcId) -> the body this npcId wears, this frame, or nil. The lookup and its cache are native
--- (NCN.BodyEidOf, routine-tick-native.md §6); the epoch check is here. Unlike WithNpcId, no distance.
function Bodies.OfNpcId(npcId)
    local N = NCN()
    local eid = N.BodyEidOf(npcId)
    if not eid then return nil end
    local epoch = N.SessionEpoch()
    return Bodies.FromNative(eid, epoch, epoch)
end

local _hereSaid = {}
--- WithNpcId(npcId, radius) -> `npcId`'s body near V, or nil (world::BodyHere); radius defaults to the sight range,
--- and a live studio's holo double is skipped. Never cached.
function Bodies.WithNpcId(npcId, radius)
    if type(npcId) ~= 'string' or npcId == '' then return nil end
    local N = NCN()
    radius = radius or N.SightRange()
    if not radius then   -- a 0 m search would answer "not here" for somebody standing in front of V
        if not _hereSaid['no sight range'] then
            _hereSaid['no sight range'] = true
            print('[NCN][presence] no sight range from the DLL -- not looking for anybody (said once)')
        end
        return nil
    end
    -- The studio's subject is ours on camera, never the person asked for.
    local studio, swhy = N.ReadStudio()
    if not studio and not _hereSaid['studio: ' .. tostring(swhy)] then
        _hereSaid['studio: ' .. tostring(swhy)] = true
        print('[NCN][presence] the studio could not be asked, its subject not skipped: ' .. tostring(swhy) .. ' (said once)')
    end
    local skip = studio and studio.subject ~= '0' and tostring(studio.subject or '') or ''
    local eid, why = N.ReadBodyHere(npcId, radius, skip)
    if eid == nil then
        -- Could not look is not an empty street; reported as one it silently strips every physical verb.
        if not _hereSaid[tostring(why)] then
            _hereSaid[tostring(why)] = true
            print('[NCN][presence] could not look for ' .. npcId .. ': ' .. tostring(why) .. ' (said once)')
        end
        return nil
    end
    if eid == '' then return nil end
    return bodyOfEid(eid, 'presence')
end

return Bodies
