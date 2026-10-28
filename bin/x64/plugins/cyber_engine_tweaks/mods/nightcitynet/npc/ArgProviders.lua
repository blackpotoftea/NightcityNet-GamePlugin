--[[
ArgProviders.lua -- THE OPTION LISTS. What each verb may be handed, and what to call it.

npc/ActionArgs.lua owns the MECHANISM (0/1/many, the call, the re-validation); this file owns the
VOCABULARY. The split is the point: a new kind of thing to pick -- a contact, a look, an item to
hand over -- is one Register() here and no change at all in there.

A PROVIDER ANSWERS THREE WAYS, and the difference matters:
    a list  these are the options
    {}      I looked and there is nothing -> the action DECLINES
    nil     I could not look (module missing, manifest not loaded) -> the verb runs as it always did

WHY THE LIST IS AUTHORED AND NOT PROBED. Same rule AnimLibrary's OUTFIT_INTENT states: the prop
catalogue (data/prop_catalog.json) is where the ids come from, and every id below was VERIFIED in an
NPC's hand by cet/probe/PropProbe.lua -- `works: true`, rendering in WeaponRight. A runtime scan of
Items.* would hand the model thousands of ids it would have to guess the meaning of, which is the
failure the whole design exists to avoid. Authors pick; the model ranks what authors picked.

THE LABEL IS WHAT THE MODEL READS. `Items.crowd_organic_meal_j_takeout` is a filename; "a takeout box
of real organic food" is a thing a person in Night City has an opinion about. The `hint` carries what
the label cannot -- who eats this -- so a nomad and a corpo can pick differently for reasons that are
theirs and not ours. No rule table reaches the model: we supply perception and vocabulary, and the
"who eats synth-meat out of a can" judgement lives in its world knowledge.
]]

local ArgProviders = {}

local NCN = require('NCNNatives')   -- AdultContent, the intimate and undress options' switch
local Eid = require('identity/Eid')

-- Injected by ArgProviders.Init.
local AnimLibrary, OwnsBody
local EyeTell  -- Reach Out: the eye glow while they reach out (Actions.PhoneTell); absent = no tell
local CallUp   -- Reach Out: is a call up on V's phone (Call.Busy); absent = not said on V's row
local Trades   -- named person: the trades as rows (NCN.TradeCandidates); absent = the trade is drawn

-- WHAT A HAND CAN HOLD, per verb. Every id verified in data/prop_catalog.json (works=true).
-- The manifest's own default is IN the list -- it is a legitimate answer, and leaving it out would
-- make "the authored one" the only thing that can never be chosen.
--
-- SHORT ON PURPOSE. Six options is a choice; twenty is a lottery with a token bill, and the picks
-- blur together. Add one when it is genuinely a different decision, not because the catalogue has it.
local HAND_PROPS = {
    eat = {
        { id = 'Items.crowd_int_food_001__mixed_fast_food_i_hotdog_half',
          label = 'a half-eaten hot dog',            hint = 'street cart food, a few eddies' },
        { id = 'Items.crowd_int_food_001__asian_street_food_f_a',
          label = 'a bowl of noodles from a stall',  hint = 'Japantown street food' },
        { id = 'Items.crowd_pizza_slice',
          label = 'a slice of pizza',                hint = 'cheap, eaten standing up' },
        { id = 'Items.crowd_burger_half_large',
          label = 'a big burger, half gone',         hint = 'fast food' },
        { id = 'Items.crowd_fries_cone',
          label = 'a paper cone of fries',           hint = 'cheap, shareable' },
        { id = 'Items.crowd_synthetic_meat_can_a_open',
          label = 'an opened can of synth-meat',     hint = 'what you eat when eddies are short' },
        { id = 'Items.crowd_organic_meal_j_takeout',
          label = 'a takeout box of real organic food',
          hint = 'expensive -- real ingredients are a luxury in Night City' },
    },
    drink = {
        { id = 'Items.crowd_bottle_i_beer_small',
          label = 'a small bottle of beer',          hint = 'a bar, a stoop, anywhere' },
        { id = 'Items.crowd_glass_f_whiskey',
          label = 'a glass of whiskey',              hint = 'poured for you -- a bar or someone\'s place' },
        { id = 'Items.crowd_vodka_glass',
          label = 'a shot glass of vodka',           hint = 'drinking to get somewhere, fast' },
        { id = 'Items.crowd_takeout_cup_a_small',
          label = 'a takeout cup of coffee',         hint = 'working, or trying to sober up' },
        { id = 'Items.crowd_tableware_entropy_a_mug_a',
          label = 'a chipped mug',                   hint = 'somebody\'s kitchen, not a bar' },
    },
    smoke = {
        { id = 'Items.crowd_cigarette_i_stick',
          label = 'a cigarette',                     hint = 'the ordinary one' },
        { id = 'Items.crowd_cigar',
          label = 'a cigar',                         hint = 'money, or somebody performing having it' },
    },
}

