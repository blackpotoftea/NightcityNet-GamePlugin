--[[
turn/ConversationGroup.lua -- who is physically in the live conversation.

Membership comes from committed speech, never turn creation. The record is session-local: body refs
die with the Bodies epoch and entity ids repeat across saves. This module observes the floor; it does
not schedule turns or decide who speaks next. It owns the group's lifetime -- the silence fuse -- and hands
each membership edge to the DLL, which holds the followers in it (docs/design/stance-native.md §3).
]]

local Deps = require('Deps')
local ConversationGroup = {}

local Bodies, Mentions, NCN, Party, Replies, Live
local _groups, _npcGroup, _vGroupId, _lastGroupId = {}, {}, nil, nil
local _nextId, _pending, _clock = 0, {}, 0
local _silence = 8.0

function ConversationGroup.Init(deps)
    deps = deps or {}
    if not Deps.Check('turn/ConversationGroup', deps, {
        Bodies = { 'Ref', 'Get', 'Key' },
        Mentions = { 'BodyForName' },
        NCN = { 'NpcIdOf', 'WriteStanceGroup', 'DropStanceGroup', 'ClearStance', 'CheckCaptionsActive',
                'CheckInputBoxOpen', 'ReadAnyRoomTurn' },
        Party = { 'Is' },
        Replies = { 'Active' },
    }) then return false end
    Bodies, Mentions, NCN, Party, Replies = deps.Bodies, deps.Mentions, deps.NCN, deps.Party, deps.Replies
    Live = deps.Live or function(body) return body ~= nil end
    return true
end

--- The silence fuse: a group nobody has spoken in, or performed for, this long is over. config `stance.silence`.
function ConversationGroup.Configure(cfg)
    local n = type(cfg) == 'table' and tonumber(cfg.silence) or nil
    if n and n > 0 then _silence = n end
end

