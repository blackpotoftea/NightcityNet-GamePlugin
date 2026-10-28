--[[
ActionArgs.lua -- PHASE TWO OF AN ACTION: the verb is decided, pick WHICH.

docs/design/action-arguments.md. The chat model writes a coarse verb mid-reply ([ACTION: eat]); an
action whose meaning is not carried by one word then needs an argument, and this is where it comes
from. Four stages, and only one of them is a model call:

    SELECT    the chat model, mid-reply: `eat`, `eat noodles`, `change outfit`
    RESOLVE   0 candidates -> decline    1 candidate -> dispatch it    2+ -> ONE background call
    VALIDATE  re-check the answer against the LIVE list, seconds later, at dispatch time
    DISPATCH  Actions.Apply(verb, npc, { arg = ... })

THIS FILE IS GENERIC AND KNOWS NOTHING ABOUT FOOD, PHONES OR CLOTHES. A verb registers an OPTION
PROVIDER (npc/ArgProviders.lua) and gets the whole mechanism for free; adding a second kind of thing
to pick is one Register call, not a branch in here. That separation is the request this was built for.

THREE RULES THAT ARE EASY TO BREAK LATER:

 1. ONE CANDIDATE IS NOT A CHOICE. A single-entry list dispatches without a call. Most `eat` cases
    are exactly this, and it is what keeps the mechanism from becoming a per-turn tax.
 2. THE RESOLVER ONLY EVER IMPROVES AN ARGUMENT. No model, in flight, backed off, a reply that would
    not parse -- every one of those falls back to what the verb did BEFORE this existed (the manifest
    default). It must never be able to stop an action from happening. The exception is opt-in per
    verb: `argRequired = true` for a verb that means nothing without one.
 3. `nil` CANDIDATES AND `{}` CANDIDATES ARE DIFFERENT ANSWERS. nil = the provider could not ask
    (module missing, body still streaming) -> passthrough, the old behaviour. {} = it asked and there
    is nothing here -> decline. Collapsing them turns "could not look" into "there is none of it" --
    absent is not false.
]]

local ActionArgs = {}

-- Injected by ActionArgs.Init (upvalues; set before any Begin call).
local NCN, Actions, Bodies

-- verb -> spec. The canonical verb is the registration key and is what reaches Actions.Apply.
local _specs = {}
-- "npcId|verb" -> { ref, verb, hint, actionStr, requestId, at }. What a resolution comes back to.
local _pending = {}
-- "npcId|verb" -> os.clock() when it may fire again. Repetition is the failure the anim cooldowns
-- already fight; a resolver that re-picks every turn is the same bug with a bill attached.
local _cooldown = {}

-- WHAT THEY JUST SAID -- ONE SLOT, not a table.
--
-- The packet's most useful line is the speaker's own reason in their own words, and it arrives as
-- streamed sentences before the action tag does. turn/Reply already accumulates this, but only for an
-- NPC-to-NPC exchange (its buffer gates on `toNpcId`, which is absent when the addressee is V) -- so
-- for the ordinary case, a conversation with V, it holds nothing.
--
-- ONE SLOT rather than a second keyed buffer: it cannot leak whatever happens to the turn, and the
-- only question ever asked of it is "what did the person acting right now just say". A new requestId
-- replaces the slot; sentences within one append.
local _spoken = { requestId = nil, text = '', npcId = nil, playerLine = nil }
-- The slots a new requestId replaced, oldest first: a person is often named a beat before the verb
-- that reaches them. Each row keeps whose it was and V's line for that turn (off its subtitle event).
-- Capped; a session boundary clears it with the slot.
local _recent, RECENT_TURNS = {}, 3

-- HOW LONG AN UNANSWERED ASK BLOCKS ITS VERB. Past this it is treated as lost, not in flight.
-- Comfortably longer than a real resolution (seconds) and than the LLM client's own 60s read
-- timeout, so this only ever fires on an answer that genuinely is not coming.
local STALE_ASK_SEC = 90

local function now()
    return os.clock()
end

local function log(s)
    print('[NCN][args] ' .. tostring(s))
end

-- ==========================================================================
-- THE REGISTRY
-- ==========================================================================

