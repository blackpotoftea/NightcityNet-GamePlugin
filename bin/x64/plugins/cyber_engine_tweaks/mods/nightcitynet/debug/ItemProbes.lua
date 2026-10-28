--- debug/ItemProbes.lua -- the four item-transfer presses: can a thing move between two bodies, and
--- in which direction.
---
--- THE QUESTION. Every branch of the buy/sell routine (docs/design/planned-routines.md S1) rests on a
--- call nobody has ever pressed -- item-transfer.md S9 opens with "TransferItem from a vendor NPC to
--- V is unmeasured". SellItem is worse: declared at orphans.swift:18064 and called by NO vanilla
--- script, because the shop UI does two TransferItems instead (vendor.swift:1038-1039). This file is
--- the first read of both.
---
--- THE BOOL IS NOT THE VERDICT. The route-1 garment work measured GiveItem returning true on a puppet
--- while the item never finished spawning -- five call shapes, spawning=true forever. So every press
--- reads GetItemQuantity on BOTH bodies before and after and reports the deltas; the return value is
--- one more line of evidence beside them, never the answer on its own.
---
--- THESE ACT. Unlike VendorProbes' catalog route, a press WRITES: a gun appears, eddies move. Any
--- seeding is announced on its own line -- a probe that quietly hands itself what it needs is a check
--- that cannot fail. Nothing here is persisted, same hole CombatReadiness.Arm carries.
local ItemProbes = {}

--- The record every press moves. NOT a second literal: CombatReadiness.DEFAULT_WEAPON is already the
--- repo's one verified-real weapon path (it appears as a string in craftingSystem.swift:1655), and a
--- probe minting its own id is how a typo becomes "TransferItem does not work". Assign to override.
ItemProbes.ITEM = nil

--- What the sale asks. Arbitrary on purpose: the press measures whether money moves at all, not a
--- price model -- who names a price is still an open design question.
ItemProbes.PRICE = 100

local function itemPath()
    return ItemProbes.ITEM or require('npc/CombatReadiness').DEFAULT_WEAPON
end

-- -------------------------------------------------------------------------
-- Shared reading apparatus.
-- -------------------------------------------------------------------------

