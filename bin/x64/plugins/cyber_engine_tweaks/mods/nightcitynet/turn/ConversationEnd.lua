--[[
turn/ConversationEnd.lua -- the door onto the native conversation watch (rtti/Natives_Conversation.cpp,
conversation/ConversationWatch). Native decides WHEN a conversation with V is over -- V walked off, a follower fell
silent, the sms pane closed, a time skip -- counts the interaction, queues consolidation, tells the game
master, enters and leaves the conversation's mode, mutes and releases their barks, releases the face and
reads its own config. Lua keeps the way in when it runs a Lua hook (a routine interrupted).
A hang-up calls End(npcId, 'call ended') (phone/Call). docs/modules/conversation-end.md.
]]

local ConversationEnd = {}

local NpcState = require('npc/NpcState')

local NCN   -- the native bridge, required on first use (Init hands tests a fake)
local function bridge()
    NCN = NCN or require('NCNNatives')
    return NCN
end
-- Which state-machine mode a channel is. 'phone' has none: there is no phone mode for the machine to enter.
local MODE_OF = { npc = 'Dialogue', follower = 'Dialogue', sms = 'Sms' }

local _said = {}   -- each distinct failure, said once
local function failed(what, why)
    local line = what .. ': ' .. tostring(why)
    if _said[line] then return end
    _said[line] = true
    print('[NightCityNet] conversation end: ' .. line)
end

--- Tests only: a fake bridge. The game uses the real one above.
function ConversationEnd.Init(d)
    NCN = (d or {}).NCN or NCN
end

local function read()
    local N = bridge()
    if not (N and N.ConvoRead) then failed('read', 'NCN.ConvoRead missing'); return nil end
    local t, why = N.ConvoRead()
    if not t then failed('read', why) end
    return t
end

-- The knobs as native holds them (config "conversation", applied by NCN_Configure). nil = could not ask.
function ConversationEnd.Knobs()
    local t = read()
    return (t and type(t.knobs) == 'table') and t.knobs or nil
end

-- What is being tracked right now: { {id=, name=, kind=, idle=<seconds>}, ... }. nil = could not ask.
function ConversationEnd.Active()
    local t = read()
    return (t and type(t.active) == 'table') and t.active or nil
end

--- Mark a conversation live / refresh its clock, at the START of every turn. Native also puts them in the
--- conversation's mode, refused while downed or fighting; a way in that interrupts a routine runs a Lua
--- hook, so native hands that one back (`mode = 'lua'`).
---   kind: 'npc' | 'follower' | 'sms' | 'phone'; nil keeps it. `eid`: the body to measure and to guard.
function ConversationEnd.Note(npcId, npcName, kind, eid)
    if type(npcId) ~= 'string' or npcId == '' then return end
    local N = bridge()
    if not (N and N.ConvoNote) then failed('note', 'NCN.ConvoNote missing'); return end
    local r, why = N.ConvoNote(npcId, npcName or '', kind or '', eid or '')
    if not r then failed('note', why); return end
    local mode = r.mode == 'lua' and MODE_OF[r.kind or ''] or nil
    if not mode then return end
    local ok, err = pcall(NpcState.Push, npcId, mode, 'talking', { npcId = npcId, name = npcName or '' })
    if not ok then print('[NightCityNet] conversation end: entering ' .. mode .. ' threw -- ' .. tostring(err)) end
end

--- End a conversation NOW. Idempotent: native ends it once, and its `convoEnd` event runs OnEnded.
function ConversationEnd.End(npcId, reason)
    if type(npcId) ~= 'string' or npcId == '' then return end
    local N = bridge()
    if not (N and N.ConvoEnd) then failed('end', 'NCN.ConvoEnd missing'); return end
    local _, why = N.ConvoEnd(npcId, reason or '')
    if why then failed('end', why) end
end

function ConversationEnd.EndKind(kind, reason)
    local N = bridge()
    if not (N and N.ConvoEndKind) then failed('end kind', 'NCN.ConvoEndKind missing'); return 0 end
    local n, why = N.ConvoEndKind(kind, reason or '')
    if not n then failed('end kind', why) end
    return n or 0
end

--- Native's `convoEnd`: everything is done natively (the mode, the face, the barks); this is the console line.
function ConversationEnd.OnEnded(ev)
    local npcId = type(ev) == 'table' and ev.npcId or nil
    if type(npcId) ~= 'string' or npcId == '' then return end
    print(('[NightCityNet] conversation end: %s (%s)'):format(npcId, tostring(ev.reason or '')))
end

--- (value, known): known false = native could not be asked, never "not talking".
function ConversationEnd.IsActive(npcId)
    local live = ConversationEnd.Active()
    if live == nil then return nil, false end
    for _, c in ipairs(live) do
        if c.id == npcId then return true, true end
    end
    return false, true
end

function ConversationEnd.IsKindActive(kind)
    local live = ConversationEnd.Active()
    if live == nil then return nil, false end
    for _, c in ipairs(live) do
        if c.kind == kind then return true, true end
    end
    return false, true
end

return ConversationEnd
