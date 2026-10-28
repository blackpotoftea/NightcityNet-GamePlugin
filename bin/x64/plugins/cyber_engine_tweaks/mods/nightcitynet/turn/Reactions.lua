--[[
turn/Reactions.lua — the third channel: the turn somebody has to ANSWER.

Read docs/design/death-and-reaction.md §4 and §5 before changing anything here.

The event door (native) owns two channels -- the present-turn ring and durable memory -- and both are LINES
in a prompt. A line gets skimmed. Measured on the money path: an NPC asked for the same 1600 eddies
four times while its prompt carried the payment three times over. A TURN is not skimmable: it is the
last thing that happened, and the reply is generated against it.

So a few event outcomes are worth interrupting for. WHICH is the door's trigger files
(data/content/nightcitynet.base/triggers, native event/TriggerStore); this module decides for whom it can actually
happen, and -- mostly -- WHETHER NOT TO.

THREE RULES, and the second is the whole module:

  1. ONE NPC, NOT THE AUDIENCE. The audience for a memory is everyone who could perceive the thing;
     a reaction is a person speaking. Three companions answering the same death in sequence is three
     LLM calls producing a chorus. The DOOR ranks who may speak; this side takes the first of them
     it can resolve a body for.

  2. A FIGHT IS ANSWERED ONCE, WHEN IT ENDS (event-reactions.md §3.5, 2026-09-28 -- this rule used to
     drop every reaction during a fight). What this channel makes is an LLM TURN: a paragraph, then
     TTS. Mid-fight it lands late and reads as considered, and at eight deaths in ten seconds it would
     land eight times. So the DLL answers per event type, off each row: the first event reacts at once,
     events after it within the row's window are merged into one follow-up, and a row that holds for
     fights waits for the shooting to stop (DeliverGroup). Barks are a different mechanism.

     MEMORY IS NEVER SUPPRESSED. Rows and ring slots land as each event happens; only the answer waits.

  3. OUTSIDE COMBAT IS THE OPPOSITE CASE. V executing somebody who had surrendered, or shooting a
     civilian, is isolated, unmissable, and the most reaction-worthy thing this mod can observe. It
     must not inherit the firefight's rule.

  4. WHO IS BEING INTERRUPTED IS PART OF THE QUESTION. A fight is weather to a ganger, a cop or a
     nomad and is not weather to a bartender, so the same killing is worth breaking off for to one
     and noise to the other. That nerve (data/archetypes.json `_hardened`) is resolved Lua-side and
     sent to the door, which renders a line per candidate.

THIS MODULE OWNS NO PROSE. The line handed to the turn is the trigger's, rendered from the event's own
payload, for the same reason nothing else writes prose at a call site any more.
]]

local Log  = require('Log')    -- the decline paths are traced; see Deliver
local Deps = require('Deps')   -- injected deps are checked at Init, not guarded at every call site
local Eid  = require('identity/Eid')
local Reactions = {}

-- False when Init was handed a dependency missing something this module asks for. The whole channel
-- goes quiet rather than half-working.
local _ok = false

-- Injected by Reactions.Init. All optional: without them this module is a no-op, which is the right
-- degradation -- a missing turn channel costs a line, never a memory.
local _EventTurn, _Party, _Bodies, _NCN, _Facing
-- NO COOLDOWN HERE. When a reaction is answered -- at once, merged into a follow-up, held for a fight --
-- is the DLL's, per event type, off each row's `window_s` / `holdInFight` (event-reactions.md §3.5).

