-- AnimLibrary.lua -- the DOOR onto the DLL's animation layer (docs/design/anim-native.md). One body's pose is
-- anim/PosePerform (NCN.StartPose / StopPose / RefacePose), a pair is anim/ScenePlay, the manifest is anim/ActionMenu's
-- one parse, the spots and placements are anim/PosePlan and anim/Placements. What stays is what only Lua holds: a
-- handle turned into an eid, a Lua callback kept until its run's last word, and the panel's three switches (the scene
-- camera, model pose picking, anim culling). Each function goes when its last Lua caller does.

local AnimLibrary = {}

local Eid = require('identity/Eid')
local NCN = require('NCNNatives')

local _Scene

function AnimLibrary.Init(deps)
    _Scene = deps.Scene   -- the scene record's door (anim/Scene)
    AnimLibrary.Reload()
end

local function eidOf(npc)
    local e = IsDefined(npc) and Eid.Norm(Eid.Of(npc) or tostring(npc)) or nil
    return (e ~= nil and e ~= '') and e or nil
end

-- ---- the manifest: the DLL's parse, copied here by version for the callers that read a row's fields ----------
local _version, _rows, _byId = 0, {}, {}

local function refresh()
    local t, why = NCN.ReadActionRows(_version)
    if t == nil then
        if why then print('[NCN][anim] the manifest rows could not be read: ' .. tostring(why)) end
        return
    end
    _version, _rows, _byId = tonumber(t.version) or 0, t.rows or {}, {}
    for _, a in ipairs(_rows) do _byId[a.id] = a end
end

