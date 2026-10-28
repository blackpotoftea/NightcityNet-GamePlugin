--[[
npc/Facing.lua — which way an NPC faces: the head through native, the feet through the command queue.

THE HEAD IS NATIVE (docs/design/npc-attention.md §6.3): the look/look-away cycle, the hold while
speaking, the aims and the pose refusals live in world/Attention; the doors below carry Lua's
ownership answer to it. THE FEET ARE NATIVE TOO (ai/BodyTurn, NCN.StartBodyTurn; npc-body-facing.md
§11.9): the gate, the deadband, the step, the rotate and the follow put back. Lua keeps who to face
(AimPoint), the reasons (Aim), and Johnny's re-stage. Moved out of npc/Gaze.lua with the ring (native
since; its enters arrive as `approach`) and the [TO:] matching (turn/Mentions), §10.
]]

local Eid = require('identity/Eid')
local NCN = require('NCNNatives')
local Log = require('Log')

local Facing = {}

-- The native gaze's key. nil = unreadable, which every door below refuses rather than guesses.
local function eidOf(body)
	local e = IsDefined(body) and Eid.Of(body) or nil
	return (e ~= nil and e ~= '') and e or nil
end

-- A write the native side never got must not read as done: said once per door.
local _undelivered = {}
local function delivered(door, ok, why)
	if ok == nil and not _undelivered[door] then
		_undelivered[door] = true
		print(('[NCN][gaze] %s not delivered -- %s (said once)'):format(door, tostring(why)))
	end
end

--- WHO `npc` IS LOOKING AT INSTEAD OF V: their eid string, or nil for V (or no row).
function Facing.GazeTargetOf(npc)
	local id = eidOf(npc)
	local row = id and NCN.ReadGaze(id)
	local t = type(row) == 'table' and row.target or nil
	return (type(t) == 'string' and t ~= '') and t or nil
end

--- The studio lens: a look of its own. `target` is the lens body or its eid string (the DLL holds the lens);
--- nil takes it off; `renew` sends it again unchanged, which the studio does on its cycle.
function Facing.LookAtCamera(npc, target, opts, renew)
	local id = eidOf(npc)
	if not id then return false, 'no body' end
	opts = opts or {}
	local at = nil
	if type(target) == 'string' then
		at = target ~= '' and target or nil
	elseif IsDefined(target) then
		at = eidOf(target)
	end
	-- A target that was asked for and did not resolve must not reach the native as nil: that is "take
	-- the look off", and the studio would log its gaze as on the lens while nothing looked at it.
	if target ~= nil and at == nil then return false, 'the lens target did not resolve to an eid' end
	return NCN.WriteGazeCamera({
		eid = id,
		target = at,
		parts = { head = opts.headWeight, headSuppress = opts.headSuppress, eyes = opts.eyes == true,
		          eyesWeight = opts.eyesWeight, speed = opts.transitionSpeed },
		renew = renew == true,
	})
end

--- In one of OUR host animations? The native gaze row holds it (AnimLibrary writes WriteGazePose);
--- the feet read it here, since a turn mid-pose is a re-host. Unreadable reads as not.
local _poseUnreadSaid = false
function Facing.IsAnimating(npc)
	local id = eidOf(npc)
	if not id then return false end
	local row, why = NCN.ReadGaze(id)
	if row == nil and not _poseUnreadSaid then
		_poseUnreadSaid = true
		print('[NCN][gaze] pose flag unreadable, read as not animating -- ' .. tostring(why) .. ' (said once)')
	end
	return type(row) == 'table' and row.animating == true
end

--- Start (or restart) the look/look-away cycle. -> ok, why (refused when the pose owns the head).
function Facing.BeginGaze(npc)
	local eid = eidOf(npc)
	if not eid then return false, 'no-body' end
	local ok, why = NCN.StartGaze(eid)
	Log.Trace(('[NCN][gaze] %s glance cycle %s -- %s'):format(eid, ok and 'begins' or 'refused', tostring(why)))
	return ok, why
