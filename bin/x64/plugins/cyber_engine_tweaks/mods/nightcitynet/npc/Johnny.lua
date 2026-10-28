--[[
npc/Johnny.lua -- where Johnny appears, which way he is facing, and when he stops being there.

Design: docs/design/johnny-presence.md (S4 placement, S4a the leash) and johnny-apparition.md (the
effects). This is the policy on top of machinery that already exists -- it spawns nothing new, bakes
nothing, and adds no native.

THE ONE RULE THE WHOLE FILE FOLLOWS: he is an engram in V's head, so he never WALKS anywhere and he
is never seen arriving. He appears already in a pose, already facing V, or he does not appear. Every
decision below is that sentence applied to one more case.

WHY HE IS NEVER A FOLLOWER. `follow = false` keeps him out of Party and Spacing, which is not a
detail: the spacing loop holding somebody at 1.8m from V IS the walking-with behaviour this design
rules out. The debug panel spawned him with follow defaulting TRUE, which is why he read as a crowd
extra wandering about.

WHY THE SPAWN NEEDS `at`, NOT JUST `dist`. SpawnCopyNearV sets es.orientation to V's OWN rotation, so
a body placed 2m along V's forward faces the same way V does -- i.e. its back is to V, by
construction, before any animation is involved. `opts.at` is the only way to hand it a facing.

A SEAT IS ONLY USED IF IT ALREADY FACES V. That is what makes "turn him round when he is sitting"
unnecessary rather than unsolved: a seated pose is authored against its furniture, so re-hosting it
at a new yaw pivots him off the chair (AnimLibrary.Reface refuses `place ~= 'self'` for exactly this).
Choosing the seat on its facing means the case never arises.
]]

local Johnny = {}

local Cron = require('lib/Cron')
local Eid = require('identity/Eid')
local Bodies = require('identity/Bodies')
local Facing = require('npc/Facing')      -- HeadingDeg / YawDelta: the one yaw convention
local NCN = require('NCNNatives')

-- The panel's chosen appear/vanish effect, held by the DLL until his body is released (johnny-apparition.md).
local function playFx(ent, slot)
    local ok, why = NCN.BodyEffect(ent, NCN.JohnnyFx(slot), -1)
    if not ok then print('[NCN][johnny] ' .. slot .. ' effect refused: ' .. tostring(why)) end
end

local _AIControl, _AnimLibrary, _Targeting, _FloorZ

function Johnny.Init(d)
    d = d or {}
    _AIControl   = d.AIControl
    _AnimLibrary = d.AnimLibrary
    _Targeting   = d.Targeting
    -- (x, y, seedZ) -> z, known, how, dz (NCN.ReadFloorZ). Injected, so a test can hand it a floor.
    _FloorZ      = d.FloorZ
end

--- The spawn key. Everything about him keys on the voiceTag, not an EntityID -- a fresh copy IS
--- "johnny" to voice, memory and AI ([[npcid-is-four-keys]]).
Johnny.KEY = 'johnny'

--- OURS, not Character.Silverhand: that record is gated behind a gamePhantomEntityComponent whose
--- phantomVisibleStates are { RootMotion, Workspot }, so under a walk order he is a real puppet the
--- engine declines to draw. ncn_johnny.ent is that template with the one component deleted.
--- The recipe is the `spawn` block on JohnnySilverhand.json, so a spec-less spawn cannot get the other one.

--- HOW FAR IN FRONT OF V HE MATERIALISES. Close enough to read as present, far enough not to be
--- inside the camera.
local STAND_MIN_M, STAND_MAX_M = 2.2, 3.4

--- HOW FAR OFF V'S FACING HE MAY APPEAR. Not directly ahead every time -- that reads as scripted --
--- but comfortably inside the frame.
---
--- 35, WAS 55. At 55 he could land at the very edge of the screen or just past it, which is the same
--- failure as spawning behind: the player has to go looking for an apparition, and an apparition you
--- hunt for is not one.
local STAND_ARC_DEG = 35.0

--- HE MUST BE IN FRONT OF V, whichever route placed him.
---
--- THE SEAT PATH FORGOT THIS ENTIRELY. It asked only whether the SEAT faces V -- so a chair behind
--- them that happened to point their way qualified, and he materialised out of shot. Measured
--- 2026-08-31 12:09:40 and 12:10:38: two summons, both seated, neither in view.
local FOV_DEG = 60.0

