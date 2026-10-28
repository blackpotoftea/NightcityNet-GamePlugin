--[[
phone/FollowUp.lua -- after an NPC-to-NPC exchange, the far side decides what to do about V.

Reika phones Mika about a job for V. A little later Mika gets one turn of his own with that call in
memory, and may call V, text V, or share his number -- the phone verbs that already reach V's phone.
Nothing else is new: a bodiless turn with a stage direction, scheduled off Reply's close.
docs/design/npc-exchange-transports.md §4
]]

local FollowUp = {}

local Reply, BuildForPhone, NCN, nextId, Cron, Busy
local EventTurn, BodyForId   -- the caller's report-back: a turn in the room, on their body
local VPlace                 -- where V is, as prose ("Jig-Jig Street, in Japantown"); absent = unsaid

--- Real seconds between the close and the turn: the call has to feel over before they act on it.
local DELAY_SEC = 20
--- The caller reports back sooner: V is standing there waiting to hear how it went.
local CALLER_DELAY_SEC = 3
--- Their last line on the wire may still be sounding: asked again this often, this many times.
local CALLER_RETRY_SEC, CALLER_RETRIES = 3, 5
--- The refusals that pass on their own (free-to-speak.md); anything else is final.
local PASSING = { ['still speaking'] = true, ['mid-turn already'] = true, ['saying a game line'] = true,
                  ['a scripted conversation is playing'] = true }
--- npcId -> true while a caller's report-back is scheduled or waiting: one chain per caller.
local _reporting = {}

--- npcId -> true while a follow-up is scheduled: one per person at a time.
local _pending = {}
--- npcId -> caller name: a pin shared while their follow-up was still pending.
local _pinFrom = {}

local function log(m) print('[NightCityNet][followup] ' .. m) end

-- "If nothing does, do nothing" read as permission to sit tight: Sora, told to come and sent the
-- pin, answered None 0/3 on her exact prompt; this wording came over 3/3 (2026-09-18). V's place is
-- stated when known: Brynn waited for a pin that could not arrive (2026-09-19).
local function vPlaceLine()
    local okP, place = pcall(function() return VPlace and VPlace() end)
    if okP and type(place) == 'string' and place ~= '' then return ' V is at ' .. place .. '.' end
    return ''
end

local function direction(callerName, method)
    return ('(Your %s with %s just ended.%s If anything in it concerns V -- a job, a favour, a number, '
            .. 'a place to be -- act on it now: come over in person, call, text, or share your number. '
            .. 'Say in one line what you are doing, or why you are not.)')
        :format(method == 'call' and 'call' or 'exchange of texts', callerName, vPlaceLine())
end

local function pinDirection(callerName)
    return ('(%s just sent you a pin.%s Act on it now: come over in person, call, or text. '
            .. 'Say in one line what you are doing, or why you are not.)'):format(callerName, vPlaceLine())
end

--- The turn itself: bodiless, silent, with the phone verbs on offer (no listeners, so nothing is
--- withheld as wired). What lands in V's phone comes from the ACTION the model takes, not the reply.
---@return boolean started, number|nil requestId
function FollowUp.Run(npcId, name, callerName, method, text)
    _pending[npcId] = nil
    -- A pin shared while this follow-up was pending folds into it: the decision reads the pin.
    if text == nil and _pinFrom[npcId] then text = pinDirection(_pinFrom[npcId]) end
    _pinFrom[npcId] = nil
    if not (BuildForPhone and NCN and NCN.StartTurn and NCN.PushUserText and nextId) then
        log('not wired -- no follow-up for ' .. tostring(npcId)); return false
    end
    if Busy and Busy(npcId) then log(tostring(name) .. ' is mid-turn -- no follow-up'); return false end
    local ctx = BuildForPhone(npcId, name, 'sms', nil, nil, { kind = 'direction' }, nil)
    if not ctx then log('no context for ' .. tostring(npcId)); return false end
    local id = nextId()
    if not NCN.StartTurn(ctx, id) then log('the brain refused ' .. tostring(name) .. "'s follow-up"); return false end
    NCN.PushUserText(id, text or direction(callerName, method))
    log(('%s decides what to do about V (after a %s with %s)'):format(tostring(name), method, callerName))
    return true, id
end

