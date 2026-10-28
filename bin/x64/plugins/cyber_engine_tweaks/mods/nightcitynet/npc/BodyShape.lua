--[[
npc/BodyShape.lua -- the panel's door onto the native body shape (native/src/body/BodyShape.h).

The rules, the scan, the Boneware writes and the rig probe are native, and a panel verb is applied on
the native tick (docs/design/body-shape-native.md). What stays here: which body V is aiming at, which
is still Lua's (aim-native.md), and publishing the native's view for Draw.

Threading: Draw writes ONE pending request (plain Lua, no game calls) via Request(); Tick (game
thread) consumes it and publishes View for Draw to read. Same seam as debug/Bridge.
]]

local BodyShape = {}

local Eid = require('identity/Eid')

local _NCN

-- While the overlay is open the view is re-read on this clock, and the frame after any request.
local VIEW_EVERY = 0.25
local NOTE_HOLD  = 3.0   -- seconds a local refusal's note is shown before a read may replace it

local function emptyTarget() return { breast = 1.0, butt = 1.0, shape = 0.0, shapeAuto = true, bound = false } end

-- What Draw READS. Written on the game thread only.
BodyShape.View = {
    tuning    = { weights = {}, droop = { x = 0.0, y = 0.0, z = 0.0, mirror = true } },
    target    = emptyTarget(),
    entries   = {},
    recipes   = {},
    note      = '',
    autoCrowd = false,
}

-- What Draw WRITES: one pending request, last writer wins.
local _req = nil
function BodyShape.Request(r) _req = r end

local _overlayOpen = false
local _viewClock = 0.0
function BodyShape.SetOverlayOpen(b)
    _overlayOpen = (b == true)
    _viewClock = VIEW_EVERY   -- opening reads at once
end

local function note(s)
    BodyShape.View.note = s
    print('[NCN][body] ' .. s)
end

-- The precise look-at: a proximity query, so only on a click -- never per frame.
local function lookAt()
    local ok, npc = pcall(require('identity/Bodies').LookedAt)
    if ok and IsDefined(npc) then return npc end
    return nil
end

-- The cached handle the rest of the debug menu acts on.
local function lookAtCached()
    local ok, npc = pcall(require('identity/Bodies').LastAimed)
    if ok and IsDefined(npc) then return npc end
    return nil
end

local function refreshView()
    if not (_NCN and _NCN.ReadBodyShapes) then return end
    local npc = _overlayOpen and lookAtCached() or nil
    local v, why = _NCN.ReadBodyShapes(npc and Eid.Of(npc) or '')
    if not v then
        BodyShape.View.note = 'body view unreadable: ' .. tostring(why)
        return
    end
    local view = BodyShape.View
    view.tuning    = type(v.tuning) == 'table' and v.tuning or view.tuning
    view.target    = type(v.target) == 'table' and v.target or emptyTarget()
    view.entries   = type(v.entries) == 'table' and v.entries or {}
    view.recipes   = type(v.recipes) == 'table' and v.recipes or {}
    view.note      = type(v.note) == 'string' and v.note or ''
    view.autoCrowd = v.autoCrowd == true
end

-- Panel request -> the body it acts on (nil = no body needed) and the native verb.
local function verbOf(req)
    if req.group then return 'aim', { op = 'axis', axis = req.group, value = req.value, label = req.label } end
    if req.shapeAuto then return 'aim', { op = 'unpin' } end
    if req.keep then return 'cached', { op = 'keep' } end
    if req.resetKey then return req.resetKey, { op = 'reset' } end
    if req.forget then return nil, { op = 'forget', id = req.forget } end
    if req.resetAll then return nil, { op = 'resetAll' } end
    if req.crowd then return nil, { op = 'crowd' } end
    if req.crowdAuto ~= nil then return nil, { op = 'crowdAuto', on = req.crowdAuto == true } end
    if req.tunePair then return nil, { op = 'tune', pair = req.tunePair, base = req.base, heavy = req.heavy } end
    if req.droop then
        return nil, { op = 'droop', x = req.droop.x, y = req.droop.y, z = req.droop.z, mirror = req.droop.mirror }
    end
    if req.tuneReset then return nil, { op = 'tuneReset' } end
    if req.dump then return 'aimIfAny', { op = 'dump' } end   -- the rig probe reads the aimed-at body
    return nil, nil
end

-- True when the native took the verb, so its view is worth re-reading; a local refusal keeps its note.
local function consume(req)
    local who, verb = verbOf(req)
    if not verb then return false end
    if not (_NCN and _NCN.WriteBodyShape) then
        note('body shape native missing -- old DLL?')
        return false
    end
    local eid = ''
    if who == 'aim' or who == 'cached' then
        local npc = (who == 'aim') and lookAt() or lookAtCached()
        if not npc then
            note(verb.op == 'keep' and 'keep FAILED: no look-at NPC'
                 or 'no look-at NPC -- aim at somebody and move the slider again')
            return false
        end
        eid = Eid.Of(npc) or ''
    elseif who == 'aimIfAny' then
        local npc = lookAt()
        eid = npc and Eid.Of(npc) or ''
    elseif type(who) == 'string' then
        eid = who
    end
    local r, why = _NCN.WriteBodyShape(eid, verb)
    if not r then
        note('body shape call failed: ' .. tostring(why))
        return false
    end
    if r.ok == false then
        note(type(r.note) == 'string' and r.note or 'body shape request refused')
        return false
    end
    return true
end

-- Set when the native took a verb: its tick applies it before our next frame, so read then.
local _refreshNext = false

function BodyShape.Tick(delta)
    if _refreshNext then
        _refreshNext = false
        _viewClock = 0.0
        refreshView()
    end
    local req = _req
    _req = nil
    if req then
        if consume(req) then
            _refreshNext = true
        else
            _viewClock = -NOTE_HOLD   -- a local refusal's note stays up before the clock reads again
        end
        return
    end
    if not _overlayOpen then return end
    _viewClock = _viewClock + (tonumber(delta) or 0)
    if _viewClock >= VIEW_EVERY then
        _viewClock = 0.0
        refreshView()
    end
end

-- The native forgets on its own session edge; this only drops what Draw would show.
function BodyShape.OnSessionEnd()
    _req, _refreshNext = nil, false
    local v = BodyShape.View
    v.target, v.entries, v.recipes, v.note, v.autoCrowd = emptyTarget(), {}, {}, '', false
end

function BodyShape.Init(d)
    _NCN = d.NCN
end

return BodyShape
