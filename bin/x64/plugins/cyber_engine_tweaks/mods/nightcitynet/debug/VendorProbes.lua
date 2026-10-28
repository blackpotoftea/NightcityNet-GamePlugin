--- debug/VendorProbes.lua — the two vendor probes, split out of debug/TargetingProbes.
---
--- Split 2026-08-27, same direction as L3 (docs/design/lua-refactor-plan.md): they were 458 of that
--- file's 949 lines and shared nothing with the lookat/workspot/anim/voice probes beside them --
--- measured, not assumed: of the eight things TargetingProbes.Init injects, these two bodies reach
--- for exactly the stock read and the NPC label.
---
--- WHY THEY ARE NOT IN the stock read (NCN_ReadVendorStock), which is what they check. Two reasons, and the first is the
--- one that matters: ProbeVendor's steps 1-7 re-walk the engine calls FROM SCRATCH and step 8 then
--- calls the shipped NCN.VendorStockOf, so the press is a COMPARISON. That is what caught GetItemList
--- handing back (bool, array) and the dead :EnumName(). A probe sharing a module with the code it
--- probes stops being an independent read. The second: ProbeVendorBuy calls GiveItem -- it ACTS --
--- and the stock read is on the turn path (the context build -> NCN.VendorStockOf -> NCN_ReadVendorStock).
---
--- CATALOG ROUTE ONLY, both of them. Safe to press on any vendor in the city, repeatedly -- see the
--- banner on ProbeVendor for why that is not a claim but a rule about which calls are absent.
---
local VendorProbes = {}

-- The shipped stock read (NCN.VendorStockOf), looked up when a probe runs; Init may inject a fake.
local function shippedStock(npc) return require('NCNNatives').VendorStockOf(npc) end
local stockOf = shippedStock

function VendorProbes.Init(d)
    stockOf = (type(d) == 'table' and type(d.VendorStockOf) == 'function') and d.VendorStockOf or shippedStock
end

local function npcLabel(npc) return require('NCNNatives').BodyName(npc) end

