--[[
turn/Reply.lua -- when an NPC's line was aimed at another NPC, that NPC answers: the Lua half.

THE ENGINE IS THE DLL'S (native/src/conversation/Exchange, rtti/Natives_Exchange.cpp): who is in an exchange,
the beats, the cap, the floor, the watchdog, the reopen guard and every close reason. What stays here is what C++
cannot do -- BUILD AND START A TURN (runEventTurn / BuildForPhone are Lua), turn a name or a body into a person
(ConversationGroup, Mentions), aim a head, file a wired opener, and tell FollowUp an exchange closed. Was this file
and turn/Transport.lua. docs/design/npc-exchange-transports.md

SYNCHRONOUS. Every native door answers an OUTCOME: the beat to run now, the opener to file, the closes to announce.
`apply` runs the beat in the same call and reports it (NCN.NoteExchangeBeat), so every caller's (ok, why) is what
it was before the engine moved.

A SIDE is reached through its transport: `body` (somebody in the room -- the DLL keeps their eid and the world it
was read in, and a body from a world we left is `gone` before anything is asked) or `phone` (the far end of a call
or text, the turn built by BuildForPhone; asked every beat whether the story still lets them exist).
--]]

local Reply = {}

local NCN, Groups, ClearSubtitles, Bodies, EventTurn, Where
-- BodyForName is Mentions' name->body resolve; OnCall is Call.IsTurn; BodyForId finds a SPEAKER by npcId, which
-- FromAddressee needs because its event arrives after the turn row is gone.
local BodyForName, OnCall, BodyForId, Aim
-- Record(side, other, text, method): file a wired exchange's opener on the caller as their own line.
local Record
-- The phone transport's collaborators: { OnTurnStart, BuildForPhone, nextId, Known, Reachable }.
local Phone = {}

--- Who wants to know when an exchange closes (phone/FollowUp: the far side acts on the call).
local _onClose = {}

local function log(msg) print('[NightCityNet][reply] ' .. msg) end

--- Injected, never required: this module has to be drivable by a test with no DLL and no game.
--- `EventTurn` is init.lua's runEventTurn -- (body, text, speech) -> ok, requestId.
function Reply.Init(d)
    d = d or {}
    NCN            = d.NCN
    Groups         = d.Groups
    Bodies         = d.Bodies
    ClearSubtitles = d.ClearSubtitles
    BodyForName    = d.BodyForName
    OnCall         = d.OnCall
    BodyForId      = d.BodyForId
    Aim            = d.Aim
    Record         = d.Record
    EventTurn      = d.EventTurn
    Where          = d.Where
    Phone          = d.Phone or {}
end

