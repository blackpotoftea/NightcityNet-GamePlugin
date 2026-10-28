--[[
anim/Scene.lua -- WHO IS IN A SCENE, ON WHICH HOST, AND WHAT IS PLAYING: the door onto the DLL's record.

The record is the DLL's (anim/SceneRegistry, rtti/Natives_SceneRegistry.cpp; docs/design/parallel-scenes.md): the pair as
eids, the pose, the host, the anchor, the surface, the camera, the announcement, the cap and the id -- a counter
that never repeats in a process, because bodies change within a scene and the DLL's per-scene tables key on it.
An end there is whole: intimacy, the contact pairs, the body sound, V's stand-in when it played on one, and the host,
last -- deleting it first leaves both bodies mounted on nothing while the rest runs.

WHAT STAYS HERE is what only Lua can hold, per scene id: the two bodies handed back as this frame's (identity/Bodies,
never a stored handle), and the stand-in's callbacks (Scene.Double). A scene is PLAYED by the DLL (anim/ScenePlay: the
entry, the mount, a sequence, the release); OnPlay finishes what its stand-in leaves.

The per-body pose rows are the DLL's pose registry (anim/PoseRegistry), not this record: they hold per-ACTOR cleanup,
which differs between the two halves, and they cover V's stand-in, which has no NpcState row. This record holds
only what the PAIR shares. NpcState is the authority on MODE.
]]

local Scene = {}

local Eid    = require('identity/Eid')      -- requires nothing
local Bodies = require('identity/Bodies')
local N      = require('NCNNatives')

function Scene.Init() end

-- THE SHARED TAG sweeps every host on load; the UNIQUE tag deletes exactly one scene's. The same string the DLL's
-- anim/AnimHost owns (kHostTag), spelled here to build per-scene names from; deleting is NCN.DropHost.
local HOST_TAG = 'ncn_anim_host'
function Scene.HostTagFor(id) return HOST_TAG .. '_' .. tostring(id) end
function Scene.SharedHostTag() return HOST_TAG end

local _lua = {}   -- scene id -> the view: the native row's fields, plus refs and whatever modules hang on it

local _unreadSaid = {}
local function unread(what, why)
    if _unreadSaid[what] then return end
    _unreadSaid[what] = true
    print('[NCN][scene] the scene record could not be asked (' .. what .. '): ' .. tostring(why) .. ' -- said once')
end

-- The pose registry's key: the eid, digits only. A game body with no readable eid has none -- a key made of an address
-- would be a scene the reap ends on its next pass; only a harness's table body keys on its own string.
local function keyOf(npc)
    if not IsDefined(npc) then return nil end
    local raw = Eid.Of(npc)
    if raw == nil and type(npc) == 'table' then raw = tostring(npc) end
    local k = Eid.Norm(raw)
    return k ~= '' and k or nil
end

local function blank(s) return (s ~= nil and s ~= '') and s or nil end

-- `lead` / `follower` are asked for, not stored: this frame's body, resolved only by the reader that wants one. A scene
-- the DLL began has no refs here: its row's eids are this world's, so they resolve as such.
local function bodyOf(t, which)
    local ref = rawget(t, 'refs')[which]
    if ref then return Bodies.Get(ref) end
    local eid = rawget(t, which .. 'Key')
    if not eid then return nil end
    local now = N.SessionEpoch()
    return Bodies.FromNative(eid, now, now)
end
local VIEW = {
    __index = function(t, k)
        if k == 'lead' or k == 'follower' then return bodyOf(t, k) end
        return nil
    end,
}

-- ONE TABLE PER SCENE, refreshed from the DLL's row on every read: what a caller hung on it last time is still there.
local function view(row)
    if type(row) ~= 'table' or row.id == nil then return nil end
    local id = tonumber(row.id)
    local v  = _lua[id]
    if not v then
        v = setmetatable({ refs = {} }, VIEW)
        _lua[id] = v
    end
    v.id, v.leadKey, v.followerKey = id, row.leadKey, row.followerKey
    v.action, v.surface, v.camera  = blank(row.action), blank(row.surface), blank(row.camera)
    v.announced, v.double          = blank(row.announced), row.double == true
    v.host = type(row.host) == 'table' and { id = row.host.id, tag = row.host.tag, pos = row.host.pos, rot = row.host.rot }
             or nil
    if type(row.anchor) == 'table' then
        -- One pin table per scene, refreshed in place: both actors' reads are the same pin.
        local a, p = row.anchor, v.anchor or {}
        p.x, p.y, p.z, p.qi, p.qj, p.qk, p.qr = a.x, a.y, a.z, a.qi, a.qj, a.qk, a.qr
        p.ws, p.spotKey = blank(a.ws), blank(a.spotKey)
        v.anchor = p
    else
        v.anchor = nil
    end
    return v