-- THE ERROR TEXT IS THE FINDING, same rule as VendorProbes: "FAILED" alone cannot tell a method that
-- did not bind from a method that rejected its arguments, and those are opposite verdicts.
local function reporter()
    local lines, lastErr = {}, ''
    local function L(fmt, ...)
        lines[#lines + 1] = (select('#', ...) > 0) and string.format(fmt, ...) or tostring(fmt)
    end
    local function try(fn)
        local ok, v = pcall(fn)
        if ok then lastErr = ''; return v, true end
        lastErr = tostring(v):gsub('^.-:%d+:%s*', '')
        return nil, false
    end
    local function err() return lastErr end
    return lines, L, try, err
end

--- AN ItemID IS NOT A TweakDBID, and this is the instrument that lied. It carries a seed past its
--- TweakDBID, so `ItemID.FromTDBID` builds a SEED-0 id: it matches an item GiveItem just minted and
--- nothing else. Measured 2026-08-28 -- a body whose own item list showed two Dying Nights reported
--- `GetItemQuantity -> 0` for exactly that record, while `Items.money` counted correctly throughout
--- because stackable currency carries no per-instance seed.
---
--- Kept, and reported beside the list count, because the DISAGREEMENT is the finding: whoever presses
--- this next should see the trap rather than rediscover it.
local function builtIdQuantity(ts, who, id)
    if not (ts and IsDefined(who)) then return 0, false end
    local ok, q = pcall(function() return ts:GetItemQuantity(who, id) end)
    if not ok then return 0, false end
    return tonumber(q) or 0, true
end

--- Everything a body holds -- the DLL owns the read, and a probe must not keep a second copy of
--- it. That is not a style point here: this file's whole value is being an INDEPENDENT check, and an
--- independent check that re-implements what it is checking stops being one the moment the two drift
--- (VendorProbes' header makes the same argument the other way round).
---@return table rows  { { path, name, qty }, ... }
---@return boolean reached  false = the list would not read, which is not "holds nothing"
local function itemRows(who)
    local r, why = require('NCNNatives').ReadInventory(who)
    if type(r) ~= 'table' or r.known ~= true then return {}, false, tostring(why or (r and r.why) or 'unreadable') end
    return type(r.rows) == 'table' and r.rows or {}, true
end

-- One minted copy onto a body, the DLL's verdict. -> ok, detail
local function giveOne(who, path)
    local g, why = require('NCNNatives').WriteInventoryGive(who, path, 1)
    return (g and g.ok) == true, tostring(g and g.detail or why)
end

--- The cheap half of "did it land". A body reporting 0 kinds after a transfer that returned true is
--- the disagreement worth seeing, and it costs one line rather than a dump.
local function holdsText(who)
    local rows, reached = itemRows(who)
    if not reached then return 'UNREADABLE' end
    return ('%d kind(s)'):format(#rows)
end

--- THE count, by TweakDBID path off the body's own item list. This is the honest instrument:
--- `GetItemQuantity` on a built ItemID reads 0 for an item the same body visibly holds.
---@return number n, boolean known
local function countOf(who, path)
    local rows, reached = itemRows(who)
    if not reached then return 0, false end
    local n = 0
    for _, r in ipairs(rows) do if r.path == path then n = n + r.qty end end
    return n, true
end

local function countText(who, path)
    local n, known = countOf(who, path)
    return known and tostring(n) or 'UNREADABLE'
end

--- The ItemID the ENGINE holds for this record on this body -- never one we built.
---
--- Every vanilla mover reads it off the source: `itemStack.itemID` (vendor.swift:1038),
--- `items[i].GetID()` (securityLocker.swift:98), `weapons[i].GetID()` (disarmComponent.swift:72),
--- `lootActionWrapper.itemId` (rpgManager.swift:2580). None of them synthesises one, and the seed
--- measurement above is why.
---
--- READ HERE, OFF THE ENGINE. NCN.ReadInventory's rows carry no id (it never leaves the DLL), and these
--- presses are the engine's instruments: they must not measure through the code they measure.
--- GetItemList is `(obj, out list) -> Bool`, so from Lua it hands back (bool, array).
---@return userdata|nil id, string why  '' | 'unreadable' | 'not held'
local function heldId(who, path)
    local ts
    local okTs = pcall(function() ts = Game.GetTransactionSystem() end)
    if not (okTs and ts and IsDefined(who)) then return nil, 'unreadable' end
    local list
    local ok = pcall(function()
        local a, b = ts:GetItemList(who)
        list = (type(a) == 'table') and a or b
    end)
    if not ok or type(list) ~= 'table' then return nil, 'unreadable' end
    for _, d in ipairs(list) do
        local id, p
        local okI = pcall(function() id = d:GetID() end)
        local okP = pcall(function() p = tostring(TDBID.ToStringDEBUG(ItemID.GetTDBID(id))) end)
        if not (okI and okP) then return nil, 'unreadable' end
        if p == path then return id, '' end
    end
    return nil, 'not held'
end

local function bodyName(who)
    local n = ''
    pcall(function() n = tostring(who:GetDisplayName()) end)
    -- THE PLAYER HANDS BACK AN UNRESOLVED LOC KEY here -- measured "LocKey#48683" where an NPC gives
    -- a real name. GetLocalizedText, not ...ByKey: this one is already a string, and ByKey wants a CName.
    if n:find('LocKey#') then
        local r = ''
        pcall(function() r = tostring(GetLocalizedText(n)) end)
        if r ~= '' and r ~= 'nil' and not r:find('LocKey#') then n = r end
    end
    if n == '' or n == 'nil' then
        local rec = require('NCNNatives').RecordOf(who)
        n = (rec and rec.name) or ''
    end
    return (n ~= '' and n ~= 'nil') and n or '?'
end

--- ts, player, itemID, path -- or nil and the reason, which is a line the caller prints.
local function setup()
    local ts, player
    pcall(function() ts = Game.GetTransactionSystem() end)
    pcall(function() player = Game.GetPlayer() end)
    if not ts then return nil, nil, nil, nil, 'no TransactionSystem' end
    if not IsDefined(player) then return nil, nil, nil, nil, 'no player' end
    local path = itemPath()
    local id
    local ok = pcall(function() id = ItemID.FromTDBID(TweakDBID.new(path)) end)
    if not ok or id == nil then return nil, nil, nil, nil, 'could not build an ItemID for ' .. path end
    return ts, player, id, path, nil
end

--- Put `n` of the item on `who` if they have none, and SAY that we did. A press that silently seeds
--- its own precondition proves nothing about the call it went on to make.
---
--- GiveItem is the one place a BUILT id is correct: it mints, so there is no source to read one from.
local function seed(ts, who, id, path, n, label, L)
    local have, known = countOf(who, path)
    if not known then L('seed: %s item list is UNREADABLE -- seeding anyway', label) end
    if known and have > 0 then return end
    local gave
    local ok = pcall(function() gave = ts:GiveItem(who, id, n) end)
    L('seed: %s held %s, GiveItem(%d) -> %s (now %s)', label, known and tostring(have) or '?',
      n, ok and tostring(gave) or 'THREW', countText(who, path))
end

--- TransferItem with its optional tail measured rather than assumed. Four args first -- the shape
--- every vanilla caller but one uses -- then, only if that throws or returns false, once more with
--- force=true, which is what disarmComponent passes to strip a puppet's weapon
--- (disarmComponent.swift:72). Which shape works IS the finding.
local function transferItem(ts, from, to, id, n, L, try, err)
    local plain, ok = try(function() return ts:TransferItem(from, to, id, n) end)
    L('TransferItem(source, target, item, %d) -> %s%s', n,
      ok and tostring(plain) or 'THREW', (not ok) and (': ' .. err()) or '')
    if ok and plain == true then return true, 'plain' end

    local forced, ok2 = try(function() return ts:TransferItem(from, to, id, n, {}, true, false) end)
    L('TransferItem(.., dynamicTags={}, force=true, silent=false) -> %s%s',
      ok2 and tostring(forced) or 'THREW', (not ok2) and (': ' .. err()) or '')
    if ok2 and forced == true then return true, 'forced' end
    return false, 'neither'
end

--- The line every press ends on. Deltas on both sides, because that pair is the only thing that can
--- tell a move from a mint from a no-op.
---
--- TAKES THE `known` FLAGS, NOT JUST THE NUMBERS. countOf answers `0, false` when the list will not
--- read, and a caller passing only the first value printed `0 -> 0 (delta +0)` off two dead reads --
--- a probe manufacturing the exact measurement it exists to take. A delta is only a fact when both
--- ends were readable.
local function verdict(L, label, before, bKnown, after, aKnown, want)
    if not (bKnown and aKnown) then
        L('%s: %s -> %s  (delta UNKNOWN -- the list did not read, expected %s)',
          label,
          bKnown and tostring(before) or 'UNREADABLE',
          aKnown and tostring(after) or 'UNREADABLE', want)
        return
    end
    L('%s: %d -> %d  (delta %+d, expected %s)', label, before, after, after - before, want)
end

-- -------------------------------------------------------------------------
-- [1] V -> NPC, the GIVE half.
--
-- GiveItem takes no source, so this is the MINT: it answers "can a weapon land in an NPC's
-- INVENTORY at all", which is a different question from the slot path CombatReadiness.Arm already
-- measured (GiveItem + AddItemToSlot, 153 props on crowd bodies). V's count is printed either side
-- precisely so the mint is visible as a mint -- nothing leaves V here, and a routine that called this
-- for a purchase would be creating goods, not moving them.
-- -------------------------------------------------------------------------
function ItemProbes.ProbeGiveToNpc(npc)
    local lines, L, try, err = reporter()
    if not IsDefined(npc) then L('no NPC -- look at one in gameplay first'); return lines end
    local ts, player, id, path, why = setup()
    if why then L(why); return lines end

    L('item: %s', path)
    L('target: %s', bodyName(npc))
    local vBefore,   vbK   = countOf(player, path)
    local npcBefore, nbK   = countOf(npc, path)
    L('before -- V: %s   NPC: %s', countText(player, path), countText(npc, path))

    local gave, ok = try(function() return ts:GiveItem(npc, id, 1) end)
    L('GiveItem(npc, item, 1) -> %s%s', ok and tostring(gave) or 'THREW',
      (not ok) and (': ' .. err()) or '')

    local npcAfter, naK = countOf(npc, path)
    local vAfter,   vaK = countOf(player, path)
    verdict(L, 'NPC', npcBefore, nbK, npcAfter, naK, '+1')
    verdict(L, 'V',   vBefore,   vbK, vAfter,   vaK, '0 -- GiveItem mints, it does not move')
    -- THE TWO INSTRUMENTS, SIDE BY SIDE. HasItem and GetItemQuantity both take a BUILT id, and a
    -- freshly minted item still matches one -- so a disagreement with the list count is the seed trap
    -- appearing, not a failed give. Printed rather than dropped, so nobody rediscovers it.
    --
    -- A DEAD READ MUST NOT PRINT AS A ZERO. This line exists so the DISAGREEMENT is the finding, and
    -- an unbound method reporting 0 manufactures exactly the sighting it was written to detect.
    local has, hasOk = try(function() return ts:HasItem(npc, id) end)
    local bq, bqKnown = builtIdQuantity(ts, npc, id)
    L('built-id cross-check -- HasItem: %s   GetItemQuantity: %s   (list says %s)',
      hasOk and tostring(has) or ('THREW: ' .. err()),
      bqKnown and tostring(bq) or 'UNREADABLE',
      countText(npc, path))
    L('NPC inventory now: %s', holdsText(npc))
    return lines
end

-- -------------------------------------------------------------------------
-- [5] What does this body actually HOLD.
--
-- The quantity checks above ask about one id, so they can only ever confirm the thing we already went
-- looking for -- a transfer that landed the item somewhere unexpected reads identically to one that
-- did nothing. This is the read that closes that: the whole list, both bodies, unnamed rows kept.
-- Writes nothing.
-- -------------------------------------------------------------------------
function ItemProbes.ProbeListInventory(npc)
    local lines, L = reporter()
    local ts, player, id, path, why = setup()
    if why then L(why); return lines end

    L('item under test: %s', path)
    local function dump(label, who)
        if not IsDefined(who) then L('%s: no body', label); return end
        local rows, reached = itemRows(who)
        if not reached then
            -- NOT "holds nothing". A vendor's entity is empty by design (vendor-stock.md S6b) and an
            -- unreadable list is a third answer again; folding them together is how the live route
            -- silently degraded for a month.
            L('%s (%s): GetItemList UNREADABLE -- no array came back', label, bodyName(who))
            return
        end
        L('%s (%s): %d kind(s)', label, bodyName(who), #rows)
        for _, r in ipairs(rows) do
            L('   x%-4d %-30s %s', r.qty, r.name ~= '' and r.name or '(unnamed)', r.path)
        end
        -- BOTH READINGS, ALWAYS. The list is the truth; the built-id quantity beside it is the trap,
        -- and seeing them disagree here is what caught it in the first place.
        local bq, bqKnown = builtIdQuantity(ts, who, id)
        L('   probe item: %s in list, GetItemQuantity(built id) says %s',
          countText(who, path), bqKnown and tostring(bq) or 'UNREADABLE')
    end
    dump('V', player)
    -- The panel registers this press with needNpc, so Probe.Run has already refused a press with no
    -- target -- but this stays a real branch because ProbeListInventory is also callable directly,
    -- and a V-only dump is a legitimate thing to want.
    if IsDefined(npc) then dump('NPC', npc) else L('NPC: none aimed at') end
    return lines
end

-- -------------------------------------------------------------------------
-- [2] NPC -> NPC, target a party member.
--
-- The aimed body is the source; the first party member with a live body is the target. Party rather
-- than any second NPC on purpose: a member is a body we already keep a handle on through
-- Party.BodyOf, so a failure here is about TransferItem and not about which of two crowd bodies the
-- game streamed out mid-press.
-- -------------------------------------------------------------------------
function ItemProbes.ProbeGiveNpcToParty(npc)
    local lines, L, try, err = reporter()
    if not IsDefined(npc) then L('no NPC -- look at one in gameplay first'); return lines end
    local ts, _, id, path, why = setup()
    if why then L(why); return lines end

    local Party = require('npc/Party')
    local roster = Party.List()
    L('item: %s', path)
    L('source: %s', bodyName(npc))
    L('party: %d member(s)', #roster)

    local target, targetName
    for _, m in ipairs(roster) do
        local body = Party.BodyOf(m.npcId)
        if IsDefined(body) and body ~= npc then target, targetName = body, m.name or m.npcId; break end
    end
    if not target then
        L('no party member with a live body -- summon somebody, then aim at a DIFFERENT NPC.')
        return lines
    end
    L('target: %s (party)', tostring(targetName))

    seed(ts, npc, id, path, 1, 'source', L)
    -- THE ID THE SOURCE ACTUALLY HOLDS, never the one we built -- the first run of this press moved
    -- nothing while returning true, because a seed-0 id names no instance on a body.
    local moveId, whyId = heldId(npc, path)
    if not moveId then
        L('source has no readable ItemID for this record (%s) -- nothing to transfer', whyId)
        return lines
    end
    local srcBefore, sbK = countOf(npc, path)
    local dstBefore, dbK = countOf(target, path)
    L('before -- source: %s   target: %s', countText(npc, path), countText(target, path))

    local moved, shape = transferItem(ts, npc, target, moveId, 1, L, try, err)
    L('call shape that worked: %s', shape)
    local srcAfter, saK = countOf(npc, path)
    local dstAfter, daK = countOf(target, path)
    verdict(L, 'source', srcBefore, sbK, srcAfter, saK, '-1')
    verdict(L, 'target', dstBefore, dbK, dstAfter, daK, '+1')
    L('inventories now -- source: %s   target: %s', holdsText(npc), holdsText(target))
    if not moved then L('NPC -> NPC did not move it. Neither arg shape returned true.') end
    return lines
end

-- -------------------------------------------------------------------------
-- [3] V -> NPC, through SellItem.
--
-- One native that moves goods one way and money the other (orphans.swift:18064). No vanilla script
-- calls it, so a false here means "unused, and now we know why" rather than "we called it wrong" --
-- which is exactly why all four numbers are printed. A sale where the goods move and the money does
-- not is the live defect this whole routine is meant to make visible.
--
-- The NPC's wallet is minted up to the price first, because a buyer with no eddies cannot be told
-- apart from a call that does not work.
-- -------------------------------------------------------------------------
function ItemProbes.ProbeSellToNpc(npc)
    local lines, L, try, err = reporter()
    if not IsDefined(npc) then L('no NPC -- look at one in gameplay first'); return lines end
    local ts, player, id, path, why = setup()
    if why then L(why); return lines end

    local Money = require('NCNNatives')   -- the wallets are the DLL's (npc-money.md §11)
    local price = ItemProbes.PRICE
    L('item: %s   price: %d', path, price)
    L('seller: V   buyer: %s', bodyName(npc))
    L('ts.SellItem is a %s', type(ts.SellItem))

    seed(ts, player, id, path, 1, 'V', L)
    local buyerEddies = Money.GetMoney(npc)
    if buyerEddies < price then
        local minted = Money.GiveMoneyToNpc(npc, price, true)
        L('seed: buyer held %d eddies, minted %d (now %d)', buyerEddies, minted, Money.GetMoney(npc))
    end

    -- vendor.swift:1038 passes `itemStack.itemID` -- the seller's own id, not a built one.
    local sellId, whyId = heldId(player, path)
    if not sellId then
        L('V has no readable ItemID for this record (%s) -- nothing to sell', whyId)
        return lines
    end
    local vItem,  viK = countOf(player, path)
    local npcItem, niK = countOf(npc, path)
    local vCash,  vCashK   = Money.GetMoney(player)
    local npcCash, npcCashK = Money.GetMoney(npc)
    L('before -- goods V:%s NPC:%s   eddies V:%d NPC:%d',
      countText(player, path), countText(npc, path), vCash, npcCash)

    -- CName FROM LUA IS UNMEASURED HERE. CName.new is the explicit shape; a bare string is what CET
    -- coerces elsewhere. Try both and say which bound, rather than reporting one failure as two.
    local sold, ok = try(function() return ts:SellItem(player, npc, sellId, 1, CName.new('money'), price) end)
    L('SellItem(V, npc, item, 1, CName.new("money"), %d) -> %s%s', price,
      ok and tostring(sold) or 'THREW', (not ok) and (': ' .. err()) or '')
    if not (ok and sold == true) then
        local sold2, ok2 = try(function() return ts:SellItem(player, npc, sellId, 1, 'money', price) end)
        L('SellItem(.., "money", %d) -> %s%s', price,
          ok2 and tostring(sold2) or 'THREW', (not ok2) and (': ' .. err()) or '')
    end

    local vAfter,   vaK = countOf(player, path)
    local npcAfter, naK = countOf(npc, path)
    verdict(L, 'goods V',   vItem,   viK, vAfter,   vaK, '-1')
    verdict(L, 'goods NPC', npcItem, niK, npcAfter, naK, '+1')
    -- The wallet now answers (amount, known) too, so these carry the real flag rather than a
    -- hardcoded true asserting a known-ness the read could not supply.
    local vCashAfter,   vCashAfterK   = Money.GetMoney(player)
    local npcCashAfter, npcCashAfterK = Money.GetMoney(npc)
    verdict(L, 'eddies V',   vCash,   vCashK,   vCashAfter,   vCashAfterK,   '+' .. price)
    verdict(L, 'eddies NPC', npcCash, npcCashK, npcCashAfter, npcCashAfterK, '-' .. price)
    L('inventories now -- V: %s   NPC: %s', holdsText(player), holdsText(npc))
    return lines
end

-- -------------------------------------------------------------------------
-- [4] NPC -> V, through TransferItem.
--
-- The direction item-transfer.md S9 flags, with its confound removed: a shopkeeper's entity is empty
-- in practice (vendor-stock.md S6b), so a failed transfer off a vendor cannot tell "the call does not
-- work" from "there was nothing there". Seeding the source first leaves only the honest question --
-- can the engine take an item off a puppet and put it on V.
-- -------------------------------------------------------------------------
function ItemProbes.ProbeTransferNpcToPlayer(npc)
    local lines, L, try, err = reporter()
    if not IsDefined(npc) then L('no NPC -- look at one in gameplay first'); return lines end
    local ts, player, id, path, why = setup()
    if why then L(why); return lines end

    L('item: %s', path)
    L('source: %s   target: V', bodyName(npc))
    seed(ts, npc, id, path, 1, 'source', L)

    local moveId, whyId = heldId(npc, path)
    if not moveId then
        L('source has no readable ItemID for this record (%s) -- nothing to transfer', whyId)
        return lines
    end
    local srcBefore, sbK = countOf(npc, path)
    local vBefore,   vbK = countOf(player, path)
    L('before -- source: %s   V: %s', countText(npc, path), countText(player, path))

    local moved, shape = transferItem(ts, npc, player, moveId, 1, L, try, err)
    L('call shape that worked: %s', shape)
    local srcAfter, saK = countOf(npc, path)
    local vAfter,   vaK = countOf(player, path)
    verdict(L, 'source', srcBefore, sbK, srcAfter, saK, '-1')
    verdict(L, 'V',      vBefore,   vbK, vAfter,   vaK, '+1')
    L('inventories now -- source: %s   V: %s', holdsText(npc), holdsText(player))
    if not moved then
        L('NPC -> V did not move it. That is the call the buy/sell routine cannot do without.')
    end
    return lines
end

-- -------------------------------------------------------------------------
-- THE WEAPON PRESSES (docs/design/npc-weapon-handoff.md S8): does a STANDING body draw from a group
-- written after it spawned, does an item already held stop the AI's mint, does a group of our own
-- take, and does a shipped record's entry write reach a standing cast body.
--
-- THE DRAW IS ASYNC. The switch command lands a beat later, so every press reads the hand and the
-- count AGAIN after DRAW_WAIT seconds and writes that block to the same log. The lines returned at
-- once are the setup; the delayed block is the verdict.
-- -------------------------------------------------------------------------

ItemProbes.DRAW_WAIT = 2.5

--- Judy grants a Chao through one plain entry, which makes her group the cheapest thing to copy onto
--- a clone: one call that exists today, and a gun nobody has to seed first.
ItemProbes.COPY_SOURCE = 'Character.Judy'
ItemProbes.COPY_ITEM   = 'Items.Preset_Chao_Default'

local function isClone(record) return require('NCNNatives').IsCloneRecord(record) end

--- What the RECORD grants for a slot, as names, pool draws flagged -- through the loadout native,
--- so these presses are also the first live read of the pool walk.
local function grantsText(rec, slot)
    local lo, why = require('NCNNatives').ReadRecordLoadout(rec)
    if not lo then return 'UNREADABLE (' .. tostring(why) .. ')' end
    local arr = lo[slot]
    if type(arr) ~= 'table' or #arr == 0 then return '(none)' end
    local parts = {}
    for _, e in ipairs(arr) do
        local n
        if type(e) == 'table' then
            n = (e.name ~= nil and e.name ~= '') and e.name or tostring(e.id)
            if e.pool then n = n .. ' [pool]' end
        else
            n = tostring(e)
        end
        parts[#parts + 1] = n
    end
    return table.concat(parts, ', ')
end

local function handText(npc)
    local item, read = require('NCNNatives').ReadInHand(npc)
    if not read then return 'UNREADABLE' end
    return item or '(empty)'
end

--- The delayed half: the hand and the count once the draw had time to land. Its own block in the
--- probe log, so setup and verdict read together.
local function later(title, npc, path, before, bKnown, want)
    -- A REF across the wait, never the handle: a load inside 2.5 s hands the next world's body to
    -- this closure otherwise, and a read on it is the uncatchable kind (hazard 5).
    local Bodies = require('identity/Bodies')
    local ref = Bodies.Ref(npc)
    require('lib/Cron').After(ItemProbes.DRAW_WAIT, function()
        local out = { '', ('=== %s -- %.1fs later ==='):format(title, ItemProbes.DRAW_WAIT) }
        local function L(fmt, ...)
            out[#out + 1] = (select('#', ...) > 0) and string.format(fmt, ...) or tostring(fmt)
        end
        local body = Bodies.Get(ref)
        if not body then
            L('the body is gone -- nothing to read')
        else
            L('in hand: %s', handText(body))
            local after, aKnown = countOf(body, path)
            verdict(L, 'NPC holds ' .. path, before, bKnown, after, aKnown, want)
            L('NPC inventory now: %s', holdsText(body))
        end
        for _, l in ipairs(out) do print('[NCN] ' .. tostring(l)) end
        require('debug/Probe').Write(out)
    end)
end

--- The common tail of every weapon press: draw, and read again later.
local function drawAndRead(L, title, npc, path, before, bKnown, want)
    local queued, swhy = require('NCNNatives').SendDraw(npc, 'primary')
    L('AISwitchToPrimaryWeaponCommand -> %s%s',
      queued and 'queued' or 'NOT QUEUED',
      swhy and (': ' .. swhy) or '')
    L('reading the hand again in %.1fs', ItemProbes.DRAW_WAIT)
    later(title, npc, path, before, bKnown, want)
end

-- [press 1] Copy Judy's primary group onto the clone, then draw. NOTHING is given first, so a Chao
-- appearing is the AI minting from a group written AFTER the body spawned -- the fact the whole
-- design rests on. On a record that is not ours the press refuses: a shipped record is every body.
function ItemProbes.ProbeGroupCopyDraw(npc)
    local lines, L = reporter()
    if not IsDefined(npc) then L('no NPC -- look at one in gameplay first'); return lines end
    local r, why = require('NCNNatives').RecordOf(npc)
    local rec = r and r.name ~= '' and r.name or nil
    if not rec then L('cannot read the record: %s', tostring(why or 'no name in this build')); return lines end
    if not isClone(rec) then
        L('%s is not a clone of ours -- this press rewrites a record, and only ours may be', rec)
        L('(promote them first; a shipped cast record has its own press: cast entries)')
        return lines
    end
    local path = ItemProbes.COPY_ITEM
    L('body: %s   record: %s', bodyName(npc), rec)
    L('primary grants before: %s', grantsText(rec, 'primary'))
    L('in hand before: %s', handText(npc))
    local before, bKnown = countOf(npc, path)
    L('NPC holds %s before: %s', path, bKnown and tostring(before) or 'UNREADABLE')
    local n, cwhy = require('NCNNatives').WriteRecordFlats(rec, ItemProbes.COPY_SOURCE, 'primaryEquipment')
    L('WriteRecordFlats(%s <- %s, primaryEquipment) -> %d copied%s', rec, ItemProbes.COPY_SOURCE,
      tonumber(n) or 0, cwhy and (' -- ' .. tostring(cwhy)) or '')
    L('primary grants after: %s', grantsText(rec, 'primary'))
    drawAndRead(L, 'item: copy group + draw', npc, path, before, bKnown,
                '+1 -- the AI mints what the body lacks; a Chao in hand is the finding')
    return lines
end

-- [press 2] The same, with the Chao GIVEN first. HasEquipment must then answer true and the AI must
-- skip its mint: the count stays where the give left it.
function ItemProbes.ProbeGiveThenDraw(npc)
    local lines, L = reporter()
    if not IsDefined(npc) then L('no NPC -- look at one in gameplay first'); return lines end
    local r, why = require('NCNNatives').RecordOf(npc)
    local rec = r and r.name ~= '' and r.name or nil
    if not rec then L('cannot read the record: %s', tostring(why or 'no name in this build')); return lines end
    if not isClone(rec) then
        L('%s is not a clone of ours -- promote them first', rec)
        return lines
    end
    local path = ItemProbes.COPY_ITEM
    L('body: %s   record: %s', bodyName(npc), rec)
    local n, cwhy = require('NCNNatives').WriteRecordFlats(rec, ItemProbes.COPY_SOURCE, 'primaryEquipment')
    L('WriteRecordFlats(%s <- %s, primaryEquipment) -> %d copied%s', rec, ItemProbes.COPY_SOURCE,
      tonumber(n) or 0, cwhy and (' -- ' .. tostring(cwhy)) or '')
    L('primary grants: %s', grantsText(rec, 'primary'))
    local ok, detail = giveOne(npc, path)
    L('give(npc, %s, 1) -> %s -- %s', path, tostring(ok), tostring(detail))
    local before, bKnown = countOf(npc, path)
    L('NPC holds %s before the draw: %s', path, bKnown and tostring(before) or 'UNREADABLE')
    L('in hand before: %s', handText(npc))
    drawAndRead(L, 'item: give then draw', npc, path, before, bKnown,
                '+0 -- the held one satisfies HasEquipment, so nothing is minted')
    return lines
end

-- [press 3] A group of OUR OWN naming the probe item, then the item given so nothing is minted, then
-- the draw. The native reads every flat back; the first that did not take is the line to read.
function ItemProbes.ProbeStageOwnGroup(npc)
    local lines, L = reporter()
    if not IsDefined(npc) then L('no NPC -- look at one in gameplay first'); return lines end
    local r, why = require('NCNNatives').RecordOf(npc)
    local rec = r and r.name ~= '' and r.name or nil
    if not rec then L('cannot read the record: %s', tostring(why or 'no name in this build')); return lines end
    if not isClone(rec) then
        L('%s is not a clone of ours -- promote them first', rec)
        return lines
    end
    local path = itemPath()
    L('body: %s   record: %s   item: %s', bodyName(npc), rec, path)
    L('primary grants before: %s', grantsText(rec, 'primary'))
    local ok, swhy, names = require('NCNNatives').WriteRecordLoadout(rec, 'primary', path)
    L('WriteRecordLoadout -> %s%s', ok and 'ok' or 'FAILED', swhy and (': ' .. swhy) or '')
    if type(names) == 'table' and names.group then
        L('group %s   entry %s   (cloned from %s)', tostring(names.group), tostring(names.entry),
          tostring(names.template))
        -- THE CLASS, not the flats. Every flat of a CreateRecord'd entry read back right and the
        -- body still drew nothing: the equipment walk files an entry that is not an
        -- NPCEquipmentItem_Record as a pool, and an empty pool grants nothing.
        local function isa(name, cls)
            local r
            pcall(function() r = TweakDB:GetRecord(name) end)
            if r == nil then return 'no record' end
            local okA, v = pcall(function() return r:IsA(cls) end)
            return okA and tostring(v) or ('IsA threw: ' .. tostring(v))
        end
        L('entry IsA NPCEquipmentItem: %s   group IsA NPCEquipmentGroup: %s',
          isa(names.entry, 'gamedataNPCEquipmentItem_Record'),
          isa(names.group, 'gamedataNPCEquipmentGroup_Record'))
    end
    L('primary grants after: %s', grantsText(rec, 'primary'))
    if not ok then return lines end
    local gave, detail = giveOne(npc, path)
    L('give(npc, %s, 1) -> %s -- %s', path, tostring(gave), tostring(detail))
    local before, bKnown = countOf(npc, path)
    L('in hand before: %s', handText(npc))
    drawAndRead(L, 'item: own group + draw', npc, path, before, bKnown,
                '+0 -- our group names the held gun, so the AI draws it and mints nothing')
    return lines
end

-- [press 5] A SHIPPED record: its own entries rewritten to the probe item (all of them -- Panam has
-- two), the item given, the draw. The registry remembers the originals; "restore cast" puts them back.
function ItemProbes.ProbeCastEntries(npc)
    local lines, L = reporter()
    if not IsDefined(npc) then L('no NPC -- look at one in gameplay first'); return lines end
    local r, why = require('NCNNatives').RecordOf(npc)
    local rec = r and r.name ~= '' and r.name or nil
    if not rec then L('cannot read the record: %s', tostring(why or 'no name in this build')); return lines end
    if isClone(rec) then
        L('%s is a clone of ours -- that takes a group ("own group + draw"), not an entry write', rec)
        return lines
    end
    local path = itemPath()
    L('body: %s   record: %s   item: %s', bodyName(npc), rec, path)
    L('primary grants before: %s', grantsText(rec, 'primary'))
    local ok, wwhy, reply = require('NCNNatives').WriteRecordLoadout(rec, 'primary', path)
    local written = reply and tonumber(reply.written) or 0
    L('WriteRecordLoadout -> %s, %d entr%s written%s', ok and 'ok' or 'FAILED', written,
      (written == 1) and 'y' or 'ies', wwhy and (': ' .. wwhy) or '')
    L('%d rewritten flat(s) remembered -- "restore cast" puts them back', reply and tonumber(reply.remembered) or 0)
    L('primary grants after: %s', grantsText(rec, 'primary'))
    if not ok then return lines end
    local gave, detail = giveOne(npc, path)
    L('give(npc, %s, 1) -> %s -- %s', path, tostring(gave), tostring(detail))
    local before, bKnown = countOf(npc, path)
    L('in hand before: %s', handText(npc))
    drawAndRead(L, 'item: cast entries + draw', npc, path, before, bKnown,
                '+0 -- the shipped entries name the held gun; every body on this record now draws it')
    return lines
end

-- The other half of press 5. No NPC needed.
function ItemProbes.ProbeRestoreCast()
    local lines, L = reporter()
    local ok, why, r = require('NCNNatives').WriteRecordLoadoutOriginal()
    if not ok then L('WriteRecordLoadoutOriginal -> FAILED: %s', tostring(why)); return lines end
    L('%d restored, %d left as found', tonumber(r.restored) or 0, tonumber(r.skipped) or 0)
    for _, note in ipairs(r.notes or {}) do L('  %s', tostring(note)) end
    return lines
end

local function recipeText(r)
    if type(r) ~= 'table' then return tostring(r) end
    local parts = {}
    for slot, p in pairs(r.parts or {}) do parts[#parts + 1] = slot:gsub('^AttachmentSlots%.', '') .. '=' .. p end
    table.sort(parts)
    return ('tier=%s level=%s parts={%s}'):format(tostring(r.tier), tostring(r.level), table.concat(parts, ', '))
end

-- The recipe the DLL reads off `who`'s instance of `path`. -> recipe | nil, why
local function recipeOf(who, path)
    local r, why = require('NCNNatives').ReadInventoryRecipe(who, path)
    if type(r) ~= 'table' then return nil, tostring(why) end
    if r.known ~= true then return nil, tostring(r.why or 'unreadable') end
    return type(r.recipe) == 'table' and r.recipe or { parts = {} }
end

-- [press 4b] Read the recipe off V's OWN copy of the probe item (or the first weapon V carries),
-- mint a stock one on the NPC, put the recipe on it, and read both back through the same call. The
-- diff is the finding: a tier or a part that did not take is named by Rebuild, and a recipe that
-- reads back different from what went in is a read that lies.
function ItemProbes.ProbeRecipe(npc)
    local lines, L = reporter()
    if not IsDefined(npc) then L('no NPC -- look at one in gameplay first'); return lines end
    local NCN = require('NCNNatives')
    local player
    pcall(function() player = Game.GetPlayer() end)
    if not IsDefined(player) then L('no player'); return lines end

    -- The gun: the probe item if V holds one, else the first weapon on V's list -- and said which.
    local path = itemPath()
    local held = countOf(player, path)
    if (held or 0) == 0 then
        local weapons = NCN.ReadHandableWeapons(player)
        if #weapons == 0 then L('V holds neither %s nor any weapon -- nothing to read a recipe off', path); return lines end
        path = weapons[1].path
        L('V does not hold the probe item; reading V\'s %s (%s) instead', weapons[1].name, path)
    end
    local recipe, why = recipeOf(player, path)
    if not recipe then L('recipe(V, %s) -> nil: %s', path, tostring(why)); return lines end
    L('V\'s %s reads: %s', path, recipeText(recipe))

    L('target: %s', bodyName(npc))
    -- THE PARTS RIDE THE RECORD: the copy is minted from Armory's clone of the gun, whose part list
    -- is the recipe's, so the mint itself should read V's parts back -- the press this exists for.
    local landPath, cwhy = NCN.WeaponRecord('probe', 'primary', path, recipe)
    if cwhy then L('NCN.WeaponRecord -> %s (parts stay off): %s', landPath, cwhy)
    else L('NCN.WeaponRecord -> %s', landPath) end
    local before = countOf(npc, landPath)
    local gave, detail = giveOne(npc, landPath)
    L('give(npc, %s, 1) -> %s -- %s', landPath, tostring(gave), tostring(detail))
    if not gave then return lines end
    local stock = recipeOf(npc, landPath)
    L('the mint reads: %s', recipeText(stock))
    local w, wwhy = NCN.WriteInventoryRecipe(npc, landPath, recipe)
    L('rebuild -> %s -- %s', (w and w.ok) and 'ok' or 'INCOMPLETE', tostring(w and w.detail or wwhy))
    local back = recipeOf(npc, landPath)
    L('the rebuilt copy reads: %s', recipeText(back))
    local same = back and recipeText(back) == recipeText(recipe)
    L('VERDICT: %s', same and 'the copy reads the same as V\'s -- the recipe round-trips'
                          or 'the copy differs from V\'s -- compare the two lines above')
    L('NPC holds %s: %d -> %s', landPath, before, countText(npc, landPath))
    return lines
end

return ItemProbes