-- Is this verb something we can actually perform right now? nil (not {}) when the answer is "could
-- not ask": the manifest is not loaded, or the row was trimmed out of this build. That is
-- passthrough, not a refusal -- absent is not false.
local function handProps(verb)
    return function(npc)
        local list = HAND_PROPS[verb]
        if not list then return nil, 'no option list for ' .. verb end
        if not (AnimLibrary and AnimLibrary.Get) then
            return nil, 'AnimLibrary is not wired'
        end
        if not AnimLibrary.Get(verb) then
            return nil, ('the manifest has no "%s" row'):format(verb)
        end
        -- DO NOT BUY A CALL THE DISPATCH IS ABOUT TO REFUSE. Actions.Apply withholds every anim from
        -- a body that is not promoted and not in the party -- a crowd NPC is in a vanilla workspot we
        -- have no claim to -- so picking their lunch could never have led anywhere. Asked with the
        -- SAME function that refuses (Actions.OwnsBody), never a copy of its rule.
        --
        -- nil, not {}: the action still happens exactly as it always did, and the gate says no in the
        -- one place that owns saying no.
        if OwnsBody and not OwnsBody(npc) then
            return nil, 'not a body we own -- the anim gate will refuse it anyway'
        end
        -- COPIED, not handed out. The caller puts this list in a packet that crosses to native and
        -- the re-validation reads it again seconds later; a caller that edited a row in place would
        -- be editing the vocabulary for every NPC from then on.
        local out = {}
        for i, row in ipairs(list) do
            out[i] = { id = row.id, label = row.label, hint = row.hint }
        end
        return out
    end
end

-- ==========================================================================
-- WHO -- a contact, somebody to reach, walk up to, make a move on, attack; the gun; a fine's amount.
--
-- THE LISTS ARE THE DLL'S (action/OfferedVerbs, docs/design/offered-verbs-native.md): the same code
-- decides what the turn OFFERS and what Begin may PICK, so the two cannot drift. Lua hands in the
-- speaker, the body, the tag's tail and the one fact only Lua holds -- whether a call is up on V's
-- phone -- and gets the provider shape back: a list, {} (nothing to pick), or nil (could not look).
-- ==========================================================================
local function native(verb)
    return function(npc, hint, selfId)
        local eid = IsDefined(npc) and Eid.Of(npc) or ''
        return NCN.ReadCandidates(verb, selfId, eid, hint, { callUp = (CallUp and CallUp() == true) or false })
    end
end

