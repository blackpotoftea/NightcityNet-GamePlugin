--[[
npc/Actions.lua -- NPC actions (was the action/money block of init.lua).

ONE implementation, TWO callers: the LLM's [ACTION: ...] tag (via Actions.Apply in
the event dispatch) and the debug menu's buttons. A second copy of "who follows,
pays, moves -- and who remembers it" is the bug this codebase keeps paying for, so
it lives here once.

follow / leave / move / distract / enter+exit vehicle, plus money-as-an-action
(give / request / pay, which carries an amount so it routes through the parser, not
an equality test).

Sibling modules are injected via Actions.Init as upvalue locals, so the bodies read
them by plain name -- byte-identical to when they lived in init.lua.
]]

local json = require('lib/json')

-- Pure: an event carries a body as its id (`actorEid = Eid.ForEvent(npc)`), never the handle.
local Eid = require('identity/Eid')

-- The native AI order queue (walks and turns, order-queue-native.md), the adult switch, the game clock.
local NCN = require('NCNNatives')
local Bodies = require('identity/Bodies')   -- who is near, who V aims at: native rows as bodies

-- WHICH VERB, AND DOES IT NEED A BODY: neither is decided here any more. native/src/action/ActionCatalog
-- resolves the tag once and the `action` event carries `verb` (a catalog id, '' when it is not a verb),
-- `tail` and `needsBody`. Gone with it: data/actions.json and its second reader here, the 54-test
-- spelling chain, and ActionArgs' alias map -- four lists of what a verb is called, and they drifted.
-- docs/design/action-catalog.md · docs/design/npc-materialised-virtual.md

-- Injected by Actions.Init (upvalues; set before any Apply call).
local AIControl, Events, NCNMoneyPrompt, AnimLibrary
local Phone            -- injected: the one SMS door (phone/Phone.lua); absent = texts and contacts no-op
local Call             -- injected: the voice-call channel; absent = [ACTION: call] no-ops and says so
local Reply            -- injected: the exchange engine; absent = [ACTION: reach out] no-ops and says so
local MintPerson       -- injected: NCN.MintPerson; absent = a person the tag names cannot be made
local Keep             -- injected: NCN.KeepPerson; absent = a crowd voucher is not kept before they vouch
local BodyForId        -- injected: Bodies.WithNpcId; absent = a nearby person reached is not kept
local PinToFriend      -- injected: FollowUp.OnPinShared; absent = a shared pin goes to V's map only
local ArriveAt         -- injected: npc/Arrive.To; absent = [ACTION: come over] no-ops and says so
local AnimDouble       -- injected: V's stand-in, so `stop` gives V their body back with the scene
local ProgressBar      -- injected: the game's HUD transfer bar; absent = transfers move instantly
local Consent          -- injected: may these two start, and why not (intimacy/Consent.lua)
local PickIntimatePose -- injected: resolves the opening pose before either body is mounted
local RequestSelfie    -- injected: phone/Selfie's composer, with the turn's CHANNEL already decided
local ArgsBegin        -- injected: ActionArgs.Begin; absent = every verb dispatches with no argument
local ParseTail        -- injected: NCN.ParseActionTail; absent = the tail verbs refuse and say so

local Actions = {}

-- ==========================================================================
-- THE EYE TELL.
--
-- Some actions land somewhere INVISIBLE: the wallet, the phone, the map -- the world does not move.
-- The NPC's optics flicker so the player sees that something happened, in the world, on them,
-- instead of only in a log line. The colour is THEIRS (authored profile, else a hash of their npcId,
-- decided in the DLL); the ACTION is said with length, because one channel cannot carry both
-- (docs/design/npc-eye-vfx.md S4, §11).
--
-- Only invisible actions get one. follow / move / vehicle / anim already show themselves -- a glow
-- on those is noise that makes the money tell mean nothing.
--
-- Cosmetic and therefore never load-bearing: a refusal is said, and nothing here may change whether the
-- action itself happened.
local GLOW_FLICK = 0.8    -- a transaction: one beat
local GLOW_HOLD  = 8.0    -- they are waiting on V's answer; the decision breaks it early

local function startGlow(npc, seconds)
    if not IsDefined(npc) then return end
    local ok, _, _, why = require('NCNNatives').BodyEffectColor(npc, seconds)
    if not ok then print('[NCN][eyefx] the tell did not start -- ' .. tostring(why)) end
end

-- End it early. Stops by BODY, never by effect name: the colour can have moved since it started.
-- A body, or the eid recorded when a card opened: a body read again 30 s later may be somebody else's slot.
local function stopGlow(npc)
    if type(npc) == 'string' then
        if npc ~= '' then require('NCNNatives').BodyEffectStop(npc) end
        return
    end
    if not IsDefined(npc) then return end
    require('NCNNatives').BodyEffectStop(npc)
end


-- True if the NPC is currently in a workspot (sitting / leaning / using a device / dancing).
-- Used to guard Follow/Join so we don't yank a seated NPC into following.
local function npcInWorkspot(npc)
    if not IsDefined(npc) then return false end
    local ok, v = pcall(function() return Game.GetWorkspotSystem():IsActorInWorkspot(npc) end)
    return ok and v == true
end

-- WHOSE workspot, which is the question the follow path actually needs. `npcInWorkspot` above answers
-- "mounted on something" and is blind to the difference that decides whether displacing them is
-- repair or vandalism: a pose WE started sits on a device we spawned at their feet and delete
-- afterwards, so once it is gone nothing pulls them anywhere; a community spot is baked sector data
-- that pins their place back and cannot be taken away. Only the second earns a teleport.
--
-- CurrentActionInfo is exactly "the action WE triggered on this body", so ownership is already
-- tracked and needs no new probe. It is also true for a pose we walked them into on real furniture --
-- a chair is not a crowd attractor either, and the catch-up detector is still the backstop if one
-- ever turns out to hold them.
local function ourWorkspot(npc)
    if not (IsDefined(npc) and AnimLibrary and AnimLibrary.CurrentActionInfo) then return false end
    local info
    local ok, err = pcall(function() info = AnimLibrary.CurrentActionInfo(npc) end)
    if not ok then
        print('[NCN][anim] CurrentActionInfo threw, treating the spot as not ours: ' .. tostring(err))
        return false
    end
    return info ~= nil
end

-- Turn `npc` hostile toward `towards` -- the [ACTION: distract] / debug "Distract" path.
--
-- The body came from AIActionHelper.TryChangingAttitudeToHostile (aiActionHelper.swift:190), but only
-- its SetAttitude line: the engine's refuses a friendly, non-puppet, inactive or non-aggressive case
-- and reports which. Ours forces the flip every time, so read no "try" into it -- a friendly NPC
-- turns too. Arg order is the engine's (targetAgent, ownerAgent, attitude), same as all four of its
-- own call sites.
local function turnHostile(npc, towards)
    if not (IsDefined(npc) and IsDefined(towards)) then return end
    local ok = pcall(function()
        local attOwner  = npc:GetAttitudeAgent()
        local attTarget = towards:GetAttitudeAgent()
        attOwner:SetAttitudeTowardsAgentGroup(attTarget, attOwner, EAIAttitude.AIA_Hostile)
    end)
    if not ok then
        print('[NightCityNet] turnHostile: pcall failed')
    end
end

-- WHO THEY ARE. The canonical character key: what the memory store, the profile loader and the voice
-- all file this NPC under. Everything below that records something against an NPC goes through it --
-- the eddies, the map pin, the phone contact, the body swap -- so there is one key, not four.
--
-- NCN.NpcIdOf = the voiceTag, or anon_<eid> for a crowd body. NOT NCN.VoiceKeyOf -- a crowd
-- NPC's is a shared bank tag ("citizen"), so the eddies would file under the bank, not the person.
local function npcIdOf(ent)
    if not IsDefined(ent) then return nil end
    local id = NCN.NpcIdOf(ent)
    return (type(id) == 'string' and id ~= '') and id or nil
end

-- WHAT TO CALL THEM. NCN.NameOf, keyed by the id above -- never the record LABEL, which is one tag
-- shared by every crowd body drawing that record. The card read "Isabella Crawford wants 750 eddies"
-- at Carly Bates, and the memory filed the payment under the stranger's name (told in full, and
-- pinned, at tests/test_actions_eyefx.lua S7).
--
-- The label is STILL the last resort, deliberately: with no id and no name it is the only text that
-- came off this body at all, and a shared name beats "someone".
local function npcNameOf(ent)
    if not IsDefined(ent) then return 'someone' end
    local NCN = require('NCNNatives')
    local id = npcIdOf(ent)          -- a non-empty string, or nil
    if id then
        local name = NCN.NameOf(id, ent)
        if name ~= '' then return name end
    end
    local label = NCN.BodyName(ent)
    return label ~= '' and label or 'someone'
end

--- WHO IS ACTING, NAMED, for a turn that may have no puppet. `npcNameOf(nil)` is 'someone', which is
--- right for a stranger nobody identified and WRONG for a phone verb: the id is known, so the name
--- is too, and "someone had Panam message V" is a durable row about nobody. NCN.NameOf takes the id
--- alone -- it only reaches for a body when the id is empty.
local function actorNameOf(ent, actorId)
    if IsDefined(ent) then return npcNameOf(ent) end
    if type(actorId) == 'string' and actorId ~= '' then
        local name = require('NCNNatives').NameOf(actorId, nil)
        if name ~= '' then return name end
    end
    return 'someone'
end

-- ==========================================================================
-- MONEY, AS AN ACTION.
--
-- The transaction PRIMITIVES stay in AIControl (GiveMoneyToPlayer/GiveMoneyToNpc/TransferMoney -- thin
-- TransactionSystem wrappers, next to MakeFollower/EnterVehicle and the rest). What lives HERE is the
-- action-level orchestration: turn a tag into roles, move the eddies, and record ONE durable memory of
-- it. (Why one implementation and not two: file header.)
--
-- A give-money action is an event PRODUCER (events-to-native.md §8): the instant it succeeds it
-- knows the semantics -- who paid, who was paid, how much -- so it Emits the memory right here rather
-- than leaving it to be reverse-engineered by watching the wallet total move.

-- The OTHER person for pay npc / walk up to / intimate. `who` is an exact npcId (phase two) or a
-- name (a money tag). Named and not matched is a refusal -- only an unnamed target takes V's aim,
-- then the nearest. -> body | nil, why
local function resolveOtherNpc(payer, who)
    local payerId = npcIdOf(payer)
    local scan
    -- Payer excluded by entity, so they cannot take one of the 8 slots. los: act only on the seen.
    local okScan, errScan = pcall(function() scan = Bodies.Nearby(25.0, 8, payer, nil, true) end)
    if not okScan then print('[NightCityNet] nearby scan threw: ' .. tostring(errScan)) end
    local rows = {}
    for _, r in ipairs(type(scan) == 'table' and scan or {}) do
        if r.npcId ~= payerId and IsDefined(r.npc) then rows[#rows + 1] = r end
    end

    local want = tostring(who or '')
    if want ~= '' then
        for _, r in ipairs(rows) do
            if r.npcId == want then return r.npc end
        end
        -- ItemMatch's rule for a name: exact, else a unique substring, else refuse.
        local names = {}
        for i, r in ipairs(rows) do names[i] = tostring(r.name or '') end
        local NCN = require('NCNNatives')
        local m = (type(NCN) == 'table' and type(NCN.ItemMatch) == 'function') and NCN.ItemMatch(want, names) or nil
        if type(m) ~= 'table' then return nil, 'no matcher native' end
        local idx = tonumber(m.index) or 0
        if idx >= 1 and idx <= #rows then return rows[idx].npc end
        return nil, tostring(m.why or 'no match')
    end

    local aim
    local okAim, errAim = pcall(function() aim = Bodies.LookedAt() end)
    if not okAim then print('[NightCityNet] look-at read threw: ' .. tostring(errAim)) end
    if IsDefined(aim) and npcIdOf(aim) ~= payerId then return aim end
    if rows[1] then return rows[1].npc end
    return nil, 'nobody else nearby'
end

-- ==========================================================================
-- SELLING V SOMETHING.  docs/design/item-transfer.md
--
-- The money half already exists below (requestMoneyFromPlayer): a native yes/no card whose DECISION
-- moves the eddies and writes the memory. A sale is that, plus an item on the paid branch, minus one
-- assumption that would rob V -- see the balance check.
--
-- ONE ROUND TRIP. The stock is already in the NPC's prompt, so this is an EFFECT the model emits, not
-- a question it asks us. Nothing here calls the LLM.

-- WHICH ITEM AND HOW MANY is native/src/action/ActionTail's now; `Apply` hands the answer down as
-- `{ kind='item', verb, item, qty }`, count cap included. docs/design/action-tail-to-native.md

-- Resolve what the model NAMED against what this vendor actually deals in.
--
-- NEVER a TweakDB name search. An NPC saying "sure, a Malorian" must FAIL if it is not in their
-- catalog -- a name lookup would mint it, and that is how an NPC hands V a quest item or a gun from
-- another shop's table. The uncapped list is the gate.
--
-- Ambiguity is a refusal, not a coin flip: two guns containing "unity" means we do not know which.
---@return table|nil row  { id, name, price, qty }
---@return string why     '' | 'no stock' | 'no match' | 'ambiguous'
local function findVendorItem(npc, text)
    if not (IsDefined(npc) and type(text) == 'string' and text ~= '') then return nil, 'no match' end
    local items
    pcall(function() items = NCN.VendorStockOf(npc, { all = true }) end)
    if type(items) ~= 'table' or #items == 0 then return nil, 'no stock' end

    -- THE CATALOGUE IS STILL THE SOURCE. Only the JUDGEMENT moved to native/src/action/ItemMatch.h --
    -- NCN.FindItem is NOT a substitute here, because it resolves against what a body is
    -- CARRYING and a shopkeeper's entity is empty by design (vendor-stock.md §6b). Swapping it in
    -- would leave every vendor in the city stocking nothing.
    --
    -- Native so the routine's `trade` step and this tag cannot drift apart on what "ambiguous" means.
    local names = {}
    for i, it in ipairs(items) do names[i] = tostring(it.name) end

    -- THE WRAPPER ITSELF MAY BE ABSENT, not just the native under it. NCNNatives always defines
    -- these, but a module that fails to compile makes `require` hand back something else entirely --
    -- and an uncaught "attempt to call a nil value" here kills the sale mid-turn rather than
    -- refusing it. Same shape Reds.Call guards for redscript.
    local NCN = require('NCNNatives')
    local m = (type(NCN) == 'table' and type(NCN.ItemMatch) == 'function')
              and NCN.ItemMatch(text, names) or nil
    -- NO DLL IS A REFUSAL. A local matcher kept as a fallback is the second implementation this
    -- change exists to delete, and it would drift silently -- the failure nobody notices.
    if type(m) ~= 'table' then
        print('[NCN][sell] no trade native -- cannot resolve "' .. tostring(text) .. '"')
        return nil, 'no match'
    end

    local idx = tonumber(m.index) or 0
    if idx >= 1 and idx <= #items then return items[idx], '' end
    local why = tostring(m.why or '')
    return nil, (why ~= '') and why or 'no match'
end

-- Hand `qty` of `id` to V. A mint, not a move: a purchase does not require the shopkeeper to be
-- physically carrying it, and measured 2026-08-03 their entity almost never is. NCN.WriteInventoryGive, so
-- the count decides whether it landed, not GiveItem's bool.
--
-- MEASURED CAVEAT: the item arrives at power=0 quality=1 -- a base item with no stat roll, because
-- the modifiers vanilla applies live in FillVendorInventory, the call we do not make. Fine for
-- consumables and ammo; a weapon arrives junk-tier. item-transfer.md S9.
local function giveItemToPlayer(id, qty)
    local okP, player = pcall(function() return Game.GetPlayer() end)
    if not okP then print('[NCN][give] GetPlayer threw: ' .. tostring(player)); return false end
    local g, why = NCN.WriteInventoryGive(player, id, qty)
    if not (g and g.ok == true) then print('[NCN][give] ' .. tostring(g and g.detail or why)) end
    return (g and g.ok) == true
end

-- SELL: name a price, take the answer, hand over the goods.
--
-- WHY THE BALANCE IS CHECKED BEFORE THE CARD. GiveMoneyToNpc moves what V CAN SPARE and returns it --
-- correct for a request, theft for a sale: V pays 200 of a 500 price and gets nothing. So we refuse
-- up front, re-check on the yes branch (the balance can move while the card is up), and refund if it
-- moved short. Money never leaves V without goods.
-- ==========================================================================
-- ONE TRANSACTION PER TRANSACTION.
--
-- EVERY money-moving action has this bug, not just the sale. Measured 2026-08-03 18:03:56: V bought a
-- Cirrus Cola Classic; the purchase fired its EventTurn -- "(pays 5 eddies and takes the Cirrus Cola
-- Classic)" -- and four seconds later the model's closing line, "There you go. Stay dry out here.",
-- carried [ACTION: Sell Cirrus Cola Classic] a SECOND time and opened a second card. V pressed N.
-- Pressing Y would have charged them twice for one drink.
--
-- The model is not misbehaving. It is told to tag a sale when it hands something over, and its line
-- IS handing something over. requestMoneyFromPlayer has exactly the same shape -- it fires
-- "(hands you N eddies)" and the reply to THAT can carry [ACTION: Request Money N] again -- and so
-- does every give/pay branch. So the guard belongs here, once, not at each call site.
--
-- The echo is designed out at three levels: the template says the deal is closed, the follow-up turns
-- are worded in the PAST tense so there is nothing left to complete, and this is the backstop that
-- does not depend on either being obeyed.
--
-- Keyed on npc + WHAT, never on the npc alone: buying a cola then a coffee, or paying 500 then 200,
-- are ordinary. Short, because a genuine second round is a real thing V might want -- and when it
-- does block one it SAYS so, because a transaction that silently does not happen is the same class
-- of bug as the double.
-- THE GUARD IS NATIVE NOW -- native/src/companion/Trade.h, reached through NCN.TradePlan / TradeSettle.
-- It was a Lua table with an os.clock() in it, and the routine's `trade` step needs the same window:
-- two tables cannot see each other, so a routine and a spoken line would each have charged V once.
-- The window itself, and what arms it, live there (docs/design/item-transfer.md §5a).
--
-- These two wrappers keep the four call sites reading as they did, and give a missing DLL ONE answer
-- instead of four.

--- True when this exact transaction just happened and this is the echo.
---
--- NO DLL MEANS NO GUARD, AND IT SAYS SO. Refusing every transaction when the brain is down would
--- make a missing DLL look like a broken shop; letting them through loses only the repeat brake,
--- which is the cheaper failure -- but it must never be a silent one.
local function txnIsEcho(npcId, sig)
    local NCN = require('NCNNatives')
    local plan = (type(NCN) == 'table' and type(NCN.TradePlan) == 'function')
                 and NCN.TradePlan({ npcId = tostring(npcId or ''), sig = tostring(sig),
                                     needsPrice = false, nowS = os.clock() }) or nil
    if type(plan) ~= 'table' then
        print('[NCN][txn] no trade native -- the repeat guard is NOT running')
        return false, 0
    end
    return plan.refuse == 'echo', tonumber(plan.agoS) or 0
end