--- Re-read data/anim_library.json, our placed spots and the authored placements. -> rows held, or nil + why.
function AnimLibrary.Reload()
    local n, why = NCN.LoadActionMenu()
    if not n then return nil, 'the action menu did not reload: ' .. tostring(why) end
    refresh()
    local spots = NCN.LoadPlacedSpots()
    AnimLibrary.LoadPlacements()
    print(('[NCN][anim] reloaded: %d actions, %s placed spots (data/ncn_spots.json)'):format(#_rows, tostring(spots)))
    return #_rows
end

function AnimLibrary.Actions() refresh(); return _rows end
function AnimLibrary.Get(id) refresh(); return _byId[id] end

-- The one verb a scene actor always has: end it. Not a manifest row -- there is nothing to play.
AnimLibrary.STOP_ID = 'stop'

--- Compact list: "id (tag; tag)" -- exactly what the host archive can play.
function AnimLibrary.ActionMenu()
    local out = {}
    for _, a in ipairs(AnimLibrary.Actions()) do out[#out + 1] = a.id .. ' (' .. table.concat(a.tags or {}, '; ') .. ')' end
    return out
end

--- Which of our actions a vanilla workspot is (tags, the live clip, the idle clip). -> id, selfPlay | nil, false.
function AnimLibrary.MatchWorkspot(strings) return NCN.ReadWorkspotMatch(strings) end

--- Is the mod an action `requires` loaded. Fails OPEN while it cannot answer: hiding working poses is the worse failure.
function AnimLibrary.RequiredModAvailable(a)
    if not (a and a.requires) then return true end
    local present, known = NCN.CheckAnimModPresent(a.id)
    if not known then return true end
    return present
end

--- nil, or why this row may not play now. Could not ask refuses rather than lets a pose through unasked.
function AnimLibrary.Withheld(a)
    if not a then return nil end
    local why, known = NCN.ReadAnimWithheld(a.id)
    if not known then return 'cannot ask whether ' .. tostring(a.id) .. ' may play (native missing, or not in its manifest)' end
    return why
end

function AnimLibrary.SetPackOff(tag, off) return NCN.WriteAnimPackOff(tag, off == true) end
--- The place overrides Perform and PerformSynced take in `opts.place` (anim/PosePlan's table).
function AnimLibrary.PlaceKinds() return { 'here', 'bed', 'shower' } end
function AnimLibrary.PoseLabel(id, selfSide) return NCN.ReadPoseLabel(id, selfSide) end

-- ---- the panel's switches ------------------------------------------------------------------------------------
-- May the CHAT model change pose mid-scene? Off: given bare ids it re-picks the pose it is in (measured 2026-09-12).
-- The DLL's switch (NCN_ReadPosePicking), so the menu it builds reads it without being told. Game thread.
function AnimLibrary.ModelPosePicking() return NCN.ReadPosePicking() end
function AnimLibrary.SetModelPosePicking(on) return NCN.WritePosePicking(on == true) end

-- Which camera a scene nobody is at a panel for takes. `free`: V keeps their own; the orbit is `orbit` and `roam` only.
local SCENE_CAMERAS = { none = true, orbit = true, roam = true, free = true }
local _sceneCamera = 'free'
function AnimLibrary.SceneCamera() return _sceneCamera end
function AnimLibrary.SceneCameraModes() return { 'orbit', 'roam', 'free', 'none' } end
--- (ok, mode). An unknown mode is refused, not defaulted: a typo that means `none` is a camera that never starts.
function AnimLibrary.SetSceneCamera(mode)
    mode = tostring(mode or ''):lower()
    if not SCENE_CAMERAS[mode] then return false, _sceneCamera end
    _sceneCamera = mode
    return true, _sceneCamera
end
--- opts.camera for a scene: nil for 'none'; nothing at all when V is a bystander to two NPCs.
function AnimLibrary.SceneCameraArg(withV)
    if withV == false then return nil end
    return (_sceneCamera ~= 'none') and _sceneCamera or nil
end

-- ---- placed spots and authored placements: the DLL's (anim/ActionMenu, anim/Placements) ----------------------
function AnimLibrary.LoadPlacedSpots() return NCN.LoadPlacedSpots() end
local _placedUnreadTold = false
function AnimLibrary.PlacedSpots()
    local rows, why = NCN.ReadPlacedSpots()
    if not rows and not _placedUnreadTold then
        _placedUnreadTold = true
        print('[NCN][anim] placed spots unreadable: ' .. tostring(why) .. ' (said once)')
    end
    return rows or {}
end
function AnimLibrary.PlacedSpot(idx) return AnimLibrary.PlacedSpots()[idx] end
function AnimLibrary.SetPlacedSpot(idx, vals)
    if type(vals) ~= 'table' then return nil, 'no values' end
    return NCN.WritePlacedSpot(idx, vals)
end
function AnimLibrary.SavePlacedSpots() return NCN.SavePlacedSpots() end

local _placementSaid = {}
local function placementUnread(what, why)
    if _placementSaid[what] then return end
    _placementSaid[what] = true
    print(('[NCN][anim] %s unread -- playing as nothing authored: %s'):format(what, tostring(why)))
end

function AnimLibrary.LoadPlacements()
    local n, why = NCN.LoadPlacements()
    if n == nil then print('[NCN][anim] placements not loaded: ' .. tostring(why)) end
    return n or 0
end
function AnimLibrary.SavePlacements() return NCN.SavePlacements() end
function AnimLibrary.SpotKinds()
    local t, why = NCN.ReadSpotKinds()
    if t == nil then placementUnread('spot kinds', why) end
    return t or {}
end
--- What kind of furniture a workspot resource is: kind, matched. Unmatched is `ground`.
function AnimLibrary.SpotKind(ws)
    local kind, matched = NCN.ReadSpotKind(ws)
    if kind == nil then
        placementUnread('spot kind', matched)
        return 'ground', false
    end
    return kind, matched
end
function AnimLibrary.SpotKey(spot) return (NCN.ReadSpotKey(spot)) end
function AnimLibrary.PlacementFor(id, kind, spotKey)
    local t, why = NCN.ReadPlacement(id, kind, spotKey)
    if t == nil then placementUnread('placement', why) end
    t = t or {}
    return { x = tonumber(t.x) or 0, y = tonumber(t.y) or 0, z = tonumber(t.z) or 0, yaw = tonumber(t.yaw) or 0 }
end
function AnimLibrary.SetPlacement(id, kind, spotKey, vals)
    local ok, why = NCN.WritePlacement(id, kind, spotKey, vals)
    if not ok then print('[NCN][anim] placement not written: ' .. tostring(why)) end
end
function AnimLibrary.IsTagged(id, kind)
    for _, k in ipairs(NCN.ReadActionTags(id) or {}) do if k == kind then return true end end
    return false
end
function AnimLibrary.TagAction(id, kind, on)
    local ok, why = NCN.WriteActionTag(id, kind, on)
    if not ok then print('[NCN][anim] tag not written: ' .. tostring(why)) end
end
--- Every animation tagged for this kind of spot whose pack is installed, in manifest order.
function AnimLibrary.ActionsForKind(kind)
    local tagged, why = NCN.ReadTaggedActions(kind)
    if tagged == nil then placementUnread('tagged actions', why) end
    local set = {}
    for _, id in ipairs(tagged or {}) do set[id] = true end
    local out = {}
    for _, a in ipairs(AnimLibrary.Actions()) do
        if set[a.id] and AnimLibrary.RequiredModAvailable(a) then out[#out + 1] = a.id end
    end
    return out
end
function AnimLibrary.ChainFor(kind)
    if not kind then return nil end
    local c, why = NCN.ReadChain(kind)
    if c == nil then placementUnread('chain', why) end
    return c or nil
end
function AnimLibrary.SetChainHold(kind, hold)
    if not kind then return end
    local ok, why = NCN.WriteChainHold(kind, hold)
    if not ok then print('[NCN][anim] chain hold not written: ' .. tostring(why)) end
end
function AnimLibrary.ChainStep(kind, id, on)
    if not kind then return end
    local ok, why = NCN.WriteChainStep(kind, id, on)
    if not ok then print('[NCN][anim] chain step not written: ' .. tostring(why)) end
end
function AnimLibrary.InChain(kind, id)
    for _, v in ipairs((AnimLibrary.ChainFor(kind) or {}).steps or {}) do if v == id then return true end end
    return false
end
function AnimLibrary.LearnKind(ws, kind) return NCN.WriteLearnKind(ws, kind) end

-- ---- the session nudge: the DLL's (anim/PosePerform), which every mount and the scene run read --------------
local function tuneOf(id) return NCN.ReadTune(id) or { x = 0, y = 0, z = 0, yaw = 0 } end
local function placeOffset(id)
    local o = (AnimLibrary.Get(id) or {}).place_offset or {}
    return tonumber(o.x) or 0, tonumber(o.y) or 0, tonumber(o.z) or 0
end
--- The merged {x,y,z} -- the row's place_offset plus this session's nudge -- to bake into the manifest.
function AnimLibrary.GetTune(id)
    local t = tuneOf(id)
    local x, y, z = placeOffset(id)
    return { x = x + (tonumber(t.x) or 0), y = y + (tonumber(t.y) or 0), z = z + (tonumber(t.z) or 0) }
end
function AnimLibrary.Nudge(id, dx, dy, dz)
    NCN.WriteTune(id, dx or 0, dy or 0, dz or 0, 0)
    return AnimLibrary.GetTune(id)
end
--- Turn `id` by `dDeg` this session -> the merged yaw (the row's yaw_offset plus the nudge).
function AnimLibrary.NudgeYaw(id, dDeg)
    local t = NCN.WriteTune(id, 0, 0, 0, dDeg or 0) or {}
    return (tonumber((AnimLibrary.Get(id) or {}).yaw_offset) or 0) + (tonumber(t.yaw) or 0)
end
function AnimLibrary.ClearTune(id) NCN.ClearTune(id) end
--- The total turn: the row's yaw_offset, the nudge, and the authored placement at the most specific scope.
function AnimLibrary.GetYaw(id, kind, spotKey)
    return (tonumber((AnimLibrary.Get(id) or {}).yaw_offset) or 0) + (tonumber(tuneOf(id).yaw) or 0)
        + AnimLibrary.PlacementFor(id, kind, spotKey).yaw
end
function AnimLibrary.LastFurnitureAction() return NCN.ReadLastFurniture() end

--- Where `id` would be hosted at `spot` -- the mount's own composition, so a preview cannot drift. -> pos, rot.
function AnimLibrary.HostTransformFor(id, spot)
    if not spot then return nil end
    local t = NCN.ReadHostTransform(id, spot)
    if not t then return nil end
    return Vector4.new(t.x, t.y, t.z, 1.0), Quaternion.new(t.qi, t.qj, t.qk, t.qr)
end

--- Drag-time preview: move the live host -- the scene's when `npc` is in one, else theirs -- to where `id` would sit.
function AnimLibrary.PreviewAt(id, spot, npc)
    local pos, rot = AnimLibrary.HostTransformFor(id, spot)
    if not pos then return false end
    local tag
    if IsDefined(npc) then
        local h = _Scene and _Scene.Host(npc)
        tag = (h and h.tag) or NCN.ReadHostTag(npc)
    end
    return NCN.MoveHost(pos, rot, tag) == true
end

-- ---- the spots, for the authoring panel: the DLL's sources (anim/PosePlan) ------------------------------------
local function whereOf(who)
    if not IsDefined(who) then return nil end
    local okP, pos = pcall(function() return who:GetWorldPosition() end)
    if not okP then print('[NCN][anim] a spot scan could not read its centre: ' .. tostring(pos)) end
    return okP and pos or nil
end

--- The live AI-spot index around `who`, each classified by the furniture rows' `match`, nearest first.
function AnimLibrary.ScanSpots(who, radius)
    local pos = whereOf(who)
    if not pos then return {} end
    local t, why = NCN.ReadAuthoringSpots(pos, radius or 15.0, true)
    if not t then print('[NCN][anim] the spot scan could not be asked: ' .. tostring(why)) end
    return t or {}
end

--- Every spot to author against -- the AI-spot index, our placed coordinates, the NIF markers -- nearest first, each
--- in the shape PerformSynced takes as `opts.spot`.
function AnimLibrary.AuthoringSpots(who, radius)
    local pos = whereOf(who)
    if not pos then return {} end
    local t, why = NCN.ReadAuthoringSpots(pos, radius or 25.0, false)
    if not t then print('[NCN][anim] the authoring spots could not be asked: ' .. tostring(why)) end
    return t or {}
end

-- ---- who a body is, and what it is doing ----------------------------------------------------------------------
local function actorOf(who)
    local eid = eidOf(who)
    return eid and NCN.ReadAnimActor(eid) or nil
end

--- A durable key for an actor: "V" for V and V's stand-in, the npcId for anybody else, nil for neither -- a
--- named NPC's stand-in included, rather than attributed to a body that is deleted at the end.
function AnimLibrary.ActorKeyOf(who)
    local a = actorOf(who)
    if not a then return nil end
    return (type(a.key) == 'string' and a.key ~= '') and a.key or nil
end

--- What to call a body in a sentence somebody will read: "V", their name, or "someone".
function AnimLibrary.ActorNameOf(who)
    local a = actorOf(who)
    return (a and type(a.name) == 'string' and a.name ~= '') and a.name or 'someone'
end

--- { id, label, tags, side } for the action WE started on `npc`, or nil. The perception path reads this.
function AnimLibrary.CurrentActionInfo(npc)
    local p = eidOf(npc) and NCN.ReadPlaying(eidOf(npc)) or nil
    if not (p and p.source == 'ncn') then return nil end
    return { id = p.id, label = p.label, tags = p.tags, side = (p.side ~= '' and p.side) or nil }
end

--- What this body is doing: our pose, a vehicle seat, then the live workspot. { source, ... } or nil.
function AnimLibrary.WhatIsPlaying(npc)
    local eid = eidOf(npc)
    return eid and NCN.ReadPlaying(eid) or nil
end

-- ---- one body's pose: the DLL's run (anim/PosePerform) ---------------------------------------------------------
-- A table or the game's Vector4 (userdata): callers hand in GetWorldPosition() as it comes.
local function vec(p)
    local t = type(p)
    if (t ~= 'table' and t ~= 'userdata') or type(p.x) ~= 'number' then return nil end
    return { x = p.x, y = p.y, z = p.z }
end

--- Perform action `id` on `npc`. `report` gets the lines as they come. -> ok, msg, yaw (the host's turn by faceAt).
--- opts: here, place, clip, wsPath, hostTag, snap, restage (already in it: no pose.started), faceAt (a point),
--- faceYawOffset, prop {item, slot}.
function AnimLibrary.Perform(npc, id, report, opts)
    report = report or function() end
    opts   = opts or {}
    local eid = eidOf(npc)
    if not eid then return false, 'no NPC' end
    local t, why = NCN.StartPose(eid, id, {
        here = opts.here == true, place = opts.place, clip = opts.clip, wsPath = opts.wsPath, hostTag = opts.hostTag,
        snap = opts.snap == true, restage = opts.restage == true, faceAt = vec(opts.faceAt),
        faceYawOffset = opts.faceYawOffset, prop = opts.prop,
    }, function(outcome, whyEnd, lines)
        for _, l in ipairs(lines or {}) do report(l) end
        if outcome ~= 'mounted' and outcome ~= 'arrived' then
            report(('%s: %s%s'):format(tostring(id), tostring(outcome), (whyEnd and whyEnd ~= '') and (' -- ' .. whyEnd) or ''))
        end
    end)
    if not t then return false, 'the pose could not be asked for: ' .. tostring(why) end
    for _, l in ipairs(t.lines or {}) do report(l) end
    return t.ok == true, tostring(t.msg or ''), tonumber(t.yaw)
end

--- Turn somebody mid-pose to face `aimPos` by re-hosting them. A pair, a rooted row and a seated body refuse.
function AnimLibrary.Reface(npc, aimPos)
    local eid = eidOf(npc)
    if not eid then return false, 'no npc' end
    if not vec(aimPos) then return false, 'no aim' end
    local t, why = NCN.RefacePose(eid, vec(aimPos))
    if not t then return false, 'the re-host could not be asked for: ' .. tostring(why) end
    return t.ok == true, tostring(t.msg or '')
end

--- A body about to stop existing: its host, its pose row, the scene it was in. Whoever deletes a body calls this FIRST.
function AnimLibrary.ForgetBody(npc)
    local eid = eidOf(npc)
    if eid then NCN.ForgetPoseBody(eid) end
end

--- Declare (or clear) `npc` as a service body -- a prop in front of a lens, whose poses reach nobody.
function AnimLibrary.MarkServiceBody(npc, on)
    local eid = eidOf(npc)
    if eid then NCN.WriteServiceBody(eid, on == true) end
end

--- Is this host tag still somebody's? The reaper's question; true when unsure.
function AnimLibrary.OwnsHostTag(tag) return NCN.CheckHostOwned(tag) end

--- Is any scene running? For callers that must not stomp one.
function AnimLibrary.SceneRunning() return (_Scene and _Scene.Running()) and true or false end

-- The run's lines reach the caller's report as they come; a refusal after the first answer reaches onRefused.
local function sceneHeard(report, refused)
    return function(ev)
        for _, l in ipairs(ev.lines or {}) do report(l) end
        if ev.outcome == 'refused' and refused then refused(tostring((ev.why ~= '' and ev.why) or 'refused')) end
        if ev.outcome == 'cancelled' then report('cancelled: ' .. tostring(ev.why)) end
    end
end

--- End what `npc` plays. A member of a pair stops the pair, from either actor; a body already gone reaps its scenes.
function AnimLibrary.Stop(npc, report)
    report = report or function() end
    local eid = eidOf(npc)
    local t, why = NCN.StopPose(eid or '', 'stopped', sceneHeard(report))
    if not t then
        report('the stop could not be asked for: ' .. tostring(why))
        return false, why
    end
    for _, l in ipairs(t.lines or {}) do report(l) end
    if #(t.lines or {}) == 0 and (t.msg or '') ~= '' then report(t.msg) end
    return t.ok == true, tostring(t.msg or '')
end

-- ---- a pair: the DLL's scene run (anim/ScenePlay) --------------------------------------------------------------

--- The other actor of the scene `npc` is in, this frame's, or nil.
function AnimLibrary.SyncedPartner(npc)
    if not IsDefined(npc) then return nil end
    return (_Scene and _Scene.PartnerOf(npc)) or nil
end

--- Where a pair's scene is pinned, or nil. { x, y, z, qi, qj, qk, qr }.
function AnimLibrary.SyncedAnchor(npc) return _Scene and _Scene.Anchor(npc) or nil end

-- spec + what every request carries: the camera, a place override, an explicit spot, the culling switch.
local function sceneSpec(spec, opts)
    spec.camera = opts.camera
    spec.place  = opts.place
    if opts.spot then
        local s = opts.spot
        spec.spot = { x = s.x, y = s.y, z = s.z, qi = s.qi or 0, qj = s.qj or 0, qk = s.qk or 0, qr = s.qr or 1,
                      ws = s.ws, spotKey = AnimLibrary.SpotKey(s) or '', tag = s.tag }
    end
    return spec
end

-- TWO-ACTOR synced action. The cast decides which plays slot_a; either may be V. A pair already in a scene takes the
-- pose there, on its pin. opts: place, spot (no walk, outranks the pin), camera, onRefused(why).
function AnimLibrary.PerformSynced(lead, follower, id, report, opts)
    report = report or function() end
    opts = opts or {}
    if not (IsDefined(lead) and IsDefined(follower)) then return false, 'need two valid actors' end
    local refused = type(opts.onRefused) == 'function' and opts.onRefused or nil
    local t, why = NCN.StartScenePlay(eidOf(lead), eidOf(follower), sceneSpec({ id = id }, opts), sceneHeard(report, refused))
    if not t then return false, 'the scene could not be asked for: ' .. tostring(why) end
    for _, l in ipairs(t.lines or {}) do report(l) end
    if t.ok ~= true then return false, tostring(t.why or 'refused') end
    -- An entry that cleared at once is already past waiting, and says what it is doing instead.
    if t.how == 'entering' and (t.why or '') ~= '' then return true, tostring(t.why) end
    return true, 'performing ' .. tostring(id) .. ' (synced)'
end

--- CHANGE POSE INSIDE A RUNNING SCENE, as either actor. A running sequence owns the pair: the model's tag mid-run is
--- refused, not obeyed. The panel calls PerformSynced, where a pose still stops the sequence.
function AnimLibrary.PerformSyncedPose(npc, id, report, opts)
    if not IsDefined(npc) then return false, 'no actor' end
    local partner = AnimLibrary.SyncedPartner(npc)
    if not IsDefined(partner) then return false, 'not in a synced scene' end
    local seq = _Scene and _Scene.Sequence(npc)
    if seq then
        return false, ('a sequence is running (%s, step %d/%d) -- it finishes first')
                      :format(tostring(seq.id or '?'), tonumber(seq.step) or 0, tonumber(seq.of) or 0)
    end
    local lead, follower = npc, partner
    if (AnimLibrary.CurrentActionInfo(npc) or {}).side == 'b' then lead, follower = partner, npc end
    return AnimLibrary.PerformSynced(lead, follower, id, report, opts)
end

--- Is a paired sequence running on this actor? { id, step, of } or nil.
function AnimLibrary.SyncedSequence(npc)
    if not IsDefined(npc) then return nil end
    local s = _Scene and _Scene.Sequence(npc) or nil
    if not s then return nil end
    return { id = s.id, step = s.step, of = s.of }
end

--- Several synced actions back to back on the same pair, on one host and pin. `ids`: ids, or { id, hold }.
--- opts: hold (12 s), loop, place (the first step's), report. -> ok, msg.
function AnimLibrary.PerformSyncedSequence(lead, follower, ids, opts)
    opts = opts or {}
    local report = opts.report or function() end
    if not (IsDefined(lead) and IsDefined(follower)) then return false, 'need two valid actors' end
    if type(ids) ~= 'table' or #ids == 0 then return false, 'no steps' end
    local steps = {}
    for n, raw in ipairs(ids) do
        local sid = (type(raw) == 'table') and raw.id or raw
        steps[n] = { id = tostring(sid), hold = (type(raw) == 'table' and raw.hold) or opts.hold or 12.0 }
    end
    local spec = sceneSpec({ steps = steps, loop = opts.loop == true, hold = opts.hold or 12.0 }, opts)
    local t, why = NCN.StartScenePlay(eidOf(lead), eidOf(follower), spec, sceneHeard(report))
    if not t then return false, 'the scene could not be asked for: ' .. tostring(why) end
    for _, l in ipairs(t.lines or {}) do report(l) end
    if t.ok ~= true then return false, tostring(t.why or 'refused') end
    if t.how == 'entering' and (t.why or '') ~= '' then return true, tostring(t.why) end
    return true, ('sequence started: %d steps'):format(#steps)
end

--- An action supersedes a pair's pending entry handoff, and only an entry. -> true when one was pending.
function AnimLibrary.CancelPending(npc, why)
    local eid = eidOf(npc)
    if not eid then return false end
    local p = NCN.ReadScenePlay(eid)
    if not (type(p) == 'table' and p.stage == 'entry') then return false end
    local t = NCN.StopScenePlay(eid, why or 'superseded')
    return type(t) == 'table' and t.ok == true
end

--- Release both actors of a pair, as either: the run cancels a pending entry or releases with its retries.
--- `follower` is never needed; it is kept for callers. -> ok, how or why.
function AnimLibrary.StopSynced(lead, follower, report)
    report = report or function() end
    if not IsDefined(lead) then
        if not IsDefined(follower) then return false, 'no actor' end
        lead = follower
    end
    local t, why = NCN.StopScenePlay(eidOf(lead), 'stopped', sceneHeard(report))
    if not t then return false, 'the scene could not be asked to stop: ' .. tostring(why) end
    for _, l in ipairs(t.lines or {}) do report(l) end
    if t.ok == true then return true, tostring(t.how) end
    -- No run for it: a record somebody began without one (the panel, a CET reload) ends through the record.
    if _Scene and _Scene.Of(lead) then
        _Scene.EndOf(lead, 'StopSynced')
        return true, 'ended (no run)'
    end
    return false, tostring(t.why or 'not in a scene')
end

-- ---- what can be done here, as the prompt's menu offers it (anim/ActionMenu) ----------------------------------
local _menuUnreadTold = false

--- What can THIS npc do where it stands -> { {id, label, hint?, dist?}, ... }, why?, rejected (opts.all). `npc`
--- optional: without one, what the spot affords, measured from V. opts: pos, partner, partnerName, posePicking, all.
function AnimLibrary.AvailableActions(npc, opts)
    opts = opts or {}
    local who = IsDefined(npc) and npc or Game.GetPlayer()
    local pos = opts.pos or whereOf(who)
    if not pos then return {} end
    local eid = IsDefined(npc) and eidOf(npc) or nil
    local npcId = ''
    if eid then
        local a = NCN.ReadAnimActor(eid)
        if a and a.isNpc == true and type(a.npcId) == 'string' then npcId = a.npcId end
    end
    -- posePicking unsaid = the DLL's switch.
    local o = { x = pos.x, y = pos.y, z = pos.z, posePicking = opts.posePicking == true or nil, all = opts.all == true }
    -- A partner the caller names outranks the scene's own: "who with" is theirs to say.
    if IsDefined(opts.partner) then
        o.partner = true
        o.partnerName = opts.partnerName or AnimLibrary.ActorNameOf(opts.partner)
    end
    local ans, why = NCN.ReadAvailableActions(npcId, eid or '', o)
    if not ans then
        if not _menuUnreadTold then
            _menuUnreadTold = true
            print('[NCN][anim] the action menu could not be read: ' .. tostring(why) .. ' (said once)')
        end
        return {}, nil
    end
    return ans.actions or {}, ans.why, (opts.all and (ans.rejected or {})) or nil
end

--- WHICH WAY ROUND THESE TWO GO for `id`: (lead, follower, why). lead nil = neither order can play it. The cast is
--- the DLL's; with no answer the order given is kept rather than refusing every scene.
function AnimLibrary.OrderForPose(id, x, y, opts)
    opts = opts or {}
    local c = NCN.ReadCast(id, x, y, { xKey = AnimLibrary.ActorKeyOf(x), yKey = opts.yKey or AnimLibrary.ActorKeyOf(y),
                                       xSex = opts.xSex, ySex = opts.ySex })
    if not c then return x, y, nil end
    if c.ok == false then return nil, nil, tostring(c.why or 'refused') end
    if c.swapped then return y, x, 'swapped' end
    return x, y, nil
end

--- Every paired pose this pair could mount now, labelled from the reader's side -- ActionArgs candidate shape.
--- The partner is passed in, never guessed.
function AnimLibrary.IntimatePoses(npc, partner, opts)
    opts = opts or {}
    local ok, avail = pcall(AnimLibrary.AvailableActions, npc, { partner = partner, posePicking = true })
    if not ok then print('[NCN][anim] the intimate pose scan threw: ' .. tostring(avail)) end
    if not ok or type(avail) ~= 'table' then return nil, 'the action scan failed' end
    local me, out = eidOf(npc), {}
    for _, e in ipairs(avail) do
        local a = AnimLibrary.Get(e.id)
        local intimate = false
        for _, t in ipairs((a and a.tags) or {}) do if t == 'intimate' then intimate = true end end
        if a and a.kind == 'synced' and (opts.all or intimate) and e.id ~= opts.skip then
            -- A pose these two cannot play is not an option: offered-and-refused is what this menu exists to remove.
            local lead = AnimLibrary.OrderForPose(e.id, npc, partner, { ySex = opts.partnerSex })
            if lead then
                out[#out + 1] = { id = e.id, label = AnimLibrary.PoseLabel(e.id, (eidOf(lead) == me) and 'a' or 'b') }
            end
        end
    end
    return out
end

return AnimLibrary