--- Subscribe to closes. `cb(ev)` gets { key, reason, beat, method, a, b, members = { [npcId] = { transport, name } } }.
--- Under pcall, and the close stands whatever it does.
function Reply.OnClose(cb)
    if type(cb) == 'function' then _onClose[#_onClose + 1] = cb end
end

--- WHO A TURN WAS SAID TO, off its event's `toNpcId` (native echoes it). nil is V: '' is not a person.
local function aimedAt(toNpcId)
    if type(toNpcId) ~= 'string' or toNpcId == '' then return nil end
    return toNpcId
end

--- The group this speaker is in, asked of its owner (turn/ConversationGroup). '' = none, or not wired.
local function groupOf(npcId)
    if not (Groups and Groups.ForNpc) or type(npcId) ~= 'string' or npcId == '' then return '' end
    local g = Groups.ForNpc(npcId)
    return (g and g.id ~= nil) and tostring(g.id) or ''
end

--- The speaker's body this frame, off the event's own `bodyEid` (bodies-by-id.md §6). nil when gone.
local function speakerOf(ev)
    if not (Bodies and Bodies.EventRef) then return nil end
    return Bodies.Get(Bodies.EventRef(ev))
end

local function epochNow() return NCN and NCN.SessionEpoch and NCN.SessionEpoch() or nil end

-- A side as the DLL keeps it. A body side carries its eid and the world it was read in; a phone side is asked
-- whether the person exists at all -- "could not ask" is not "no such person".
local function rowOf(row)
    local transport = row.transport or 'body'
    local out = { npcId = row.npcId, name = row.name, transport = transport }
    local ref = (row.body ~= nil and Bodies) and Bodies.Ref(row.body) or nil
    if ref then out.eid, out.epoch = Bodies.Key(ref), epochNow() end
    if transport == 'body' then
        if ref == nil then out.attachOk, out.attachWhy = false, 'no body' end
    elseif transport == 'phone' then
        if not Phone.Known then
            out.attachOk, out.attachWhy = false, 'not wired'
        else
            local has, known = Phone.Known(row.npcId)
            if not known then out.attachOk, out.attachWhy = false, 'could not read whether ' .. tostring(row.npcId) .. ' exists'
            elseif not has then out.attachOk, out.attachWhy = false, 'no such person' end
        end
    end
    return out
end

local function bodyOfSide(side)
    if not (Bodies and Bodies.FromNative) or type(side.eid) ~= 'string' or side.eid == '' then return nil end
    return Bodies.FromNative(side.eid, side.epoch, epochNow())
end

-- RUN ONE BEAT the DLL handed us. -> ok, requestId | nil, why, stage ('present' = the side is gone, 'turn' = refused)
local function runBeat(beat)
    local side = beat.to or {}
    local speech = {}
    for k, v in pairs(beat.speech or {}) do speech[k] = v end
    -- THEY HEARD IT DOWN THE WIRE, at their own place: the turn's `where` is the speaker's.
    local l = speech.listener
    speech.listener = nil
    if type(l) == 'table' then
        speech.listeners = { { id = l.id, name = l.name, channel = l.channel, place = Where and Where(l.id) or nil } }
    end
    if side.transport == 'phone' then
        -- Asked every beat, not once: the story can kill somebody mid-exchange (Call.lua's rule).
        local has, known = true, true
        if Phone.Known then has, known = Phone.Known(side.npcId) end
        if not known then return nil, 'gone: could not read whether they still exist', 'present' end
        if not has then return nil, 'gone: no such person', 'present' end
        if Phone.Reachable then
            local okR, whyR = Phone.Reachable(side.npcId, side.name)
            if not okR then return nil, 'gone: ' .. tostring(whyR), 'present' end
        end
        -- NEVER V's messenger: no _smsTurns row, no contact slot. A call is silent too -- V is not on this line.
        if not (Phone.BuildForPhone and Phone.nextId and NCN and NCN.StartTurn and NCN.PushUserText) then
            return nil, 'not wired', 'turn'
        end
        local method = (speech.method == 'call') and 'call' or 'sms'
        if method == 'call' then speech.silent = true end
        local here = bodyOfSide(side)
        -- A beat's body, by id, echoed on its events (`echoBody`). Here only: V's own calls keep theirs out.
        local ctx = Phone.BuildForPhone(side.npcId, side.name, method, nil, nil, speech, here, true)
        if not ctx then return nil, 'no context', 'turn' end
        local id = Phone.nextId()
        if not NCN.StartTurn(ctx, id) then return nil, 'the brain refused the turn', 'turn' end
        if Phone.OnTurnStart then Phone.OnTurnStart(here, speech.toNpcId) end
        NCN.PushUserText(id, beat.text)
        return id
    end
    -- REFS ARE THE DLL'S NOW: an eid and the world it was read in, so a save-load answers nil, never freed memory.
    local body = bodyOfSide(side)
    if body == nil then return nil, 'gone', 'present' end
    if not EventTurn then return nil, 'not wired', 'turn' end
    local ok, requestId = EventTurn(body, beat.text, speech)
    if not ok then return nil, (type(requestId) == 'string') and requestId or '', 'turn' end
    return requestId
end

local function announce(closes)
    for _, c in ipairs(closes or {}) do
        local members = {}
        for _, m in ipairs(c.members or {}) do members[m.npcId] = { transport = m.transport, name = m.name } end
        for _, cb in ipairs(_onClose) do
            local ok, err = pcall(cb, { key = c.key, reason = c.reason, beat = c.beat,
                                        method = (c.method ~= '') and c.method or nil,
                                        a = c.a, b = c.b, members = members })
            if not ok then log('a close subscriber threw -- ' .. tostring(err)) end
        end
    end
end

--- DO WHAT THE DLL DECIDED: file the opener, run the beat, announce the closes. -> started, why
local function apply(o)
    if type(o) ~= 'table' then return false, 'no answer' end
    announce(o.closes)
    if type(o.file) == 'table' then
        if Record then
            local okR, errR = pcall(Record, o.file.side, o.file.other, o.file.text, o.file.method)
            if not okR then log(('the opener could not be filed on %s -- %s'):format(tostring(o.file.side.npcId), tostring(errR))) end
        else
            log(('the opener is not filed on %s -- no Record wired'):format(tostring(o.file.side.npcId)))
        end
    end
    if type(o.beat) ~= 'table' then return o.started == true, o.why end
    local id, why, stage = runBeat(o.beat)
    local r = NCN.NoteExchangeBeat(o.beat.key, o.beat.serial, id ~= nil, id, why, stage)
    announce(r.closes)
    return r.started == true, r.why
end

--- Applied from data/config.json `conversation`. Returns what took effect.
function Reply.Configure(tbl)
    local n = (type(tbl) == 'table' and type(tbl.npc_reply_max_beats) == 'number' and tbl.npc_reply_max_beats > 0)
              and math.floor(tbl.npc_reply_max_beats) or 0
    return NCN and NCN.WriteExchangeCap(n) or n
end

--- OPEN AN EXCHANGE FROM A REPLY THAT ADDRESSED SOMEBODY. `to` is a LIST: [TO: A, B] is expressible, every resolved
--- person joins and one receives the floor. NOT Reply.Open: `from` has already spoken, and `text` is what they said.
--- A row may name its transport (`transport = 'phone'`); `method` then says which wire ('sms' | 'call').
---@return boolean ok, string keyOrWhy
function Reply.OpenFrom(from, to, text, groupId, sourceRequestId, method)
    if type(to) ~= 'table' or #to == 0 then return false, 'no addressee' end
    if type(from) ~= 'table' or type(to[1]) ~= 'table' then return false, 'bad args' end
    if not NCN then return false, 'not wired' end
    local rows = {}
    for _, row in ipairs(to) do
        if type(row) == 'table' then rows[#rows + 1] = rowOf(row) end
    end
    local o = NCN.OpenExchangeFrom(rowOf(from), rows, text, groupId, sourceRequestId, method)
    -- A refused answer still filed its opener on a wire and closed the exchange: both are owed.
    if not o.started then apply(o); return false, o.why end
    local key = o.key
    -- HELD IS NOT REFUSED: no beat means it is parked on the speaker's audio, and that is an open exchange.
    local hadBeat = type(o.beat) == 'table'
    local spoke = apply(o)
    if hadBeat and not spoke then return false, 'turn refused' end
    return true, key
end

--- A REPLY FINISHED AIMED AT SOMEBODY: open an exchange so they answer. `ev` is the `done` event; `addressee` is the
--- model's last [TO:], resolved HERE because only Lua can turn a name into a body.
---@param resolve fun(speaker, name):body,string|nil
---@return boolean opened, string why
function Reply.FromDone(ev, resolve)
    resolve = resolve or BodyForName
    local to = ev and ev.addressee
    if type(to) ~= 'string' or to == '' then return false, 'aimed at V' end
    -- [TO: V] IS AIMED AT V, not at a missing bystander.
    if to:lower() == 'v' then return false, 'aimed at V' end
    if not NCN or (not resolve and not (Groups and Groups.Resolve)) then return false, 'not wired' end
    -- A BEAT, NOT AN OPENING: OnTurnDone owns the continuation and has already run on this event. When it CLOSED the
    -- pair, opening here again would defeat the cap (21 turns against a cap of 5, measured).
    if aimedAt(ev.toNpcId) then return false, 'a beat, not an opening' end
    -- NOBODY IS STANDING THERE ON A CALL.
    if OnCall and OnCall(ev.requestId) then return false, 'on a call' end

    local speaker   = speakerOf(ev)
    local speakerId = ev.npcId
    if not IsDefined(speaker) then return false, 'speaker gone' end
    if type(speakerId) ~= 'string' or speakerId == '' then return false, 'speaker has no id' end

    local spoken = ev.fullText
    if type(spoken) ~= 'string' or spoken:gsub('%s+', '') == '' then return false, 'nothing said' end

    local addressed = {}
    -- THE PERSON THE DIRECTION NAMED, by id: their name may not be how the speaker's room shows them.
    local byId = (type(ev.addresseeId) == 'string' and ev.addresseeId ~= '' and BodyForId) and BodyForId(ev.addresseeId) or nil
    if IsDefined(byId) then
        addressed[1] = { npcId = ev.addresseeId, name = to, body = byId }
    elseif Groups and Groups.Resolve then
        for _, row in ipairs(Groups.Resolve(to, speaker) or {}) do
            addressed[#addressed + 1] = { npcId = row.npcId, name = row.name, body = row.body }
        end
    else
        local body, name = resolve(speaker, to)
        if IsDefined(body) then
            local toId = NCN.DurableIdOf and NCN.DurableIdOf(body) or nil
            if type(toId) == 'string' and toId ~= '' then
                addressed[1] = { npcId = toId, name = name, body = body }
            end
        end
    end
    if #addressed == 0 then
        log('"' .. to .. '" is not standing here -- nobody to answer')
        return false, 'not here'
    end

    return Reply.OpenFrom({ npcId = speakerId, name = ev.npc, body = speaker },
                          addressed, spoken, groupOf(speakerId), ev.requestId)
end

--- THE CLASSIFIER ANSWERED, seconds after the turn ended: open an exchange for whoever it named. Not keyed on the turn
--- -- it is gone -- so the event carries the speaker's id, name and line, and their BODY is looked up by npcId.
---@return boolean opened, string why
function Reply.FromAddressee(ev, resolve, find)
    resolve = resolve or BodyForName
    find    = find    or BodyForId
    if type(ev) ~= 'table' then return false, 'no event' end
    -- Only an answer that NAMED somebody opens anything; `declined` is the correct answer most of the time.
    if tostring(ev.outcome or '') ~= 'named' then return false, tostring(ev.outcome or 'no outcome') end

    local to = tostring(ev.to or '')
    local speakerId = tostring(ev.npcId or '')
    local spoken = tostring(ev.said or '')
    if to == '' then return false, 'named nobody' end
    if speakerId == '' then return false, 'no speaker id' end
    if spoken:gsub('%s+', '') == '' then return false, 'nothing said' end
    if to:lower() == 'v' then return false, 'aimed at V' end
    if Reply.ActiveForNpc(speakerId) then return false, 'speaker already in an exchange' end
    if not (NCN and resolve and find) then return false, 'not wired' end

    local speaker = find(speakerId)
    if not IsDefined(speaker) then return false, 'speaker gone' end

    local body, name = resolve(speaker, to)
    if not IsDefined(body) then
        log('"' .. to .. '" is not standing here -- nobody to answer')
        return false, 'not here'
    end
    local toId = NCN.DurableIdOf and NCN.DurableIdOf(body) or nil
    if type(toId) ~= 'string' or toId == '' then return false, 'addressee has no durable id' end
    if toId == speakerId then return false, 'same person' end

    -- THE HEAD, FROM THE BODY WE JUST RESOLVED -- never by name (a stranger's label carries commas). Aimed even when
    -- the open below is refused: looking at somebody is right whether or not they answer.
    if Aim then
        local okAim, aimed, _, why = pcall(Aim, speaker, body)
        if not okAim then log(('the aim at "%s" THREW: %s'):format(to, tostring(aimed)))
        elseif not aimed then log(('head not aimed at "%s" -- %s'):format(to, tostring(why))) end
    end

    -- The pair that just closed does not reopen: the answer for the closing beat lands seconds late.
    local closed = NCN.ReadExchangeClosed(speakerId, toId)
    if closed then
        log(('"%s" just closed (%s) -- not reopening it %0.1fs later')
            :format(tostring(closed.key), tostring(closed.reason), tonumber(closed.age) or 0.0))
        return false, 'just closed'
    end

    return Reply.OpenFrom({ npcId = speakerId, name = tostring(ev.npc or speakerId), body = speaker },
                          { { npcId = toId, name = name, body = body } },
                          spoken)
end

--- CUT AN EXCHANGE OFF MID-BEAT: its in-flight turn is cancelled first, then it closes.
---@return boolean stopped
function Reply.Interrupt(reason, groupId)
    if not NCN then return false end
    local o = NCN.InterruptExchange(tostring(reason), groupId)
    -- BY MEMBER, not by group: a caption lane is one speaker's.
    if groupId ~= nil and ClearSubtitles and Groups and Groups.MemberIds then
        ClearSubtitles(Groups.MemberIds(groupId))
    end
    announce(o.closes)
    return o.started == true
end

--- OPEN AN EXCHANGE AND SPEAK THE FIRST LINE: `text` is a STAGE DIRECTION to A (the GM's scene, the Talk panel).
--- `a` and `b` are { body =, npcId =, name = }; the ids are derived once, at the edge.
---@return boolean ok, string why
function Reply.Open(a, b, text)
    if type(a) ~= 'table' or type(b) ~= 'table' then return false, 'bad args' end
    if not NCN then return false, 'not wired' end
    local o = NCN.OpenExchange(rowOf(a), rowOf(b), text)
    if not o.started then return false, o.why end
    local key = o.key
    local spoke, why = apply(o)
    if not spoke then return false, why end
    log(('opened %s -> %s: %s'):format(tostring(a.npcId), tostring(b.npcId), tostring(text)))
    return true, key
end

--- THE SPOKEN HALF, from the subtitle event (done.fullText still carries [NARRATION]); only a turn aimed at somebody.
function Reply.NoteSpoken(requestId, text, toNpcId)
    if requestId == nil or type(text) ~= 'string' or text == '' or not aimedAt(toNpcId) or not NCN then return end
    NCN.NoteExchangeSpoken(requestId, text, toNpcId)
end

--- WHAT SCOPE THIS TURN'S CAPTIONS BELONG TO: the exchange key, stable across beats, so beat 2 appends.
function Reply.ScopeFor(requestId, toNpcId, fromNpcId)
    if not NCN or not aimedAt(toNpcId) or fromNpcId == nil or fromNpcId == '' then return nil end
    local key = NCN.ReadExchangeScope(requestId, toNpcId, fromNpcId, groupOf(fromNpcId))
    return (key ~= '') and key or nil
end

--- WHICH BODY IS THIS npcId WEARING, if they are in an exchange right now? The DLL's eid is the only answer for the
--- crowd bodies this is mostly about (they carry no npcId in the scan). nil on the phone, or from a world we left.
function Reply.BodyOf(npcId)
    if type(npcId) ~= 'string' or npcId == '' or not NCN then return nil end
    local b = NCN.ReadExchangeBody(npcId)
    if not b then return nil end
    return bodyOfSide(b)
end

function Reply.Close(key, reason)
    if not NCN then return false end
    local o = NCN.CloseExchange(key, reason)
    announce(o.closes)
    return o.started == true
end

--- [ACTION: EndConversation] on a beat: the exchange closes after this line. Fires from the action event, which
--- lands before done; false when the turn is not a beat of any exchange.
---@return boolean claimed
function Reply.OnAction(requestId, actionStr, toNpcId, fromNpcId)
    if actionStr ~= 'endconversation' or not NCN or not aimedAt(toNpcId) then return false end
    if fromNpcId == nil or fromNpcId == '' then return false end
    return NCN.NoteExchangeAction(requestId, actionStr, toNpcId, fromNpcId, groupOf(fromNpcId))
end

--- A TURN FINISHED: start the addressee's, or close and say which gate stopped it. Called BEFORE the turn's row is
--- released, which still answers the speaker's body.
---@return boolean started
function Reply.OnTurnDone(event)
    -- THE FAST PATH IS V'S CONVERSATION, and it must be untouched.
    if not NCN or type(event) ~= 'table' or not aimedAt(event.toNpcId) then return false end
    local from = event.npcId
    if from == nil or from == '' then return false end
    -- Who the line named, resolved through their group -- only for somebody in an exchange, the only case it is read.
    local candidates = {}
    if type(event.addressee) == 'string' and event.addressee ~= '' and Groups and Groups.Resolve
       and Reply.ActiveForNpc(from) then
        for _, row in ipairs(Groups.Resolve(event.addressee, speakerOf(event)) or {}) do
            candidates[#candidates + 1] = rowOf({ npcId = row.npcId, name = row.name, body = row.body })
        end
    end
    local o = NCN.NoteExchangeDone(event.requestId, event.toNpcId, from, groupOf(from), event.fullText, candidates)
    return (apply(o))
end

--- THE FLOOR IS FREE: release the beat parked on this speaker's audio.
---@return boolean started
function Reply.OnAudioDone(event)
    local npcId = type(event) == 'table' and event.npcId or event
    local requestId = type(event) == 'table' and event.requestId or nil
    if npcId == nil or npcId == '' or not NCN then return false end
    return (apply(NCN.NoteExchangeAudio(npcId, requestId)))
end

--- WATCHDOG, never the driver: a cancelled beat emits no edge. Off dt, so a paused game expires nothing.
function Reply.Tick(dt)
    if not NCN then return end
    announce(NCN.TickExchange(tonumber(dt) or 0).closes)
end

--- The live exchange, or nil. The panel and any future can[] entry read this.
function Reply.Active(wantedKey)
    if not NCN then return nil end
    local r = NCN.ReadExchange(wantedKey)
    return r and r.active or nil
end

function Reply.All()
    if not NCN then return {} end
    local r = NCN.ReadExchange(nil)
    return r and r.all or {}
end

function Reply.ActiveForNpc(npcId)
    return NCN ~= nil and NCN.CheckInExchange(npcId) == true
end

function Reply.LastClose()
    if not NCN then return nil end
    local r = NCN.ReadExchange(nil)
    return r and r.lastClose or nil
end

--- The other side of `npcId`'s last closed exchange, or nil; `maxAgeS` bounds how old it may be.
function Reply.LastPartnerOf(npcId, maxAgeS)
    return Reply.RecentPartnersOf(npcId, maxAgeS)[1]
end

--- Everyone `npcId` reached on the wire recently, newest first; `maxAgeS` bounds how old.
function Reply.RecentPartnersOf(npcId, maxAgeS)
    if not NCN then return {} end
    return NCN.ReadExchangePartners(npcId, maxAgeS)
end

--- Drop everything. Called from Lifecycle's deactivate -- a tidy-up: the DLL's bodies die with the epoch anyway.
function Reply.Clear()
    if NCN then NCN.ClearExchanges() end
end

--- Tests only.
function Reply.__reset()
    _onClose = {}
end

return Reply