end

-- Lua's half of a scene, let go: its body refs. For a row the DLL dropped without an end (a load), as for one it ended.
local function forget(id) _lua[id] = nil end

local _max
--- HOW MANY MAY RUN AT ONCE, the DLL's number -- a test asserts against the shipped one (testing.md S5.1).
function Scene.MaxScenes()
    if _max then return _max end
    local t = N.ReadScenes()
    _max = t and tonumber(t.max) or nil
    return _max
end

--- Every scene running, by id. A row the DLL no longer holds (a load emptied it) takes its Lua half with it.
function Scene.All()
    local t, why = N.ReadScenes()
    if not t then
        unread('ReadScenes', why)
        return {}
    end
    local out, live = {}, {}
    for _, row in ipairs(t.rows or {}) do
        local v = view(row)
        if v then out[v.id], live[v.id] = v, true end
    end
    for id in pairs(_lua) do
        if not live[id] then forget(id) end
    end
    return out
end

--- How many run: one integer from the DLL, the per-frame question (ContactWatch).
function Scene.Count()
    local n, why = N.ReadSceneCount()
    if not n then unread('ReadSceneCount', why); return 0 end
    return n
end
function Scene.Running() return Scene.Count() > 0 end

--- The scene `body` is in, or nil.
function Scene.Of(body)
    local k = keyOf(body)
    if not k then return nil end
    local row, why = N.ReadScene(k)
    if not row and why then unread('ReadScene', why) end
    return view(row)
end

function Scene.ById(id)
    local row, why = N.ReadSceneById(id)
    if not row and why then unread('ReadSceneById', why) end
    return view(row)
end

--- The other actor in `body`'s scene, this frame's, or nil.
function Scene.PartnerOf(body)
    local s = Scene.Of(body)
    if not s then return nil end
    return (keyOf(body) == s.leadKey) and s.follower or s.lead
end

--- Which half of the pair `body` plays: 'a' (lead) or 'b' (follower), or nil. PerformSynced binds `lead` to
--- slot_a, and getting it backwards plays the scene inside out with nothing erroring.
function Scene.SideOf(body)
    local s = Scene.Of(body)
    if not s then return nil end
    local k = keyOf(body)
    if k == s.leadKey then return 'a' end
    if k == s.followerKey then return 'b' end
    return nil
end

local function write(body, fields)
    local s = Scene.Of(body)
    if not s then return nil end
    local row, why = N.WriteScene(s.id, fields)
    if not row then
        if why then unread('WriteScene', why) end
        return nil
    end
    return view(row)
end

--- Where a scene is pinned, or nil: { x, y, z, qi, qj, qk, qr, ws, spotKey }.
function Scene.Anchor(body)
    local s = Scene.Of(body)
    return s and s.anchor or nil
end
function Scene.SetAnchor(body, rec)
    if rec then write(body, { anchor = rec }) end
end

--- The host this scene owns. Its tag is always the scene's own unique one.
function Scene.SetHost(body, id, pos, rot)
    local h = { eid = tostring(id or ''), x = pos and pos.x or 0, y = pos and pos.y or 0, z = pos and pos.z or 0 }
    if rot then h.rot = { i = rot.i, j = rot.j, k = rot.k, r = rot.r } end
    write(body, { host = h })
end
function Scene.Host(body)
    local s = Scene.Of(body)
    return s and s.host or nil
end

function Scene.SetPose(body, action) write(body, { action = action or '' }) end
function Scene.Pose(body)
    local s = Scene.Of(body)
    return s and s.action or nil
end

--- WHAT THIS SCENE IS HAPPENING ON, asserted by whoever placed it. 'furniture' creaks; nil does not. Asserted, not
--- inferred from the row's `place`: a scene on the floor must not creak.
function Scene.SetSurface(body, surface) write(body, { surface = surface or '' }) end
function Scene.Surface(body)
    local s = Scene.Of(body)
    return s and s.surface or nil
end

--- HAS THE PARTNER BEEN TOLD? True the FIRST time a nature is announced for this scene, false after: "V starts
--- having sex with you" is true of the first pose and a lie about the eighth, and answering every pose looped
--- pose -> turn -> pose (68 event turns in one session). Keyed on the nature: embrace -> sex is news again.
function Scene.ClaimAnnouncement(body, nature)
    local s = Scene.Of(body)
    if not s then return false end
    return N.ClaimSceneNews(s.id, nature)
end

--- THE SEQUENCE this body's scene is stepping through, the DLL's: {step, next, of, id} | nil.
function Scene.Sequence(body)
    local k = keyOf(body)
    local p = k and N.ReadScenePlay(k)
    return type(p) == 'table' and p.sequence or nil