--- Register the option provider for one verb.
---
---   verb   A CATALOG ID (action/ActionCatalog), lowercase. Not a spelling -- the spellings live in
---          the table and never here; test_action_catalog asserts every key below is one.
---   spec   candidates(npc, hint, npcId) -> array of { id, label, hint } | nil,   REQUIRED
---          `npcId` is WHO IS ACTING, and it is the only one of the three a bodiless turn has.
---          Most providers need a puppet and ignore it; the phone ones need only this.
---            why, named -- `named` = the tail names the ONE row returned; dispatched with no call
---          apply(npc, arg, pick) -> bool                                   optional
---          desc       one line for the prompt ("what they are about to do") optional
---          argRequired  true = no argument means DO NOT dispatch            optional
---          cooldownSec  per (npcId, verb); default 0                        optional
-- WHAT THE RESOLVER CALL IS FOR. One field, because the boolean it replaced (`alwaysAsk`) answered
-- two unrelated questions and drifted: "does the call write content" and "is one candidate a reason".
--   'pick'    the call only chooses -- a named tag OR a lone candidate skips it
--   'write'   the call also writes content (send message's text, reach out's first line) -- never skip
--   'confirm' a lone candidate is not a reason to act; a tag that NAMED them is
local CALL_MODES = { pick = true, write = true, confirm = true }

function ActionArgs.Register(verb, spec)
    verb = tostring(verb or ''):lower()
    if verb == '' or type(spec) ~= 'table' or type(spec.candidates) ~= 'function' then
        log('refused a registration for "' .. tostring(verb) .. '" -- it needs a candidates function')
        return false
    end
    -- REFUSED, not defaulted: a typo silently meaning 'pick' would hand somebody a lone candidate as
    -- a target -- the exact thing 'confirm' exists to prevent.
    if spec.call ~= nil and not CALL_MODES[spec.call] then
        log(('refused "%s" -- call = %q is not pick|write|confirm'):format(verb, tostring(spec.call)))
        return false
    end
    -- A LEFTOVER `alwaysAsk` IS REFUSED, not ignored. Nothing reads it any more, so a spec still
    -- carrying it would silently become 'pick' and short-circuit the very case it was protecting.
    if spec.alwaysAsk ~= nil then
        log(('refused "%s" -- alwaysAsk is gone; use call = \'write\' (the call writes content) or '
             .. '\'confirm\' (one candidate is not a reason)'):format(verb))
        return false
    end
    spec.verb = verb
    _specs[verb] = spec
    return true
end

function ActionArgs.Get(verb)
    return _specs[tostring(verb or ''):lower()] or nil
end

--- Registered verbs, for the debug panel and the tests.
function ActionArgs.Verbs()
    local out = {}
    for v in pairs(_specs) do out[#out + 1] = v end
    table.sort(out)
    return out
end

-- WHICH VERBS THE MODEL IS TOLD ABOUT is the DLL's: `NCN.ReadOfferedVerbs` (action/OfferedVerbs,
-- docs/design/offered-verbs-native.md). It and Begin's candidate lists are one C++ implementation.

-- THE SPELLINGS ARE GONE FROM HERE. `VerbFrom` held this file's own alias map and prefix rule -- one
-- of four answers to "which verb is this string", and they had drifted (`walk to`, `ring`, `text v`
-- and `put v in touch` existed ONLY here). Begin takes the verb and tail native resolved. §7.

-- ==========================================================================
-- WHAT THE CALL GETS TO SEE
--
-- A FOCUSED PACKET, NOT THE CONVERSATION PROMPT. Everything here is optional and separately guarded:
-- the packet is assembled from ~6 sources and any of them can decline to answer. A field we could
-- not read is OMITTED, never rendered as an empty string -- the template treats what it is given as
-- fact, and "" reads as one.
-- ==========================================================================

local function tryGet(fn)
    local ok, v = pcall(fn)
    if ok and type(v) == 'string' and v ~= '' then return v end
    return nil
end