--- Shadow this transaction so its echo is refused.
---
--- `amount` is what MOVED, and it is both sides of the settlement on purpose: these callers have no
--- goods leg, so "the transaction happened" simply means eddies changed hands. A request that moved
--- less than it asked for still happened -- V handed over what they had, and asking again for the
--- full sum is the repeat this exists to stop. Absent means a moneyless action (a gift).
---
--- SO THE SETTLEMENT IS ALWAYS `sold` BY CONSTRUCTION, and that is deliberate rather than sloppy:
--- these four callers decide for themselves whether the thing happened, and only call this once it
--- did. The machine's short-payment and goods-failed branches belong to NCN.WriteTrade, which has a
--- goods leg to fail. What is checked here is that the answer really was `sold` -- a payload that
--- settles as anything else records NOTHING, and the guard is silently disarmed.
---@return boolean recorded  false = the window was NOT armed; the next identical tag will go through
local function txnRecord(npcId, sig, amount)
    local moved = math.max(0, math.floor(tonumber(amount) or 0))
    local NCN = require('NCNNatives')
    local s = (type(NCN) == 'table' and type(NCN.TradeSettle) == 'function')
              and NCN.TradeSettle({ npcId = tostring(npcId or ''), sig = tostring(sig),
                                    price = moved, paid = moved, goodsMoved = true,
                                    nowS = os.clock() }) or nil
    if type(s) ~= 'table' or s.outcome ~= 'sold' then
        print(('[NCN][txn] settle did not record %s (%s) -- the repeat guard is NOT armed')
              :format(tostring(sig), type(s) == 'table' and tostring(s.outcome) or 'no dll'))
        return false
    end
    return true
end

--- A card is already up: a second one would answer the wrong question, and whichever the player
--- reads, one of the two is charged blind.
local function cardBusy()
    if NCNMoneyPrompt and NCNMoneyPrompt.IsOpen and NCNMoneyPrompt.IsOpen() then
        print('[NCN][txn] a money card is already open -- ignoring this one')
        return true
    end
    return false
end