--- THE PIN WENT TO THEM. The caller shared location right after an exchange with this person, so
--- they get a decision turn with the pin in hand rather than V's map getting a mark nobody reads.
---@return boolean scheduled, string|nil why
function FollowUp.OnPinShared(npcId, name, callerName, method)
    if type(npcId) ~= 'string' or npcId == '' then return false, 'no npcId' end
    if not Cron then return false, 'no clock' end
    -- The report-back that shares the pin lands inside the far side's 20 s wait: fold, never refuse.
    if _pending[npcId] then
        _pinFrom[npcId] = callerName
        log(('%s\'s pin folds into %s\'s pending follow-up'):format(tostring(callerName), tostring(name)))
        return true
    end
    _pending[npcId] = true
    local m = (method == 'call') and 'call' or 'sms'
    Cron.After(CALLER_DELAY_SEC, function() FollowUp.Run(npcId, name, callerName, m, pinDirection(callerName)) end)
    log(('%s will get %s\'s pin'):format(tostring(name), tostring(callerName)))
    return true
end

--- THE CALLER REPORTS BACK. V asked for the call and is standing there: a turn on the caller's
--- body, in the room, with what was said on the wire in their memory -- and the verbs that hand V
--- a number on the menu. What they promised on the phone gets done here, or refused out loud.
---@return boolean started
function FollowUp.ReportBack(npcId, name, friendName, method, tries)
    _reporting[npcId] = nil   -- set again below only while it waits
    if not (EventTurn and BodyForId) then log('not wired -- ' .. tostring(name) .. ' cannot report back'); return false end
    local body = BodyForId(npcId)
    if not IsDefined(body) then log(tostring(name) .. ' has no body near V -- no report-back'); return false end
    local ok, why = EventTurn(body,
        ('(Your %s with %s just ended. Tell V how it went, and do what you said you would -- hand over '
         .. 'a number, pass on an answer, or say why not.)'):format(method == 'call' and 'call' or 'texting', friendName),
        { kind = 'direction', npcId = npcId })
    if not ok then
        tries = tries or 0
        if PASSING[why] and Cron and tries < CALLER_RETRIES then
            log(tostring(name) .. "'s report-back waits -- " .. tostring(why))
            _reporting[npcId] = true
            Cron.After(CALLER_RETRY_SEC, function() FollowUp.ReportBack(npcId, name, friendName, method, tries + 1) end)
            return false
        end
        log(tostring(name) .. "'s report-back was refused -- " .. tostring(why))
        return false
    end
    log(('%s reports back to V (after a %s with %s)'):format(tostring(name), method, friendName))
    return true
end

--- A wired exchange closed: every phone side but the caller gets a follow-up, and the caller reports
--- back to V -- unless nothing was said (beat 0) or somebody was gone.
---@return boolean scheduled
function FollowUp.OnExchangeClosed(ev)
    if type(ev) ~= 'table' or type(ev.method) ~= 'string' or ev.method == '' then return false end
    if (ev.beat or 0) < 1 then return false end
    if tostring(ev.reason or ''):find('^gone') then return false end
    if not Cron then log('no clock -- no follow-up'); return false end
    local caller = ev.members and ev.members[ev.a]
    local callerName = (caller and caller.name) or tostring(ev.a or 'somebody')
    local n = 0
    if caller then
        local friend = ev.members[ev.b]
        local friendName = (friend and friend.name) or tostring(ev.b or 'them')
        local a, cn, m = ev.a, callerName, ev.method
        if _reporting[a] then
            log(tostring(cn) .. ' already has a report-back coming')
        else
            _reporting[a] = true
            Cron.After(CALLER_DELAY_SEC, function() FollowUp.ReportBack(a, cn, friendName, m) end)
            n = n + 1
        end
    end
    for npcId, side in pairs(ev.members or {}) do
        if side.transport == 'phone' and npcId ~= ev.a then
            if _pending[npcId] then
                log(tostring(side.name) .. ' already has a follow-up coming')
            else
                _pending[npcId] = true
                local name, method = side.name, ev.method
                Cron.After(DELAY_SEC, function() FollowUp.Run(npcId, name, callerName, method) end)
                n = n + 1
            end
        end
    end
    return n > 0
end

function FollowUp.Init(d)
    d = d or {}
    Reply         = d.Reply
    BuildForPhone = d.BuildForPhone
    NCN           = d.NCN
    nextId        = d.nextId
    Cron          = d.Cron
    Busy          = d.Busy   -- NCN.LiveTurnFor; absent = never busy
    EventTurn     = d.EventTurn   -- runEventTurn; absent = no report-back
    BodyForId     = d.BodyForId   -- Bodies.WithNpcId; absent = no report-back
    VPlace        = d.VPlace      -- () -> where V is, or ''; absent = the direction names no place
    _pending = {}
    _pinFrom = {}
    _reporting = {}
    if Reply and Reply.OnClose then Reply.OnClose(FollowUp.OnExchangeClosed) end
end

--- Tests only.
function FollowUp.__reset() _pending = {}; _pinFrom = {}; _reporting = {} end

return FollowUp