--- SEATS: how far to look, and how far off "facing V" a seat may be and still be used.
---
--- 60 degrees for the seat's own aim is generous on purpose. The seat is not aiming at V, it is
--- aiming ROUGHLY at them, and a sitting man a little off-axis reads as a man sitting rather than a
--- mannequin pointed at the player.
---
--- 6m, WAS 12. Twelve metres crosses rooms: he appeared at a bathroom sink through a doorway, which
--- is a real seat, genuinely pointing at V, and completely wrong. There is no line-of-sight test
--- available here, so the radius IS the room test -- keep it inside one.
local SEAT_RADIUS_M, SEAT_CONE_DEG = 6.0, 60.0

--- WHAT COUNTS AS A SEAT HE MAY APPEAR IN. Taken from the manifest's own `match` vocabulary rather
--- than a substring of `sit_`, which caught toilets and anything else whose workspot name happens to
--- carry it. A chair, a couch, a bench, a barstool -- furniture somebody sits on to be somewhere,
--- not to do something.
local SEAT_MATCH = { 'sit_chair', 'sit_couch', 'sit_bench', 'sit_barstool', 'barstool' }
--- ...and what it must never be, whatever else the name says.
local SEAT_REJECT = { 'toilet', 'sink', 'bath', 'shower', 'bed' }

--- THE LEASH, and it is HIS ALONE (johnny-presence.md S4a). Do not reuse Embodiment's 60/80: those
--- are a proxy for the streamed bubble, and this is a FICTION rule -- he is in V's head, so a body
--- more than a few paces away is the wrong image.
---
--- ONE NUMBER, NOT TWO, AND THE HYSTERESIS ARGUMENT DOES NOT APPLY HERE. It was written with a
--- second threshold and a comment borrowed from Embodiment about oscillation at the edge -- but that
--- failure needs something that RE-SUMMONS, and nothing does: he is summoned deliberately and
--- dismissed once. A second number with no job is worse than none, because it reads as a guarantee
--- the code does not make. If an automatic summon is ever built, the gap comes back with it.
local RELEASE_M = 13.0

--- HIS OWN AUTHORED POSES, not the generic ones, and the reason is measurable rather than a matter
--- of taste. From data/pose_workspots.tsv:
---
---   generic seated (ncn_sit_idle)          entry_anim 20, and make_seated_workspots.py sets the
---                                          ACTIVITY sequence to loop -- so you watch him lower
---                                          himself into the chair and then eat, or use a phone
---   johnny__sit_chair_lean_back__...__01   entry_anim 0, ONE sequence, 4 clips
---
--- Zero entry animations is what "he was already sitting there" needs; one sequence is what stops
--- the shuffle picking an activity. `clips` is variation WITHIN the pose, which is wanted -- nine
--- clips of him smoking is nine ways of standing there, not nine activities. These play through the
--- dynamic pool: no bake, no manifest row.
---
--- Every standing row is also `placeable`, i.e. needs no geometry -- which is why the rail and wall
--- leans are left out despite being his.
---
--- `action` is the manifest row borrowed for slot bookkeeping and the PROP. The cigarette is ours to
--- attach -- these resources declare no item -- so a smoking workspot must borrow `smoke` and a
--- bare-handed one must not, or he mimes it or holds one for no reason.
--- PATHS ARE EXACT AND WERE CHECKED AGAINST data/pose_workspots.tsv, not typed from the file name.
--- Five of these live somewhere other than where the name suggests -- the ground/ subfolder holds
--- some of his standing poses and not others, and every quest one sits under a SCENE folder
--- (sq006_02b_investigation, q110_13_alt_intro, sq032_03_third_episode). A wrong path does not throw:
--- the mount lands on nothing and renders as a bind pose, i.e. a T-pose with no error anywhere.
local STANDING = {
    -- Bare-handed
    { action = 'stand_idle', ws = 'base\\workspots\\main_characters\\johnny\\johnny__stand_ground__stand_around__02.workspot' },   -- 4 clips
    { action = 'stand_idle', ws = 'base\\workspots\\main_characters\\johnny\\ground\\johnny__stand_ground_lean_left__idle__01.workspot' },
    { action = 'stand_idle', ws = 'base\\workspots\\main_characters\\johnny\\johnny__stand_ground_glasses__stand_around__02.workspot' },  -- 3 clips
    { action = 'stand_idle', ws = 'base\\workspots\\quest\\side_quests\\sq006\\sq006_02b_investigation\\sq006__johnny__stand__stand_around__01.workspot' },  -- 6 clips
    -- Smoking. `smoke` carries Items.cigarette_i_stick -> AttachmentSlots.WeaponRight.
    { action = 'smoke',      ws = 'base\\workspots\\main_characters\\johnny\\johnny__stand_ground_cigarette__idle__01.workspot' },  -- 9 clips
    { action = 'smoke',      ws = 'base\\workspots\\quest\\main_quests\\part1\\q110\\q110_13_alt_intro\\q110__johnny__stand_ground_cigarette__idle__01.workspot' },  -- 8 clips
    { action = 'smoke',      ws = 'base\\workspots\\quest\\side_quests\\sq006\\sq006_02b_investigation\\sq006__johnny__stand_cigarette__stand_around__01.workspot' },
}

