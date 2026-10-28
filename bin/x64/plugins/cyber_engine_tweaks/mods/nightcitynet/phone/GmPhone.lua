--[[
phone/GmPhone.lua -- the game master's remote acts: somebody who is not here texts or rings V.

docs/design/gm-event-cue.md §5. Native picked the act and checked it against can[]; this re-checks the
phone, which can change between the digest and the answer, and runs it. The words are always the
NPC's own -- a phone turn with a stage direction, as Speak is an in-person one.

A TEXT LANDS AT ONCE through the phone door, not after a typing beat: an unprompted text has no message
from V to have started one (2026-10-03: the text never arrived). The turn already filed it as their line.
]]

local GmPhone = {}

local D = {}
local _texts = {}   -- requestId -> { contactId, tag }: a commissioned text, delivered on its `done`

--- deps: NCN, Phone, Call, nextId, gameTime
function GmPhone.Init(deps) D = deps or {} end

-- THE DIRECTION SAYS WHY, not just the topic. Handed only "about where the hell are you", the turn
-- texted the topic back, with the reason one memory among many (2026-10-03). `why` is the cue's line
-- in their own voice ("V told you to wait ... you gave up"); nil when no cue woke this.
local function direction(act, about, why)
    local doing = (act == 'Call') and 'you are calling V' or 'you want to text V'
    if why and why ~= '' then
        return ('(%s Now %s about it -- %s. Say it your own way.)'):format(why, doing, about)
    end
    return ('(%s about %s)'):format(act == 'Call' and 'you are calling V' or 'something makes you want to text V', about)
end

-- A phone turn whose reply is the text; delivered on its `done`. Nil and why when it could not start.
local function startText(npcId, cid, name, tag, said)
    local ctx = D.NCN.BuildPhoneContext(npcId, name, 'sms', nil, nil, { kind = 'direction', cause = 'gm', gm = tag })
    if not ctx then return nil, 'no phone context for them' end
    -- Reach Out is kept off this turn's menu by the brain (ResolveAvailableActions, on the
    -- `gm` act): the reply is the message. BuildPhoneContext hands back encoded JSON, so not filtered here.
    local id = D.nextId()
    if not D.NCN.StartTurn(ctx, id) then return nil, 'the brain refused the turn' end
    _texts[id] = { contactId = cid, tag = tag }
    D.NCN.PushUserText(id, said)
    return id
end

-- V let it ring out: the call's want is settled, and they text instead, saying they tried.
local function missed(npcId, name, about, tag)
    D.NCN.GmResolve(npcId, 'Call', 'overtaken')
    local cid = D.Phone.Contact(npcId, { claim = false, thread = true })
    if not cid then
        print('[NightCityNet][gm] ' .. npcId .. ': V missed the call, and no thread to text it in')
        return
    end
    local textTag = { npcId = npcId, act = 'Text', topic = tag.topic, atGame = tag.atGame }
    local id, why = startText(npcId, cid, name, textTag,
        ('(You just called V about %s and they did not pick up. Text them instead -- say you tried to call. Say it your own way.)'):format(about))
    print('[NightCityNet][gm] ' .. npcId .. ': V missed the call -- '
          .. (id and ('texting instead (turn ' .. id .. ')') or ('no text either: ' .. tostring(why))))
end

---@param why string|nil the cue's line, when a cue woke this ask
---@return boolean started
function GmPhone.Dispatch(act, npcId, topic, why)
    local tag = { npcId = npcId, act = act, topic = topic, atGame = (D.gameTime and D.gameTime()) or 0 }
    local function drop(why)
        print('[NightCityNet][gm] ' .. act .. ' from ' .. npcId .. ' dropped -- ' .. why)
        D.NCN.GmResolve(npcId, act, 'overtaken')
        return false
    end
    -- The game master never mints a number: somebody V cannot reach stays unreached.
    local cid, name = D.Phone.Contact(npcId, { claim = false, thread = act ~= 'Call' })
    if not cid then return drop(tostring(name)) end
    local about = (topic ~= '' and topic or 'what happened')

    if act == 'Call' then
        local opts = { opening = direction('Call', about, why), gm = tag,
                       onMissed = function() missed(npcId, name, about, tag) end }
        if not D.Call.Ring(cid, 'npc', opts) then return drop('the phone would not ring') end
        print('[NightCityNet][gm] ' .. npcId .. ' rings V about ' .. about)
        return true
    end

    local id, failed = startText(npcId, cid, name, tag, direction('Text', about, why))
    if not id then return drop(failed) end
    print('[NightCityNet][gm] ' .. npcId .. ' texts V about ' .. about .. ' (turn ' .. id .. ')')
    return true
end

--- A turn's `done`. True when it was a commissioned text -- delivered, or said why not.
function GmPhone.OnDone(ev)
    local row = type(ev) == 'table' and _texts[ev.requestId] or nil
    if not row then return false end
    _texts[ev.requestId] = nil
    local text = tostring(ev.fullText or '')
    local sent, why = false, 'empty reply'
    if text ~= '' then
        sent, why = D.Phone.Text(row.tag.npcId, text, { contactId = row.contactId, file = false })
    end
    if sent then
        -- DELIVERED, so charged: the want is `yes` only now, not at the first sentence of a text that may
        -- never land. Its topic is used up, as a Speak's first subtitle uses one up.
        D.NCN.GmResolve(row.tag.npcId, 'Text', 'yes')
        D.NCN.GmSpoken(row.tag.topic, ev.npc or row.tag.npcId, row.tag.atGame)
    else
        print('[NightCityNet][gm] text from ' .. row.tag.npcId .. ' did not land (' .. tostring(why) .. ')')
    end
    return true
end

--- A turn that failed. True when it was ours; the brain has already settled the want.
function GmPhone.OnError(requestId)
    if _texts[requestId] == nil then return false end
    _texts[requestId] = nil
    return true
end

return GmPhone