function Reactions.Init(deps)
    deps = deps or {}
    -- Checked, not guessed. Party exports `Is`, not `Has`; asking for the wrong name used to be a
    -- guard that silently evaluated false. Nothing below guards on a field any more.
    _ok = Deps.Check('turn/Reactions', deps, {
        Party         = { 'BodyOf' },   -- `Is` went with chooseReactor; the door ranks now
        -- Anybody who is not a follower, found by id where they stand -- the `partner`, `named` and
        -- role pools (event-reactions.md §3.2).
        Bodies        = { 'WithNpcId', 'OfNpcId' },
        -- A released group nobody could answer YET goes back to the DLL's group (§3.5); the downed check.
        NCN             = { 'ReactionRequeue', 'ReadCondition', 'CheckVFight' },
        -- A row's `to`: the speaker turns to the person they are told to speak to.
        Facing          = { 'Aim' },
        -- NO `Hardness`. It was required here for `Reactions.Who`, which the door replaced -- and a
        -- required dep with no reader is not harmless: renaming a dead reader would
        -- have silenced this whole channel over a function nothing called.
    })
    _EventTurn = deps.EventTurn
    _Party     = deps.Party
    _Bodies     = deps.Bodies
    _NCN        = deps.NCN
    _Facing     = deps.Facing
    -- No Names: the victim's name is resolved by the producer.
end

-- -------------------------------------------------------------------------
-- Is now a bad moment to interrupt this body? BOTH questions, in this order: is a fight on at all,
-- and is this person in one. Either alone has a hole -- the scene alone silences a bartender two
-- rooms from a shootout, the body alone lets the companion standing back while V does the killing
-- speak mid-firefight.
--
-- The door asks the scene half too, off the same tick (it reads the holder; this reads `vcombat`, a
-- frame later). This stays because the door cannot see a body: a fight can be over around somebody
-- who is still in one.
-- -------------------------------------------------------------------------
local function inCombat(npc)
    -- SCENE FIRST. A companion's own flag flips ~1s after the shooting starts, so a death in that
    -- gap got through (measured 2026-08-14 15:24:29). V's PSM is true from the first shot.
    if _NCN.CheckVFight() == true then return true end

    -- ...and the body too: a fight can be on around somebody not in it, and vice versa.
    if not IsDefined(npc) then return false end
    local yes = false
    pcall(function() yes = npc:IsInCombat() == true end)
    return yes
end

--- Why they may not start a line now, or nil: free, or could not ask (which speaks, as before the gate).
local function notFree(npcId, b)
    if not _NCN.ReadFreeToSpeak then return nil end
    local free, why = _NCN.ReadFreeToSpeak(npcId, b)
    if free == false then return tostring(why) end
    return nil
end