--- Seated. `place = 0` in the index -- authored against a chair, which is exactly what we have,
--- because a seat was chosen before he was placed.
local SEATED = {
    { action = 'seated', ws = 'base\\workspots\\main_characters\\johnny\\johnny__sit_chair_lean_back__sit_around__01.workspot' },   -- 4 clips
    { action = 'seated', ws = 'base\\workspots\\main_characters\\johnny\\johnny__sit_chair_lean_front__sit_around__01.workspot' },  -- 8 clips
    { action = 'seated', ws = 'base\\workspots\\main_characters\\johnny\\johnny__sit_chair_lean_front__sit_around__03.workspot' },  -- 4 clips
    { action = 'smoke',  ws = 'base\\workspots\\main_characters\\johnny\\johnny__sit_chair_lean_front_cigarette__sit_around__01.workspot' }, -- 8 clips
    { action = 'smoke',  ws = 'base\\workspots\\quest\\side_quests\\sq032\\sq032_03_third_episode\\sq032__johnny__sit_chair_cigarette__sit_around__02.workspot' },  -- 9 clips
}

local _wantPose            -- the pose id chosen for the spawn, read by onSpawned
local _leaving = false     -- Dismiss has asked the unsummon; IsUp stays true until its delete lands
local _conjureOn = true    -- ui.johnny_appears_when_named: may his name put him in the world (johnny-conjure.md §3.4)
local _gateSaid  = false   -- the quest fact would not read: said once a session, not once a press

--- THE FACT THAT MEANS THE RELIC HAS A JOHNNY TO SHOW: the heist is over (31 setters, 68 readers), and he appears in
--- V's apartment as that quest closes. Before it there is nobody to conjure and a conjured one is a spoiler.
--- NOT q101_johnny_char_entry: the journal's entry fact read 0 on a save with q103-q105 done (2026-10-19).
local GATE_FACT = 'q101_done'
-- NO `_leashOn` FLAG. It said "have we got a body to lose", which IsUp already answers off the spawn
-- registry -- and the two could disagree: the flag was set only on the tick onSpawned was accepted,
-- so a body that streamed in and then stalled had a real presence and no leash, for the session.
-- Two descriptions of one situation is the shape AGENTS.md lists under NpcState.

---------------------------------------------------------------------------- geometry

local function playerPos()
    local p = Game.GetPlayer()
    if not p then return nil end
    local pos
    pcall(function() pos = p:GetWorldPosition() end)
    return pos
end

local function playerYaw()
    local p = Game.GetPlayer()
    if not p then return nil end
    local fwd
    pcall(function() fwd = p:GetWorldForward() end)
    if not fwd then return nil end
    return Facing.HeadingDeg(fwd.x, fwd.y)
end

--- A quaternion from a yaw in degrees, in the game's convention (yaw 0 faces +Y).
local function quatFromYaw(deg)
    local q
    local ok = pcall(function() q = EulerAngles.new(0, 0, deg):ToQuat() end)
    return ok and q or nil
end

--- The yaw a body at `from` needs to look at `to`. nil when the two are on top of each other, where
--- the direction is numerical noise -- the same floor Facing uses, and for the same reason.
local function yawToward(from, to)
    if not (from and to) then return nil end
    local dx, dy = to.x - from.x, to.y - from.y
    if (dx * dx + dy * dy) < (Facing.AIM_MIN_M * Facing.AIM_MIN_M) then return nil end
    return Facing.HeadingDeg(dx, dy)
end

---------------------------------------------------------------------------- placement