-- The trades, with the "not said" row FIRST: the model declines 0/20 when the decline is a null,
-- so it is offered as a thing to pick (calls-a-friend §4aa).
local function tradeRows()
    if not Trades then return nil, 'the trades are not wired' end
    local rows, why = Trades()
    if rows == nil then return nil, why or 'the trades could not be read' end
    local out = { { id = 'drawn', label = 'not said -- the line names no trade',
                    hint = 'a colleague gets the speaker\'s trade; anyone else\'s is drawn' } }
    for _, r in ipairs(rows) do
        if type(r) == 'table' and type(r.id) == 'string' and r.id ~= '' then
            out[#out + 1] = { id = r.id, label = tostring(r.label or r.id), hint = tostring(r.hint or '') }
        end
    end
    return out
end

--- WHICH ACT, for a pair already bound in a scene. Conversation-started intimacy overrides this
--- provider with its pre-bound pair so the resolver runs before the first mount.
local function intimatePoses(npc)
    if not NCN.AdultContent() then return {}, 'adult_content is off' end
    if not (AnimLibrary and AnimLibrary.IntimatePoses) then return nil, 'AnimLibrary is not wired' end
    local partner = AnimLibrary.SyncedPartner and AnimLibrary.SyncedPartner(npc)
    if not IsDefined(partner) then return nil, 'they are not in a scene yet' end
    local cur = AnimLibrary.CurrentActionInfo and AnimLibrary.CurrentActionInfo(npc)
    -- The mounted pose is NOT on the menu: offering it is how a pick lands on the pose already
    -- playing and reads as nothing having happened.
    return AnimLibrary.IntimatePoses(npc, partner, { skip = cur and cur.id or nil })
end

--- The pose pick mounts straight onto the live pair -- not through Actions.Apply, whose synced
--- branch is the chat model's door and is deliberately shut (AnimLibrary.SetModelPosePicking).
local function applyIntimatePose(npc, arg)
    if not (AnimLibrary and AnimLibrary.PerformSyncedPose) then return false end
    if type(arg) ~= 'string' or arg == '' then return false end
    local ok, msg = AnimLibrary.PerformSyncedPose(npc, arg,
        function(s) print('[NCN][anim] ' .. tostring(s)) end)
    print(('[NCN][args] intimate pose %s: %s'):format(arg, tostring(msg)))
    return ok
end

local function npcIdOf(npc)
    local okId, npcId = pcall(NCN.NpcIdOf, npc)
    if not okId or type(npcId) ~= 'string' or npcId == '' then return nil end
    return npcId
end

-- Any standoff of theirs ends first (it stows a gun it drew), then the gun goes away.
local function lowerGun(npc)
    local had, rwhy = NCN.GunpointRelease(npcIdOf(npc), 'they lowered their gun')
    if had == nil then print('[NCN][args] lower weapon: the standoff would not release -- ' .. tostring(rwhy)) end
    local queued, swhy = NCN.SendStow(npc)
    print(('[NCN][args] lower weapon: %s'):format(queued and 'holstering' or ('not holstered -- ' .. tostring(swhy))))
    return queued == true or had == true
end

-- The DLL drops it and ends any standoff of theirs (rtti/Natives_WeaponDrop.cpp).
local function dropGun(npc)
    local ok, why = NCN.DropWeaponOf(npc)
    if not ok then print('[NCN][args] drop weapon refused -- ' .. tostring(why)) end
    return ok == true
end

-- A police stop's verbs are native (rtti/Natives_StopActs.cpp); this hands the officer over.
local function stopAct(native, npc, ...)
    local ok, why = NCN[native](npcIdOf(npc), ...)
    if not ok then print('[NCN][args] ' .. native .. ' refused -- ' .. tostring(why)) end
    return ok == true
end

-- The standoff is native (rtti/Natives_Gunpoint.cpp); this hands the body over.
local function aimAtV(npc)
    local ok, why = require('NCNNatives').GunpointAimAtV(npcIdOf(npc), require('identity/Eid').Of(npc))
    if not ok then print('[NCN][args] aim at v refused -- ' .. tostring(why)) end
    return ok == true
end

-- The draw itself, the one the hub's Draw weapon calls. false = the switch did not go out.
local function drawGun(npc, slot)
    local queued, why = NCN.SendDraw(npc, slot)
    print(('[NCN][args] draw weapon (%s): %s'):format(tostring(slot),
          queued and 'the switch went out' or ('refused -- ' .. tostring(why))))
    return queued == true
end

--- Register every shipped provider. Called once from init.lua, after ActionArgs.Init.
---
--- The cooldown is per (npcId, verb) and it suppresses the CALL, never the action: somebody who eats
--- twice in two minutes still eats, they just eat the same thing. Repetition is the failure the anim
--- cooldowns already fight, and re-picking every turn is that failure with a bill attached.
function ArgProviders.Register(ActionArgs)
    if not (ActionArgs and ActionArgs.Register) then return 0 end
    local n = 0

    if ActionArgs.Register('eat', {
        candidates  = handProps('eat'),
        desc        = 'eat something, holding it in one hand',
        cooldownSec = 120,
    }) then n = n + 1 end

    if ActionArgs.Register('drink', {
        candidates  = handProps('drink'),
        desc        = 'have a drink, holding it in one hand',
        cooldownSec = 90,
    }) then n = n + 1 end

    if ActionArgs.Register('smoke', {
        candidates  = handProps('smoke'),
        desc        = 'smoke',
        cooldownSec = 300,
    }) then n = n + 1 end

    -- ---- the phone -----------------------------------------------------------------------------
    -- No `apply`: both are real verbs in Actions.Apply, so the debug panel drives the identical code
    -- path the model does -- one implementation, two callers. WHICH VERBS ARE OFFERED, and whether an
    -- argument is required, is the catalog's ProviderRuleOf; `argRequired` here must agree with it
    -- (test_action_catalog pins the two).

    -- WHOSE NUMBER V GETS. `argRequired` is deliberately FALSE: with no pick this verb falls back to
    -- what it has always done -- the speaker hands over their own number -- so a dead resolver
    -- degrades to the old behaviour instead of to nothing.
    if ActionArgs.Register('share contact', {
        candidates  = native('share contact'),
        desc        = 'give V somebody\'s number, so V can reach them later',
        cooldownSec = 30,
        strictTail  = true,   -- a tag naming somebody not on the list declines, never the speaker's own number
    }) then n = n + 1 end

    -- THE ONE PHONE VERB: the speaker rings or texts V, somebody they know, or somebody the tag just
    -- named, who is made at dispatch (Actions reachOut). `Call` and `Send Message` were retired into
    -- it -- their argument was the CALLER, and `Call Mama Welles` rang V as the speaker
    -- (docs/design/one-reach-verb.md). `say` is the first line or the text; `place` is the wire.
    if ActionArgs.Register('reach out', {
        candidates  = native('reach out'),
        desc        = 'ring or text somebody right now -- V, a person they know, or one they just named. '
                      .. 'Put the first thing they say or send in `say`: to V it is the text V reads, or '
                      .. 'why they are ringing; to anybody else it carries what V asked for -- the job, '
                      .. 'the pay, the time, the place -- so the other side can answer yes or no. Put '
                      .. '`call` or `sms` in `place` for how they reach them.',
        argRequired = true,
        call        = 'write',                 -- the call writes the first line, not only the pick
        axes        = { 'place', 'say' },      -- the wire, and the line itself
        -- The eyes, not a handset: reaching somebody over the link is a glow, not a phone pose.
        onAsk       = function(npc) if EyeTell then EyeTell(npc) end end,
        cooldownSec = 60,
    }) then n = n + 1 end

    -- WHO THE PERSON THE TAG NAMED IS. Not a menu verb: Actions.reachOut asks it before minting
    -- somebody new, with the line they were named in. `arg` is their trade off the line, or the
    -- "not said" row; `place` is what they are to the speaker. Measured 2026-09-16 (calls-a-friend
    -- §10a): a named trade beats the speaker's own 5/5, and left to pick the model never declines --
    -- so "not said" is a real row, not a null.
    if ActionArgs.Register('named person', {
        candidates  = tradeRows,
        desc        = 'the person just named: what they do for a living, read off the line -- '
                      .. '"my ripper" is a ripperdoc, "a guy who sells noodles" a food vendor; '
                      .. 'pick "not said" when the line names no trade. In `place`, what they '
                      .. 'are to the speaker, one word: colleague, friend, relative, neighbour, '
                      .. 'acquaintance, ex, or lover. In `say`, their sex when the conversation '
                      .. 'says or implies it -- "him", "my sister" -- one word: female or male; '
                      .. 'leave `say` empty when nothing says.',
        -- THREE ANSWERS, NOT ONE: the trade is the pick, the relation rides `place` and the sex
        -- rides `say`. Declared so the typed route refuses it -- a Choice returns the pick alone,
        -- and this mint would silently lose both other axes.
        axes        = { 'place', 'say' },
        argRequired = false,
        cooldownSec = 0,
    }) then n = n + 1 end

    -- WHO TO WALK OVER TO. argRequired: "walk up to" with nobody named would fall down the
    -- aim-then-nearest ladder and pick somebody the model never meant.
    --
    -- NO 'go to' SPELLING, deliberately -- the rule now lives in action/ActionCatalog, whose prefix
    -- match would otherwise eat "go to sleep" and "go to bed",
    -- turning an anim id into a walk toward whoever is standing closest.
    if ActionArgs.Register('walk up to', {
        candidates  = native('walk up to'),
        desc        = 'walk over to somebody nearby and stand with them -- a PERSON, never a '
                      .. 'place; decline if what they named is not on the list',
        argRequired = true,
        -- ASK EVEN WITH ONE PERSON NEARBY. The spellings catch place-directed tags too ("walk over
        -- to the window"), and the one-candidate short-circuit would march the NPC at the only
        -- other person in the room and write "walked over to them" into both diaries. The resolver
        -- sees the hint and can decline; the short-circuit cannot.
        call        = 'confirm',
        cooldownSec = 30,
    }) then n = n + 1 end

    -- ---- making a move -------------------------------------------------------------------------
    -- WHO WITH. V is a candidate like anybody else, so one pick covers both directions. The physical
    -- half of the gate runs on the offer side (the DLL's), so a person who cannot be in a scene is
    -- never on the list; the social half runs at dispatch, where its refusal becomes something they say.
    if ActionArgs.Register('intimate', {
        candidates  = native('intimate'),
        desc        = 'make a move on somebody here -- this is sex, not a pass; pick the person '
                      .. 'they would actually do this with, and decline when nobody fits',
        argRequired = true,
        -- One person in the room is not a reason to have sex with them.
        call        = 'confirm',
        -- No cooldown: the offer never read it, so a second yes within 10 min was tagged and dropped.
        -- The mid-scene repeat is already stopped by the list's "already in one".
    }) then n = n + 1 end

    -- WHICH ACT. Not offered: npc/Actions fires it with the resolved partner before the first mount.
    if ActionArgs.Register('intimate pose', {
        candidates  = intimatePoses,
        desc        = 'pick what the two of them actually do -- read the labels, not the ids',
        argRequired = true,
        call        = 'confirm',
        apply       = applyIntimatePose,
        cooldownSec = 60,
    }) then n = n + 1 end

    -- ---- a fight ------------------------------------------------------------------------------
    -- No `apply`: `attack` is a real verb in Actions.Apply, so the panel's button and the model's tag
    -- run one path.
    if ActionArgs.Register('attack', {
        candidates  = native('attack'),
        desc        = 'attack somebody here: a real fight, and they fight back -- pick who, and decline '
                      .. 'when nobody here is somebody they would fight',
        argRequired = true,
        -- One person in the room is not a reason to attack them.
        call        = 'confirm',
        cooldownSec = 60,
    }) then n = n + 1 end

    -- ---- the gun -------------------------------------------------------------------------------
    -- Offered to anybody with a body and a gun and nothing in hand. No cooldown: a second tag while it
    -- is out finds the hand full and declines, and a cooldown would only turn that into a passthrough.
    if ActionArgs.Register('draw weapon', {
        candidates  = native('draw weapon'),
        apply       = drawGun,
        desc        = 'take their gun out and hold it ready',
    }) then n = n + 1 end

    if ActionArgs.Register('aim at v', {
        candidates  = native('aim at v'),
        apply       = aimAtV,
        desc        = 'hold their gun on V without starting a fight',
    }) then n = n + 1 end

    if ActionArgs.Register('lower weapon', {
        candidates  = native('lower weapon'),
        apply       = lowerGun,
        desc        = 'put their gun away and back down',
    }) then n = n + 1 end

    if ActionArgs.Register('drop weapon', {
        candidates  = native('drop weapon'),
        apply       = dropGun,
        desc        = 'drop their gun on the ground and give up -- decline unless this person, here and '
                      .. 'now, would really let go of their gun',
        argRequired = true,
        -- A gun in hand is not a reason to give it up.
        call        = 'confirm',
    }) then n = n + 1 end

    -- A police stop's officer: the walk-up and the outcomes (penal-code.md §4b). The menu's gate is native
    -- (stop_walk / stop_held); so is every act: these only hand the officer over.
    if ActionArgs.Register('approach v', {
        candidates  = native('approach v'),
        apply       = function(npc) return stopAct('SendStopApproach', npc) end,
        desc        = 'walk up to V, who has complied',
    }) then n = n + 1 end

    if ActionArgs.Register('issue fine', {
        candidates  = native('issue fine'),
        apply       = function(npc, arg) return stopAct('WriteStopFine', npc, tonumber(arg) or 0) end,
        desc        = 'write V an NCPD citation for an amount; V pays it on their screen or refuses',
    }) then n = n + 1 end

    if ActionArgs.Register('confiscate weapon', {
        candidates  = native('confiscate weapon'),
        apply       = function(npc) return stopAct('WriteStopConfiscate', npc) end,
        desc        = 'take V\'s weapon, in hand or holstered',
    }) then n = n + 1 end

    if ActionArgs.Register('verbal warning', {
        candidates  = native('verbal warning'),
        apply       = function(npc) return stopAct('WriteStopWarning', npc) end,
        desc        = 'let V go with a verbal warning; the stop is over',
    }) then n = n + 1 end

    if ActionArgs.Register('clear suspect', {
        candidates  = native('clear suspect'),
        apply       = function(npc) return stopAct('WriteStopClear', npc) end,
        desc        = 'decide V is not the one called in; the call\'s charges come off',
    }) then n = n + 1 end

    if ActionArgs.Register('check id', {
        candidates  = native('check id'),
        apply       = function(npc) return stopAct('WriteStopIdCheck', npc) end,
        desc        = 'ask V for their ID, on the card',
    }) then n = n + 1 end

    return n
end

--- Read-only view of an option list, for the debug panel and the tests.
function ArgProviders.Options(verb)
    return HAND_PROPS[tostring(verb or ''):lower()]
end

function ArgProviders.Init(d)
    d = d or {}
    AnimLibrary = d.AnimLibrary
    OwnsBody    = d.OwnsBody   -- optional: absent = offer options to everyone and let the gate refuse
    EyeTell        = d.EyeTell          -- Reach Out: the eye glow; absent = no tell
    CallUp         = d.CallUp           -- Reach Out: a call is up on V's phone; absent = not said
    Trades         = d.Trades           -- named person: the rows; absent = drawn, never asked
end

return ArgProviders
