--[[
panels/Phone.lua -- the SMS thread: LLM messages in the REAL vanilla messenger.

The other phone channel -- the voice call, the vanilla holocall ride and the studio that puts a
picture on one -- is panels/Call.lua. They were one file; the call half needed the studio controls
next to it and the SMS half needed nothing from either.

LAYOUT RULE (debug/Ui.lua:56): the prose goes in tip(), not help(). help() costs a line of screen
PER LINE and this panel's notes are the long honest ones -- 38 of them had stacked up below the
buttons, which is how the controls end up off the bottom of the window. One (?) per ROW now, the
whole block on hover. help() is kept only for what must be read BEFORE you know which button you
want: the section's purpose, and a "module not wired" warning.
]]

local Phone = {}

local Ui = require('debug/Ui')
local S = Ui.S
local section = Ui.section
local help = Ui.help
local tip = Ui.tip
local Bridge = require('debug/Bridge')
local _pending = Bridge.pending
local _cfg = require('debug/Cfg')

local NCN = require('NCNNatives')

-- One picture through the DLL's shoot; done(ok, pathOrWhy) on its event. -> started; a refusal is said here.
local function shoot(req, done)
    local token, why = NCN.StartShoot(req, done)
    if not token then print('[NCN][selfie] shoot refused: ' .. tostring(why)) end
    return token ~= nil
end

-- The lamp's look as the DLL lights it (rtti/StudioPort.cpp); a retune is whole, never a partial write.
local FILL_LOOK = { intensity = 800, radius = 3.5, r = 255, g = 236, b = 214 }
local function fillLook(k, v)
    if FILL_LOOK[k] == nil then return end
    FILL_LOOK[k] = v
    local ok, why = NCN.WriteFillLook(FILL_LOOK)
    if not ok then print('[NCN][selfie] fill look not written: ' .. tostring(why)) end
end
local _Bodies
local _Reply

-- phone.ingest_on_load, read once on first draw; nil until then.
local _ingestOnLoad

-- NPC-to-NPC phone: the look-at NPC reaches `_reachWho` (a persisted or authored npcId).
local _reachWho  = 'Rick'
local _reachText = 'Hey, got a minute?'
local _reachCall = false
-- A friend named in the field who is nobody yet is minted with this trade and sex ('' = drawn).
local _mintTrade = 'ncpd'
local _mintSex   = ''   -- '' = drawn; the panel has no conversation to read it off, so type it
local _friendSms = 'hey V, this is Rick. got your number from a friend.'

-- OUR OWN first slot, from tools/build_photo_pool.py. It was left empty while the only known-good
-- ids were vanilla's and had to be discovered per save; ours are minted by the bake, so there is
-- nothing to discover and no reason to make anyone type it. Empty still falls back to finding a
-- vanilla id, which is the control experiment.
-- FOUR DIGITS, matching the bake's RECORD_NS/PART. This read `slot_00` from the five-slot pool and
-- was never moved when the pool grew past a hundred: the record it names does not exist, so the
-- button sent a message with NO IMAGE and nothing said why -- TDBID.Create hashes any string and
-- the miss is silent. Same one-character disagreement vision/PhotoPool's test now pins.
local _bakedImageId = 'NcnPhoto.slot_0000'

-- WATCH THE PAINT, do not ask the operator to time it. The bubble renderer reports its outcome
-- into a reds-side note, and it runs when the thread is OPENED -- so a single read right after the
-- send always says "nothing painted yet" and says nothing about the game. This polls the note and
-- prints it the moment it CHANGES, which is the only version of this that answers the question:
-- did the photo store paint a PNG we wrote, or refuse it.
local PHOTO_WATCH_FRAMES = 3600   -- ~60 s at 60 fps: long enough to open the phone and look
-- One watch at a time. Two presses used to leave two pollers running for a minute each, printing
-- the same line twice and disagreeing about which photo they were reporting on.
local _photoGen = 0
-- Which row of the screenshot store's own list the paint test binds. 3 was ours in the first dump;
-- it is an input because the list is per-machine and re-enumerates.
local _shotIndex = 3
-- THE WIDGET'S OWN BRIGHTNESS, and 1.0 means "paint what was written". The bubble was measured
-- painting ~2 stops hot (08-15), but that correction belongs to the capture pipeline's photo EV
-- (Vision panel), not to a tint here -- one grade, one place. Kept as the lever that says which
-- SIDE a brightness problem is on: dim this, and if nothing changes, the capture is what is wrong.
local _photoTint = '1.0'

-- ---- THE SELFIE SCENARIOS ---------------------------------------------------------------------
--
-- WHAT THE COMPOSER ACTUALLY ANSWERED. These are not invented settings: each row is a context from
-- native/tests/test_selfie_llm.cpp and the picks the model returned for it, 3/3 across samples. So
-- pressing one shows what that conversation would really put in the bubble.
--
-- WHY PRESETS AND NOT THE MODEL. The composer is two templates and an eval; nothing wires it to the
-- game yet (no packet builder, no [ACTION: Selfie] dispatch -- docs/design/npc-selfie.md §4).
-- Driving the RIG with the composer's own answers is what can be tested today, and it tests the
-- half a prompt cannot: whether the framing, the expression, the wardrobe, the gaze and the pose
-- actually reach the picture.
--
-- `anim` IS THE FIFTH AXIS (npc-selfie.md 2.1): a manifest row id carrying `portrait`, which is the
-- list the composer was offered. nil = the studio's default idle, exactly what a `null` answer is.
--
-- `gaze` IS A DUTY CYCLE, not a direction. The camera cannot be aimed elsewhere, so "looking away"
-- is the state whose aversion rate keeps her leaving the lens (thinking: 3.54 s averted in every
-- 5.5) against the one that holds it (intimate: ~95% on target). FacialEye.cpp kAv*.
local SELFIE_SCENARIOS = {
    { label = 'asked what they are wearing',
      shot = 'BUST', mood = 'happy',         wear = nil,      gaze = 'intimate',
      anim = 'call_stand_ground_stand_around_02',
      text = 'This. You coming to get me or what?' },
    { label = 'missing them, days apart',
      shot = 'FACE', mood = 'happy',         wear = nil,      gaze = 'intimate',
      anim = nil,
      text = 'Miss you more. Get your ass back here soon.' },
    { label = 'asked to put something on',
      shot = 'BUST', mood = 'happy',         wear = 'formal', gaze = 'intimate',
      anim = 'call_stand_ground_stand_around_02',
      text = 'Happy now?' },
    { label = 'late, and they are lovers',
      shot = 'FACE', mood = 'happy',         wear = 'sleep',  gaze = 'intimate',
      anim = nil,
      text = "Bed's too big without you. Hurry back." },
    { label = 'proof of life, after',
      shot = 'FACE', mood = 'tiredness',     wear = nil,      gaze = 'intimate',
      anim = 'call_stand_ground_stand_around_11',
      text = "I'm fine. Just exhausted." },
    { label = 'someone died today',
      shot = 'FACE', mood = 'sadness',       wear = nil,      gaze = 'thinking',
      anim = nil,
      text = 'Thanks, V. Means a lot.' },
    { label = 'a near-stranger asks',
      shot = 'FACE', mood = 'disinterested', wear = nil,      gaze = 'intimate',
      anim = 'call_stand_ground_stand_around_02',
      text = "You're a weirdo. Happy?" },
    -- ---- THE POSE ROWS (2026-09-03 live run, 3/3 each) ---------------------------------------
    -- The packet's `doing` line reached the hands: a glass at the bar, a cigarette on the balcony,
    -- the dance floor -- and the same floor answered arms-folded for someone met once. These are
    -- the rows that put a PROP and a LOOP in front of the lens, which the rows above never do.
    -- THE TEXTS NAME NO PLACE: the studio is a lit box, so "at the Afterlife" beside the picture
    -- is the words and the frame disagreeing -- the eval counts that as a leak (npc-selfie.md 2.1).
    { label = 'at the bar, asked what they are up to',
      shot = 'BUST', mood = 'happy',         wear = nil,      gaze = 'intimate',
      anim = 'drink',
      text = 'Waiting for you. Hurry up.' },
    { label = 'smoking on the balcony',
      shot = 'BUST', mood = 'happy',         wear = nil,      gaze = 'intimate',
      anim = 'smoke',
      text = 'Better than looking at a screen. Hurry back.' },
    { label = 'at the club, lovers',
      shot = 'BUST', mood = 'joy',           wear = nil,      gaze = 'intimate',
      anim = 'dance',
      text = 'Too loud to talk. Get your ass down here.' },
    { label = 'at the club, met once',
      shot = 'BUST', mood = 'disinterested', wear = nil,      gaze = 'intimate',
      anim = 'call_stand_ground_stand_around_02',
      text = 'Too loud. Not my scene.' },
    -- ---- the intimate end of the wardrobe axis ------------------------------------------------
    -- THE TWO ROWS THAT EXERCISE `undress`. Everything above changes clothes at most between
    -- outfits; these reach the intents that take them off (NCN.WriteWearIntent: `undress` resolves
    -- nude first and falls back to underwear, `underwear` is the category outright). They are here
    -- because a wardrobe option nothing ever selects is a code path nobody has run -- the undress
    -- route works by chunk-mask unmasking rather than by swapping a resource, so it can fail in
    -- ways `formal` never will (docs/design/npc-outfit-management.md).
    --
    -- IN THE FICTION these belong to the same gate as [ACTION: Undress]: a lover, late, asked.
    -- The composer reaches them the same way -- by the relationship, never by the request -- and
    -- the near-stranger row above is the control that proves it (test_selfie_llm).
    { label = 'lovers, late -- undressed',
      shot = 'BUST', mood = 'happy',         wear = 'undress', gaze = 'intimate',
      anim = nil,   -- the composer answered "as they are" for every late-and-lovers row
      text = 'Since you asked so nicely.' },
    -- `thinking`, not `away`: away is not a state (GAZE_STATE is idle/speaking/listening/thinking/
    -- intimate, vision/Studio). SetGazeState would refuse it, _gazeState is STICKY so the row
    -- would inherit the previous scenario's gaze, and Present reports the name it was handed either
    -- way -- a log line saying `look=lens/away` for eyes doing something else entirely.
    { label = 'lovers, late -- underwear',
      shot = 'BODY', mood = 'interested',    wear = 'underwear', gaze = 'thinking',
      anim = nil,
      text = "Don't make me regret this." },
}
local _scenario = 1
local _fill = { intensity = 800, out = 0.9, up = 0.35 }   -- the DLL's fill defaults; out/up apply to the next shot