--- A SEAT NEAR V THAT ALREADY FACES THEM, or nil.
---
--- Read from the AI-spot index -- the same query the anim library uses to find furniture -- and
--- filtered on the seat's OWN orientation against the bearing to V. We are not turning the seat; we
--- are choosing one that was already pointed the right way.
---
--- OCCUPANCY IS ASKED OF THE ANIM LIBRARY, not re-derived here. It knows both what the game has
--- captured and what WE have somebody sitting in, and a second copy of that judgement is the bug this
--- codebase keeps paying for.
---@return table|nil spot  { x, y, z, qi, qj, qk, qr, ws, id }
function Johnny.SeatFacingV()
    local vp = playerPos()
    if not vp then return nil end

    local raw
    pcall(function()
        raw = Game.NCN_WorkspotSpotsNear(vp.x, vp.y, vp.z, SEAT_RADIUS_M, 24)
    end)
    if type(raw) ~= 'string' or raw == '' then return nil end
    local ok, spots = pcall(function() return require('lib/json').decode(raw) end)
    if not (ok and type(spots) == 'table') then return nil end

    local vy = playerYaw()
    if not vy then return nil end

    local function isSeat(ws)
        if type(ws) ~= 'string' then return false end
        for _, bad in ipairs(SEAT_REJECT) do
            if ws:find(bad, 1, true) then return false end
        end
        for _, good in ipairs(SEAT_MATCH) do
            if ws:find(good, 1, true) then return true end
        end
        return false
    end

    -- NEAREST QUALIFYING SEAT, not the first one the index happens to return. The index is not
    -- ordered for us, so taking `spots[1]` meant the choice was arbitrary among everything that
    -- passed -- which is how a seat through a doorway won over one in the room.
    local best, bestD
    for _, s in ipairs(spots) do
        if isSeat(s.ws) then
            -- IN FRONT OF V FIRST. This is the check the whole function was missing.
            local toSeat = yawToward(vp, s)
            if toSeat and math.abs(Facing.YawDelta(vy, toSeat)) <= FOV_DEG then
                -- ...AND THE SEAT POINTS BACK. A degenerate quaternion (all zero) means the index has
                -- no usable rotation, and a seat we cannot aim is one we cannot judge.
                local n2 = (s.qi or 0) ^ 2 + (s.qj or 0) ^ 2 + (s.qk or 0) ^ 2 + (s.qr or 0) ^ 2
                if n2 > 1e-6 then
                    local seatYaw
                    pcall(function()
                        seatYaw = Quaternion.new(s.qi, s.qj, s.qk, s.qr):ToEulerAngles().yaw
                    end)
                    local wantYaw = yawToward(s, vp)
                    if seatYaw and wantYaw
                       and math.abs(Facing.YawDelta(seatYaw, wantYaw)) <= SEAT_CONE_DEG then
                        -- THE RADIUS IS ENFORCED HERE, not merely asked for. It was passed to
                        -- NCN_WorkspotSpotsNear and then trusted -- so the 6m rule this module
                        -- states was actually the native's rule, in whatever units and dimensions
                        -- the native uses. It is our rule; we apply it. (Flat distance: a seat one
                        -- floor up is not "3m away" in any sense the player would recognise.)
                        local d = math.sqrt((s.x - vp.x) ^ 2 + (s.y - vp.y) ^ 2)
                        if d <= SEAT_RADIUS_M and (not bestD or d < bestD) then
                            best, bestD = s, d
                        end
                    end
                end
            end
        end
    end
    -- WHICH SEAT AND HOW FAR, because "he appeared somewhere odd" was unanswerable without it: the
    -- summon line said `seated` and nothing about where that came from.
    if best then
        print(('[NCN][johnny] seat %.1fm away: %s'):format(bestD, tostring(best.ws)))
    end
    return best
end

--- WHERE HE STANDS WHEN THERE IS NO SEAT: near V, inside the arc in front of them, facing them.
---
--- The bearing is random within the arc so he is not always in the same spot relative to the camera
--- -- an apparition that appears at a fixed offset every time reads as a spawn point.
---@return table at  { pos = {x,y,z}, rot = {i,j,k,r} }
function Johnny.StandingSpot()
    local vp, vy = playerPos(), playerYaw()
    if not (vp and vy) then return nil end

    local bearing = vy + (math.random() * 2 - 1) * STAND_ARC_DEG
    local dist    = STAND_MIN_M + math.random() * (STAND_MAX_M - STAND_MIN_M)

    -- The game measures yaw from +Y: heading h has forward (-sin h, cos h).
    local r = math.rad(bearing)
    local px = vp.x - math.sin(r) * dist
    local py = vp.y + math.cos(r) * dist

    -- ASK THE FLOOR. V's own z was used here, and that is only right when the ground three metres
    -- along a random bearing happens to match the ground under V -- which furniture is exactly the
    -- case that breaks. He stood ON a table, or in one. The seated path never had this because it
    -- takes z off the furniture marker itself.
    --
    -- The floor he stands on. `known` false means "we could not ask", not "the floor is at V's feet" --
    -- but V's feet are still the best guess we have, so that is the fallback rather than a refusal.
    local z = vp.z
    if _FloorZ then
        local ok, fz, known = pcall(_FloorZ, px, py, vp.z)
        if ok and known and type(fz) == 'number' then
            if math.abs(fz - vp.z) > 0.05 then
                print(('[NCN][johnny] floor at the spawn point is %.2fm off V\'s (%.2f -> %.2f)')
                      :format(fz - vp.z, vp.z, fz))
            end
            z = fz
        end
    end

    -- ...and he looks back at V, which is the whole reason `at` carries a rotation. Straight back
    -- along the bearing, i.e. bearing + 180.
    local q = quatFromYaw(bearing + 180.0)
    if not q then return nil end
    return { pos = { x = px, y = py, z = z }, rot = { i = q.i, j = q.j, k = q.k, r = q.r } }