--- The group as the DLL's stance holds it: who is in it, by eid, and whether V is.
local function publish(group)
    local members = {}
    for npcId, m in pairs(group.members) do
        local eid = Bodies.Key(m.ref)
        if eid then members[#members + 1] = { npcId = npcId, eid = eid, fixed = m.fixed == true } end
    end
    local ok, why = NCN.WriteStanceGroup(group.id, group.vPresent, members)
    if not ok then
        print(('[NCN][stance] group=%s not handed to the DLL: %s'):format(tostring(group.id), tostring(why)))
    end
end

local function member(group, npcId, body, now)
    if type(npcId) ~= 'string' or npcId == '' or not body then return end
    local ownerId = _npcGroup[npcId]
    if ownerId and ownerId ~= group.id and _groups[ownerId] then
        print(('[NCN][conversation] group=%s refused=%s already_group=%s'):format(
            tostring(group.id), npcId, tostring(ownerId)))
        return nil
    end
    local fixed = Party.Is(npcId) ~= true
    local m = group.members[npcId]
    if not m then
        m = { ref = Bodies.Ref(body), fixed = fixed,
              joinedAt = now, lastSpoke = nil }
        group.members[npcId] = m
        _npcGroup[npcId] = group.id
        print(('[NCN][stance] group=%s joined=%s role=%s'):format(
            tostring(group.id), npcId, fixed and 'fixed' or 'follower'))
    elseif m.fixed ~= fixed then
        print(('[NCN][stance] group=%s changed=%s role=%s->%s'):format(
            tostring(group.id), npcId, m.fixed and 'fixed' or 'follower',
            fixed and 'fixed' or 'follower'))
        m.fixed = fixed
    end
    m.ref = Bodies.Ref(body)
    return m
end

local function create(now, vPresent)
    _nextId = _nextId + 1
    local group = { id = _nextId, members = {}, vPresent = vPresent == true, floorNpcId = nil,
                    addresseeIds = {}, lastSpeechAt = now, spoke = {}, met = {} }
    _groups[group.id] = group
    _lastGroupId = group.id
    return group
end

local function ensure(now, groupId, speakerId, toNpcId)
    local group = groupId and _groups[groupId] or nil
    if not group and speakerId and _npcGroup[speakerId] then group = _groups[_npcGroup[speakerId]] end
    if not group and toNpcId and _npcGroup[toNpcId] then group = _groups[_npcGroup[toNpcId]] end
    return group or create(now, false)
end

-- ANONYMOUS IDS ARE NOT DURABLE. `anon_<eid>` is a body, not a person, and eids repeat across
-- saves -- persisting a pair of them files this exchange under somebody else next session.
local function writable(id, speakerId)
    if type(id) ~= 'string' or id == '' or id == 'V' or id == speakerId then return false end
    return id:sub(1, 5) ~= 'anon_'
end

-- TWO NPCS WHO HAVE BOTH SPOKEN, to each other, now know each other. Being in one group is not
-- enough -- V talks to both and they may never exchange a word -- and neither is being spoken AT,
-- which is a resolved name rather than an observed voice.
--
-- ONCE PER GROUP, per pair: the tally is meant to count CONVERSATIONS, and ticking per line would
-- reach `familiarAt` inside a single exchange. Both directions, because the store keys on an ordered
-- pair and one call leaves the other side reading `unreadable`.
--
-- V is skipped: that ladder has its own callers in npc/Actions.lua, driven by actions rather than by
-- speech. Party members meeting by travelling together is a SEPARATE trigger and is not built.
local function noteMet(group, speakerId, addressees)
    if not writable(speakerId, nil) then return end
    local NCN = require('NCNNatives')
    group.spoke[speakerId] = true
    for _, other in ipairs(addressees or {}) do
        -- BOTH SIDES MUST HAVE HELD THE FLOOR. Being addressed is not meeting: the addressee is
        -- resolved from the model's own [TO: name] through a token match on nearby bodies, so a
        -- name it invented could otherwise write a durable edge between two people who never met.
        if writable(other, speakerId) and group.spoke[other] then
            local key = speakerId < other and (speakerId .. '|' .. other) or (other .. '|' .. speakerId)
            if not group.met[key] then
                -- The wrapper never throws -- it returns false for a missing native, a bad argument
                -- and an inner failure alike -- so the RESULT is the only thing that knows.
                local a = NCN.SetFamiliarity(speakerId, other, '')
                local b = NCN.SetFamiliarity(other, speakerId, '')
                if a and b then
                    group.met[key] = true   -- only now: a failed write must be retried, not banked
                    print(('[NCN][conversation] group=%s met=%s<->%s'):format(
                        tostring(group.id), speakerId, other))
                else
                    print(('[NCN][conversation] familiarity write FAILED %s<->%s (%s/%s)'):format(
                        speakerId, other, tostring(a), tostring(b)))
                end
            end
        end
    end
end

function ConversationGroup.NoteAddressee(requestId, index, names)
    if requestId == nil or index == nil or type(names) ~= 'string' or names == '' then return false end
    _pending[tostring(requestId) .. ':' .. tostring(index)] = names
    return true
end

local function takePending(requestId, index)
    local key = tostring(requestId) .. ':' .. tostring(index)
    local names = _pending[key]
    _pending[key] = nil
    return names
end

local function resolved(names, speaker, fallbackId, fallbackBody)
    if names then
        local rows, seen = {}, {}
        for part in names:gmatch('[^,]+') do
            local name = part:match('^%s*(.-)%s*$'):gsub('^[%p]+', ''):gsub('[%p]+$', '')
            if name ~= '' then
                local isV = name:lower() == 'v'
                local body = not isV and Mentions.BodyForName(speaker, name) or nil
                local npcId = isV and 'V' or (Live(body) and (NCN.NpcIdOf(body)) or nil)
                if npcId and npcId ~= '' and not seen[npcId] then
                    seen[npcId] = true
                    rows[#rows + 1] = { npcId = npcId, name = name, body = body }
                else
                    print('[NCN][conversation] addressee unresolved: ' .. name)
                end
            end
        end
        return rows
    end
    if type(fallbackId) == 'string' and fallbackId ~= '' then
        return { { npcId = fallbackId, body = fallbackBody } }
    end
    return { { npcId = 'V' } }
end

function ConversationGroup.NoteNpcSpeech(args)
    args = args or {}
    local names = takePending(args.requestId, args.index)
    if type(args.npcId) ~= 'string' or args.npcId == '' or not args.body then return nil end
    local now = tonumber(args.now) or _clock
    local g = ensure(now, args.groupId, args.npcId, args.toNpcId)
    local speaker = member(g, args.npcId, args.body, now)
    if not speaker then
        print(('[NCN][conversation] group=%s refused speaker=%s'):format(
            tostring(g.id), args.npcId))
        return nil
    end
    speaker.lastSpoke = now
    g.floorNpcId, g.lastSpeechAt, g.addresseeIds = args.npcId, now, {}
    for _, row in ipairs(resolved(names, args.body, args.toNpcId, args.toBody)) do
        local id = row.npcId
        local joined = false
        if id == 'V' then
            if not _vGroupId or _vGroupId == g.id or not _groups[_vGroupId] then
                g.vPresent, _vGroupId, joined = true, g.id, true
            else
                print(('[NCN][conversation] group=%s refused=V already_group=%s'):format(
                    tostring(g.id), tostring(_vGroupId)))
            end
        elseif type(id) == 'string' and id ~= '' and row.body then
            joined = member(g, id, row.body, now) ~= nil
        end
        if joined then g.addresseeIds[#g.addresseeIds + 1] = id end
    end
    noteMet(g, args.npcId, g.addresseeIds)
    publish(g)
    return g.id
end

function ConversationGroup.NoteVSpeech(npcId, body, now)
    if type(npcId) ~= 'string' or npcId == '' or not body then return nil end
    now = tonumber(now) or _clock
    local vGroup = _vGroupId and _groups[_vGroupId] or nil
    local targetGroup = _npcGroup[npcId] and _groups[_npcGroup[npcId]] or nil
    if vGroup and targetGroup and vGroup.id ~= targetGroup.id then
        print(('[NCN][conversation] V refused target=%s already_group=%s v_group=%s'):format(
            npcId, tostring(targetGroup.id), tostring(vGroup.id)))
        return nil
    end
    local g = vGroup or targetGroup or create(now, true)
    if not member(g, npcId, body, now) then return nil end
    g.vPresent, g.floorNpcId, g.addresseeIds = true, 'V', { npcId }
    g.lastSpeechAt = now
    _vGroupId = g.id
    publish(g)
    return g.id
end

function ConversationGroup.Current()
    return (_vGroupId and _groups[_vGroupId]) or (_lastGroupId and _groups[_lastGroupId]) or nil
end
function ConversationGroup.VGroup() return _vGroupId and _groups[_vGroupId] or nil end
function ConversationGroup.Clock() return _clock end

function ConversationGroup.Get(groupId)
    if groupId ~= nil then return _groups[groupId] end
    return ConversationGroup.Current()
end

function ConversationGroup.All()
    local out = {}
    for _, group in pairs(_groups) do out[#out + 1] = group end
    table.sort(out, function(a, b) return a.id < b.id end)
    return out
end

function ConversationGroup.ForNpc(npcId)
    local id = _npcGroup[npcId]
    return id and _groups[id] or nil
end

--- WHO IS IN IT, as ids. For a caller that must act per member rather than per group -- captions are
--- keyed on the speaker (docs/design/overhead-subtitles.md §6d), so "this conversation's captions" is
--- a list of lanes, not one. Sorted, so a caller's log reads the same twice.
function ConversationGroup.MemberIds(groupId)
    local group = groupId and _groups[groupId] or nil
    if not group then return {} end
    local out = {}
    for npcId in pairs(group.members) do out[#out + 1] = npcId end
    table.sort(out)
    return out
end

function ConversationGroup.Resolve(names, speaker)
    return resolved(names, speaker)
end

function ConversationGroup.NoteActivity(groupId)
    local group = groupId and _groups[groupId] or ConversationGroup.Current()
    if not group then return nil end
    group.lastSpeechAt = _clock
    return group.id
end

function ConversationGroup.Remove(npcId, reason, groupId)
    local group = groupId and _groups[groupId] or ConversationGroup.ForNpc(npcId)
    if not (group and group.members[npcId]) then return false end
    group.members[npcId] = nil
    if _npcGroup[npcId] == group.id then _npcGroup[npcId] = nil end
    print(('[NCN][stance] group=%s left=%s reason=%s'):format(
        tostring(group.id), tostring(npcId), tostring(reason or 'removed')))
    publish(group)
    return true
end

function ConversationGroup.Close(groupId, reason)
    local group = groupId and _groups[groupId] or ConversationGroup.Current()
    if not group then return false end
    print(('[NCN][stance] group=%s closed=%s'):format(
        tostring(group.id), tostring(reason or 'closed')))
    for npcId in pairs(group.members) do
        if _npcGroup[npcId] == group.id then _npcGroup[npcId] = nil end
    end
    _groups[group.id] = nil
    NCN.DropStanceGroup(group.id, reason or 'closed')
    if _vGroupId == group.id then _vGroupId = nil end
    if _lastGroupId == group.id then
        _lastGroupId = nil
        for id in pairs(_groups) do if _lastGroupId == nil or id > _lastGroupId then _lastGroupId = id end end
    end
    return true
end

--- Is somebody still performing for this group: a caption up or waiting (one lane per speaker), an NPC-to-NPC
--- exchange running, or -- in V's group -- V's chat box open or a turn generating. A gesture counts as a sentence.
local function active(group)
    if NCN.CheckCaptionsActive(ConversationGroup.MemberIds(group.id)) then return true end
    if Replies.Active('group:' .. tostring(group.id)) then return true end
    if group.id ~= _vGroupId then return false end
    return NCN.CheckInputBoxOpen() == true or (NCN.ReadAnyRoomTurn()) == true
end

function ConversationGroup.Tick(dt)
    _clock = _clock + (tonumber(dt) or 0)
    if next(_groups) == nil then return end
    for _, group in ipairs(ConversationGroup.All()) do
        if active(group) then group.lastSpeechAt = _clock end
        if _clock - (tonumber(group.lastSpeechAt) or 0) > _silence then ConversationGroup.Close(group.id, 'silence') end
    end
end

function ConversationGroup.Reset()
    _groups, _npcGroup, _vGroupId, _lastGroupId, _pending, _clock = {}, {}, nil, nil, {}, 0
    NCN.ClearStance()
end

function ConversationGroup.__reset()
    _groups, _npcGroup, _vGroupId, _lastGroupId, _pending, _nextId, _clock = {}, {}, nil, nil, {}, 0, 0
end

return ConversationGroup
