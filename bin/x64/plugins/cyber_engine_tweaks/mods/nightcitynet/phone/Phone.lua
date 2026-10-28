--[[
phone/Phone.lua -- the one door for "somebody texts V" (docs/design/sms-door.md).

Native decides and remembers (NCN.PhonePlanText, the co-saved rows, the reply wait); this does the
journal writes the plan names. Callers say only what to send and whether a number may be minted for it.
The tell and the "they sent V a text" event stay with the caller: they are about whoever ACTED, which
can be somebody other than the sender.
]]

local Phone = {}

local D = {}
local PHOTO_WAIT_SEC = 60   -- the store's scan lands in about a second
-- screenshot path -> { fileAs, name }: a parked picture's caption, filed when reds says it landed.
local _photoFile = {}

--- deps: NCN, Reds
function Phone.Init(deps) D = deps or {} end

--- Session boundary: a parked picture belongs to the world it was taken in.
function Phone.Reset() _photoFile = {} end

local function nameOr(name, fallback)
    return (type(name) == 'string' and name ~= '') and name or fallback
end

-- The native plan, plus the one route only reds can answer: a journal contact whose id IS the npcId
-- (`contacts/panam`). The roster leaves some out (phone.no_reply, a contact not yet Active), and a plan
-- that would mint or refuse for one of them is how a second Panam appears.
local function planFor(ask)
    local plan = D.NCN.PhonePlanText(ask)
    local wouldMint = plan.ok and (tonumber(plan.claimSlot) or -1) >= 0
    if (wouldMint or not plan.ok) and (ask.contactId or '') == '' and type(ask.npcId) == 'string'
       and ask.npcId ~= '' and D.NCN.ReadContactName(ask.npcId) ~= '' then
        ask.contactId = ask.npcId
        plan = D.NCN.PhonePlanText(ask)
    end
    return plan
end

-- Handing V a contact card is telling V that name, so the name is disclosed with the mint.
local function mint(npcId, cid, name, ent)
    if not require('NCNNatives').DiscloseName(npcId, ent) then
        print('[NightCityNet][phone] ' .. npcId .. "'s name was not disclosed with the contact card")
    end
    return D.NCN.ClaimContact(cid, npcId, name)
end

-- The contact a plan named: minted when it said so, armed when it already existed. -> name | nil, why
local function settle(plan, npcId, opts)
    local cid = plan.contactId
    if (tonumber(plan.claimSlot) or -1) >= 0 then
        local name = nameOr(opts.name, npcId)
        if not mint(npcId, cid, name, opts.ent) then return nil, 'the contact slot would not take the name' end
        return name, nil, true
    end
    -- Their contact exists; the NCN thread under it is ours and has to be armed once.
    if not opts.reply then D.NCN.ArmCompose(cid) end
    return nameOr(D.NCN.ReadContactName(cid), nameOr(opts.name, npcId)), nil, false
end

--- The contact V has for them, minted when `opts.claim`. opts: claim, name, ent, thread (also refuse
--- a contact with no NCN thread -- for a caller about to spend a turn on a text).
---@return string|nil contactId
---@return string name_or_why
---@return boolean minted
function Phone.Contact(npcId, opts)
    opts = opts or {}
    local plan = planFor({ npcId = npcId, claim = opts.claim == true, file = false })
    if not plan.ok then return nil, tostring(plan.why) end
    local name, why, minted = settle(plan, npcId, opts)
    if not name then return nil, why end
    if opts.thread and not D.NCN.CheckTextThread(plan.contactId) then
        return nil, ('%s (%s) has no NCN thread baked'):format(name, plan.contactId)
    end
    return plan.contactId, name, minted
end

--- `npcId` texts V. opts: claim (may mint a number), reply (answers V's own text: after the typing beat),
--- photo (a screenshot path), file (default true: file it as their line), contactId (V's thread), name, ent.
---@return boolean sent
---@return string|nil why
---@return string|nil contactId
---@return string|nil name
function Phone.Text(npcId, text, opts)
    opts = opts or {}
    text = tostring(text or '')
    local photo = (type(opts.photo) == 'string' and opts.photo ~= '') and opts.photo or nil
    -- A picture needs its line too: reds reads an empty text as "bind an existing slot", not "send".
    if text == '' then return false, photo and 'a picture needs a line under it' or 'no text' end
    local plan = planFor({ npcId = npcId, contactId = opts.contactId, claim = opts.claim == true,
                           reply = opts.reply == true, photo = photo ~= nil, file = opts.file ~= false })
    if not plan.ok then return false, tostring(plan.why) end
    local cid = plan.contactId
    local name, why = settle(plan, npcId, opts)
    if not name then return false, why end
    if not D.NCN.CheckTextThread(cid) then
        return false, ('%s (%s) has no NCN thread baked -- re-run tools/make_phone_journal.py'):format(name, cid)
    end
    local fileAs = plan.file and tostring(npcId or '') or ''

    if plan.deliver == 'after_beat' then
        D.NCN.PhoneReplyReady(cid, text)
        return true, nil, cid, name
    end
    if plan.deliver == 'photo' then
        local ok, parked = D.Reds.Call('NCN_MsgSendPhotoWhenScanned', cid, text, photo)
        if not ok or parked ~= true then
            return false, 'NCN_MsgSendPhotoWhenScanned ' .. (ok and 'refused' or 'missing') .. ' (old reds, or no store)'
        end
        _photoFile[photo] = { fileAs = fileAs, name = name, at = os.time() }
        return true, nil, cid, name
    end
    if not D.NCN.SendText(cid, text, false, fileAs, name) then
        return false, 'the thread would not take it', cid, name
    end
    return true, nil, cid, name
end

--- Every frame: what the reply waits want done, and any parked picture that landed.
function Phone.Tick(dt)
    for _, s in ipairs(D.NCN.PhoneTick(dt)) do
        if s['do'] == 'land' then
            D.NCN.LandTextReply(s.contactId, s.text)
        elseif s['do'] == 'show_typing' then
            D.NCN.WriteTyping(s.contactId, true)
        elseif s['do'] == 'stop_typing' then
            D.NCN.WriteTyping(s.contactId, false)
        end
    end
    if next(_photoFile) == nil then return end
    -- A slot is only known once the store's scan lands, in reds; the row is co-saved from here.
    local cid, slot, path, text = D.NCN.TakePhotoLanded()
    while cid do
        local f = _photoFile[path] or { fileAs = '', name = '' }
        _photoFile[path] = nil
        if not D.NCN.PhoneRecordSent(cid, slot, text, false, path, f.fileAs, f.name) then
            print('[NightCityNet][phone] ' .. cid .. ' slot ' .. tostring(slot) .. ': the photo landed but was not co-saved')
        end
        cid, slot, path, text = D.NCN.TakePhotoLanded()
    end
    -- A scan that never lands would keep this polling reds every frame.
    for p, f in pairs(_photoFile) do
        if os.time() - (f.at or 0) > PHOTO_WAIT_SEC then
            print('[NightCityNet][phone] the picture ' .. p .. ' never landed -- stopped waiting for it')
            _photoFile[p] = nil
        end
    end
end

return Phone