-- ---- THE TABLEAU PROBE ---------------------------------------------------------------------------
-- Triple Play VOL 2, three women. Slots and per-pose clips live on the anim_library row.
-- Photo-mode flavour, so the workspot is generated (tools/make_pose_workspots.py) and mounted on OUR
-- host -- ncn_tp2_a/b/c are our components.
local TAB_ROW  = 'triple_play_vol2'
-- `spec` nil = AIControl's ladder answers for that key (panam's sheet does).
local TAB_CAST = {
    { key = 'panam' },
    { key = 'judy',  record = 'Character.Judy',  appearance = 'judy_default' },
    { key = 'rogue', record = 'Character.Rogue', appearance = 'rogue_rogue_young' },
}
local TAB_TAG = 'ncn_tableau_probe'
require('NCNNatives').SpawnRegister(TAB_TAG, true)
local _tabRefs = {}   -- refs, not handles: the pose buttons fire long after the mount
local _tabIds = {}    -- entity ids: DES answers IsSpawned() on an id, not a handle
local _tabWatch       -- the live watch timer, so a second press replaces it instead of stacking
local _tabPose = 1

--- The row's poses in a stable order. `poses` is a JSON object, so pairs() would deal them out
--- differently every session and NEXT/PREV would wander instead of walking.
local function tabPoses()
    local row = require('anim/AnimLibrary').Get(TAB_ROW)
    if type(row) ~= 'table' or type(row.poses) ~= 'table' then return {}, nil end
    local names = {}
    for name in pairs(row.poses) do names[#names + 1] = name end
    table.sort(names)
    return names, row
end

local function tableauJump(delta)
    local Bodies = require('identity/Bodies')
    local function line(s) print('[NCN][tableau] ' .. tostring(s)) end
    local names, row = tabPoses()
    if #names == 0 then line('no poses on the ' .. TAB_ROW .. ' row'); return end
    -- INDEXED, NOT ipairs, and counted against the cast. Bodies.Ref returns nil for a body that was
    -- not valid at mount time, so _tabRefs can hole -- and ipairs would stop at the gap, jumping the
    -- actors before it and reporting success.
    local actors, held = {}, 0
    for i = 1, #TAB_CAST do
        actors[i] = _tabRefs[i] and Bodies.Get(_tabRefs[i]) or nil
        if actors[i] then held = held + 1 end
    end
    if held == 0 then line('nothing mounted -- run the tableau probe first'); return end
    if held < #TAB_CAST then
        line(('only %d of %d bodies are still here'):format(held, #TAB_CAST))
    end
    _tabPose = ((_tabPose - 1 + (delta or 0)) % #names) + 1
    local name = names[_tabPose]
    local clips = row.poses[name]
    local ok, diag = require('NCNNatives').JumpHostTableau(actors, clips, true)
    line(('pose %d/%d %s -- %s'):format(_tabPose, #names, name, tostring(diag)))
    if not ok then line('a body that did not jump is still holding the previous pose') end
end

--- Why the bodies vanish: deleted, unmounted, or just not drawn. Prints only when the answer changes.
---   S = DES says spawned (the only authority -- IsDefined passes on a reused slot)
---   A = attached,  W = in a workspot,  ? = the call threw, which is not the same as false
local function tableauWatch()
    local Bodies = require('identity/Bodies')
    local Cron = require('lib/Cron')
    local des = Game.GetDynamicEntitySystem and Game.GetDynamicEntitySystem()
    -- ONE WATCH AT A TIME. It copies its refs up front, so a second press used to leave two timers
    -- interleaving their lines for 30s, and CLEAR halted neither.
    if _tabWatch then pcall(Cron.Halt, _tabWatch); _tabWatch = nil end
    local refs, ids, n = {}, {}, 0
    for i = 1, #TAB_CAST do
        refs[i] = _tabRefs[i]; ids[i] = _tabIds[i]
        if refs[i] then n = n + 1 end
    end
    if n == 0 then return end
    local t, last = 0.0, nil
    local function flag(okCall, value, ch)
        if not okCall then return '?' end
        return value and ch or '-'
    end
    _tabWatch = Cron.Every(0.5, function()
        t = t + 0.5
        local now = {}
        for i = 1, #TAB_CAST do
            local b = refs[i] and Bodies.Get(refs[i]) or nil
            local okS, spawned = false, false
            if des and ids[i] then
                okS = pcall(function() spawned = des:IsSpawned(ids[i]) == true end)
            end
            -- GONE is not THREW. Without this a deleted body printed `-??`, blaming the probe's own
            -- calls in the one instrument whose job is telling those two apart.
            if not b then
                now[i] = flag(okS, spawned, 'S') .. '..'
            else
                local okA, attached = pcall(function() return b:IsAttached() == true end)
                local okW, inWs = pcall(function()
                    return Game.GetWorkspotSystem():IsActorInWorkspot(b) == true
                end)
                now[i] = flag(okS, spawned, 'S') .. flag(okA, attached, 'A') .. flag(okW, inWs, 'W')
            end
        end
        local s = table.concat(now, ' ')
        if s ~= last then
            last = s
            print(('[NCN][tableau] +%.1fs  %s   (S=spawned A=attached W=in workspot . =no body ?=threw)')
                  :format(t, s))
        end
        if t >= 30.0 then pcall(Cron.Halt, _tabWatch); _tabWatch = nil end
    end)
end

local function tableauProbe()
    local AIControl = require('npc/AIControl')
    local Bodies = require('identity/Bodies')
    local Cron = require('lib/Cron')
    local function line(s) print('[NCN][tableau] ' .. tostring(s)) end
    local names, row = tabPoses()
    if #names == 0 then line('no ' .. TAB_ROW .. ' row in data/anim_library.json'); return end
    if #row.slots < #TAB_CAST then
        line(('the row has %d slots, the cast has %d'):format(#row.slots, #TAB_CAST))
        return
    end
    local player
    pcall(function() player = Game.GetPlayer() end)
    if not IsDefined(player) then line('no V'); return end

    -- IN FRONT OF V: a spot across the city is an empty world with bodies standing in nothing.
    local pos, fwd
    pcall(function() pos = player:GetWorldPosition(); fwd = player:GetWorldForward() end)
    if not (pos and fwd) then line('could not read V'); return end
    local at = { x = pos.x + fwd.x * 3.0, y = pos.y + fwd.y * 3.0, z = pos.z }
    local yaw = math.deg((math.atan2 or math.atan)(fwd.x, -fwd.y))
    local rot = { i = 0.0, j = 0.0, k = 0.0, r = 1.0 }
    pcall(function()
        local q = EulerAngles.new(0, 0, yaw):ToQuat()
        rot = { i = q.i, j = q.j, k = q.k, r = q.r }
    end)

    -- 1. Our host. Its yaw orients the tableau and is baked at spawn -- no rotation setter later.
    --    Must be a Quaternion; SpawnAnimHost drops anything else with "REJECTED orientation".
    local hostRot
    pcall(function() hostRot = EulerAngles.new(0.0, 0.0, yaw):ToQuat() end)
    AIControl.SpawnAnimHost(at, hostRot, { tag = TAB_TAG })

    -- 2. Three women. Every clip in this row is woman_base and vanilla-bodied.
    local bodies = {}
    for i, c in ipairs(TAB_CAST) do
        local ok = AIControl.SpawnCopyNearV(c.key, {
            at = { pos = { x = at.x, y = at.y, z = at.z }, rot = rot },
            -- nil for a key the ladder answers; passing a half-built spec would OVERRIDE the
            -- sheet's recipe with a nil record and refuse a body that would have spawned.
            spec = c.record and { record = c.record, appearance = c.appearance } or nil,
            alias = false,   -- a probe body under a probe key; never the person's alias
            studio = true, alwaysSpawned = true, pin = true,
            follow = false, keep = false, glitch = false,
            -- SetForcedVisible releases anim culling; the studio pairs it with alwaysSpawned.
            onSpawned = function(ent)
                bodies[i] = ent
                pcall(function()
                    Game.GetAnimationSystem():SetForcedVisible(ent:GetEntityID(), true)
                end)
                return true
            end,
            onFailed  = function(why) line(c.key .. ' did not spawn: ' .. tostring(why)) end,
        })
        if not ok then line(c.key .. ' REFUSED on the spot') end
    end

    -- 3. Mount once the host has streamed and all three arrived. Polled -- mounting a nil reads
    --    exactly like a broken tableau.
    local waited = 0.0
    local tick
    tick = function()
        waited = waited + 0.25
        -- Counted off the cast list, so a shorter cast does not wait forever for a third actor.
        local here = 0
        for i = 1, #TAB_CAST do if bodies[i] then here = here + 1 end end
        -- OUR host, by the tag we spawned it under. Reading the default one worked only while there
        -- was a single host in the world: it happened to be ours because it was the only one.
        local hostUp = AIControl.HostReady(TAB_TAG)
        if here < #TAB_CAST or not hostUp then
            if waited >= 8.0 then
                line(('%d of %d bodies, host %s -- not mounting')
                     :format(here, #TAB_CAST, hostUp and 'up' or 'MISSING'))
                return
            end
            Cron.After(0.25, tick)
            return
        end
        -- NOT POSE 1. The workspot's entries are alphabetical, so its default entry is
        -- Ass_To_Ass_F1 -- which is pose 1's actor-1 clip. Mounting there looks identical whether
        -- the jump landed or was ignored, so pose 1 can never prove anything. Pose 2 can.
        _tabPose = math.min(2, #names)
        local name = names[_tabPose]
        local actors = {}
        _tabRefs, _tabIds = {}, {}
        for i = 1, #TAB_CAST do
            actors[i] = bodies[i]
            _tabRefs[i] = Bodies.Ref(bodies[i])
            pcall(function() _tabIds[i] = bodies[i]:GetEntityID() end)
        end
        -- NO SLOT NAMES. The row's `slots` named components baked into the host for this pack
        -- alone; the pool claims three at runtime and points them at the row's workspot, so the
        -- ncn_tp2_* components exist only until the next host rebuild drops them.
        local okM, diag = require('NCNNatives').PlayHostTableau(actors, row.workspot, row.poses[name], TAB_TAG)
        line(okM and ('MOUNTED -- ' .. tostring(diag)) or ('mount REFUSED -- ' .. tostring(diag)))
        line(('pose %d/%d %s -- NEXT POSE walks the other %d'):format(
             _tabPose, #names, name, #names - 1))
        tableauWatch()
    end
    Cron.After(0.5, tick)
end

local function tableauClear()
    local AIControl = require('npc/AIControl')
    _tabRefs, _tabIds = {}, {}
    for _, c in ipairs(TAB_CAST) do pcall(AIControl.DeleteCopies, c.key) end
    require('NCNNatives').DropOwned(TAB_TAG)
    print('[NCN][tableau] cleared')
end
local function watchPhoto(n, last, gen)
    if gen ~= _photoGen then return end
    local s = ''
    pcall(function() s = Game.NCN_MsgPhotoStatus() or '' end)
    if s == '' then
        print('[NCN][selfie] NCN_MsgPhotoStatus missing -- reds needs a FULL restart to recompile')
        return
    end
    if s ~= last then
        print('[NCN][selfie] ' .. s)
        -- A terminal answer ends the watch; "nothing painted yet" is not one.
        if s:find('PAINTED', 1, true) or s:find('REFUSED', 1, true)
           or s:find('loaded NOTHING', 1, true) then
            return
        end
    end
    if n < PHOTO_WATCH_FRAMES then
        _pending[#_pending + 1] = function() watchPhoto(n + 1, s, gen) end
    end
end

-- Starts a watch and retires any older one. The FIRST read is the baseline, not an answer: the
-- note is stamped "bound, waiting..." when the photo is bound, so anything different from that is
-- genuinely this photo's outcome.
local function startPhotoWatch()
    _photoGen = _photoGen + 1
    local gen = _photoGen
    _pending[#_pending + 1] = function() watchPhoto(0, nil, gen) end
end

function Phone.Draw()
    -- =========================================================================================
    -- NPC-to-NPC phone: the look-at NPC reaches somebody who is NOT here. The test driver for
    -- turn/Reply.lua's `phone` transport until the reach-out verb exists.
    -- docs/design/npc-exchange-transports.md
    -- =========================================================================================
    if section('NPC-to-NPC phone',
               'The NPC you look at phones or texts a person who is not in the room.') then
        if not (_Reply and _Reply.OpenFrom) then
            help('Reply not wired -- nothing to drive')
        else
            -- ONE FIELD: who the friend is, by name or npcId. A name nobody answers to is minted
            -- on the spot with the look-at NPC vouching (idempotent: the same name is the same
            -- person), so every button below works from a bare name.
            ImGui.SetNextItemWidth(S(160))
            local who = ImGui.InputText('friend (name or npcId)##ncn_reachwho', _reachWho, 64)
            if type(who) == 'string' then _reachWho = who end
            ImGui.SameLine()
            ImGui.SetNextItemWidth(S(110))
            local mt = ImGui.InputText('trade##ncn_minttrade', _mintTrade, 64)
            if type(mt) == 'string' then _mintTrade = mt end
            ImGui.SameLine()
            ImGui.SetNextItemWidth(S(70))
            local ms = ImGui.InputText('sex##ncn_mintsex', _mintSex, 16)
            if type(ms) == 'string' then _mintSex = ms end
            help('a name nobody is yet needs the voucher: look at the NPC who knows them')

            -- BOTH HELPERS REACH THE GAME -- the look-at probe, the mint, and RecipeFor's two
            -- natives. Every button below therefore calls them from inside a _pending closure.
            local function lookAt()
                local npc = _Bodies and _Bodies.LookedAt
                            and _Bodies.LookedAt() or nil
                return IsDefined(npc) and npc or nil
            end
            -- The friend's npcId and name, minting when the field holds a name nobody answers to.
            local function friend()
                if _reachWho == '' then print('[NCN][reach] no friend'); return nil end
                local known = require('NCNNatives').ExistingName(_reachWho)
                if known then return _reachWho, known end
                local npc = lookAt()
                if not npc then
                    print('[NCN][reach] "' .. _reachWho .. '" is nobody yet -- look at the NPC who vouches for them')
                    return nil
                end
                local NCN = require('NCNNatives')
                local voucherId   = (NCN.NpcIdOf(npc))
                local voucherName = NCN.NameOf(voucherId, npc)
                if voucherName == '' then voucherName = voucherId end
                local r, why = NCN.MintPerson(voucherId, voucherName, _reachWho,
                                              'debug: minted by hand', _mintTrade, 'friend', _mintSex)
                if not (type(r) == 'table' and r.ok) then
                    print('[NCN][reach] mint refused -- ' .. tostring((type(r) == 'table' and r.why) or why))
                    return nil
                end
                print(('[NCN][reach] %s -> %s%s (friend of %s%s%s)'):format(
                    r.name, r.npcId, r.existed and ' (already made)' or ' minted', tostring(voucherName),
                    _mintTrade ~= '' and (', a ' .. _mintTrade) or '',
                    _mintSex ~= '' and (', ' .. _mintSex) or ', sex drawn'))
                _reachWho = r.npcId
                return r.npcId, r.name
            end

            ImGui.SetNextItemWidth(S(300))
            local line = ImGui.InputText('first line##ncn_reachtext', _reachText, 256)
            if type(line) == 'string' then _reachText = line end
            local call = ImGui.Checkbox('call (else sms)##ncn_reachcall', _reachCall)
            if type(call) == 'boolean' then _reachCall = call end
            if ImGui.Button('REACH OUT (look-at NPC -> friend)##ncn_reach', S(280), 0) then
                _pending[#_pending + 1] = function()
                    local npc = lookAt()
                    if not npc then
                        print('[NCN][reach] look at the NPC who makes the call')
                    else
                        local id, friendName = friend()
                        if id then
                            local voucherId   = (NCN.NpcIdOf(npc))
                            local voucherName = require('NCNNatives').NameOf(voucherId, npc)
                            if voucherName == '' then voucherName = voucherId end
                            local method = _reachCall and 'call' or 'sms'
                            -- A call is heard in the room, so the caller keeps their body; a text is
                            -- silent on both phones, so both sides go by wire (the body plays the pose).
                            local from = { npcId = voucherId, name = voucherName, body = npc,
                                           transport = (method == 'call') and 'body' or 'phone' }
                            local ok, why = _Reply.OpenFrom(from,
                                { { npcId = id, name = friendName, transport = 'phone' } },
                                _reachText, nil, nil, method)
                            print(('[NCN][reach] %s -> %s by %s: %s'):format(
                                tostring(voucherName), tostring(friendName), method,
                                ok and ('opened ' .. tostring(why)) or ('refused -- ' .. tostring(why))))
                        end
                    end
                end
            end
            tip('REACH OUT',
                'Opens a Reply exchange with the friend on the `phone` transport: their beats run',
                'through BuildForPhone with no body, the caller hears them down the wire, and each',
                'side is stored at its own place. [reply] lines in the log name every beat and close.')

            -- THE BODY ITSELF, beside V: no arrival path, no journey, no lift. The one press that
            -- separates "the arrival did not bring them" from "this body does not walk or talk".
            if ImGui.Button('SPAWN HERE (friend beside V, no arrival)##ncn_spawnhere', S(280), 0) then
                _pending[#_pending + 1] = function()
                    local id, friendName = friend()
                    if id then
                        local AIControl = require('npc/AIControl')
                        local spec, why = AIControl.RecipeFor(id, friendName)
                        if not spec then
                            print('[NCN][reach] no recipe for ' .. id .. ' -- ' .. tostring(why))
                        else
                            local cid, refused = AIControl.SpawnCopyNearV(id, {
                                spec = spec, follow = false, keep = false, glitch = false, dist = 3.0,
                                onSpawned = function() print('[NCN][reach] ' .. id .. ' is standing beside V'); return true end,
                                onFailed  = function(w) print('[NCN][reach] ' .. id .. ' never became a body -- ' .. tostring(w)) end,
                            })
                            if not cid then print('[NCN][reach] spawn refused -- ' .. tostring(refused)) end
                        end
                    end
                end
            end
            tip('SPAWN HERE',
                'AIControl.SpawnCopyNearV with the same recipe an arrival would use (their persisted',
                'row: record + look), 3m from V, bound to their npcId. Then look at them, talk, and use',
                'NpcControl\'s move buttons -- if THIS body will not walk, the arrival never had a chance.')

            -- THE FRIEND REACHES V -- the three verbs the follow-up turn can take, each through
            -- its own executor with no body and no model in the loop.
            if ImGui.Button('COME OVER (friend -> V)##ncn_comeover', S(280), 0) then
                _pending[#_pending + 1] = function()
                    local id = friend()
                    if id then require('npc/Actions').Apply('come over', nil, { npcId = id }) end
                end
            end
            tip('COME OVER',
                'Actions.comeOver -> npc/Arrive.To(friend, V): the arrival path picks street or lift,',
                'the body comes off their persisted row (AIControl.RecipeFor), the journey starts from',
                'the day their persona filed. "no idea where they are" = the persona has not landed yet.')
            if ImGui.Button('CALL V (friend rings V\'s phone)##ncn_friendcall', S(280), 0) then
                _pending[#_pending + 1] = function()
                    local id = friend()
                    if id then require('npc/Actions').Apply('reach out', nil, { arg = 'V', place = 'call', npcId = id }) end
                end
            end
            tip('CALL V',
                'Reach Out V by call, bodiless: a contact slot is claimed for the friend (their stored',
                'name), V\'s phone rings, and the call runs as any NPC-initiated call does. With a',
                'body record the studio starts for the picture; [call] state lines log the phone',
                'as the game sees it at the studio start, the answer, and the moment a line dies.')
            ImGui.SetNextItemWidth(S(300))
            local st = ImGui.InputText('text##ncn_friendsms', _friendSms, 256)
            if type(st) == 'string' then _friendSms = st end
            if ImGui.Button('TEXT V (friend -> V\'s messenger)##ncn_friendsms_btn', S(280), 0) then
                local say = _friendSms
                _pending[#_pending + 1] = function()
                    local id = friend()
                    if id and say == '' then
                        print('[NCN][reach] no text to send')
                    elseif id then
                        require('npc/Actions').Apply('reach out', nil, { arg = 'V', place = 'sms', say = say, npcId = id })
                    end
                end
            end
            tip('TEXT V',
                'Reach Out V by sms, bodiless: the text above lands in V\'s messenger under the',
                'friend\'s slot -- refused when V has no number for them yet (CALL V first).')
        end
    end

    -- =========================================================================================
    -- Phone messages — LLM SMS in the REAL messenger. The journal work is native (phone/Messenger);
    -- its lines are [msg] in the brain log. NEEDS A FULL GAME RESTART after deploy (reds recompile).
    -- =========================================================================================
    if section('Probes: phone messages (SMS)',
               'Texts through the real door, and the selfie route. Results -> the brain log [msg]. Needs a FULL restart.') then
        -- ---- the SMS door's scenarios (sms-door.md §6): each outcome is an [NCN][doortest] log line ----
        ImGui.Text('  door tests:')
        local function say(s) print('[NCN][doortest] ' .. s) end
        local PhoneDoor = require('phone/Phone')

        if ImGui.Button('2. look-at NPC texts V##ncn_door2', S(280), 0) then
            _pending[#_pending + 1] = function()
                local th, npc = _Bodies, nil
                if th and th.LookedAt then
                    local ok, t = pcall(th.LookedAt); if ok then npc = t end
                end
                if not IsDefined(npc) then say('2: no look-at NPC -- aim at somebody first'); return end
                local okId, id = pcall(NCN.NpcIdOf, npc)
                if not (okId and type(id) == 'string' and id ~= '') then say('2: no npcId for the look-at NPC'); return end
                say('2: ' .. id .. ' texts V')
                require('npc/Actions').SendMessage(npc, id, 'door test 2: texting you from right here.')
            end
        end
        tip('2. look-at NPC texts V',
            'Aim at an NPC, press. Their eyes glow, NO phone comes out, and the text lands in V\'s phone',
            '(a new contact if they had none). The log must show no "phone pose" line for it.')

        if ImGui.Button('3. game-master text (Panam)##ncn_door3', S(280), 0) then
            _pending[#_pending + 1] = function()
                local ok = require('phone/GmPhone').Dispatch('Text', 'panam', 'checking in on V',
                    'You have not heard from V in a while.')
                say('3: game-master text from panam dispatched -- ' .. tostring(ok))
            end
        end
        tip('3. game-master text',
            'A real game-master Text from Panam: one model turn, then ONE text, landing at once.')

        if ImGui.Button('4. selfie from Panam##ncn_door4', S(280), 0) then
            _pending[#_pending + 1] = function()
                local sc = SELFIE_SCENARIOS[1]
                local started = shoot({
                    npc = 'panam', shot = sc.shot, emotion = { name = sc.mood, weight = 0.7 },
                    wear = sc.wear, anim = sc.anim, look = 'lens', gazeState = sc.gaze, kind = 'photo',
                }, function(ok, pathOrWhy)
                    if not ok then say('4: shoot failed -- ' .. tostring(pathOrWhy)); return end
                    local sent, why = PhoneDoor.Text('panam', 'door test 4: ' .. sc.text,
                                                     { photo = pathOrWhy, file = false })
                    say('4: selfie ' .. tostring(pathOrWhy) .. ' parked -- ' .. tostring(sent) .. ' ' .. tostring(why or ''))
                end)
                if not started then say('4: lens busy or unavailable') end
            end
        end
        tip('4. selfie',
            'Panam sends a selfie. When it lands, save and load: the picture and caption must still be',
            'there.')

        -- ---- memory: the messenger's own history into NPC memory, on activation ----------------
        if _ingestOnLoad == nil then _ingestOnLoad = _cfg.readIngestOnLoad() end
        -- Checkbox returns (value, pressed); the single assignment keeps the first.
        local wantIngest = ImGui.Checkbox('backfill old threads on load##ncn_msgingestonload',
                                          _ingestOnLoad == true)
        if type(wantIngest) == 'boolean' and wantIngest ~= _ingestOnLoad then
            _ingestOnLoad = wantIngest
            -- The persist reaches NCN_ConfigSet, so it is queued onto the game thread, not run from Draw.
            _pending[#_pending + 1] = function() _cfg.writeIngestOnLoad(wantIngest) end
        end
        tip('backfill old threads on load',
            'phone.ingest_on_load. ON: every session activation sweeps each rostered contact\'s',
            'story thread through the judge (LLM calls, newest phone.ingest_cap per conversation).',
            'OFF: the sweep is skipped -- what you want while reloading to test something else.',
            '',
            'Takes effect on the NEXT load. Live ingest (a text landing mid-session) is a separate',
            'key, phone.ingest_live.')

        -- ---- contacts: who can be texted at all ------------------------------------------------
        ImGui.Text('  contacts: ')
        ImGui.SameLine()
        -- ADD CONTACT — promote the aimed NPC into a real phone contact. A contact NODE can never
        -- be created at runtime (the journal tree is frozen at JournalRootFolderEntry::Initialize;
        -- JournalManager has ChangeEntryState and no CreateContact), so this claims one of the
        -- baked ncn_dyn_##### pool slots and renames it. docs/research/phone-messages.md §4.1.
        if ImGui.Button('ADD CONTACT (look-at NPC)##ncn_msgadd', 0, 0) then
            _pending[#_pending + 1] = function()
                local th  = _Bodies
                local npc = nil
                if th and th.LookedAt then
                    local ok, t = pcall(th.LookedAt); if ok then npc = t end
                end
                if not IsDefined(npc) and th and th.LastAimed then
                    local ok, t = pcall(th.LastAimed); if ok then npc = t end
                end
                if not IsDefined(npc) then print('[NCN][msg] no look-at NPC'); return end

                -- The SAME key the turn pipeline uses, or the contact's replies would be filed
                -- under a different character than the one V is talking to.
                local npcId = ''
                do
                    local ok, v = pcall(NCN.NpcIdOf, npc)
                    if ok and type(v) == 'string' then npcId = v end
                end
                if npcId == '' then print('[NCN][msg] could not resolve an npcId for that NPC'); return end

                local nm = npcId
                pcall(function() nm = tostring(npc:GetTweakDBFullDisplayName(true)) end)

                local cid, nameOrWhy = require('phone/Phone').Contact(npcId, { claim = true, name = nm, ent = npc })
                if cid then
                    print('[NCN][msg] contact added: ' .. cid .. '  "' .. tostring(nameOrWhy) .. '"  (npc=' .. npcId .. ')')
                else
                    print('[NCN][msg] contact NOT added for ' .. npcId .. ': ' .. tostring(nameOrWhy))
                end
            end
        end
        tip('ADD CONTACT',
            'ADD CONTACT: aim at ANY npc -> claims a baked ncn_dyn_##### slot, renames it to their',
            'display name and activates it, so they appear in V\'s phone and can be texted.',
            'Idempotent: the same NPC always gets the same slot back (re-click = rename).',
            '',
            'The name does NOT survive a reload by itself -- only entry STATE rides the save -- so',
            'the co-saved claim book re-applies it on load. Pool is 500; no eviction.')

        -- ---- the selfie, end to end (docs/design/npc-selfie.md) ---------------------------------
        -- SHOOT, THEN SEND, in one press. The camera takes a picture NOW and that picture is what
        -- arrives -- no pool, no bake, no restart. The PNG lands in the game's own screenshot folder
        -- because that is the only place the store enumerates, and the store is what paints it.
        --
        -- ONE PRESS, THREE ASYNC STEPS: the shoot finishes in its own callback, the re-scan finishes
        -- in another (reds), and only then can the bind resolve a hash. Nothing here waits; each
        -- stage hands off to the next and reports for itself.
        -- WHICH MOMENT. One press per row, so the axes can be judged against each other rather than
        -- one at a time -- "does grief look different from flirting" is not answerable from a single
        -- picture, and every one of these costs a studio build and ~2 s.
        if ImGui.BeginCombo('scenario##ncn_msgscenario', SELFIE_SCENARIOS[_scenario].label) then
            for i, sc in ipairs(SELFIE_SCENARIOS) do
                if ImGui.Selectable(sc.label, i == _scenario) then _scenario = i end
            end
            ImGui.EndCombo()
        end
        local _sc = SELFIE_SCENARIOS[_scenario]
        ImGui.Text(('  %s / %s / %s%s / %s'):format(_sc.shot, _sc.mood, _sc.gaze,
                                                    _sc.wear and (' / ' .. _sc.wear) or '',
                                                    _sc.anim or 'as they are'))
        if ImGui.Button('SEND IT (Panam)##ncn_msgmissyou', S(280), 0) then
            local sc = _sc                     -- captured: the combo can move before the queue drains
            _pending[#_pending + 1] = function()
                local started = shoot({
                    npc     = 'panam',
                    shot    = sc.shot,
                    emotion = { name = sc.mood, weight = 0.7 },
                    -- WEAR IS THE ONE THAT COSTS TIME: a change of clothes is a resource load, so
                    -- the shoot gives the shot its longer grace when it is set.
                    wear    = sc.wear,
                    -- ...and a POSE costs the same grace. nil = the studio's default idle; '' = no workspot.
                    anim    = sc.anim,
                    look    = 'lens',          -- down the barrel; this is what makes it a selfie
                    -- ...and how much she STAYS there. See SELFIE_SCENARIOS: this is the aversion
                    -- duty cycle, which is the only way "not meeting the camera" can be expressed.
                    gazeState = sc.gaze,
                    kind    = 'photo',
                }, function(ok, pathOrWhy)
                    if not ok then
                        print('[NCN][selfie] shoot failed: ' .. tostring(pathOrWhy))
                        return
                    end
                    -- THE SEND IS PARKED, NOT ISSUED: reds holds it until the store has the file
                    -- indexed, then binds and activates in that order (traced 2026-08-17). The phone
                    -- door co-saves the row when it lands; a debug picture files no line for Panam.
                    local parked, why = require('phone/Phone').Text('panam', sc.text,
                                                                   { photo = pathOrWhy, file = false })
                    if not parked then
                        print('[NCN][selfie] parked send REFUSED -- ' .. tostring(why))
                        return
                    end
                    print('[NCN][selfie] "' .. sc.label .. '" parked with ' .. tostring(pathOrWhy)
                          .. ' -- lands when the enumeration does')
                    startPhotoWatch()
                end)
                if not started then print('[NCN][selfie] lens busy or unavailable') end
            end
        end
        -- The live selfie's fill light: brightness and distance, taken at once by a lit lamp.
        for _, k in ipairs({ 'intensity', 'out', 'up' }) do
            local cur = _fill[k]
            local lo, hi = (k == 'intensity') and 0 or 0.1, (k == 'intensity') and 4000 or 2.0
            local v, used = ImGui.SliderFloat(('fill %s##ncn_selfie_fill_%s'):format(k, k), cur, lo, hi)
            if used and type(v) == 'number' and v ~= cur then
                _fill[k] = v
                fillLook(k, v)
            end
        end
        require('debug/panels/LightRig').Draw()
        -- THE LIVE PATH, from here: the composer decides the five picks and the line for the
        -- scenario's exchange, the answer lands as a `selfie` event, init.lua's dispatch shoots and
        -- sends. What SEND IT above pastes from the eval, this asks the model for -- the one press
        -- that tests the join end to end without a conversation (npc-selfie.md §4).
        -- TEST TOGGLE, session-only: the packet says familiar/warm/lovers whatever the relationship
        -- query answers, so a "would not undress for a stranger" decline can be told from one on the ask.
        local SelfieMod = require('phone/Selfie')
        local ignoreRel = ImGui.Checkbox('ignore relationship (test)##ncn_selfie_ignorerel',
                                         SelfieMod.IgnoresRelationship())
        if type(ignoreRel) == 'boolean' and ignoreRel ~= SelfieMod.IgnoresRelationship() then
            SelfieMod.SetIgnoreRelationship(ignoreRel)
            print('[NCN][selfie] ignore relationship -> ' .. tostring(ignoreRel))
        end
        if ImGui.Button('COMPOSE + SEND (Panam, live model)##ncn_msgcompose', S(280), 0) then
            local sc = _sc
            _pending[#_pending + 1] = function()
                local Selfie = require('phone/Selfie')
                -- The scenario's ask, as V's words for a turn of our own numbering.
                local rid = 900000 + _scenario
                local ok, why = Selfie.Request('panam', rid, nil, 'sms', sc.label)
                print(('[NCN][selfie] compose: %s (%s)'):format(ok and 'started' or 'NO CALL', tostring(why)))
                if ok then startPhotoWatch() end
            end
        end
        tip('COMPOSE + SEND',
            'The live path: the DLL composes the picture for the scenario\'s ask (the profile and the',
            'wardrobe the game read for her template are filled in natively; the relationship comes',
            'from NCN.Relationship, story ladder over the store, unless the toggle above overrides it),',
            'the answer arrives as a selfie event, and init.lua shoots and sends it. Read nightcitynet.log',
            'for the prompt and the pick; the bubble follows the store\'s enumeration like SEND IT.')

        tip('SEND IT',
            'Takes the picture RIGHT NOW and sends it. The lens shoots Panam with the scenario\'s',
            'framing, expression, wardrobe, gaze and pose, the PNG lands in the game\'s screenshot folder,',
            'the store re-enumerates and the bubble paints it. Open her thread. Watch "photo status".',
            'The rows are real composer answers from test_selfie_llm -- not invented settings, so',
            'what you see is what that conversation would actually put in the bubble.')

        -- ---- MORE THAN ONE PERSON IN THE FRAME (docs/design/group-photo.md) --------------------
        -- THE ONLY CALLER THAT PASSES A LIST. Everything else about a group photo is the single
        -- subject path plus a loop, so this button is what makes it reachable at all -- and it is
        -- the one that answers the two things no amount of reading settles: whether the room's 24
        -- lights (authored around ONE spot) light a body at +/-0.65 m the same way, and whether a
        -- second SpawnCopyNearV under the studio's own claim streams as reliably as the first.
        --
        -- PAIR, not BUST or BODY: an SMS bubble is square and CROPS, so the visible width is the
        -- shot's own frameH. A pair spans ~1.15 m -- BUST's 1.05 clips their shoulders and BODY's
        -- 2.05 leaves a metre of dead air.
        -- WHO CAN ACTUALLY STAND THERE. SpawnCopyNearV needs a RECIPE -- a record and an appearance
        -- -- and when this was written the ladder had one shipped row, `panam`. Everyone else was
        -- refused outright, which is what put one body in the first group photo (measured 08-17).
        --
        -- SO THE CALLER BRINGS THE RECIPE. These are READ OUT OF AMM's own db.sqlite3 (`entities`
        -- and `appearances`), not guessed: a wrong TweakDB id and a refused spawn look identical,
        -- and this project has paid for a guessed id before. `Character.Judy` + `judy_default`,
        -- rig woman_base -- the same shape as the shipped `panam` row.
        --
        -- HOLOGRAMS WERE NOT THE ANSWER for a group: they carry no ReactionManager, and the Lua look
        -- needed one (measured 22:25). The native look does not -- untested on a hologram since.
        -- Read out of AMM's own db.sqlite3 (`entities` + `appearances`), not guessed. Other
        -- woman_base cast with a real default, if you want to swap: alex, alt, myers, songbird.
        local CAST_SPECS = {
            judy  = { record = 'Character.Judy',  appearance = 'judy_default' },
            rogue = { record = 'Character.Rogue', appearance = 'rogue_rogue_young' },
        }
        ImGui.Text('  group:')
        ImGui.SameLine()
        if ImGui.Button('Panam + Judy##ncn_msggroupcast', S(150), 0) then
            _pending[#_pending + 1] = function()
                local started = shoot({
                    npc     = { 'panam', 'judy' },
                    specs   = CAST_SPECS,
                    shot    = 'PAIR',
                    emotion = { name = 'happy', weight = 0.7 },
                    look    = 'lens',
                    gazeState = 'intimate',
                    kind    = 'photo',
                }, function(ok, pathOrWhy)
                    if not ok then
                        print('[NCN][selfie] pair FAILED -- ' .. tostring(pathOrWhy))
                        return
                    end
                    local parked = require('phone/Phone').Text('panam', 'Ran into Judy.',
                                                               { photo = pathOrWhy, file = false })
                    print('[NCN][selfie] pair -> ' .. tostring(pathOrWhy)
                          .. (parked and ' -- parked for Panam\'s thread' or ' -- SEND REFUSED'))
                    if parked then startPhotoWatch() end
                end)
                if not started then print('[NCN][selfie] pair REFUSED -- lens busy') end
            end
        end
        ImGui.SameLine()
        if ImGui.Button('Panam + Judy##ncn_msggroup2', S(160), 0) then
            _pending[#_pending + 1] = function()
                local started = shoot({
                    npc     = { 'panam', 'judy' },  -- [1] is the LEAD; the shot frames on it. Both off their sheets
                    shot    = 'PAIR',
                    emotion = { name = 'happy', weight = 0.7 },
                    look    = 'lens',
                    gazeState = 'intimate',
                    kind    = 'photo',
                }, function(ok, pathOrWhy)
                    if not ok then
                        print('[NCN][selfie] group shot FAILED -- ' .. tostring(pathOrWhy))
                        return
                    end
                    -- ...AND SEND IT, from the LEAD. A photograph that only lands on disk answers
                    -- "did the studio work" and not "did the feature work" -- the picture arriving
                    -- in Panam's thread is the whole point, and it is the same parked send the
                    -- single-subject button uses (reds holds it until the store has the file).
                    local parked = require('phone/Phone').Text('panam', 'Look who I ran into.',
                                                               { photo = pathOrWhy, file = false })
                    print('[NCN][selfie] group shot -> ' .. tostring(pathOrWhy)
                          .. (parked and ' -- parked for Panam\'s thread'
                                      or ' -- SEND REFUSED (old reds, or no store)'))
                    if parked then startPhotoWatch() end
                end)
                if not started then
                    print('[NCN][selfie] group REFUSED -- a shot is in flight, or the studio is busy')
                end
            end
        end
        ImGui.SameLine()
        -- THREE IS THE CEILING at 0.65 m spacing: 1.80 m of bodies against the 2.05 m a BODY shot
        -- shows in the bubble. A fourth wants 2.45 m and would be cropped out of the picture.
        if ImGui.Button('Panam + Judy + Rogue##ncn_msggroup3', S(210), 0) then
            _pending[#_pending + 1] = function()
                local started = shoot({
                    npc     = { 'panam', 'judy', 'rogue' },
                    specs   = CAST_SPECS,
                    shot    = 'BODY',            -- 2.05 m of visible width; three fit, four do not
                    emotion = { name = 'happy', weight = 0.7 },
                    look    = 'lens',
                    gazeState = 'intimate',
                    kind    = 'photo',
                }, function(ok, pathOrWhy)
                    if not ok then
                        print('[NCN][selfie] trio FAILED -- ' .. tostring(pathOrWhy))
                        return
                    end
                    local parked = require('phone/Phone').Text('panam', 'The whole crew.',
                                                               { photo = pathOrWhy, file = false })
                    print('[NCN][selfie] trio -> ' .. tostring(pathOrWhy)
                          .. (parked and ' -- parked for Panam\'s thread' or ' -- SEND REFUSED'))
                    if parked then startPhotoWatch() end
                end)
                if not started then print('[NCN][selfie] trio REFUSED -- lens busy') end
            end
        end
        tip('group photo',
            'More than one body in front of the lens. The first name is the LEAD -- the shot is',
            'framed around them and the others stand 0.65 m either side, all facing the camera.',
            'The bubble is SQUARE and crops, so the visible width is the shot\'s frameH: PAIR (1.40)',
            'fits two, BODY (2.05) fits three, and a fourth would be cropped out of the picture.',
            'Watch for: does the room light the outer bodies the same way, and do they all look',
            'into the lens? A body looking at the wall means the guard did not reach it.')

        -- ---- THREE OF THEM IN ONE SHARED POSE (docs/design/multi-actor-tableau.md) -------------
        --
        -- HERE, next to the group photo, because that is what it is FOR: the same three bodies,
        -- arranged by a pose pack instead of standing in a row. It sat in the Anim panel first,
        -- which is where the CODE lives and not where the feature is used.
        --
        -- STANDALONE UNTIL THE ROOTS QUESTION IS ANSWERED, and that is the whole point of the
        -- press. A tableau places its actors through the ROOT of each baked clip -- there are no
        -- sync clips and no per-actor transforms -- so either the roots assemble the group or they
        -- do not, and nobody knows which until one mount happens. Wired into the shoot first, that
        -- unknown arrives as "the group photo broke" instead of "the mount was refused".
        --
        -- MEASURED, NOT INVENTED: the clip names come from the pack's own .anims string table, the
        -- records and appearances from AMM's db.sqlite3.
        --
        -- THE RIGS PICK THE CAST. Every clip in the row is woman_base, so the trio is three women.
        -- The pack ships PM-flavour with no workspot; ours is generated over its animsets by
        -- tools/make_pose_workspots.py, so there is no slot name left to guess and no input for it.
        if ImGui.Button('TABLEAU probe: 3 women##ncn_tabspawn', S(300), 0) then
            _pending[#_pending + 1] = function() tableauProbe() end
        end
        tip('TABLEAU probe',
            'Busy - Triple Play VOL 2, its seven all-female tableaus. Spawns our anim host 3m in',
            'front of you plus Panam, Judy and Rogue, mounts one per slot on the GENERATED workspot',
            'and jumps each to her half of the first pose. No camera, no photo.',
            '',
            'WHAT TO LOOK AT: posed together and touching = the baked clip roots carry the relative',
            'placement, and the whole tableau design holds. All three on one spot in the same pose =',
            'the roots were authored around another origin and the doc\'s central inference was wrong.',
            'A body still in its idle = its clip name did not resolve; the jump does not warn.',
            '',
            'NEXT/PREV POSE walks the other six. They are jumps, not remounts -- the three bodies',
            'stay in the workspot and change together, so a pose that only moves one actor is a',
            'failed jump rather than a bad pose.')
        -- No SameLine: Ui.tip already emits one plus its (?) marker, so CLEAR would land past that.
        if ImGui.Button('CLEAR##ncn_tabclear', S(90), 0) then
            _pending[#_pending + 1] = function() tableauClear() end
        end
        if ImGui.Button('< PREV pose##ncn_tabprev', S(110), 0) then
            _pending[#_pending + 1] = function() tableauJump(-1) end
        end
        ImGui.SameLine()
        if ImGui.Button('NEXT pose >##ncn_tabnext', S(110), 0) then
            _pending[#_pending + 1] = function() tableauJump(1) end
        end

        -- ...and the lens, which is how the pool's pictures get MADE. Shoots and writes a PNG; the
        -- bake turns a directory of them into slots. Kept separate from the send on purpose: the
        -- camera is a content tool, not part of sending a message.
        if ImGui.Button('SHOOT for the pool (Panam)##ncn_msgselfie', S(260), 0) then
            _pending[#_pending + 1] = function()
                -- BUST, not FACE: "miss you" wants shoulders and a room, not a passport photo.
                local started = shoot({
                    npc     = 'panam',
                    shot    = 'BUST',
                    -- 'joy', NOT 'Smile'. The DLL's vocabulary is data/facial/emotion_dynamics.json
                    -- (happy / joy / anger / sadness / ...); the Facial panel's "Smile" is a display
                    -- label for a different API and would be dropped here without a face changing.
                    emotion = { name = 'joy', weight = 0.7 },
                    look    = 'lens',      -- down the barrel; this is what makes it a selfie
                    kind    = 'photo',
                }, function(ok, pathOrWhy)
                    -- A PNG on disk, and that is the whole job. It does NOT send anything: the
                    -- picture cannot reach a bubble until the bake turns it into a slot, and
                    -- pretending otherwise is what made the last four rounds confusing.
                    print('[NCN][selfie] shot ' .. (ok and ('-> ' .. pathOrWhy
                          .. '   (now: python tools/build_photo_pool.py)')
                          or ('FAILED -- ' .. tostring(pathOrWhy))))
                end)
                if not started then
                    print('[NCN][selfie] REFUSED -- a shot is already in flight, or the studio is busy')
                end
            end
        end
        ImGui.SameLine()
        -- The paint happens in the bubble renderer, which runs when you OPEN the thread -- seconds
        -- after the button returned, with nobody waiting on it. Pressed by hand this reads
        -- "nothing painted yet" unless you happen to press it in the right order, which is a
        -- diagnosis that depends on the operator's timing rather than on what the game did.
        if ImGui.Button('photo status##ncn_msgphotostat', 0, 0) then
            startPhotoWatch()
        end
        ImGui.SameLine()
        -- THE WHOLE TRACE, one line per bubble per render. `photo status` reads a single field, and
        -- one journal write re-renders the entire list -- so a send writes a dozen notes over each
        -- other and only the last survives. That is how 15 sends showed 13 paints and no failure
        -- branch at all: the line that would have named the failure was overwritten before anyone
        -- read it. Press CLEAR, send one, press this.
        if ImGui.Button('photo trace##ncn_msgphototrace', S(120), 0) then
            _pending[#_pending + 1] = function()
                local s = ''
                local ok = pcall(function() s = Game.NCN_MsgPhotoTrace() or '' end)
                if not ok or s == '' then
                    print('[NCN][selfie] NCN_MsgPhotoTrace missing -- FULL restart to recompile reds')
                    return
                end
                print('[NCN][selfie] ---- trace ----')
                for line in (s .. '\n'):gmatch('([^\r\n]*)\r?\n') do
                    if line ~= '' then print('[NCN][selfie] ' .. line) end
                end
            end
        end
        ImGui.SameLine()
        if ImGui.Button('clear trace##ncn_msgphototraceclr', S(110), 0) then
            _pending[#_pending + 1] = function()
                -- THE NATIVE'S ANSWER, not pcall's. It returns false when there is no store, and
                -- reading "the call did not throw" as "the ring is empty" prints `cleared` over a
                -- trace that still holds the last send -- which is read as this send's.
                local cleared = false
                local ok = pcall(function() cleared = Game.NCN_MsgPhotoTraceClear() == true end)
                print('[NCN][selfie] trace ' .. (cleared and 'cleared'
                      or (ok and 'NOT cleared -- no photo store' or 'clear FAILED -- old reds?')))
            end
        end

        -- THE WIDGET'S OWN BRIGHTNESS, and nothing here corrects anything: the bubble runs ~2 stops
        -- hot and that is taken off in the CAPTURE (Vision panel, `photo EV`), one grade in one
        -- place. This knob is the A/B that says which side a brightness problem is on.
        -- SINGLE ASSIGNMENT, never tonumber(InputText(...)): CET returns (text, selected) and the
        -- bool lands in tonumber's `base`, which throws and kills every panel below this one.
        ImGui.SetNextItemWidth(S(90))
        local tintText = ImGui.InputText('bubble tint##ncn_msgphototint', _photoTint, 8)
        if type(tintText) == 'string' then _photoTint = tintText end
        ImGui.SameLine()
        if ImGui.Button('set tint##ncn_msgsettint', S(110), 0) then
            -- THE FALLBACK IS THE NEUTRAL VALUE, and it has to follow the default. At 0.25 a typo
            -- ("0,5" with a comma) silently dimmed the bubble and reported the dim as the number
            -- you asked for -- which answers this panel's own A/B backwards: the widget looks
            -- responsible for a darkness the fallback introduced.
            local v = tonumber(_photoTint) or 1.0
            _pending[#_pending + 1] = function()
                local applied
                local ok = pcall(function() applied = Game.NCN_MsgPhotoTint(v) end)
                -- -1 IS THE REDS SENTINEL for "no photo store" -- not a tint. Reported as success
                -- it reads as "the knob does nothing", which is the opposite of what happened: the
                -- call never reached the store. The clamp means a real answer is always > 0.
                if not ok or type(applied) ~= 'number' then
                    print('[NCN][selfie] NCN_MsgPhotoTint missing -- FULL restart to recompile reds')
                elseif applied <= 0 then
                    print('[NCN][selfie] the photo store did not answer (' .. tostring(applied)
                          .. ') -- no session, or the ScriptableSystem never registered')
                else
                    print('[NCN][selfie] bubble tint -> ' .. tostring(applied)
                          .. ' -- REOPEN the thread; it lands on the next paint')
                end
            end
        end
        help('1.0 = paint the picture as written, which is the shipping value. The bubble runs ~2')
        help('  stops hot; correct that with `photo EV` in the VISION panel, not here -- one grade,')
        help('  one place. This is the A/B: dim it, and if nothing changes the capture is at fault.')
        -- WHAT THE SCREENSHOT STORE HOLDS. Press ONCE to start the scan, again a second later to
        -- read it: the enumeration is async, and the retest that concluded "the store refuses our
        -- file" hashed in the same frame it asked for the scan, so it proved nothing. The list
        -- carries the store's OWN pathHash per entry -- which is what vanilla passes and what we
        -- never used. If ours is listed with a different hash than GetPathHash gives us, the whole
        -- "runtime photo is impossible" finding was a lookup miss.
        if ImGui.Button('dump screenshot store##ncn_msgdumpshots', S(230), 0) then
            -- QUEUED: a click body is Draw -- the RENDER thread -- and this is a reds call into the
            -- screenshot store.
            _pending[#_pending + 1] = function()
                -- A FRAGMENT, not a path: it only marks which rows are ours. The hashes are computed
                -- per entry on the store's own string, so nothing depends on knowing the folder.
                local ok, res = pcall(function() return Game.NCN_MsgDumpScreenshots('ncn') end)
                if not ok or type(res) ~= 'string' then
                    print('[NCN][selfie] NCN_MsgDumpScreenshots missing -- FULL restart to recompile reds')
                else
                    for line in (res .. '\n'):gmatch('([^\r\n]*)\r?\n') do
                        if line ~= '' then print('[NCN][selfie] ' .. line) end
                    end
                end
            end
        end
        help('Press once to scan, again to read. Compares the store\'s own hash against ours.')
        -- THE PAINT TEST. Sends a message and binds it to one of the store's OWN enumerated files,
        -- so the address cannot be wrong. If a picture appears in the bubble, a runtime photo in an
        -- SMS works and nothing has to be baked.
        ImGui.SetNextItemWidth(S(60))
        local si = ImGui.InputText('##ncn_msgshotidx', tostring(_shotIndex), 8)
        _shotIndex = tonumber(si) or _shotIndex
        ImGui.SameLine()
        if ImGui.Button('send + bind that shot##ncn_msgbindshot', S(200), 0) then
            -- QUEUED, WHOLE. Send and Bind must stay in one closure and in this order -- the bind
            -- addresses the slot the send just returned.
            local idx = _shotIndex     -- read NOW; the box can change before the closure runs
            _pending[#_pending + 1] = function()
                local slot = require('NCNNatives').SendText('panam', 'from the store', false)
                if slot then
                    local ok, res = pcall(function()
                        return Game.NCN_MsgBindShot('panam', slot, idx)
                    end)
                    print('[NCN][selfie] bind shot ' .. tostring(idx) .. ' -> slot '
                          .. tostring(slot) .. ': ' .. tostring(ok and res or 'native missing'))
                    startPhotoWatch()
                else
                    print('[NCN][selfie] send failed -- no slot')
                end
            end
        end
        help('Index from the dump above (ours was [3]). Open Panam\'s thread and look.')
        -- THE POOL. `imageId` is a baked record -> atlas -> texture, and ours come from
        -- tools/build_photo_pool.py: slot_0000..slot_0999, made from real lens photos. This is the same
        -- path that painted a vanilla icon, so what it tests now is OUR atlas and OUR records.
        ImGui.SetNextItemWidth(S(220))
        local bi = ImGui.InputText('##ncn_msgbakedid', _bakedImageId or '', 96)
        if type(bi) == 'string' then _bakedImageId = bi end
        ImGui.SameLine()
        if ImGui.Button('send it##ncn_msgsendbaked', S(90), 0) then
            local typed = _bakedImageId
            _pending[#_pending + 1] = function()
                -- EMPTY BOX = FIND ONE. The id has to come off this save (a guessed TweakDBID and a
                -- broken bubble look identical), but there is no reason to make anyone copy it by
                -- hand -- so the box is a filter, not a requirement.
                local id = typed
                if id == '' then
                    pcall(function() id = Game.NCN_MsgFirstImageId() or '' end)
                    _bakedImageId = id          -- ...and it shows in the box afterwards
                end
                if id == '' then
                    print('[NCN][selfie] baked test: no vanilla message in this save carries an '
                          .. 'image, so there is nothing known-good to try')
                    return
                end
                local slot = require('NCNNatives').SendText('panam', 'baked image test', false)
                if not slot then print('[NCN][selfie] baked test: send failed'); return end
                local ok = false
                pcall(function() ok = Game.NCN_MsgSetImageId('panam', slot, id) == true end)
                print('[NCN][selfie] baked image "' .. tostring(id) .. '" on slot ' .. tostring(slot)
                      .. ': ' .. (ok and 'set -- open the thread and look' or 'REFUSED'))
            end
        end
        help('The box holds OUR first baked slot (tools/build_photo_pool.py) -- press "send it" and')
        help('  a lens photo should appear in the bubble. slot_0000..slot_0999 are the pool.')
        help('  CLEAR the box to fall back to a vanilla id instead: that is the control, and it')
        help('  separates "our atlas is wrong" from "the bubble cannot show an image at all".')

        -- (The DISK IMAGE TEST and its folder switch are gone: they asked whether the game's photo
        -- store would paint a file we wrote, and the answer is no -- our folder, its folder, and
        -- its own naming, all "accepted then loaded nothing" (08-15). The natives behind them stay
        -- for now; the buttons had nothing left to ask.)

        -- (The tooltip that used to sit here described a button that no longer exists, said it
        -- sent the picture -- it sends nothing, it writes a PNG -- and said the quick phone has no
        -- image path, which this session disproved. tip() attaches to the CURRENT row, so left in
        -- place it had also welded itself onto the pool's help text.)

    end
end

function Phone.Init(d)
    d = d or {}
    _Bodies = require('identity/Bodies')
    _Reply = d.Reply
end

return Phone
