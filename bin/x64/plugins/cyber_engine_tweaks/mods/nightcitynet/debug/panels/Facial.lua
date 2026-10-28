--[[
panels/Facial.lua -- drive a face directly: visemes, emotions, wrinkles, and the lip solver.

Push a pose at a SILENT NPC with no turn running, which is the only way to tell a broken solve from
a turn that never reached the face.
]]

local Facial = {}

local _cfg = require('debug/Cfg')
local Ui = require('debug/Ui')
local S = Ui.S
local section = Ui.section
local help = Ui.help
local Bridge = require('debug/Bridge')
local _live = Bridge.live
local _pending = Bridge.pending
local Pose = require('debug/Pose')   -- Boneware's additive entry, built in one place

local _NCN, _Bodies, _setEmotionTarget
local BUILD

local _voiceVol, _sceneTier, _phonemeTs, _playerVoice  -- lazily loaded on first Draw
local _faceTick = { on = false, known = false }        -- NCN.ReadFacialTick, read on the game thread
local _sfxVol = {}   -- { v = audio.sfx_volume }, lazily read on first Draw
local _Party = require('npc/Party')            -- follower roster, for the parallel-voice test
local Eid = require('identity/Eid')   -- bodies go to the DLL by eid (docs/design/voice-native.md)
local _AIControl = require('npc/AIControl')    -- ReacquireBodies: a mod reload wipes Party's body refs
local _voiceOverlapMsg                         -- last result of the parallel-voices test
local _AudioOrbit = require('debug/AudioOrbit') -- the spatial-audio test voice
local _cone, _coneAsked                         -- the voice cone as the DLL holds it; nil = not read yet
local _vfilt, _vfiltFor, _vfiltMsg              -- the targeted NPC's voice filters as the DLL holds them
-- Boneware facial-rig dump (game thread via _pending). Prints the player's (and the
-- last-looked-at NPC's) MetaRig bone + track names to the log ([NCN][rig] prefix) so we
-- can see which facial controls are addressable for pose/track overrides. Needs Boneware
-- installed — GetBoneNames/GetTrackNames are its @addMethod(Entity) reds; if absent the
-- pcall reports it instead of erroring. Output goes to scripting.log (grep '[NCN][rig]').
local function dumpFacialRig()
    local function dumpEntity(label, e)
        if not IsDefined(e) then print('[NCN][rig] ' .. label .. ' = nil'); return end
        print('[NCN][rig] === ' .. label .. ' class=' .. tostring(e:GetClassName().value) .. ' ===')
        local okB, bones = pcall(function() return e:GetBoneNames() end)
        if not okB then
            print('[NCN][rig] GetBoneNames FAILED (Boneware installed?): ' .. tostring(bones))
            return
        end
        local okT, tracks = pcall(function() return e:GetTrackNames() end)
        print('[NCN][rig] BONES=' .. tostring(bones and #bones or 0))
        for i, n in ipairs(bones or {}) do print('[NCN][rig] B\t' .. i .. '\t' .. tostring(n.value or n)) end
        print('[NCN][rig] TRACKS=' .. tostring((okT and tracks and #tracks) or 0))
        for i, n in ipairs((okT and tracks) or {}) do print('[NCN][rig] T\t' .. i .. '\t' .. tostring(n.value or n)) end
        print('[NCN][rig] === end ' .. label .. ' ===')
    end
    dumpEntity('PLAYER', Game.GetPlayer())
    local npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
    if IsDefined(npc) then dumpEntity('NPC', npc) end
end

-- Facial viseme test (game thread via _pending). Pushes a pose that was solved OFFLINE by the
-- real CP77 17-stage facial solver (tools/facial_solve_ref.py -> debug/FacialTestPoses.lua) at the
-- NPC you're looking at, as ~100-170 additive BONE deltas via Boneware.
--
-- This is the proof that tracks->bones works on a live NPC: these are lip shapes (pucker, wide,
-- seal, F/V) that a jaw-only rig physically cannot make. It also validates the things the offline
-- test can't -- that the bone names exist on the puppet's metaRig, and that our quaternion
-- convention / multiply order / translation units are right.
--
-- Poses were solved from PANAM's facial setup. On a different head the bone names still match
-- (they're shared across CP77 head rigs) but the pose deltas are hers, so expect it to read as
-- "roughly right" rather than exact on other NPCs.
local _facialPoses = nil       -- lazily required; nil if the module is missing
-- Forward: the snap buttons and blendTo both stop a running sequence through this, and both are
-- declared above the sequence block that defines it.
local seqStop
local readTracks   -- defined below the sequence; the run reads each step back through it
local _facialApplied = nil     -- name of the pose currently pushed (for the UI)

-- The pose bank, loaded once. Shared so the snap buttons and the blended sequence cannot disagree
-- about whether it is present.
local function ensurePoses()
    if _facialPoses == nil then
        local ok, mod = pcall(require, 'debug/FacialTestPoses')
        -- SHAPE, not just type. The file is generated and gitignored, so a machine carrying the
        -- older bones-only flat table would pass a `type == table` check and then fail on
        -- `.poses[name]` a dozen lines away, reading as a broken panel rather than a stale bake.
        local shaped = ok and type(mod) == 'table'
                       and type(mod.poses) == 'table' and type(mod.creases) == 'table'
                       and type(mod.order) == 'table'
        _facialPoses = shaped and mod or false
        if not _facialPoses then
            print('[NCN][face] debug/FacialTestPoses.lua missing or stale (' .. tostring(mod)
                  .. ') -- rerun: python tools/facial_solve_ref.py luaposes')
        end
    end
    return _facialPoses or nil
end

local function applyFacialPose(poseName)
    return function()
        -- A CLICK DURING A RUN OWNS THE FACE. The sequence would otherwise overwrite this pose a
        -- slice later and `_facialApplied` would go on naming a pose that is not on the face.
        seqStop('a pose was pushed by hand')
        if ensurePoses() == nil then return end
        local npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
        if not IsDefined(npc) then print('[NCN][face] no NPC targeted'); return end

        local pose = _facialPoses.poses[poseName]
        if not pose then print('[NCN][face] no such pose: ' .. tostring(poseName)); return end

        -- THE SECOND PIPE GOES FIRST AND ALONE, for the reason pushBlend's header gives: creases
        -- ride NCNFacial.reds, and one compile error there drops every method in the file. Sharing
        -- a pcall with the bone writes made the whole pose depend on that file having built -- and
        -- since v0.1.3 the reds half is a hard cut, so "no creases" and "no face at all" are one
        -- bad restart apart. Separate call, separate report, soft dependency stays soft.
        local okC, errC = pcall(function()
            npc:ClearTrackOverrides()
            for _, c in ipairs(_facialPoses.creases[poseName] or {}) do
                npc:SetTrackOverride(CName.new(c.n), c.v)
            end
        end)
        if not okC then print('[NCN][face] creases FAILED (reds built?): ' .. tostring(errC)) end

        local ok, err = pcall(function()
            -- Keeps preserved bones: a raw ClearPoseAdditiveTransformsLS wipes a write-once body shape.
            local cleared, why = _NCN.ClearPoseAdditive(Eid.Of(npc))
            if not cleared then error(why, 0) end
            for _, b in ipairs(pose) do
                -- ONE entry per bone now: a QsTransform carries rotation and translation together,
                -- so the zero-translation branch is just identity and goes away.
                local t, why = Pose.Additive({
                    rot   = Quaternion.new(b.q[1], b.q[2], b.q[3], b.q[4]),
                    trans = Vector4.new(b.t[1], b.t[2], b.t[3], 0.0),
                })
                if not t then error(why, 0) end
                npc:AddPoseAdditiveTransformLS(CName.new(b.n), t)
            end
        end)
        if ok then
            _facialApplied = poseName
            print('[NCN][face] applied "' .. poseName .. '" (' .. #pose .. ' bones)')
        else
            print('[NCN][face] FAILED (Boneware installed?): ' .. tostring(err))
        end
    end
end


local function clearFacialPose()
    local npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
    if IsDefined(npc) then
        -- BOTH PIPES, each named. Clearing only the bones leaves the creases lit on a face that has
        -- gone back to its own animation -- a forehead line with nothing holding the brow up. And
        -- each says what it swallowed: a release that quietly failed is a face stuck in our pose,
        -- which is exactly the report we would want and used to throw away.
        local okB, errB = _NCN.ClearPoseAdditive(Eid.Of(npc))
        if not okB then print('[NCN][face] bone release FAILED: ' .. tostring(errB)) end
        local okC, errC = pcall(function() npc:ClearTrackOverrides() end)
        if not okC then print('[NCN][face] crease release FAILED: ' .. tostring(errC)) end
        _facialApplied = nil
        print('[NCN][face] cleared')
    end
end

-- ---------------------------------------------------------------------------
-- THE UPPER-FACE SEQUENCE. Steps through the poses in SEQ, holding each, so the brows, lids,
-- gaze and the asymmetric shapes can be judged one at a time instead of by catching a frame of
-- speech. The order is defined ONCE, as SEQ_ORDER in tools/facial_solve_ref.py, and ships inside
-- the bake -- change it there and rerun `luaposes`; there is nothing to mirror here.
--
-- IT DOES NOT HOLD A BODY. Steps go through pushBlend, which resolves a Bodies.Ref on the tick that
-- uses it, so the chain never carries a raw entity handle across its own waits (hazard 5). It
-- carries the EPOCH beside the ref: a world teardown bumps it and the next step stops the run
-- rather than posing into a world we have left.
-- READ FROM THE BAKE, never retyped here. The order lived in both this file and SEQ_ORDER in the
-- generator, and nothing could see the two drift -- a rename there and this asks for a pose that no
-- longer exists, in game, fifteen seconds into a run. One list, shipped with the poses it names.
-- Lazy, not evaluated at load: the bank is required on first use, and a module-load read would
-- freeze in whatever state the file was in then.
local function seqList()
    local bank = ensurePoses()
    return (bank and bank.order) or {}
end
local _seqStep = nil      -- 1..#SEQ while running, nil when not
local _seqHold = 1.0      -- seconds HOLDING the finished pose
local _seqBlend = 0.35    -- seconds easing INTO it; 0 snaps
local _seqGen = 0         -- bumped by every start AND stop; a timer from an older run is inert
local _creaseWarned       -- said "no crease pipe" once, rather than once per blend slice
-- What Draw is allowed to read. Stamped on the GAME thread by the run; Draw is the render thread
-- and must never require the pose bank to paint a label.
local _seqCount, _seqName = 0, nil

-- ---- Blending two baked poses.
--
-- A pose is a list of ADDITIVE deltas, so a partial pose is not "some of the bones" -- it is every
-- bone scaled toward its target. Rotation therefore interpolates from the pose we are LEAVING to
-- the one we are ENTERING, and a bone that only one of them names blends against IDENTITY rather
-- than being dropped. Dropping it is what makes a blend look like a twitch: the bone snaps home in
-- one frame while its neighbours ease.
local BLEND_SLICES = 12   -- ~29ms each at the 0.35s default; one push per slice, not per frame

local function nlerpQ(a, b, w)
    -- Shortest arc. Without the sign flip a blend across the 180-degree seam takes the long way
    -- round, which reads as the jaw swinging out and back.
    local d = a[1] * b[1] + a[2] * b[2] + a[3] * b[3] + a[4] * b[4]
    local s = (d < 0.0) and -1.0 or 1.0
    local x = a[1] + (b[1] * s - a[1]) * w
    local y = a[2] + (b[2] * s - a[2]) * w
    local z = a[3] + (b[3] * s - a[3]) * w
    local q = a[4] + (b[4] * s - a[4]) * w
    local n = math.sqrt(x * x + y * y + z * z + q * q)
    if n < 1e-9 then return 0.0, 0.0, 0.0, 1.0 end
    return x / n, y / n, z / n, q / n
end

local IDENT_Q, ZERO_T = { 0.0, 0.0, 0.0, 1.0 }, { 0.0, 0.0, 0.0 }

--- Merge two poses into one bone list carrying both endpoints, so the per-slice loop below does
--- arithmetic only. Built once per transition -- the union is the expensive half.
local function blendPairs(fromName, toName)
    local bank = ensurePoses()
    if bank == nil then return nil end
    local a, b = bank.poses[fromName] or {}, bank.poses[toName] or {}
    local byName, out = {}, {}
    for _, e in ipairs(a) do
        byName[e.n] = { n = e.n, qa = e.q, ta = e.t, qb = IDENT_Q, tb = ZERO_T }
        out[#out + 1] = byName[e.n]
    end
    for _, e in ipairs(b) do
        local row = byName[e.n]
        if row then row.qb, row.tb = e.q, e.t
        else out[#out + 1] = { n = e.n, qa = IDENT_Q, ta = ZERO_T, qb = e.q, tb = e.t } end
    end
    -- THE CREASES, on the same union rule. A crease only one side names fades from or to zero --
    -- dropping it would leave the previous pose's forehead line standing over the new shape.
    local cByName, creases = {}, {}
    for _, e in ipairs(bank.creases[fromName] or {}) do
        cByName[e.n] = { n = e.n, va = e.v, vb = 0.0 }
        creases[#creases + 1] = cByName[e.n]
    end
    for _, e in ipairs(bank.creases[toName] or {}) do
        local row = cByName[e.n]
        if row then row.vb = e.v
        else creases[#creases + 1] = { n = e.n, va = 0.0, vb = e.v } end
    end
    out.creases = creases
    return out
end

--- Push one blended frame. Returns false if the body is gone, which ends the run.
--- THE SECOND PIPE, in its own protected call. Creases are shader weights, not bones, and they ride
--- the track-override array through NCNFacial.reds -- which is REDSCRIPT, where one compile error anywhere
--- in the file drops every method in it. Sharing a pcall with the bone push made the whole pose
--- depend on that file having built: a machine without it went from "bones, no creases" to nothing
--- at all. Separate call, separate report, so the soft dependency stays soft.
local function pushCreases(npc, list, w)
    local ok, err = pcall(function()
        npc:ClearTrackOverrides()
        for _, c in ipairs(list or {}) do
            npc:SetTrackOverride(CName.new(c.n), c.va + (c.vb - c.va) * w)
        end
    end)
    if not ok and not _creaseWarned then
        _creaseWarned = true   -- once: this runs per blend slice
        print('[NCN][face] creases unavailable (NCNFacial.reds built? Boneware installed?): '
              .. tostring(err) .. ' -- bones still pushed')
    end
end

--- Push one blended frame at `npc`. Returns false if the push threw; the CALLER ends the run on
--- that, and says why -- this function does not end anything itself.
local function pushBlend(npc, pairsList, w)
    if not IsDefined(npc) then return false end
    local ok, err = pcall(function()
        local cleared, why = _NCN.ClearPoseAdditive(Eid.Of(npc))
        if not cleared then error(why, 0) end
        for _, r in ipairs(pairsList) do
            local x, y, z, q = nlerpQ(r.qa, r.qb, w)
            local tx = r.ta[1] + (r.tb[1] - r.ta[1]) * w
            local ty = r.ta[2] + (r.tb[2] - r.ta[2]) * w
            local tz = r.ta[3] + (r.tb[3] - r.ta[3]) * w
            -- One entry, both channels -- same merge as the snap path above.
            local t, why = Pose.Additive({
                rot   = Quaternion.new(x, y, z, q),
                trans = Vector4.new(tx, ty, tz, 0.0),
            })
            if not t then error(why, 0) end
            npc:AddPoseAdditiveTransformLS(CName.new(r.n), t)
        end
    end)
    if not ok then print('[NCN][face] blend FAILED: ' .. tostring(err)); return false end
    pushCreases(npc, pairsList.creases, w)
    return true
end

--- Ease `fromName` -> `toName` over _seqBlend seconds, then call done(). Smoothstep, so the pose
--- arrives settled instead of stopping dead on the last slice.
---
--- A mid-blend frame is lerp(solve(a), solve(b)), NOT solve(lerp(a, b)) -- the solver is nonlinear
--- (correctives, inbetweens, and stage 17's 1-(1-x)^2 against this linear crease lerp). That is the
--- right trade for a transition, where only the endpoints have to be exact, and the wrong one if
--- anybody ever reads a half-blended frame as "the pose at half strength". It is not that.
---
--- `run` is the generation this chain belongs to. Cron.After hands back an id and nothing here keeps
--- it, so a cancelled timer still FIRES -- and `_seqStep == nil` is no guard, because a NEW run has
--- already set it again. Stop, then Run inside the hold window, and the old chain resumes alongside
--- the new one, both posing the same face and each scheduling its own successor. The generation is
--- the axis the epoch cannot cover: the world is the same, the run is not.
local function blendTo(fromName, toName, ctx, done)
    local list = blendPairs(fromName, toName)
    if list == nil then
        -- A missing bank used to walk all 14 steps posing nothing. Say so and stop.
        return seqStop('pose bank unavailable')
    end
    local Cron = require('lib/Cron')
    local Bodies = require('identity/Bodies')
    -- Pinned for the run: Bodies.LastAimed follows V's aim, and a glance mid-run would strand the first face's overrides.
    local function body()
        if _seqStep == nil or _seqGen ~= ctx.gen or Bodies.Epoch() ~= ctx.epoch then return nil end
        return Bodies.Get(ctx.ref)
    end
    local function stalled(why)
        -- NOT SILENT. This used to just `return`: the chain stopped, `_seqStep` stayed set, and the
        -- button read "Stop" forever with nothing in the log saying why.
        seqStop(why)
    end
    if _seqBlend <= 0.0 then
        local npc = body()
        if npc == nil then return stalled('target gone') end
        if not pushBlend(npc, list, 1.0) then return stalled('push failed') end
        return done()
    end
    local dt = _seqBlend / BLEND_SLICES
    local function slice(i)
        if _seqStep == nil or _seqGen ~= ctx.gen then return end     -- superseded; not an error
        local npc = body()
        if npc == nil then return stalled('target gone mid-blend') end
        local u = i / BLEND_SLICES
        if not pushBlend(npc, list, u * u * (3.0 - 2.0 * u)) then return stalled('push failed') end
        if i >= BLEND_SLICES then return done() end
        Cron.After(dt, function() slice(i + 1) end)
    end
    slice(1)
end

-- Declared with `function seqStop`, not `local function`: the local is forward-declared up top so
-- blendTo can report a stall through it. `local function` here would shadow that and leave blendTo
-- holding a nil.
function seqStop(why)
    if _seqStep == nil then return end
    _seqStep = nil
    _seqGen = _seqGen + 1     -- every timer still in flight belongs to the old generation now
    print('[NCN][face] sequence stopped: ' .. tostring(why))
end

local function seqRun(i, ctx)
    if _seqStep == nil or _seqGen ~= ctx.gen then return end   -- stopped, or superseded by a newer run
    if require('identity/Bodies').Epoch() ~= ctx.epoch then return seqStop('world changed') end
    if i > #ctx.seq then
        _seqStep = nil
        _seqGen = _seqGen + 1
        clearFacialPose()
        print('[NCN][face] sequence done')
        return
    end
    _seqStep = i
    local name = ctx.seq[i]
    _seqCount, _seqName = #ctx.seq, name    -- what Draw paints; see their declaration
    print(('[NCN][face] seq %d/%d  %s'):format(i, #ctx.seq, name))
    -- EASE IN, THEN HOLD. 'rest' is a real destination here rather than a clear: blending TOWARD
    -- an empty pose is how the release gets its ease, where a clear would drop the whole face in
    -- one frame. The clear happens once, at the end of the run.
    blendTo(ctx.seq[i - 1] or 'rest', name, ctx, function()
        if _seqStep == nil or _seqGen ~= ctx.gen then return end
        require('lib/Cron').After(_seqHold, function() seqRun(i + 1, ctx) end)
        -- READ THE STEP BACK, a beat into the hold: the live MetaPose value of every track this
        -- pose wrote. "seq 12/17" alone says the pose was asked for, not that it landed.
        local written = {}
        for _, c in ipairs((_facialPoses and _facialPoses.creases and _facialPoses.creases[name]) or {}) do
            written[#written + 1] = c.n
        end
        if #written == 0 then return end
        require('lib/Cron').After(0.3, function()
            if _seqStep ~= i or _seqGen ~= ctx.gen then return end
            local npc = require('identity/Bodies').Get(ctx.ref)
            if npc ~= nil then readTracks(npc, written) end
        end)
    end)
end

-- ---------------------------------------------------------------------------
-- READ THE LIVE TRACK ARRAY BACK. Boneware's GetPoseTracks/GetTrackNames read the MetaPose the
-- engine is actually using, which is the one thing we have never been able to see: when a crease
-- does not appear, "our write never reached the track array" and "it reached it and the shader
-- ignored it" are completely different bugs and have looked identical all along.
--
-- MUST BE READ A FRAME LATER. Overrides are applied into the MetaPose during the animation update,
-- so reading in the same tick we wrote reports the PREVIOUS frame's value and would say the write
-- failed when it did not.
function readTracks(npc, wanted)
    local names, vals
    local okN = pcall(function() names = npc:GetTrackNames() end)
    local okV = pcall(function() vals = npc:GetPoseTracks() end)
    if not okN or not okV or names == nil or vals == nil then
        print('[NCN][face] readback unavailable (Boneware GetPoseTracks/GetTrackNames missing?)')
        return
    end
    print(('[NCN][face] readback: %d track names, %d values'):format(#names, #vals))
    local want = {}
    for _, w in ipairs(wanted or {}) do want[w] = true end
    local shown = 0
    for i = 1, #names do
        local n = names[i]
        n = (type(n) == 'table' and n.value) or tostring(n)
        -- CET prints a CName as `ToCName{ hash_lo = .., hash_hi = .. --[[ name --]] }`; the bare
        -- name lives in that comment. Without this the asked-for list never matched, and every
        -- readback so far showed only the Wrnkl half -- never whether a POSE track landed.
        n = n:match('%-%-%[%[ (.-) %-%-%]%]') or n
        -- Report the ASKED-FOR tracks whatever their value, plus anything non-zero in the wrinkle
        -- segment. A zero on a track we just wrote is the finding; a zero everywhere else is noise.
        local v = vals[i]
        if want[n] then
            print(('[NCN][face]   %-42s [%3d] = %s'):format(n, i - 1, tostring(v)))
            shown = shown + 1
        elseif n:find('Wrnkl', 1, true) and type(v) == 'number' and math.abs(v) > 1e-6 then
            print(('[NCN][face]   %-42s [%3d] = %.4f  (non-zero)'):format(n, i - 1, v))
            shown = shown + 1
        end
    end
    if shown == 0 then print('[NCN][face]   nothing asked-for found and no wrinkle track is non-zero') end
end

-- CREASE GROUPS. Every crease derives from the pose track of the same name minus `Wrnkl`, and
-- nothing we write has ever set that pose track -- only its bones and its crease. These write the
-- pose AND the crease, for the poses CDPR drives together (peaks of her own anger / happy idle
-- clips), the crease at the engine's own stage-17 value 1-(1-x)^2 so the pair is what the game
-- itself would emit. `%s` is the side.
local _wrGroups = {
    { name = 'Frown group', poses = {
        { 'eye_%s_brows_lower', 1.0 }, { 'eye_%s_brows_lateral', 0.75 },
        { 'eye_%s_oculi_squint_outer_lower', 0.8 } } },
    { name = "Crow's feet group", poses = {
        { 'eye_%s_oculi_squint_outer_lower', 0.8 }, { 'eye_%s_oculi_squint_outer_upper', 0.6 },
        { 'lips_%s_corner_up', 0.6 } } },
}

local function writeGroup(g, scale, side)
    local npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
    if not IsDefined(npc) then print('[NCN][face] crease group: no NPC targeted'); return end
    local sides = (side == 1) and { 'l' } or (side == 2) and { 'r' } or { 'l', 'r' }
    local written = {}
    local ok, err = pcall(function()
        npc:ClearTrackOverrides()
        for _, e in ipairs(g.poses) do
            for _, s in ipairs(sides) do
                local pose, x = e[1]:format(s), e[2] * scale
                npc:SetTrackOverride(CName.new(pose), x)
                npc:SetTrackOverride(CName.new(pose .. 'Wrnkl'), 1 - (1 - x) ^ 2)
                written[#written + 1] = pose
                written[#written + 1] = pose .. 'Wrnkl'
            end
        end
    end)
    if not ok then print('[NCN][face] crease group FAILED (NCNFacial.reds built?): ' .. tostring(err)); return end
    print(('[NCN][face] %s x%.2f side=%s: %s'):format(g.name, scale, table.concat(sides, ''),
                                                     table.concat(written, ' ')))
    require('lib/Cron').After(0.3, function()
        local body = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
        if IsDefined(body) then readTracks(body, written) end
    end)
end

-- ---------------------------------------------------------------------------
-- THE WRINKLE SWEEP. One crease at a time, so a dead slot can be told from a live one.
--
-- Forcing all 33 at once — which is all we could do — cannot distinguish "this slot is wired and the
-- crease is just subtle" from "this slot reaches nothing". Measured 2026-09-02: forehead and
-- nasolabial render, brow frown / crow's feet / nose sneer never do at any value or either sign,
-- while every layer we can read says the right value is being sent. This walks the segment one track
-- at a time and names each one as it goes, so the log and the screen can be lined up afterwards.
--
-- Same session rules as the pose sequence: pinned body, generation counter, epoch checked per step.
local _sweepStep = nil
local _sweepHold = 1.5      -- seconds per track; long enough to look at, short enough to sit through
local _sweepName = nil

local function sweepStop(why)
    if _sweepStep == nil then return end
    _sweepStep = nil
    _seqGen = _seqGen + 1
    print('[NCN][face] wrinkle sweep stopped: ' .. tostring(why))
end

local function sweepRun(i, ctx)
    if _sweepStep == nil or _seqGen ~= ctx.gen then return end
    local Bodies = require('identity/Bodies')
    if Bodies.Epoch() ~= ctx.epoch then return sweepStop('world changed') end
    local npc = Bodies.Get(ctx.ref)
    if npc == nil then return sweepStop('target gone') end

    -- '' means past the end -- the native owns the count, so nothing here has to know it is 33.
    local name, known = _NCN.ForceWrinkleAt(npc, i, 1.0)
    if not known then return sweepStop('native missing') end
    if name == '' then
        _sweepStep = nil
        _seqGen = _seqGen + 1
        pcall(function() npc:ClearTrackOverrides() end)
        print('[NCN][face] wrinkle sweep done -- ' .. tostring(i) .. ' tracks')
        return
    end
    _sweepStep, _sweepName = i, name
    print(('[NCN][face] sweep %d  %s  <- LOOK NOW'):format(i, name))
    require('lib/Cron').After(_sweepHold, function() sweepRun(i + 1, ctx) end)
end

local function sweepStart()
    if _sweepStep ~= nil then return sweepStop('restarted') end
    local npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
    if not IsDefined(npc) then print('[NCN][face] no NPC targeted'); return end
    local Bodies = require('identity/Bodies')
    _seqGen = _seqGen + 1
    _sweepStep = 0
    local ctx = { gen = _seqGen, epoch = Bodies.Epoch(), ref = Bodies.Ref(npc) }
    print(('[NCN][face] wrinkle sweep: one track at a time, %.1fs each'):format(_sweepHold))
    sweepRun(0, ctx)
end

local function seqStart()
    if _seqStep ~= nil then return seqStop('restarted') end
    -- FAIL BEFORE THE FIRST STEP, not fifteen seconds into it. A stale or missing bake used to walk
    -- the whole sequence printing step lines and posing nothing.
    if ensurePoses() == nil then return end
    local npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
    if not IsDefined(npc) then print('[NCN][face] no NPC targeted'); return end
    local Bodies = require('identity/Bodies')
    -- WHOSE FACE THIS RUN OWNS, decided once. Held as a ref, so it stays hazard-5 safe while no
    -- longer following the player's gaze onto whoever they glance at next.
    _seqGen = _seqGen + 1
    _seqStep = 0
    -- The order is SNAPSHOT for the run: a rebake mid-sequence cannot change the list underneath a
    -- chain that is already walking it.
    local ctx = { gen = _seqGen, epoch = Bodies.Epoch(), ref = Bodies.Ref(npc), seq = seqList() }
    if #ctx.seq == 0 then _seqStep = nil; print('[NCN][face] pose bank has no order list'); return end
    print(('[NCN][face] sequence: %d poses, %.2fs blend + %.2fs hold, gen %d')
          :format(#ctx.seq, _seqBlend, _seqHold, ctx.gen))
    seqRun(1, ctx)
end

-- ---------------------------------------------------------------------------
-- Facial EMOTION test -- the game's OWN authored expressions.
--
-- Orthogonal to the viseme test above, and that's the whole point. The two ride different
-- layers and are designed to compose:
--   emotion : AnimFeature_FacialReaction drives the NPC's anim graph, which plays CDPR's baked
--             emotion clip for THIS npc's own rig+gender. You pass an emotion INDEX, not a clip
--             name, so the engine resolves the right clip per character -- no per-NPC work.
--   visemes : our 17-stage solve writes additive BONE deltas on top of whatever the graph output.
-- So an emote sets the face and our lipsync still moves the mouth over it. Setting an emotion and
-- then talking to the NPC is exactly the blend test.
--
-- (category, idle) pairs are AMM's reverse-engineered table (docs/research/npc-lipsync-and-custom-audio.md §7).
local EMOTIONS = {
    { 'Neutral', 2, 2 }, { 'Joy', 3, 5 },     { 'Smile', 3, 6 },        { 'Anger', 3, 1 },
    { 'Aggressive', 3, 2 }, { 'Sad', 3, 3 },  { 'Disappointed', 3, 4 }, { 'Fear', 3, 11 },
    { 'Terrified', 3, 9 }, { 'Nervous', 3, 10 }, { 'Surprise', 3, 8 },  { 'Disgust', 3, 7 },
    { 'Interested', 1, 3 }, { 'Disinterested', 1, 6 }, { 'Pain', 1, 2 }, { 'Sleepy', 1, 5 },
    { 'Exertion', 1, 1 },
}
local _emotionIdx = 1        -- 1-based index into EMOTIONS (combo selection)
local _emotionApplied = nil  -- name currently pushed (for the UI)
local _emotionWeight = 1.0   -- SetEmotion strength (0..1)
local _emotionHold   = false -- diagnostic: hold expressions instead of letting them decay
local _wrinklesOn = true      -- drive the skin-crease wrinkle tracks; ON by default (docs/facial/wrinkle-tracks.md)
local _traceOn = false
local _wrinkleGain = 1.0      -- gain on the SOLVED wrinkle values (1=untouched); matches the DLL default
local _wrinkleForce = 1.0     -- Force-wrinkles strength: the "is the crease visible at all" test
local _antiStretch = 1.0      -- envelope track 3, the suspected squash gate; defaults to 0 in the rig
local _wrNames = nil          -- the 33 wrinkle track names, loaded from the bake on the game thread
local _wrPick = 0             -- 0 = ALL, else 1-based index into _wrNames
local _wrWithPose = true      -- also write the POSE track the crease derives from (name minus Wrnkl)
local _wrGroupScale = 1.0     -- multiplier on a group's clip values
local _wrSide = 0             -- 0 both, 1 left, 2 right
local _emoNames = {}         -- emotions the LOADED character has (from NCN.ListEmotions)
local _lipSolvers = ''       -- registered lip solvers (from NCN.ListLipSolvers)

-- (_mind is declared ABOVE inspectNpcMind -- see the note there. Declaring it here, after the
-- gather function, silently split it into two variables and blanked the whole panel.)


-- Try to build the feature object. RTTI may know it under the bare name or the anim-namespace
-- prefixed name depending on the dump; try both rather than assume.
local function _newFacialFeature()
    for _, tn in ipairs({ 'handle:AnimFeature_FacialReaction', 'handle:animAnimFeature_FacialReaction' }) do
        local ok, feat = pcall(NewObject, tn)
        if ok and feat then return feat, tn end
    end
    return nil, nil
end

-- EmoDiag: ask the LIVE RTTI what actually exists, instead of trusting AMM's (old) snippet.
-- Prints to the CET console. NCN.DumpType walks the real CRTTISystem class + its parents.
local function emoDiag()
    local npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
    print('[NCN][emo] ---- diag ----')
    print('[NCN][emo] npc targeted: ' .. tostring(IsDefined(npc)))
    if IsDefined(npc) then
        local okc, cls = pcall(function() return npc:GetClassName().value end)
        print('[NCN][emo] npc class: ' .. tostring(okc and cls or '?'))
        for _, m in ipairs({ 'GetAnimationControllerComponent', 'GetStimReactionComponent' }) do
            local ok, comp = pcall(function() return npc[m](npc) end)
            print(string.format('[NCN][emo]   %s -> %s', m,
                (ok and comp ~= nil) and 'OK' or ('MISSING (' .. tostring(comp) .. ')')))
        end
    end
    local feat, tn = _newFacialFeature()
    print('[NCN][emo] NewObject facial feature: ' .. (feat and ('OK via ' .. tn) or 'FAILED (both names)'))

    -- The authoritative part: does the RTTI class exist, and what are the real method names?
    if _NCN and _NCN.DumpType then
        for _, t in ipairs({ 'AnimFeature_FacialReaction', 'animAnimFeature_FacialReaction',
                             'entAnimationControllerComponent', 'gameStimReactionComponent',
                             'StimReactionComponent' }) do
            local s = _NCN.DumpType(t)
            if type(s) == 'string' and s ~= '' then
                -- keep the console readable: only the lines that matter
                local head = s:sub(1, 1)  -- luacheck: ignore
                print('[NCN][emo] == DumpType(' .. t .. ') ==')
                for line in s:gmatch('[^\n]+') do
                    if line:match('^==') or line:match('ApplyFeature') or line:match('Facial')
                       or line:match('category') or line:match('idle') or line:match('not found') then
                        print('[NCN][emo]   ' .. line)
                    end
                end
            end
        end
    end
    print('[NCN][emo] ---- end diag ----')
end

-- mode: 'ApplyFeatureToReplicate' for AI world puppets (the working path -- every NPC you can aim
-- at is a replicated AI puppet, and plain ApplyFeature returns OK but never reaches their graph).
--
-- reset: the facial graph transitions INTO a reaction state and holds it -- there is no
-- self-transition, so pushing a second emotion while one is held does nothing. It has to fall back
-- to idle first, and that takes REAL time (a frame is not enough), hence the 0.35s defer.
--
-- NOTE: field readback is logged but never gates the call. An earlier version bailed out when
-- feat.category didn't read back equal -- but CET's RTTI property reads don't reliably round-trip,
-- so that "safety" check silently blocked every apply. A diagnostic must not prevent the operation
-- it is diagnosing.
local function applyEmotion(idx, reset)
    return function()
        local e = EMOTIONS[idx]
        if not e then return end
        local npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
        if not IsDefined(npc) then print('[NCN][emo] no NPC targeted'); return end

        if reset then
            -- NOT silent: a pcall that swallows this failure looks identical to "the emote did
            -- nothing", and that ambiguity is what made the last three attempts unfalsifiable.
            local okr, errr = pcall(function() npc:GetStimReactionComponent():ResetFacial(0) end)
            print(okr and '[NCN][emo] reset ok, applying in 0.35s...'
                       or ('[NCN][emo] RESET FAILED: ' .. tostring(errr)))
            -- Give the graph REAL time to fall back to idle; one frame is not enough.
            Bridge.Defer(applyEmotion(idx, false), 0.35)
            return
        end

        local anim
        local okc = pcall(function() anim = npc:GetAnimationControllerComponent() end)
        if not okc or not anim then
            print('[NCN][emo] FAILED: no AnimationControllerComponent on this NPC')
            return
        end

        local feat, tn = _newFacialFeature()
        if not feat then
            print('[NCN][emo] FAILED: RTTI has no AnimFeature_FacialReaction (run EmoDiag)')
            return
        end

        local okf = pcall(function() feat.category = e[2]; feat.idle = e[3] end)
        if not okf then
            print('[NCN][emo] WARN: could not set category/idle on ' .. tostring(tn) .. ' — applying anyway')
        end
        -- ApplyFeature is the ONLY method this component has. Live RTTI, from the game:
        --     == entAnimationControllerComponent ==
        --       fn ApplyFeature(CName, handle:animAnimFeature) -> void
        -- There is no ApplyFeatureToReplicate here. Chasing it (from a stale comment in our own
        -- research doc) broke a feature that was already working and cost five rounds of debugging.
        -- The rule this earns: read the RTTI dump BEFORE changing the call, not after it fails.
        local ok, err = pcall(function()
            anim:ApplyFeature(CName.new('FacialReaction'), feat)
        end)
        if ok then
            _emotionApplied = e[1]
            print(string.format('[NCN][emo] ApplyFeature "%s" (category=%d idle=%d) via %s -> OK',
                  e[1], e[2], e[3], tostring(tn)))
        else
            print('[NCN][emo] ApplyFeature FAILED: ' .. tostring(err))
        end
    end
end

local function resetEmotion()
    local npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
    if not IsDefined(npc) then print('[NCN][emo] no NPC targeted'); return end
    local ok, err = pcall(function()
        local stim = npc:GetStimReactionComponent()
        if not stim then error('no StimReactionComponent') end
        stim:ResetFacial(0)
    end)
    -- (loud on purpose -- see applyEmotion)
    _emotionApplied = nil
    print(ok and '[NCN][emo] face reset' or ('[NCN][emo] reset FAILED: ' .. tostring(err)))
end






-- Build the speaker list and fire the native. Fewer real speakers than requested is fine and
-- expected -- nobody has four followers most of the time -- so the rest are invented ids. The
-- mixer does not care whether an id belongs to a body; the slots and the face handoff are the test.
local function _testOverlap(roster, want, bodies)
    local ids = {}
    for i = 1, math.min(#roster, want) do ids[#ids + 1] = roster[i] end
    while #ids < want do ids[#ids + 1] = 'ncn_overlap_test_' .. tostring(#ids + 1) end
    if not (_NCN and _NCN.TestVoiceOverlap) then return 'native missing -- rebuild the DLL' end

    -- AND MOVE THEIR MOUTHS. The audio always overlapped; the FACES did not, because the drive loop
    -- only knows about speakers registered on a real `speak` event and this button fires none. So it
    -- played three voices out of one moving mouth -- the half of the test you cannot hear.
    --
    -- Only ids that have a body: the padding ids are invented to exercise the mixer and belong to
    -- nobody. Registered BEFORE the native starts, so the first frame of audio already has a face.
    local faces = 0
    if bodies then
        for _, id in ipairs(ids) do
            local eid = bodies[id] and IsDefined(bodies[id]) and Eid.Of(bodies[id]) or nil
            local ans = eid and _NCN.BindSpeaker('add', id, eid) or nil
            if ans and ans.added then faces = faces + 1 end
        end
    end

    local msg = _NCN.TestVoiceOverlap(table.concat(ids, ','))

    -- IN THE LOG, not only in the panel string. The panel text is gone the moment the window
    -- closes, and "no mouth moved" then has three indistinguishable causes -- no body resolved, the
    -- drive loop not reaching them, or the solve bailing. Naming which ids got a body separates the
    -- first from the other two without asking anybody to click it again while watching.
    -- "NO BODIES PASSED" AND "BODIES RESOLVED NONE" ARE DIFFERENT FAULTS, and printing both as
    -- "with body: -" cost two wrong diagnoses: the caller was omitting the argument entirely, and the
    -- line read as though the lookups had failed, which sent the hunt into Party's body refs twice.
    if bodies == nil then
        print('[NCN][face] overlap test: NO BODIES TABLE PASSED -- caller bug, not a lookup failure')
        return tostring(msg) .. '  |  faces driven: 0/' .. tostring(#ids) .. ' (no bodies passed)'
    end
    local got, missing = {}, {}
    for _, id in ipairs(ids) do
        if bodies[id] then got[#got + 1] = id else missing[#missing + 1] = id end
    end
    print(('[NCN][face] overlap test: %d/%d faces  with body: %s  without: %s')
          :format(faces, #ids,
                  #got > 0 and table.concat(got, ',') or '-',
                  #missing > 0 and table.concat(missing, ',') or '-'))

    return tostring(msg) .. '  |  faces driven: ' .. tostring(faces) .. '/' .. tostring(#ids)
end

function Facial.DrawVoice()
    -- =========================================================================================
    -- VOICE & LIPSYNC — everything about how the NPC SOUNDS and how the mouth moves.
    -- =========================================================================================
    if section('Voice & lipsync', 'Volume, which lip solver drives the mouth, and where mouth timing comes from.') then
        if _playerVoice == nil then _playerVoice = _cfg.readPlayerVoice() end
        local nextVoice = ImGui.Checkbox('Speak V\'s typed input##ncn_playervoice', _playerVoice)
        if type(nextVoice) == 'boolean' and nextVoice ~= _playerVoice then
            _pending[#_pending + 1] = function()
                if _cfg.writePlayerVoice(nextVoice) then _playerVoice = nextVoice end
            end
        end
        help('Uses V\'s character-creation voice choice. Direct TTS; it does not rewrite the text.')
        ImGui.Separator()

        -- ---- The native facial tick: the only thing that moves a face. docs/design/speaker-drive-record.md §7
        do
            -- Read on the game thread (onDraw is the render thread); the line shows last frame's answer.
            -- One read in flight: the queue drains one a frame. Re-asked after 1 s, as ResetLive may drop it.
            local now = os.clock()
            if not _faceTick.queuedAt or now - _faceTick.queuedAt > 1.0 then
                _faceTick.queuedAt = now
                _pending[#_pending + 1] = function()
                    _faceTick.queuedAt = nil
                    if _NCN and _NCN.ReadFacialTick then _faceTick.on, _faceTick.known = _NCN.ReadFacialTick() end
                end
            end
            local on, known = _faceTick.on, _faceTick.known
            ImGui.Text(not known and 'Face tick: unknown -- the native did not answer'
                       or on and 'Face tick: running' or 'Face tick: NOT RUNNING -- no face is driven')
            ImGui.SameLine()
            help('The DLL drives every face each frame, off its speaker record. It holds itself through '
                 .. 'every load; not running outside a load means the Running state was refused -- see '
                 .. 'nightcitynet-brain.log.')
        end
        ImGui.Separator()

        -- ---- Volume (live + persisted)
        ImGui.Text('Volume')
        if _voiceVol == nil then _voiceVol = _cfg.readVoiceVol() end
        ImGui.SetNextItemWidth(S(300))
        local nv = ImGui.SliderFloat('##ncn_vol', _voiceVol or 2.5, 0.0, 6.0, '%.1f')
        if type(nv) == 'number' and math.abs(nv - (_voiceVol or 2.5)) > 0.001 then
            _voiceVol = nv
            -- ONE CLOSURE: apply and persist together. The write reaches NCN_ConfigSet, so it
            -- belongs on the game thread with the apply, not beside it in Draw.
            _pending[#_pending + 1] = function()
                if _NCN and _NCN.SetAudioVolume then _NCN.SetAudioVolume(nv) end
                _cfg.writeVoiceVol(nv)                           -- save for next launch
            end
        end
        ImGui.SameLine()
        ImGui.Text('(1.0 = unity; applies live, saved to config)')

        -- SFX: body sounds and moans, recorded packs levelled in the DLL, so not on the voice volume.
        if _sfxVol.v == nil then _sfxVol.v = _cfg.readSfxVol() end
        ImGui.SetNextItemWidth(S(300))
        local sv = ImGui.SliderFloat('SFX##ncn_sfx_volume', _sfxVol.v, 0.0, 2.0, '%.2f')
        if type(sv) == 'number' and math.abs(sv - _sfxVol.v) > 0.001 then
            _sfxVol.v = sv
            _pending[#_pending + 1] = function()
                if _NCN and _NCN.SfxGain and not _NCN.SfxGain(sv) then
                    print('[NCN][audio] SfxGain: no audio device, not applied live')
                end
                _cfg.writeSfxVol(sv)
            end
        end
        help('Body sounds and moans together (a moan from the next one). 1.0 = the levelled default; '
             .. 'applies live, saved to config.')

        -- ---- Lip solver (A/B). Swap the lip layer LIVE and re-run the same line: lipsync is
        -- judged by eye, so the only meaningful comparison is the same audio, same NPC, same
        -- camera, one solver then the other.
        ImGui.Separator()
        ImGui.Text('Lip solver  (A/B — swap live, then replay the same line)')
        if _lipSolvers == '' and _NCN and _NCN.ListLipSolvers then
            _lipSolvers = _NCN.ListLipSolvers()
        end
        ImGui.Text('  registered: ' .. (_lipSolvers ~= '' and _lipSolvers or '?') .. '   (* = active)')
        for name in tostring(_lipSolvers):gmatch('[^,]+') do
            local clean = name:gsub('%*', '')
            if ImGui.Button(clean .. '##lipsolver', 0, 0) then
                _pending[#_pending + 1] = function()
                    if _NCN and _NCN.SetLipSolver then
                        local ok = _NCN.SetLipSolver(clean)
                        print('[NCN][lip] SetLipSolver "' .. clean .. '" -> ' .. tostring(ok))
                        if _NCN.ListLipSolvers then _lipSolvers = _NCN.ListLipSolvers() end
                    end
                end
            end
            ImGui.SameLine()
        end
        ImGui.Text('')
        help('viseme-lerp: our hand table, ~18 tracks.   viseme-dom: articulatory + Cohen-Massaro.')

        -- ---- Lipsync timing
        ImGui.Separator()
        ImGui.Text('Mouth timing')
        if _phonemeTs == nil then
            _phonemeTs = _cfg.readPhonemeTs()
            -- No live push on load: the DLL already read tts.phoneme_timestamps from the same
            -- config at NCN_Configure, so it and this checkbox start in agreement.
        end
        local np = ImGui.Checkbox('Measured phoneme timing (TTS)##ncn_phonemets', _phonemeTs == true)
        if type(np) == 'boolean' and np ~= _phonemeTs then
            _phonemeTs = np
            _pending[#_pending + 1] = function()                 -- apply and persist, game thread
                if _NCN and _NCN.SetPhonemeTimestamps then _NCN.SetPhonemeTimestamps(np) end
                _cfg.writePhonemeTs(np)
            end
        end
        ImGui.SameLine()
        ImGui.Text('(applies live, saved to config)')
        help('ON: timing comes from the audio the TTS actually made (+~250ms/sentence).')
        help('OFF: predicted from the G2P duration model (free).')
        help('Sentence 1 of a turn always uses the model, so reply speed never changes.')

        -- ---- Dialogue scene gate: suppress OUR voice during the game's own dialogue.
        ImGui.Separator()
        ImGui.Text('Dialogue scene gate  (do not talk over the game)')
        local liveTier = _live.sceneTier
        ImGui.Text('  live scene tier: ' .. tostring(liveTier or '?') ..
                   '   (1 roam  2 hangout  3 locked-convo  4 traversal  5 cinematic)')
        if _sceneTier == nil then _sceneTier = _cfg.readSceneTier() end
        ImGui.SetNextItemWidth(S(300))
        -- 2..6: 6 = never suppress. Suppress when live tier >= this value.
        local nt = ImGui.SliderInt('Suppress at tier >=##ncn_scenetier', _sceneTier or 3, 2, 6)
        if type(nt) == 'number' and nt ~= _sceneTier then
            _sceneTier = nt
            -- The live apply is a plain Lua flag and may stay here; the PERSIST reaches
            -- NCN_ConfigSet and is queued.
            if _NCN and _NCN.SetSceneThreshold then
                _NCN.SetSceneThreshold(nt)   -- apply live
            end
            _pending[#_pending + 1] = function() _cfg.writeSceneTier(nt) end
        end
        ImGui.SameLine()
        ImGui.Text(_sceneTier == 6 and '(never)' or '(applies live, saved)')

        -- ---- Parallel voices: force the overlap ordinary play almost never produces.
        --
        -- audio.max_parallel_voices lets five NPCs be heard at once, but a session only overlaps if
        -- two of them happen to speak in the same moment -- a whole session logged `overlap x0`.
        -- This plays the LAST line again as several speakers, so the mixing, the face handoff and
        -- the per-speaker stop can be heard on demand instead of waited for.
        ImGui.Separator()
        ImGui.Text('Parallel voices  (play the last line as several speakers)')
        local roster = {}
        -- RESOLVED ON THE GAME THREAD, AT CLICK TIME. `bodies` is read only by _testOverlap, which
        -- only runs from a _pending closure, so resolving it in Draw was a thread violation and
        -- pure waste -- one Game.FindEntityByID per party member, every frame, for a table nobody
        -- read until a click. It also held handles across a frame, which identity/Bodies.lua's
        -- header forbids: a handle is good for the CURRENT frame, and IsDefined passes on a reused
        -- slot. The render-thread guard could not see it -- Party.BodyOf returns early when bodyRef
        -- has no entry, and headless nobody has ever joined the party.
        local function resolveBodies(ids)
            local out = {}
            for _, id in ipairs(ids) do
                local okB, b = pcall(_Party.BodyOf, id)
                if okB and IsDefined(b) then out[id] = b end
            end
            return out
        end
        do
            -- REBUILD THE REFS FIRST, or every member is bodiless. Party.BodyOf reads bodyRef, which
            -- is LUA state: a CET "reload all mods" wipes it while the NATIVE roster survives, so
            -- after any reload every member resolves to nil and this button drove zero faces --
            -- measured, "0/2 faces with body: -". Iterating on Lua means reloading constantly, so
            -- this is the normal state here, not an edge case.
            --
            -- ReacquireBodies is the cure the codebase already has: it matches the roster's surviving
            -- bodyEid against nearby bodies. Self-gating -- it only scans while somebody has no ref
            -- at all, which after one successful sweep is nobody -- so calling it on a button press
            -- costs nothing once things are healthy.
            -- ENQUEUED, NOT CALLED. This is Draw -- the RENDER thread -- and ReacquireBodies
            -- reaches Bodies.Nearby(60 m, 24), which ran every frame this section was open. The
            -- cost of deferring: the first frame after opening draws with whatever refs already
            -- exist, the next frame has them.
            if _AIControl and _AIControl.ReacquireBodies then
                _pending[#_pending + 1] = function() pcall(_AIControl.ReacquireBodies) end
            end
            -- THE SAMPLED ROSTER, not a fresh Party.List: that call crosses the RTTI boundary and
            -- decodes JSON, which is a game-thread job and is why _live.party exists.
            local rows = _live.party
            if type(rows) == 'table' then
                for _, m in ipairs(rows) do
                    -- A PARTY ROW CARRIES bodyEid, NOT A HANDLE -- a u64 EntityID crossing as a
                    -- STRING, because it does not survive a Lua double. Only the ID is taken here;
                    -- resolveBodies turns it into a body on the game thread, at click time.
                    if m and m.npcId and m.npcId ~= '' then roster[#roster + 1] = m.npcId end
                end
            end
            -- The NPC V is looking at counts as a speaker too, so this works with nobody following.
            -- Bridge sampled their npcId on the game thread: Bodies.LastAimed plus NpcIdOf is the
            -- identity resolver, not a field read.
            local tid = _live.npcId
            if type(tid) == 'string' and tid ~= '' then
                local dup = false
                for _, v in ipairs(roster) do if v == tid then dup = true end end
                if not dup then roster[#roster + 1] = tid end
            end
        end
        ImGui.Text('  speakers found: ' .. tostring(#roster) ..
                   (#roster > 0 and ('  (' .. table.concat(roster, ', ') .. ')') or ''))
        -- Below two REAL speakers there is nothing to overlap, so pad with invented ids: the point is
        -- the mixer, and it does not care whether an id belongs to a body.
        -- QUEUED, LIKE EVERY OTHER BUTTON IN THIS MENU. A click body runs on the render thread just
        -- as the rest of Draw does, and _testOverlap crosses to the DLL and drives faces. The
        -- bodies are resolved inside the closure, on the game thread, in the frame they are used.
        local function queueOverlap(n)
            _pending[#_pending + 1] = function()
                _voiceOverlapMsg = _testOverlap(roster, n, resolveBodies(roster))
            end
        end
        if ImGui.Button('Play as 2##ncn_ovl2', 0, 0) then queueOverlap(2) end
        ImGui.SameLine()
        if ImGui.Button('Play as 3##ncn_ovl3', 0, 0) then queueOverlap(3) end
        ImGui.SameLine()
        if ImGui.Button('Play as 5##ncn_ovl5', 0, 0) then queueOverlap(5) end
        ImGui.SameLine()
        if ImGui.Button('Stop all##ncn_ovlstop', 0, 0) then
            _pending[#_pending + 1] = function()
                if _NCN and _NCN.StopVoice then _NCN.StopVoice() end
                _voiceOverlapMsg = 'stopped'
            end
        end
        help('Replays the most recent synthesized line as N speakers at once.')
        help('Listen for them together; then grep the log for "[voice] overlap".')
        if _voiceOverlapMsg then ImGui.Text('  ' .. tostring(_voiceOverlapMsg)) end

        -- ---- Spatial audio orbit. docs/design/voice-directivity.md §0
        ImGui.Separator()
        ImGui.Text('Spatial audio orbit  (a test voice circling V, marker on it)')
        local o = _AudioOrbit.opts
        if _AudioOrbit.Running() then
            if ImGui.Button('Stop orbit##ncn_orbit', S(120), 0) then
                _pending[#_pending + 1] = function() _AudioOrbit.Stop('panel') end
            end
        elseif ImGui.Button('Start orbit##ncn_orbit', S(120), 0) then
            _pending[#_pending + 1] = function()
                local ok, why = _AudioOrbit.Start()
                if not ok then print('[NCN][orbit] not started: ' .. tostring(why)) end
            end
        end
        ImGui.SameLine()
        local np2 = ImGui.Checkbox('park##ncn_orbitpark', _AudioOrbit.Paused())
        if type(np2) == 'boolean' then _AudioOrbit.SetPaused(np2) end
        ImGui.SameLine()
        local nr = ImGui.Checkbox('follow V\'s facing##ncn_orbitrel', o.relative)
        if type(nr) == 'boolean' then o.relative = nr end
        ImGui.SetNextItemWidth(S(300))
        local nrad = ImGui.SliderFloat('radius##ncn_orbitr', o.radius, 0.5, 40.0, '%.1f m')
        if type(nrad) == 'number' then o.radius = nrad end
        ImGui.SetNextItemWidth(S(300))
        local nper = ImGui.SliderFloat('one lap##ncn_orbitp', o.period, 2.0, 30.0, '%.0f s')
        if type(nper) == 'number' then o.period = nper end
        ImGui.SetNextItemWidth(S(300))
        local nhgt = ImGui.SliderFloat('height##ncn_orbith', o.height, -1.0, 3.0, '%.1f m above feet')
        if type(nhgt) == 'number' then o.height = nhgt end
        if _AudioOrbit.Paused() then
            ImGui.SetNextItemWidth(S(300))
            local nb2 = ImGui.SliderFloat('bearing##ncn_orbitb', _AudioOrbit.Bearing(), -180.0, 180.0,
                                          '%.0f deg')
            if type(nb2) == 'number' then _AudioOrbit.SetBearing(nb2) end
        end
        help('Bearing: 0 front, +90 left, 180 behind, -90 right. Park, then drag it.')
        help('Voices are full volume inside 8 m: take the radius past that to hear falloff.')
        ImGui.Text('facing:')
        for _, f in ipairs(_AudioOrbit.FACINGS) do
            ImGui.SameLine()
            if ImGui.Button((o.facing == f and '> ' .. f .. ' <' or f) .. '##ncn_orbitf' .. f, 0, 0) then
                o.facing = f
            end
        end
        help('Plays the newest synthesized line on repeat. Say something first.')
        ImGui.Text('  ' .. _AudioOrbit.Status())

        -- ---- Voice facing: the cone every NPC voice uses. docs/design/voice-directivity.md §3.3
        ImGui.Separator()
        ImGui.Text('Voice facing  (NPC voices come from the head and fade behind them)')
        if _cone == nil then
            -- nil is "could not ask yet" (DLL not up): ask again next frame rather than latching.
            if not _coneAsked then
                _coneAsked = true
                _pending[#_pending + 1] = function()
                    _cone = _NCN.ReadVoiceCone()
                    if _cone == nil then _coneAsked = false end
                end
            end
            ImGui.Text('  reading the cone from the DLL...')
        else
            local changed, released = false, false
            local non = ImGui.Checkbox('on##ncn_coneon', _cone.on)
            if type(non) == 'boolean' and non ~= _cone.on then _cone.on = non; changed, released = true, true end
            ImGui.SameLine()
            ImGui.Text(_cone.on and '(head + cone)' or '(OFF: feet, omnidirectional -- the old way)')
            ImGui.SetNextItemWidth(S(300))
            local ni = ImGui.SliderFloat('full volume within##ncn_conei', _cone.inner, 0.0, 360.0, '%.0f deg')
            if type(ni) == 'number' and ni ~= _cone.inner then _cone.inner = ni; changed = true end
            released = released or ImGui.IsItemDeactivatedAfterEdit() == true
            ImGui.SetNextItemWidth(S(300))
            -- The engine keeps outer >= inner; the slider does too, so it never shows a number it lost.
            local no = ImGui.SliderFloat('fade ends at##ncn_coneo', _cone.outer, _cone.inner, 360.0, '%.0f deg')
            if type(no) == 'number' and no ~= _cone.outer then _cone.outer = no; changed = true end
            released = released or ImGui.IsItemDeactivatedAfterEdit() == true
            ImGui.SetNextItemWidth(S(300))
            local ng = ImGui.SliderFloat('volume behind##ncn_coneg', _cone.gain, 0.0, 1.0, '%.2f')
            if type(ng) == 'number' and ng ~= _cone.gain then _cone.gain = ng; changed = true end
            released = released or ImGui.IsItemDeactivatedAfterEdit() == true
            if changed or released then
                local c = { on = _cone.on, inner = _cone.inner, outer = math.max(_cone.outer, _cone.inner),
                            gain = _cone.gain }
                _pending[#_pending + 1] = function()
                    _NCN.SetVoiceCone(c.on, c.inner, c.outer, c.gain)
                    local held = _NCN.ReadVoiceCone()
                    if held then _cone = held end
                    -- Logged on release, not per dragged frame: the tuned numbers are what we keep.
                    if released and held then
                        print(('[NCN][audio] voice cone %s inner=%.0f outer=%.0f behind=%.2f')
                              :format(held.on and 'on' or 'OFF', held.inner, held.outer, held.gain))
                    end
                end
            end
            help('Live, not saved. Tune with the orbit parked behind V, facing "toward V" then "away".')
        end

        -- ---- Voice filter: what the targeted NPC's voice passes through. docs/design/voice-filter.md §5
        ImGui.Separator()
        local vid = _live.npcId
        if type(vid) ~= 'string' or vid == '' then
            ImGui.Text('Voice filter  (look at an NPC)')
        else
            ImGui.Text('Voice filter  for ' .. vid)
            if _vfiltFor ~= vid then
                _vfiltFor, _vfilt, _vfiltMsg = vid, nil, nil
                _pending[#_pending + 1] = function()
                    local f, why = _NCN.ReadVoiceFilters(vid)
                    _vfilt = f
                    if not f then _vfiltMsg = 'could not read: ' .. tostring(why) end
                end
            end
            local function write(layer, kind)
                _pending[#_pending + 1] = function()
                    local ok, why = _NCN.WriteVoiceFilter(vid, layer, kind)
                    _vfiltMsg = ok and (layer .. ' ' .. (kind == '' and 'cleared' or kind)) or ('refused: ' .. tostring(why))
                    _vfilt = _NCN.ReadVoiceFilters(vid)
                end
            end
            if ImGui.Button('loudspeaker##ncn_vfbody', 0, 0) then write('body', 'loudspeaker') end
            ImGui.SameLine()
            if ImGui.Button('maelstrom##ncn_vfbodym', 0, 0) then write('body', 'maelstrom') end
            ImGui.SameLine()
            if ImGui.Button('no body filter##ncn_vfbody0', 0, 0) then write('body', '') end
            ImGui.SameLine()
            if ImGui.Button('muffled##ncn_vfmouth', 0, 0) then write('mouth', 'muffled') end
            ImGui.SameLine()
            if ImGui.Button('no muffle##ncn_vfmouth0', 0, 0) then write('mouth', '') end
            if _vfilt then
                local function show(k) return (k == nil or k == '') and '-' or k end
                ImGui.Text(('  body %s   mouth %s   line %s'):format(show(_vfilt.body), show(_vfilt.mouth), show(_vfilt.line)))
                if _vfilt.body == 'loudspeaker' then
                    local lvl = tonumber(_vfilt.level) or 0.5
                    ImGui.SetNextItemWidth(S(300))
                    local nl = ImGui.SliderFloat('loudspeaker level##ncn_vflevel', lvl, 0.0, 1.0, '%.2f')
                    local released = ImGui.IsItemDeactivatedAfterEdit() == true
                    if type(nl) == 'number' and (nl ~= lvl or released) then
                        _vfilt.level = nl
                        _pending[#_pending + 1] = function()
                            local ok, why = _NCN.WriteVoiceLevel(vid, nl)
                            if not ok then _vfiltMsg = 'level refused: ' .. tostring(why)
                            elseif released then print(('[NCN][audio] %s loudspeaker level %.2f'):format(vid, nl)) end
                        end
                    end
                    help('Live on a sounding line: 0 spoken into it, 0.5 as shipped, 1 pushed hard (louder, carries far).')
                end
            end
            if _vfiltMsg then ImGui.Text('  ' .. _vfiltMsg) end
            help('From their next line. Live, not saved: a profile keeps one with voice.filter.')
        end
    end
end
function Facial.Draw()
    -- =========================================================================================
    -- FACIAL — drive the face directly, with no LLM and no TTS in the way.
    -- =========================================================================================
    if section('Facial testing', 'Push visemes and emotions straight at the targeted NPC, with no turn running.') then
        -- Visemes: an offline-solved pose (the real 17-stage CP77 facial solve) applied as
        -- ~100-170 additive bone deltas. These are LIP shapes a jaw-only rig cannot make -- the
        -- in-game proof that tracks->bones works. See docs/facial/facial-lipsync-plan.md.
        ImGui.Text('Visemes' .. (_facialApplied and ('  [' .. _facialApplied .. ']') or ''))
        for i, p in ipairs({ 'jaw_open', 'pucker', 'wide', 'seal', 'fv', 'aa' }) do
            if i > 1 then ImGui.SameLine() end
            if ImGui.Button(p, 0, 0) then
                _pending[#_pending + 1] = applyFacialPose(p)
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Clear pose##face', 0, 0) then
            _pending[#_pending + 1] = clearFacialPose
        end

        -- THE UPPER-FACE SEQUENCE. The viseme row above is all mouth; this walks the brows, lids,
        -- gaze and the asymmetric shapes, holding each so they can be judged one at a time.
        local running = _seqStep ~= nil
        -- Draw runs on the RENDER thread, so this must not require the bank: `_seqCount` is stamped
        -- by the run itself on the game thread, and the label falls back to a plain word until then.
        ImGui.Text('Sequence' .. (running and ('  [' .. tostring(_seqStep) .. '/'
                                               .. tostring(_seqCount) .. '  '
                                               .. tostring(_seqName or '')) .. ']' or ''))
        if ImGui.Button((running and 'Stop##faceseq' or 'Run pose sequence##faceseq'), 0, 0) then
            _pending[#_pending + 1] = running and function() seqStop('user') end or seqStart
        end
        ImGui.SameLine()
        ImGui.SetNextItemWidth(S(110))
        local nh = ImGui.SliderFloat('hold##ncn_seqhold', _seqHold, 0.25, 4.0, '%.2fs')
        if nh ~= _seqHold then _seqHold = nh end
        ImGui.SameLine()
        ImGui.SetNextItemWidth(S(110))
        local nb = ImGui.SliderFloat('blend##ncn_seqblend', _seqBlend, 0.0, 1.5, '%.2fs')
        if nb ~= _seqBlend then _seqBlend = nb end
        help('Brows, lids, gaze and the asymmetric poses, one at a time.')
        help('blend = ease INTO each pose; hold = time at rest on it. blend 0 snaps.')
        help('Watch the FOREHEAD and the crow\'s feet -- those creases never fire during speech.')

        -- EMOTION: CDPR's authored idle__<emotion> track curves, blended into the SAME solve as
        -- the visemes. Unlike the engine's AnimFeature emote this works on an NPC inside a scene
        -- (we write bone deltas after the graph) and it does not fight the lipsync.
        ImGui.Separator()
        ImGui.Text('Emotion  <' .. BUILD .. '>'
                   .. (_emotionApplied and ('  [' .. _emotionApplied .. ']') or ''))
        -- The list is whatever the LOADED character actually has -- NOT a hardcoded table.
        -- Emotions are CDPR's authored clips and differ per character (Panam has happy/anger/
        -- aggression/exertion and no "joy" or "smile" at all), so a fixed menu just invites
        -- SetEmotion to return false on names that were never in the file. Refreshed by Rescan.
        if #_emoNames == 0 then
            ImGui.Text('  (no emotions loaded — aim at an NPC and press Rescan)')
        else
            ImGui.SetNextItemWidth(S(180))
            local ni = ImGui.Combo('##ncn_emo', _emotionIdx - 1, _emoNames, #_emoNames)
            if type(ni) == 'number' then _emotionIdx = ni + 1 end
            if _emotionIdx > #_emoNames then _emotionIdx = 1 end
            ImGui.SameLine()
        end
        if ImGui.Button('Rescan', 0, 0) then
            _pending[#_pending + 1] = function()
                local npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
                if IsDefined(npc) and _NCN and _NCN.SetFacialCharacter then
                    local okn, n = pcall(function() return tostring(npc:GetTweakDBFullDisplayName(true)) end)
                    if okn and n and n ~= '' then
                        _NCN.SetFacialCharacter(n, _NCN.GenderOf and _NCN.GenderOf(npc) or 'Female')
                    end
                end
                _emoNames = {}
                _emotionIdx = 1
                local csv = (_NCN and _NCN.ListEmotions) and _NCN.ListEmotions() or ''
                for nm in tostring(csv):gmatch('[^,]+') do _emoNames[#_emoNames + 1] = nm end
                print('[NCN][emo] this character has: [' .. tostring(csv) .. ']')
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Apply', 0, 0) then
            local nm = _emoNames[_emotionIdx] or ''
            local w  = _emotionWeight
            _pending[#_pending + 1] = function()
                local npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
                if IsDefined(npc) and _NCN and _NCN.SetFacialCharacter then
                    -- load THAT character's rig + emotions first, else we drive the default face
                    local okn, n = pcall(function() return tostring(npc:GetTweakDBFullDisplayName(true)) end)
                    if okn and n and n ~= '' then
                        _NCN.SetFacialCharacter(n, _NCN.GenderOf and _NCN.GenderOf(npc) or 'Female')
                    end
                end
                -- NOT a silent nil-guard: if the wrapper is missing, SAY SO. A quiet skip here
                -- is precisely what produced "click Apply, nothing happens, and no log line" --
                -- the one failure mode that gives you nothing to debug with.
                if not (_NCN and _NCN.SetEmotion) then
                    print('[NCN][emo] NCN.SetEmotion is nil — bridge not reloaded (or DLL not restarted)')
                    return
                end
                if _setEmotionTarget then _setEmotionTarget(npc) end   -- else nothing solves it
                local ok = _NCN.SetEmotion(nm, w)
                _emotionApplied = ok and (nm .. ' ' .. string.format('%.0f%%', w * 100)) or nil
                print('[NCN][emo] SetEmotion("' .. nm .. '", ' .. w .. ') -> ' .. tostring(ok))
                if not ok and _NCN.ListEmotions then
                    print('[NCN][emo] this character has: [' .. tostring(_NCN.ListEmotions()) .. ']')
                end
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Clear emotion##emo', 0, 0) then
            _pending[#_pending + 1] = function()
                if _NCN and _NCN.SetEmotion then _NCN.SetEmotion('', 0.0) end
                local npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
                if IsDefined(npc) then
                    local cleared, why = _NCN.ClearPoseAdditive(Eid.Of(npc))
                    if not cleared then print('[NCN][emo] clear failed: ' .. tostring(why)) end
                end
                if _setEmotionTarget then _setEmotionTarget(nil) end
                _emotionApplied = nil
            end
        end
        ImGui.SameLine()
        if ImGui.Button('List emotions', 0, 0) then
            _pending[#_pending + 1] = function()
                if _NCN and _NCN.ListEmotions then
                    print('[NCN][emo] available: ' .. tostring(_NCN.ListEmotions()))
                end
            end
        end
        ImGui.SetNextItemWidth(S(220))
        local nw = ImGui.SliderFloat('strength##ncn_emow', _emotionWeight, 0.0, 1.0, '%.2f')
        if type(nw) == 'number' then _emotionWeight = nw end
        help('Emotion rides the SAME solve as the visemes (track space), so it works on Panam')
        help('inside a scene and does not fight the mouth. Shows on a silent face too.')

        -- HOLD: the diagnostic for "did it apply at all?".
        --
        -- A conversation emotion attacks, sustains a few seconds and decays -- ~5s for `happy`,
        -- against a reply that can run 20. So an expression that IS working looks exactly like one
        -- that never arrived, unless you happen to be watching the right five seconds. Held, the
        -- question becomes answerable by eye: the face changes and STAYS changed, or it does not.
        local nh = ImGui.Checkbox('Hold emotions (no decay) — diagnostic##ncn_emohold', _emotionHold == true)
        if type(nh) == 'boolean' and nh ~= _emotionHold then
            _emotionHold = nh
            _pending[#_pending + 1] = function()                 -- apply on the game thread
                if _NCN and _NCN.SetEmotionHold then _NCN.SetEmotionHold(nh) end
                print('[NCN][emo] hold ' .. (nh and 'ON — expressions will not decay'
                                                or 'off — envelopes decay normally'))
            end
        end
        help('ON: an expression attacks as authored, then stays put forever. Use it when you cannot')
        help('tell whether the emotion reached the face -- it removes the timing from the question.')

        -- WRINKLES: the 33 stage-17 skin-crease weights (forehead furrow, nasolabial fold,
        -- crow's-feet) the solve computes and normally discards. This toggle makes ApplyFacial
        -- push them as track overrides alongside the bones -- the ONE in-game look that settles
        -- whether the override lands after the game's own facial solve. See docs/facial/wrinkle-tracks.md.
        ImGui.Separator()
        local nwr = ImGui.Checkbox('Drive wrinkles (skin creases)##ncn_wrinkles', _wrinklesOn == true)
        if type(nwr) == 'boolean' and nwr ~= _wrinklesOn then
            _wrinklesOn = nwr
            _pending[#_pending + 1] = function()                 -- apply on game thread
                if _NCN and _NCN.SetWrinklesEnabled then _NCN.SetWrinklesEnabled(nwr) end
            end
        end
        ImGui.SameLine()
        ImGui.Text(_wrinklesOn and '(on -- creases show while she speaks)' or '(off)')

        -- ATTRIBUTION, not inputs. The [face] log line reports env/frac/emotion -- what went IN --
        -- and every "why did the jaw do that" question needs what came OUT and whose fault it was.
        -- This logs the mouth rotation split by contributor, every frame, for every loaded face.
        -- Two extra solves per frame, so it is a debug session tool: turn it on, reproduce, off.
        local ntr = ImGui.Checkbox('Trace what moves the mouth##ncn_facetrace', _traceOn == true)
        if type(ntr) == 'boolean' and ntr ~= _traceOn then
            _traceOn = ntr
            _pending[#_pending + 1] = function()                 -- apply on game thread
                -- The phase edges ([face.phase]) are the DLL's too, and ride this same flag.
                if _NCN and _NCN.SetFacialTrace then _NCN.SetFacialTrace(ntr) end
            end
        end
        ImGui.SameLine()
        ImGui.Text(_traceOn and '(ON -- grep [face.trace]; costs 2 extra solves/frame)' or '(off)')
        help('ON by default (confirmed in-game). Only visible during a turn (needs the facial')
        help('solve running). Values are machine-checked offline (test_facial).')

        -- GAIN: multiply the SOLVED wrinkle values before writing, so faint speech creases read
        -- stronger while keeping the natural per-expression shape (only the RIGHT wrinkles light up).
        -- 1.0 = untouched; the DLL clamps the result to 1.0. Does NOT affect the Force test below.
        ImGui.SetNextItemWidth(S(220))
        local ng = ImGui.SliderFloat('wrinkle gain##ncn_wrinklegain', _wrinkleGain, 0.0, 4.0, '%.2f')
        if type(ng) == 'number' and ng ~= _wrinkleGain then
            _wrinkleGain = ng
            _pending[#_pending + 1] = function()
                if _NCN and _NCN.SetWrinkleGain then _NCN.SetWrinkleGain(ng) end
            end
        end
        help('x1 = the raw solve (subtle during calm speech). Try x2-x3 to make creases read.')

        -- TWO CONTROLS, NOT FIVE. There used to be a separate Force slider + Force + Clear here on
        -- top of the sweep and the probe -- three ways to write the same array, two of which
        -- REPLACED it and so silently wiped whatever the third had just set. That is what made the
        -- antiStretch test measure nothing several times over. What is left:
        --
        --   SWEEP  -- walk every track automatically, one at a time, to find which slots are live.
        --   PROBE  -- pick ALL or ONE track, set its value and antiStretch, write both in one pass.
        --
        -- The probe's "ALL" is exactly what Force did, so nothing is lost by its removal.

        -- THE SWEEP: all-at-once cannot tell a dead slot from a subtle one. This lights ONE crease
        -- at a time and names it in the log, so which slots actually reach the shader can be read
        -- off the screen instead of inferred.
        local sweeping = _sweepStep ~= nil
        if ImGui.Button((sweeping and 'Stop sweep##wrsweep' or 'Sweep creases one by one##wrsweep'), 0, 0) then
            _pending[#_pending + 1] = sweeping and function() sweepStop('user') end or sweepStart
        end
        ImGui.SameLine()
        ImGui.SetNextItemWidth(S(110))
        local nsh = ImGui.SliderFloat('per track##ncn_sweephold', _sweepHold, 0.5, 4.0, '%.1fs')
        if type(nsh) == 'number' then _sweepHold = nsh end
        if sweeping then
            ImGui.SameLine()
            ImGui.Text('  [' .. tostring(_sweepStep) .. '] ' .. tostring(_sweepName or ''))
        end
        help('Watch for a crease and note which names produce one -- that is the map of live slots.')

        -- antiStretch (envelope track 3) -- THE SUSPECTED SQUASH GATE.
        --
        -- The head material blends TWO wrinkle normal maps: Detailmap_Stretch (forehead furrows,
        -- mouth) and Detailmap_Squash (crow's feet, brow frown, nose sneer). In game only the
        -- stretch half ever renders. There is no "squash" track among the 414 -- but track 3 is
        -- literally named `antiStretch`, it is an ENVELOPE (a single global scalar, which is the
        -- shape a shader param would take), its reference default is 0.000, and NOTHING in our
        -- solver or in the Blender addon's has ever written it. A squash contribution scaled by an
        -- envelope pinned at zero is exactly the symptom.
        --
        -- No native needed: reds SetTrackOverride upserts by name into the SAME array ForceWrinkles
        -- replaces, so press Force first and this rides alongside it rather than wiping it.
        -- ONE WRITE, NO ORDERING. The two Force natives each REPLACE the whole override array, so
        -- anything set separately was destroyed by the next write -- which is why every antiStretch
        -- test so far measured nothing: it never coexisted with a crease weight for more than a
        -- second. This writes the selection AND antiStretch in one pass through reds
        -- SetTrackOverride, which upserts, so there is no order to get wrong and nothing to wipe.
        ImGui.Separator()
        ImGui.Text('Crease probe  (one write: track + antiStretch)')
        if _wrNames == nil then
            -- Draw is the render thread; the bank load is queued rather than required here.
            _wrNames = false
            _pending[#_pending + 1] = function()
                local bank = ensurePoses()
                _wrNames = (bank and bank.wrinkles) or {}
                print('[NCN][face] crease probe: ' .. tostring(#_wrNames) .. ' wrinkle track names loaded')
            end
        end
        local names = (type(_wrNames) == 'table') and _wrNames or {}
        if #names == 0 then
            ImGui.Text('  (loading track names...)')
        else
            -- Entry 1 is ALL, then one per track, so a single control covers "everything at once"
            -- and "just the one I care about".
            local items = { 'ALL (' .. #names .. ')' }
            for _, n in ipairs(names) do items[#items + 1] = n end
            ImGui.SetNextItemWidth(S(330))
            local ni = ImGui.Combo('##ncn_wrpick', _wrPick, items, #items)
            if type(ni) == 'number' then _wrPick = ni end

            -- 1.0 IS THE REAL CEILING, and it is the formula that says so, not our clamp: stage 17
            -- is `1-(1-pose)^2`, a parabola peaking at exactly 1.0 when pose = 1.0 and falling back
            -- to 0.0 at pose = 2.0. The engine can never emit a wrinkle weight above 1.0 from any
            -- pose, so asking the shader for 2.0 asks for something it is never sent -- a null
            -- result there means nothing. The range still allows it for one honest question (does
            -- the shader clamp or wrap?), but 1.0 is where the real answers are.
            ImGui.SetNextItemWidth(S(130))
            local nv = ImGui.SliderFloat('value##ncn_wrval', _wrinkleForce, -1.0, 2.0, '%.2f')
            if type(nv) == 'number' then _wrinkleForce = nv end
            ImGui.SameLine()
            -- 0..1, NOT 0..2. The addon's own envelope table is `max = 2.0 if index in {1,2,7,8}
            -- else 1.0` -- upperFace, lowerFace, jaliJaw, jaliLips. Track 3 is not one of them.
            ImGui.SetNextItemWidth(S(130))
            local nas = ImGui.SliderFloat('antiStretch##ncn_antistretch', _antiStretch, 0.0, 1.0, '%.2f')
            if type(nas) == 'number' then _antiStretch = nas end
            ImGui.SameLine()
            local nwp = ImGui.Checkbox('+ pose track##ncn_wrpose', _wrWithPose)
            if type(nwp) == 'boolean' then _wrWithPose = nwp end

            if ImGui.Button('Write##ncn_wrwrite', 0, 0) then
                local pick, v, asv, withPose = _wrPick, _wrinkleForce, _antiStretch, _wrWithPose
                local picked = (pick == 0) and nil or names[pick]
                local function poseOf(n) return (n:gsub('Wrnkl$', '')) end
                _pending[#_pending + 1] = function()
                    local npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
                    if not IsDefined(npc) then print('[NCN][face] crease probe: no NPC targeted'); return end
                    -- LOAD THIS BODY'S RIG FIRST, as the old Force button did. The track names are
                    -- shared across head rigs so a write "works" either way, but the wrinkle segment
                    -- bounds come from the loaded setup -- reading them off somebody else's rig is
                    -- how a probe reports success against the wrong face.
                    if _NCN and _NCN.SetFacialCharacter then
                        local okn, n = pcall(function() return tostring(npc:GetTweakDBFullDisplayName(true)) end)
                        if okn and n and n ~= '' then
                            _NCN.SetFacialCharacter(n, _NCN.GenderOf and _NCN.GenderOf(npc) or 'Female')
                        end
                    end
                    local ok, err = pcall(function()
                        npc:ClearTrackOverrides()
                        for _, n in ipairs(picked and { picked } or names) do
                            npc:SetTrackOverride(CName.new(n), v)
                            if withPose then npc:SetTrackOverride(CName.new(poseOf(n)), v) end
                        end
                        npc:SetTrackOverride(CName.new('antiStretch'), asv)
                    end)
                    if not ok then
                        print('[NCN][face] crease probe FAILED (NCNFacial.reds built?): ' .. tostring(err))
                        return
                    end
                    print(('[NCN][face] crease probe: %s @ %.2f  +  antiStretch %.2f%s')
                          :format(picked or ('ALL ' .. #names), v, asv, withPose and '  + pose' or ''))
                    -- READ IT BACK, one beat later. This is the whole point: it says whether the
                    -- value actually reached the live MetaPose, which no amount of looking at the
                    -- face can tell us.
                    require('lib/Cron').After(0.3, function()
                        local body = _Bodies and _Bodies.LastAimed
                                     and _Bodies.LastAimed()
                        if not IsDefined(body) then return end
                        local first = picked or names[1]
                        readTracks(body, { first, poseOf(first), 'antiStretch' })
                    end)
                end
            end
            ImGui.SameLine()
            if ImGui.Button('Clear##ncn_wrclear', 0, 0) then
                _pending[#_pending + 1] = function()
                    local npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
                    if IsDefined(npc) then
                        local ok, err = pcall(function() npc:ClearTrackOverrides() end)
                        print(ok and '[NCN][face] crease probe cleared'
                                 or ('[NCN][face] crease probe clear FAILED: ' .. tostring(err)))
                    end
                end
            end
            ImGui.SameLine()
            if ImGui.Button('Read tracks##ncn_wrread', 0, 0) then
                local picked = (_wrPick == 0) and nil or names[_wrPick]
                _pending[#_pending + 1] = function()
                    local npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
                    if not IsDefined(npc) then print('[NCN][face] readback: no NPC targeted'); return end
                    readTracks(npc, { picked or names[1], 'antiStretch' })
                end
            end
            ImGui.SameLine()
            ImGui.Text('the ones in question: oculi_squint (crow), brows_lower (frown), snear')

            -- The grouped write: pose tracks + their creases together. Clears the overrides first,
            -- so push a bank pose BEFORE this if you want its bones under it, never after.
            ImGui.Text('Crease groups  (pose + crease, values from her anger / happy clips)')
            ImGui.SetNextItemWidth(S(130))
            local ngs = ImGui.SliderFloat('scale##ncn_wrgscale', _wrGroupScale, 0.0, 1.0, '%.2f')
            if type(ngs) == 'number' then _wrGroupScale = ngs end
            ImGui.SameLine()
            ImGui.SetNextItemWidth(S(90))
            local nsd = ImGui.Combo('##ncn_wrside', _wrSide, { 'both', 'left', 'right' }, 3)
            if type(nsd) == 'number' then _wrSide = nsd end
            for gi, g in ipairs(_wrGroups) do
                ImGui.SameLine()
                if ImGui.Button(g.name .. '##ncn_wrg' .. gi, 0, 0) then
                    local scale, side = _wrGroupScale, _wrSide
                    _pending[#_pending + 1] = function() writeGroup(g, scale, side) end
                end
            end
        end

        -- Boneware facial-rig dump: player (+ last-looked-at NPC) bone/track names -> the log
        -- ([NCN][rig]). Confirms which facial controls are addressable for pose/track overrides.
        ImGui.Separator()
        if ImGui.Button('Dump rig bones', 0, 0) then
            _pending[#_pending + 1] = dumpFacialRig
        end
        ImGui.SameLine()
        ImGui.Text('bone + track names for the player and the targeted NPC -> log [NCN][rig]')
    end
end


function Facial.Init(d)
    _NCN, _Bodies, _setEmotionTarget = d.NCN, require('identity/Bodies'), d.setEmotionTarget
    BUILD = d.buildTag
end

return Facial