-- -------------------------------------------------------------------------
--- Execute a reaction the door already decided (a released group, via DeliverGroup). Lua's half is
--- the body, the engine's combat flag and the turn (docs/design/death-and-reaction.md S9).
---@param reactors table|nil {{npcId, text, pool}} in the door's order; an empty `text` is the type
---                declining THAT person, which is not the same as nobody being eligible
---@return boolean spoke
---@return string|nil 'retry' when a later window could answer it: a body still fighting, or mid-turn
function Reactions.Deliver(entry, name, payload, audience, reactors)
    -- SAY WHY IT DECLINED. Every return here is ordinary, and between them they are the reason
    -- nothing speaks -- but from a log a group that reached Deliver and one that never got there
    -- look identical. Traced, file-only; DeliverGroup prints the final word.
    local function no(why, retry)
        Log.Trace('[NCN][react] ' .. name .. ' -> no reaction: ' .. why)
        return false, retry
    end

    if not (_ok and _EventTurn) then return no('the channel is not wired -- see [NCN][deps]') end
    if type(entry) ~= 'table' then return false end
    if not audience or #audience == 0 then return no('nobody to answer it') end

    -- THE FIRST CANDIDATE WE CAN DRIVE, AND WHO IS NOT MID-FIGHT. The group was released with V's fight
    -- off, so what is left for this side is the case the door cannot see: a body still fighting while
    -- the scene reads calm -- which is worth another window, not a drop.
    --
    -- A follower through `Party.BodyOf`, anybody else by id where they stand (`Bodies.WithNpcId`, a
    -- fresh scan, no handle kept -- hazard 5). Somebody who has walked off since falls through.
    --
    -- ALL THREE REFUSALS FALL THROUGH, including the empty line. The door renders the line PER
    -- CANDIDATE for exactly this reason: an empty one is the type declining to say anything to THAT
    -- person, not a verdict on the event. This check used to sit below the loop, so a hardened
    -- companion ranked first with nothing to say killed the line for the soft companion standing
    -- beside them -- measured 2026-08-26, and it made the whole ranked list pointless.
    local body, npcId, text, pool, to, trigger
    local fighting, busy = false, false
    for _, c in ipairs(reactors or {}) do
        -- The declined line first: it needs no body, and a non-follower's body costs a scan.
        local declined = type(c.text) ~= 'string' or c.text == ''
        local b = nil
        if not declined and type(c.npcId) == 'string' and c.npcId ~= '' then
            b = _Party.BodyOf(c.npcId)
            if not IsDefined(b) then b = _Bodies.WithNpcId(c.npcId) end
            -- A body of ours the sight scan missed: a police officer 20 m off went unanswered (crew run 2026-10-18).
            if not IsDefined(b) then b = _Bodies.OfNpcId(c.npcId) end
        end
        if declined then
            -- No re-render: an empty line IS the answer, never "ask again". Re-deriving it here
            -- would put the wording back in two places.
            Log.Trace('[NCN][react] ' .. name .. ' -> ' .. tostring(c.npcId)
                      .. ' is not somebody who would break off for this')
        elseif not IsDefined(b) then
            Log.Trace('[NCN][react] ' .. name .. ' -> ' .. tostring(c.npcId)
                      .. ' could have said it, but is not in the world right now')
        elseif inCombat(b) then
            fighting = true
            Log.Trace('[NCN][react] ' .. name .. ' -> ' .. tostring(c.npcId)
                      .. ' could have said it, but is still fighting')
        -- ...AND NOT SOMEBODY ON THE FLOOR. A companion V just watched go down is in the audience
        -- and ranks like anyone else, so without this the reaction to a killing can come from a body
        -- that cannot speak. `Downed`, not `Unresponsive`: a defeated companion is conscious, and a
        -- reaction is still the wrong thing to take from them mid-beating.
        elseif (_NCN.ReadCondition(Eid.Of(b)) or {}).downed == true then
            Log.Trace('[NCN][react] ' .. name .. ' -> ' .. tostring(c.npcId)
                      .. ' could have said it, but is on the ground')
        else
            -- Mid-line (a bark after the shot, their own voice still sounding): the next candidate, not a
            -- requeue of the whole group behind one busy mouth (free-to-speak.md).
            local why = notFree(c.npcId, b)
            if why then
                busy = true
                Log.Trace('[NCN][react] ' .. name .. ' -> ' .. tostring(c.npcId)
                          .. ' could have said it, but is not free: ' .. why)
            else
                body, npcId, text, pool, trigger = b, c.npcId, c.text, c.pool, c.trigger
                if type(c.to) == 'string' and c.to ~= '' then to = { npcId = c.to, name = c.toName } end
                break
            end
        end
    end

    if not body then
        return no(('nobody could say it: %d candidate(s), none able%s%s'):format(
                      #(reactors or {}), fighting and ' -- somebody is still fighting' or '',
                      busy and ' -- somebody is mid-line' or ''),
                  (fighting or busy) and 'retry' or nil)
    end

    local spoke, why = Reactions.Fire(body, npcId, text,
                                      { type = name, outcome = (payload or {}).outcome, pool = pool,
                                        phase = (payload or {}).phase, to = to, trigger = trigger })
    return spoke, (why == 'refused') and 'retry' or nil
end