end

--- WOULD Begin SUCCEED? Same answers, nothing created -- askable BEFORE the caller touches either body.
function Scene.CanBegin(lead, follower)
    if not (IsDefined(lead) and IsDefined(follower)) then return false, 'need two valid actors' end
    local ok, why = N.CheckSceneBegin(keyOf(lead), keyOf(follower))
    if ok == nil then return false, 'the scene record could not be asked: ' .. tostring(why) end
    return ok, why
end

-- ---- V's stand-in: the Lua door onto the DLL's (rtti/Natives_AnimDouble.cpp; was anim/AnimDouble.lua) --------
-- What stays here is what only Lua holds: the caller's callbacks, and AnimLibrary's per-body forget before the
-- delete -- a handle to a deleted body still passes IsDefined, and the next release on it is an uncatchable AV.
Scene.Double = {}
local _doubleWaits = {}   -- token -> { onReady, onFail, report }

local function doubleSay(report, msg)
    print('[NCN][double] ' .. msg)
    if report then report('double: ' .. msg) end
end

--- The live stand-in, this frame's, or nil. "Live" includes "of THIS world".
function Scene.Double.Get()
    local d = N.ReadAnimDouble()
    if not (d and d.active) then return nil end
    return require('identity/Bodies').FromNative(d.eid, d.epoch, N.SessionEpoch())
end

--- 'F' | 'M' | '': the stand-in's sex before it is spawned. No fallback: unread decides nothing.
function Scene.Double.SexOfV()
    local s = N.SexOf(Game.GetPlayer())
    return (s == 'F' or s == 'M') and s or ''
end

--- V's stand-in at V's pose, handed to onReady(body); onFail(why) when it never arrives. -> ok, diagnostic.
function Scene.Double.Start(onReady, onFail, report)
    local r, why = N.StartAnimDouble()
    if not r then return false, tostring(why) end
    if r.reused then
        local body = require('identity/Bodies').FromNative(r.eid, r.epoch, N.SessionEpoch())
        if not body then
            -- V is hidden behind it: a body nobody can hold must not keep V's.
            N.StopAnimDouble(false)
            return false, 'the stand-in in this scene would not resolve -- stopped, V shown'
        end
        doubleSay(report, 'reusing the stand-in already in the scene')
        if onReady then onReady(body) end
        return true, 'stand-in reused'
    end
    _doubleWaits = { [r.token] = { onReady = onReady, onFail = onFail, report = report } }
    return true, 'double spawning'
end

--- The DLL's `double` event: the spawn settled. A token nobody waits for (a later Start replaced it) is dropped.
function Scene.Double.OnSettled(ev)
    local w = _doubleWaits[tostring(ev.token or '')]
    if not w then return end
    _doubleWaits[tostring(ev.token)] = nil
    if ev.ok ~= true then
        doubleSay(w.report, 'did not arrive -- ' .. tostring(ev.why))
        if w.onFail then w.onFail(tostring(ev.why or 'the double did not spawn')) end
        return
    end
    local body = require('identity/Bodies').FromNative(ev.eid, ev.epoch, N.SessionEpoch())
    if not body then
        -- The DLL hid V at the handover; with no body to hand on, nobody would ever give V theirs back.
        N.StopAnimDouble(false)
        doubleSay(w.report, 'arrived in a world we have left, or already gone -- stopped, V shown')
        if w.onFail then w.onFail('the stand-in was gone before it could be used') end
        return
    end
    if w.onReady then w.onReady(body) end
end

local function stopDouble(force)
    _doubleWaits = {}
    local body = Scene.Double.Get()
    if body then
        local ok, err = pcall(function() require('anim/AnimLibrary').ForgetBody(body) end)
        if not ok then print('[NCN][double] AnimLibrary.ForgetBody failed: ' .. tostring(err)) end
    end
    return N.StopAnimDouble(force)
end

--- Show V, release the stand-in, delete it. Safe at any time: the failure it prevents is an invisible V.
function Scene.Double.Stop() return stopDouble(false) end
--- The panic button: delete the tag and show V even when nothing was recorded.
function Scene.Double.Cleanup() return stopDouble(true) end

--- IS EITHER ACTOR V'S STAND-IN? Asked of the stand-in, which owns the answer, rather than taken from the caller:
--- every real caller forgot to say so, and the model's auto-stop at the climax then left the stand-in standing and
--- V's mesh switched off. Compared by KEY, never by handle: two handles to one entity do not compare equal.
local function usesStandIn(lk, fk)
    local d = Scene.Double.Get()
    if not IsDefined(d) then return false end
    local dk = keyOf(d)
    return dk ~= nil and (dk == lk or dk == fk)