-- ==========================================================================
-- THE TRANSFER BAR -- the eddies move when the bar COMPLETES.
--
-- The thing on screen IS the transfer, not a decoration over one that already happened. So a
-- transfer the player watched get interrupted did not happen, and the NPC remembers that.
--
-- THE BAR IS THEATRE; THE TRANSACTION IS NOT. When no bar can be had -- a quickhack owns it, the
-- HUD is down, the bar (the DLL's NCN.RunBar) was never injected -- the money moves immediately, exactly as it
-- did before. Losing the animation must never lose the transaction. But once a bar IS running it
-- is the only thing that pays, because paying anyway would contradict the screen.
--
-- EVERY DIRECTION V'S OWN WALLET IS IN gets one -- the approved request, an NPC paying V, and the
-- debug menu's direct gives, which exist to show what the player would see. Only NPC->NPC is left
-- out: that is somebody else's business, and V may not be present to watch a bar at all.
local _barSeconds = 2.5

--- ui.transfer_bar_seconds, applied from config at boot (init.lua). Returns what is in force, so a
--- bad value reports the number actually used rather than the one that was asked for.
function Actions.SetTransferBarSeconds(seconds)
    local n = tonumber(seconds)
    if n and n > 0 then _barSeconds = n
    else print('[NCN][txn] transfer_bar_seconds ' .. tostring(seconds) .. ' ignored -- keeping ' .. _barSeconds) end
    return _barSeconds
end

function Actions.GetTransferBarSeconds() return _barSeconds end

--- Run the transfer bar, then settle. `settle(completed)` is called EXACTLY once on the game
--- thread -- immediately when there is no bar to run, otherwise when the bar ends.
local function throughTransferBar(amount, settle)
    if not (ProgressBar and ProgressBar.Run) then return settle(true) end
    local id, why = ProgressBar.Run({
        -- NO HEADER ON PURPOSE, so the module hands the controller the LocKey it types itself and the
        -- eddie skin does not rest on the enum write landing under LuaJIT. A header of our own would
        -- have left the ONE production caller on the exact path the fallback exists for. The amount
        -- goes on the line beneath, where it costs nothing.
        kind     = 'money',
        bottom   = string.format('%d EDDIES', amount),
        duration = _barSeconds,
        onDone   = function(outcome) settle(outcome == 'completed') end,
    })
    if not id then
        print('[NCN][txn] no transfer bar (' .. tostring(why) .. ') -- settling at once')
        settle(true)
    end
end

local function sellItemToPlayer(npc, want, qty)
    local npcId = npcIdOf(npc)
    -- Hoisted: every branch below emits, and the type renders the vendor's name for the bystanders
    -- who are not the vendor. Read once here rather than per outcome.
    local vendorName = npcNameOf(npc)

    if cardBusy() then return end

    local row, why = findVendorItem(npc, want)
    if not row then
        print('[NCN][sell] ' .. why .. ': ' .. tostring(want))
        Events.Emit('trade.sell', {
            outcome    = (why == 'ambiguous') and 'ambiguous' or 'no_stock',
            vendor     = npcId, vendorName = vendorName, want = want,
            actorEid   = Eid.ForEvent(npc),
        })
        return
    end

    -- Checked once the item is KNOWN, so "a cola" and "Cirrus Cola Classic" count as the same repeat.
    local sig = 'sell|' .. tostring(row.id)
    local echo, ago = txnIsEcho(npcId, sig)
    if echo then
        print(string.format('[NCN][sell] %s was sold %.1fs ago -- ignoring the repeat tag',
                            tostring(row.name), ago))
        return
    end

    local price = (tonumber(row.price) or 0) * qty
    if price <= 0 then
        print('[NCN][sell] no price for ' .. tostring(row.name) .. ' -- the game would not price it'); return
    end

    -- TWO LOCALS, NOT tonumber(). GetMoney answers (amount, known), and a bare call in an argument
    -- list spills BOTH -- so `tonumber(GetMoney(nil))` handed the flag to tonumber as its BASE and
    -- threw. Same class ProbeVendorBuy records; it cost four broken presses there.
    local balance, balanceKnown = NCN.GetMoney(nil)
    balance = tonumber(balance) or 0
    -- AN UNREADABLE WALLET IS NOT AN EMPTY ONE, and this branch tells V they cannot afford it.
    if not balanceKnown then
        print('[NCN][sell] V\'s wallet did not read -- not offering the card')
        -- ITS OWN OUTCOME, not `unaffordable`. This event is DURABLE per witness, so reusing that
        -- name would leave the NPC permanently remembering V as broke on the strength of a read that
        -- never happened -- the exact claim-dressed-as-a-measurement the wallet's `known` flag exists
        -- to delete, one layer up from where it was fixed.
        Events.Emit('trade.sell', {
            outcome   = 'balance_unknown',
            vendor    = npcId, vendorName = vendorName, item = row.name, eddies = price,
            actorEid = Eid.ForEvent(npc),
        })
        return
    end
    if balance < price then
        print(string.format('[NCN][sell] V has %d, %s costs %d -- not offering the card',
                            balance, tostring(row.name), price))
        Events.Emit('trade.sell', {
            outcome   = 'unaffordable',
            vendor    = npcId, vendorName = vendorName, item = row.name, eddies = price,
            actorEid = Eid.ForEvent(npc),
        })
        return
    end

    local name = vendorName
    local glowEid = Eid.Of(npc) or ''   -- the glow is stopped by this, never by the handle captured now
    local opened = NCNMoneyPrompt.Request(npc, price, name, function(answer, theNpc)
        -- The card resolves a few frames later, so use ONLY the handle it hands back.
        --
        -- `or npc` would have made this never nil -- falling back to the handle captured when the
        -- card opened, which is exactly the one that may have streamed out while the player read
        -- it. IsDefined screens a null handle, not a detached one, and even the id read off a freed
        -- entity (Eid.ForEvent) is the uncatchable AV this codebase refuses everywhere else.
        --
        -- nil is the right answer and costs nothing: the audience falls back to a scan around V,
        -- which is where a sale to V happened anyway.
        local body = IsDefined(theNpc) and theNpc or nil
        stopGlow(body or glowEid)
        if answer ~= 'yes' then
            Events.Emit('trade.sell', {
                outcome   = 'declined',
                vendor    = npcId, vendorName = vendorName, item = row.name, eddies = price,
                actorEid = Eid.ForEvent(body),
            })
            return
        end
        -- ALL OR NOTHING. paid == price, never paid > 0.
        -- The id goes with the eddies: the balance is keyed on it, and the card may hand back a fresh
        -- handle for the same person.
        local paid = (IsDefined(theNpc) and NCN.GiveMoneyToNpc(theNpc, price, false, npcId)) or 0
        if paid < price then
            if paid > 0 then pcall(NCN.GiveMoneyToPlayer, paid, theNpc, npcId) end
            Events.Emit('trade.sell', {
                outcome   = 'payment_short',
                vendor    = npcId, vendorName = vendorName, item = row.name, eddies = price,
                actorEid = Eid.ForEvent(body),
            })
            return
        end
        if not giveItemToPlayer(row.id, qty) then
            -- Goods failed after money moved: put it back. A sale that takes eddies and delivers
            -- nothing is the one outcome that must be impossible.
            pcall(NCN.GiveMoneyToPlayer, paid, theNpc, npcId)
            print('[NCN][sell] GiveItem FAILED -- refunded ' .. tostring(paid))
            Events.Emit('trade.sell', {
                outcome   = 'goods_failed',
                vendor    = npcId, vendorName = vendorName, item = row.name, eddies = paid,
                actorEid = Eid.ForEvent(body),
            })
            return
        end
        txnRecord(npcId, sig, paid)
        print(string.format('[NCN][sell] %s x%d -> V for %d eddies', tostring(row.name), qty, paid))
        Events.Emit('trade.sell', {
            outcome   = 'sold',
            vendor    = npcId, vendorName = vendorName,
            item      = row.name, qty = qty, eddies = paid,
            actorEid = Eid.ForEvent(body),
        })
        if npcId then
            local NCN = require('NCNNatives')
            if NCN.SetFamiliarity then pcall(NCN.SetFamiliarity, npcId, 'V', '') end
        end
        -- The vendor's answer is the reaction table's trade.sell/sold row, worded in the PAST TENSE:
        -- "(pays 5 eddies and takes ...)" read as a sale in progress and the model completed it again.
    end)

    if opened then
        startGlow(npc, GLOW_HOLD)
    else
        -- No card: do NOT charge V silently for goods they never agreed to. The request path pays
        -- outright because being asked and ignoring it is the worse failure; a purchase has no such
        -- default, so it simply does not happen and the NPC knows why.
        print('[NightCityNet] money prompt unavailable -> sale not made')
        Events.Emit('trade.sell', {
            outcome   = 'no_card',
            vendor    = npcId, vendorName = vendorName, item = row.name, eddies = price,
            actorEid = Eid.ForEvent(npc),
        })
    end
end

-- GIVE: no card, no charge. The same resolution gate -- they can only hand over what they deal in.
local function giveItemAction(npc, want, qty)
    local npcId     = npcIdOf(npc)
    local giverName = npcNameOf(npc)
    local row, why = findVendorItem(npc, want)
    if not row then
        print('[NCN][give] ' .. why .. ': ' .. tostring(want))
        Events.Emit('trade.give', {
            outcome   = 'no_stock',
            giver     = npcId, giverName = giverName, want = want,
            actorEid = Eid.ForEvent(npc),
        })
        return
    end
    -- NO CARD MEANS NO BRAKE. A sale's echo at least puts a second prompt in front of V; this one
    -- just hands over another. Same guard, and the only reason it is not the same code path is that
    -- a gift has no price to check.
    local sig = 'give|' .. tostring(row.id)
    local echo, ago = txnIsEcho(npcId, sig)
    if echo then
        print(string.format('[NCN][give] %s was handed over %.1fs ago -- ignoring the repeat tag',
                            tostring(row.name), ago))
        return
    end
    if giveItemToPlayer(row.id, qty) then
        txnRecord(npcId, sig)
        startGlow(npc, GLOW_FLICK)
        print(string.format('[NCN][give] %s x%d -> V', tostring(row.name), qty))
        Events.Emit('trade.give', {
            outcome   = 'given',
            giver     = npcId, giverName = giverName, item = row.name, qty = qty,
            actorEid = Eid.ForEvent(npc),
        })
    else
        print('[NCN][give] GiveItem failed for ' .. tostring(row.name))
    end
end

--- Carry out an item action. `m` is the tail parse; returns true when it WAS one, so the caller can
--- tell it apart from a genuinely unknown action -- same contract as applyMoneyAction.
local function applyItemAction(m, actionTarget)
    if type(m) ~= 'table' or m.kind ~= 'item' then return false end
    if not IsDefined(actionTarget) then
        print('[NCN][item] no NPC to ' .. m.verb .. ' "' .. m.item .. '"'); return true
    end
    if m.verb == 'sell' then
        sellItemToPlayer(actionTarget, m.item, m.qty)
    elseif m.verb == 'give' then
        giveItemAction(actionTarget, m.item, m.qty)
    else
        -- take: V -> NPC. Resolved against what V HOLDS (never the vendor's shelf, never TweakDB),
        -- moved conserving and filed as a carried row, so it survives the body (NCN.HandOver).
        local player
        pcall(function() player = Game.GetPlayer() end)
        local row, why = NCN.FindItem(player, m.item)
        if not row then
            print(('[NCN][item] take "%s": %s'):format(tostring(m.item), tostring(why)))
            return true
        end
        -- The model names it; whether it may leave V's person is the hand-over's own rule, not the model's call.
        local moved, filed, tWhy = require('NCNNatives').HandOver(npcIdOf(actionTarget), actionTarget, row.path, m.qty)
        print(('[NCN][item] take %s x%d -> moved=%s filed=%s%s'):format(
              tostring(row.name), m.qty, tostring(moved), tostring(filed), tWhy and (' -- ' .. tWhy) or ''))
        if moved then startGlow(actionTarget, GLOW_FLICK) end
    end
    return true
end

-- The game clock, for the engagement row. 0 when unreadable -- the native treats it as "now is 0"
-- and the row's clock would be wrong, so the caller logs and skips on 0 rather than writing it.
local function gameNow() return NCN.GameSeconds() end

-- V just paid this body. Opens an engagement when the trade sells time and the amount buys some
-- (engagement.md §2), and records the opening as a durable memory. Extras and tips are logged, not
-- remembered -- the payment event already is.
local function openEngagement(body, npcId, name, paid)
    if not npcId or npcId == '' then return end
    local facts, why = NCN.ReadHireFacts(IsDefined(body) and Eid.Of(body) or '', npcId)
    if not facts then
        print('[NCN][engagement] no hire facts for ' .. tostring(name) .. ': ' .. tostring(why)); return
    end
    local now = gameNow()
    if now <= 0 then
        print('[NCN][engagement] game clock unreadable -- not opening one for ' .. tostring(name)); return
    end
    local row, err = NCN.OpenEngagement(npcId, name, facts.archetype, paid, facts.rateHour, facts.rateNight, now)
    if not row then
        if err and not err:find('not registered', 1, true) then
            print('[NCN][engagement] open failed for ' .. tostring(name) .. ': ' .. tostring(err))
        end
        return
    end
    -- What was sent rides on the line: the first in-game run reads "tip" or "not_hireable" off it.
    print(('[NCN][engagement] %s paid %d (%s, %d/%d) -> %s%s'):format(tostring(name), paid,
          tostring(facts.archetype), facts.rateHour, facts.rateNight, tostring(row.outcome),
          row.outcome == 'opened' and (' (' .. tostring(row.termText) .. ', until gts ' .. tostring(row.untilGts) .. ')') or ''))
    if Events and row.expiredLine and row.expiredLine ~= '' then
        -- The last night ran out unread and this payment opened a new one: remember the old one first.
        Events.Emit('engagement.ended', { npc = npcId, npcName = name, reason = 'expired', line = row.expiredLine })
    end
    if row.outcome == 'opened' and Events then
        Events.Emit('engagement.opened', {
            npc = npcId, npcName = name, termText = row.termText, paid = row.paid,
        })
    end
end

-- Paid time ends by V's hand or hers (engagement.md §5): Leave while live = walked (the panel's
-- Dismiss = dismissed), Give Money to V while live = refunded. Exit Vehicle is not an ending.
local function closeEngagement(npc, reason, refunded)
    local npcId = npcIdOf(npc)
    if not npcId or npcId == '' then return end
    local NCN = require('NCNNatives')
    if not NCN.CloseEngagement then return end
    local now = gameNow()
    if now <= 0 then
        print('[NCN][engagement] game clock unreadable -- not closing ' .. tostring(npcNameOf(npc)) .. "'s row"); return
    end
    local row, err = NCN.CloseEngagement(npcId, reason, refunded or 0, now)
    if not row then
        if err and not err:find('not registered', 1, true) then
            print('[NCN][engagement] close failed: ' .. tostring(err))
        end
        return
    end
    if not row.closed then return end
    print(('[NCN][engagement] %s ended: %s'):format(tostring(npcNameOf(npc)), tostring(reason)))
    if Events and row.line and row.line ~= '' then
        Events.Emit('engagement.ended', { npc = npcId, npcName = npcNameOf(npc), reason = reason, line = row.line })
    end
end

-- An NPC ASKED V for eddies (LLM "[ACTION: Request Money N]"). V used to be charged with no say;
-- now the player answers a native yes/no card and the DECISION is what moves the money and records
-- the memory -- so the NPC remembers whether V paid or refused. npcId/name are captured now (game
-- thread, strings), safe to close over; the entity handle is re-checked with IsDefined at decision
-- time because the card resolves a few frames later. Game-thread only.
local function requestMoneyFromPlayer(npc, amt)
    local npcId = npcIdOf(npc)
    local name  = npcNameOf(npc)

    -- SAME ECHO AS THE SALE. "(hands you N eddies)" invites a reply that thanks V and re-tags the
    -- request, and the second card looks identical to the first.
    if cardBusy() then return end
    local sig = 'req|' .. tostring(amt)
    local echo, ago = txnIsEcho(npcId, sig)
    if echo then
        print(string.format('[NCN][txn] %d eddies were already requested %.1fs ago -- ignoring the repeat',
                            amt, ago))
        return
    end

    local glowEid = Eid.Of(npc) or ''
    local opened = NCNMoneyPrompt.Request(npc, amt, name, function(answer, theNpc)
        -- Break the hold on BOTH branches: the DLL keys holds on the entity id, so the eid recorded now finds it
        -- when the body the card hands back has gone -- never the handle we closed over, which may be dead.
        stopGlow(IsDefined(theNpc) and theNpc or glowEid)
        if answer ~= 'yes' then
            Events.Emit('money.transfer', {
                outcome = 'refused',
                payer = 'V', payerName = 'V', payee = npcId, payeeName = name, eddies = amt,
            })
            return
        end
        -- ARMED AT APPROVAL, NOT AT PAYMENT. The bar runs for seconds, and the model's next line can
        -- re-tag the same request inside that window -- a second card over a transfer already
        -- running. Recorded with what was ASKED, on the same reasoning the give/pay directions
        -- already use: a transfer that did not complete is still a tag we do not want repeated.
        txnRecord(npcId, sig, amt)
        -- A REF, NOT THE BODY. The bar puts seconds between the answer and the payment, and a body
        -- can stream out, die or be freed inside them with the session still live. `IsDefined` passes
        -- on a REUSED slot (hazard 5) and the handle then goes straight into a TransactionSystem
        -- call on somebody else's memory. Same guard whenCopyAttached uses for its poll.
        local npcRef = require('identity/Bodies').Ref(theNpc)
        throughTransferBar(amt, function(completed)
            local body = require('identity/Bodies').Get(npcRef)
            if not completed then
                -- V agreed and the eddies did NOT move. Recorded out loud: the NPC watched the same
                -- bar V did, and a silent nothing would read as a refusal that never happened.
                Events.Emit('money.transfer', {
                    outcome = 'agreed_interrupted',
                    payer = 'V', payerName = 'V', payee = npcId, payeeName = name, eddies = amt,
                })
                return
            end
            -- WHAT MOVED, never what was asked for. V's wallet caps the transfer, so a 500 request
            -- against a 200 balance moves 200 -- and this line is what the NPC believes forever.
            -- THE PAYEE LEFT INSIDE THE BAR. Falling through to the wallet branch would record
            -- "V agreed but couldn't spare it" -- a claim about V's money that is not true, and one
            -- this NPC keeps. Nothing moved because there is nobody to move it to.
            if not body then
                print('[NCN][txn] the payee left mid-transfer -- nothing moved')
                Events.Emit('money.transfer', {
                    outcome = 'agreed_interrupted',
                    payer = 'V', payerName = 'V', payee = npcId, payeeName = name, eddies = amt,
                })
                return
            end
            local paid = NCN.GiveMoneyToNpc(body, amt, false, npcId) or 0
            if paid > 0 then
                -- V is the payer, so no actorEid: this happened at V, and the scan is already
                -- anchored there. `paid`, never `amt` -- see the header.
                Events.Emit('money.transfer', {
                    outcome = 'agreed_paid',
                    payer = 'V', payerName = 'V', payee = npcId, payeeName = name, eddies = paid,
                })
                -- MONEY CHANGING HANDS IS A DEALING. Without this the tally only moves when the
                -- conversation ENDS, so the turn straight after being handed 750 eddies still rendered
                -- "you do not know this person ... until this moment you had never met" -- directly
                -- above "[Recently] V agreed and gave you 750 eddies." Empty third argument = record an
                -- interaction and let the count earn its rung; a story pin is the only thing that
                -- forces a level, and this must never be one.
                if npcId then
                    local NCN = require('NCNNatives')   -- same access Promote and Names use
                    if NCN.SetFamiliarity then pcall(NCN.SetFamiliarity, npcId, 'V', '') end
                end
                -- DID THE EDDIES BUY THEIR TIME (docs/design/engagement.md §2). The native decides
                -- off paid-vs-rate; a trade with no `hire` row opens nothing and says so.
                openEngagement(body, npcId, name, paid)

                -- AND A TURN, NOT ONLY A LINE: the payee answers through the reaction table's
                -- money.transfer/agreed_paid row. A prompt line got skimmed -- the NPC asked for the same
                -- 1600 eddies four times with the payment in its prompt three times over. Paid only,
                -- and in the PAST TENSE, or the reply completes the transfer again.
            else
                -- Said yes but could not spare it (V short on eddies, or the NPC despawned).
                Events.Emit('money.transfer', {
                    outcome = 'agreed_short',
                    payer = 'V', payerName = 'V', payee = npcId, payeeName = name, eddies = amt,
                })
            end
        end)
    end)

    if opened then
        -- They are asking and waiting: hold the glow while the card is up. Capped by the DLL's own
        -- hold as well as the decision, so a card dismissed by something we do not see still ends.
        startGlow(npc, GLOW_HOLD)
    else
        -- Native card unavailable (reds not compiled, or HUD not up). Degrade to the PRIOR
        -- behaviour rather than silently eating the request -- pay it, and record the plain line.
        print('[NightCityNet] money prompt unavailable -> paying the request (fallback)')
        local paid = NCN.GiveMoneyToNpc(npc, amt, false, npcId)
        if paid > 0 then
            startGlow(npc, GLOW_FLICK)
            Events.Emit('money.transfer', {
                outcome = 'paid',
                payer = 'V', payerName = 'V', payee = npcId, payeeName = name, eddies = paid,
            })
            openEngagement(npc, npcId, name, paid)   -- the third door the eddies can go through
        else
            -- Recorded, not swallowed: the card path already remembers a V who could not pay, and
            -- an NPC that asked and got nothing has to know that through this door too.
            Events.Emit('money.transfer', {
                outcome = 'short',
                payer = 'V', payerName = 'V', payee = npcId, payeeName = name, eddies = amt,
            })
        end
    end
end

-- Carry out a money action. Returns true when `verb` WAS a money verb (handled, even if it no-op'd
-- on a bad amount / missing NPC) so the caller can tell it apart from a genuinely unknown action.
--
-- THE DIRECTION COMES FROM THE VERB, not from sniffing the tag for the word "money". The catalog
-- already resolved which verb this is, and rebuilding a string for a parser to re-read would put the
-- recipient back at risk -- `pay npc` + "judy 150" rejoins as "pay npc judy 150", whose recipient
-- parses as "npc judy". native/src/action/ActionTail owns the table; see action-catalog.md §14.
--
-- The memory line is second-person addressed to the named NPC ("you" = that NPC, matching the door's
-- "V gave you 500 eddies."); an NPC->NPC transfer names both, since neither is "you".
--
-- EVERY LINE SAYS WHAT MOVED, NEVER WHAT WAS ASKED FOR. A wallet caps its own transfer, so 500 out of
-- a 200 balance moves 200 -- and this text is what the NPC believes forever. Both AIControl money
-- calls report the real figure; use it, not `amt`. (`0` is truthy in Lua: test `> 0`, never `if x`.)
-- `force` (debug menu only) bypasses the request PROMPT for the V->NPC direction: a human clicking
-- "Give NPC (V pays)" means it, so it pays immediately; the LLM path (no force) always asks first.
-- Who has a gun on this person: 'V', the robber's npcId, or nil when nobody holds them up.
local function robberOf(npcId)
    if npcId == nil or NCN.StateStackIn(npcId, 'HeldUp') ~= true then return nil end
    local live = ((NCN.HoldupRead() or {}).live or {})[npcId]
    return live and live.robber or nil
end

local function applyMoneyAction(m, actionTarget, force)
    if type(m) ~= 'table' or m.kind ~= 'money' then return false end

    if not m.amount or m.amount <= 0 then
        -- The tag is on the line above (Apply logs every action), so this names the direction.
        print(('[NightCityNet] money action ignored -- no positive amount (%s)'):format(tostring(m.dir)))
        return true
    end
    local amt = m.amount

    -- EVERY DIRECTION, ONE GUARD. give / pay move eddies with NO card at all, so an echoed tag is
    -- not even a second prompt the player can refuse -- it is a silent second transfer. The request
    -- direction has its own check inside requestMoneyFromPlayer (it needs to run before the card
    -- opens, and `force` pays without one), so it is excluded here rather than guarded twice.
    --
    -- Recorded up front: unlike the sale there is no later success branch to hang it off, and a
    -- transfer that failed is still a tag we do not want repeated a second later.
    if m.dir ~= 'to_npc' then
        local sig = tostring(m.dir) .. '|' .. tostring(m.recipient or '') .. '|' .. tostring(amt)
        local echo, ago = txnIsEcho(npcIdOf(actionTarget), sig)
        if echo then
            print(string.format('[NCN][txn] %s %d was already done %.1fs ago -- ignoring the repeat',
                                tostring(m.dir), amt, ago))
            return true
        end
        -- The amount ASKED, because this records BEFORE the transfer -- there is no later success
        -- branch to hang it off, and a transfer that failed is still a tag we do not want repeated.
        txnRecord(npcIdOf(actionTarget), sig, amt)
    end

    if m.dir == 'to_player' then
        -- NPC -> V (they pay V), or V finds money from thin air when there is no NPC source (debug).
        local from = IsDefined(actionTarget) and actionTarget or nil
        -- HELD UP, THEY HAND OVER WHAT THEY HAVE: the transfer below credits V the whole figure
        -- (holdup-robbery.md §6), so the cap is here. An unread wallet is not an empty one.
        local robbedId = from and npcIdOf(from) or nil
        local robbed   = robbedId ~= nil and robberOf(robbedId) == 'V'
        if robbed then
            local have, known = NCN.GetMoney(from, robbedId)
            if known then amt = math.min(amt, have) end
            if amt <= 0 then
                Events.Emit('money.transfer', {
                    outcome  = 'short', payer = robbedId, payerName = npcNameOf(from),
                    payee    = 'V', payeeName = 'V', eddies = m.amount,
                    actorEid = Eid.ForEvent(from),
                })
                return true
            end
        end
        -- THE OTHER V-FACING DIRECTION, so it gets the bar too: V is watching their own balance move,
        -- which is what this widget is for in the base game.
        --
        -- A REF AND TWO STRINGS, captured now. The bar puts seconds between the tag and the credit,
        -- and the payer can stream out or die inside them with the session still live -- `IsDefined`
        -- passes on a REUSED slot (hazard 5). The id and the name are read here, on the game thread,
        -- because the event still has to name who was paying even if they are gone by the end.
        local fromRef   = from and require('identity/Bodies').Ref(from) or nil
        local payerId   = from and npcIdOf(from) or nil
        local payerName = from and npcNameOf(from) or nil
        throughTransferBar(amt, function(completed)
            local payer = fromRef and require('identity/Bodies').Get(fromRef) or nil
            if not completed then
                -- SAME MEMORY THE OTHER DIRECTION GETS. They said they would send it, the transfer
                -- broke, nothing arrived -- and an NPC with no record of that offers it again.
                if payerId then
                    Events.Emit('money.transfer', {
                        outcome   = 'interrupted',
                        payer     = payerId, payerName = payerName,
                        payee     = 'V', payeeName = 'V', eddies = amt,
                        actorEid = Eid.ForEvent(payer),
                    })
                else
                    print('[NCN][txn] the incoming transfer was interrupted -- no eddies moved')
                end
                return
            end
            -- HAD A PAYER, LOST THEM. Not the same as never having one: nobody handed anything over,
            -- so nothing arrives. Credited silently, this is money from a person who is not there.
            if fromRef and not payer then
                print('[NCN][txn] the payer left mid-transfer -- V was NOT credited')
                return
            end
            -- `payerId` was read on the game thread; the body may be a different handle by now.
            if not NCN.GiveMoneyToPlayer(amt, payer, payerId) then return end
            -- A ROBBERY'S OWN MEMORY: holdup.ended says who took how much, so money.transfer would say it twice.
            -- A hold-up already over by the bar's end files the plain transfer below instead.
            if robbed and NCN.HoldupEnd(payerId, 'paid', amt, '') then
                if payer then startGlow(payer, GLOW_FLICK) end
                return
            end
            if payer then
                startGlow(payer, GLOW_FLICK)  -- they moved it; V's own eyes are not on screen to flicker
                -- THEY are the actor here, so the audience is resolved around THEM.
                Events.Emit('money.transfer', {
                    outcome   = 'paid',
                    payer     = payerId, payerName = payerName,
                    payee     = 'V', payeeName = 'V', eddies = amt,
                    actorEid = Eid.ForEvent(payer),
                })
                -- Eddies back to V on paid time is her ending it early (engagement.md §5).
                closeEngagement(payer, 'refunded', amt)
            else
                -- No source, so nobody gave it and nobody can remember doing so. Say it out loud
                -- rather than move V's balance in silence: this is reachable from the LLM tag, not
                -- just the debug button, whenever the target handle died mid-turn.
                print('[NightCityNet] gave V ' .. amt .. ' eddies from NO SOURCE -- nothing recorded')
            end
        end)

    elseif m.dir == 'to_npc' then
        -- V -> NPC. Two shapes: a debug/free give (pay now), or the LLM's "the NPC is asking V"
        -- (ask the player yes/no first, then pay or refuse).
        if not IsDefined(actionTarget) then
            print('[NightCityNet] give-to-NPC ignored -- no NPC target'); return true
        end
        if m.mint == true or force then
            -- mint = free (V not charged); force = a human clicked the direct-give button. Either
            -- way it is an explicit give with no card to answer -- but it is still eddies leaving V
            -- for an NPC, so it runs the bar like every other V-facing transfer. The debug button
            -- shows what the player would see, which is most of why the button exists.
            local payeeId, payeeName = npcIdOf(actionTarget), npcNameOf(actionTarget)
            local giveRef = require('identity/Bodies').Ref(actionTarget)
            throughTransferBar(amt, function(completed)
                local body = require('identity/Bodies').Get(giveRef)
                if not completed or not body then
                    Events.Emit('money.transfer', {
                        outcome = 'interrupted', payer = 'V', payerName = 'V',
                        payee = payeeId, payeeName = payeeName, eddies = amt,
                    })
                    return
                end
                -- `paid`, not `amt`: a forced give is still capped by V's wallet, and only mint is
                -- guaranteed the full figure.
                local paid = NCN.GiveMoneyToNpc(body, amt, m.mint == true, payeeId)
                if paid > 0 then
                    -- V paid, but V is the invisible one in FPP: the tell goes on the NPC receiving
                    -- it, the only party the player can see completing a transfer.
                    startGlow(body, GLOW_FLICK)
                    Events.Emit('money.transfer', {
                        outcome = 'paid', payer = 'V', payerName = 'V',
                        payee = payeeId, payeeName = payeeName, eddies = paid,
                    })
                    -- One implementation, two callers: the debug button buys time the same way.
                    openEngagement(body, payeeId, payeeName, paid)
                else
                    Events.Emit('money.transfer', {
                        outcome = 'short', payer = 'V', payerName = 'V',
                        payee = payeeId, payeeName = payeeName, eddies = amt,
                    })
                end
            end)
        else
            -- The NPC is REQUESTING eddies from V -> pop the yes/no card; the decision pays or refuses.
            requestMoneyFromPlayer(actionTarget, amt)
        end

    elseif m.dir == 'npc_to_npc' then
        -- NPC -> another NPC.
        if not IsDefined(actionTarget) then
            print('[NightCityNet] pay-NPC ignored -- no paying NPC'); return true
        end
        local other, whyOther = resolveOtherNpc(actionTarget, m.recipient)
        if not IsDefined(other) then
            print(('[NightCityNet] pay-NPC ignored -- %s: %s')
                  :format(tostring(m.recipient or 'nobody named'), tostring(whyOther)))
            return true
        end
        -- Both ids resolved ONCE, for the move and the memory alike: a wallet keyed on a
        -- differently-derived id is a different wallet from the one the memory names.
        local payerId, payeeId = npcIdOf(actionTarget), npcIdOf(other)
        -- Paying the one holding them up ends it: holdup.ended says who took how much (holdup-robbery.md §12).
        local robbed = payeeId ~= nil and robberOf(payerId) == payeeId
        local moved = NCN.TransferMoney(actionTarget, other, amt, payerId, payeeId)
        if robbed and moved <= 0 then
            Events.Emit('money.transfer', {
                outcome  = 'short', payer = payerId, payerName = npcNameOf(actionTarget),
                payee    = payeeId, payeeName = npcNameOf(other), eddies = m.amount,
                actorEid = Eid.ForEvent(actionTarget),
            })
        elseif robbed and NCN.HoldupEnd(payerId, 'paid', moved, '') then
            startGlow(actionTarget, GLOW_FLICK)
        elseif moved > 0 then
            startGlow(actionTarget, GLOW_FLICK)   -- the PAYER acted; the payee is a bystander
            -- The only direction that used to read correctly, and only because "you" had no obvious
            -- referent when neither party was V. Now all three read correctly for the same reason.
            Events.Emit('money.transfer', {
                outcome   = 'paid',
                payer     = payerId, payerName = npcNameOf(actionTarget),
                payee     = payeeId, payeeName = npcNameOf(other),
                eddies    = moved,
                actorEid = Eid.ForEvent(actionTarget),
            })
        end
    end
    return true
end

-- ==========================================================================
-- SHARE LOCATION.
--
-- The NPC shows V where they are: a pin on the world map, titled with the name V knows them by
-- (the DLL's world/PinShare owns that choice -- the public name, never NameOf) and captioned with who put it there.
-- An invisible change like Share Contact rather than a visible one like follow/move, so it gets the
-- eye tell and records a memory (why: THE EYE TELL, top of this file).
--
-- NOT IDEMPOTENT THE WAY SHARE CONTACT IS, and deliberately: a second share is a NEW fact ("I moved,
-- I'm here now"), so it moves the pin and records it again. Sharing the same spot twice is a cheap
-- duplicate line in the diary, which is a far smaller cost than a stale pin V trusts.
--
-- OVER THE PHONE TOO, which is the case it is most wanted in: an NPC answering "where are you?"
-- while unloaded has no body, so the position comes from the locator instead. WHAT IT STILL REFUSES
-- is a `schedule` fix -- that is where somebody is SUPPOSED to be, and a map pin is a hard claim.
--- Somebody NOT here sets off to where V is. The arrival path decides how (street or lift) and
--- brings a body in from the locator's fix; a made person's fix is the day their persona filed.
--- `actorId` is who is coming, for the turn that has no puppet to read one off.
---@return boolean started
local function comeOver(npc, actorId)
    if not ArriveAt then print('[NightCityNet] come over ignored -- no arrival path wired'); return false end
    local npcId = npcIdOf(npc) or ((type(actorId) == 'string' and actorId ~= '') and actorId or nil)
    if not npcId then print('[NightCityNet] come over ignored -- no npcId for that NPC'); return false end
    if IsDefined(npc) then
        print('[NightCityNet] come over ignored -- ' .. npcId .. ' is already here'); return false
    end
    local vpos
    pcall(function() vpos = Game.GetPlayer():GetWorldPosition() end)
    if not (vpos and vpos.x) then print('[NightCityNet] come over ignored -- V has no world position'); return false end
    local okA, started = pcall(ArriveAt, npcId, { x = vpos.x, y = vpos.y, z = vpos.z, key = 'V', label = 'V' })
    if not okA then print('[NightCityNet] come over: the arrival path threw -- ' .. tostring(started)); return false end
    if not started then
        print('[NightCityNet] come over: the arrival path refused ' .. npcId .. ' -- see the [NCN][arrive] line above')
        return false
    end
    print('[NightCityNet] come over: ' .. npcId .. ' is on their way to V')
    if Events and Events.Emit then
        Events.Emit('npc.coming', { npc = npcId, npcName = actorNameOf(npc, npcId) })
    end
    return true
end

--- How long after an exchange closed a shared pin still counts as meant for the far side.
local PIN_AFTER_S = 600

--- `actorId` is who is sharing, for the turn that has no puppet to read one off.
local function shareLocation(npc, actorId)
    local npcId = npcIdOf(npc) or ((type(actorId) == 'string' and actorId ~= '') and actorId or nil)
    if not npcId then
        print('[NightCityNet] share location ignored -- no npcId for that NPC'); return
    end

    -- NO BODY: ask the locator where they were. Somebody across town CAN tell V where they are --
    -- that is most of what this verb is for -- and the only thing the puppet gave us was a position.
    --
    -- A SCHEDULE FIX IS REFUSED, and that is the whole care here. `schedule` is an authored guess
    -- with no `asOf` at all, so its age reads as 0 and it would caption as "this is where they are"
    -- -- a hard pin on V's map at a coordinate nobody has ever been seen at, and V drives across the
    -- city to an empty street. npc-location-service.md §6.5 step 5 refuses it in those words.
    --
    -- THE NOTE SAYS WHICH KIND OF ANSWER IT IS for the rest: a live read is "here I am", an older
    -- fix is "here I was", and a pin that cannot tell you which is one V acts on wrongly.
    local at, note = nil, 'Told V this is where they are.'
    if not IsDefined(npc) then
        local w = NCN.ReadPlaceOf(npcId)
        if type(w) ~= 'table' or type(w.x) ~= 'number' then
            print('[NightCityNet] share location: the locator has no fix for ' .. npcId)
        elseif w.src == 'schedule' then
            print(('[NightCityNet] share location refused -- all we have for %s is where they are '
                   .. 'SUPPOSED to be. A map pin is a hard claim; a rota is not one.'):format(npcId))
            return
        else
            at = w
            -- UNREADABLE AGE IS NOT A FRESH ONE. `ageS` absent means we cannot date the fix, so the
            -- note must not say "right now" -- it says nothing about when instead.
            local ageS = tonumber(w.ageS)
            local mins = ageS and math.floor((ageS / 60) + 0.5) or nil
            if mins == nil then       note = 'Told V where they last were.'
            elseif mins > 0 then      note = ('Told V where they were, about %d min ago.'):format(mins)
            else                      note = 'Told V where they are.'
            end
        end
    end

    -- The note is what the TOOLTIP says under the name. Written here, not in the native, because it is
    -- the ACTION's meaning ("they told V") rather than anything the map knows.
    local who, whyPin = NCN.WriteSharePin(npcId, npc, note, at)
    if not who then
        print('[NightCityNet] share location ignored -- ' .. tostring(whyPin)); return
    end

    startGlow(npc, GLOW_FLICK)   -- same tell as a money move: an invisible change, made visible
    Events.Emit('map.shown', { npc = npcId, npcName = who, actorEid = Eid.ForEvent(npc) })

    -- "SEND ME THE PIN": shared right after an exchange, the pin is for the far side, not V's map.
    -- Brynn said "waiting for reika to send the location" while V's map got a pin (2026-09-19).
    if PinToFriend and Reply and Reply.LastPartnerOf then
        local friend = Reply.LastPartnerOf(npcId, PIN_AFTER_S)
        if friend then
            local okP, sent, whyP = pcall(PinToFriend, friend.id, friend.name, who, friend.method)
            print(('[NightCityNet] share location: the pin goes to %s -- %s'):format(
                  tostring(friend.name), okP and (sent and 'sent' or ('not sent: ' .. tostring(whyP))) or ('threw: ' .. tostring(sent))))
        end
    end
end

-- =============================================================================================
-- A BODY WE CAN COMMAND. The community owns its NPCs: it decides where they are and gates their
-- presence on the spot, not on V. So an action that MOVES somebody needs the body to be ours first.
--
-- This is the automatic half of keep-vs-carry. Somebody V has kept stays in the community's hands --
-- correctly posed, in place, on schedule, for free -- right up until an action would move them, and
-- only then is a copy materialised. Nothing has to defend a pose, because a body that never moved
-- never lost one.
-- =============================================================================================

-- Our spawned copy of `npcId` -- but ONLY once it can actually take a command.
--
-- ATTACHED, not merely DEFINED. GetEntity hands back a defined puppet the instant CreateEntity is
-- called, while the body is still streaming in, and MakeFollower requires IsAttached(). Measured:
-- CreateEntity, "spawned", and "follow FAILED -- MakeFollower refused (not attached?)" all inside
-- 21:30:07, then a second press 31s later worked. That is the whole "I had to press follow twice" --
-- the wait was already here and never ran, because IsDefined was true on the very first look.
---@return ScriptedPuppet|nil nil = no copy, or not ready yet
local function attachedCopyOf(npcId)
    local ent
    pcall(function()
        local des = Game.GetDynamicEntitySystem()
        local id  = AIControl.GetCopyId(npcId)
        if des and id then ent = des:GetEntity(id) end
    end)
    if not IsDefined(ent) then return nil end
    local ok, attached = pcall(function() return ent:IsAttached() end)
    return (ok and attached == true) and ent or nil
end

-- Hand the copy to `command` the moment it attaches, or give up after `timeoutS` and command the
-- FALLBACK body instead. Polling rather than one fixed delay: streaming time is not a constant, and a
-- command sent at a puppet that has not attached yet is dropped without saying so.
--
-- `fallbackRef` is a REF (identity/Bodies), not the body. This was the last unguarded hold of a body
-- across time in the mod: the poll runs for five seconds and nothing cancels a Cron job at a session
-- boundary, so the fallback -- captured live when the call was made -- was handed straight to
-- `command` with no IsDefined anywhere in the function. A load inside that window commanded a puppet
-- from the world that had just been freed.
--
-- The copy side never had the problem: attachedCopyOf re-resolves it from the id every tick.
local function whenCopyAttached(npcId, timeoutS, command, fallbackRef)
    local Cron = require('lib/Cron')
    local Bodies = require('identity/Bodies')
    local waited, timer = 0.0, nil
    timer = Cron.Every(0.25, function()
        waited = waited + 0.25
        local body = attachedCopyOf(npcId)
        if body then
            Cron.Halt(timer)
            command(body, ('a fresh copy, attached after %.2gs'):format(waited))
        elseif waited >= timeoutS then
            Cron.Halt(timer)
            local fallback = Bodies.Get(fallbackRef)
            if not fallback then
                -- SAY WHICH SILENCE THIS IS. "The copy never attached" and "there is nobody left to
                -- command" are different outcomes, and the caller sees neither unless it is said here.
                print('[NightCityNet] their copy never ATTACHED in ' .. timeoutS .. 's, and the '
                      .. 'community body is gone too (despawned, or it belonged to a world we have '
                      .. 'left) -- nothing was commanded')
                return
            end
            print('[NightCityNet] their copy never ATTACHED in ' .. timeoutS .. 's -- commanding the '
                  .. 'community body instead (it exists, it is just not ready to take a command)')
            command(fallback, 'the community body -- its copy never attached')
        end
    end)
end

-- Give `command` a body that will actually obey. WHICH body, and why:
--
--   no npcId              -> the original.  No key, so there is no copy to look one up by.
--   the carry refused     -> the original, with its reason (a named character, no settled verdict
--                            on the id, a body of ours, a quest actor).
--   already travelling    -> their copy.    NCN.CarryPerson says ready without spawning; it is live now.
--   anyone else           -> a NEW copy, spawned here and handed over once it ATTACHES -- the only
--                            path that is async, because CreateEntity streams the body in a moment
--                            after it returns.
--- `command` is told WHICH of those it got, as prose, so the caller can say so in the log. Four paths
--- that all end in "it worked" are indistinguishable afterwards otherwise, and which body obeyed is
--- the first thing worth knowing when one of them does not.
---@param npc     ScriptedPuppet
---@param command fun(body: ScriptedPuppet, via: string)
local function withCommandableBody(npc, command)
    local npcId = npcIdOf(npc)
    if not npcId then return command(npc, 'the original -- no npcId to look a copy up by') end

    if require('NCNNatives').IsCarried(npcId) then
        local live = attachedCopyOf(npcId)
        if live then return command(live, 'their existing copy') end
        return whenCopyAttached(npcId, 5.0, command, require('identity/Bodies').Ref(npc))
    end

    -- The carry is the DLL's (promote-native.md §5 4d-3): ready, refused with the reason, or a copy coming.
    local mobile, why = require('NCNNatives').CarryPerson(npcId, npc)
    if not mobile then return command(npc, 'the original -- ' .. tostring(why)) end

    local live = attachedCopyOf(npcId)
    if live then return command(live, 'their existing copy') end

    whenCopyAttached(npcId, 5.0, command, require('identity/Bodies').Ref(npc))
end

-- ==========================================================================
-- WALKING UP TO SOMEBODY. [ACTION: Walk Up To <name>] -> the mover crosses the room to another NPC.
--
-- THE WALK IS ONE MOVE on the native order queue (NCN.GiveOrders), aimed at the target's position
-- instead of V. The destination is a SNAPSHOT: a target
-- who wanders off mid-walk is arrived-at where they stood, which for a spot-pinned body is where
-- they are.
--
-- WHO `who` NAMES is resolveOtherNpc's: that id or name in the scan, or nobody. The scan only lists
-- PEOPLE with a body -- a virtual NPC is a map dot and cannot be walked to.
--
-- THE TARGET TRAVELS AS A REF, never a handle: withCommandableBody can wait 5s for a copy to attach,
-- and a handle held across that is the AV this codebase already refuses everywhere else.
--
-- THE MEMORY LANDS ON ARRIVAL (the move's onDone), against BOTH of them -- walking up to somebody
-- is a fact about the pair, same rule as the npc->npc payment. A refused walk (no path, unplaced)
-- writes nothing: a diary line about a walk that never happened is a lie.
local WALK_UP_STANDOFF_M = 1.8   -- the mover's kBesideM: nearer and they shove the one walked up to
local function walkUpTo(npc, who)
    local selfId = npcIdOf(npc)
    local target = resolveOtherNpc(npc, who)
    if not IsDefined(target) then
        print(('[NightCityNet] walk up to "%s" -- nobody by that name is nearby')
              :format(tostring(who or '')))
        -- Said to the model, not only the log: they agreed out loud to walk over, and the reply to a
        -- silent no-op is another promise to. The ACTOR is the mover -- this is a thing THEY tried;
        -- 'V' here handed every witness a memory of V doing it.
        Events.Emit('move.approach', {
            outcome    = 'not_nearby',
            mover      = selfId, moverName = npcNameOf(npc),
            targetName = (type(who) == 'string' and who ~= '') and who or 'someone',
            actorEid   = Eid.ForEvent(npc),
        })
        return
    end
    -- NOT SOMEBODY IN A CAR. The provider already withholds them, and withholding is an offer-side
    -- rule -- the model writes its own tags, and `resolveOtherNpc`'s aim/nearest ladder can land on
    -- a driver nobody offered. The destination is a SNAPSHOT, so a moving car is a point they left:
    -- an NPC walking into the road toward where Panam was, then recording that they reached her.
    local inCar = NCN.ReadMount(Eid.Of(target))
    if inCar and inCar.mounted == true then
        local why = (inCar.moving == false) and 'sitting in a parked car' or 'in a car'
        print(('[NightCityNet] walk up to %s -- they are %s'):format(npcNameOf(target), why))
        -- NAMED, NOT A PARTICIPANT. The walk was refused before it started, so the person it was
        -- aimed at perceived nothing -- and a participant enters the audience unconditionally, with
        -- no range and no line of sight. Listing them here gave somebody sitting in a car across
        -- the street a durable first-person memory of an intention they never saw. The mover
        -- remembers trying; nobody else has anything to remember.
        -- `targetId`, NOT `target`: the name gate needs to know WHO is being named so it can ask
        -- whether each reader would recognise them, and this person is standing eight metres away
        -- in plain sight. Under a non-participant key it reaches the gate without reaching the
        -- audience, so the paragraph above still holds.
        Events.Emit('move.approach', {
            outcome    = 'blocked',
            mover      = selfId,  moverName  = npcNameOf(npc),
            targetId   = NCN.DurableIdOf(target),
            targetName = npcNameOf(target),
            why        = why,
            actorEid   = Eid.ForEvent(npc),
        })
        return
    end

    local targetName = npcNameOf(target)
    local targetId   = npcIdOf(target)
    local Bodies     = require('identity/Bodies')
    local targetRef  = Bodies.Ref(target)

    withCommandableBody(npc, function(body, via)
        local tgt = Bodies.Get(targetRef)
        if not IsDefined(tgt) then
            print(('[NightCityNet] walk up to %s -- they were gone before a body could be commanded')
                  :format(targetName))
            return
        end
        if npcInWorkspot(body) then
            print('[NightCityNet] walk up to -- standing them up out of the workspot first')
            AIControl.ExitWorkspot(body)   -- soft, verify, hard, verify; logs itself
        end
        local x, y, z
        pcall(function()
            local p = tgt:GetWorldPosition()
            x, y, z = p.x, p.y, p.z
        end)
        if type(x) ~= 'number' then
            print(('[NightCityNet] walk up to %s -- no position to walk to'):format(targetName))
            return
        end
        local moverName = npcNameOf(body)
        local actorEid  = Eid.ForEvent(body)
        -- ON THE COMMAND QUEUE (v-bubble.md §4c M4 step c): one native move, its end reported. HasQueue is the follow
        -- upkeep's "under orders" gate, so a follower is not re-sent follow over the walk; the queue drains on arrival
        -- and following resumes on its own.
        if not NCN.OrdersBusy(body) then NCN.SendTeleport(body, nil, nil, 'clearing the command slot') end
        local started, why = NCN.GiveOrders(body, { {
            kind = 'move', to = { x, y, z }, distance = WALK_UP_STANDOFF_M, gait = 'run',
        } }, function(outcome)
            -- The pair are the type's participants, so each reads it in their own voice.
            if outcome == 'finished' or outcome == 'near' then
                -- WHERE THE WALK ENDED, not where V is: the people who saw it are the ones over there.
                Events.Emit('move.approach', {
                    outcome  = 'arrived',
                    mover    = selfId,   moverName  = moverName,
                    target   = targetId, targetName = targetName,
                    actorEid = actorEid,
                })
            else
                print(('[NightCityNet] walk up to %s: the walk ended %s -- nothing recorded'):format(targetName, tostring(outcome)))
            end
        end, 'walkup')
        print(('[NightCityNet] walk up to %s: %s -- commanding %s')
              :format(targetName, started and 'walking' or ('refused: ' .. tostring(why)), tostring(via)))
    end)
end

-- ==========================================================================
-- ATTACK <who>. The fight is the DLL's -- the watch, every step, the end check and the take-back
-- (docs/design/npc-attack.md §5, §6); this only finds the two bodies.

--- WHOM AN ATTACK CAN NAME: the DLL's list (action/OfferedVerbs `Attack`, npc-attack.md §3) -- the rows the
--- model was offered, keyed by entity id, V's row included when V stands in their space. The offer and
--- this dispatch read one list. -> rows { id, label, hint } | nil, why
function Actions.FightTargets(npc)
    if not IsDefined(npc) then return nil, 'no attacker body' end
    local rows, why = require('NCNNatives').ReadCandidates('attack', npcIdOf(npc) or '', Eid.Of(npc) or '', '', {})
    return rows, why
end

--- IS THEIR BODY OURS TO COMMAND: the gunpoint row of the state gate, which refuses a scene, a seat,
--- a lift and a gun already up. Only allow or push -- exit_first / interrupt means a workspot, a
--- routine or a call still has the body. Unread withholds (§2). -> ok, why
function Actions.FreeToFight(npc)
    local npcId = npcIdOf(npc)
    if not npcId then return false, 'no npcId for the attacker' end
    local ok, verdict = NCN.StateCan(npcId, 'Threat', IsDefined(npc) and require('identity/Eid').Of(npc) or '')
    if not ok then return false, tostring(verdict) end
    if verdict == 'allow' or verdict == 'push' then return true end
    if verdict == 'ungated' then return false, 'their state would not read' end
    return false, 'they would have to stop what they are doing first (' .. tostring(verdict) .. ')'
end

--- THE FIGHT IS OVER -- the DLL's `fightEnded` (npc-attack.md §6): the gun goes away. The game leaves
--- a follower's weapon out after a fight, so the holster is ours: NCN.SendStow, on the command queue the
--- follow upkeep respects. Not for a body that is down -- the downed code owns it until it stands.
function Actions.OnFightEnded(ev)
    if type(ev) ~= 'table' then return end
    local eid = tostring(ev.attacker or '')
    if ev.down == true or eid == '' then return end
    for _, body in pairs(require('npc/Party').Bodies()) do
        if Eid.Of(body) == eid then
            local queued, why = require('NCNNatives').SendStow(body)
            print(('[NightCityNet] fight over (%s): holster %s'):format(tostring(ev.reason),
                  queued and 'sent' or ('refused -- ' .. tostring(why))))
            return
        end
    end
    print('[NightCityNet] fight over: the attacker is no party body here -- nothing to holster')
end

-- THE NAMED PERSON OR NOBODY. `who` is an entity id off FightTargets; resolveOtherNpc's
-- aim-then-nearest ladder is NOT used here, because its fallback would start a real fight with
-- somebody nobody named.
local function startFight(npc, who)
    if type(who) ~= 'string' or who == '' then
        print('[NightCityNet] attack -- nobody named, no fight started')
        return
    end
    -- V in their space: the fight is native, our holds let go first (personal-space.md §2.8).
    if who == 'V' then
        local ok, why = require('NCNNatives').SpaceFightNow(npc)
        print(('[NightCityNet] attack V: %s'):format(ok and 'the fight starts' or ('refused -- ' .. tostring(why))))
        return
    end
    local free, freeWhy = Actions.FreeToFight(npc)
    if not free then
        print(('[NightCityNet] attack %s refused: %s'):format(who, tostring(freeWhy)))
        return
    end
    local rows, rowsWhy = Actions.FightTargets(npc)
    if not rows then
        print(('[NightCityNet] attack %s -- could not look: %s'):format(who, tostring(rowsWhy)))
        return
    end
    local target
    for _, r in ipairs(rows) do
        if r.id == who then
            -- The row is an eid off a native read; this frame's body, under the live session only.
            local epoch = require('NCNNatives').SessionEpoch()
            target = Bodies.FromNative(who, epoch, epoch)
            break
        end
    end
    if not target then
        -- An empty list with a reason is the DLL's gate (a safe area, no fighter), not an absence.
        if #rows == 0 and type(rowsWhy) == 'string' and rowsWhy ~= '' then
            print(('[NightCityNet] attack %s refused: %s'):format(who, rowsWhy))
        else
            print(('[NightCityNet] attack %s -- they are not here'):format(who))
        end
        return
    end
    local aEid, tEid = Eid.Of(npc), Eid.Of(target)
    if not (aEid and tEid) then
        print(('[NightCityNet] attack %s -- an entity id would not read'):format(who))
        return
    end
    local r, why = require('NCNNatives').StartFight(aEid, tEid)
    if not r then
        print(('[NightCityNet] attack %s: %s'):format(who, tostring(why)))
    elseif r.started ~= true then
        print(('[NightCityNet] attack %s refused: %s'):format(who, tostring(r.why)))
    else
        print(('[NightCityNet] attack %s: %s on %s, steps %s'):format(who, npcNameOf(npc), npcNameOf(target),
              json.encode(r.steps or {})))
    end
end

-- ==========================================================================
-- MAKING A MOVE. [ACTION: Intimate] -> a paired scene with V or with somebody else here.
--
-- The TARGET is phase two's (npc/ArgProviders `intimate`), so `who` is a resolved npcId or 'V'.
-- A second resolver picks the opening pose off a labelled list (AnimLibrary.PoseLabel), using both
-- V's request and the NPC's answer. Nothing mounts while either decision is in flight.
--
-- THE REFUSAL IS AN EVENT, never a silent return: a want that produces nothing reads, to the person
-- who raised it, as the ask never having happened.

-- DOES V GET ASKED FIRST? Off by default: the scene starts the moment the gate passes, which is what
-- shipped. On, an NPC proposing to V opens the yes/no card (the money card, one widget) and nothing
-- mounts until V presses Y. V's OWN press never asks -- pressing the key IS the answer.
local _askV = false
function Actions.AskPlayerFirst() return _askV end
function Actions.SetAskPlayerFirst(on)
    _askV = (on == true)
    return _askV
end

-- `targetId` IS A PARTICIPANT KEY, not decoration: the type names `target`, and without it the person
-- who refused is not in the audience and never gets the row written for them
-- (EventTypes `render.refused.target`). 'V' is a legal id on either side, the same as everywhere else.
local function intimateRefused(npc, selfId, targetId, targetName, why, outcome)
    print(('[NightCityNet] intimate -> %s refused: %s'):format(tostring(targetName), tostring(why)))
    Events.Emit('intimacy.proposed', {
        outcome    = outcome or 'refused',
        actor      = selfId, actorName = npcNameOf(npc),
        target     = targetId,
        targetName = targetName or 'them',
        why        = tostring(why or 'not now'),
        actorEid   = Eid.ForEvent(npc),
    })
end

-- `withV` decides the camera and nothing else: two NPCs starting something is not a reason to take
-- V's view away from them.
local function mountIntimatePose(npc, follower, poseId, targetId, targetName, withV)
    local selfId = npcIdOf(npc)
    local report = function(s) print('[NCN][anim] ' .. tostring(s)) end
    -- WHICH WAY ROUND. The slots are not interchangeable and the speaker is not automatically slot_a.
    local lead, second, why = AnimLibrary.OrderForPose(poseId, npc, follower)
    if not lead then
        intimateRefused(npc, selfId, targetId, targetName, why, 'blocked')
        return false
    end

    -- A refusal after the workspot handoff comes later, by callback: it is the same answer as a false return.
    local npcRef = require('identity/Bodies').Ref(npc)
    local ok, msg = AnimLibrary.PerformSynced(lead, second, poseId, report, {
        camera = AnimLibrary.SceneCameraArg(withV),
        onRefused = function(why)
            local live = require('identity/Bodies').Get(npcRef)
            if live then intimateRefused(live, selfId, targetId, targetName, why, 'blocked') end
        end,
    })
    print(('[NightCityNet] intimate with %s: %s (%s)'):format(tostring(targetName), tostring(msg),
                                                              poseId))
    -- A MOUNT THAT FAILED IS STILL AN ANSWER. The mod is not loaded, the host could not spawn, the
    -- scene cap closed in the race -- each leaves the NPC having said "come here" with nothing to
    -- show for it, which is the silence the header forbids.
    if not ok then
        intimateRefused(npc, selfId, targetId, targetName, msg, 'blocked')
        return false
    end
    return true
end

-- PICK BEFORE THE FIRST MOUNT. The resolver waits on safe body refs and receives the pair directly;
-- no placeholder pose is put on screen while it thinks.
local function intimateStart(npc, follower, targetId, targetName, withV, requestId, line, playerLine,
                             onPose)
    local selfId = npcIdOf(npc)
    if not PickIntimatePose then
        intimateRefused(npc, selfId, targetId, targetName, 'the pose resolver is not wired', 'blocked')
        return false
    end
    local Bodies = require('identity/Bodies')
    local partnerRef = Bodies.Ref(follower)
    local candidates = function(live)
        local partner = Bodies.Get(partnerRef)
        if not IsDefined(partner) then return nil, 'their partner is no longer here' end
        local partnerSex = withV and AnimDouble and AnimDouble.SexOfV and AnimDouble.SexOfV() or nil
        return AnimLibrary.IntimatePoses(live, partner, { partnerSex = partnerSex })
    end
    local apply = function(live, poseId)
        local partner = Bodies.Get(partnerRef)
        if not IsDefined(partner) then
            intimateRefused(live, selfId, targetId, targetName, 'their partner is no longer here',
                            'blocked')
            return false
        end
        local gateId = withV and nil or targetId
        local okGate, why = Consent.CanPhysically(live, partner, gateId, selfId)
        if not okGate then
            intimateRefused(live, selfId, targetId, targetName, why, 'blocked')
            return false
        end
        return onPose(live, partner, poseId)
    end
    local onDeclined = function(live, why)
        intimateRefused(live, selfId, targetId, targetName, why, 'blocked')
    end
    local phase, why = PickIntimatePose(npc, requestId, {
        line = line, playerLine = playerLine, partnerName = targetName, candidates = candidates,
        apply = apply, onDeclined = onDeclined,
    })
    if phase == 'declined' then onDeclined(npc, why) end
    return phase == 'resolving' or phase == 'dispatched'
end
local function beginIntimate(npc, who, opts)
    opts = opts or {}
    local selfId = npcIdOf(npc)
    if not Consent then
        intimateRefused(npc, selfId, who, who, 'the consent gate is not wired', 'blocked')
        return
    end

    local wantsV = false
    local w = tostring(who or ''):lower()
    if w == 'v' or w == 'player' or w == 'the player' then wantsV = true end

    if wantsV then
        local player = Game.GetPlayer()
        local okGate, why = Consent.Offer(npc, player, {
            actorId = selfId, actorName = npcNameOf(npc),
            targetName = 'V', targetIsPlayer = true,
        })
        if not okGate then intimateRefused(npc, selfId, 'V', 'V', why, 'blocked'); return end
        if not AnimDouble then
            intimateRefused(npc, selfId, 'V', 'V', 'V has no stand-in to play through', 'blocked')
            return
        end
        -- A REF, NEVER THE HANDLE. These callbacks fire off AnimDouble's spawn poll, up to 6s later
        -- (SPAWN_GIVEUP), and an RTTI read on a body that streamed out meanwhile is the uncatchable
        -- AV hazard 5 names -- IsDefined passes on the reused slot. Resolving to nil is a dropped
        -- proposition; reading a stale handle is a minidump.
        local Bodies = require('identity/Bodies')
        local ref = Bodies.Ref(npc)

        -- ASK V, when the card is on and this is not V's own key press. The ref is already minted:
        -- the card waits on a person, which is longer than any spawn poll.
        if _askV and not opts.byPlayer and NCNMoneyPrompt and NCNMoneyPrompt.Ask then
            local nameOf = npcNameOf(npc)
            local asked = NCNMoneyPrompt.Ask(npc, nameOf, 'Wants to take this further', 'Yes',
                function(answer)
                    local live = Bodies.Get(ref)
                    if not live then return end
                    if answer ~= 'yes' then
                        intimateRefused(live, selfId, 'V', 'V', 'V said no', 'refused')
                        return
                    end
                    beginIntimate(live, who, {
                        byPlayer = true, requestId = opts.requestId, line = opts.line,
                        playerLine = opts.playerLine,
                    })
                end)
            -- NOT SHOWN IS NOT A YES. No reds, no HUD layer -- fall through and start, which is what
            -- the switch being off does anyway; the alternative is a verb that silently never fires.
            if asked then return end
            print('[NightCityNet] intimate: the card could not be shown -- starting without it')
        end

        intimateStart(npc, player, 'V', 'V', true, opts.requestId, opts.line, opts.playerLine,
            function(live, _player, poseId)
                local liveRef = Bodies.Ref(live)
                local okD, whyD = AnimDouble.Start(function(body)
                    local actor = Bodies.Get(liveRef)
                    if not actor then
                        print('[NightCityNet] intimate: the stand-in arrived after they were gone')
                        AnimDouble.Stop()
                        return
                    end
                    local safe, whySafe = Consent.CanPhysically(actor, body, nil, selfId)
                    if not safe then
                        intimateRefused(actor, selfId, 'V', 'V', whySafe, 'blocked')
                        AnimDouble.Stop()
                        return
                    end
                    mountIntimatePose(actor, body, poseId, 'V', 'V', true)
                end, function(reason)
                    local actor = Bodies.Get(liveRef)
                    if not actor then return end
                    intimateRefused(actor, selfId, 'V', 'V', tostring(reason), 'blocked')
                end, function(s) print('[NCN][anim] ' .. tostring(s)) end)
                if not okD then
                    intimateRefused(live, selfId, 'V', 'V', tostring(whyD), 'blocked')
                end
                return okD
            end)
        return
    end

    local target = resolveOtherNpc(npc, who)
    if not IsDefined(target) then
        intimateRefused(npc, selfId, who, who, 'nobody by that name is here', 'blocked')
        return
    end
    local targetId, targetName = npcIdOf(target), npcNameOf(target)
    local okGate, why, tier = Consent.Offer(npc, target, {
        actorId = selfId, actorName = npcNameOf(npc),
        targetId = targetId, targetName = targetName,
    })
    if not okGate then
        intimateRefused(npc, selfId, targetId, targetName, why,
                        (tier == 'soft') and 'refused' or 'blocked')
        return
    end
    -- V IS A BYSTANDER HERE. No camera: they keep their own view and their own feet.
    intimateStart(npc, target, targetId, targetName, false, opts.requestId, opts.line,
        opts.playerLine, function(live, partner, poseId)
            return mountIntimatePose(live, partner, poseId, targetId, targetName, false)
        end)
end

-- ==========================================================================
-- SHARE CONTACT.
--
-- The NPC gives V their number: they appear in V's phone as a real contact (Phone.Contact claims a
-- baked ncn_dyn_##### slot and renames it -- docs/research/phone-messages.md §4.1). An invisible
-- change -- the phone moves, the world does not -- so it gets the eye tell (why: THE EYE TELL, top
-- of this file).
--
-- Idempotent: an NPC already in V's phone is a gentle no-op -- the native book answers their contact --
-- and we flick + record the memory ONLY on a NEW share, so an LLM that re-emits the tag does not spam
-- the diary or re-glow. Keyed on npcIdOf (= NCN.NpcIdOf), the SAME key their memory and
-- (if promoted) their persisted identity use.
-- WHAT TO CALL SOMEBODY IN V'S PHONE. The authored profile name first (a real name), then Names (the
-- frozen row, or one generated from their durable key), and npcNameOf last -- which is the RECORD
-- LABEL, shared by every body drawing that record, so it is the answer of last resort.
--
-- Split out because a contact card is no longer always the speaker's own: `who` may be somebody they
-- are putting V in touch with, and that person may not be standing here to be read off. `ent` is
-- optional and nil is not a failure -- Names answers from the id alone.
local function contactNameFor(npcId, ent)
    local name
    if IsDefined(ent) then
        local p = NCN.AuthoredProfile(ent)
        if type(p) == 'table' and type(p.name) == 'string' and p.name ~= '' then name = p.name end
    end
    if not name then
        local n = require('NCNNatives').NameOf(npcId, ent)
        if n ~= '' then name = n end
    end
    if not name and IsDefined(ent) then name = npcNameOf(ent) end
    return name or tostring(npcId)
end

-- Put somebody in V's phone. Returns contactId, name, wasAlreadyThere -- or nil and the reason.
--
-- Three verbs need it: share contact, and the two that have to reach a phone before they can ring or
-- text it. The native book decides whether they already have a number (and never mints a second
-- Panam on an unreadable phone); Phone.Contact mints, discloses the name and arms the thread.
local function claimContact(npcId, ent)
    if not Phone then return nil, 'the phone door is not wired' end
    if not npcId or npcId == '' then return nil, 'no npcId' end
    local cid, nameOrWhy, minted = Phone.Contact(npcId, { claim = true, name = contactNameFor(npcId, ent), ent = ent })
    if not cid then return nil, nameOrWhy end
    return cid, nameOrWhy, not minted
end

-- `who` (optional) = the npcId of somebody ELSE, when the NPC is putting V in touch with a third
-- party rather than handing over their own number. nil = themselves, which is what every caller did
-- before phase two existed and is still the default.
local function shareContact(npc, who, actorId)
    local selfId = npcIdOf(npc)
    if not selfId and type(actorId) == 'string' and actorId ~= '' then selfId = actorId end   -- a text: no puppet
    if not selfId and not who then
        print('[NightCityNet] share contact ignored -- no npcId for that NPC'); return
    end
    local npcId = (type(who) == 'string' and who ~= '') and who or selfId
    -- The BODY is only theirs when the card is theirs: a third party is generally not standing here,
    -- and reading a profile off the wrong body would name the card after the speaker.
    local ent   = (npcId == selfId) and npc or nil

    local cid, name, already = claimContact(npcId, ent)
    if not cid then
        print('[NightCityNet] share contact failed -- ' .. tostring(name)); return
    end
    if already then
        print('[NightCityNet] share contact: ' .. tostring(npcId) .. ' already in V\'s phone (' .. cid .. ')')
        return
    end
    startGlow(npc, GLOW_FLICK)   -- same tell as a money move: an invisible change, made visible
    -- WHOSE ACT IT IS vs WHOSE CARD IT IS. The memory is filed against the SPEAKER either way -- they
    -- are the one who did something -- but the sentence has to say which of the two happened, or a
    -- referral reads back later as "I gave V my number" from somebody who did not.
    if npcId == selfId then
        Events.Emit('contact.shared', {
            outcome = 'own', npc = selfId, npcName = name, actorEid = Eid.ForEvent(npc),
        })
    elseif selfId then   -- a referral from nobody known would file "someone put V in touch" for every witness
        Events.Emit('contact.shared', {
            outcome = 'referral', npc = selfId, npcName = actorNameOf(npc, selfId),
            contactName = name, actorEid = Eid.ForEvent(npc),
        })
    end
    print('[NightCityNet] share contact: ' .. name .. ' -> ' .. cid
          .. (npcId == selfId and '' or '  (a referral, not their own number)'))
end

-- ==========================================================================
-- REACHING SOMEBODY'S PHONE. docs/design/action-arguments.md -- both of these take their recipient
-- as a resolved ARGUMENT, because the list of people who could be on the other end is exactly the
-- thing a chat prompt cannot hold.
--
-- V'S PHONE IS THE ONLY PHONE THIS GAME HAS. Everything below lands there: a text arrives in the
-- picked person's thread, a call rings with the picked person on the line. So "the NPC contacts X"
-- is rendered as "X reaches V" -- which is the honest shape of it, and the reason both verbs read as
-- putting V in touch rather than as private correspondence we would have no way to show.
-- ==========================================================================

-- THEY TAKE OUT A PHONE. Without this the whole action happens somewhere V cannot see: they say
-- they will call somebody, do not move, and V's phone rings on its own.
--
-- COSMETIC AND NEVER LOAD-BEARING, exactly like the eye tell: the call must ring whether or not the
-- pose plays, so every failure here is a print and nothing more.
--
-- OWNERSHIP IS ASKED WITH Actions.OwnsBody -- the same function the anim branch refuses with, never
-- a copy of its rule. A crowd body stands in a vanilla workspot we have no claim to, so it gets no
-- pose; the phone still rings, because ringing is not a thing we do to their body.
-- HOW LONG THEY STAY ON THE PHONE when nothing else ends it. A workspot LOOPS -- left alone, it never
-- ends. Long enough to read as the act, short enough to end. (A text has no pose: NPCs use an implant.)
local PHONE_POSE_SEC = 7.0

-- HOW LONG THE PHONE GETS BEFORE V'S RINGS. The pose spawns a host and waits for it to stream in, so
-- "started" and "visible" are not the same instant; without this gap the ringtone beat the phone
-- into her hand.
local RING_DELAY_SEC = 1.2

-- How often the release rule is asked, and the ceiling no rule may exceed. The ceiling is the
-- backstop for a call that never formally ends: nothing may leave somebody holding a phone to their
-- ear for the rest of the session.
--
-- ONE SECOND, not a fraction of one. The rule watches a call ending, which happens on a human
-- timescale, so a finer poll buys nothing.
local POSE_POLL_SEC = 1.0
local POSE_MAX_SEC  = 600.0

-- HOW FAR AWAY IS WORTH ANIMATING. Nobody sees a gesture from across a district, and the pose costs a
-- host entity and a workspot mount.
local PHONE_SEE_M = 30.0

--- WHAT CAN THIS BODY ACTUALLY SHOW: 'pose' | 'fx' | 'none'.
---
--- One question asked in one place, because the three answers have three different reasons and the
--- callers must not each decide for themselves:
---   none  there is no body -- a VIRTUAL NPC is a map dot and a memory, not something that can raise
---         a hand. Also anybody too far to be seen: the gesture costs a host spawn and buys nothing.
---   fx    they are DRIVING. A workspot pose would fight the vehicle for the body; the eye tell is
---         the whole of what we can honestly show from a car seat.
---   pose  the ordinary case.
---
--- Ownership is folded in deliberately: a crowd body in a vanilla workspot is not ours to pose, and
--- that is the same "we cannot show this" answer, arrived at from a different direction.
function Actions.PhoneShowFor(npc)
    if not IsDefined(npc) then return 'none', 'no body -- they are not present' end

    -- IN A CAR. Asked before ownership: it is true of a companion we own as much as of anyone.
    local seat = NCN.ReadMount(Eid.Of(npc))
    if seat and seat.mounted == true then return 'fx', 'they are in a vehicle -- the tell only' end

    local owned, aid = Actions.OwnsBody(npc)
    if not owned then
        return 'fx', ('%s is a body we do not own'):format(tostring(aid or 'that NPC'))
    end

    -- TOO FAR TO SEE. Cheap last, because it is the only one that needs a position read.
    local d
    pcall(function()
        local pv, pn = Game.GetPlayer():GetWorldPosition(), npc:GetWorldPosition()
        d = Vector4.Distance(pv, pn)
    end)
    if type(d) == 'number' and d > PHONE_SEE_M then
        return 'none', ('%.0fm away -- nobody would see it'):format(d)
    end
    return 'pose', ''
end

function Actions.PlayPhonePose(npc, animId, holdSec)
    if not (AnimLibrary and AnimLibrary.Get and AnimLibrary.Get(animId)) then return false end
    local show, why = Actions.PhoneShowFor(npc)
    if show ~= 'pose' then
        -- The eye tell is fired by the caller either way, so `fx` needs nothing here -- this is only
        -- about the pose, and saying WHY keeps "we chose not to" apart from "it failed".
        print(('[NightCityNet] phone pose withheld -- %s (the message/call still lands)'):format(why))
        return false
    end
    local ok, msg = pcall(function()
        local _, m = AnimLibrary.Perform(npc, animId,
                                         function(s) print('[NCN][anim] ' .. tostring(s)) end)
        return m
    end)
    print(('[NightCityNet] phone pose %s: %s'):format(animId, tostring(ok and msg or 'threw')))
    if not ok then return false end

    -- ...AND PUT IT AWAY AGAIN.
    --
    -- THE REF, NOT THE BODY. This fires seconds later and the world may have gone; a handle kept
    -- across that is a pointer into nothing, and reading RTTI off one is an uncatchable AV. Bodies
    -- resolves against the session epoch, which is the whole reason Cron is pumped after
    -- Lifecycle.Tick.
    -- Required here, not at file scope: this module is wired by injection and both of these pull in
    -- chains that require us back (the same reason whenCopyAttached does it locally).
    local Cron   = require('lib/Cron')
    local Bodies = require('identity/Bodies')
    local ref    = Bodies.Ref(npc)
    -- CAPTURED, NOT READ LATER. This fires seconds after the fact and `AnimLibrary` is an INJECTED
    -- upvalue -- a CET reload re-runs Actions.Init and the callback would read whatever is there
    -- then, which is nil during the window before injection completes. Cron does not pcall its
    -- callbacks, so a throw here does not cost the pose, it costs every other timer due that frame.
    -- Caught by the headless test the moment it started pumping the scheduler.
    local Anim = AnimLibrary

    -- WHEN IT ENDS IS THE CALLER'S QUESTION: a call ends when the CALL ends, however long that is.
    -- A number is the simple "after N seconds" case and stays the default.
    local release = holdSec
    if type(release) ~= 'function' then
        local secs = tonumber(release) or PHONE_POSE_SEC
        release = function(elapsed) return elapsed >= secs end
    end

    local elapsed, id = 0, nil
    id = Cron.Every(POSE_POLL_SEC, function()
        elapsed = elapsed + POSE_POLL_SEC
        local done = false
        -- A predicate that throws must not leave the pose running forever, and must not take the
        -- rest of the frame's timers with it -- Cron does not pcall its callbacks.
        local okR, res = pcall(release, elapsed)
        if not okR then
            print('[NightCityNet] phone pose: the release rule threw -- ending it now')
            done = true
        else
            done = res and true or false
        end
        -- A HARD CEILING regardless of the rule. A call that never formally ends or a predicate that
        -- is simply wrong may not strand somebody holding a phone to their ear for the session.
        if elapsed >= POSE_MAX_SEC then done = true end
        if not done then return end

        if id then Cron.Halt(id) end
        if not (Anim and Anim.Stop) then return end
        local body = ref and Bodies.Get(ref) or nil
        if not IsDefined(body) then return end
        -- ONLY IF THEY ARE STILL DOING OURS. In the meantime they can have been sat down, put in a
        -- car, or moved into a scene -- and stopping THAT because a phone timer came due would be a
        -- teardown nobody asked for. AnimLibrary.Stop stops whatever is active, so the check has to
        -- happen here rather than inside it.
        local cur = Anim.CurrentActionInfo and Anim.CurrentActionInfo(body)
        if not (cur and cur.id == animId) then return end
        pcall(function() Anim.Stop(body, function(s) print('[NCN][anim] ' .. tostring(s)) end) end)
        print(('[NightCityNet] phone pose %s: done, they put it away'):format(animId))
    end)
    return true
end

-- Kept as the file-local name the call sites already use.
local playPhonePose = Actions.PlayPhonePose

-- THE EYE TELL, but never on a body that is not there. `fx` is the DRIVING case and the not-ours
-- case -- the tell is the whole of what we can show from a car seat. `none` is a virtual NPC (a map
-- dot and a memory, with no eyes to glow) or somebody too far to be seen, and it gets nothing: a
-- glow nobody is near enough to see is a cost with no witness.
local function phoneTell(npc)
    if Actions.PhoneShowFor(npc) == 'none' then return end
    startGlow(npc, GLOW_FLICK)
end
-- Exported for the reach-out provider: an NPC on a line to somebody else shows the eyes, not a phone.
Actions.PhoneTell = phoneTell

-- The NPC has somebody text V. `text` is the message; the resolver writes it (`say`), and a verb
-- that arrives with none is not dispatched -- an empty bubble in V's phone is worse than nothing.
--
-- EXPORTED (as Actions.SendMessage) because a THIRD caller wanted it: somebody kept at V's front
-- door texts rather than knocking. The contact, the thread check and the co-save are the phone
-- door's (phone/Phone.lua); this keeps what is about whoever ACTED: the tell and the event.
-- `npc` may be nil when the caller has only an id.
--- `opts.actorId` names the sender when there is no body to read one off; `opts.claim = false` refuses
--- a sender V has no number for, rather than minting one.
local function sendMessage(npc, who, text, opts)
    if not Phone then
        print('[NightCityNet] send message ignored -- the phone door is not wired'); return false
    end
    if type(who) ~= 'string' or who == '' then
        print('[NightCityNet] send message ignored -- nobody to send it from'); return false
    end
    text = tostring(text or '')
    if text == '' then
        print('[NightCityNet] send message ignored -- no text (the resolver wrote no `say` line)')
        return false
    end
    -- `actorId` is the bodiless answer to npcIdOf (a text from across town); with neither known the
    -- event is skipped, since an unnamed sender would write "someone had X message V" for every witness.
    local actorId = npcIdOf(npc) or (opts and opts.actorId)
    if actorId == '' then actorId = nil end
    -- Their own text is their own line, or Reika denies a text she sent (2026-09-18). Somebody they
    -- had text V files nothing: the line is not theirs and the third party did not say it here.
    local own = actorId ~= nil and who == actorId
    local ent = (who == npcIdOf(npc)) and npc or nil
    local sent, why, cid, name = Phone.Text(who, text,
        { claim = not (opts and opts.claim == false), name = contactNameFor(who, ent), ent = ent, file = own })
    if not sent then
        print('[NightCityNet] send message failed -- ' .. tostring(why)); return false
    end
    -- NPCs text through their implant: the eye tell is the witness, never a phone in the hand.
    phoneTell(npc)
    if actorId then
        Events.Emit('phone.sms', {
            npc = actorId, npcName = actorNameOf(npc, actorId), contactName = name, actorEid = Eid.ForEvent(npc),
            outcome = own and 'own' or nil, text = own and text or nil,
        })
    end
    print(('[NightCityNet] send message: %s -> %s: %s'):format(tostring(name), tostring(cid), text))
    return true
end

--- Have `who` text V. Published so the arrival can use it without a second copy of the contact
--- claiming and the thread checks. `npc` is optional -- pass the body when you have it.
---@param npc any|nil   the sender's body, when the caller holds one
---@param who string    their npcId
---@param text string
---@return boolean sent
Actions.SendMessage = sendMessage

--- Have `who` text V a PHOTOGRAPH with a line under it, through the phone door: the parked send
--- NCNPhotoMessage.reds owns lands once the screenshot store has indexed the file, and the caption is
--- co-saved and filed as their line when it does (docs/design/npc-selfie.md 0.1, sms-door.md §4).
---@param npc any|nil   the sender's body, when the caller holds one
---@param who string    their npcId
---@param text string   the message under the picture
---@param path string   the PNG in the game's own screenshot folder
---@return boolean parked  true = the send is parked on the store's enumeration, not yet visible
function Actions.SendPhoto(npc, who, text, path)
    if not Phone then
        print('[NightCityNet] send photo ignored -- the phone door is not wired'); return false
    end
    if type(who) ~= 'string' or who == '' then
        print('[NightCityNet] send photo ignored -- nobody to send it from'); return false
    end
    if type(path) ~= 'string' or path == '' then
        print('[NightCityNet] send photo ignored -- no picture was written'); return false
    end
    text = tostring(text or '')
    local ent = (who == npcIdOf(npc)) and npc or nil
    local sent, why, cid, name = Phone.Text(who, text,
        { claim = true, photo = path, name = contactNameFor(who, ent), ent = ent })
    if not sent then
        print('[NightCityNet] send photo failed -- ' .. tostring(why)); return false
    end
    if IsDefined(npc) then phoneTell(npc) end
    print(('[NightCityNet] send photo: %s -> %s parked with %s: %s'):format(tostring(name), tostring(cid), path, text))
    return true
end

-- V's phone rings, with `who` calling -- the speaker, from `Reach Out V`.
--
-- Call.Ring OWNS THE REFUSALS and they are not ours to duplicate -- no such JournalContact, a contact
-- nobody can answer, a call already up. It returns false and has already said why.
--- `actorId` is who is DOING the ringing, and it is what a bodiless turn has instead of `npc`: the
--- call itself needs only a contact id, so somebody across town can place one. `opening` is the
--- caller's first turn on the line when V picks up; nil = "(V answers the phone)".
local function placeCall(npc, who, actorId, opening)
    if not (Call and Call.Ring) then
        print('[NightCityNet] call ignored -- the call channel is not wired'); return false
    end
    if type(who) ~= 'string' or who == '' then
        print('[NightCityNet] call ignored -- nobody to call'); return false
    end
    if Call.Busy and Call.Busy() then
        print('[NightCityNet] call ignored -- a call is already up'); return false
    end
    -- Before the phone pose: Ring would refuse it seconds later, after they had mimed the call.
    local scene = Call.SceneRefusal and Call.SceneRefusal()
    if scene then print('[NightCityNet] call ignored -- ' .. scene); return false end
    local cid, name = claimContact(who, (who == npcIdOf(npc)) and npc or nil)
    if not cid then
        print('[NightCityNet] call failed -- ' .. tostring(name)); return false
    end
    -- THE POSE GETS A HEAD START. Starting it first was not enough: a workspot pose has to SPAWN A
    -- HOST and wait for it to stream in before anything is visible, so V's phone was ringing while
    -- the NPC was still empty-handed -- measured 17:42:42, pose and ring in the same second, the
    -- phone reaching her ear after the ringtone.
    --
    -- RING_DELAY is that gap and nothing more. Long enough for the host to land, short enough that
    -- it still reads as one act; Ring's own pending-call tick answers ~0.75s later again, so this
    -- is not additive with the pickup.
    -- HELD FOR THE WHOLE CALL. A call does not time-dilate anything -- V walks around while talking
    -- -- so the NPC can genuinely stay on the phone for its duration, and ending on a timer would
    -- put the handset away mid-conversation.
    --
    -- The floor matters: Ring is RING_DELAY_SEC away and the pickup a beat after that, so "no call
    -- is up" is TRUE for the first couple of seconds and would end the pose before it began.
    playPhonePose(npc, 'phone_call', function(elapsed)
        if elapsed < (RING_DELAY_SEC + 4.0) then return false end
        return not (Call and Call.Busy and Call.Busy())
    end)

    -- NO BODY REF NEEDED: ringing is a thing we do to V's phone with a contact id, and it stays
    -- correct even if the NPC streams out in the meantime -- somebody walking off mid-dial is a call
    -- that still connects, which is what would happen anyway.
    require('lib/Cron').After(RING_DELAY_SEC, function()
        if not Call.Ring(cid, 'npc', opening and { opening = opening } or nil) then
            print('[NightCityNet] call: ' .. tostring(name) .. ' (' .. cid .. ') would not ring')
            return
        end
        print('[NightCityNet] call: ' .. name .. ' (' .. cid .. ') is ringing V')
    end)

    phoneTell(npc)
    -- See sendMessage's emit: `actorId` is the bodiless answer, and neither known means no row rather
    -- than a durable one naming "someone".
    local actor = npcIdOf(npc) or ((type(actorId) == 'string' and actorId ~= '') and actorId or nil)
    if actor then
        Events.Emit('phone.call', {
            npc = actor, npcName = actorNameOf(npc, actor), contactName = name, actorEid = Eid.ForEvent(npc),
        })
    end
    -- TRUE MEANS "THE CALL IS ON ITS WAY", not "it rang" -- the ring is a second away and its own
    -- outcome is logged above. Nothing downstream waits on it.
    print(('[NightCityNet] call: %s (%s) -- phone up, ringing V in %.1fs')
          :format(name, cid, RING_DELAY_SEC))
    return true
end

-- ==========================================================================
-- REACHING SOMEBODY WHO IS NOT HERE. docs/design/npc-exchange-transports.md §4
--
-- `who` is a circle id, or `new:<name>` for a person the tag named who does not exist yet -- made
-- here, then reached like anyone else. `place` carries the wire ('call' | 'sms'); `text` is the
-- first line. The exchange itself is Reply's: this only opens it.
-- ==========================================================================
-- A crowd body with a face-only row is kept before it takes part in an exchange. True when they are
-- filed, or will be once their pending name lands (~0.1 s); false when the keep failed.
local function keepIfThin(body, npcId, why)
    if not Keep then return true end
    local row, known, whyR = require('NCNNatives').GetPersistedNpc(npcId)
    if not known then print('[NCN][reach] could not read ' .. npcId .. "'s row -- " .. tostring(whyR) .. '; keeping them anyway') end
    -- A name alone is the first-turn row (face + what V calls them), not a keep: Nayoko had one and
    -- was texted with no trade and no sheet (2026-09-19). Filed = a trade on file, or kept/carried.
    if type(row) == 'table' and (tostring(row.archetype or '') ~= '' or row.kept == true or row.carried == true) then
        return true
    end
    local okK, msg, deferred = Keep(body, npcId)
    print(('[NCN][reach] %s %s before %s -- %s'):format(npcId,
          okK and (deferred and 'will be kept once named' or 'kept') or 'could NOT be kept', why, tostring(msg)))
    return okK == true
end

local function reachOut(npc, who, text, place, actorId, line)
    if type(who) ~= 'string' or who == '' then
        print('[NightCityNet] reach out ignored -- nobody to reach'); return false
    end
    text = tostring(text or '')
    local selfId = npcIdOf(npc) or ((type(actorId) == 'string' and actorId ~= '') and actorId or nil)
    if not selfId then print('[NightCityNet] reach out ignored -- no npcId for the speaker'); return false end
    local method = (place == 'call') and 'call' or 'sms'

    -- V: their phone, with the SPEAKER on the other end -- never somebody else (one-reach-verb.md §5).
    -- A text needs V to hold their number already; a call is how V gets it.
    if who == 'V' then
        if method == 'call' then
            local opening = text ~= '' and ('(V picks up. You rang to say: ' .. text .. ')') or nil
            return placeCall(npc, selfId, selfId, opening)
        end
        return sendMessage(npc, selfId, text, { actorId = selfId, claim = false })
    end

    if not (Reply and Reply.OpenFrom) then
        print('[NightCityNet] reach out ignored -- Reply not wired'); return false
    end
    if text == '' then
        print('[NightCityNet] reach out ignored -- no first line (the resolver wrote no `say`)')
        return false
    end
    local selfName = actorNameOf(npc, selfId)
    local here = IsDefined(npc) and npc or nil

    local function open(friendId, friendName, tie)
        -- A call is heard in the room, so the caller keeps their body; a text is silent on both phones.
        local from = { npcId = selfId, name = selfName, body = here,
                       transport = (method == 'call' and here) and 'body' or 'phone' }
        local ok, why = Reply.OpenFrom(from,
            { { npcId = friendId, name = friendName, transport = 'phone' } }, text, nil, nil, method)
        if not ok then
            print(('[NightCityNet] reach out: %s -> %s refused -- %s'):format(selfName, friendName, tostring(why)))
            return false
        end
        if here then phoneTell(here) end   -- the eyes, not a handset: a link, not a phone
        -- Somebody reached who already existed gets the tie a minted friend gets from the mint, at
        -- both ends; without it "give her number" found nobody on the list (Nayoko, 2026-09-19).
        local N = require('NCNNatives')
        if tie and not (type(N.GetPersistedNpc) == 'function' and type(N.GraphFactAdd) == 'function') then
            print('[NCN][reach] the tie ' .. selfName .. ' <-> ' .. friendName .. ' was not filed -- natives missing (old DLL?)')
        elseif tie then
            local mineRow = N.GetPersistedNpc(selfId)
            local theirRow = N.GetPersistedNpc(friendId)
            local same = type(mineRow) == 'table' and type(theirRow) == 'table'
                         and tostring(mineRow.archetype or '') ~= '' and mineRow.archetype == theirRow.archetype
            local relation = same and 'colleague' or 'acquaintance'
            local okA = N.GraphFactAdd(selfId, selfName, 'relationship', relation, friendName, 'explicit')
            local okB = N.GraphFactAdd(friendId, friendName, 'relationship', relation, selfName, 'explicit')
            if not (okA and okB) then print(('[NCN][reach] the tie %s <-> %s was not filed (%s/%s)'):format(selfName, friendName, tostring(okA), tostring(okB))) end
        end
        if Events then
            Events.Emit('phone.reach', { npc = selfId, npcName = selfName, friend = friendId,
                                         friendName = friendName, method = method, actorEid = Eid.ForEvent(here) })
        end
        print(('[NightCityNet] reach out: %s -> %s by %s (%s)'):format(selfName, friendName, method, tostring(why)))
        return true
    end

    local newName = who:match('^new:(.+)$')
    if not newName then
        -- Somebody reached by their own body (standing here): kept first, so the far side of the
        -- wire has a trade and a sheet and the tie has a durable end -- same rule as the voucher.
        if who:find('^anon_') then
            local b = nil
            if BodyForId then
                local okB, got = pcall(BodyForId, who)
                if not okB then print('[NCN][reach] the body lookup for ' .. who .. ' threw -- ' .. tostring(got))
                elseif IsDefined(got) then b = got end
            end
            -- The lookup by id searches on its own terms and missed the Robyn the reach-out list had
            -- just shown standing there (2026-09-19): the list's own bodies are the fallback.
            if not b and here then
                for _, n in ipairs(Bodies.Shown(here)) do
                    if IsDefined(n.body) and npcIdOf(n.body) == who then b = n.body; break end
                end
            end
            if not b then print('[NCN][reach] no body near for ' .. who .. ' -- opening unkept')
            elseif not keepIfThin(b, who, 'being reached') then return false end
        end
        local n = require('NCNNatives').NameOf(who, nil)
        return open(who, n ~= '' and n or who, true)
    end

    if not MintPerson then
        print('[NightCityNet] reach out: cannot make ' .. newName .. ' -- MintPerson not wired')
        return false
    end
    -- A crowd voucher is KEPT first (calls-a-friend §8): their first-turn row is a face and nothing
    -- else, so the tie would hang off an id that repeats across saves. No keep, no mint.
    if here and selfId:find('^anon_') and not keepIfThin(here, selfId, 'vouching for ' .. newName) then
        return false
    end
    -- THE CONVERSATION THEY WERE NAMED IN, as the mint's hint: the beats before, V's ask, the line.
    -- The persona keeps its facts (a precinct, a favour owed), and sex falls to its pronouns when
    -- the pick said nothing. Without the pick it is the one line.
    local function saidIn(pick)
        local rows = {}
        for _, r in ipairs(type(pick) == 'table' and pick.recent or {}) do
            if type(r) == 'table' and r.text then rows[#rows + 1] = tostring(r.who or '?') .. ': ' .. tostring(r.text) end
        end
        local ask = type(pick) == 'table' and pick.playerLine or nil
        if type(ask) == 'string' and ask ~= '' then rows[#rows + 1] = 'V: ' .. ask end
        local own = (type(pick) == 'table' and pick.line) or line
        if type(own) == 'string' and own ~= '' then rows[#rows + 1] = tostring(selfName) .. ': ' .. own end
        return table.concat(rows, '\n')
    end
    local function mintAndOpen(trade, relation, sex, said)
        local r, why = MintPerson(selfId, selfName, newName, said or tostring(line or ''), trade or '', relation or '', sex or '')
        if type(r) ~= 'table' or not r.ok then
            print(('[NightCityNet] reach out: could not make %s -- %s')
                  :format(newName, tostring((type(r) == 'table' and r.why) or why)))
            return false
        end
        print(('[NCN][reach] %s named %s -> %s (%s%s%s)%s'):format(selfName, r.name, r.npcId,
              (relation and relation ~= '') and relation or 'acquaintance',
              (trade and trade ~= '') and (', a ' .. trade) or '',
              (sex and sex ~= '') and (', ' .. sex) or ', sex drawn',
              r.existed and ' (already made)' or ''))
        return open(r.npcId, r.name)
    end

    -- WHO THEY ARE, OFF THE LINE, before the mint: what they do ("my ripper" is a ripperdoc) and
    -- what they are to the speaker (a colleague, a sister). A second resolver call, so both are
    -- validated like any pick; every way it cannot be asked falls to the draw.
    if ArgsBegin then
        local phase, why = ArgsBegin('named person', newName, npc, nil, {
            npcId = selfId, line = tostring(line or ''),
            apply = function(_, tradeId, pick)
                local rel = type(pick) == 'table' and tostring(pick.place or ''):lower() or ''
                -- `say` carries the sex when the conversation said it; anything else is "not said".
                local sex = type(pick) == 'table' and tostring(pick.say or ''):lower():match('^%s*(%a+)') or ''
                if sex ~= 'female' and sex ~= 'male' then sex = '' end
                mintAndOpen(tradeId ~= 'drawn' and tradeId or '', rel, sex, saidIn(pick))
            end,
            onDeclined = function(_, _, pick) mintAndOpen('', '', '', saidIn(pick)) end,
        })
        if phase == 'resolving' or phase == 'dispatched' then return true end
        print(('[NCN][reach] who %s is was not asked (%s) -- drawn'):format(newName, tostring(why)))
    end
    return mintAndOpen('', '')
end

-- ==========================================================================
-- CLOTHES, AS AN ACTION.
--
-- WHICH ROUTE IS THE WARDROBE'S CALL, NOT THIS FILE'S. A named NPC swaps between the prebuilt
-- appearances their entity template ships (panam_default <-> panam_nude); a crowd body has none
-- authored, so its garment components are hidden instead. Both undo through the same redress, and the
-- DLL's wardrobe logs which route it took (wardrobe-native.md).
-- ==========================================================================

-- WHAT THE MODEL MAY WRITE is the catalog's (`kUndress`/`kGetDressed`/`kChangeOutfit`); the wardrobe
-- CATEGORY is ActionTail's, arriving as `{ kind='outfit', want }`:
--   'undress' | 'redress' | a want ('formal'/'sleep'/...) | '' = named none, ask rather than guess.
-- A fourteen-entry spelling table lived here; twelve rows had been unreachable since ResolveTag
-- started matching first. docs/design/action-tail-to-native.md §2

-- Carry out a clothes action. Returns true when something actually changed.
local function applyOutfitAction(npc, want)
    if want == '' then
        -- A bare "change outfit" names no destination. Said out loud rather than no-op'd, because a
        -- silent nothing is indistinguishable from a change that failed.
        print('[NightCityNet] outfit: asked to change, but into what? (the tag carried no category)')
        return false
    end
    local name = npcNameOf(npc)
    if want == 'redress' then
        -- SECOND RETURN IS THE REFUSAL. Redress answers ('', why) when a pose or scene owns the clothes;
        -- saying it out loud is the difference between "refused, and here is who holds them" and a body
        -- that silently did not change.
        local back, why = NCN.WriteRedress(npc)   -- logs itself: route, before, after
        back = back or ''
        if back == '' and why then
            print('[NightCityNet] redress refused -- ' .. tostring(why))
        end
        if back ~= '' then
            Events.Emit('social.dress', {
                outcome = 'redress', npc = npcIdOf(npc), npcName = name, actorEid = Eid.ForEvent(npc),
            })
        end
        return back ~= ''
    end
    -- nearM = 0 and asked rather than force: an asked-for change waives the distance and the quest-look
    -- refusals, but a pose that owns the clothes still refuses, which force would have thrown away.
    local nm, why = NCN.WriteOutfit(npc, want, { nearM = 0, asked = true })
    nm = nm or ''
    print(('[NightCityNet] outfit %s -> %s  (%s)')
          :format(want, nm ~= '' and nm or '(no change)', tostring(why)))
    if nm == '' then return false end
    -- No eye tell here, deliberately: the glow is for actions that land somewhere invisible. Clothes
    -- show themselves, and a glow on those is the noise that makes the money tell mean nothing.
    Events.Emit('social.dress', {
        outcome   = (want == 'undress') and 'undress' or 'changed',
        npc       = npcIdOf(npc), npcName = name,
        actorEid = Eid.ForEvent(npc),
    })
    return true
end

-- ==========================================================================
-- IS THIS BODY OURS TO POSE?
--
-- OWNED means PROMOTED (we carry their identity) or IN THE PARTY (already ours to command).
-- Everyone else is furniture the game is animating: a crowd body stands in a VANILLA workspot the
-- game is driving, and putting an anim on it means fighting that workspot on an NPC we have no claim
-- to. Measured: a sitting man was told to sit.
--
-- EXPOSED rather than inline, because a SECOND caller now needs the same judgement and needs it
-- EARLIER. Phase two (npc/ActionArgs.lua) buys an LLM call to pick which food somebody eats -- and
-- on a body this gate is about to refuse, that call could never have led anywhere. Asking here first
-- costs a table lookup; not asking costs a round trip per crowd NPC who mentions being hungry.
-- One function, two callers -- the rule at the top of this file, applied to a gate.
--
-- Returns (owned, npcId). npcId may be nil, and a nil id is NOT ownership: it means we could not
-- even ask who this is.
--
-- Lazy requires: npc/Party pulls in AIControl, which requires us back, so a file-scope require is a
-- cycle.
-- The DLL's: party, carried, or our copy in the world -- a copy counts only once it is a body (NCN.OwnsBody).
function Actions.OwnsBody(npc) return NCN.OwnsBody(npc) end

-- ==========================================================================
-- THE ACTIONS, IN ONE PLACE.
--
-- This chain used to live INSIDE the event handler, reachable only when the LLM emitted an
-- [ACTION: ...] tag -- so there was no way to make an NPC follow without talking them into it,
-- and a debug button would have had to RE-IMPLEMENT follow/leave/move. A second copy of the
-- same judgement is the bug this codebase keeps paying for (two dialogue lists, two npcId
-- derivations, two kinding rules, two world-field lists). One function, two callers: the
-- LLM's action tag, and the debug menu's buttons.
--
-- Every guard therefore applies to BOTH callers: the follow-disabled toggle and the target checks.
-- `force` is the ONE deliberate exception -- only the debug menu passes it, and it
-- buys exactly one thing: a direct money give that skips the yes/no card (see applyMoneyAction). It
-- has nothing to do with workspots. Sitting stopped being a refusal when ExitWorkspot gained its hard
-- cut; follow now stands a seated NPC up instead of bailing, so there is no seating guard to bypass.
-- ==========================================================================
--
-- THE FIRST PARAMETER IS A CATALOG ID, NEVER A SPELLING. Native resolved the model's tag against
-- action/ActionCatalog before the event was emitted; this chain tests ids and nothing else, so the 52
-- spellings it used to carry are gone and cannot drift from the table again.
-- docs/design/action-catalog.md §7.
--
-- THE THIRD PARAMETER IS AN OPTIONS TABLE, and a bare `true` still means `force`. Phase two of an
-- action (docs/design/action-arguments.md) needs to hand a verb its ARGUMENT -- which food, which
-- look -- and a fourth positional boolean would have been the fifteen-positional-strings mistake one
-- step further along.
--
--   opts.arg    the chosen candidate id, '' when there was none (then the verb keeps its default)
--   opts.tail   what followed the verb in the tag ('200', 'formal', 'unity'); '' when it carried none
--   opts.place  an optional second axis ('here' | 'bed' | 'shower'), passed to the anim library
--   opts.say    an optional line the resolver wrote; logged, never spoken from here
--   opts.requestId  the turn whose spoken line an action's follow-up resolver must inherit
--   opts.line   that spoken line itself, retained across overlapping turns
--   opts.playerLine  V's input for that turn, kept separate from the NPC's answer
--   opts.force  what the boolean used to be
function Actions.Apply(verb, actionTarget, opts)
    verb = tostring(verb or ''):lower()

    -- BACK-COMPAT, and it is load-bearing rather than politeness: the debug menu and three tests
    -- pass a boolean here, and a table-only signature would have turned `true` into an options table
    -- with no `force` -- a direct money give that silently starts asking V for permission instead.
    local force = (opts == true)
    if type(opts) ~= 'table' then opts = {} end
    force = force or (opts.force == true)
    local tail = tostring(opts.tail or '')

    -- A synced entry has no Scene row while its old workspot drains. Any later action on the same
    -- body supersedes that pending request before its timer can mount them unexpectedly.
    if IsDefined(actionTarget) and AnimLibrary and AnimLibrary.CancelPending then
        AnimLibrary.CancelPending(actionTarget, 'superseded by action ' .. verb)
    end

    -- LOG EVERY ACTION, WHOEVER ASKED. This print used to sit on the LLM event path only, so the
    -- debug menu's buttons ran completely silently -- and when the follower failed to survive a fast
    -- travel, the log could not even tell us whether they had been following in the first place. A
    -- diagnostic that only covers one of two callers is worse than none: it reads like proof.
    if verb ~= 'none' then
        -- npcNameOf, so the log names the person the same way the card, the memory and the prompt
        -- do. It read the record label, which is how "action: request money 750 -> Isabella Crawford"
        -- came to describe a turn with Carly Bates: the log was the only witness and it named the
        -- wrong body, which is worse than silence.
        local who = IsDefined(actionTarget) and npcNameOf(actionTarget) or 'nobody'
        print('[NightCityNet] action: ' .. verb .. (tail ~= '' and (' ' .. tail) or '')
              .. ' -> ' .. who)
    end

    -- THE NEEDS-A-BODY REFUSAL IS NOT HERE ANY MORE -- it moved to OnTag, which is the only caller
    -- that has an `ev.needsBody` to read. The per-branch `IsDefined` guards below stay as defence in
    -- depth for the debug panel and the roster, which call straight in with a body they just picked.
    -- npc-materialised-virtual.md §4.

    -- WHAT THE TAIL MEANT -- how many, how much, to whom, into what. ONE call for all three grammars
    -- (native/src/action/ActionTail.h); the verb and tail cross separately, never rejoined.
    -- nil is "we could not ask", not `kind='none'` -- the branches below refuse on it.
    -- Spelled out rather than `a and b or c`: `want` is legitimately ''.
    local tailParse
    if ParseTail then tailParse = ParseTail(verb, tail) end
    local outfitWant
    if type(tailParse) == 'table' and tailParse.kind == 'outfit' then
        outfitWant = tostring(tailParse.want or '')
    end

    if verb == 'none' then
        -- no-op
    elseif verb == 'follow' then
        if IsDefined(actionTarget) then
            if not NCN.FollowEnabled() then
                print('[NightCityNet] follow/join ignored — Follow actions disabled (CET menu)')
            else
                -- Sitting is a first step, not a refusal: ExitWorkspot below stands them up, then
                -- the follow lands. This used to bail on a workspot -- correct when the spot would
                -- not release cleanly, and ExitWorkspot's hard cut fixed that.
                -- FOLLOW IS THE MOVE THAT NEEDS A BODY OF OURS. A community body cannot leave its spot,
                -- so anyone the resolver cannot name gets a copy HERE -- at the moment movement is
                -- actually asked for -- and the command lands on that instead. A cast member, or a
                -- copy that already exists, runs through unchanged.
                withCommandableBody(actionTarget, function(body, via)
                    local wasOnSpot = npcInWorkspot(body)
                    -- Read here, before ExitWorkspot and the Idle transition below, so it describes
                    -- the spot we are leaving rather than whatever the async exit lands in.
                    local oursSpot  = wasOnSpot and ourWorkspot(body)
                    if wasOnSpot then
                        print('[NightCityNet] follow — standing them up out of the workspot first')
                        AIControl.ExitWorkspot(body)   -- soft, verify, hard, verify; logs itself
                    end
                    NCN.WriteCalm(body)
                    AIControl.EndWait(body)
                    -- MakeFollower's return was thrown away, so "not attached" read as success and
                    -- the button printed nothing at all.
                    local made = AIControl.MakeFollower(body)
                    if made then
                        -- WALKING WITH V IS NOT A POSE OR A CAR, so say so. Following has no mode of
                        -- its own, and without this a pose we set earlier stays on the stack under
                        -- the conversation: the moment it ended, Pop put them back in a chair that
                        -- ExitWorkspot had already taken away, busyForFollow read Anim, and the
                        -- upkeep quietly stopped commanding them. Idle flattens whatever was there.
                        -- Lazy requires: this file is wired by injection, and both modules require
                        -- things that require us.
                        pcall(function()
                            local fid = require('npc/Party').NpcIdOf(body)
                            if fid then require('npc/NpcState').To(fid, 'Idle', '', {}, body) end
                        end)

                        if wasOnSpot and not oursSpot then
                            -- A COMMUNITY spot: leaving it is not enough, because it pins their place
                            -- too and we cannot take it away. UnstickToV moves them off it once.
                            AIControl.UnstickToV(body)
                        else
                            -- Don't wait up to 5s for the upkeep tick to send the first command.
                            --
                            -- OUR OWN POSE COMES HERE TOO, and that is the fix for 2026-08-29 16:13:55:
                            -- `wait` mounts a device we spawned at their feet, so once ExitWorkspot
                            -- unmounts them nothing pulls them back and there is nothing to break free
                            -- of. Sending them through UnstickToV anyway teleported a follower who was
                            -- 1.3m away -- inside the 2.5m hold distance -- because the branch could
                            -- only see "in a workspot", not whose. If the exit ever fails to take, the
                            -- catch-up detector still owns it; ExitWorkspot says so out loud.
                            AIControl.NudgeFollow(body)
                        end

                        -- SAY THAT IT WORKED. Only the failure branch spoke, so a successful follow
                        -- was indistinguishable in the log from an action that never ran at all --
                        -- and confirming one meant inferring it from a workspot exit two lines away.
                        -- Absence read as success, which is the same trap as a log that stops.
                        -- WHICH BODY matters as much as whether: the four withCommandableBody paths
                        -- all end here, and "she is following" means something different for a copy
                        -- than for a community body that never got one.
                        -- WHOSE SPOT, not just whether there was one: the two take different repairs
                        -- above and only one of them teleports, so the log has to name which ran.
                        local spotNote = ''
                        if wasOnSpot then
                            spotNote = oursSpot and ' (stood up off our own pose -- no warp)'
                                                or  ' (stood up off a community spot -- unsticking)'
                        end
                        print(('[NightCityNet] follow: %s is following now -- commanding %s%s')
                              :format(npcNameOf(body), tostring(via or 'an unnamed path'), spotNote))
                    else
                        print('[NightCityNet] follow FAILED — MakeFollower refused (not attached?) -- '
                              .. 'commanding ' .. tostring(via or 'an unnamed path'))
                    end
                end)
            end
        end
    elseif verb == 'leave' then
        if IsDefined(actionTarget) then
            -- BEFORE the body is freed, while npcIdOf can still read it. Her own Leave on paid time is
            -- a walkout; the panel's Dismiss button (force) is V sending her home (engagement.md §5).
            closeEngagement(actionTarget, force and 'dismissed' or 'walked', 0)
            local leaverId = npcIdOf(actionTarget)
            NCN.WriteCalm(actionTarget)
            AIControl.FreeFollower(actionTarget)
            -- LEAVING ENDS "WITH V": nothing rebuilds them after a load (kept-with-v.md §3).
            -- FreeFollower already unsummoned the copy, hence bodyGone -- as RosterVerbs.Dismiss does.
            if leaverId then require('NCNNatives').ReleaseCarried(leaverId, { bodyGone = true }) end
        end
    -- STAY PUT WITHOUT GOING AWAY, and without a pose: NOT `leave` (that despawns a copy). A follower
    -- is always a copy or a named body, so the role clears and the game's own idle stands them there.
    elseif verb == 'wait' then
        if IsDefined(actionTarget) then
            NCN.WriteCalm(actionTarget)
            local cleared = AIControl.WaitHere(actionTarget, tail)
            print(('[NightCityNet] wait: %s stays put (role %s)'):format(
                npcNameOf(actionTarget), cleared and 'cleared' or 'kept -- a crowd body'))
        end
    -- THE NARRATIVE TIME SKIP, V's party along (narrative-timeskip.md). Never offered: the player or the game
    -- master will start it; today only the debug buttons do. No target: it is V's time, not an NPC's.
    elseif verb == 'pass time' then
        if tailParse == nil then
            local why = 'its tail could not be read -- is the DLL loaded?'
            print('[NightCityNet] pass time refused: ' .. why)
            return false, why
        end
        if type(tailParse) ~= 'table' or tailParse.kind ~= 'skip' then
            local why = 'no duration in "' .. tail .. '"'
            print('[NightCityNet] pass time refused: ' .. why)
            return false, why
        end
        local ok, why = NCN.WriteTimeSkip(tailParse.minutes, tailParse.where, tostring(opts.summary or ''))
        print('[NightCityNet] pass time ' .. tail .. ': ' .. (ok and 'started' or ('refused: ' .. tostring(why))))
        return ok == true, why
    -- RIDING ALONG. Several spellings because the LLM writes the tag itself and will not always
    -- reproduce the label from available_actions exactly; a near-miss must not silently become a
    -- no-op. `== 'leave vehicle'` cannot collide with `== 'leave'` above -- these are equality
    -- tests, not prefix matches.
    elseif verb == 'enter vehicle' then
        if IsDefined(actionTarget) then
            -- Same rule as follow: stand them up first. They cannot walk to a door while the spot
            -- still owns them.
            if npcInWorkspot(actionTarget) then
                print('[NightCityNet] enter vehicle — standing them up out of the workspot first')
                AIControl.ExitWorkspot(actionTarget)   -- soft, verify, hard, verify; logs itself
            end
            NCN.WriteCalm(actionTarget)
            -- AN AV OF OURS FIRST: the one V sits in, else a parked one near them. `none` = no AV applies,
            -- which is the car path below; any other refusal is the answer (av-flight.md).
            local riderId = npcIdOf(actionTarget)
            local av = riderId and NCN.BoardAv('', riderId) or nil   -- nil (no DLL answer): the car path
            if av and av.ok then
                print(('[NightCityNet] enter vehicle: %s boards our AV (%s)'):format(npcNameOf(actionTarget), tostring(av.seat or 'seated')))
            elseif av and not av.none then
                print(('[NightCityNet] enter vehicle: %s not into our AV -- %s'):format(npcNameOf(actionTarget), tostring(av.why)))
            else
                -- A named seat is a preference: taken, they still get in, anywhere but the wheel.
                local seats = type(tailParse) == 'table' and tailParse.kind == 'seat' and tailParse.seats or nil
                -- The car V sits in, else V's own parked here: what offered this verb (`car_here`).
                local board, bwhy = NCN.ReadBoardableCar()
                local car = board and board.car or ''
                if not board then print('[NightCityNet] enter vehicle: no car read -- ' .. tostring(bwhy)) end
                local free, fwhy
                if seats and car ~= '' then free, fwhy = NCN.ReadFreeSeat(car, seats) end
                local seat = free and free.seat ~= '' and free.seat or nil
                if seats and not seat then
                    print('[NightCityNet] enter vehicle: ' .. table.concat(seats, '/') .. ' not free -- any passenger seat'
                          .. (fwhy and (' (' .. tostring(fwhy) .. ')') or ''))
                end
                local r, ewhy = NCN.EnterCar(Eid.Of(actionTarget), car, seat ~= nil and free.isDriver == true, seat)
                if not (type(r) == 'table' and r.ok == true) then
                    print('[NightCityNet] enter vehicle: ' .. tostring(r and r.why or ewhy))
                end
            end
        end
    elseif verb == 'exit vehicle' then
        if IsDefined(actionTarget) then
            -- Out of an AV of ours at its door when they ride one; `none` = they do not, the car path.
            local riderId = npcIdOf(actionTarget)
            local av = riderId and NCN.AlightAv('', riderId) or nil
            if av and not av.none then
                print(('[NightCityNet] exit vehicle: %s %s'):format(npcNameOf(actionTarget),
                      av.ok and 'out of our AV' or ('stays in our AV -- ' .. tostring(av.why))))
            else
                local r, why = NCN.ExitCar(Eid.Of(actionTarget), false)
                if not (type(r) == 'table' and r.ok == true) then
                    print('[NightCityNet] exit vehicle: ' .. tostring(r and r.why or why))
                end
            end
        end
    elseif verb == 'change seat' then
        local seats = type(tailParse) == 'table' and tailParse.kind == 'seat' and tailParse.seats or nil
        if not seats then
            print('[NightCityNet] change seat: "' .. tail .. '" names no seat -- staying put')
        elseif IsDefined(actionTarget) then
            local r, why = NCN.WriteCarSeat(Eid.Of(actionTarget), seats)
            if not (type(r) == 'table' and r.ok == true) then
                print('[NightCityNet] change seat: ' .. tostring(r and r.why or why))
            end
        end
    elseif verb == 'move' then
        -- Native from the crosshair to the turn back (NCN_StartMove, order-queue-native.md §8).
        if IsDefined(actionTarget) then
            local r, why = require('NCNNatives').StartMove(Eid.Of(actionTarget))
            local who = npcNameOf(actionTarget)
            if not r then
                print(('[NightCityNet] move: %s not ordered -- %s'):format(who, tostring(why)))
            elseif not r.ok then
                print(('[NightCityNet] move refused -- %s: %s'):format(who, tostring(r.why)))
            elseif r.unchecked then
                print(('[NightCityNet] move: %s walks to the crosshair UNCHECKED -- %s'):format(who, tostring(r.unchecked)))
            else
                print(('[NightCityNet] move: %s walks %.0fm to a spot %.1fm from the crosshair%s')
                      :format(who, tonumber(r.lengthM) or -1, tonumber(r.offM) or 0,
                              r.replaced and ' (replaces the last move)' or ''))
            end
        end
    elseif verb == 'drive to' or verb == 'drive to marker' then
        -- Native end to end: the place, the pin, the car, the memory (NCN_StartDrive, npc-vehicle-mount.md).
        if verb == 'drive to marker' then tail = 'marker' end
        if IsDefined(actionTarget) then
            local r, why = require('NCNNatives').StartDrive(Eid.Of(actionTarget), tail)
            local who = npcNameOf(actionTarget)
            if not r then
                print(('[NightCityNet] drive to: %s not ordered -- %s'):format(who, tostring(why)))
            elseif not r.ok then
                print(('[NightCityNet] drive to "%s" refused -- %s: %s'):format(tostring(tail), who, tostring(r.why)))
            else
                print(('[NightCityNet] drive to: %s drives to %s, %.0fm'):format(who, tostring(r.place), tonumber(r.distM) or -1))
            end
        else
            print(('[NightCityNet] drive to "%s" ignored -- no body to drive'):format(tostring(tail)))
        end
    elseif verb == 'fly to' or verb == 'fly to marker' then
        -- Native end to end: the AV V rides in, the place, the route, the landing, the memory. No body: the AI is
        -- the AV's voice (speaker-carriers.md §8a).
        if verb == 'fly to marker' then tail = 'marker' end
        local r, why = require('NCNNatives').StartFlight(tail)
        if not r then
            print(('[NightCityNet] fly to: not ordered -- %s'):format(tostring(why)))
        elseif not r.ok then
            print(('[NightCityNet] fly to "%s" refused -- %s'):format(tostring(tail), tostring(r.why)))
        else
            print(('[NightCityNet] fly to: %s, %.0fm'):format(tostring(r.place), tonumber(r.distM) or -1))
        end
    elseif verb == 'open doors' or verb == 'close doors' or verb == 'clear windows' or verb == 'tint windows' then
        -- The cabin of the AV V rides in, native (speaker-carriers.md §8a).
        local what = ({ ['open doors'] = 'doors_open', ['close doors'] = 'doors_closed',
                        ['clear windows'] = 'windows_clear', ['tint windows'] = 'windows_tinted' })[verb]
        local r, why = require('NCNNatives').WriteAvCabin(what)
        print(('[NightCityNet] %s: %s'):format(verb, r and 'done' or ('not done -- ' .. tostring(why))))
    elseif verb == 'distract' then
        if IsDefined(actionTarget) then
            -- Whoever V is looking at is who they turn on -- one guard covers all three calls.
            local targetNpc = Bodies.LookedAt()
            if IsDefined(targetNpc) then
                turnHostile(actionTarget, targetNpc)
                TargetTrackingExtension.InjectThreat(actionTarget, targetNpc)
                AIActionHelper.TryStartCombatWithTarget(actionTarget, targetNpc)
            end
        end
    -- The NPC shares their number -> a contact in V's phone. Several spellings: the model writes the
    -- tag itself and a near-miss must not fall through to the anim/unknown branch.
    elseif verb == 'share contact' then
        -- opts.arg = WHOSE number, when phase two picked somebody they know instead of themselves.
        -- Absent = their own, which is what this verb always meant and still does.
        shareContact(actionTarget, opts.arg, opts.npcId)
    -- THE ONE PHONE VERB: V's phone, or an exchange with somebody who is not here. NO BODY NEEDED --
    -- an NPC halfway across Night City can do it; the pose and the eye tell decline on their own when
    -- nobody is there to see them. docs/design/one-reach-verb.md
    elseif verb == 'reach out' then
        reachOut(actionTarget, opts.arg, opts.say, opts.place, opts.npcId, opts.line)
    -- The NPC shows V where they are -> a named pin on the world map. Same spelling-tolerance rule as
    -- Share Contact: the model writes the tag itself, and a near-miss must not fall through to the
    -- anim branch and be reported as an unknown action.
    --
    -- WHOSE LOCATION, SAID IN THE VERB. `share my location` is the name the model is offered; the
    -- rest are back-compat, kept because the tag is written by the model and 51 character sheets
    -- still say "Share Location".
    --
    -- `mark on map` / `mark location` USED TO LAND HERE AND NO LONGER DO. They name no subject,
    -- which is the ambiguity this rename exists to remove -- so unclaimed they fall through and are
    -- reported as an unknown action, which is loud. What must not happen again is one of them
    -- silently pinning a BODY while the line said somewhere else. The move costs nothing measured:
    -- across 44 emissions in build/refusal_probe.json the model wrote `Share Location` every time
    -- and neither of those spellings once.
    elseif verb == 'share location' then
        shareLocation(actionTarget, opts.npcId)
    -- Somebody across town sets off to V. opts.npcId is the bodiless answer to "who".
    elseif verb == 'come over' then
        comeOver(actionTarget, opts.npcId)
    -- THE MOVER CROSSES THE ROOM. opts.arg = who (the resolver's pick, or the panel's text); bare
    -- falls down resolveOtherNpc's ladder to V's aim, then the nearest person. The spellings here
    -- are the raw-tag fallback -- ActionArgs canonicalises its own aliases before dispatch.
    elseif verb == 'walk up to' then
        if IsDefined(actionTarget) then walkUpTo(actionTarget, opts.arg) end
    -- THE SPEAKER STARTS A REAL FIGHT. opts.arg = who, an entity id off Actions.FightTargets, from
    -- phase two (npc/ArgProviders `attack`) or the panel; nothing else is taken for it.
    elseif verb == 'attack' then
        if IsDefined(actionTarget) then startFight(actionTarget, opts.arg) end
    -- A GUN ON THEM AND THEY BOLT: released, then the game's own flee (holdup-robbery.md §4b).
    elseif verb == 'run for it' then
        local runner = opts.npcId or (IsDefined(actionTarget) and npcIdOf(actionTarget)) or nil
        local ran, why = NCN.HoldupRun(runner)
        if not ran then print('[NCN][holdup] ' .. tostring(runner) .. ' could not run: ' .. tostring(why)) end
    -- MAKING A MOVE. opts.arg = who, from phase two ('V' or an npcId). Before the anim fallback:
    -- `intimate` is not a manifest id, so without a branch it reads as an unknown action.
    elseif (verb == 'intimate' or outfitWant == 'undress') and not NCN.AdultContent() then
        print(('[NightCityNet] %s refused -- adult_content is off'):format(verb))
        return false
    elseif verb == 'intimate' then
        -- `byPlayer` rides opts so the hotkey (V's own press) skips the card the model's tag gets.
        if IsDefined(actionTarget) then
            beginIntimate(actionTarget, opts.arg, {
                byPlayer = opts.byPlayer == true, requestId = opts.requestId, line = opts.line,
                playerLine = opts.playerLine,
            })
        end
    -- CLOTHES. Explicit, and before the anim fallback: `undress` is not a manifest id, so without a
    -- branch of its own it would fall through and be reported as an unknown action.
    elseif outfitWant ~= nil then
        -- NOT DURING A SCENE, and this guard belongs HERE and not only in the menu. The context build
        -- withholds the verb, but withholding is an offer-side rule and the model writes its own
        -- tags -- a stray `[ACTION: Get Dressed]` would otherwise redress an actor mid-scene. That is
        -- not hypothetical: redressing ("+unstripped components") is the first half of what the
        -- 22:02:50 action did before it moved her. The scene owns both bodies' clothes; it strips on
        -- entry and the release puts back what was there.
        -- A POSE THAT UNDRESSED THEM OWNS THE CLOTHES, and the refusal for that is NOT here: it lives on
        -- the DLL's wardrobe (NCN.ReadMayChangeOutfit / WriteRedress / WriteUndress), so the console and
        -- the panel buttons inherit it instead of each growing their own copy. The first version of this
        -- fix sat right here and three other paths walked past it. This branch just reports what the
        -- wardrobe said -- second caller, never a second implementation.
        local sceneId = IsDefined(actionTarget) and npcIdOf(actionTarget) or nil
        if sceneId and NCN.StateStackIn(sceneId, 'Synced') == true then
            print('[NightCityNet] clothes action refused -- they are in the middle of a scene')
        elseif IsDefined(actionTarget) then
            applyOutfitAction(actionTarget, outfitWant)
        end
    else
        -- ANIM LIBRARY actions (smoke / sit_chair / sleep / shower / ...): the manifest id IS the
        -- action token. Spaces->underscores so "sit chair" and "sit_chair" both resolve. Perform frees
        -- a follower and finds the spot itself (incl. user-placed NIF markers). A synced (two-actor)
        -- action dispatches ONLY from inside a running scene, where the partner is already known.
        -- AN UNRESOLVED TAG LANDS HERE TOO. Native sends verb='' for anything not in the table, and
        -- OnTag passes the raw tag through as the verb -- which is exactly what the anim manifest is
        -- keyed on. `stop`, `eat`, `drink` and `smoke` ARE catalog ids and also land here, because
        -- their handler has always been this branch; they are rows only so their spellings resolve.
        local animId = (verb:gsub(' ', '_'))

        local a = AnimLibrary and AnimLibrary.Get and AnimLibrary.Get(animId)

        -- WE ONLY POSE NPCs WE OWN -- and only for things the anim library actually recognises.
        --
        -- GATED ON `a`, NOT ON REACHING THIS BRANCH. The first cut checked before the lookup and
        -- refused every action that fell into this else -- including `give money` and `request money`,
        -- which are dispatched further down the same block. test_actions_eyefx caught it: the request
        -- card never opened. If AnimLibrary does not know the id, this is not a pose and not ours to
        -- police.
        --
        -- Measured 2026-08-03: the model told Coach Fred -- a skill trainer already `sitting`,
        -- workspot=true, whom V had merely walked up to -- to `seated`, and we dispatched it. We made
        -- a sitting man sit, and told seven witnesses he had started sitting.
        --
        -- A crowd body stands in a VANILLA workspot the game is driving; putting an anim on it means
        -- re-entering or fighting that workspot on an NPC we have no claim to. OWNED means PROMOTED
        -- (we carry their identity, [[promoted-means-carried]]) or IN THE PARTY (already ours to
        -- command). Everyone else is furniture the game is animating.
        --
        -- STOP IS EXEMPT, deliberately: if an anim ever did land on a body we do not own -- an older
        -- build, a route this gate does not cover -- refusing to stop it would strand that NPC in our
        -- pose permanently, which is strictly worse than the bug this prevents.
        if a and animId ~= ((AnimLibrary and AnimLibrary.STOP_ID) or 'stop') then
            local owned, aid = Actions.OwnsBody(actionTarget)
            if not owned then
                print(('[NCN][anim] withheld "%s" -- %s is not ours: no copy of them, not promoted, '
                       .. 'not in the party. They are in a vanilla workspot the game is driving.')
                      :format(animId, tostring(aid or 'that NPC')))
                return false
            end
        end
        -- Both scene tags need the partner, which the library holds and this file must not guess.
        local inScene = IsDefined(actionTarget) and AnimLibrary and AnimLibrary.SyncedPartner
                        and AnimLibrary.SyncedPartner(actionTarget) or nil
        local report = function(s) print('[NCN][anim] ' .. tostring(s)) end
        if animId == (AnimLibrary and AnimLibrary.STOP_ID or 'stop') then
            -- STOP MUST ALWAYS WORK. Two records describe one scene and they have different
            -- lifetimes: the native mode survives a CET Lua reload, the library's pair table does
            -- not. Gating this on the pair alone stranded the NPC -- native still says Synced, so the
            -- gate refuses every solo anim and Brain blocks every body verb, while `stop` answers
            -- "they are not in a scene" and nothing at all can move. Every route out was closed.
            --
            -- So the pair is released WHEN THERE IS ONE, and the state goes to Idle either way.
            if IsDefined(inScene) then
                AnimLibrary.StopSynced(actionTarget, nil, report)
            else
                -- No pair to release; still get them out of the mode, and out of whatever workspot
                -- the body is holding. Stop is safe on a body that is not animating.
                pcall(function() AnimLibrary.Stop(actionTarget, report) end)
                print('[NightCityNet] "stop": no live pair -- releasing the state anyway')
            end
            -- THE STAND-IN, unconditionally -- the rule the panel's STOP carries: the double is in no
            -- pair the library knows about, and what it prevents is an invisible V left standing in
            -- the room. Cleanup no-ops when there is nothing to clean.
            if AnimDouble then pcall(function() AnimDouble.Cleanup() end) end
            print('[NightCityNet] action: stop -> scene released')
        elseif a and a.kind == 'synced' and IsDefined(inScene) then
            -- A POSE CHANGE, not a new scene: same pair, same anchor, only the animation differs.
            -- The dispatch half of the switch -- AvailableActions withholds the same rows.
            if not AnimLibrary.ModelPosePicking() then
                print('[NightCityNet] anim pose ' .. animId
                      .. ' refused -- mid-scene pose changes are off')
            else
                local _, msg = AnimLibrary.PerformSyncedPose(actionTarget, animId, report)
                print('[NightCityNet] anim pose ' .. animId .. ': ' .. tostring(msg))
            end
        elseif a then
            if a.kind == 'synced' then
                print('[NightCityNet] anim "' .. animId .. '" is a two-actor action; not dispatched from a tag')
            elseif a.kind == 'tableau' then
                -- Same refusal, N actors. Perform would read the absent `slot` and mount nothing --
                -- but only after SpawnAnimHost had deleted the host a running tableau sits on.
                print('[NightCityNet] anim "' .. animId .. '" is an N-actor tableau; not dispatched from a tag')
            elseif IsDefined(actionTarget) then
                -- PHASE TWO'S ANSWER, WHEN THERE WAS ONE. For an anim verb the argument is the hand
                -- prop: which food, which bottle. No argument -> nil opts -> the manifest default,
                -- which is exactly what this branch did before the resolver existed.
                local animOpts = nil
                if type(opts.arg) == 'string' and opts.arg ~= '' then
                    animOpts = { prop = { item = opts.arg }, place = opts.place }
                elseif opts.place then
                    animOpts = { place = opts.place }
                end
                local _, msg = AnimLibrary.Perform(actionTarget, animId,
                    function(s) print('[NCN][anim] ' .. tostring(s)) end, animOpts)
                print('[NightCityNet] anim action ' .. animId .. ': ' .. tostring(msg))
            else
                print('[NightCityNet] anim "' .. animId .. '" ignored -- no NPC target')
            end
        -- Money is not a fixed keyword (it carries an amount and sometimes a recipient), so it is
        -- matched by the parser rather than an equality test. applyMoneyAction returns false ONLY when
        -- the string is not a money action at all -- then it is genuinely unknown.
        --
        -- The ONE branch handed a target it has not checked: every other verb needs a live body, but
        -- an NPC->V give with no source credits V from nothing, and applyMoneyAction owns that call.
        --
        -- ITEMS AND EDDIES, each owned by the verb that reached here, both off the ONE tail parse.
        -- No `if verb ==` branch for these seven ids: test_action_catalog pins them as parser-owned.
        elseif tailParse == nil then
            -- No tail parser is a refusal, said out loud -- a Lua fallback would be the second
            -- implementation this change deleted, drifting in silence (findVendorItem's rule).
            print('[NightCityNet] action refused: "' .. verb .. '" needs its tail read and the brain '
                  .. 'did not answer -- is the DLL loaded?')
        elseif not applyItemAction(tailParse, actionTarget)
           and not applyMoneyAction(tailParse, actionTarget, force) then
            print('[NightCityNet] Unknown action: ' .. verb
                  .. (tail ~= '' and (' ' .. tail) or ''))
        end
    end
end

-- ==========================================================================
-- THE MODEL'S TAG, END TO END -- one route, replacing four. init.lua's `action` branch used to test
-- six selfie spellings inline, then Call.OnAction, then ActionArgs (its own alias map), then Apply
-- (a 54-test chain and a JSON file): four answers to a question native has already answered.
--
-- `ev` is the `action` event: `action` raw, `verb` the catalog id ('' = not a verb), `tail`, `needsBody`.
-- docs/design/action-catalog.md §6, §7
-- ==========================================================================

---@return boolean handled  false only when nothing was dispatched at all
function Actions.OnTag(ev, actionTarget)
    if type(ev) ~= 'table' then return false end
    local verb = tostring(ev.verb or ''):lower()
    local tail = tostring(ev.tail or '')
    local raw  = tostring(ev.action or ''):lower()

    -- NOT A CATALOG VERB: an AnimLibrary pose id, or a string nobody owns. The raw tag IS the anim
    -- manifest's key, so it becomes the dispatch verb and Apply's final branch answers for it --
    -- exactly what happened before, and the only path where the raw tag is still matched on.
    local dispatchVerb = (verb ~= '') and verb or raw
    if dispatchVerb == '' then return false end

    -- NO BODY, AND THIS VERB NEEDS ONE. Said once, out loud, off the SAME table the brain filtered
    -- the menu with: if this ever fires, the two gates have drifted and the offer side is the bug.
    -- Only a resolved verb can be refused -- an unresolved tag reaches the anim branch, which says
    -- "no NPC target" itself, and refusing every unknown string here would swallow that.
    if verb ~= '' and verb ~= 'none' and ev.needsBody and not IsDefined(actionTarget) then
        print('[NightCityNet] action refused: "' .. dispatchVerb .. '" needs a body and this turn '
              .. 'has none (a call or a text). It should not have been offered -- '
              .. 'docs/design/npc-materialised-virtual.md')
        return false
    end

    -- AN NPC NEVER SKIPS V'S TIME. Not offered, but the brain still dispatches a tag nobody offered;
    -- the player or the game master will start it (narrative-timeskip.md §2).
    if verb == 'pass time' then
        print('[NightCityNet] action refused: "pass time" came from a reply -- an NPC never starts a time skip')
        return false
    end

    -- THEY HUNG UP. Deferred inside Call: disconnecting the moment the stream ends would cut the
    -- goodbye off mid-word. Not-a-call is now an honest line rather than "Unknown action", and it is
    -- reachable at all because `end conversation` resolves here instead of falling past a literal.
    if verb == 'endconversation' then
        if Call and Call.OnAction and Call.OnAction(ev.requestId, 'endconversation') then
            return true
        end
        -- A beat of an NPC-to-NPC exchange, text or call: the exchange closes after this line.
        if Reply and Reply.OnAction
           and Reply.OnAction(ev.requestId, 'endconversation', ev.toNpcId, ev.npcId) then
            return true
        end
        print('[NightCityNet] endconversation ignored -- this turn is not a call and not a beat of an exchange')
        return false
    end

    -- A SELFIE NEEDS NO BODY, so it goes before phase two: ActionArgs keys on the target's npcId and
    -- a text from across town has no target. The composition is phase two of its own kind
    -- (phone/Selfie.lua) and which CHANNEL the turn is on lives in init.lua, so this is a closure.
    if verb == 'selfie' then
        if not RequestSelfie then
            print('[NightCityNet] selfie ignored -- the composer is not wired'); return false
        end
        local okS, whyS = RequestSelfie(tostring(ev.npcId or ''), ev.requestId, actionTarget)
        print(('[NCN][selfie] %s: %s%s'):format(tostring(ev.npcId), okS and '' or 'no picture -- ',
                                                tostring(whyS)))
        return okS and true or false
    end

    -- PHASE TWO, IF THIS VERB HAS ONE: `eat` names no food, `intimate` names nobody. It cannot stop
    -- an action except by an explicit `declined` -- every other answer falls through to the dispatch
    -- below (docs/design/action-arguments.md).
    if ArgsBegin then
        local phase, why = ArgsBegin(dispatchVerb, tail, actionTarget, ev.requestId,
                                     { npcId = tostring(ev.npcId or ''), playerLine = ev.playerLine })
        if phase ~= 'passthrough' then
            print(('[NCN][args] %s: %s (%s)'):format(dispatchVerb, phase, tostring(why)))
            return phase == 'dispatched' or phase == 'resolving'
        end
    end

    -- `npcId` RIDES ALONG because the body no longer always answers it: the phone verbs run with no
    -- puppet, and "who is doing this" is still needed for the event row.
    Actions.Apply(dispatchVerb, actionTarget,
                  { tail = tail, requestId = ev.requestId, npcId = tostring(ev.npcId or ''),
                    playerLine = ev.playerLine })
    return true
end

-- ==========================================================================
-- Wiring
-- ==========================================================================

-- Inject sibling modules. Called once from init.lua, right after the requires.
function Actions.Init(d)
    d = d or {}
    AIControl       = d.AIControl
    Events         = d.Events
    NCNMoneyPrompt  = d.NCNMoneyPrompt
    AnimLibrary     = d.AnimLibrary
    Phone           = d.Phone        -- texts and contacts; absent = those actions no-op and say so
    Call            = d.Call         -- for [ACTION: call]; absent = it no-ops and says so
    AnimDouble      = d.AnimDouble   -- for `stop`; absent = the scene ends but V stays hidden
    ProgressBar     = d.ProgressBar  -- the transfer bar; absent = every transfer settles at once
    Consent         = d.Consent      -- the intimacy gate; declared in Deps, so absent is loud
    PickIntimatePose = d.PickIntimatePose
    -- OnTag's two, both closures rather than modules: the selfie needs the turn's CHANNEL and the
    -- argument resolver requires this file back. Injecting them keeps the cycle out of the requires.
    RequestSelfie   = d.RequestSelfie
    Reply           = d.Reply        -- for [ACTION: reach out]; absent = it no-ops and says so
    MintPerson      = d.MintPerson   -- ...and the person it names, when they do not exist yet
    Keep            = d.Keep         -- ...after the crowd body naming them is kept, so the tie has a durable end
    BodyForId       = d.BodyForId    -- ...and the body of somebody reached where they stand, kept the same way
    PinToFriend     = d.PinToFriend  -- share location after an exchange: the pin goes to the far side
    ArriveAt        = d.ArriveAt     -- for [ACTION: come over]; absent = it no-ops and says so
    ArgsBegin       = d.ArgsBegin
    -- What the tail after the verb meant (action/ActionTail.h). Injected so a headless test stubs one
    -- seam, and a missing brain is one refusal rather than three silent no-ops.
    ParseTail       = d.ParseTail
end

return Actions