end

--- Stop the cycle. Only ours: a native row exists only because something of ours started it.
function Facing.EndGaze(npc)
	local eid = eidOf(npc)
	if not eid then return end
	delivered('EndGaze', NCN.EndGaze(eid))
	Log.Trace(('[NCN][gaze] %s glance cycle ends'):format(eid))
end

-- A HEARING radius -- how far a spoken line carries -- and shared: the bark mute silences the vanilla
-- barks of people who can hear V, and the GameMaster wakes on somebody within earshot. The centroid borrows
-- it; a second conversational radius that can drift from the first is a second copy of one judgement.
local CONVERSATION_RANGE_M = 6.0

-- ---------------------------------------------------------------------------------------------
-- FACING -- WHAT SETS THE FEET OFF is three things and nothing else: V walks up, V speaks to them,
-- or another NPC addresses them. Taking a turn is NOT one of them; that made an NPC pivot every time
-- they spoke. Whether they may turn and how is the DLL's (ai/BodyTurn); docs/design/npc-body-facing.md.

-- The game's LuaJIT has math.atan2; Lua 5.4 dropped it for a two-argument math.atan, and the headless
-- test runs under 5.4. Bind it once, or the arithmetic passes
-- in game and dies under the harness.
local atan2 = math.atan2 or math.atan

--- HOW FAR OFF BEFORE THE BODY MOVES: the DLL's (ai/BodyTurn), live-written by the panel. nil = could
--- not ask, which no caller may read as "the neck covers it".
function Facing.Deadband()
	local t = NCN.ReadBodyTurn()
	return type(t) == 'table' and tonumber(t.deadband) or nil
end

--- JOHNNY'S OWN BAND, because he turns by re-staging rather than rotating. 100 is sized for a rotate,
--- where the failure is an owl; his failure is the opposite -- a rebuilt pose and a fullscreen glitch
--- bought for a drift nobody would have noticed. Wide enough that standing talking to him does not
--- re-stage on every line, tight enough that walking round behind him does. Live-writable like its
--- sibling, so it tunes in one session rather than one restart per guess.
Facing.JOHNNY_DEADBAND_DEG = 35.0

--- NO SECOND BAND FOR MID-ANIMATION (there was briefly one at 150 degrees). In one of our poses a
--- turn is not a rotate, it is a RE-HOST -- AnimLibrary.Reface respawns the workspot and re-mounts
--- them -- so at ANY angle the body snaps round mid-pose. So `our-anim` is a flat refusal and the
--- head and eyes carry it. Known cost: this is the pre-2026-08-05 behaviour, where somebody put into
--- stand_idle facing a wall stays facing that wall. Turn them before mounting the pose, not after.
---
--- JOHNNY IS THE ONE EXCEPTION, and JOHNNY_DEADBAND_DEG above is why he needs a band rather than the
--- flat refusal: for him the mid-pose snap is the FEATURE, so the question stops being "may we turn
--- him" and becomes "is it worth a rebuilt pose" -- which is a threshold, not a veto.

--- WHEN A DIRECTION STOPS EXISTING, for Johnny's seat and the in-pose measure below: the twin of
--- ai/BodyTurn's kAimMinM, which the DLL also hands back in NCN.ReadBodyTurn().aimMinM.
local AIM_MIN_M = 0.25
Facing.AIM_MIN_M  = AIM_MIN_M

