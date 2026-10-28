-- A REFERENCE TO A BODY, never the body. Anything this file keeps across a frame -- a glance, who is
-- in range, a retry chain -- holds a ref and resolves it at use. See identity/Bodies for why
-- IsDefined is not enough on its own.
local Bodies = require('identity/Bodies')
-- AT THE TOP BECAUSE UpdateTasks RUNS EVERY FRAME, and both of these were required inside it -- CET's
-- require is not a bare package.loaded read, and two per frame is the same cost that made
-- ai:follow-spacing 0.298 ms/frame (efb66dd). Safe here where other deferred requires in this file
-- are not: both are leaf modules that require nothing, so there is no cycle to order around.
local Log = require('Log')
local Perf = require('debug/Perf')
-- Memoised, not hoisted: a CET require is ~0.26 ms (frame-budget.md §1b-2) and blocker runs per body per frame.
local _NCN
local function natives()
	if _NCN == nil then _NCN = require('NCNNatives') end
	return _NCN
end

local AIControl = {}

function AIControl.IsSummoned(key)
    return AIControl.GetCopyId(key) ~= nil
end

-- No `followers` handle cache. "Which members have a body right now" is Party.Bodies(), asked when
-- it is needed instead of maintained -- a cache of handles has to be kept in step with the world and
-- could not be. It went stale the instant a body streamed out, and three bugs came from reading it
-- afterwards: a car that seated nobody, a distance column that read "no body" for everyone, and a
-- follower who silently stopped being commanded. See docs/design/body-location-consolidation.md.
--
-- THE ASSUMPTION THIS RESTS ON: MakeFollower always joins the party, so every follower is a member
-- and none drops out of the upkeep below. It is asserted there rather than assumed.
local followTimer = 0.0
local followInterval = 5.0

-- WHO IS FOLLOWING lives in cet/npc/Party.lua now, backed by a native store (native/src/companion/Party.h).
--
-- The handle cache that used to live here is gone too (see above): it was never the answer to "who
-- is with V", because handles die when a body streams out and a fast travel does exactly that.
--
-- What retired with the move:
--   followerKeys -- the voiceKey set. Its whole problem was that Dispose wiped it mid-loading-screen.
--   ftPending    -- the shadow copy of followerKeys that existed ONLY to survive that wipe.
-- The roster survives Dispose because it is not in Lua, so neither has anything left to do.
local Party = require('npc/Party')
local Eid = require('identity/Eid')        -- ONE entity-id string; see ReacquireBodies for what it cost
local NCN = require('NCNNatives')   -- CheckPlaced (a real place, or the map origin), the wallets, the voice key

