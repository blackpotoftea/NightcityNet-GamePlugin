--[[
phone/Contacts.lua — WHO CAN REACH WHOM. One question, one answer, both directions.

  Has(a, b)  -> has, known, via   does `a` have `b`'s number?
  Give(a, b) -> ok, why           hand `b`'s number to `a`

`a` and `b` are { id = , name = }, and 'V' is a legal id on either side -- so one call covers
V<->NPC and NPC<->NPC, the same way relationship-api.md made V an ordinary npcId.

TWO AXES BEHIND ONE ANSWER, and they are not the same kind of thing:

  V's side is GAME STATE. Whether V has somebody's number is the phone journal: a claimed
  ncn_dyn_* slot, or a vanilla contact whose journal id is not their npcId. Three reads, and all
  three must be asked -- they answer for different KINDS of person (a crowd body we claimed, Kerry
  and River and Viktor whose ids disagree, and Panam whose id IS her contact id). Missing one is
  how `share contact` came to offer V a number V has had since the prologue.

  An NPC's side is DERIVED. core::TypeImpliesContact reads the relationship type: family,
  best_friend, friend, romance and crew imply a contact; `none` and `enemy` do not. Nothing is
  stored for it -- both sides compute the same answer from the same authored row, so 196 of the 318
  authored pairs answer yes on day one with no rows written. docs/design/npc-phone-contacts.md.

WHY THIS FILE EXISTS. That first paragraph was written out THREE times -- npc/ArgProviders twice
and npc/Actions once -- and the three had already drifted: one asked all three routes, one asked
two, one re-derived the answer to decide whether to mint a slot. A fourth caller would have written
it a fourth way.

ABSENCE IS ABSENCE. `known` false is "we could not ask" -- no NCN, a missing native, a throw --
and it is NOT "they do not have the number". A caller that GATES on this must check it, or one
missing DLL silently makes everybody a stranger to everybody.
]]

local Contacts = {}

local NCN

function Contacts.Init(deps)
    deps = deps or {}
    NCN = deps.NCN
end

local function idOf(who)
    if type(who) ~= 'table' then return '' end
    return tostring(who.id or '')
end

local function nameOf(who)
    local id = idOf(who)
    if type(who) == 'table' and type(who.name) == 'string' and who.name ~= '' then return who.name end
    local n = NCN and NCN.NameOf and NCN.NameOf(id) or ''
    return n ~= '' and n or id
end

--- IS THIS PERSON IN V'S PHONE -- by any of the three routes. Returns has, known, via.
---
--- The routes are not interchangeable and the order is not arbitrary: a claimed slot is ours and
--- cheapest, ReadNpcContact inverts the roster the phone pushed (the ONLY thing that finds Kerry,
--- Stout, River and Viktor, whose journal ids are not their npcIds), and ReadContactName covers the
--- window before the roster's first run.
local function inPlayerPhone(npcId)
    if not (NCN and NCN.ReadClaimedContact) then return false, false, 'no phone reads' end
    if npcId == '' then return false, false, 'no npcId' end

    -- A ROUTE THAT COULD NOT ASK IS NOT AN ANSWER: three unread routes once made a confident "not in
    -- V's phone", and claimContact minted ncn_dyn_00001 for somebody who had a contact since the prologue.
    local unread = nil

    local claimed, k1 = NCN.ReadClaimedContact(npcId)
    if claimed then return true, true, 'claimed slot' end
    if not k1 then unread = 'ReadClaimedContact' end
    local cid, k2 = NCN.ReadNpcContact(npcId)
    if cid then return true, true, 'journal contact' end
    if not k2 then unread = 'ReadNpcContact' end
    local n, k3 = NCN.ReadContactName(npcId)
    if n ~= '' then return true, true, 'journal contact' end
    if not k3 then unread = 'ReadContactName' end

    -- NAMED, not swallowed: a route that could not ask means we could not ask, and it says so.
    if unread then
        print('[NightCityNet][contacts] could not read V\'s phone for ' .. npcId .. ': ' .. unread .. ' did not answer')
        return false, false, 'V\'s phone could not be read'
    end
    -- WE ASKED AND THEY ARE NOT THERE. Known, and a real no.
    return false, true, 'not in V\'s phone'
end

--- DOES `a` HAVE `b`'S NUMBER. Returns has, known, via.
---
---   Has({id='V'}, {id='panam'})    -> is Panam in V's phone
---   Has({id='panam'}, {id='V'})    -> does Panam have V's number (a claimed slot IS that fact)
---   Has({id='panam'}, {id='judy'}) -> derived from what they are to each other
function Contacts.Has(a, b)
    local aId, bId = idOf(a), idOf(b)
    if aId == '' or bId == '' then return false, false, 'no id' end
    if aId == bId then return false, true, 'the same person' end

    -- V ASKING. The journal is the whole answer; nothing derived may override it.
    if aId == 'V' then return inPlayerPhone(bId) end

    -- ASKING ABOUT V. Having V's number IS a claimed slot: that is what `share contact` mints, and
    -- what `send message` already gates on. A vanilla contact counts too -- the prologue cast can
    -- reach V by definition.
    if bId == 'V' then return inPlayerPhone(aId) end

    -- NPC TO NPC. Derived from the resolved relationship, which the DLL rules on -- never
    -- re-decided here, or the closeness ladder would have a second reading.
    if not (NCN and NCN.Relationship) then return false, false, 'no relationship native' end
    local ok, rel, known = pcall(NCN.Relationship,
                                 { id = aId, name = nameOf(a) }, { id = bId, name = nameOf(b) })
    if not ok or not known or type(rel) ~= 'table' or type(rel.aToB) ~= 'table' then
        return false, false, 'the relationship could not be read'
    end
    -- `reachable` is the DLL's ruling on closeness plus explicit relationship blocks.
    if rel.aToB.reachable == true then
        return true, true, (rel.aToB.type ~= '' and rel.aToB.type or 'relationship')
    end
    if rel.aToB.type == '' then
        return false, false, (rel.aToB.why ~= '' and rel.aToB.why or 'nothing is known about the pair')
    end
    return false, true, rel.aToB.type
end

return Contacts