--- THE GAME MEASURES YAW FROM +Y, NOT +X. `Vector4.Heading` is atan2(-x, y), yaw 0 faces +Y
--- (the DLL's anim/OrbitCam.cpp, and AnimLibrary.lua:362 uses the same form). atan2(dy, dx) is off by
--- ninety degrees and looks almost right, which is the expensive kind of wrong.
function Facing.HeadingDeg(dx, dy)
	return math.deg(atan2(-dx, dy))
end

--- Signed difference in degrees, -180..180. The wrap is not optional: a bare subtraction reports 350
--- for a ten-degree turn, and every deadband test would pass while the body span the long way round.
function Facing.YawDelta(fromYaw, toYaw)
	return ((toYaw - fromYaw + 180) % 360) - 180
end

--- The middle of several people. nil for an empty list, so a caller cannot spend (0,0,0) as a place.
function Facing.Centroid(points)
	local n, x, y, z = 0, 0.0, 0.0, 0.0
	for _, p in ipairs(points or {}) do
		if p and type(p.x) == 'number' and type(p.y) == 'number' then
			n, x, y, z = n + 1, x + p.x, y + p.y, z + (tonumber(p.z) or 0.0)
		end
	end
	if n == 0 then return nil end
	return { x = x / n, y = y / n, z = z / n }
end

--- TURN `npc`'s BODY toward `pos`, if they are ours to turn and it is worth doing: the DLL's whole
--- decision and the orders (NCN.StartBodyTurn). `label` names the aim in its log line.
---
--- @return boolean turned, string why, number|nil deltaDeg
---
--- `why` is set on SUCCESS TOO: a withheld turn is indistinguishable from a broken one from outside.
function Facing.FaceTarget(npc, pos, label)
	if not IsDefined(npc) then return false, 'no-body' end
	if not (pos and type(pos.x) == 'number' and type(pos.y) == 'number') then return false, 'no-aim' end

	local aim = pos
	if type(pos.z) ~= 'number' then
		local here
		pcall(function() here = npc:GetWorldPosition() end)
		aim = { x = pos.x, y = pos.y, z = (here and tonumber(here.z)) or 0.0 }
	end
	local turned, why, delta = NCN.StartBodyTurn(npc, aim, label)
	if turned == nil then
		print('[NCN][gaze] body turn not asked -- ' .. tostring(why))
		return false, 'unasked: ' .. tostring(why)
	end

	-- JOHNNY TURNS BY GLITCHING, AND `our-anim` IS WHERE THAT HAPPENS. Mid-pose everybody else gets no
	-- turn (a turn there is a RE-HOST); for an engram the re-stage under johnny_teleport_start is the feature.
	if why == 'our-anim' and require('npc/Johnny').IsBody(npc) then
		-- HE STILL NEEDS TO ACTUALLY BE FACING THE WRONG WAY. Measured 2026-08-31 15:10:58: a full host
		-- respawn plus a fullscreen glitch for a turn of ONE degree, on every line submitted. His band
		-- is his own and much tighter than the body deadband.
		local jHere, jYaw
		pcall(function()
			jHere = npc:GetWorldPosition()
			jYaw  = npc:GetWorldYaw()
		end)
		if jHere and type(jHere.x) == 'number' and type(jYaw) == 'number' then
			local jdx, jdy = pos.x - jHere.x, pos.y - jHere.y
			if math.sqrt(jdx * jdx + jdy * jdy) >= AIM_MIN_M then
				local jd = Facing.YawDelta(jYaw, Facing.HeadingDeg(jdx, jdy))
				if math.abs(jd) < Facing.JOHNNY_DEADBAND_DEG then
					return false, ('johnny: already facing you (%.0f deg)'):format(jd)
				end
			end
		end
		-- REFACE FIRST, EFFECT ONLY IF IT TOOK. The glitch is there to mask the re-host snap, so
		-- firing it before knowing whether anything moves means a body that Reface REFUSES still
		-- flashes -- and it refuses every seated pose (`place ~= 'self'`, i.e. rooted furniture),
		-- which is a case this feature reaches by design.
		local okR, refaced, whyR = pcall(function()
			return require('anim/AnimLibrary').Reface(npc, pos)
		end)
		if okR and refaced then
			local okFx, whyFx = NCN.BodyEffect(npc, NCN.JohnnyFx('appear'), -1)
			if not okFx then print('[NCN][facing] johnny glitch refused: ' .. tostring(whyFx)) end
			return true, 'johnny glitched round'
		end
		-- A SEATED JOHNNY NEEDS NO TURN and this is not a failure: the seat was chosen because it
		-- already faces V (npc/Johnny.SeatFacingV), so "rooted" is the expected answer there.
		return false, 'johnny: ' .. tostring(whyR or refaced or 'reface refused')
	end
	return turned, why, delta
end

--- WHERE SHOULD `npc` BE LOOKING while they answer? Returns (pos|nil, label, addresseeBody|nil).
---
--- `toNpcId` nil = V, which is every caller but an exchange.
---
--- THE BODY TOO: a position turns the feet, the eyes need a live entity to anchor on. Resolving the
--- addressee a second time in OnTurnStart would be two chances to disagree about who is spoken to.
---
--- TWO RULES, and the difference is deliberate:
---   addressee is an NPC -> face THAT NPC. V is a bystander to their exchange, and averaging her in
---                          would leave both speakers addressing the space between her and each other.
---   addressee is V      -> face the middle of V and any party member standing with her. That is the
---                          "several people" case, and a centroid is what stops a pivot per line.
function Facing.AimPoint(npc, toNpcId)
	local here
	pcall(function() here = npc:GetWorldPosition() end)

	-- An addressee who is not V: their body, from the exchange first (a crowd body carries no npcId
	-- the nearby scan would have indexed) and then the roster.
	if type(toNpcId) == 'string' and toNpcId ~= '' then
		local body
		pcall(function() body = require('turn/Reply').BodyOf(toNpcId) end)
		if not IsDefined(body) then
			pcall(function() body = require('npc/Party').BodyOf(toNpcId) end)
		end
		if not IsDefined(body) then return nil, toNpcId end
		local p
		pcall(function() p = body:GetWorldPosition() end)
		return p, toNpcId, body
	end

	local player = Game.GetPlayer()
	if not IsDefined(player) then return nil, 'V' end
	local pp
	pcall(function() pp = player:GetWorldPosition() end)
	if not pp then return nil, 'V' end

	local group, n = { pp }, 0
	if here then
		local members = {}
		pcall(function() members = require('npc/Party').Bodies() end)
		for _, other in pairs(members) do
			-- ONE pcall PER BODY, not one around the loop: the first unreadable member would abort the
			-- scan and the centroid would still come back, confidently, computed from a subset.
			pcall(function()
				-- Not the speaker: their own position drags the centroid toward their own feet, which
				-- is the degenerate case FaceTarget refuses.
				if IsDefined(other) and other ~= npc then
					local bp = other:GetWorldPosition()
					local dx, dy = bp.x - here.x, bp.y - here.y
					if math.sqrt(dx * dx + dy * dy) <= CONVERSATION_RANGE_M then
						group[#group + 1] = bp
						n = n + 1
					end
				end
			end)
		end
	end

	return Facing.Centroid(group), (n > 0) and ('V +' .. n) or 'V'
end

--- TURN `npc` TO FACE whoever `toNpcId` names -- nil = V (and any party member standing with her).
---
--- WHAT TURNS SOMEBODY, and the list is deliberately short: **V walks up to them** (the proximity
--- ring's enter, the `approach` event) or **somebody speaks to them** (init.lua's vSpokeTo for V,
--- Facing.OnTurnStart for an NPC). Nothing else. It used to fire on every turn a body TOOK, so an
--- NPC pivoted each time they opened their mouth.
---
--- SPEAKS, not "opens the box": vSpokeTo hangs off the SUBMIT, not off noteTurnStart, which runs
--- when the input box opens. Four cancelled boxes spent four whole-body turns on 2026-08-17 21:45.
---
--- ONE LINE PER DECISION, WITH THE NUMBERS: the DLL writes it to the brain log (`[gaze] <eid> TURNED |
--- withheld: ...`); only an aim that never resolved is said here, since the DLL is never asked.
---
--- `aimPos`/`aimLabel` OVERRIDE the resolution, for a caller holding the body already (OnTurnStart
--- has the speaker in hand). nil = resolve from `toNpcId`, which is every other caller.
function Facing.TurnTo(npc, toNpcId, aimPos, aimLabel)
	if not IsDefined(npc) then return false, 'no-body' end

	local aim, label = aimPos, aimLabel
	if not aim then aim, label = Facing.AimPoint(npc, toNpcId) end
	local turned, why = Facing.FaceTarget(npc, aim, label)
	if why == 'no-aim' then
		print(('[NCN][gaze] %s withheld: no-aim | %s is NOWHERE'):format(Eid.Of(npc) or '?', tostring(label)))
	end
	return turned, why
end

--- A TURN IS STARTING. `speaker` is the body about to talk; `toNpcId` is who to, nil = V.
---
--- Called from init.lua's turnStarted, which every turn-start site (and Reply's phone beats, injected) goes
--- through once StartTurn has succeeded.
---
--- TWO DIFFERENT PEOPLE, and that split is the whole of this function:
---   the SPEAKER's EYES   -> the addressee, or an NPC answering an NPC keeps their eyes on V.
---   the ADDRESSEE's BODY -> the speaker. BEING SPOKEN TO turns you round; taking a turn does not.
---
--- V IS NEVER THE ADDRESSEE HERE: `toNpcId` nil means the line is aimed at V, who turns herself, so
--- that case is only the eyes. V speaking TO somebody is init.lua's vSpokeTo.
function Facing.OnTurnStart(speaker, toNpcId)
	if not IsDefined(speaker) then return false, 'no-body' end

	local _, _, addressee = Facing.AimPoint(speaker, toNpcId)

	-- THE SPEAKER, through Facing.Aim on reason `turn`. Taking a turn is not being addressed, so this
	-- is the eyes -- but the angle still decides. Aim owns the paired-scene and asleep refusals, and
	-- downgrades to head-only in a solo workspot instead of skipping the whole thing.
	Facing.Aim(speaker, IsDefined(addressee) and addressee or nil, 'turn')

	-- TWO DIFFERENT FACTS, TWO REASONS:
	--   no toNpcId       -> the line is aimed at V, who turns herself. Nothing to do, correctly.
	--   toNpcId, no body -> the addressee is STREAMED OUT or was never in the roster.
	if not IsDefined(addressee) then
		local named = type(toNpcId) == 'string' and toNpcId ~= ''
		return false, named and ('addressee-gone: ' .. toNpcId) or 'addressee-is-V'
	end

	-- THE ADDRESSEE TURNS, aimed at the speaker's POSITION rather than at their npcId: round-tripping
	-- a crowd body through an id resolves to nil, and AimPoint answers nil-id with "V".
	local sp
	pcall(function() sp = speaker:GetWorldPosition() end)
	-- REFUSE RATHER THAN FALL BACK: a nil aim reaches TurnTo as "resolve it yourself", which is V.
	if not (sp and type(sp.x) == 'number') then return false, 'speaker-unreadable' end
	local ok, moved, why = Facing.Aim(addressee, speaker, 'spoken-to')
	if not ok then return false, why end
	return moved, why
end

-- ================================================================================================
-- ONE AIM. Design: docs/design/npc-body-facing.md section 13.
--
-- THE ANGLE DECIDES WHICH PART MOVES, not the caller and not the reason:
--   under the deadband      -> head and eyes; the neck covers it and no command is sent
--   at or over it           -> head, eyes, and the stepping body rotate
--
-- A REASON SAYS WHAT HAPPENED, never which bone to move. It decides only whether to aim at all and
-- how long the look is held.
-- ================================================================================================

--- What a caller may say happened. Anything else is a bug in the caller, not a default.
---
--- TWO QUESTIONS: `body` answers *may the feet move at all*; the DEADBAND then answers *do they need
--- to*. Being ADDRESSED turns you round; merely taking a turn does not (npc-body-facing.md §11.5).
local AIM_REASONS = {
	['told']       = { body = true,  immediate = true }, -- their line carried [TO: X]
	['spoken-to']  = { body = true,  immediate = true }, -- somebody addressed them
	['approach']   = { body = true  },   -- V crossed the proximity ring
	['turn']       = { body = false, immediate = true }, -- the speaker's eyes follow the addressee
	['idle']       = { body = false },   -- nobody is talking
}

local _Anim
local function animLib()
	if _Anim == nil then
		local ok, m = pcall(require, 'anim/AnimLibrary')
		_Anim = (ok and type(m) == 'table' and m.CurrentActionInfo) and m or false
	end
	return _Anim or nil
end

--- IS THE POSE THEY ARE IN WORTH KEEPING, when a turn needs their feet?
---
--- `stand_idle` conveys nothing -- its only tag is "standing around" -- so a workspot that exists
--- purely to plant them is pure cost when a turn is wanted. Every other pose IS the character doing
--- something, and a seated person genuinely cannot swivel anyway. No tags at all -> treat it as an
--- activity, because the safe answer to "we cannot tell" is the one that breaks nothing.
---@return boolean contentless, string|nil id
local function posePlantsThemForNothing(npc)
	local A = animLib()
	if not A then return false, nil end
	local ok, cur = pcall(A.CurrentActionInfo, npc)
	if not ok or type(cur) ~= 'table' then return false, nil end
	local tags = cur.tags
	if type(tags) ~= 'table' or #tags == 0 then return false, cur.id end
	for _, t in ipairs(tags) do
		if tostring(t):lower() ~= 'standing around' then return false, cur.id end
	end
	return true, cur.id
end

--- HOW FAR ROUND IS `pos` FROM WHERE `npc` IS FACING? Read-only -- FaceTarget answers the same
--- question but turns them while it does, and the pose decision has to be made BEFORE the turn.
--- Returns (deg, why) -- never a bare nil: "too close" and "could not read" are different facts.
---@return number|nil deg, string|nil why
local function turnNeeded(npc, pos)
	if not (pos and type(pos.x) == 'number') then return nil, 'no-aim' end
	local px, py, yaw
	pcall(function()
		local p = npc:GetWorldPosition()
		px, py, yaw = p.x, p.y, npc:GetWorldYaw()
	end)
	if type(px) ~= 'number' or type(yaw) ~= 'number' then return nil, 'unreadable' end
	local dx, dy = pos.x - px, pos.y - py
	if math.sqrt(dx * dx + dy * dy) < AIM_MIN_M then return nil, 'too-close' end
	return Facing.YawDelta(yaw, Facing.HeadingDeg(dx, dy)), nil
end

--- AIM `npc` AT SOMEBODY. `at` is a body, or nil meaning V. `reason` is one of AIM_REASONS.
---
--- The ANGLE decides whether the body turns; `reason` decides only whether to aim and how long the
--- look is held. Returns three things because "did not aim" and "aimed, head only" are different.
---
--- NOT GATED ON A CALL HERE. That gate is per-TURN, not per-body -- it needs the requestId -- so it
--- stays at the caller, where Call.IsTurn can answer it.
---@return boolean ok, boolean movedBody, string why
function Facing.Aim(npc, at, reason)
	if not IsDefined(npc) then return false, false, 'no-body' end
	local rule = AIM_REASONS[reason]
	if not rule then return false, false, 'bad-reason' end

	local id = eidOf(npc)
	if not id then return false, false, 'no-id' end
	-- A NAMED TARGET THAT IS NOT THERE IS A REFUSAL, and it says so. nil is not that -- nil means V.
	if at ~= nil and not IsDefined(at) then return false, false, 'target-gone' end
	local atId = nil
	if at ~= nil then
		atId = eidOf(at)
		if not atId then return false, false, 'target-unreadable' end
	end

	-- THE HEAD IS NATIVE: the pose refusals, self, the target and the cycle (world/Attention). Not
	-- ours = the target is recorded and nothing is driven; the feet below must not move them either.
	local ours = false
	pcall(function() ours = require('npc/Actions').OwnsBody(npc) == true end)
	local okHead, whyHead = NCN.WriteGazeAim(id, atId, reason, ours)
	if not okHead then return false, false, whyHead end
	if not ours then return true, false, whyHead end

	-- MAY THE FEET MOVE AT ALL? Taking a turn is not being addressed, so `turn` and `idle` stop here
	-- with the eyes done -- V turns herself, and V speaking TO somebody already turns the listener
	-- through init.lua's vSpokeTo.
	if not rule.body then return true, false, 'head-only: ' .. reason .. ' does not turn the feet' end

	local pos, label
	if at == nil then
		pos, label = Facing.AimPoint(npc, nil)
	else
		local okP, p = pcall(function() return at:GetWorldPosition() end)
		if not (okP and p and type(p.x) == 'number') then
			return true, false, 'head-only: target position unreadable'
		end
		pos   = p
		label = Eid.Of(at) or 'target'
	end
	if not pos then return true, false, 'head-only: no aim point' end

	-- ...AND DO THEY NEED TO? A WORKSPOT PINS THE BODY. THE ANGLE IS MEASURED FIRST, deliberately: a
	-- turn the neck can cover must never cost anybody their animation.
	if Facing.IsAnimating(npc) then
		local deg, why = turnNeeded(npc, pos)
		if deg == nil then
			-- NOT "the neck covers it" -- we could not measure.
			return true, false, 'head-only: cannot measure the turn (' .. tostring(why) .. ')'
		end
		local band = Facing.Deadband()
		if band == nil then return true, false, 'head-only: the deadband did not read' end
		if math.abs(deg) < band then
			return true, false, 'head-only: the neck covers it'
		end
		-- JOHNNY IS THE EXCEPTION, AND THIS IS THE ONLY PLACE THE APPROACH CAN REACH HIM: every branch
		-- in this block returns, so an animating body never falls through to TurnTo. After the
		-- deadband, deliberately. An ID COMPARE, not a derive -- it never spends PinFaceOnce.
		local okJ, isJohnny = pcall(function() return require('npc/Johnny').IsBody(npc) end)
		if okJ and isJohnny then
			local turned, whyJ = Facing.TurnTo(npc, nil, pos, label)
			return true, turned and true or false, tostring(whyJ or 'johnny')
		end

		local contentless, poseId = posePlantsThemForNothing(npc)
		if not contentless then
			-- SITTING, SMOKING, SHOWERING: the pose IS the character doing something. The reason SAYS
			-- the turn was wanted and refused -- "head-only" on its own read as success.
			return true, false, ('head-only: %s owns the feet (%d deg wanted)')
				:format(tostring(poseId or 'a pose'), math.floor(math.abs(deg) + 0.5))
		end
		-- NOT STOPPED FROM HERE. Calling AnimLibrary.Stop inside the aim CTD'd (2026-08-23 20:03:01):
		-- the workspot host spawns asynchronously, and Stop on the same tick tore it down mid-spawn.
		return true, false, ('head-only: %s owns the feet (%d deg wanted) -- exit not built')
			:format(tostring(poseId or 'a pose'), math.floor(math.abs(deg) + 0.5))
	end

	local turned, why = Facing.TurnTo(npc, nil, pos, label)
	return true, turned and true or false, tostring(why or (turned and 'turned' or 'head-only'))
end

local _ownsBrokeSaid = false   -- a broken ownership read is said once, not at the ring's cadence

--- The native ring's `approach` (init.lua): V came within earshot of `body`, this frame's. Ours only turn to
--- look; a vanilla NPC already has the reaction AI that notices V walking up.
function Facing.OnApproach(body)
	if not IsDefined(body) then return end
	local okO, ours = pcall(function() return require('npc/Actions').OwnsBody(body) == true end)
	if not okO then
		if not _ownsBrokeSaid then
			_ownsBrokeSaid = true
			print('[NCN][facing] approach: ownership did not read -- ' .. tostring(ours) .. ' (said once)')
		end
		return
	end
	if ours then Facing.Aim(body, nil, 'approach') end
end

return Facing