-- -------------------------------------------------------------------------
--- Raise the turn. Separate from Deliver so the log line has one home.
---@param why table|nil { type, outcome, pool, phase, to = {npcId, name} | nil, trigger } -- rides ctx.input
---                into turns.jsonl (R4); `to` = who the line is for, nil = V; `trigger` = "<layer>/<name>"
---@return boolean ok
---@return string|nil 'refused' (the turn channel said no: a scene, mid-turn)
function Reactions.Fire(body, npcId, text, why)
    if not (_ok and _EventTurn) then return false end
    -- SPEECH IS NOBODY'S -- nothing was said to them. runEventTurn sets kind='direction' for that.
    why = why or {}
    local speech = { npcId = npcId, cause = 'reaction', reactType = why.type, reactOutcome = why.outcome,
                     reactPool = why.pool, reactPhase = why.phase, reactTrigger = why.trigger }
    -- The addressee's NAME, as the game master's directed turn sends it; the line itself names them too.
    if why.to and type(why.to.name) == 'string' and why.to.name ~= '' then
        speech.addressee, speech.addresseeId = why.to.name, why.to.npcId
    end
    local ok = _EventTurn(body, text, speech)
    if ok then
        print(('[NCN][react] %s (%s%s)%s: %s'):format(tostring(npcId), tostring(why.pool or '?'),
                                                      why.phase and (', ' .. why.phase) or '',
                                                      why.to and (' -> ' .. tostring(why.to.npcId)) or '', text))
        -- After the turn is committed, as the directed GM turn does: 'told' turns the feet too.
        if why.to and _Facing then
            local toBody = _Bodies.WithNpcId(why.to.npcId)
            if IsDefined(toBody) then
                _Facing.Aim(body, toBody, 'told')
            else
                print('[NCN][react] ' .. tostring(npcId) .. ' cannot face ' .. tostring(why.to.npcId) .. ' -- no body found')
            end
        end
        return true
    end
    return false, 'refused'
end

-- -------------------------------------------------------------------------
--- A group the door's tick released (event-reactions.md §3.5): { reactors = {{npcId, text, pool}},
--- events = {{type, outcome}} }, oldest first. One speaker for the whole group; the trace names every
--- event in it (types de-duplicated, outcomes one per event).
---@return boolean spoke
function Reactions.DeliverGroup(ev)
    if type(ev) ~= 'table' or type(ev.events) ~= 'table' or #ev.events == 0 then
        Log.Trace('[NCN][react] a group arrived with no events -- nothing to answer')
        return false
    end
    local types, outcomes, seen = {}, {}, {}
    for _, e in ipairs(ev.events) do
        local t = tostring(e.type)
        if not seen[t] then seen[t] = true; types[#types + 1] = t end
        outcomes[#outcomes + 1] = tostring(e.outcome)
    end
    local ids = {}
    for _, c in ipairs(ev.reactors or {}) do ids[#ids + 1] = c.npcId end
    local name = table.concat(types, ',')
    -- `leading` = the window's first reaction; otherwise the follow-up for what was merged after it.
    local phase = (ev.leading == false) and 'follow-up' or 'first'
    local spoke, retry = Reactions.Deliver({}, name, { outcome = table.concat(outcomes, ','), phase = phase },
                                           ids, ev.reactors)
    if spoke then return true end
    -- PRINTED, not traced: a group the fight held and nobody then answered is the thing to look for.
    if retry == 'retry' and _NCN then
        local ok, why = _NCN.ReactionRequeue(ev)
        print(('[NCN][react] group of %d event(s) (%s) not answered yet -- %s'):format(
            #ev.events, name, ok and 'held for another try' or ('LOST: ' .. tostring(why))))
    else
        print(('[NCN][react] group of %d event(s) (%s) found nobody to answer it -- see the [react] trace')
              :format(#ev.events, name))
    end
    return false
end

-- WHO IS BEING INTERRUPTED used to be built here (`Reactions.Who`) and read off `Hardness`. Both
-- went with the release path: `turn/Events` now resolves each reader's nerve for the door, which
-- renders the line. Nothing on this side asks who anybody is any more.

return Reactions
