--[[
turn/Mentions.lua -- who a [TO:] tag or a spoken name means. The door; the rule is native.

Matched against the room the prompt showed (world/Mentions, rtti/Natives_Mentions.cpp): a name
first -- the resolver's id, the whole name, or one whole word of it -- then a description, where two
people answering the same words is a refusal. docs/design/npc-attention.md §10.
]]

local Eid = require('identity/Eid')
local NCN = require('NCNNatives')

local Mentions = {}

-- The live body behind a native eid, for THIS FRAME. nil = gone, or not an id.
local function bodyOf(eid)
    local id = Eid.Raw(tostring(eid or ''))
    if id == nil then return nil end
    local body
    pcall(function() body = Game.FindEntityByID(id) end)
    return IsDefined(body) and body or nil
end

local function speakerEid(speaker)
    local e = IsDefined(speaker) and Eid.Of(speaker) or nil
    return (e ~= nil and e ~= '') and e or nil
end

--- ONE NAME -> ONE BODY, by the rule the head aim uses: the exchange trigger and the reply need a body
--- for the addressee, and two copies of "does this word name this person" is how they drift.
---@return userdata|nil body, string|nil label
function Mentions.BodyForName(speaker, name)
    local who = speakerEid(speaker)
    if not who or type(name) ~= 'string' or name == '' then return nil end
    local m, why = NCN.ReadMentioned(who, name, false)
    if m == nil then
        print('[NCN][mention] "' .. name .. '" could not be asked -- ' .. tostring(why))
        return nil
    end
    if m.ok ~= true then
        print('[NCN][mention] ' .. tostring(m.why))
        return nil
    end
    local body = bodyOf(m.eid)
    if not body then
        print('[NCN][mention] "' .. name .. '" named ' .. tostring(m.eid) .. ', who is not here any more')
        return nil
    end
    return body, m.label
end

--- AIM `speaker`'S HEAD AT THE PEOPLE A LINE NAMES: one name, or several separated by commas -- the
--- one standing nearest the middle of them -- and turn that person to the speaker, as being spoken
--- to does. "V" (the DLL's line back to V) aims at V. A claim, not a lookup: an unmatched name leaves
--- the aim where the turn start put it, so a hallucinated or stale name costs nothing.
---@return boolean aimed, string why
function Mentions.AimAtNames(speaker, csv)
    if not IsDefined(speaker) then return false, 'no-body' end
    if type(csv) ~= 'string' or csv == '' then return false, 'no-name' end
    local Facing = require('npc/Facing')
    local low = csv:lower()
    if low == 'v' or low == 'you' then
        local ok, _, whyV = Facing.Aim(speaker, nil, 'turn')
        return ok, 'V -- ' .. tostring(whyV)
    end
    local who = speakerEid(speaker)
    if not who then return false, 'no-id' end
    local m, why = NCN.ReadMentioned(who, csv, true)
    if m == nil then return false, 'could not ask -- ' .. tostring(why) end
    if m.ok ~= true then
        print('[NCN][mention] [TO: ' .. csv .. '] ' .. tostring(m.why) .. ' -- aim unchanged')
        return false, tostring(m.why)
    end
    local pick = bodyOf(m.eid)
    if not pick then return false, 'target-gone' end
    -- THROUGH Facing.Aim, which is where the refusals and the ANGLE live.
    local ok, moved, whyAim = Facing.Aim(speaker, pick, 'told')
    -- Addressed whether or not the speaker's head could move; Attention lets go after the quiet.
    local okTo, _, whyTo = Facing.Aim(pick, speaker, 'spoken-to')
    local back = okTo and '' or ('; they did not turn -- ' .. tostring(whyTo))
    if not ok then return false, tostring(whyAim) .. back end
    return true, tostring(m.label) .. (moved and ' (turned)' or (' -- ' .. tostring(whyAim))) .. back
end

return Mentions