-- -------------------------------------------------------------------------
-- VENDOR CATALOG PROBE: can we read what a shopkeeper sells, without writing to the save?
--
-- Gate for docs/design/vendor-stock.md. Everything in that doc rests on one unmeasured assumption --
-- that redscript class statics (MarketSystem, TweakDBInterface, RPGManager) bind from CET the way
-- RPGManager/TweakDBInterface already do elsewhere in this codebase. This press settles it.
--
-- CATALOG ROUTE ONLY. Deliberately never calls GetVendorItemsForSale, GetVendorCyberwareForSale or
-- MarketSystem.GetBuyPrice: all three run LazyInitStock/GetOrAddVendor, which roll a PERSISTENT stock
-- into the save and pin the vendor's item set at V's current level tier (vendor-stock.md S1-A). This
-- probe is safe to press on any vendor in the city, repeatedly.
--
-- Price comes from RPGManager.CalculateBuyPrice, whose multiplier is an EXPLICIT argument -- pass 1.0
-- and the mutating GetOrAddVendor is never reached. That is the whole reason the catalog route works.
--
-- Every step reports reached / failed on its own line. A probe that folds "could not ask" into
-- "asked, got no" is worse than no probe.
-- -------------------------------------------------------------------------
function VendorProbes.ProbeVendor(npc)
    local lines = {}
    local function L(fmt, ...) lines[#lines + 1] = string.format(fmt, ...) end
    -- THE ERROR TEXT IS THE FINDING. The first cut swallowed it, so "price FAILED" covered both "the
    -- static did not bind" and "we never had a GameInstance to call it with" -- opposite verdicts,
    -- indistinguishable in the log.
    local lastErr = ''
    local function try(fn)
        local ok, v = pcall(fn)
        if ok then lastErr = ''; return v, true end
        lastErr = tostring(v):gsub('^.-:%d+:%s*', '')
        return nil, false
    end

    if not IsDefined(npc) then return { 'no NPC' } end

    local who = try(function() return npcLabel(npc) end) or '?'
    local rec = require('NCNNatives').RecordOf(npc)
    local rid = rec and rec.name ~= '' and rec.name or nil
    L('body: %s   record=%s', tostring(who), tostring(rid or '?'))

    -- [1] The gate: a valid VendorID on the record (scriptedPuppet.swift:1336).
    local isV, okV = try(function() return npc:IsVendor() end)
    if not okV then
        L('[1] IsVendor()  -> FAILED -- accessor missing on this build. Nothing below can run.')
        return lines
    end
    L('[1] IsVendor() -> %s', tostring(isV))
    if isV ~= true then
        L('    not a vendor. Aim at a shopkeeper, ripperdoc, netrunner or bartender and press again.')
        return lines
    end

    -- [2] The Vendor_Record, straight off the character record -- VendorID() IS the record, not an id.
    local vrec, okVR = try(function() return npc:GetRecord():VendorID() end)
    if not okVR or not vrec then
        L('[2] GetRecord():VendorID() -> FAILED -- IsVendor said true but the record has no VendorID.')
        return lines
    end
    local vid = try(function() return TDBID.ToStringDEBUG(vrec:GetID()) end) or '?'
    -- WHICH ROUTE NAMES THE ENUM from Lua; the shipped read is native (NCN_ReadArchetype's enumName hop).
    local vtype, vtypeVia
    for _, route in ipairs({
        -- WINNER, measured: tostring gives a printable enum, "gamedataVendorType : Gunsmith (8)".
        { 'tostring(Type())',  function() return tostring(vrec:VendorType():Type()) end },
        { 'Type().value',      function() return tostring(vrec:VendorType():Type().value) end },
        { 'Type():EnumName()', function() return tostring(vrec:VendorType():Type():EnumName().value) end },
    }) do
        local v, okE = try(route[2])
        if okE and type(v) == 'string' and v ~= '' and v ~= 'nil' and not v:find('ToCName') then
            vtype, vtypeVia = v, route[1] break
        end
    end
    if not vtype then vtype = 'FAILED: ' .. lastErr end
    local vname = try(function() return vrec:LocalizedName() end)
    if vname and tostring(vname):find('LocKey') then
        vname = try(function() return GetLocalizedText(vname) end) or vname
    end
    L('[2] record VendorID -> %s   type=%s%s   name=%s', vid, tostring(vtype),
      vtypeVia and (' (via ' .. vtypeVia .. ')') or '', tostring(vname or '(none)'))

    -- [3] THE STATIC REACH TEST. The catalog bake addresses vendors by id, not by a live body, so
    -- this call -- not [2] -- is the one the design depends on.
    local byId, okById = try(function() return TweakDBInterface.GetVendorRecord(vrec:GetID()) end)
    L('[3] TweakDBInterface.GetVendorRecord(id) -> %s',
      (not okById) and 'FAILED -- the static did not bind from Lua'
                   or (byId and 'REACHED' or 'reached, returned nil'))

    -- [4] How much of the catalog is explicit vs query-driven. If stock is 0 and queries are not,
    -- the explicit list alone measures nothing -- which is the reading error [7] exists to prevent.
    local nStock = try(function() return vrec:GetItemStockCount() end)
    local nQuery = try(function() return vrec:GetItemQueriesCount() end)
    L('[4] explicit stock rows: %s   item queries: %s', tostring(nStock), tostring(nQuery))

    -- [5] THE GAME HANDLE, ON ITS OWN LINE. `Game.GetPlayer():GetGame()` came back nil on the first
    -- run and took [5]'s prices and [6] down with it -- one missing handle reported as two static
    -- failures. Game.GetGameInstance() is what this codebase actually uses.
    local game, gameVia
    for _, route in ipairs({
        { 'Game.GetGameInstance()',     function() return Game.GetGameInstance() end },
        { 'Game.GetPlayer():GetGame()', function() return Game.GetPlayer():GetGame() end },
    }) do
        local g, okG = try(route[2])
        if okG and g then game, gameVia = g, route[1] break end
    end
    L('[5] GameInstance -> %s', gameVia or ('NONE -- ' .. lastErr))

    -- An item name is a CName holding a LOCALIZATION KEY, not text. GetLocalizedText on the wrapper
    -- yields ToCName{...}, which is exactly what the first run logged. GetLocalizedTextByKey takes the
    -- CName directly -- same trap, same fix as the pin harvest's (rtti/Natives_PlaceProbe.cpp).
    local function itemLabel(it, tdbid)
        local dn = try(function() return it:DisplayName() end)
        if dn then
            local t = try(function() return GetLocalizedTextByKey(dn) end)
            if type(t) == 'string' and t ~= '' then return t, 'GetLocalizedTextByKey' end
            -- CET prints a resolved CName only inside a --[[ comment ]]; lift the key back out.
            local key = dn.value
            if type(key) ~= 'string' or key == '' then
                key = tostring(dn):match('%-%-%[%[%s*(.-)%s*%-%-%]%]')
            end
            if type(key) == 'string' and key ~= '' and key ~= 'None' then
                for _, arg in ipairs({ CName.new(key), key }) do
                    local t2 = try(function() return GetLocalizedTextByKey(arg) end)
                    if type(t2) == 'string' and t2 ~= '' then return t2, 'GetLocalizedTextByKey(rebuilt)' end
                end
                local t3 = try(function() return GetLocalizedText(key) end)
                if type(t3) == 'string' and t3 ~= '' then return t3, 'GetLocalizedText' end
                return key, 'raw key'
            end
        end
        local s = tdbid and try(function() return TDBID.ToStringDEBUG(tdbid) end)
        return s or '?', 'TDBID'
    end

    local shown, priced, labelVia, priceErr = 0, 0, nil, nil
    for i = 0, math.min((tonumber(nStock) or 0) - 1, 7) do
        local it = try(function() return vrec:GetItemStockItem(i):Item() end)
        if it then
            local tdbid    = try(function() return it:GetID() end)
            local label, via = itemLabel(it, tdbid)
            labelVia = labelVia or via
            -- "not attempted" is not "failed". Collapsing them is what made the first verdict wrong.
            local cell
            if not game then
                cell = 'price not attempted (no GameInstance)'
            elseif not tdbid then
                cell = 'price not attempted (no item id)'
            else
                -- CET DROPS THE LEADING GameInstance ON A STATIC. Measured: "Function
                -- 'CalculateBuyPrice' requires 3 parameter(s)" against redscript's 4-arg signature.
                -- The 4-arg form stays as a fallback so a build that wants it still prices.
                local price, okP = try(function()
                    return RPGManager.CalculateBuyPrice(npc, ItemID.FromTDBID(tdbid), 1.0)
                end)
                if not okP and game then
                    price, okP = try(function()
                        return RPGManager.CalculateBuyPrice(game, npc, ItemID.FromTDBID(tdbid), 1.0)
                    end)
                end
                if okP then
                    priced = priced + 1
                    cell   = tostring(price) .. ' eddies'
                else
                    priceErr = priceErr or lastErr
                    cell     = 'price FAILED'
                end
            end
            L('      %-44s %s', tostring(label), cell)
            shown = shown + 1
        end
    end
    if shown == 0 then L('      (no explicit rows resolved)') end
    L('      names via: %s   priced: %d/%d%s', tostring(labelVia or 'n/a'), priced, shown,
      priceErr and ('   first price error: ' .. priceErr) or '')

    -- [6] Does MarketSystem bind, and has V already opened this shop? GetInstance + GetVendor are both
    -- non-mutating (marketSystem.swift:70) -- this is the gate that decides live vs catalog at runtime.
    -- Same CET rule as CalculateBuyPrice: measured "requires 0 parameter(s)" against redscript's
    -- GetInstance(gameInstance). The GameInstance arg is dropped.
    local msInst, okMsI = try(function() return MarketSystem.GetInstance() end)
    if (not okMsI or not msInst) and game then
        msInst, okMsI = try(function() return MarketSystem.GetInstance(game) end)
    end
    if not okMsI or not msInst then
        L('[6] MarketSystem.GetInstance -> FAILED: %s', lastErr)
    else
        local v, okGV = try(function() return msInst:GetVendor(npc) end)
        L('[6] MarketSystem.GetInstance():GetVendor(npc) -> %s',
          (not okGV) and 'FAILED'
                     or (v and 'a Vendor EXISTS -- V has opened this shop; the live read is free here'
                            or 'nil -- never opened; catalog route only, as designed'))
    end

    -- [7] RunItemArrayQuery is the randomized half of the catalog, and its out-param is the second
    -- open question in the doc. Try both CET conventions and report which returns records.
    if (tonumber(nQuery) or 0) > 0 then
        local qid = try(function() return vrec:GetItemQueriesItem(0):Query():GetID() end)
        local ts  = try(function() return Game.GetTransactionSystem() end)
        if not ts and game then
            ts = try(function() return GameInstance.GetTransactionSystem(game) end)
        end
        local player = try(function() return Game.GetPlayer() end)
        if not (qid and ts and player) then
            L('[7] RunItemArrayQuery -> skipped (no query id / transaction system / player)')
        else
            local function describe(r, ok)
                if not ok then return 'FAILED' end
                if type(r) == 'table' then return string.format('table, %d records', #r) end
                return type(r) .. (r == nil and ' (nil)' or '')
            end
            -- A: out arg skipped, returned instead (CET's documented convention).
            local rA, okA = try(function() return ts:RunItemArrayQuery(qid, {}, false, player) end)
            L('[7a] RunItemArrayQuery(qid, ...)        -> %s', describe(rA, okA))
            -- B: out arg passed as a placeholder.
            local rB, okB = try(function() return ts:RunItemArrayQuery({}, qid, {}, false, player) end)
            L('[7b] RunItemArrayQuery({}, qid, ...)    -> %s', describe(rB, okB))
        end
    else
        L('[7] no item queries on this vendor -- the explicit list IS the whole catalog here.')
    end

    -- [8] THE SHIPPED READ, through the same button. Steps 1-7 prove the engine calls; this proves
    -- the function the context build will actually call -- routing, collapse, money filter, cap.
    do
        local items, known, source, total = stockOf(npc)
        L('[8] VendorStockOf -> known=%s source=%s  %d shown / %d distinct',
          tostring(known), tostring(source ~= '' and source or 'none'),
          items and #items or 0, tonumber(total) or 0)
        -- THE ITEM TYPE IS THE POINT OF THIS COLUMN. It is the one read here that no headless test
        -- can reach (ItemType_Record via CET), and the whole pick rests on it: with every row typed
        -- '' the sample silently degrades to the stock prefix that gave a gun shop no guns. So count
        -- what came back typed, and say so rather than leaving it to be eyeballed.
        local typed, kinds, order = 0, {}, {}
        for _, it in ipairs(items or {}) do
            local t = (type(it.itype) == 'string' and it.itype ~= '') and it.itype or '(none)'
            if t ~= '(none)' then typed = typed + 1 end
            if not kinds[t] then kinds[t] = 0; order[#order + 1] = t end
            kinds[t] = kinds[t] + 1
            L('      %-44s %-18s %d eddies%s', tostring(it.name), t, tonumber(it.price) or 0,
              (it.qty or 1) > 1 and (' x' .. it.qty) or '')
        end
        local spread = {}
        for _, t in ipairs(order) do spread[#spread + 1] = t .. ' x' .. kinds[t] end
        L('      typed: %d of %d  |  %s', typed, items and #items or 0, table.concat(spread, ', '))
        if items and #items > 0 and typed == 0 then
            L('      *** NO ITEM TYPE ON ANY ROW -- the pick fell back to stock order (world::Sample)')
        end
        -- The two collapse bugs are only visible against [5]: money gone, duplicates merged.
        L('      (money filtered, duplicates merged by id AND by display name -- compare against [5])')
    end

    -- THREE outcomes, not two. A GameInstance we failed to fetch is OUR bug, not a verdict on the
    -- engine -- the first run called that BLOCKED and was wrong.
    if okById and shown > 0 and priced > 0 then
        L('verdict: CATALOG ROUTE WORKS -- statics bind, records resolve, prices compute. Build vendor-stock.md S2.')
    elseif okById and shown > 0 then
        L('verdict: RECORDS OK, PRICING UNPROVEN -- the catalog reads; only CalculateBuyPrice is unanswered.')
    else
        L('verdict: BLOCKED at the record read -- see the FAILED line above.')
    end
    L('(nothing mutating was called: no GetVendorItemsForSale, no GetOrAddVendor, no save write)')
    return lines
end

-- -------------------------------------------------------------------------
-- VENDOR BUY PROBE: does TransferItem actually move a shop's goods to V, and does the thing arrive
-- USABLE? Gate for docs/design/item-transfer.md S9.
--
-- THIS ONE MUTATES, which is why it is not a step inside ProbeVendor -- that probe's closing line
-- promises nothing was written, and it has to stay true.
--
-- NOTHING IS LEFT ON V. The item is handed back in the same press, including when the inspection
-- throws (PropProbe's rule, and for the same reason: a probe that leaves goods in the player's
-- inventory is a bug report, not a measurement). The hand-back is reported separately -- if it
-- fails, V keeps one item and the log says so rather than implying a clean run.
--
-- NO MONEY MOVES. Payment is NCNMoneyPrompt's already-shipped path; this measures only the half
-- that does not exist yet.
-- -------------------------------------------------------------------------
function VendorProbes.ProbeVendorBuy(npc)
    local lines = {}
    local function L(fmt, ...) lines[#lines + 1] = string.format(fmt, ...) end
    local lastErr = ''
    local function try(fn)
        local ok, v = pcall(fn)
        if ok then lastErr = ''; return v, true end
        lastErr = tostring(v):gsub('^.-:%d+:%s*', '')
        return nil, false
    end

    if not IsDefined(npc) then return { 'no NPC' } end

    -- WHO, ALWAYS, AND BEFORE ANY BAIL. The first run printed one line -- "vendor inventory is
    -- empty" -- which cannot distinguish "aimed at the wrong shopkeeper" from "GetItemList does not
    -- work", and the second would mean the shipped live route silently degrades to catalog forever.
    local who = try(function() return npcLabel(npc) end) or '?'
    local rec = require('NCNNatives').RecordOf(npc)
    local rid = (rec and rec.name ~= '') and rec.name or '?'
    L('body: %s   record=%s', tostring(who), tostring(rid))

    local isV
    if not pcall(function() isV = npc:IsVendor() end) or isV ~= true then
        L('IsVendor() -> %s  -- aim at a shopkeeper and press again.', tostring(isV))
        return lines
    end

    local ts     = try(function() return Game.GetTransactionSystem() end)
    local player = try(function() return Game.GetPlayer() end)
    if not (ts and player) then
        L('no TransactionSystem / player -- %s', lastErr); return lines
    end

    -- HAS V EVER OPENED THIS SHOP? Non-mutating, and it is the difference between the two readings
    -- of an empty inventory: no Vendor object means never opened (expected empty, wrong body to
    -- test on); a Vendor object WITH an empty inventory means GetItemList is not seeing the shelves.
    local vendor = try(function() return MarketSystem.GetInstance():GetVendor(npc) end)
    L('Vendor object: %s', vendor and 'EXISTS -- V has opened this shop' or 'nil -- never opened')

    -- What the SHIPPED read makes of this body, so the probe and the live path cannot disagree
    -- silently.
    do
        local items, known, source, total = stockOf(npc)
        L('VendorStockOf -> known=%s source=%s %d/%d', tostring(known),
          tostring(source ~= '' and source or 'none'), items and #items or 0, tonumber(total) or 0)
    end

    -- PICK A GUN, NOT AMMO. "Does it arrive usable" is only answerable on something carrying stat
    -- modifiers, and FillVendorInventory applies those to non-single-instance goods only. Dearest of
    -- the first dozen is a cheap way to land on a weapon.
    -- (bool, array) -- the DECLARED return first, out params after (orphans.swift:18087). Taking the
    -- first value yields a boolean, which is what the previous run measured.
    local list, okL = try(function()
        local a, b = ts:GetItemList(npc)
        return (type(a) == 'table') and a or b
    end)
    L('GetItemList(vendor) -> %s%s', okL and (type(list) == 'table'
        and string.format('table, %d entries', #list) or type(list)) or 'FAILED',
      (not okL) and (': ' .. lastErr) or '')
    -- THE SHELF IS ONLY STOCKED AS A SIDE EFFECT OF THE CALL WE REMOVED. FillVendorInventory is what
    -- GiveItems the stock onto the entity, and it runs only from GetItemsForSale/GetMoney/
    -- OnVendorMenuOpen -- while m_inventoryInit is NOT persistent, so it resets every time the body
    -- streams in. An empty entity is therefore the NORMAL state for a vendor whose shop UI is not
    -- open, and no pure read of the entity can ever see the roll.
    --
    -- m_stock is where the roll actually lives: `private persistent let m_stock: [SItemStack]`
    -- (vendor.swift:12). A PROPERTY read touches no method, so it cannot LazyInitStock and cannot
    -- regenerate -- unlike GetStock(), which does both. If this comes back populated, the live route
    -- has a safe source after all.
    -- THE VENDOR DOES NOT NEED TO HOLD IT. A purchase gives V an item off a TweakDB id; whether the
    -- shopkeeper's entity is carrying one is irrelevant, and sourcing from the entity was my mistake
    -- -- FillVendorInventory only stocks it as a side effect of the call we removed, so it is empty
    -- by default and this probe kept bailing before it measured anything.
    --
    -- Three sources, best first, so the test always runs: the entity if it happens to be stocked,
    -- m_stock (the persistent roll -- a PROPERTY read, so no LazyInitStock and no regenerate), else
    -- the catalog, which is what the prompt is built from anyway.
    local ids, idSrc = {}, 'none'
    if type(list) == 'table' and #list > 0 then
        for _, d in ipairs(list) do
            local id = try(function() return d:GetID() end)
            if id then ids[#ids + 1] = id end
        end
        idSrc = 'entity inventory'
    end
    if #ids == 0 and vendor then
        local stock, okS = try(function() return vendor.m_stock end)
        L('vendor.m_stock (property read) -> %s%s',
          okS and (type(stock) == 'table' and string.format('table, %d stacks', #stock)
                                          or type(stock)) or 'FAILED',
          (not okS) and (': ' .. lastErr) or '')
        for _, s in ipairs((type(stock) == 'table') and stock or {}) do
            local id = try(function() return s.itemID end)
            if id then ids[#ids + 1] = id end
        end
        if #ids > 0 then idSrc = 'm_stock' end
    end
    if #ids == 0 then
        local vrec = try(function() return npc:GetRecord():VendorID() end)
        -- EXTRA PARENS TRUNCATE TO ONE VALUE. `try` returns (value, ok), and a bare call in an
        -- argument list spills BOTH -- so tonumber got the boolean as its BASE and threw. Four sites
        -- had it; this is the whole class.
        local n    = vrec and tonumber((try(function() return vrec:GetItemStockCount() end))) or 0
        for i = 0, math.min(n - 1, 39) do
            local tid = try(function() return vrec:GetItemStockItem(i):Item():GetID() end)
            if tid then
                local id = try(function() return ItemID.FromTDBID(tid) end)
                if id then ids[#ids + 1] = id end
            end
        end
        if #ids > 0 then idSrc = 'catalog record' end
    end

    if #ids == 0 then
        L('no item id from entity, m_stock or catalog -- nothing to test with.'); return lines
    end
    L('source for the transfer test: %s (%d ids)', idSrc, #ids)
    local pick, pickName, pickPrice = nil, '?', -1
    for i = 1, math.min(#ids, 12) do
        local id    = ids[i]
        local price = try(function() return RPGManager.CalculateBuyPrice(npc, id, 1.0) end)
        price = tonumber(price) or 0
        if price > pickPrice then
            local rec  = try(function() return TweakDBInterface.GetItemRecord(ItemID.GetTDBID(id)) end)
            local name = rec and try(function() return GetLocalizedTextByKey(rec:DisplayName()) end)
            if type(name) == 'string' and name ~= '' then
                pick, pickName, pickPrice = id, name, price
            end
        end
    end
    if not pick then L('no nameable item in the first 12 rows'); return lines end
    L('picked: %s (%d eddies at multiplier 1.0)', pickName, pickPrice)

    -- Quantity is the ground truth for "did it move". The bool is what TransferItem CLAIMS.
    local before = tonumber((try(function() return ts:GetItemQuantity(player, pick) end))) or 0
    L('[1] V holds %d of these before', before)

    local function statsOf(who, label)
        local d = try(function() return ts:GetItemData(who, pick) end)
        if not d then return label .. '=(no itemData)' end
        local pl = try(function() return d:GetStatValueByType(gamedataStatType.PowerLevel) end)
        local q  = try(function() return d:GetStatValueByType(gamedataStatType.Quality) end)
        return string.format('%s power=%s quality=%s', label,
                             pl and string.format('%.0f', pl) or '?',
                             q  and string.format('%.0f', q)  or '?')
    end
    L('[2] on the shelf: %s', statsOf(npc, 'vendor'))

    -- THE MEASUREMENT. TransferItem needs the vendor to actually hold it; GiveItem does not, and
    -- GiveItem is what a purchase off a catalog id would use. Pick by which source we got the id
    -- from, and say which ran -- they are different calls with different answers.
    local moved, okT, call
    if idSrc == 'entity inventory' then
        call = 'TransferItem(vendor -> V, 1)'
        moved, okT = try(function() return ts:TransferItem(npc, player, pick, 1) end)
    else
        call = 'GiveItem(V, 1)'
        moved, okT = try(function() return ts:GiveItem(player, pick, 1) end)
    end
    L('[3] %s -> %s', call, okT and tostring(moved) or ('FAILED: ' .. lastErr))

    local after = tonumber((try(function() return ts:GetItemQuantity(player, pick) end))) or 0
    L('[4] V holds %d after  (delta %+d)', after, after - before)
    if after > before then
        L('[5] in V hands: %s', statsOf(player, 'V'))
    else
        L('[5] nothing arrived -- the bool above is what TransferItem claims, [4] is what happened')
    end

    -- ALWAYS TAKE IT BACK OFF V, whatever [3]..[5] did. RemoveItem for the GiveItem case (there is
    -- no counterparty to return it to); TransferItem back to the shelf for the other.
    if after > before then
        local back, okB
        if idSrc == 'entity inventory' then
            back, okB = try(function() return ts:TransferItem(player, npc, pick, 1) end)
        else
            back, okB = try(function() return ts:RemoveItem(player, pick, 1) end)
        end
        local final = tonumber((try(function() return ts:GetItemQuantity(player, pick) end))) or 0
        L('[6] taken back -> %s   V now holds %d %s', okB and tostring(back) or 'FAILED',
          final, (final == before) and '(clean)' or '*** V KEPT ONE -- remove it manually ***')
    else
        L('[6] nothing to take back')
    end

    L('verdict: %s', (after > before)
        and ('THE ITEM LANDS via ' .. call .. ' -- item-transfer.md S3 can be built on it.')
        or  ('THE ITEM DID NOT LAND via ' .. call .. ' -- see [3]/[4]; S3 needs another route.'))
    L('(no money moved -- payment is NCNMoneyPrompt, already shipped)')
    return lines
end

return VendorProbes