-- OUR OWN copies, spawned via Codeware's DynamicEntitySystem. Nothing borrows the game's singleton
-- any more -- why not is docs/research/singleton-arbitrary-spawn.md, superseded 2026-08-18.
--
-- A copy carries a FRESH EntityID and identity survives that because everything keys on voiceTag: a
-- copy IS "panam" to voice, memory, persona and AI. persistSpawn=false makes it transient, so copies
-- never accumulate across a save -- we re-spawn on demand rather than reap persisted bodies. The
-- trade is coexistence: a scene can still spawn the real her, and a later reconcile pass despawns ours.
--
-- WHICH EntityID IS WHOSE IS NOT A TABLE HERE ANY MORE. `copies` was a plain Lua table that a CET
-- reload emptied while the bodies went on standing in the world; the DLL's body registry holds it now
-- (NCN.HeldBody / BodyOwner), and survives one. A body spawned under a key that is NOT an npcId (the holo
-- studio's `ncnstudio_<stem>`, the tableau probe) is bound `service` rather than `copy`: never
-- aliased, because aliasing one made the locator file Judy's studio body 8.4 km from V and the
-- presence sweep deleted her a second after she spawned (2026-09-09 16:37).
--
-- WHAT A SUMMON DOES AROUND THE SPAWN IS THE DLL'S (NCN.CopySummon, copy-glue-native.md): the recipe, the
-- pin, the want, the alias, the save row, and the "deleted" line a retired body earns when it is really gone.

--- What we would spawn this person from: the DLL's ladder (identity/RecipeLadder), which may mint their own record.
--- The recipe without the spawn, for a caller that must spawn under a key of its own (the studio). `name` is a
--- fallback for the profile read. nil + why: the DLL could not be asked; nil alone: nothing builds them.
---@return table|nil spec  { record, appearance?, bodyState? }
function AIControl.RecipeFor(key, name)
	local spec, why = natives().WriteRecipe(key, name)
	if why then print('[NCN][copy] ' .. tostring(key) .. ': no recipe -- ' .. tostring(why)) end
	return spec, why
end

--- Can the shared recipe ladder build this person? Reads only, mints nothing. -> has, known (false: could not ask).
function AIControl.HasRecipe(key)
	local spec, why = natives().ReadRecipe(key)
	return spec ~= nil, why == nil
end

--- Materialise a non-following copy at an already-approved point.
--- This is the production seam used by Embodiment and directly exercised headless.
function AIControl.SpawnRecipeAt(key, at, done)
	local spec = AIControl.RecipeFor(key)
	if not spec then return nil, 'no promoted row, no authored sheet -- no recipe' end
	return AIControl.SpawnCopyNearV(key, {
		spec      = spec,
		at        = { pos = { x = at.x, y = at.y, z = at.z or 0.0 } },
		follow    = false,
		onSpawned = function() if done then done(true) end; return true end,
		onFailed  = function(why) if done then done(false, why) end end,
	})
end

-- Every copy carries a shared tag AND a per-key tag, so Codeware can find/delete OURS by tag without
-- ever touching a game-owned entity.
local COPY_TAG = 'ncn_copy'

-- NOT SWEPT AT ACTIVATION, and the reason is ORDER rather than ownership. The spawn ledger reclaims
-- orphaned tags when a world comes up; NCN.ArmRehydrate rebuilds these copies around the
-- same moment, and which of the two runs first is not established. Sweep after a rehydrate and the
-- companion who was just rebuilt is deleted -- with nothing in the log connecting the two. Opts out
-- until that ordering is settled; see docs/design/spawned-entity-lifetime.md.
require('NCNNatives').SpawnRegister(COPY_TAG, false)

-- THE CLAIM ON `copyTag(key)` IS THE DLL'S (NCN.CopyClaim; carried-to-native.md §5b C2b): DeleteTagged on
-- a copy that never streamed arms the next CreateEntity for that tag to die (Family A, three dumps).
-- [token] -> { key, also }: a native release waiting to say it is done (the `copy` event).
local releases = {}
-- [token] -> the caller's opts and the steps already taken: a native spawn still polling (C2c).
local spawns = {}

-- Vehicles WE spawn (Panam's car, etc.). A SEPARATE tag from the NPC copies so deleting one never
-- reaps the other -- "unsummon copy" must not vaporise the truck, and "delete car" must not drop her.
--
-- READ OFF VehicleCustody rather than spelled again here: that module is what deletes by this tag,
-- and a constant that two files must agree on is the shape world/Origin.h exists to stop repeating.
local VEHICLE_TAG = require('world/VehicleCustody').TAG

-- NO `spawnedVehicles` REGISTRY (deleted 2026-08-05). It was `[record] = EntityID`, written on every
-- spawn and read by nothing in any commit of its life.
--
-- Not an oversight: its reader is designed in spawned-vehicle-persistence.md §2, which is still
-- gated on an unrun measurement. Recreate it there, with the reconcile that reads it -- one line off
-- NCN.ReadOwnedIds(VEHICLE_TAG) -- so the pair can be tested together.

-- WHICH SPAWN MECHANISM OWNS THE BODY -- 'copy' (ours, via DynamicEntitySystem), 'borrowed' (the
-- community singleton we phased in) or 'crowd' (a body that was already standing there). The answer
-- already exists in the registries above, so it is DERIVED here rather than passed in: a parameter
-- would let a caller disagree with them.
--
-- The roster stores it because it decides what can be done about them later. Only a 'crowd' member
-- has no community entry to summon them back through, which is why they cannot survive a fast travel
-- and the other two can. The rule is the DLL's (copyglue::HowKept, copy-glue-native.md §5).
local function HowKept(voiceKey, npcId)
	return natives().ReadHowKept(voiceKey, npcId)
end

-- THE HASH, AS A STRING ("10381818ULL"), the form callers compare against tostring(npc:GetEntityID().hash);
-- tostring() on the EntityID OBJECT prints an address, and the handover once never matched because of it.
local function hashOf(id)
	if id == nil then return nil end
	local h
	pcall(function() h = tostring(id.hash) end)
	if h and h ~= '' then return h end
	return tostring(id)
end

--- The EntityID we asked CreateEntity for, or nil. A CLAIM, not a body -- see CopyLive.
--- Game thread only (a native read); a panel's Draw reads Bridge's `_live.held` instead.
function AIControl.GetCopyId(key)
	if type(key) ~= 'string' then return nil end
	local eid = natives().HeldBody(key)
	return eid and (Eid.Raw(eid)) or nil
end

--- A body of ours for this person: the DLL decides (carried, or spawned by us) and binds their vacated
--- spot beside it; then the locator asks again who everybody is. -> bound
function AIControl.BindCopy(eid, key, spawned)
	if not natives().BindCopy(key, eid, spawned) then return false end
	if not natives().WriteForgetSweptIds() then print('[NCN][body] locator id cache not cleared') end
	return true
end

--- WHAT WE ARE LEAVING IN THE WORLD, for the line said at the session boundary.
---
--- The "Spawning entities" CTDs (2026-07-24 onward, still open) carry no frame of ours on the stack
--- and fire while our gate is still CLOSED -- the log has no ACTIVE line for that load at all. So
--- nothing we tick can catch them, and the step trace never even arms. The one variable we control is
--- whether a body WE spawned was alive in the world being torn down, and every dump so far followed a
--- session that had one. That correlation has been reconstructed each time from a bark-mute line
--- minutes earlier; it belongs on the record instead, written at the boundary itself.
---
--- READS NO ENGINE STATE ON PURPOSE: it is called during a teardown, so it asks only the DLL's registry
--- (eid STRINGS, not handles), which the same teardown resets right after.
---@return integer count, string ids  "key=entityId" pairs, sorted, space separated
function AIControl.LeavingBehind()
	local ids = {}
	for _, k in ipairs((natives().HeldKeys())) do
		-- The eid STRING: an EntityID object prints as a pointer that changes every run.
		local eid = natives().HeldBody(k)
		ids[#ids + 1] = tostring(k) .. '=' .. (eid or '?')
	end
	table.sort(ids)      -- sorted, so two boundaries in one session compare by eye
	return #ids, table.concat(ids, ' ')
end

--- Delete our copies. With a key, just that character's; without, all of ours. Tag-scoped, so it can
--- never remove a game-owned Panam -- only entities WE spawned and tagged. The DLL retires the body, drops
--- the tag, unpins it and says "deleted" when it is really gone; a copy that never streamed is forgotten in
--- place, since deleting it arms the next CreateEntity to die (family A).
function AIControl.DeleteCopies(key)
	if type(key) == 'string' and key ~= '' then
		key = key:lower()
		local d = natives().CopyDelete(key)
		if not d then
			print('[NCN][copy] ' .. key .. ': delete refused -- the DLL could not be asked')
			return false
		end
		if d.ok ~= true then
			print('[NCN][copy] ' .. key .. ': delete refused -- ' .. tostring(d.why))
			return false
		end
	else
		-- A world boundary can take DES away before the teardown reaches us: nothing deleted, nothing forgotten.
		if not natives().CopyRemoveAll() then return false end
		releases = {}
		-- Not called back: a caller's onFailed run inside a teardown would touch a dying world (hazard 5).
		local inFlight = 0
		for _ in pairs(spawns) do inFlight = inFlight + 1 end
		if inFlight > 0 then print(('[NCN][copy] %d spawn(s) in flight dropped with the world'):format(inFlight)) end
		spawns = {}
	end
	return true
end

--- Delete `key`'s copy LATER, `frames` from now, `also` after it. The studio puts the copy's delete and
--- the lens's on different frames with this, so a teardown crash names the entity (holo-studio.md 2.3).
--- The DLL retires the body and drops the tag (carried-to-native.md §5b C2b); the `copy` event then
--- runs `also`. A copy that never streamed is forgotten in place.
--- @return boolean scheduled, string|nil why
function AIControl.ReleaseCopyLater(key, frames, also)
	if type(key) ~= 'string' or key == '' then return false, 'no key' end
	key = key:lower()
	local state = natives().ReadCopyClaim(key)
	if state == 'none' then return false, 'no claim -- nothing of ours to free' end
	if state == 'ghost' then
		AIControl.DeleteCopies(key)   -- the ghost rule: forgotten in place, nothing deleted
		return false, 'never streamed -- forgotten in place'
	end
	local token, why = natives().CopyReleaseLater(key, frames)
	if not token then return false, why end
	releases[token] = { key = key, also = also }
	return true
end

-- What is still Lua of a spawn's arrival, once per `arrived` until it answers ready; who can die and the
-- hidden components ran natively first (promote-native.md §5 4c). A refusal names what kept refusing and
-- lets the DLL ask again; its patience is what bounds this, never a return here.
local function spawnSteps(s, ent, hidesPending)
	local opts = s.opts
	local ready, stalled = true, nil
	if hidesPending then ready, stalled = false, 'the hidden components never streamed in' end
	-- The role is taken ONCE: re-running MakeFollower each poll re-roles a body the engine is seating.
	if opts.follow ~= false and not s.didFollow then
		pcall(function() s.didFollow = AIControl.MakeFollower(ent, opts.movementType) == true end)
		if not s.didFollow then ready, stalled = false, 'MakeFollower kept failing' end
	end
	-- AFTER the follow: EnterVehicle reads IsFollower to decide what to hand back when they get out.
	if ready and opts.onSpawned then
		-- Attached first: a command sent to an unattached puppet is dropped without a word.
		local attached = false
		pcall(function() attached = ent:IsAttached() == true end)
		if not attached then return false, 'the body never attached' end
		local okS, done = pcall(opts.onSpawned, ent)
		if not (okS and done) then return false, 'the body arrived, but what was to be done with it never took' end
	end
	return ready, stalled
end

local function onSpawnArrived(ev)
	local token = ev.token
	local s = spawns[token]
	-- Nobody is waiting on it (a CET reload): the body is real, so stop the poll rather than fail it.
	if not s then natives().CopySpawnStep(token, true, ''); return end
	local des = Game.GetDynamicEntitySystem and Game.GetDynamicEntitySystem()
	local ent
	pcall(function() if des and s.id ~= nil and des:IsSpawned(s.id) then ent = des:GetEntity(s.id) end end)
	if not IsDefined(ent) then natives().CopySpawnStep(token, false, 'the body would not resolve'); return end
	local ready, stalled = spawnSteps(s, ent, ev.hidesPending == true)
	if not ready then natives().CopySpawnStep(token, false, stalled); return end
	spawns[token] = nil
	-- Refused = the DLL already gave up on this spawn (the answer came after its deadline) and said so.
	-- Accepted, the DLL registers the body and re-applies what their rows say.
	if not natives().CopySpawnStep(token, true, '') then
		print('[NCN][copy] ' .. s.key .. ': ready too late -- the spawn had already been given up')
		return
	end
	print('[NCN][copy] ' .. s.key .. ': spawned' .. (s.didFollow and ' + following' or ''))
end

local function onSpawnFailed(ev)
	local s = spawns[ev.token]
	spawns[ev.token] = nil
	if not s then return end
	-- Said to the caller, not only the log: a locator holding a journey open would wait for ever.
	if s.opts.onFailed then pcall(s.opts.onFailed, ev.why) end
end

--- The `copy` event: a native release finished (or a newer spawn superseded it), or a spawn's poll
--- reached the body (`arrived`) or gave up (`failed`), or an unsummon's delete landed (`deleted`).
function AIControl.OnCopyEvent(ev)
	if type(ev) == 'table' and ev.kind == 'arrived' then return onSpawnArrived(ev) end
	if type(ev) == 'table' and ev.kind == 'failed' then return onSpawnFailed(ev) end
	if type(ev) == 'table' and ev.kind == 'reacquired' then
		if not natives().WriteForgetSweptIds() then print('[NCN][body] locator id cache not cleared') end
		return
	end
	local token = type(ev) == 'table' and ev.token or nil
	local r = token and releases[token] or nil
	if token then releases[token] = nil end
	if ev.kind ~= 'released' then return end
	local key = type(ev.key) == 'string' and ev.key or (r and r.key)
	if not key then return end
	if r and r.also then
		local okA, errA = pcall(r.also)
		if not okA then print('[NCN][copy] ' .. key .. ': release hook threw: ' .. tostring(errA)) end
	end
end

-- V's fullscreen transition glitch is the DLL's (promote-native.md §5 4d-1): one effect, held by whoever
-- masks a spawn or a delete, off when the last hold lapses. A copy spawn holds it itself.

--- Fire the transition glitch for `seconds` (default 0.7): the panel's test.
function AIControl.PlayTransitionGlitch(seconds)
	natives().TransitionGlitch('test', seconds or 0.7)
end

-- LOCALIZED per-NPC glitch (TheImmersiveWay's ui_switch_glitch pattern): a small world-positioned
-- glitch on the NPC's body at `pos`, NOT the full-screen transition_glitch_loop (setGlitch, which is
-- kept for summon/unsummon). Masks the mount snap when an NPC pops into a workspot pose. The effect and
-- its stop after `seconds` are the DLL's (NCN.PlayGlitch, anim/PoseRun). -> effects spawned.
function AIControl.PlayNpcGlitch(pos, rot, seconds)
	if not pos then return 0 end
	return natives().PlayGlitch(pos, rot, seconds or 1.2)
end

--- A body we made is real: the registry on its live eid, the alias, the locator's fix -- natively
--- (promote-native.md §5 4c). CopySpawn's own arrival does this itself; this is for Promote's CreateEntity.
---@return boolean asked
function AIControl.RegisterSpawned(ent, key)
	local ok, why = natives().RegisterSpawned(ent, key)
	if not ok then print('[NCN][copy] ' .. tostring(key) .. ': not registered -- ' .. tostring(why)) end
	return ok
end

-- THE UNSUMMON IS THE DLL'S (NCN.UnsummonCopy, promote-native.md §5 4d-2): unwanted, silenced, deleted behind
-- V's glitch at +0.30 s, and cancelled by a new spawn of the key -- a re-summon's body was once deleted by the
-- dismissal before it (2026-08-31). The delete comes back as `copy` deleted; the DLL says when the body is gone.

--- Spawn OUR copy of `key` ~2 m in front of V, tagged + transient, and make it follow.
--- Spawn is async (the body streams in over the next moment): we poll IsSpawned, then MakeFollower.
--- opts: { dist=meters, follow=false to skip follow, movementType=moveMovementType.* }
---
--- THE OUTCOME ARRIVES IN THREE DIFFERENT WAYS, and a caller that needs to know must read all three:
---   nil return          refused on the spot -- nothing was created, no hook will ever fire
---   opts.onSpawned(ent) the body exists and takes commands (return true, or it polls again)
---   opts.onFailed(why)  it was created and never became one, and has now been cleaned up
--- Returns the copy's EntityID, or `nil, why` on failure.
---
--- THE REASON IS RETURNED, NOT ONLY PRINTED. Every refusal -- no player, V at the map origin, the studio
--- busy, no recipe, CreateEntity giving id 0 -- is said on the `[copy]` line AND returned, so a caller can
--- tell them apart. No recipe names what would fix it: Rebuild.Respawn(npcId).
---
--- THE DLL DOES THE REST (NCN.CopySummon, copy-glue-native.md §2): the canonical key, the ladder's recipe
--- unless opts.spec carries one, refused before the previous body's delete; the spawn; the pin; the want;
--- the alias (none for `alias = false`, a service body); the save row (only when the ladder answered, and
--- not for `keep = false`). opts.follow rides along onto the row's session intent.
function AIControl.SpawnCopyNearV(key, opts)
	key  = (type(key) == 'string' and key ~= '') and key or 'panam'
	opts = opts or {}

	-- IN THE ORIGINAL'S PLACE, or in front of V. `opts.at` is a transform captured off the body being
	-- replaced; without one the DLL places them, beside V's car when V is mounted.
	local at = nil
	if opts.at and opts.at.pos then
		at = { x = opts.at.pos.x, y = opts.at.pos.y, z = opts.at.pos.z }
		if type(opts.at.rot) == 'table' then
			at.rot = { i = opts.at.rot.i, j = opts.at.rot.j, k = opts.at.rot.k, r = opts.at.rot.r }
		end
	end

	local r, refused = natives().CopySummon({
		key = key, spec = opts.spec, at = at, dist = opts.dist or 2.0,
		-- Opt in when the spawn point is somewhere V is NOT: far out, the entity never becomes a body.
		alwaysSpawned = opts.alwaysSpawned == true,
		-- false = the engine holds the spawn until the point is off screen; for somebody ARRIVING.
		spawnInView = opts.spawnInView ~= false,
		-- V's glitch over the delete and the pop-in; the studio's own body may cut in while it is busy.
		glitch = opts.glitch ~= false,
		studio = opts.studio == true,
		alias = opts.alias ~= false, pin = opts.pin == true, keep = opts.keep ~= false, follow = opts.follow ~= false,
	})
	if not r then return nil, tostring(refused) end
	key = r.key
	if r.bound then
		if not natives().WriteForgetSweptIds() then print('[NCN][body] locator id cache not cleared') end
	end
	-- THE KEY'S EARLIER SPAWN IS OVER, now: an `arrived` for it may still be queued, and its steps must
	-- not run on the body the DLL just retired. Its caller hears why.
	for t, old in pairs(spawns) do
		if old.key == key and t ~= r.token then
			spawns[t] = nil
			if old.opts.onFailed then pcall(old.opts.onFailed, 'superseded by a newer spawn of the same key') end
		end
	end
	local id = Eid.Raw(r.eid)   -- the DLL bound it during the spawn

	-- THE POLL IS THE DLL'S (core/CopySpawns): it asks Lua through `copy` arrived until the steps that
	-- are still Lua answer ready (spawnSteps), and says `copy` failed when its patience runs out.
	spawns[r.token] = { key = key, id = id, opts = opts, didFollow = false }

	return id
end

-- Panam's car. `_ncu_player` OWNS the Panam-decal livery appearance `thorton_mackinaw_nomad_panams_truck`
-- (turretless, driveable) -- but it has NO default appearance, so spawning it without an appearanceName
-- gives a blank/invisible car (that is why it "did not spawn" before). Spawn it WITH the appearance and
-- it is the real Panam truck, decals and all.
--   Fallback that always shows: `_02_player` ("Saguaro"), which has a baked default look but no Panam
--   decals to choose from. AVOID `_nomad` / `_nomad_panam` -- turret + broken audio at the wheel.
-- See memory panam-car-record.
local PANAM_CAR            = 'Vehicle.v_standard3_thorton_mackinaw_ncu_player'
local PANAM_CAR_APPEARANCE = 'thorton_mackinaw_nomad_panams_truck'

-- Past this and we asked for one place and got another. Under it is settling, not relocation.
local LANDED_TOLERANCE_M = 1.0

--- Did the car land where CreateEntity was asked to put it, a second later. Says so either way.
--- `want` is the Vector4 CreateEntity was given (userdata, not a table). A copy's is the DLL's (C2c).
local function noteLanding(ent, key, want)
	if not IsDefined(ent) then
		print(('[NCN][copy] %s: no body to check the landing of'):format(tostring(key)))
		return
	end
	local wx, wy, wz
	if want ~= nil then pcall(function() wx, wy, wz = want.x, want.y, want.z end) end
	wx, wy, wz = tonumber(wx), tonumber(wy), tonumber(wz)
	if not (wx and wy and wz) then
		print(('[NCN][copy] %s: no asked-for position to check the landing against'):format(tostring(key)))
		return
	end
	-- A REF, not the handle: nothing cancels Cron at a session boundary (hazard 5).
	local ref = Bodies.Ref(ent)
	require('lib/Cron').After(1.0, function()
		local body = Bodies.Get(ref)
		if not body then
			print(('[NCN][copy] %s: gone before we could check where they landed'):format(tostring(key)))
			return
		end
		local p
		pcall(function() p = body:GetWorldPosition() end)
		if not p then
			print(('[NCN][copy] %s: the body would not say where it is'):format(tostring(key)))
			return
		end
		local dx, dy, dz = p.x - wx, p.y - wy, p.z - wz
		local off = math.sqrt(dx * dx + dy * dy + dz * dz)
		if off <= LANDED_TOLERANCE_M then
			print(('[NCN][copy] %s: landed where we asked (%.1f,%.1f,%.1f), %.1fm off')
			      :format(tostring(key), wx, wy, wz, off))
			return
		end
		print(('[NCN][copy] %s: asked for (%.1f,%.1f,%.1f), landed at (%.1f,%.1f,%.1f) -- %.1fm off')
		      :format(tostring(key), wx, wy, wz, p.x, p.y, p.z, off))
	end)
end

--- Delete cars WE spawned. Tag-scoped, so it can only ever remove `ncn_vehicle`-tagged entities WE
--- created -- never a game-owned or quest car.
---
--- ROUTED THROUGH VehicleCustody.Release, WHICH CAN SAY NO. This used to be a bare DeleteTagged that
--- asked nobody who was inside: the ride-restore seats a companion in the car, the player presses
--- "Spawn Panam car" again, and their mount parent vanished. A despawn is not an unmount event, so
--- they stayed filed Driving with a seat reserved and nothing recovered them. Release disembarks
--- riders first and refuses outright while V is aboard.
---
--- (There used to be a paragraph here about only clearing the `spawnedVehicles` registry on success,
--- so a refused release could not orphan a live car. The registry was write-only for its whole life
--- and is gone -- see the note at its declaration. Nothing guards nothing now.)
---
--- `onDone(ok, refusal)` fires synchronously when nothing had to move, and LATER when a rider had to
--- get out first -- a sent unmount is not a vacated seat, and dropping the car before it is empties
--- deletes them (Panam, 19:39:11: roster row intact, body gone).
---@param why string|nil  what the delete is for, for the log
---@param onDone fun(ok: boolean, refusal: string|nil)|nil
---@return boolean|string ok, string|nil refusal
---        true = done. false + a reason = refused. VehicleCustody.PENDING = deferred, wait for onDone.
function AIControl.DeleteVehicles(why, onDone)
	return require('world/VehicleCustody').Release(why or 'DeleteVehicles', function(ok, refusal)
		if onDone then onDone(ok, refusal) end
	end)
end

--- Spawn a vehicle (`Vehicle.*` TweakDB record), tagged + transient, on a clear lane facing its traffic
--- -- the DLL picks the place (NCN.SpawnCar, docs/design/npc-car-spawn.md). Default: the lane nearest a
--- point `dist` m in front of V. opts: { appearance, dist (default 8.0), glitch=false to skip the mask,
--- at={pos={x,y,z}, face={x,y}} to look near a chosen point, hidden=true for an arrival (out of sight),
--- onSpawned(ent), onFailed(why) }.
--- Returns the spawned car's EntityID (or nil on failure).
function AIControl.SpawnVehicleNearV(record, opts)
	record = (type(record) == 'string' and record ~= '') and record or PANAM_CAR
	opts = opts or {}

	-- Appearance is the decal/livery. Explicit opts.appearance wins; otherwise default the Panam record
	-- to her livery (it has no default look, so leaving it blank spawns an invisible car).
	local appearance = opts.appearance
	if appearance == nil and record == PANAM_CAR then appearance = PANAM_CAR_APPEARANCE end

	local des = Game.GetDynamicEntitySystem and Game.GetDynamicEntitySystem()
	if not des then print('[NCN][car] no DynamicEntitySystem (Codeware missing?)'); return nil end

	local player = Game.GetPlayer()
	if not player then print('[NCN][car] no player'); return nil end
	local vp
	pcall(function() vp  = player:GetWorldPosition() end)
	if not vp then print('[NCN][car] no player position'); return nil end

	-- THE ORIGIN IS NOT A PLACE -- the same guard SpawnCopyNearV carries, and for the same reason:
	-- spawn there and the entity never streams in, then DeleteVehicles below drops that never-spawned
	-- entity and the NEXT CreateEntity for this tag takes the process down inside CreateEntity itself.
	--
	-- Only a human pressing a button reaches this today, and a human is never at the origin -- but the
	-- guard costs one native call, and "unreachable" is a property of the callers, which change.
	local placed, why = NCN.CheckPlaced(vp)
	if not placed then
		print('[NCN][car] ' .. record .. ': ' .. why .. '. Refusing to spawn (a car created there '
		      .. 'never streams in, and cleaning it up crashes the next CreateEntity for this tag).')
		return nil
	end

	-- WHERE TO LOOK, not where to put it: the DLL snaps to a lane, faces the traffic, and steps along
	-- the lane past anything in the box. `at` is SpawnCopyNearV's shape, so one option means one thing.
	local ask = { dist = opts.dist or 8.0, hidden = opts.hidden == true, tag = VEHICLE_TAG }
	if type(opts.at) == 'table' and type(opts.at.pos) == 'table'
	   and tonumber(opts.at.pos.x) and tonumber(opts.at.pos.y) then
		ask.x, ask.y = opts.at.pos.x, opts.at.pos.y
		if type(opts.at.face) == 'table' then ask.dx, ask.dy = opts.at.face.x, opts.at.face.y end
	end

	-- Mask the pop-in with the DLL's glitch, as a copy does; its 2.5 s hold lapses on its own if nothing lets go.
	local Cron = require('lib/Cron')
	local mask = 'car:' .. record
	local glitchOn = opts.glitch ~= false
	local function stopGlitch() if glitchOn then glitchOn = false; natives().TransitionGlitch(mask, 0) end end
	if glitchOn then natives().TransitionGlitch(mask, 2.5) end

	-- Never stack two of ours: drop any prior car first.
	--
	-- AND TAKE NO FOR AN ANSWER. Release refuses while V is aboard, and pressing on would do exactly
	-- what "never stack two of ours" forbids -- leave the car V is driving AND add a second. The
	-- refusal is the honest outcome: get out, then spawn.
	-- AND THE CLEAR MAY TAKE A MOMENT. When somebody had to climb out first, Release answers LATER --
	-- so the create lives in a callback rather than on the next line. It runs synchronously in the
	-- ordinary case (empty car), which is why this function still returns an id at all.
	--
	-- CREATE ONLY AFTER THE OLD CAR IS ACTUALLY GONE. Both share the ncn_vehicle tag, so a deferred
	-- DeleteTagged landing after the new spawn would reap the car we just made.
	local spawnedId = nil
	local function createNow()
	-- The DLL logs the place, every rejected try and the create ([car] spawn ...).
	local r, callWhy = natives().SpawnCar(record, appearance or '', ask)
	if not r or not r.ok or not r.eid then
		local why = r and r.why or callWhy
		print('[NCN][car] ' .. record .. ': REFUSED -- ' .. tostring(why))
		if opts.onFailed then pcall(opts.onFailed, tostring(why)) end
		stopGlitch()
		return nil
	end
	local id  = require('identity/Eid').Raw(r.eid)
	local pos = { x = r.x, y = r.y, z = r.z }

	local waited = 0.0
	local timer
	timer = Cron.Every(0.25, function()
		waited = waited + 0.25
		local ent = nil
		pcall(function() if des:IsSpawned(id) then ent = des:GetEntity(id) end end)
		if ent then
			print('[NCN][car] ' .. record .. ': spawned')
			-- Same blind spot as a body: the position above is the one we ASKED for.
			noteLanding(ent, record, pos)
			-- THE HANDLE, FOR A CALLER THAT NEEDS THE CAR AND NOT ITS ID.
			--
			-- This function RETURNS an id, and an id is not a vehicle: IsDefined(id) is false, so
			-- anything that takes a car handle -- EnterVehicle, the drive AI -- refuses it and says
			-- something that sounds like a different problem ("no car (V is not in one, and none was
			-- given)"). Measured 2026-08-05: that line is what "she would not take the driver seat"
			-- actually was.
			--
			-- AND IT CANNOT BE SOLVED BY RETURNING THE ENTITY EITHER, because CreateEntity is
			-- asynchronous: on the frame the id comes back the car does not exist yet. This poll is
			-- the only thing that knows when it does -- same contract as SpawnCopyNearV's onSpawned.
			if opts.onSpawned then pcall(opts.onSpawned, ent) end
			if glitchOn then natives().TransitionGlitch(mask, 0.25) end   -- a beat after it is in
			Cron.Halt(timer); return
		end
		if waited >= 5.0 then
			print('[NCN][car] ' .. record .. ': did not spawn within 5s (blank livery on a no-default record? try _02_player)')
			-- A caller waiting on onSpawned must be told it is never coming, or it waits for ever.
			if opts.onFailed then pcall(opts.onFailed, 'the car did not stream in within 5s') end
			stopGlitch(); Cron.Halt(timer)
		end
	end)

	return id
	end   -- createNow

	AIControl.DeleteVehicles('spawning ' .. record, function(ok, refusal)
		if not ok then
			print('[NCN][car] ' .. record .. ': REFUSED -- cannot clear the previous car ('
			      .. tostring(refusal or 'riders would not leave it') .. '). Nothing was spawned.')
			stopGlitch()
			return
		end
		spawnedId = createNow()
	end)

	-- NON-NIL ONLY WHEN THE CLEAR FINISHED SYNCHRONOUSLY, which is the ordinary empty-car case. A
	-- deferred release spawns the car a moment later and this returns nil -- the sole caller (the
	-- debug panel) ignores the value, and a stale id would be worse than none.
	return spawnedId
end


local function VoiceKeyOf(puppet)
	local ok, k = pcall(NCN.VoiceKeyOf, puppet)
	if ok and type(k) == 'string' and k ~= '' then return k:lower() end
	return nil
end

-- ---------------------------------------------------------------------------------------------
-- THE COMMAND PRIMITIVES ARE NATIVE: NCN.SendMove / SendTeleport / SendHold, the navmesh asks and the
-- command reads (rtti/Natives_Commands.cpp). The task queue is NCN.GiveOrders.

-- TWO EXPERIMENTS copied from Night City Allies, both ON, both toggleable from the NpcControl panel
-- while we find out which of them makes a follower fight (companion-threat-gate.md §7). Module state
-- rather than config keys: a config key needs a DLL schema entry, and these must stay Lua-only
-- testable. Session-scoped on purpose -- a restart puts both back ON. Mortality is no longer one:
-- MakeFollower asks the native who can die (kept-with-v.md §6).
--
--   POSTURE is the call that took the process down once. Guarded now, not proven safe.
--   LEVEL   floors PowerLevel/Level near V's. The equipment pool is PowerLevel-gated, so this is the
--           candidate for `calculated=no` -- a record that grants a weapon and materialises none.
AIControl.NCA_POSTURE = true
AIControl.NCA_LEVEL   = true

--- The two flags, for the panel. One accessor pair so the panel never names a field directly.
---@return table
function AIControl.NcaFlags()
	return { posture = AIControl.NCA_POSTURE,
	         level = AIControl.NCA_LEVEL }
end

---@param name string  'posture' | 'level'
---@param on boolean
---@return boolean ok
function AIControl.SetNcaFlag(name, on)
	local key = ({ posture = 'NCA_POSTURE', level = 'NCA_LEVEL' })[name]
	if not key then return false end
	AIControl[key] = (on == true)
	print(('[NCN][ai] nca flag %s -> %s'):format(name, AIControl[key] and 'on' or 'off'))
	return true
end

-- How far below V a follower's level may sit (NCAConstants.LevelFloorBelowPlayer) and the floor
-- under that. Their numbers, kept because the point is to reproduce their behaviour first.
local LEVEL_FLOOR_BELOW_V, LEVEL_MIN = 5, 10

--- Floor a follower's PowerLevel and Level near V's, the way NCA does at every spawn
--- (NpcHandle.reds:128-146). RAISES ONLY -- an NPC already above V keeps their own level.
---
--- Why it might matter beyond damage: the equipment pool is PowerLevel-gated, so a follower spawned
--- at a low level can name a weapon in its record and materialise none (CombatReadiness's own note).
---@param targetPuppet ScriptedPuppet
---@return boolean ok, string|number why  -- the level applied on success
function AIControl.ApplyLevel(targetPuppet)
	if not IsDefined(targetPuppet) then return false, 'no body' end

	local applied
	local ok, err = pcall(function()
		local stats  = Game.GetStatsSystem()
		local player = Game.GetPlayer()
		local vLevel = stats:GetStatValue(player:GetEntityID(), gamedataStatType.Level) or 0
		local theirs = stats:GetStatValue(targetPuppet:GetEntityID(), gamedataStatType.Level) or 0

		local floor = math.max(vLevel - LEVEL_FLOOR_BELOW_V, LEVEL_MIN)
		applied = math.max(theirs, floor)
		if applied <= theirs then applied = theirs; return end   -- already at or above: leave them

		local eid = targetPuppet:GetEntityID()
		for _, stat in ipairs({ gamedataStatType.PowerLevel, gamedataStatType.Level }) do
			stats:RemoveAllModifiers(eid, stat, true)
			stats:AddModifier(eid, RPGManager.CreateStatModifier(
				stat, gameStatModifierType.Additive, applied))
		end
	end)
	if not ok then return false, tostring(err) end
	return true, applied
end

--- Put every party body into `state`. Called on V's combat edge; refusals are per body and reported
--- once each, because "the stack was not up" and "we never tried" want different answers.
---@param state gamedataNPCHighLevelState
---@param label string  for the log line
function AIControl.PartyPosture(state, label)
	if not AIControl.NCA_POSTURE then return end
	for _, body in pairs(Party.Bodies()) do
		local applied, was = NCN.WritePosture(body, state)
		if applied then
			print(('[NCN][ai] posture -> %s (was %s)'):format(label, tostring(was)))
		elseif was ~= 'already there' then
			print(('[NCN][ai] posture -> %s REFUSED: %s'):format(label, tostring(was)))
		end
	end
end

-- Why a follower did or did not join V's fight: the companion gate's inputs
-- (aiAutonomousConditions.swift:148-162), V's first, then each member's.
local COMBAT_REREAD_S = 2.0
local _combatSaid, _combatToken = nil, 0

local function readout(v) if v == nil then return '?' end return tostring(v) end

-- One member's side of the gate. An unread field says '?'.
local function memberCombat(body)
	local function ask(fn)
		local ok, v = pcall(fn)
		if ok then return v end
		return nil
	end
	if ask(function() return body:IsAttached() end) ~= true then return 'not attached' end
	local state = ask(function() return body:GetHighLevelStateFromBlackboard() end)
	local companion = ask(function() return body:IsPlayerCompanion() end)
	local threat = ask(function() return body:GetTargetTrackerComponent():HasHostileThreat(false, true) end)
	local orders = {}
	for _, o in ipairs({ { 'follow', 'AIFollowTargetCommand' }, { 'move', 'AIMoveToCommand' },
	                     { 'attack', 'AIFollowerCombatCommand' } }) do
		if NCN.ReadLiveCommand(body, o[2]) then orders[#orders + 1] = o[1] end
	end
	local s = readout(state)
	return ('%s, companion=%s, hostile threat=%s, our orders: %s'):format(s:match(':%s*([%w_]+)') or s,
		readout(companion), readout(threat), #orders > 0 and table.concat(orders, ',') or 'none')
end

local function reportMembers(tag, token)
	if token ~= _combatToken or not require('Lifecycle').IsActive() then return end
	for npcId, body in pairs(Party.Bodies()) do
		Log.Trace(('[NCN][combat] %s%s: %s'):format(tag, readout(npcId), memberCombat(body)))
	end
end

--- V's combat reading changed: each member's side now and COMBAT_REREAD_S later. V's own line is the
--- DLL's `[vcombat]`. The member reads run from Cron, not from the event. Off with ui.log_trace, body
--- reads included.
---@param ev table the DLL's `vcombat` event: { psm, enemies, spacing, on }
function AIControl.ReportPartyCombat(ev)
	if not Log.TraceGates() then return end
	local psm, enemies = ev and ev.psm or 0, ev and ev.enemies or 0
	local key = tostring(psm) .. '/' .. tostring((tonumber(enemies) or 0) > 0)
	if key == _combatSaid then return end
	_combatSaid = key
	_combatToken = _combatToken + 1
	local token = _combatToken
	local Cron = require('lib/Cron')
	Cron.After(0, function() reportMembers('  ', token) end)
	Cron.After(COMBAT_REREAD_S, function() reportMembers(('  +%.0fs '):format(COMBAT_REREAD_S), token) end)
end

---@param targetPuppet ScriptedPuppet
---@param friendPuppet ScriptedPuppet
function AIControl.MakeFriendly(targetPuppet, friendPuppet)
	if not friendPuppet then
		friendPuppet = Game.GetPlayer()
	end

	-- Set NPC attitude to friendly
	targetPuppet:GetAttitudeAgent():SetAttitudeGroup(friendPuppet:GetAttitudeAgent():GetAttitudeGroup())
	targetPuppet:GetAttitudeAgent():SetAttitudeTowards(friendPuppet:GetAttitudeAgent(), EAIAttitude.AIA_Friendly)
end

---@param targetPuppet ScriptedPuppet
---@param friendPuppet ScriptedPuppet
function AIControl.MakeNeutral(targetPuppet, friendPuppet)
	if not friendPuppet then
		friendPuppet = Game.GetPlayer()
	end

	-- Restore NPC original group
	targetPuppet:GetAttitudeAgent():SetAttitudeGroup(targetPuppet:GetRecord():BaseAttitudeGroup())
	targetPuppet:GetAttitudeAgent():SetAttitudeTowards(friendPuppet:GetAttitudeAgent(), EAIAttitude.AIA_Neutral)
end

---@param targetPuppet ScriptedPuppet
---@param friendPuppet ScriptedPuppet
function AIControl.MakePsycho(targetPuppet, friendPuppet)
	if not friendPuppet then
		friendPuppet = Game.GetPlayer()
	end

	targetPuppet:GetAttitudeAgent():SetAttitudeGroup('HostileToEveryone')
	targetPuppet:GetAttitudeAgent():SetAttitudeTowards(friendPuppet:GetAttitudeAgent(), EAIAttitude.AIA_Neutral)
end

---@param targetPuppet ScriptedPuppet
---@return boolean
function AIControl.IsFollower(targetPuppet)
	-- THE MOST-CALLED AIControl PRIMITIVE FROM OTHER FILES, and it was unguarded. Six of its call sites
	-- protect it with a bare pcall only (AnimLibrary.lua:1250/:1447, debug/panels/Anim.lua, init.lua) --
	-- and AnimLibrary.lua:1339 states the project's own rule about why that is not protection: a
	-- released body's handle is a native AV that pcall CANNOT catch.
	--
	-- `false` is right for an unreadable handle: whatever it was, nothing is following V with it now.
	if not IsDefined(targetPuppet) then return false end
	local currentRole = targetPuppet:GetAIControllerComponent():GetAIRole()

	return currentRole and currentRole:IsA('AIFollowerRole')
end

---@param targetPuppet ScriptedPuppet
---@param movementType moveMovementType
---@return boolean
function AIControl.MakeFollower(targetPuppet, movementType)
	if not IsDefined(targetPuppet) then return false end
	local eid = Eid.Of(targetPuppet)
	if not eid then return false end

	-- ROSTER MEMBERSHIP IS WHAT WE RETURN, at both exits. "Has the follower role" and "will actually
	-- be commanded" are different claims, and callers act on the second one: Actions:636 announces
	-- the follow and sets their state, and SpawnCopy:415 HALTS its retry loop. Returning true on a
	-- failed join told both of them she was following when nothing would ever move her.
	local function enrol()
		-- `how` is derived here rather than passed in, because the answer already exists in our own
		-- registries and a parameter would let a caller disagree with them.
		local k = VoiceKeyOf(targetPuppet)
		-- The npcId as well as the voiceKey: a promoted crowd body's copy is filed under the npcId.
		local joinId
		pcall(function() joinId = Party.NpcIdOf(targetPuppet) end)
		local joined = false
		pcall(function() joined = select(1, Party.Join(targetPuppet, HowKept(k, joinId))) ~= nil end)

		-- THE WHOLE UPKEEP RESTS ON THIS. Following is driven by walking the ROSTER now, not a handle
		-- cache, so a follower who is not a member is a follower nobody ever commands -- and it would
		-- look exactly like "she agreed and then didn't move". If the join ever fails, say so here
		-- rather than let it be discovered as a movement bug twenty minutes later.
		if not joined then
			print('[NCN][ai] WARNING: gave the follower role to somebody who could not be added to '
			      .. 'the party (no npcId). Nothing will command them -- following is driven off the '
			      .. 'roster.')
		end

		-- A join re-arms the spacing edge: tick:follow sees the new roster row (follow-native.md §6).
		return joined
	end

	-- THE ROLE, THE GAIT AND THE ATTITUDES ARE THE DLL'S (carried-to-native.md §5b C3): the old role
	-- cleared, a `#player` follower role with SetCurrentRole's steps, friendly to V and to every member.
	-- An unattached body answers not-ok; a spawn's poll asks again. The gait crosses by name.
	local gait = ''
	if type(movementType) == 'string' then
		gait = movementType
	elseif movementType ~= nil then
		gait = tostring(movementType):match('(%a+)%s*%(') or tostring(movementType):match('^%a+$') or ''
		if gait == '' then print('[NCN][ai] MakeFollower: unreadable gait ' .. tostring(movementType) .. ' -- Sprint') end
	end
	local made, why = natives().MakeFollower(eid, gait)
	if not made then
		print('[NCN][ai] MakeFollower: the DLL could not be asked -- ' .. tostring(why))
		return false
	end
	if made.ok ~= true then
		if made.why ~= 'not attached' then print('[NCN][ai] MakeFollower refused: ' .. tostring(made.why)) end
		return false
	end
	-- A crowd body that already has the role: only the roster can be missing, and Join is idempotent.
	if made.already == true then return enrol() end

	local godId
	pcall(function() godId = Party.NpcIdOf(targetPuppet) end)
	-- FOLLOWING ENDS A WAIT, whichever path gave the role -- a summon to V included.
	if godId then natives().PartyEndWait(godId) end
	-- OUR COPIES ONLY: a passer-by following in the world's own body is not ours to make unkillable,
	-- and nothing would undo it when they leave.
	local _, bodyKind = natives().BodyOwner(Eid.Of(targetPuppet))
	if bodyKind == 'copy' and godId then
		local okG, whyG = natives().ApplyFollowerGodMode(targetPuppet, godId)
		if not okG then print('[NCN][ai] god mode not applied for ' .. godId .. ' -- ' .. tostring(whyG)) end
	end

	if AIControl.NCA_LEVEL then
		local okL, whyL = AIControl.ApplyLevel(targetPuppet)
		print(('[NCN][ai] level -> %s'):format(okL and tostring(whyL) or ('FAILED: ' .. tostring(whyL))))
	end

	-- ...and remember WHO, not just which handle. The roster is the record of the person; the line
	-- above is only a handle for the upkeep tick.
	return enrol()
end

-- PRIVATE, AND IT MUST STAY PRIVATE. On a crowd record this does not clear a role -- it DELETES THE
-- PERSON (see the IsCrowd branch). That is a fact two separate callers have now got wrong by
-- reaching for it directly: EnterVehicle despawned the passenger it was trying to seat, and
-- AnimLibrary despawned anyone it played an animation on.
--
-- A rule you have to remember to check is a rule that gets forgotten. So there is no
-- "CanClearRole()" predicate to consult -- the dangerous primitive is simply out of reach, and
-- callers say what they WANT instead:
--
--   SuspendFollow / ResumeFollow -- "stop following for now"   (a car, an animation)
--   FreeFollower                 -- "V let them go"            (the real dismissal)
--
-- Those two decide how, per body, in one place.
---@param targetPuppet ScriptedPuppet
local function clearFollowRole(targetPuppet)
	if not targetPuppet:IsAttached() then return end

	local currentRole = targetPuppet:GetAIControllerComponent():GetAIRole()
	if not (currentRole and currentRole:IsA('AIFollowerRole')) then return end

	-- DO NOT exempt our own copies from this. It looks safe -- a DES-spawned body has no community
	-- claim on it -- and it is an instant CTD: EXCEPTION_ACCESS_VIOLATION reading 0x164 off a null
	-- base, inside the engine, the moment the button is pressed (dump 20260725-122300). IsCrowd() is a
	-- property of the RECORD, and a crowd record's puppet simply does not carry what the re-role path
	-- below dereferences, whoever spawned it. Disposing is the only exit.
	--
	-- AND DO NOT CLEAR THE FLAG TO GET PAST THIS CHECK. Tried 2026-08-14: TweakDB:SetFlat isCrowd=false
	-- on the minted clone at promote time, reasoning that a promoted NPC is not crowd and the flag was
	-- the problem. Same crash, same address, one click later -- dump 20260814-190144, and its stack
	-- names the mechanism the older dump could only imply:
	--
	--     read at 0x164
	--     GetAIControllerComponent, OnAIRoleChanged, OnRoleCleared, OnRoleSet,
	--     GetSensesComponent, RemoveForcedSensesTracing
	--
	-- The re-role path reads the SENSES COMPONENT's sensor, which a record with enableSensesOnStart
	-- false never starts (companion-combat.md; the component itself is there). `IsCrowd()` is a PROXY
	-- for that, not its cause -- so clearing the flag removes the guard and changes nothing about the
	-- body. Senses are read at spawn: a live body cannot be fixed by a TweakDB write.
	--
	-- What this leaves: for a crowd-spawned body, following can be STOPPED (NCN.SendHold, a timed
	-- lease) but never ENDED. Making it durable needs a workspot pin, not a role change.
	if targetPuppet:IsCrowd() then
		targetPuppet:Dispose() -- can't change roles more than once on a crowd npc
		return
	end

	local noRole = AINoRole.new()

	-- CLEAR THROUGH THE LIFECYCLE, NOT AROUND IT. A role also carries a GameplayLogicPackage, applied
	-- and removed by AIHumanComponent.OnAIRoleChanged (aiComponent.swift:455-466). RemovePackage runs
	-- only for the OLD role, and OnAttach passes oldRole = null -- so clearing with
	-- OnRoleCleared + SetAIRole + OnAttach ran the script half and left AIRole.Follower's package
	-- applied to that puppet for the rest of the session.
	--
	-- OnAIRoleChanged(new, old) is the engine's own sequence: RemovePackage(old) -> old:OnRoleCleared
	-- -> new:OnRoleSet -> ApplyPackage(new) if it is not None. Passing AINoRole means the apply half
	-- is skipped, which is exactly what clearing should do.
	local ai = targetPuppet:GetAIControllerComponent()
	local cleared = pcall(function() ai:OnAIRoleChanged(noRole, currentRole) end)

	if not cleared then
		-- The lifecycle call is private and unproven in the field; if it ever fails to marshal, fall
		-- back to the sequence that shipped for months. It leaks the package, and that is survivable
		-- where losing the role clear is not.
		print('[NCN][ai] role clear: OnAIRoleChanged unavailable -- falling back (GLP will leak)')
		pcall(function() currentRole:OnRoleCleared(targetPuppet) end)
	end

	ai:SetAIRole(noRole)
	if not cleared then ai:OnAttach() end

	-- Back to an ordinary NPC as far as enemy senses are concerned -- the counterpart of the
	-- Follower type set in MakeFollower.
	pcall(function() targetPuppet:SetSenseObjectType(gamedataSenseObjectType.Npc) end)

	AIControl.MakeNeutral(targetPuppet)

	local sensePreset = targetPuppet:GetRecord():SensePreset():GetID()
	SenseComponent.RequestPresetChange(targetPuppet, sensePreset, true)
end

-- No _suspended table. "Something else owns this person for the moment" is a MODE -- Driving for a
-- car, Anim for an animation -- and busyForFollow asks the machine. The table was the last of the
-- five private descriptions of one situation (see NpcState.h); this is where it ends.

local _saidSource = {}   -- said once per load: whether the native answers, and why not

--- THE HOLDER THAT STOPS `mover` (follow | catchUp | stance | nil for the plain holder); nil = it
--- may. One answer, native (npc-state.md §"Who holds the body"). Pass the npcId when the caller has
--- it: deriving one per frame is a full identity resolve.
---@return string|nil holder  vehicle | warp | attack | lift | scene | anim | orders | fight | stance | unreadable
local function blocker(npc, npcId, mover)
	if not npcId then pcall(function() npcId = Party.NpcIdOf(npc) end) end
	local native, why = natives().ReadHolder(npcId or '', Eid.Of(npc) or '', mover or '')
	local said = native ~= nil and 'answering' or ('unreadable (' .. tostring(why) .. ') -- nothing of ours moves anybody')
	if not _saidSource[said] then
		_saidSource[said] = true
		print('[NCN][holder] native ' .. said)
	end
	-- Unreadable holds everybody: an unasked seat or scene is worse than an unrepaired follow.
	if native == nil then return 'unreadable' end
	if native == '' then return nil end
	return native
end

--- WHO HOLDS THIS PERSON, if not us -- the plain holder. nil = ours to command.
function AIControl.HeldBy(npc, npcId) return blocker(npc, npcId, nil) end

--- MAY THIS MOVER COMMAND THEM NOW? `mover` = follow | catchUp | stance.
---@return boolean may, string|nil holder  the holder that stops it
function AIControl.MayMove(npc, mover, npcId)
	local who = blocker(npc, npcId, mover)
	return who == nil, who
end

local function busyForFollow(npc, npcId) return blocker(npc, npcId, 'follow') ~= nil end

-- For the body-facing gate (npc-body-facing.md §2): a live queue reads busy, so the repair never
-- re-sends under a facing turn.
AIControl.BusyForFollow = busyForFollow

--- STOP FOLLOWING FOR NOW, without risking the body. The counterpart is ResumeFollow.
---
--- Two different bodies, two different right answers, and this is the only place that has to know:
---   normal puppet -- clear the AI role properly, the cleanest state to be in.
---   CROWD record  -- LEAVE THE ROLE ALONE. The engine cannot re-role a crowd puppet; the only exit
---                    is Dispose, i.e. deleting the person, which is not what "wait here a moment"
---                    should ever mean. Suspending our own commands achieves the same thing.
---
--- Returns true if the role was actually cleared, which is what ResumeFollow needs to know: handing
--- back a role that was never taken re-runs the very path that kills a crowd body.
---@return boolean cleared
function AIControl.SuspendFollow(npc)
	if not IsDefined(npc) then return false end

	-- No bookkeeping here any more: the CALLER puts them into the mode that means "busy"
	-- (Driving or Anim), and busyForFollow reads that. This function's only job is the body-safe
	-- half -- deciding whether the AI role can be taken away without deleting the person.
	NCN.CancelOrders(npc)

	local isCrowd = true   -- unreadable => assume the fragile case
	pcall(function() isCrowd = npc:IsCrowd() end)
	if isCrowd then return false end

	clearFollowRole(npc)
	return true
end

--- Carry on following. `cleared` must be what SuspendFollow returned for this NPC.
function AIControl.ResumeFollow(npc, cleared)
	if not IsDefined(npc) then return false end

	if cleared then AIControl.MakeFollower(npc) end
	return true
end

--- STAY WHERE YOU ARE, with no pose: our follow command cancelled, the role cleared, and the `wait`
--- hold keeping the follow repair, the catch-up and the stance off them. EndWait lifts it.
--- `tail` is how long they said they would wait; the deadline is the native's (kept-with-v.md §4.1).
---@return boolean cleared  what SuspendFollow returned -- false on a crowd body, which keeps its role
function AIControl.WaitHere(npc, tail)
	if not IsDefined(npc) then return false end
	local prev = NCN.ReadFollowCmd(npc, true)
	if prev then NCN.CancelCommand(npc, prev) end
	-- Every live follow, not only the remembered one: 2026-10-01 14:04:39 one outlived that cancel.
	for _ = 1, 4 do
		local live = NCN.ReadLiveCommand(npc, 'AIFollowTargetCommand')
		if not live or live == prev then break end   -- same one again = the cancel is still settling
		prev = live
		if not NCN.CancelCommand(npc, live) then break end
		print('[NCN][ai] wait: cancelled a follow command we were not tracking')
	end
	local cleared = AIControl.SuspendFollow(npc)
	if not natives().WriteHold(Eid.Of(npc) or '', 'wait', true) then
		print('[NCN][ai] wait: the hold could not be written -- the follow upkeep will pull them back')
	end
	local npcId
	pcall(function() npcId = Party.NpcIdOf(npc) end)
	local pos
	pcall(function()
		local p = npc:GetWorldPosition()
		pos = { x = p.x, y = p.y, z = p.z }
	end)
	local w = npcId and pos and natives().PartyBeginWait(npcId, tail, pos) or nil
	if w == nil then
		print('[NCN][ai] wait: no deadline filed (' .. (npcId and pos and 'native missing' or 'no id or position')
		      .. ') -- they will wait until told otherwise')
	elseif not w.ok then
		print('[NCN][ai] wait: no deadline filed -- ' .. tostring(w.why))
	else
		print(('[NCN][ai] wait: %s waits %s (%s%s)'):format(npcId,
			(tonumber(w['until']) or 0) < 0 and 'for as long as it takes'
				or ('%.0f game minutes'):format(tonumber(w.inMinutes) or 0),
			tostring(w.from), w.heard and (', heard "' .. tostring(w.said) .. '"')
				or ((w.said or '') ~= '' and (', could not read "' .. tostring(w.said) .. '"') or '')))
	end
	return cleared
end

function AIControl.EndWait(npc)
	if not IsDefined(npc) then return end
	natives().WriteHold(Eid.Of(npc) or '', 'wait', false)
	local npcId
	pcall(function() npcId = Party.NpcIdOf(npc) end)
	if npcId then natives().PartyEndWait(npcId) end
end

--- (waiting, known). The holder answers the strongest hold, and `wait` sits above every one a
--- waiter can pick up on their own (a pose, an order, a fight); above it are cars, lifts and scenes.
function AIControl.IsWaiting(npc, npcId)
	local who = blocker(npc, npcId, nil)
	if who == 'unreadable' then return false, false end
	return who == 'wait', true
end

--- V LET THEM GO. Role cleared, identity dropped, and the spawn stub we moved is given back.
--- Not for a temporary suspension -- that is SuspendFollow.
---
--- SHARP EDGE, LEFT DELIBERATELY: on a crowd record this still ends in Dispose, because the engine
--- offers no way to take the follower role off one. So dismissing a crowd body removes it from the
--- world rather than leaving it standing there. That is the shipped behaviour and it is not what a
--- dismissal should mean -- but the alternative (leave the role on, stop commanding) makes
--- RediscoverFollowers re-adopt them on the next scan, which is worse. It needs a "released" set
--- before it can change; the temporary cases no longer come through here, which was the urgent half.
---@param targetPuppet ScriptedPuppet
---@return boolean
function AIControl.FreeFollower(targetPuppet)
	-- WHO THEY ARE, FIRST. ClearFollowRole below calls Dispose() on a crowd body, and resolving an
	-- npcId means record reads -- asking a disposed puppet who it was is the uncatchable kind of
	-- crash. Read the id off a live handle, act on it after.
	local npcId
	pcall(function() npcId = Party.NpcIdOf(targetPuppet) end)
	AIControl.EndWait(targetPuppet)

	-- HOW THEY ARE KEPT DECIDES HOW THEY LEAVE. `how` has been on the roster since it was written
	-- and was only ever read for a debug label; it is the right answer to this, and using it turns
	-- one blunt exit into three honest ones.
	local how = 'crowd'
	if npcId then
		local m = Party.Get and Party.Get(npcId) or nil
		if type(m) == 'table' and type(m.how) == 'string' and m.how ~= '' then how = m.how end
	end

	if how == 'copy' then
		-- OURS TO REMOVE, and we have a graceful way: the transition glitch masks the despawn the
		-- same way it masked the spawn. Raw Dispose on our own copy is a pop-out for no reason.
		if npcId then natives().UnsummonCopy(npcId) end

	elseif how == 'crowd' then
		-- WE DO NOT DELETE PEOPLE TO STOP THEM FOLLOWING.
		--
		-- clearFollowRole ends in Dispose on a crowd record -- the engine will not re-role one --
		-- so this branch used to remove the body from the world. Pressing "stop following" made two
		-- NPCs the player had been talking to vanish, which is not a dismissal, it is a deletion.
		-- I had written that down as an engine limitation and left it; being reported as a bug is
		-- the correct answer to that.
		--
		-- So: keep the body, drop the commands. We stop the follow upkeep (Party.Leave below records
		-- the veto that also stops rediscovery re-recruiting them), clear anything queued, and set
		-- the attitude back to neutral. The AIFollowerRole stays on the puppet because nothing can
		-- take it off -- so they may drift after V until the crowd system streams them out. That is
		-- a visible imperfection, and it is a great deal better than deleting somebody with a name,
		-- a face and a history.
		NCN.CancelOrders(targetPuppet)
		NCN.SendTeleport(targetPuppet, nil, nil, 'clearing the command slot')
		pcall(function() AIControl.MakeNeutral(targetPuppet) end)
		print('[NCN][ai] ' .. tostring(npcId) .. ': let go. The body stays in the world -- the engine '
		      .. 'will not un-follow a crowd record, so they may drift along until they stream out.')

	else
		-- 'borrowed' re-roles cleanly and stays in the world, which is what it should do: the
		-- community owns that body and wants it back.
		clearFollowRole(targetPuppet)
	end

	-- Our follow command is no longer ours to repair. Left behind, the next person to reuse this
	-- targetId would inherit a stale "yes, it is live" and never get commanded.
	AIControl.ForgetFollowCmd(targetPuppet)

	if npcId then
		pcall(function() Party.Leave(npcId, 'V let them go') end)
		NCN.StateClear(npcId)   -- not doing anything any more, by definition
	end

	return true
end

-- OnDetach fires on any despawn, including a plain stream-out. That is NOT a dismissal, and it must
-- not drop them from the roster -- doing so made every loading screen silently forget the follower.
--   FreeFollower       -- V let her go.       role cleared, handle + identity dropped, stub restored.
--   OnFollowerDetached -- the body despawned. handle dropped. STILL A FOLLOWER, just bodiless.
--
-- The puppet is coming apart here, so the only thing asked of it is its EntityID -- the roster looks
-- them up by that hash rather than re-deriving an id from records that may already be gone.
function AIControl.OnFollowerDetached(targetPuppet)
	pcall(function() Party.BodyGone(Eid.Of(targetPuppet)) end)
end

function AIControl.FreeFollowers()
	-- Party.Bodies() is a snapshot, so freeing (which mutates the roster) cannot disturb the walk.
	for _, follower in pairs(Party.Bodies()) do
		AIControl.FreeFollower(follower)
	end
end

-- ---------------------------------------------------------------------------------------------
-- THE WORKSPOT HOST IS THE DLL'S (anim/AnimHost, rtti/Natives_AnimHost.cpp; was npc/AnimHost.lua): the host device,
-- the one-, two- and N-actor mounts, clip jumps, the mount check, exits and props. A host is named by its TAG,
-- never handed out as a body. Callers call NCN's host natives directly; what is left here carries a log line or a loop.

--- Break a body out of a workspot so a command can take; its pool component goes back first.
function AIControl.ExitWorkspot(npc)
	if not IsDefined(npc) then return end
	NCN.ReleaseHostSlot(npc)
	local ok, why = NCN.ExitWorkspot(npc)
	if not ok and why then print('[NCN][ai] workspot: exit not asked -- ' .. tostring(why)) end
end
--- The host under `tag` has streamed in: the poll every spawn waits on.
function AIControl.HostReady(tag)
	local h = NCN.ReadHost(tag)
	return h ~= nil and h.streamed == true
end
function AIControl.SpawnAnimHost(pos, rot, opts)
	local eid, why = NCN.SpawnHost(pos, rot, opts)
	if not eid then print('[NCN][host] not spawned: ' .. tostring(why)) end
	return eid
end
--- Drop every claimed host nobody is using. `owns(tag)` is the caller's answer: AnimHost knows what a host is,
--- AnimLibrary and Scene know who is mid-pose.
function AIControl.ReapHosts(owns)
	if type(owns) ~= 'function' then return 0 end
	local tags = NCN.ReadHostReapable()
	if not tags then return 0 end
	local n = 0
	for _, tag in ipairs(tags) do
		if not owns(tag) and NCN.ReapHost(tag) then n = n + 1 end
	end
	if n > 0 then print(('[NCN][host] reaped %d host(s) nobody was using'):format(n)) end
	return n
end


-- THE FOLLOW CORE IS THE DLL'S (tick:follow, docs/design/follow-native.md): the follow command and its
-- repair, the nudge and unstick, the catch-up warp and its settle, the down hold, and the spacing edge
-- that was npc/FollowSignals (deleted). What is left here is the doors, named as before for their callers.

-- Posture is still not applied: the call that delivered it crashed the process (follow-native.md §7).

--- WHO A FOLLOWER FACES WHILE THEY WALK. `target` nil puts it back to the one they follow. A live
--- follow is re-sent at once with it; the upkeep's later re-sends carry it too.
---@return boolean ok, string what
function AIControl.SetFollowLookAt(npc, target)
	if not NCN.WriteFollowLookAt(npc, target) then return false, 'no id for this body' end
	if not NCN.ReadLiveCommand(npc, 'AIFollowTargetCommand') then return true, 'not following' end
	AIControl.FollowTarget(npc)
	return true, 'follow re-sent'
end

--- Let go of a follower: their command, look-at, nudge and down hold; looting back on if we took it.
function AIControl.ForgetFollowCmd(npc) NCN.ForgetFollow(npc) end

--- The follow command now, on the spacing profile V's state calls for.
---@return boolean sent, string why
function AIControl.FollowTarget(targetPuppet)
	local ok, why = NCN.SendFollow(targetPuppet)
	if not ok then print('[NCN][ai] follow: not sent -- ' .. tostring(why)) end
	return ok, why
end

--- A follow now and again at 1, 2.5 and 4 s: the first usually lands mid workspot exit and is dropped.
---@param targetPuppet ScriptedPuppet
function AIControl.NudgeFollow(targetPuppet)
	if not NCN.StartNudge(targetPuppet) then print('[NCN][ai] follow: nudge not started -- no eid for this body') end
end

--- Take a freshly-recruited follower OFF the community spot she was standing on, then start her.
---
--- A COMMUNITY spot holds more than her animation, it holds her PLACE. Broken out of the workspot she
--- still would not take a step -- she stood there while V walked away, and only started following once
--- the catch-up warp (25m) had moved her. So do that move on purpose and immediately, instead of
--- leaving the stuck detector to notice two ticks later.
---
--- NOT FOR OUR OWN POSES. `wait` mounts a device we spawned at her feet and delete afterwards, so
--- there is no attractor left once ExitWorkspot unmounts her -- and Actions' follow branch now sends
--- that case straight to NudgeFollow instead. This function is the community-spot repair only -- and
--- it keeps warping at close range, because that is what the community spot needs.
---
--- The 1s delay is the workspot exit: SendFastExitSignal is async, and teleporting an actor who is
--- still mounted puts her back where the spot wants her. The warp has no distance floor: the player asked.
---@param npc ScriptedPuppet
function AIControl.UnstickToV(npc)
	if not NCN.StartUnstick(npc) then print('[NCN][ai] follow: unstick not started -- no eid for this body') end
end

-- ---------------------------------------------------------------------------------------------
-- GAZE AND ATTENTION MOVED OUT. The head is native (NCN.*Gaze*), the feet `npc/Facing.lua`, the ring native
-- (its `approach` reaches Facing from init.lua; native-ring.md).

-- THE CATCH-UP WARP IS THE DLL'S (companion/Follow: 12 m and not closing over two samples, or 25 m stranded;
-- in a fight only with no route; never with a second body near V; then a 10 s settle).

--- Behind V on V's own ground height, then the 10 s settle (a command inside it crashed the process twice).
--- `landing`: nil = no check (the lift exit must move the body whatever the mesh says); 'prefer' = behind,
--- left, right of V, first routed wins, none -> the plain point; 'require' = the same three, none -> refuse.
---@return boolean warped, string|nil why  why = the refusal, when the landing was the reason
function AIControl.WarpBehindV(npc, behind, landing)
	if not IsDefined(npc) then return false end
	return NCN.WarpBehindV(npc, behind, landing)
end

--- CHECK THE REGISTRY AGAINST THE WORLD: the panel's button, after ForgetCopies. The census is the DLL's
--- (fast-travel-native.md §4); the load's own run is its tick, armed from init.lua.
---@return integer|nil found   nil = could not ask; 0 = asked, own nothing
function AIControl.ReacquireCopies()
	local found = natives().ReacquireCopies()
	if found == nil then print('[NCN][body] reacquire: the engine could not be asked') end
	return found
end

--- FORGET THE REGISTRY WITHOUT TOUCHING THE BODIES -- exactly the state a CET reload leaves behind.
---
--- DIAGNOSTIC, and it exists because the thing it simulates cannot be relied on: "reload all mods"
--- is flaky on this setup, so the one path that exercises ReacquireCopies could not be reached. This
--- plus ReacquireCopies is that reload, minus the reload.
---
--- NOT DeleteCopies. That reaps the ENTITIES; this drops only Lua's note of them. The registry is the
--- DLL's and a reload leaves it standing, so only the releases' callbacks are forgotten.
---@return integer forgotten   releases dropped
function AIControl.ForgetCopies()
	local n = 0
	for _ in pairs(releases) do n = n + 1 end
	releases = {}
	return n
end

--- PUT THE BODIES BACK. Asks each party member's stored EntityID whether it resolves to a live
--- entity again, and re-links the ones that do: the handle cache gets its entry back, and the roster
--- is told the body has returned.
---
--- THIS EXISTS BECAUSE THERE IS NO OnAttach HOOK. We observe ScriptedPuppet:OnDetach and nothing on
--- the way back, so a crowd follower who merely streams out -- which happens constantly, measured at
--- one second out and back on Jig-Jig Street -- lost the link permanently. The symptom was the party
--- reporting "no body in the world" for somebody standing next to V, and BoardParty seating nobody.
---
--- COST IS THE PARTY, NOT THE CROWD. One FindEntityByID per member with no body -- typically zero
--- calls, at most three. It is emphatically NOT a proximity scan: CET Lua runs on the game thread,
--- and a sweep of every bystander on a timer is how you turn a bookkeeping fix into a frame hitch.
--- Only members the roster already holds are touched; this never recruits anyone.
---@return number how many links were repaired
function AIControl.ReacquireBodies()
	local fixed = 0
	local roster = Party.List()

	-- THE ONE CASE THAT NEEDS A SCAN, and it is rare enough to pay for. A CET "reload all mods"
	-- wipes Party's Lua-side EntityID table while the NATIVE roster survives, so every member becomes
	-- unresolvable and would read as bodiless for the rest of the session. What survived is the
	-- roster's own bodyEid, so one sweep matching that against nearby bodies rebuilds the refs -- no
	-- identity resolution, just a hash compare. Gated hard: it runs only while somebody has no ref at
	-- all, which after the first successful sweep is nobody.
	local wanted = {}
	local needy = false
	for _, m in ipairs(roster) do
		if Party.NeedsRef(m.npcId) and m.bodyEid and m.bodyEid ~= '' and m.bodyEid ~= '0' then
			wanted[m.bodyEid] = m.npcId
			needy = true
		end
	end
	if needy then
		for _, row in ipairs(Bodies.Nearby(60.0, 24) or {}) do
			local npc = row.npc
			if IsDefined(npc) then
				-- Eid.Of: `wanted` is keyed on the native roster's bodyEid, pure digits (Party.cpp:149).
				-- CET's raw "9001439ULL" never matched it, and this sweep was dead code.
				local npcId = wanted[Eid.Of(npc) or '']
				if npcId then
					Party.BodyBack(npcId, npc)
					print('[NCN][ai] ' .. npcId .. ': EntityID recovered after a Lua reload.')
				end
			end
		end
		roster = Party.List()
	end

	for _, m in ipairs(roster) do
		if not m.hasBody then
			local npc = Party.BodyOf(m.npcId)
			if IsDefined(npc) then
				-- The roster is what the upkeep walks, so a member the machine believes is bodiless
				-- receives no follow commands until this says otherwise.
				Party.BodyBack(m.npcId, npc)
				fixed = fixed + 1
				print('[NCN][ai] ' .. m.npcId .. ': body is back (streamed in again) -- re-linked.')
			end
		end
	end
	return fixed
end

--- How far each party member is from V, in metres, keyed by NPCID.
---
--- MEASURED OFF THE WORLD. This used to read a handle cache that lost its entry the moment a body
--- streamed out, so it showed "no body right now" for somebody standing in front of the player.
--- Party.BodyOf asks the world instead and cannot be stale.
---
--- Keyed by npcId rather than the EntityID hash because that is a string both sides already agree
--- on -- no round trip through the native's u64 to get wrong. The match itself is still on the
--- hash, via Party.MemberAt, so this resolves no identities: one table lookup per nearby body.
---
--- A member the scan cannot see is simply ABSENT from the result. That is the honest answer -- a
--- stale number would read as a live one, and "4m away" about somebody who is not in the world is
--- the worst thing the panel could say. GAME THREAD ONLY.
function AIControl.FollowerDistances()
	local out = {}
	local player = Game.GetPlayer()
	if not IsDefined(player) then return out end

	local ppos
	pcall(function() ppos = player:GetWorldPosition() end)
	if not ppos then return out end

	-- ONE LOOKUP PER MEMBER. Not a proximity scan: CET Lua runs on the GAME THREAD, and this is
	-- sampled a few times a second, so the cost has to be proportional to the party (1-3 people) and
	-- not to the crowd around it. Party.BodyOf is a FindEntityByID on a stored id -- no radius, no
	-- iteration over bystanders, and correct at any distance.
	for _, m in ipairs(Party.List()) do
		local npc = Party.BodyOf(m.npcId)
		if IsDefined(npc) then
			local d
			pcall(function() d = Vector4.Distance(npc:GetWorldPosition(), ppos) end)
			if type(d) == 'number' then out[m.npcId] = d end
		end
	end
	return out
end

function AIControl.UpdateTasks(delta)
	-- WHICH SUB-TICK. init.lua's step trace named this whole function on the 18:12:59 CTD
	-- (2026-08-04): five ticks under one name, so it narrowed the crash to here and no further.
	-- Written only during the first frames after a load (Log owns the window); one integer test
	-- per line for the rest of the session.
	--
	-- Perf keys on the SAME names the load trace uses, so the profile and the crash trace agree.
	-- Wrapped here rather than at init.lua's call site because the follow halves below are inline and
	-- not callable; both modules are file locals now (see the top).

	-- Bringing a follower through a fast travel is the DLL's tick:fast-travel (fast-travel-native.md).

	-- Named NPCs noticing V walking up is native now: the ring's enters arrive as `approach` events
	-- (init.lua -> Facing.OnApproach, native-ring.md).

	-- (V getting in or out of a car with the party is the DLL's tick:car: car-ride-native.md.)

	-- (A follower riding the lift with V is the DLL's tick:lift: lift-ride-native.md.)

	-- The follow upkeep, the catch-up, the settle and the spacing edge are the DLL's tick:follow
	-- (follow-native.md). Lua keeps only the body re-link below: Party's body refs are Lua's.
	followTimer = followTimer + delta

	if followTimer >= followInterval then
		-- No OnAttach hook: a member whose body returned stays bodiless until this re-links them.
		if Party.Count() > 0 then pcall(AIControl.ReacquireBodies) end
		followTimer = followTimer - followInterval
	end
end

-- ==========================================================================
-- RIDING ALONG -- the follower gets in a car
--
-- AIMountCommand via the AI controller: the only CANCELLABLE delivery of the three (MountAIEvent and
-- MountingFacility.Mount cannot be called off mid-walk). isInstant = false makes them WALK to the
-- door and open it instead of appearing in the seat.
--
-- No MountEventOptions: gameMountEventOptions has one named field in RTTI (silentUnmount) and CDPR's
-- own AI mount path attaches no options object. NCA writes three fields that do not exist.
--
-- Design + NCA teardown: docs/design/npc-vehicle-mount.md
-- ==========================================================================

-- The car reads and getting in and out are the DLL's: NCN.ReadMount and friends (vehicles-native.md), NCN.EnterCar /
-- ExitCar (car-ride-native.md).

--- OUR copy of `key`, or nil.
---
--- THE REGISTRY IS SESSION-ONLY, AND THAT IS NOT THE SAME AS THE COPY BEING GONE. The ENTITY is
--- transient (persistSpawn=false), so the engine drops it on a load or a fast travel and never
--- re-creates it. But anyone V has KEPT has a persisted_npcs row, and NCN.ArmRehydrate rebuilds
--- them from it -- position included -- a second or so after the load. So:
---
---   a plain summon        -> gone, and nothing brings it back
---   a promoted/carried NPC -> rebuilt, which is a SPAWN and can mint a duplicate like any other
---
--- Reading nil here therefore means "we hold no copy RIGHT NOW", never "no copy will exist".
---@return string|nil  the entity id's HASH as a string ("10381818ULL"), comparable to what a body
---                    reports via tostring(npc:GetEntityID().hash) -- not the EntityID object.
--- EVERY KEY WE CURRENTLY OWN A BODY FOR. Lowercase, because that is how the registry is keyed
--- (it normalises on the way in, as the native does).
---
--- Exists for the presence sweep. Release can only ever fire for a body we own -- Embodiment.State
--- returns 'ours' from the registry branch and nothing else -- so this IS the release candidate set,
--- and walking it beats walking the whole roster to find the two or three rows that can act.
function AIControl.CopyKeys()
	return (natives().HeldKeys())   -- copy AND service: both are bodies of ours that Release can act on
end

--- The id we ASKED for, as a comparable string. A lookup key, not an answer: correct use is holding
--- a real body and asking "is this one of mine". To ask whether we HAVE a body, use CopyLive.
function AIControl.CopyIdOf(key)
	if type(key) ~= 'string' or key == '' then return nil end
	return hashOf(AIControl.GetCopyId(key))
end

--- Our copy, and whether it ACTUALLY arrived. The registry holds the id the instant CreateEntity
--- accepts; the entity streams in up to 5s later, or never. The id alone is a lookup key, not a body.
---@return string|nil id   the hash string, as CopyIdOf gives it; nil when we hold no claim
---@return boolean live    true ONLY when that entity is in the world right now
local function copyLive(key)
	local raw = AIControl.GetCopyId(key)   -- one registry read for both answers
	if raw == nil then return nil, false end
	-- Resolved fresh from a VALUE, never a kept handle (hazard 5).
	local body
	pcall(function() body = Game.FindEntityByID(raw) end)
	return hashOf(raw), IsDefined(body) and true or false
end

--- MEASURED, because it turned a table lookup into an ENGINE call on three paths that had none:
--- Embodiment.State (1Hz sweep + event), the routine observer (up to 4Hz per live routine), and
--- NCN.ReadBodiesFor. Each is bounded to a handful of candidates, so the arithmetic says cheap --
--- but an uninstrumented hot call is how the 33ms/frame body scan hid (init.lua's own wrapper).
--- Free when Perf is off: Wrap calls straight through on a boolean test.
function AIControl.CopyLive(key)
	return Perf.Wrap('ai:copyLive', copyLive, key)
end

--- True for a copy spawned with `pin = true`: the duplicate handover must leave it alone (the holo
--- studio subject vs the community body that pops in 21m away when V arrives).
function AIControl.CopyPinned(key)
	if type(key) ~= 'string' or key == '' then return false end
	return natives().CheckCopyPinned(key) == true
end


--- Reconcile the roster against the engine. The AIFollowerRole lives on the puppet and survives a
--- load, so after one we can be standing next to a follower we have no record of -- and, the other
--- way, holding a record for someone a quest has since taken back. The engine is the source of
--- truth about a BODY; we are the record of a PERSON (cet/npc/Party.lua).
---
--- Only NPCs who are streamed in get a verdict. Everyone else is LEFT ALONE, not dropped: being out
--- of scan range is not evidence of anything. That asymmetry is Party::Reconcile's whole job.
---
--- AND NEITHER DOES ANYONE SITTING IN A CAR. EnterVehicle clears the follower role ON PURPOSE --
--- leaving it on would walk them straight back out of the seat -- and ExitVehicle hands it back. So
--- for a passenger the engine answers "not a follower" about a suspension WE caused, and taking that
--- as a verdict would drop the whole car load off the roster. A role we removed is not evidence that
--- they left.
function AIControl.RediscoverFollowers()
	local verdicts, found = {}, 0

	for _, row in ipairs(Bodies.Nearby(30.0, 12) or {}) do
		local npc = row.npc
		if IsDefined(npc) then
			local ok, isFol = pcall(AIControl.IsFollower, npc)
			if ok then
				local npcId
				pcall(function() npcId = Party.NpcIdOf(npc) end)
				-- Unread is not on foot: no verdict either way (vehicles-native.md).
				local mount = NCN.ReadMount(Eid.Of(npc))
				local riding = mount == nil or mount.mounted == true
				if npcId and not riding then verdicts[npcId] = isFol and true or false end

				-- V DISMISSED THEM; THE ENGINE DID NOT GET THE MESSAGE. A crowd body keeps its
				-- AIFollowerRole after a release because nothing can remove it, so without this
				-- veto the very next scan would re-recruit exactly the people just let go.
				if isFol and npcId and Party.WasReleased(npcId) then
					verdicts[npcId] = nil   -- and no verdict either: they are not ours to reconcile
					isFol = false
				end

				if isFol then
					local _, isNew = Party.Join(npc, HowKept(VoiceKeyOf(npc), npcId))
					if isNew then
						found = found + 1
						print('[NCN][ai] rediscovered follower: ' .. tostring(row.name)
						      .. ' (the engine still has the role; we had forgotten)')
					end
				end
			end
		end
	end

	for _, npcId in ipairs(Party.Reconcile(verdicts)) do
		print('[NCN][ai] ' .. tostring(npcId) .. ' is no longer following -- something else took '
		      .. 'the role (a quest, a scene). Dropped from the roster.')
	end

	return found
end

--- The `ft` event: the DLL decided a fast travel's followers (fast-travel-native.md); what is left is Lua's.
--- `leave` -- Party's body refs and the release veto are Lua's. `recover` -- the rebuild, promote first and the
--- sheet second: a promoted crowd body's record is a clone only Promote can re-mint, and a cast member never kept
--- has no promote row (summon Panam, fast travel, gone -- measured 2026-08-02 18:43:15). SpawnCopyNearV refuses
--- without a recipe, before it deletes anything, so the fallback cannot guess a record.
function AIControl.OnFastTravelEvent(ev)
	if type(ev) ~= 'table' or type(ev.npcId) ~= 'string' or ev.npcId == '' then return end
	-- From a world we have left: acting on it would rebuild or drop this save's member under the same id.
	local here, whyNot = NCN.SessionEpoch()
	if here == nil then
		print('[NCN][ai] ' .. ev.npcId .. ': the session epoch could not be read (' .. tostring(whyNot) .. ') -- the fast-travel event runs unchecked')
	end
	if type(ev.epoch) == 'number' and here ~= nil and ev.epoch ~= here then
		print(('[NCN][ai] %s: a fast-travel %s from the last world is dropped'):format(ev.npcId, tostring(ev.kind)))
		return
	end
	local key = ev.npcId
	if ev.kind == 'leave' then
		Party.Leave(key, tostring(ev.why or 'lost to a fast travel'))
	elseif ev.kind == 'recover' then
		local okR, spawned = pcall(function() return require('npc/Rebuild').Respawn(key) == true end)
		if not okR then print('[NCN][ai] ' .. key .. ': the rebuild threw -- ' .. tostring(spawned)); spawned = false end
		if spawned then
			print('[NCN][ai] ' .. key .. ': re-spawned at V after the fast travel (copy).')
			return
		end
		local okS, id = pcall(AIControl.SpawnCopyNearV, key)
		if okS and id ~= nil then
			print('[NCN][ai] ' .. key .. ': re-spawned at V after the fast travel '
			      .. '(copy from the sheet -- no promoted row, so this is named cast).')
		else
			print('[NCN][ai] ' .. key .. ': could not re-spawn their copy after the fast travel -- '
			      .. (okS and 'neither Promote nor the sheet has a recipe for them.' or ('the summon threw: ' .. tostring(id))))
		end
	end
end

--- FORGET EVERY BODY. ONE list, because this bug arrives once per table.
---
--- Every table below either holds an entity HANDLE or is keyed on a live body, and a handle only means
--- anything inside the world that made it. IsDefined cannot tell you which world it came from: a
--- deleted entity's slot is reused, so the check passes and hands back somebody else's memory
--- (anim/AnimDouble.lua:236, written from a real crash).
---
--- Two CTDs on 2026-08-04 were this exact shape, one table apart -- `gaze` at 18:12:59 and `noticed`
--- at 18:26:50, both on the first ticks after an in-game load, both found by init.lua's step trace.
--- Fixing the first one alone is how the second happened, so they are listed TOGETHER: a new
--- body-scoped table joins this list, it does not get its own clear at some call site.
---
--- (The ring's `noticed` table was the second; it went native with the ring, 2026-10-17.)
---
--- IN PLACE, not reassigned, so anything already holding one of these tables sees the clear.
---
--- Placed here, below every one of these declarations: a `local` read from a function defined ABOVE it
--- is a different variable that is always nil.
---
--- The pose flags are not here: they are the native gaze row's, dropped on the session epoch, and a
--- FAST TRAVEL (which this also runs on) must not take them.
function AIControl.ForgetBodies()
	require('NCNNatives').ForgetOrders()   -- the native queue drops itself on the session epoch
	require('NCNNatives').ForgetPoseRuns() -- and so do the native pose runs
	require('NCNNatives').ForgetScenePlays() -- and the paired scenes'
	require('NCNNatives').ForgetFollowAll(true) -- the follow samples and look-ats
end

-- RUNS DURING A FAST-TRAVEL LOADING SCREEN, not only on a real session end -- the player goes nil in
-- both, and they are indistinguishable from here. So anything cleared must be state we can afford to
-- lose across a fast travel.
--
-- WHO IS FOLLOWING IS NOT CLEARED HERE, and cannot be: this function cannot tell the two apart. It
-- is dropped from the one place that CAN -- GameSession's OnLoadData/OnEnd, which fire on a genuine
-- load and nowhere else (see init.lua). That is why the roster is native: a Lua table would die on
-- this line, which is exactly what the old followerKeys did and what the ftPending shadow copy was
-- invented to undo.
--
-- If you add state here, ask: "would I want this to survive a fast travel?" If yes, it does not
-- belong in Dispose.
function AIControl.Dispose()
	AIControl.FreeFollowers()
	NCN.CancelAllOrders()
	AIControl.ForgetBodies()   -- every handle into a world that is going away, in one list
	NCN.ForgetFollowAll(false) -- every follow row, the settles' holds and the spacing edge
	-- The combat reading last said goes too, and any member read still pending.
	_combatSaid, _combatToken = nil, _combatToken + 1
	-- The native holder's Lua-written facts, with the queues, warps and fight they mirror.
	natives().ClearHolds()
	_saidSource = {}
	-- (FreeFollowers above restores the stub for anyone still holding a handle -- which is correct
	-- for a save/load, and a no-op during a fast travel because OnDetach has already emptied the list.)
end

return AIControl