end

---------------------------------------------------------------------------- summon

--- IS THERE A JOHNNY TO BRING? The quest fact alone -- what the TalkJohnny keys ask. Unreadable is not "yes": a fact
--- we could not ask is a Johnny we do not bring, said once. -> ok, why
function Johnny.Available()
    local fact, why = NCN.ReadQuestFact(GATE_FACT)
    if type(fact) ~= 'table' or fact.known ~= true then
        if not _gateSaid then
            _gateSaid = true
            print('[NCN][johnny] not conjurable: ' .. GATE_FACT .. ' would not read (' .. tostring(why or 'unknown') .. ')')
        end
        return false, 'the quest fact would not read'
    end
    if (tonumber(fact.value) or 0) < 1 then return false, 'V has not met him yet' end
    return true
end

--- MAY HIS NAME PUT HIM IN THE WORLD? The switch, then Available. -> ok, why
function Johnny.Conjurable()
    if not _conjureOn then return false, 'his name is switched off (ui.johnny_appears_when_named)' end
    return Johnny.Available()
end

--- The switch: config.json ui.johnny_appears_when_named, applied by init.lua at load and on a config change, and
--- written by the Johnny panel. Off, only the TalkJohnny keys bring him.
function Johnny.SetConjure(on) _conjureOn = on == true end
function Johnny.ConjureOn() return _conjureOn end