--- A sentence this turn's speaker just said. Called from the same place turn/Reply is fed.
--- `npcId` is whose turn it is; every stream lands here, so the ring must know who said what.
--- `playerLine` is V's line for this turn, off the subtitle event; absent when V did not say it.
function ActionArgs.NoteSpoken(requestId, text, npcId, playerLine)
    if requestId == nil or type(text) ~= 'string' or text == '' then return end
    if _spoken.requestId ~= requestId then
        if _spoken.requestId ~= nil and _spoken.text ~= '' then
            _recent[#_recent + 1] = { requestId = _spoken.requestId, text = _spoken.text,
                                      npcId = _spoken.npcId, playerLine = _spoken.playerLine }
            if #_recent > RECENT_TURNS then table.remove(_recent, 1) end
        end
        _spoken.requestId, _spoken.text = requestId, ''
        _spoken.npcId = (type(npcId) == 'string' and npcId ~= '') and npcId or nil
        _spoken.playerLine = (type(playerLine) == 'string' and playerLine ~= '') and playerLine or nil
    end
    _spoken.text = (_spoken.text == '') and text or (_spoken.text .. ' ' .. text)
end

--- This speaker's turns before `requestId`, oldest first, V's ask before each reply. `{}` when
--- there are none. Another person's turn is not theirs and is left out.
function ActionArgs.RecentFor(requestId, npcId, speakerName)
    local out = {}
    for _, r in ipairs(_recent) do
        if r.requestId ~= requestId and r.npcId ~= nil and r.npcId == npcId then
            if r.playerLine then out[#out + 1] = { who = 'V', text = r.playerLine } end
            out[#out + 1] = { who = speakerName or 'They', text = r.text }
        end
    end
    return out
end

--- Whether a tag's tail names this row: case-blind, punctuation dropped, every word of the tail in the label.
function ActionArgs.TailNames(tail, label)
    local l = ' ' .. (tostring(label or ''):lower():gsub('%p', ' ')) .. ' '
    local any = false
    for w in (tostring(tail or ''):lower():gsub('%p', ' ')):gmatch('%S+') do
        any = true
        if not l:find(' ' .. w .. ' ', 1, true) then return false end
    end
    return any
end

--- What that turn's speaker said, or '' -- never nil, so a caller cannot render it by accident.
function ActionArgs.SpokenFor(requestId)
    if requestId == nil or _spoken.requestId ~= requestId then return '' end
    return _spoken.text
end

--- What the resolver can see about the body. Cheap reads only -- this runs mid-conversation.
function ActionArgs.Perceive(npc)
    local actor, scene = {}, {}

    local npcId = NCN and tryGet(function() return (NCN.NpcIdOf(npc)) end)

    actor.name = (NCN and npcId) and tryGet(function() return (NCN.NameOf(npcId, npc)) end) or nil
    -- the template's person(npcId) reads their pronouns off it (pronouns.md §4)
    if type(npcId) == 'string' and npcId ~= '' then actor.npcId = npcId end
    if NCN then
        local ok, p = pcall(NCN.AuthoredProfile, npc)
        if ok and type(p) == 'table' then
            if type(p.gloss) == 'string' and p.gloss ~= '' then actor.gloss = p.gloss end
        end
    end

    -- WHAT THEY DO. Off the ARCHETYPE, not off the profile: `role` is on zero of the 118 character
    -- sheets, so reading it there was a field that could never arrive -- the same dead-reference bug
    -- as the template's `standing`, one layer down. NCN.ArchetypeOf is the same read the context build
    -- makes for the prompt, so a bartender reads as a bartender in both places.
    if NCN and NCN.ArchetypeOf then
        local okA, arch = pcall(NCN.ArchetypeOf, npc, npcId)
        if okA and type(arch) == 'table' and type(arch.role) == 'string' and arch.role ~= '' then
            actor.role = arch.role
        end
    end
    if NCN and NCN.ActivityOf then
        actor.doing = tryGet(function()
            local a = NCN.ActivityOf(npc)
            return type(a) == 'table' and a.summary or a
        end)
    end
    -- One read for both: what they wear here, their visual tags below.
    local look = (NCN and NCN.ReadLook) and NCN.ReadLook(require('identity/Eid').Of(npc)) or nil
    if look then actor.wearing = look.wearing end

    -- WHAT THEY LOOK LIKE THEY CAN AFFORD, and WHO IS AROUND. Both were referenced by
    -- resolve.user.tpl from the day it was written and neither was ever sent -- the template rendered
    -- nothing for them, silently, because every field in it is existsIn-guarded. Dead prompt real
    -- estate, and not harmless ones to lose: this call's whole job is ranking an option against who
    -- somebody is, and `standing` is the closest thing we have to a wealth read.
    --
    -- SAME TWO READS PROMOTE ALREADY MAKES for the persona observation, through the same DLL door
    -- (story/Perception), so a body reads the same way in both places.
    local tags = (look and type(look.tags) == 'table') and look.tags or {}
    -- `crowd ~= nil`, NOT `or 0`: the scan's early-out leaves the count nil while ok is true, and
    -- "nobody else close" from a read that did not happen is a positive claim. los: the SEEN count.
    local okN, crowd = false, nil
    if Bodies and Bodies.Nearby then
        local _
        okN, _, crowd = pcall(Bodies.Nearby, NCN.SightRange(), 8, npc, nil, true)
    end
    local prose = NCN.PersonaProse and NCN.PersonaProse({ tags = tags, crowd = tonumber(crowd) or 0,
                                                          crowdKnown = (okN and crowd ~= nil) or false })
    if type(prose) == 'table' then
        if type(prose.standing) == 'string' and prose.standing ~= '' then actor.standing = prose.standing end
        if type(prose.company) == 'string' then scene.company = prose.company end
    end

    -- WHERE AND WHEN. Not read costs two prompt lines, never a guess.
    do
        local w = require('NCNNatives').ReadWhere()
        if type(w) == 'table' then
            if type(w.chain) == 'string' and w.chain ~= '' then scene.where = w.chain end
            -- (value, known): indoors=false with indoorsKnown=false means WE COULD NOT ASK, and the
            -- template must not render that as "outdoors, in the street".
            if w.indoorsKnown then scene.indoors = w.indoors and true or false end
        end
    end
    do
        local N = require('NCNNatives')   -- the injected NCN may be absent; the clock never is
        local tod  = tryGet(function() return N.TimeOfDay() end)
        local part = tryGet(function() return N.DayPart() end)
        if tod and part then scene.when = tod .. ', ' .. part
        elseif tod or part then scene.when = tod or part end
    end

    return actor, scene, npcId
end

-- ==========================================================================
-- THE THREE-WAY DECISION
-- ==========================================================================

-- Hand the argument to the verb. `apply` when the spec has one, else the ordinary dispatch seam.
--- `npcId` IS WHO IS ACTING, and it has to be carried rather than re-derived: this is the only route
--- `call` and `send message` ever take, and on a bodiless turn there is no puppet to derive it from.
--- Without it the phone event goes out naming nobody, which is a durable row saying "someone".
local function dispatch(spec, npc, arg, pick, why, applyOverride, npcId)
    log(('%s -> %s  (%s)'):format(spec.verb, arg ~= '' and arg or '(no argument)', tostring(why)))
    local apply = applyOverride or spec.apply
    if type(apply) == 'function' then
        local ok, res = pcall(apply, npc, arg, pick or {})
        if not ok then log(('%s: the provider\'s apply threw -- %s'):format(spec.verb, tostring(res))) end
        return ok and res ~= false
    end
    if not Actions then log('cannot dispatch -- Actions is not wired'); return false end
    -- THE VERB, NOT THE ACTION STRING. The tail was a hint and it has been answered; passing
    -- "eat noodles" on would put a word the dispatcher does not know back in front of it.
    Actions.Apply(spec.verb, npc, { arg = arg, place = pick and pick.place or nil,
                                     say = pick and pick.say or nil,
                                     requestId = pick and pick.requestId or nil,
                                     line = pick and pick.line or nil,
                                     playerLine = pick and pick.playerLine or nil,
                                     npcId = npcId })
    return true
end

--- Try to resolve this action's argument.
---
--- Returns one of:
---   'passthrough'  not our verb, or nothing could be asked -- the CALLER dispatches as before
---   'dispatched'   handled here and now (one candidate, no call made)
---   'resolving'    a call is in flight; the pick lands as a `resolved` event
---   'declined'     the provider says there is nothing here; the action does NOT happen
--- plus the reason, for the log and the tests.
---
--- `verb` IS A CATALOG ID AND `tail` IS ITS TAIL, both decided by native before the event was
--- emitted. This used to take the whole tag and re-resolve it here; the third return existed only to
--- hand the caller a canonical string back, and there is nothing left to canonicalise.
function ActionArgs.Begin(verb, tail, npc, requestId, inherited)
    verb = tostring(verb or ''):lower()
    local spec = _specs[verb]
    if not spec then return 'passthrough', 'no provider for that verb' end
    local hint = tostring(tail or '')
    local opts = type(inherited) == 'table' and inherited or { line = inherited }
    local candidates = type(opts.candidates) == 'function' and opts.candidates or spec.candidates
    local apply = type(opts.apply) == 'function' and opts.apply or nil

    -- A PASSTHROUGH IS A DISPATCH WITH NO ARGUMENT, and for a verb that means nothing without one
    -- that is not a graceful fallback, it is a guaranteed no-op with a confusing log line.
    --
    -- `argRequired` was honoured only in OnResolved -- i.e. only when an answer came back. Every
    -- OTHER exit from this function (no model configured, an old DLL, backoff, cooldown, already in
    -- flight, no npcId) handed the bare verb to the caller, which called Actions.Apply with no opts:
    -- placeCall(npc, nil) -> "nobody to call". So on an install with no resolver model, `Call` was
    -- offered to the model and could never do anything at all.
    --
    -- Declared once, here, so every one of those exits obeys it.
    local function bail(why)
        if spec.argRequired then return 'declined', why .. ' -- and the verb needs an argument', nil end
        return 'passthrough', why, verb
    end

    -- THE ID FIRST, AND ALONE. Perceive is six guarded reads off a live body and it runs on the reply
    -- path; the cheap question ("is this even worth asking about") goes in front of it, the way
    -- GmReady goes in front of building a digest. Only the packet branch below pays for perception.
    --
    -- NO ID, NO RESOLUTION. The pick comes back keyed on npcId and there would be nothing to match it
    -- to. Passthrough rather than decline: not knowing who they are is not a reason to refuse the
    -- action they already decided on.
    --
    -- SUPPLIED BEATS DERIVED, and that is what lets the phone verbs work from across town: with no
    -- puppet there is nothing to derive an id from, and `call`/`send message` are about V's phone
    -- rather than about a body standing here (npc-materialised-virtual.md).
    local npcId = (type(opts.npcId) == 'string' and opts.npcId ~= '') and opts.npcId or nil
    if not npcId then
        npcId = NCN and tryGet(function() return (NCN.NpcIdOf(npc)) end)
    end
    if not npcId then return bail('no npcId for that body') end

    local key = npcId .. '|' .. verb
    if _cooldown[key] and now() < _cooldown[key] then
        return bail('on cooldown -- dispatching without a fresh pick')
    end
    -- ALREADY ASKING -- unless the answer is never coming.
    --
    -- NOTHING ELSE REAPS THIS. A resolution that never arrives -- the DLL was rebuilt under us by a
    -- config reload, the event queue was destroyed undrained, a worker died -- leaves a row here,
    -- and until this age-out existed the ONLY thing that cleared one was a session boundary. So one
    -- lost event killed that (npcId, verb) for the rest of the play session, silently, and it read
    -- exactly like a model still thinking.
    --
    -- The bound is generous on purpose: a real call is seconds, and expiring one that is still in
    -- flight only costs a duplicate ask, while expiring too late costs the verb entirely.
    local p = _pending[key]
    if p and (now() - p.at) < STALE_ASK_SEC then
        return bail('already resolving that verb for them')
    elseif p then
        log(('%s: the previous ask never came back (%.0fs) -- asking again'):format(verb, now() - p.at))
        _pending[key] = nil
    end

    -- THE OPTIONS. nil and {} are different answers -- see the header. `named`: the tail names the one row.
    local ok, cands, whyNone, named = pcall(candidates, npc, hint, npcId)
    if not ok then
        log(('%s: the provider threw -- %s'):format(verb, tostring(cands)))
        return bail('the provider threw')
    end
    if cands == nil then
        return bail(tostring(whyNone or 'the provider could not answer'))
    end
    if type(cands) ~= 'table' then
        return bail('the provider returned something that is not a list')
    end
    if #cands == 0 then
        return 'declined', tostring(whyNone or 'there is nothing here to pick from')
    end
    -- WHAT THE CALL IS FOR (spec.call, see Register): 'write' needs it for the CONTENT, so a named
    -- row still asks or the dispatch arrives with nothing to say. 'confirm' and 'pick' do not.
    local mode = spec.call or 'pick'
    if #cands == 1 and named == true and mode ~= 'write' then
        -- A second call misread "the nearest man" as the closest person (npc-attack.md §7, round 9).
        dispatch(spec, npc, cands[1].id, nil,
                 ('the tag names them ("%s") -- no call made'):format(hint), apply, npcId)
        _cooldown[key] = now() + (spec.cooldownSec or 0)
        return 'dispatched', 'named in the tag'
    end
    -- ...BUT NOT WHEN THE TAG NAMES SOMEBODY ELSE: `Share Contact Carly Bates` with the speaker as
    -- the only row handed V the speaker's number (2026-09-18). Native refuses a one-row packet, so
    -- this declines outright; opt-in (`strictTail`) because `Eat noodles` should still eat the cola.
    if #cands == 1 and spec.strictTail and hint ~= '' and not named
       and not ActionArgs.TailNames(hint, cands[1].label) then
        return 'declined', ('the tag names "%s", who is not on the list'):format(hint)
    end
    if #cands == 1 and mode == 'pick' then
        -- ONE CANDIDATE IS NOT A CHOICE. The cheapest correctness win in the design, and the reason
        -- the common cases stay free.
        --
        -- UNLESS THE CALL PRODUCES MORE THAN THE PICK. `send message` needs the model to WRITE the
        -- message; short-circuiting handed it the only recipient and no text, so it dispatched with
        -- say=nil and sendMessage refused -- and the very first state in which the verb becomes
        -- offerable (V has the speaker's number, nobody else) is exactly that one. The verb was
        -- announced to the model, "dispatched" in the log, and sent nothing.
        dispatch(spec, npc, cands[1].id, nil, 'the only candidate -- no call made', apply, npcId)
        _cooldown[key] = now() + (spec.cooldownSec or 0)
        return 'dispatched', 'single candidate'
    end

    -- THERE IS A REAL CHOICE TO MAKE, so now it is worth reading the body.
    local actor, scene = ActionArgs.Perceive(npc)
    local packet = {
        requestId  = requestId or 0,
        npcId      = npcId,
        verb       = verb,
        verbDesc   = spec.desc,
        -- ASK EVEN WITH ONE OPTION. Native refuses a one-candidate packet by default -- rightly, for
        -- a verb whose only output is the pick. This says the call earns its keep anyway, because it
        -- is also writing something (the message body).
        alwaysAsk  = (mode ~= 'pick') or nil,
        -- WHICH OF THE THREE, not just "is it more than a pick": only `write` needs prose back, and
        -- that is the one thing a typed decision cannot produce. `alwaysAsk` folds write and confirm
        -- together, so native could not tell the routable ones from the rest.
        mode       = mode,
        -- ...AND WHAT ELSE THE ANSWER CARRIES. `mode` is not enough on its own: `named person` is an
        -- ordinary pick whose apply also reads `place` and `say`, so a typed route that answers the
        -- pick alone would drop a relation and a sex with nothing to say it had.
        axes       = (type(spec.axes) == 'table' and #spec.axes > 0) and spec.axes or nil,
        hint       = hint ~= '' and hint or nil,
        candidates = cands,
        actor      = next(actor) and actor or nil,
        scene      = next(scene) and scene or nil,
    }
    -- WHAT THEY JUST SAID -- their own justification, in their words, and the one thing this call has
    -- that the world does not. Absent on a silent turn, and it must stay ABSENT rather than becoming
    -- "": an empty quoted line in the prompt reads as somebody saying nothing on purpose.
    local said = (type(opts.line) == 'string' and opts.line ~= '')
                 and opts.line or ActionArgs.SpokenFor(requestId)
    if said ~= '' then packet.line = said end
    local playerLine = (type(opts.playerLine) == 'string' and opts.playerLine ~= '')
                       and opts.playerLine or nil
    -- A caller with no event to hand it on (the panel's buttons) gets the line this turn's subtitle carried.
    if not playerLine and requestId ~= nil and _spoken.requestId == requestId then
        playerLine = _spoken.playerLine
    end
    if playerLine then packet.playerLine = playerLine end
    local recent = ActionArgs.RecentFor(requestId, npcId, actor.name)
    if #recent > 0 then packet.recent = recent end
    if type(opts.partnerName) == 'string' and opts.partnerName ~= '' then
        packet.partnerName = opts.partnerName
    end
    if ActionArgs.RelationFor then
        local okR, rel = pcall(ActionArgs.RelationFor, npcId)
        if okR and type(rel) == 'table' and next(rel) then packet.rel = rel end
    end

    if not (NCN and NCN.ResolveAction and NCN.ResolveAction(packet)) then
        -- NO CALL WAS MADE, and that is not an error: no model, an old DLL, already in flight, or in
        -- backoff. The verb does what it did before this existed. Rule 2 in the header.
        return bail('no call was made -- falling back to the default argument')
    end

    -- THEY START DOING IT NOW, NOT WHEN THE ANSWER COMES BACK.
    --
    -- The call takes seconds -- measured at 4 -- and the pose used to be played at DISPATCH, so an
    -- NPC who had just said "I'll text you" stood perfectly still while the model chose a recipient,
    -- and the phone appeared in their hand at the same instant the text arrived. Backwards: reaching
    -- for a phone is what somebody does BEFORE they have decided who to message.
    --
    -- A HOOK, not an animation id, because this file knows nothing about animations -- the provider
    -- supplies it, the same way it supplies `apply`. Cosmetic, so a throw here costs the pose only.
    if type(spec.onAsk) == 'function' then
        local okP, errP = pcall(spec.onAsk, npc)
        if not okP then log(('%s: onAsk threw -- %s'):format(verb, tostring(errP))) end
    end

    -- The old `actionStr` row went with VerbFrom: nothing ever read it, and the verb plus its hint
    -- is the whole of what a resolution comes back to.
    -- `bodiless` IS WHETHER WE HAD ONE WHEN WE ASKED, and it is not the same question as whether the
    -- ref resolves later. Bodies.Ref(nil) is nil, so without this every phone-verb pick comes back
    -- looking exactly like a body that streamed out mid-resolution and is thrown away.
    _pending[key] = { ref = Bodies and Bodies.Ref(npc) or nil, bodiless = not IsDefined(npc),
                      verb = verb, hint = hint,
                      requestId = requestId, line = packet.line,
                      playerLine = packet.playerLine, recent = packet.recent,
                      candidates = candidates, apply = apply,
                      onDeclined = opts.onDeclined, at = now() }
    return 'resolving', ('asked about %d option(s)'):format(#cands)
end

--- A `resolved` event came back. Returns true when it changed anything.
---
--- RE-VALIDATED AGAINST THE LIVE LIST, not against the one that was sent. Seconds passed while they
--- spoke: the stall closed, the partner walked off, the wardrobe finished streaming into something
--- else. Native already refused what was never offered; this refuses what has since gone.
function ActionArgs.OnResolved(ev)
    if type(ev) ~= 'table' then return false end
    local npcId = tostring(ev.npcId or '')
    local verb  = tostring(ev.verb or ''):lower()
    if npcId == '' or verb == '' then return false end

    local key = npcId .. '|' .. verb
    local p   = _pending[key]
    _pending[key] = nil
    if not p then
        -- A resolution for a turn that has been superseded, or for a body we stopped tracking. Not an
        -- error; it is the identity check the action path already does.
        log(('dropped a %s pick for %s -- nothing was waiting for it'):format(verb, npcId))
        return false
    end
    _cooldown[key] = now() + ((_specs[verb] and _specs[verb].cooldownSec) or 0)

    local spec = _specs[verb]
    if not spec then return false end

    -- THE BODY, IF IT IS STILL THERE. Held as a ref, never as a handle: a handle kept across seconds
    -- survives a stream-out as a pointer into nothing, and reading RTTI off one is an uncatchable AV.
    --
    -- A VERB THAT NEVER HAD A BODY IS NOT A VERB WHOSE BODY WENT AWAY. `call` and `send message` are
    -- asked on turns with no puppet at all, and both are about V's phone rather than about anybody
    -- standing anywhere -- so the bail below would throw away every pick they ever resolved, after
    -- paying for the call. npc-materialised-virtual.md §9.4.
    local npc = p.ref and Bodies and Bodies.Get(p.ref) or nil
    if not npc and not p.bodiless then
        log(('%s: the pick came back after the body was gone'):format(verb))
        return false
    end

    local outcome = tostring(ev.outcome or '')
    local arg     = tostring(ev.arg or '')

    if outcome == 'declined' then
        -- AN ANSWER, NOT A FAILURE: they were offered the list and nothing on it fits. The action
        -- does not happen, and the log must not read like a bug.
        log(('%s: declined -- %s'):format(verb, tostring(ev.reason or 'no reason given')))
        if type(p.onDeclined) == 'function' then
            -- The conversation rides along: a declined pick still has to mint from what was said.
            local okD, errD = pcall(p.onDeclined, npc, tostring(ev.reason or 'nothing fit'),
                                    { line = p.line, playerLine = p.playerLine, recent = p.recent })
            if not okD then log(('%s: onDeclined threw -- %s'):format(verb, tostring(errD))) end
        end
        return false
    end

    if outcome ~= 'ok' or arg == '' then
        -- The model answered out of contract, invented an id, or the endpoint died. Rule 2: fall back
        -- to whatever the verb did before this existed, unless the verb is meaningless without an
        -- argument.
        if spec.argRequired then
            log(('%s: %s, and the verb needs an argument -- not dispatched'):format(verb, outcome))
            if type(p.onDeclined) == 'function' then
                local okD, errD = pcall(p.onDeclined, npc, outcome,
                                        { line = p.line, playerLine = p.playerLine, recent = p.recent })
                if not okD then log(('%s: onDeclined threw -- %s'):format(verb, tostring(errD))) end
            end
            return false
        end
        dispatch(spec, npc, '', nil, outcome .. ' -- falling back to the default argument',
                 nil, npcId)
        return true
    end

    -- RE-VALIDATE, LIVE.
    local okC, cands = pcall(p.candidates or spec.candidates, npc, p.hint, npcId)
    if okC and type(cands) == 'table' then
        local found = false
        for _, c in ipairs(cands) do if c.id == arg then found = true; break end end
        if not found then
            log(('%s: "%s" went stale between the call and the dispatch (%d option(s) now)')
                :format(verb, arg, #cands))
            if spec.argRequired then
                if type(p.onDeclined) == 'function' then
                    local okD, errD = pcall(p.onDeclined, npc, 'the chosen option is no longer available')
                    if not okD then log(('%s: onDeclined threw -- %s'):format(verb, tostring(errD))) end
                end
                return false
            end
            dispatch(spec, npc, '', nil, 'the chosen option went stale', nil, npcId)
            return true
        end
    end
    -- okC false, or a nil list: the provider could not look a second time. NOT a refusal -- the
    -- answer was valid against the list that was sent, and native already checked it against that.

    dispatch(spec, npc, arg, { place = ev.place, say = ev.say, reason = ev.reason,
                               requestId = p.requestId, line = p.line,
                               playerLine = p.playerLine, recent = p.recent },
             tostring(ev.reason or 'resolved'), p.apply, npcId)
    return true
end

-- ==========================================================================
-- Housekeeping
-- ==========================================================================

--- What is waiting on a pick, for the debug panel.
function ActionArgs.Pending()
    local out = {}
    for k, v in pairs(_pending) do
        out[#out + 1] = { key = k, verb = v.verb, hint = v.hint, ageSec = now() - v.at }
    end
    return out
end

--- Session boundary (a load, a new game) and the CET reload. Every ref belongs to the world we are
--- leaving, and every npcId key may name a different body in the next one.
function ActionArgs.Reset()
    _pending, _cooldown = {}, {}
    _spoken, _recent = { requestId = nil, text = '', npcId = nil, playerLine = nil }, {}
    if NCN and NCN.ResolveReset then NCN.ResolveReset() end
end

--- Age every pending ask by `sec`. TESTS ONLY -- the stale-ask path is otherwise unreachable without
--- waiting a minute and a half, which is exactly why it went unwritten and untested for so long.
function ActionArgs.__agePending(sec)
    for _, p in pairs(_pending) do p.at = p.at - (tonumber(sec) or 0) end
end

--- Drop the registry too. Tests only -- a live reload re-registers from ArgProviders.
function ActionArgs.__reset()
    _specs = {}
    ActionArgs.Reset()
end

--- Inject siblings. Called once from init.lua, after the requires.
---
--- `RelationFor` is an OPTIONAL HOOK rather than a module dependency: the relationship lives behind a
--- native and is directional (npcId -> V), and taking the bridge as a hard dependency would drag the
--- whole turn pipeline into a headless test of a string grammar.
function ActionArgs.Init(d)
    d = d or {}
    NCN             = d.NCN
    Actions         = d.Actions
    Bodies          = d.Bodies
    ActionArgs.RelationFor = d.RelationFor  -- optional: npcId -> { familiarity, sentiment, lover }
end

return ActionArgs