end

--- BEGIN A SCENE. Returns the record, or nil + why. `opts.camera` is carried so a later pose does not re-derive it;
--- `opts.double` marks that this scene spawned V's stand-in -- and is only an override of usesStandIn.
function Scene.Begin(lead, follower, opts)
    opts = opts or {}
    local ok, why = Scene.CanBegin(lead, follower)
    if not ok then return nil, why end
    local lk, fk = keyOf(lead), keyOf(follower)
    local row, whyB = N.BeginScene(lk, fk, opts.camera or '', (opts.double or usesStandIn(lk, fk)) and true or false)
    if not row then return nil, whyB end
    _lua[tonumber(row.id)] = setmetatable({ refs = { lead = Bodies.Ref(lead), follower = Bodies.Ref(follower) } }, VIEW)
    return view(row)
end

--- END A SCENE. Safe at any time. The DLL ends it whole -- intimacy, contact, body sound, V's stand-in when it played
--- on one, and its host, last; Lua lets its refs go. -> the record it ended, or nil.
function Scene.End(s, why)
    if type(s) ~= 'table' or not s.id then return nil end
    local v = _lua[s.id]
    if not v then return nil end   -- no Lua half: this door never began it, or has already ended it
    forget(s.id)
    local row, whyE = N.EndScene(s.id, why or '')
    if not row and whyE then print('[NCN][scene] ' .. tostring(s.id) .. ': the end could not be asked: ' .. tostring(whyE)) end
    return row and v or nil
end

--- End whatever scene `body` is in. What most callers want.
function Scene.EndOf(body, why) return Scene.End(Scene.Of(body), why) end

--- A SCENE THE DLL PLAYED MOVED ON (event scene.play). An end leaves Lua's half -- the refs -- and, for one played on
--- V's stand-in, the stand-in to remove before its host goes.
function Scene.OnPlay(ev)
    if type(ev) ~= 'table' or ev.final ~= true then return end
    local id = tonumber(ev.sceneId)
    if not id or id == 0 then return end
    if _lua[id] and not N.ReadSceneById(id) then forget(id) end
    if ev.standIn == true and type(ev.hostTag) == 'string' and ev.hostTag ~= '' then
        local ok, err = pcall(Scene.Double.Cleanup)
        if not ok then print('[NCN][double] cleanup at scene end failed: ' .. tostring(err)) end
        N.DropHost(ev.hostTag)
    end
end

--- FORGET A BODY THAT IS ABOUT TO STOP EXISTING. Whoever deletes an actor calls this FIRST. A pair with one actor
--- left is not a scene, and the half that remains is exactly the body that gets stranded -- so the scene ends.
function Scene.ForgetBody(body)
    local s = Scene.Of(body)
    if not s then return false end
    Scene.End(s, 'an actor was deleted')
    return true
end

--- A SCENE WITH NO LIVE ACTORS IS DEAD AND MUST STILL DELETE ITS HOST. On the 2 s host sweep in init.lua, and from
--- Stop's dead-actor branch. Whether a body is gone is the DLL's question, asked of the world by eid -- a reused slot
--- cannot fool it, and could-not-ask is alive. Lua adds only what it alone knows: a ref from a world we left.
function Scene.Reap()
    local dead, seen = {}, {}
    local ids, why = N.ReadDeadScenes()
    if not ids and why then unread('ReadDeadScenes', why) end
    for _, id in ipairs(ids or {}) do
        local v = Scene.ById(id)
        if v and not seen[v.id] then dead[#dead + 1], seen[v.id] = v, true end
    end
    local epoch = Bodies.Epoch()
    for id, v in pairs(Scene.All()) do
        -- Only a scene Lua began holds refs; the DLL's own are its eids, asked of the world above.
        local r     = v.refs
        local stale = (r.lead or r.follower) and (not (r.lead and r.follower) or r.lead.epoch ~= epoch
                                                  or r.follower.epoch ~= epoch)
        if stale and not seen[id] then dead[#dead + 1], seen[id] = v, true end
    end
    for _, v in ipairs(dead) do Scene.End(v, 'no live actors') end
    return #dead
end

--- SWEEP ON LOAD, before anything else runs: a crash or a reload leaves hosts standing with no record of them, and
--- the shared tag is the only thing that can still find them.
function Scene.ClearAll()
    _lua = {}
    -- The DLL's, every scene's -- runs, intimacy, contact pairs and body sound with them -- including what a CET reload
    -- left it holding with no Lua row to walk.
    local _, why = N.ClearScenes()
    if why then print('[NCN][scene] the scene sweep could not be asked: ' .. tostring(why)) end
    N.DropHost(HOST_TAG)
end

return Scene