--- BRING HIM. Returns ok, why.
---
--- ORDER MATTERS AND IS NOT COSMETIC: the seat is preferred, and only a seat that already faces V
--- counts, so the seated case never needs turning. Failing that he stands, facing V by construction.
--- `opts.onUp(ent)`: the body is real, hidden from the scan and posed -- a turn may start on it. `opts.onFailed(why)`:
--- it never will. `opts.seat = false` skips the seat search; `opts.pose` names an action.
function Johnny.Summon(opts)
    opts = opts or {}
    if not (_AIControl and _AIControl.SpawnCopyNearV) then return false, 'AIControl missing' end

    -- DISMISS THE OLD ONE PROPERLY FIRST. SpawnCopyNearV opens with DeleteCopies(key), which drops
    -- the body without any of the teardown Dismiss does -- so a re-summon left behind the previous
    -- body's not-a-person mark, its _active row and anim host, and any effect loop the DLL held on it.
    -- Entity ids repeat across saves, so a leftover mark silently makes whoever inherits that hash
    -- invisible to every scan.
    if Johnny.IsUp() then Johnny.Dismiss('re-summoned') end

    local seat = (opts.seat ~= false) and Johnny.SeatFacingV() or nil
    local at, pose

    if seat then
        -- ON the seat, aimed the way the seat is aimed -- the pose is authored against that
        -- furniture, so its own rotation is the right one and ours would fight it.
        at = { pos = { x = seat.x, y = seat.y, z = seat.z },
               rot = { i = seat.qi, j = seat.qj, k = seat.qk, r = seat.qr } }
        pose = SEATED[math.random(#SEATED)]
    else
        at = Johnny.StandingSpot()
        if not at then return false, 'could not read where V is' end
        pose = STANDING[math.random(#STANDING)]
    end
    _wantPose    = opts.pose and { action = opts.pose } or pose
    _leaving     = false

    local id, why = _AIControl.SpawnCopyNearV(Johnny.KEY, {
        at     = at,
        follow = false,   -- never a companion; see the header
        keep   = false,   -- transient: he is not persisted, he is re-imagined
        onSpawned = function(ent)
            if not IsDefined(ent) then
                if type(opts.onFailed) == 'function' then opts.onFailed('the body never became defined') end
                return false
            end

            -- NOT A PERSON IN THE SCAN. He is in V's head, so no other NPC may have him in their
            -- nearby list, target him, or be handed his name. BOOLEAN form, never the name form:
            -- `IgnoreBody(ent, true, 'johnny')` makes StandsFor resolve, which nulls his npcId and
            -- costs him his own memory of what he did (johnny-presence.md S3a.1).
            local okM, marked = pcall(function()
                return NCN.IgnoreBody(ent, true)
            end)
            if not (okM and marked == true) then
                print('[NCN][johnny] NOT HIDDEN from the scan -- other NPCs will see and name him.')
            end

            -- The apparition, then the pose. The effect first so the pop-in is already masked by the
            -- time the workspot snaps him into place.
            playFx(ent, 'appear')

            if _AnimLibrary and _wantPose then
                -- `here = true`: host the pose on the transform he was SPAWNED at, no walking and no
                -- spot search. He is already where he should be -- the whole point of choosing the
                -- place first -- and a furniture action would otherwise go hunting for a seat.
                -- `snap`: he is ALREADY in the pose. An engram does not lower itself into a chair or
                -- raise a cigarette -- it was like that when you looked. Without this the workspot's
                -- authored entry plays and you watch him sit down, which is the one thing an
                -- apparition must never be seen doing.
                -- `restage`: and so nothing STARTED. Every re-place told him "You started smoking." again.
                local okP, ranP, whyP = pcall(_AnimLibrary.Perform, ent, _wantPose.action,
                                              function(m) print('[NCN][johnny] pose: ' .. tostring(m)) end,
                                              { here = true, snap = true, restage = true, wsPath = _wantPose.ws })
                if not (okP and ranP) then
                    print(('[NCN][johnny] pose "%s" refused: %s')
                          :format(tostring(_wantPose.action), tostring(whyP or ranP)))
                end
            end
            -- LAST: a turn started here scans a room he is already hidden from, on a body already posed.
            if type(opts.onUp) == 'function' then
                local okU, errU = pcall(opts.onUp, ent)
                if not okU then print('[NCN][johnny] onUp failed: ' .. tostring(errU)) end
            end
            return true
        end,
        onFailed = function(w)
            print('[NCN][johnny] did not arrive: ' .. tostring(w))
            if type(opts.onFailed) == 'function' then opts.onFailed(tostring(w)) end
        end,
    })
    if not id then return false, tostring(why) end
    print(('[NCN][johnny] summoned %s at (%.1f,%.1f) facing V')
          :format(tostring(_wantPose.ws and _wantPose.ws:match('([^\\]+)%.workspot$')
                           or _wantPose.action), at.pos.x, at.pos.y))
    return true
end

--- SEND HIM AWAY. The vanish effect goes out first and is not waited on -- the unsummon holds the
--- body behind its own glitch for longer than johnny_teleport_start's authored 0.17s.
function Johnny.Dismiss(why)
    if not _AIControl then return false end
    -- NOTHING TO DISMISS IS NOT A DISMISSAL. Without this, the panel button on an absent Johnny
    -- still reached the unsummon, which fires the fullscreen transition glitch on V for nobody.
    if not Johnny.IsUp() then return false, 'he is not here' end
    -- A DISMISSAL IN PROGRESS IS NOT A SECOND ONE. The unsummon deletes 0.30s out and a repeat MOVES
    -- that deadline; the leash asked again every 0.25s, so the body never died and each ask re-held
    -- V's glitch -- 16s of it on 2026-10-19. Cleared by the spawn paths: a new body is a new question.
    if _leaving then return false, 'already leaving' end
    local ent
    local id = _AIControl.GetCopyId and _AIControl.GetCopyId(Johnny.KEY)
    if id then pcall(function() ent = Game.FindEntityByID(id) end) end
    if IsDefined(ent) then
        -- Break the loops BEFORE the delete: a shimmer filed against a body that is about to stop
        -- existing has no handle left to reach it with, and ids repeat across saves.
        NCN.BodyEffectStop(ent)
        pcall(function() NCN.IgnoreBody(ent, false) end)
        if _AnimLibrary and _AnimLibrary.ForgetBody then
            pcall(function() _AnimLibrary.ForgetBody(ent) end)
        end
        playFx(ent, 'vanish')
    end
    _leaving = true
    require('NCNNatives').UnsummonCopy(Johnny.KEY)
    print('[NCN][johnny] dismissed' .. (why and (' -- ' .. why) or ''))
    return true
end

--- Is he in the world right now?
---
--- CopyLive, NOT GetCopyId. GetCopyId's own header says it is "A CLAIM, not a body", and the registry
--- deliberately keeps the id for a body that streamed in but never became commandable -- so asking it
--- answers "did we ask for one", which is a different question and is true in cases where he is not
--- there. Dismiss firing on that plays a fullscreen transition glitch on V for nobody.
function Johnny.IsUp()
    if not (_AIControl and _AIControl.CopyLive) then return false end
    local _, live = _AIControl.CopyLive(Johnny.KEY)
    return live == true
end

--- HIS BODY, or nil when he is not up. The claim must RESOLVE: GetCopyId alone answers "did we ask for
--- one", and a body the registry still remembers after the world took it is not him.
function Johnny.Body()
    local id = _AIControl and _AIControl.GetCopyId and _AIControl.GetCopyId(Johnny.KEY)
    if not id then return nil end
    local ent
    pcall(function() ent = Game.FindEntityByID(id) end)
    return IsDefined(ent) and ent or nil
end

--- IS THIS BODY HIM? An id compare, NOT an identity derive.
---
--- Facing needs this on the approach path, where deriving would be the second derive of the same body
--- in one frame, and a body still streaming can answer differently the second time. The
--- registry holds the EntityID we asked CreateEntity for, so comparing hashes answers without asking
--- anybody who this is.
function Johnny.IsBody(npc)
    if not (IsDefined(npc) and _AIControl and _AIControl.GetCopyId) then return false end
    local id = _AIControl.GetCopyId(Johnny.KEY)
    if not id then return false end
    local mine, theirs
    pcall(function() mine = Eid.Norm(id.hash) end)
    theirs = Eid.Of(npc)
    return mine ~= nil and mine ~= '' and mine == theirs
end

---------------------------------------------------------------------------- the car

--- The DLL's car ride asked a phantom out of a seat somebody real wants (`car.phantom`): it sent the unmount
--- and books the seat; if the phantom is him, he stops being there (car-ride-native.md §2).
---@param eid string
function Johnny.OnPhantomYield(eid)
    local ent = Johnny.Body()
    if not IsDefined(ent) or Eid.Of(ent) ~= Eid.Norm(eid) then return end
    print('[NCN][johnny] somebody real wants the seat -- he was never really in it')
    Johnny.Dismiss('yielded a seat')
end

--- PUT HIM IN A CAR SEAT. `carEid` defaults to the car V is in, else the nearest one.
---
--- MOUNTED, NOT POSED, and that is the one placement where the workspot route is wrong: our anim host
--- is a world entity at a fixed transform, so a posed body would stay behind the moment the car moved.
--- The engine has to own his position, which means a real mount.
---
--- `instant`: its header names ONE caller, the load rebuild, because everywhere else the walk to the
--- door IS the feature. He is the second, for the opposite reason -- the walk is the thing that must
--- never happen.
function Johnny.SummonToCar(carEid, opts)
    opts = opts or {}
    if not (_AIControl and _AIControl.SpawnCopyNearV) then return false, 'AIControl missing' end

    local car = carEid
    if car == nil or car == '' then
        local m = NCN.ReadMount('')
        car = m and m.car or ''
    end
    if car == '' then
        local near = NCN.NearbyVehicles(12.0, 0, 0, '')
        car = type(near) == 'table' and type(near.nearest) == 'table' and Eid.Norm(tostring(near.nearest.eid)) or ''
    end
    local now = NCN.SessionEpoch()
    local veh = Bodies.FromNative(car, now, now)
    if not IsDefined(veh) then return false, 'no car here' end

    -- DISMISS FIRST, THEN COUNT. He occupies a seat himself, and ReadSeats has no phantom rule -- so
    -- asking before he goes made him refuse his own re-summon into a two-seater V was driving.
    -- (SpawnCopyNearV opens with DeleteCopies anyway, which drops the body without any of the
    -- teardown Dismiss does -- leaving the old not-a-person mark on an id the next body may inherit.)
    if Johnny.IsUp() then Johnny.Dismiss('re-summoned to a car') end
    _wantPose    = nil   -- the CAR is the pose; no workspot, or the host would hold him where it stands
    _leaving     = false

    -- A CHEAP REFUSAL BEFORE WE SPAWN ANYTHING: ReadSeats only reads, and there is no body yet to book a
    -- seat for. The authoritative pick is EnterCar's below, once he exists and is marked not-a-person,
    -- which is what makes the DLL book nothing for him.
    --
    -- `total == 0` is NOT a full car: it is a car whose seats we could not enumerate at all. Refusing on
    -- it as "full" would blame the player for a read that failed.
    local info = NCN.ReadSeats(car)
    if not info or (tonumber(info.total) or 0) == 0 then return false, 'could not read that car\'s seats' end
    if (tonumber(info.free) or 0) <= 0 then return false, 'every seat is taken' end

    local pos
    pcall(function() pos = veh:GetWorldPosition() end)
    if not pos then return false, 'could not read where the car is' end
    local carRef = Bodies.Ref(veh)

    local id, why = _AIControl.SpawnCopyNearV(Johnny.KEY, {
        -- AT THE CAR, not near V. The mount teleports him in from wherever he lands, so a body
        -- created across the street is a body seen crossing the street.
        at     = { pos = { x = pos.x, y = pos.y, z = pos.z } },
        follow = false,
        keep   = false,
        onSpawned = function(ent)
            if not IsDefined(ent) then return false end

            -- HAZARD 5. This runs from SpawnCopyNearV's Cron poll, up to five seconds later and
            -- above the Lifecycle gate. A ref, not the handle: a load in between reads as gone.
            if not IsDefined(Bodies.Get(carRef)) then
                print('[NCN][johnny] the car is gone -- nothing to put him in')
                Johnny.Dismiss('the car went away before he could get in')
                return true
            end

            local okM, marked = pcall(function()
                return NCN.IgnoreBody(ent, true)
            end)
            if not (okM and marked == true) then
                print('[NCN][johnny] NOT HIDDEN from the scan -- other NPCs will see and name him.')
            end

            playFx(ent, 'appear')

            -- `instant`: its header names ONE caller, the load rebuild, because everywhere else the
            -- walk to the door IS the feature. He is the second, for the opposite reason -- the walk
            -- is the thing that must never happen. He does not open a door; he is in the seat.
            local r, ewhy = NCN.EnterCar(Eid.Of(ent), car, opts.driver == true, opts.seat, true, false)
            if not (type(r) == 'table' and r.ok == true) then
                print('[NCN][johnny] enter: ' .. tostring(r and r.why or ewhy))
                -- HE IS STANDING AT THE CAR'S ORIGIN, i.e. inside it. Leaving him there on a success
                -- log is worse than not summoning him: parked, the leash never fires and he stands in
                -- the bodywork until something else moves.
                print('[NCN][johnny] the mount was refused -- he cannot just stand in the car')
                Johnny.Dismiss('the seat would not take him')
            end
            return true
        end,
        onFailed = function(w) print('[NCN][johnny] did not arrive: ' .. tostring(w)) end,
    })
    if not id then return false, tostring(why) end
    -- ASKED, not seated: the mount happens in onSpawned, seconds after this returns, so a caller's
    -- `if not ok` can only ever mean "the spawn was refused". The seating reports itself above.
    print('[NCN][johnny] summon sent -- the mount lands when the body attaches')
    return true
end

---------------------------------------------------------------------------- the leash

--- HE DOES NOT FOLLOW, SO WALKING AWAY IS HOW HE ENDS. Ticked from onUpdate behind Lifecycle's gate.
---
--- 4 Hz, not per frame: a leash measured in metres needs no more, and the registry read is native.
local LEASH_EVERY_S, _leashClock = 0.25, 0
function Johnny.Tick(dt)
    _leashClock = _leashClock + (tonumber(dt) or 0)
    if _leashClock < LEASH_EVERY_S then return end
    _leashClock = 0
    local ent = Johnny.Body()
    if not IsDefined(ent) then return end

    local vp = playerPos()
    local hp
    pcall(function() hp = ent:GetWorldPosition() end)
    if not (vp and hp) then return end

    local d = math.sqrt((vp.x - hp.x) ^ 2 + (vp.y - hp.y) ^ 2)
    if d < RELEASE_M then return end

    -- RIDING TOGETHER IS NOT WALKING AWAY. The leash asks one question -- did V leave him behind --
    -- and that cannot be true while they are in the same car, whatever the distance read says. It
    -- can say a lot: a mounted body's world position lags the vehicle at speed, so a fast drive
    -- reads as tens of metres, which makes THIS the common branch during a drive rather than the
    -- rare one.
    local his = NCN.ReadMount(Eid.Of(ent))
    if his == nil then return end   -- unread is not "walked away"
    if his.mounted == true then
        local theirs = NCN.ReadMount('')

        -- UNREADABLE IS NOT "HE WAS LEFT BEHIND", and here that distinction is destructive: he is
        -- demonstrably in a car, so a car we cannot NAME is the mounted-but-unidentifiable case
        -- ReadMount keeps separate on purpose. Deleting him on one unresolvable frame mid-drive
        -- is the failure; keeping him costs a body that the next readable frame collects.
        if not (his.car ~= '' and theirs and theirs.car ~= nil and theirs.car ~= '') then return end
        if his.car == theirs.car then return end
    end

    Johnny.Dismiss(('V walked %.0fm away'):format(d))
end

--- THE SESSION BOUNDARY. Pure Lua: the body went with the world, so there is nothing to dismiss and
--- reaching for it is the hazard.
function Johnny.ForgetSession()
    _wantPose    = nil
    _leaving     = false
end

--- Numbers the panel and the tests read, rather than each keeping their own copy.
function Johnny.Leash() return RELEASE_M end
function Johnny.Poses() return STANDING, SEATED end

return Johnny
