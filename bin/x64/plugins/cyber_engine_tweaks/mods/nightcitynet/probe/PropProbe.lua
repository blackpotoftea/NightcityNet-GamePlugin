--[[
probe/PropProbe.lua — NightCityNet

WHICH VANILLA ITEMS ACTUALLY APPEAR IN AN NPC'S HAND.

Our NPCs mime `eat` and `drink`: those manifest rows carry no `prop`, and a prop needs a TweakDB
`Items.*` record because AttachProp is GiveItem + AddItemToSlot and both take an ItemID. Four props
work today (cigarette, cellphone x2, and a modded dp77 record — so non-vanilla records attach fine),
and the ONLY thing between us and the rest is not knowing which ids render. There is no offline
source: AMM's db.sqlite3 has entities, appearances and workspots but no items table. So it is a
runtime question, and this is what asks it.

  Scan(npc, opts)      -> walk data/prop_candidates.json on a real body, one batch per tick.
  Hold(npc, id, slot)  -> attach ONE and leave it, to look at it.
  Release(npc)         -> take it off again.
  Results()            -> the last scan.

THE ANSWER IS `GetItemInSlot`, NOT `AddItemToSlot`. The attach call returns a bool about the
TRANSACTION, and a record with nothing to draw can transact perfectly and leave an empty hand. So the
verdict comes from asking the slot afterwards whether an ItemObject is really there — the same call
the game's own AI uses to find out what a puppet is holding (aiActionHelper.swift:501).

WHY EVERY FIELD IS TRI-STATE. `TagsContains` on a record that does not exist, and `AppearanceName` on
a build where the accessor is missing, both come back nil — and writing that down as `false` would
turn "we could not ask" into "we asked and it said no", which is the one error that makes a probe
worse than no probe. Each answer travels with whether it is known.

NOTHING IS LEFT ON THE BODY. Every item given is taken back off in the same step, including when the
step throws — 170 consumables left in a companion's inventory is a bug report, not a probe.
]]

local PropProbe = {}

local json = require('lib/json')
local Eid  = require('identity/Eid')

local CANDIDATES_PATH = 'data/prop_candidates.json'
local RESULTS_PATH    = 'data/prop_probe.json'

-- Where a hand prop goes. Same slot the three working manifest rows use.
local DEFAULT_SLOT = 'AttachmentSlots.WeaponRight'

local _candidates            -- decoded candidate file, loaded once
local _results   = {}        -- last scan, one row per item
local _run       = nil       -- live scan state, nil when idle

--- The harvested candidate list (data/prop_candidates.json, built by tools/harvest_prop_candidates.py).
--- Returns families, err.
function PropProbe.Candidates()
    if _candidates then return _candidates.families or {}, nil end
    local f = io.open(CANDIDATES_PATH, 'r')
    if not f then return {}, 'no ' .. CANDIDATES_PATH .. ' (run tools/harvest_prop_candidates.py)' end
    local txt = f:read('*a'); f:close()
    local ok, doc = pcall(function() return json.decode(txt) end)
    if not ok or type(doc) ~= 'table' or type(doc.families) ~= 'table' then
        return {}, 'parse failed: ' .. tostring(doc)
    end
    _candidates = doc
    return doc.families, nil
end

function PropProbe.Reload() _candidates = nil; return PropProbe.Candidates() end

--- Flatten the families to a work list. `only` (optional) keeps families whose name contains it,
--- case-insensitively -- "food", "drink", one family, or nil for all 170.
--- ... except the `_control` family, which is ALWAYS included. It holds the four props we already
--- watch work in game, so every run carries its own proof that the probe itself is functioning. A
--- scan where the controls also come back empty measured nothing -- which is precisely the reading
--- error the first run invited (0/33 looked like a fact about drinks; it was the slot).
local function workList(only)
    local fams = PropProbe.Candidates()
    local out = {}
    for _, fam in ipairs(fams) do
        local name = tostring(fam.family or '?')
        if name:sub(1, 1) == '_'
           or not only or name:lower():find(tostring(only):lower(), 1, true) then
            for _, id in ipairs(fam.items or {}) do
                out[#out + 1] = { item = id, family = name, forRows = fam['for'] or {} }
            end
        end
    end
    return out
end

-- ---- one item -------------------------------------------------------------------------------

--- Read what the RECORD claims, before touching the body. A record that does not resolve is the end
--- of the story for that id and costs nothing to find out.
local function readRecord(itemId, r)
    local rec
    pcall(function() rec = TweakDBInterface.GetItemRecord(TweakDBID.new(itemId)) end)
    if not rec then
        r.record = 'missing'
        r.why = 'no TweakDB record for this id'
        return nil
    end
    r.record = 'ok'
    -- Each of these may be absent on a given build; absent stays absent rather than becoming a value.
    -- `tostring` on a CName gives CET's debug wrapper -- ToCName{ hash_lo = .., --[[ loot_bag ]] } --
    -- so pull the readable name out of the comment. Worth reading: most consumables come back
    -- `loot_bag`, the generic pickup appearance with no object of its own, while the ones carrying a
    -- real name (MediumQualityDrink5_Naranjita_Classic) have an actual mesh to draw.
    local app
    if pcall(function() app = tostring(rec:AppearanceName()) end) and app and app ~= '' then
        r.appearance = app:match('%-%-%[%[%s*(.-)%s*%-%-%]%]') or app
        r.genericAppearance = (r.appearance == 'loot_bag') or nil
    end
    -- The tag that hands the prop to the ANIMATION (item.swift:47 -> SynchronizeItemWithOwner).
    -- Untagged props still render, they just ride the hand bone -- so this is a quality signal, not
    -- a pass/fail one.
    local synced
    if pcall(function() synced = rec:TagsContains(CName.new('WorkspotSyncAnimated')) end)
       and type(synced) == 'boolean' then
        r.workspotSynced = synced
    end
    local slot
    if pcall(function()
            if rec:GetPlacementSlotsCount() > 0 then
                slot = tostring(TDBID.ToStringDEBUG(rec:GetPlacementSlotsItem(0):GetRecordID()))
            end
        end) and slot then
        r.placementSlot = slot
    end
    return rec
end

-- VANILLA'S OWN NUMBER, not a guess. securityTurret.swift:205 attaches and then DelayEvents the
-- read-back by 0.50s; sniperNest.swift:158 does exactly the same. One frame was never enough.
local SETTLE = 0.5

--- Will this slot take this item? SYNCHRONOUS and it mutates NOTHING -- the predicate vanilla checks
--- before every attach it makes (photoModePlayerEntity.swift:108, securityTurret.swift:203). This is
--- the question the probe is really asking, so it gets asked first, on its own, and nothing is put on
--- the body for a slot that answers no. Returns true/false, or nil for "could not ask".
local function canPlace(ts, npc, id, slotName)
    local can
    if pcall(function() can = ts:CanPlaceItemInSlot(npc, TweakDBID.new(slotName), id) end)
       and type(can) == 'boolean' then
        return can
    end
    return nil
end

--- Read the slot every way the game itself does, into r['<field>'..suffix].
---
--- `GetItemInSlot` alone cannot tell "empty" from "still spawning", which is why vanilla always pairs
--- it with IsSlotEmpty / IsSlotEmptySpawningItem (tweakAISubActions.swift:420). Recording all three
--- is what makes a false readable: "nothing to draw" and "not drawn YET" stop looking alike.
local function readSlot(ts, npc, id, slotName, r, suffix)
    local sid = TweakDBID.new(slotName)
    local held
    local asked = pcall(function() held = ts:GetItemInSlot(npc, sid) end)
    if asked then
        -- An empty hand IS an answer, and it is `false`. Never `x and true or false` here: Lua's
        -- ternary yields the fallback whenever the middle term is false, turning a real negative back
        -- into "could not ask".
        r['rendered' .. suffix] = IsDefined(held) == true
    end
    local has
    if pcall(function() has = ts:HasItemInSlot(npc, sid, id) end) and type(has) == 'boolean' then
        r['hasItem' .. suffix] = has
    end
    local spawning
    if pcall(function() spawning = ts:IsSlotEmptySpawningItem(npc, sid) end)
       and type(spawning) == 'boolean' then
        r['spawning' .. suffix] = spawning
    end
end

--- One item as an EXPLICIT STATE MACHINE, advanced a step at a time.
---
--- NOT A CO-ROUTINE. CET's Lua sandbox ships no `coroutine` library at all -- in game this is
--- "attempt to index global 'coroutine' (a nil value)", and it cost a whole run: every tick threw
--- before the job was built, so the scan counted 79 candidates and wrote 0 rows. Nothing catches it
--- upstream either, because luacheck and the headless harness are real Lua where `coroutine` exists.
--- Whatever the mechanism, the work has to be resumable across ticks by plain data.
---
--- PHASE A -- `CanPlaceItemInSlot`: synchronous, mutates nothing, and it is the actual question. If
--- no slot will take the item there is nothing to attach and nothing to wait for.
---
--- PHASE B -- only for a slot that said yes: attach, WAIT, read, detach. The wait is neither optional
--- nor one frame: the item object spawns asynchronously, so `AddItemToSlot` returns true while
--- `GetItemInSlot` still answers nil (the engine has `IsSlotEmptySpawningItem` for exactly that
--- window), and vanilla's own read-back waits 0.50s -- securityTurret.swift:205.
---
--- TWO SLOTS ARE TRIED: the caller's (what a manifest row would use) then the item's own when it
--- differs. Neither is authoritative -- 76 of 79 food items were refused by WeaponRight and taken by
--- their own slot, while the cigarette DECLARES WeaponLeft and WeaponRight takes it anyway.
--- `placementSlot` is a hint; the body is the answer.
function PropProbe.NewJob(npc, itemId, slot)
    return { npc = npc, item = itemId, slot = slot or DEFAULT_SLOT, phase = 'start', ti = 0,
             r = { item = itemId, slot = slot or DEFAULT_SLOT } }
end

--- Advance `job` by one step. Returns done, result, waitSeconds.
--- `waitSeconds` is how long the caller must leave the body alone before stepping again; 0 means
--- step whenever it likes.
function PropProbe.Step(job)
    local r = job.r
    if job.phase == 'start' then
        if not IsDefined(job.npc) then
            r.record = 'unknown'; r.why = 'no NPC'; return true, r, 0
        end
        if not readRecord(job.item, r) then return true, r, 0 end

        local ts = Game.GetTransactionSystem()
        local id = ItemID.FromTDBID(TweakDBID.new(job.item))
        job.ts, job.id = ts, id
        local gave
        pcall(function() gave = ts:GiveItem(job.npc, id, 1) end)
        if type(gave) == 'boolean' then r.gave = gave end
        -- Vanilla calls this before CanPlaceItemInSlot on a device with no slots yet
        -- (securityTurret.swift:202). A puppet already owns its weapon slots, so this is belt and
        -- braces -- guarded, because the `out` array argument may not marshal from CET at all.
        pcall(function() ts:InitializeSlots(job.npc, { TweakDBID.new(job.slot) }) end)

        job.tries = { { job.slot, '' } }
        if r.placementSlot and r.placementSlot ~= '' and r.placementSlot ~= job.slot then
            job.tries[#job.tries + 1] = { r.placementSlot, 'Own' }
        end

        -- PHASE A: ask, do not touch.
        for _, t in ipairs(job.tries) do
            r['canPlace' .. t[2]] = canPlace(ts, job.npc, id, t[1])
        end
        job.phase = 'attach'
        return false, nil, 0
    end

    if job.phase == 'attach' then
        -- Skip every slot phase A refused: attaching is the mutating, half-second half, so an item
        -- nothing will take costs one predicate call instead of a second of a live body's time.
        repeat
            job.ti = job.ti + 1
            local t = job.tries[job.ti]
            if not t then job.phase = 'cleanup'; return false, nil, 0 end
            if r['canPlace' .. t[2]] == true then
                local slotted
                -- `ok`, not just the value: AddItemToSlot returns nil both when it refuses and when
                -- the call throws -- one fact about the item, one about the probe.
                local ok = pcall(function()
                    slotted = job.ts:AddItemToSlot(job.npc, TweakDBID.new(t[1]), job.id)
                end)
                if ok and type(slotted) == 'boolean' then r['slotted' .. t[2]] = slotted end
                job.phase = 'read'
                return false, nil, SETTLE          -- let the item object actually spawn
            end
        until false
    end

    if job.phase == 'read' then
        local t = job.tries[job.ti]
        readSlot(job.ts, job.npc, job.id, t[1], r, t[2])
        if r['rendered' .. t[2]] == true and not r.renderedIn then r.renderedIn = t[1] end
        pcall(function() job.ts:RemoveItemFromAnySlot(job.npc, job.id) end)
        job.phase = 'attach'
        return false, nil, 0
    end

    -- cleanup: ALWAYS, including when nothing was ever slotted. The GiveItem lands regardless, and an
    -- inventory quietly filling with 170 consumables is the failure nobody notices.
    if job.ts then
        pcall(function() job.ts:RemoveItemFromAnySlot(job.npc, job.id) end)
        pcall(function() job.ts:RemoveItem(job.npc, job.id, 1) end)
    end
    return true, r, 0
end

--- Drive a job to completion with no waiting. Correct only where the slot read is synchronous -- the
--- headless test's fake TransactionSystem. In game the wait is real, so Scan is the only right path.
function PropProbe.TestOne(npc, itemId, slot)
    local job = PropProbe.NewJob(npc, itemId, slot)
    for _ = 1, 64 do                     -- bounded: a state machine that will not finish is a bug
        local done, res = PropProbe.Step(job)
        if done then return res end
    end
    return { item = itemId, record = 'unknown', why = 'step limit reached' }
end

-- ---- the batched scan ------------------------------------------------------------------------

--- `renderedIn` is the hit test, not `rendered`: it is set by whichever slot worked, and for most
--- consumables that is the item's OWN slot rather than the one the caller asked for.
local function summarise(rows)
    local s = { n = 0, rendered = 0, missing = 0, synced = 0, controls = 0, controlsOk = 0 }
    for _, r in ipairs(rows) do
        s.n = s.n + 1
        if r.renderedIn then s.rendered = s.rendered + 1 end
        if r.record == 'missing' then s.missing = s.missing + 1 end
        if r.workspotSynced == true then s.synced = s.synced + 1 end
        if r.family == '_control' then
            s.controls = s.controls + 1
            if r.renderedIn then s.controlsOk = s.controlsOk + 1 end
        end
    end
    return s
end

local function writeResults(rows, meta)
    pcall(function()
        local f = io.open(RESULTS_PATH, 'w')
        if not f then return end
        f:write(json.encode({ _comment = 'PropProbe scan. rendered=true means an ItemObject was '
                                         .. 'really in the slot; absent field = could not ask.',
                              meta = meta, rows = rows }))
        f:close()
    end)
end

--- Walk the candidate list on `npc`. opts = { only = 'food', slot = ..., batch = 8, report = fn }.
--- Returns started, msg. Progress and the summary go to `report`; the rows go to data/prop_probe.json.
function PropProbe.Scan(npc, opts)
    opts = opts or {}
    local report = opts.report or function() end
    if _run then return false, 'a scan is already running (Stop first)' end
    if not IsDefined(npc) then return false, 'aim at an NPC first' end

    local list = workList(opts.only)
    if #list == 0 then
        local _, err = PropProbe.Candidates()
        return false, err or ('nothing matches "' .. tostring(opts.only) .. '"')
    end

    _results = {}
    local Cron = require('lib/Cron')
    -- ONE RESUME PER TICK, no batching, and the runner's yielded settle is WAITED OUT rather than
    -- treated as one frame. Batching would resume the same runner repeatedly inside a tick and put
    -- the read-too-early bug straight back; runners cannot overlap either, since they share one body
    -- and one slot.
    --
    -- Cost is now paid only where it buys something: an item no slot will take costs one synchronous
    -- predicate, and only a placeable one costs the 0.5s attach-and-look.
    local tick = tonumber(opts.tick) or 0.05
    local waitLeft = 0
    local i = 0
    _run = { total = #list, only = opts.only, slot = opts.slot or DEFAULT_SLOT, job = nil, cand = nil }
    report(('prop probe: %d candidate(s)%s -> %s'):format(
        #list, opts.only and (' matching "' .. tostring(opts.only) .. '"') or '', RESULTS_PATH))
    report(('  phase A asks CanPlaceItemInSlot (instant); only what it accepts is attached and '
            .. 'watched for %.1fs'):format(SETTLE))

    local function finish()
        local s = summarise(_results)
        writeResults(_results, { total = s.n, rendered = s.rendered, missing = s.missing,
                                 workspotSynced = s.synced, slot = _run.slot, only = _run.only,
                                 controls = s.controls, controlsOk = s.controlsOk })
        report(('prop probe DONE: %d tested, %d rendered, %d had no record, %d workspot-synced')
               :format(s.n, s.rendered, s.missing, s.synced))
        -- THE CONTROL LINE COMES LAST, because it is what says whether to believe the one above it.
        -- Controls failing means the run measured nothing about the candidates.
        if s.controls > 0 and s.controlsOk < s.controls then
            report(('  ** CONTROLS FAILED %d/%d -- do not trust this run; the props we know work did '
                    .. 'not render either'):format(s.controlsOk, s.controls))
        elseif s.controls > 0 then
            report(('  controls ok (%d/%d) -- the probe is working, so the misses are real')
                   :format(s.controlsOk, s.controls))
        end
        report('  rows -> ' .. RESULTS_PATH)
        PropProbe.Stop()
    end

    local function collect(r)
        r.family = _run.cand.family
        _results[#_results + 1] = r
        -- Only the hits are worth a line while it runs; the rest is in the file. The SLOT is on the
        -- line because it is the actionable half -- a manifest row has to name it, and it is usually
        -- not the one that was asked for.
        if r.renderedIn then
            report(('  RENDERED  %-34s %-26s in %s%s'):format(
                r.item, tostring(r.family), r.renderedIn,
                r.workspotSynced == true and '   [workspot-synced]' or ''))
        end
        _run.job, _run.cand = nil, nil
    end

    -- A REF for the run (identity/Bodies). A ~120-item scan is minutes of ticks, and nothing cancels
    -- a Cron job at a session boundary -- so a scan left running across a load kept stepping against
    -- the body it started on, which by then belonged to a world that had been freed. IsDefined below
    -- could not see it: a deleted entity's slot gets reused.
    local ref = require('identity/Bodies').Ref(npc)

    _run.timer = Cron.Every(tick, function()
        -- The body can leave mid-scan (dismissed, streamed out, killed) -- and nil now also covers
        -- "that body was in the previous session", answered before the engine is touched. Stop rather
        -- than recording 120 false negatives that only mean nobody was there to hold anything.
        local body = require('identity/Bodies').Get(ref)
        if not body then
            report(('prop probe STOPPED at %d/%d: the NPC went away'):format(i, #list))
            PropProbe.Stop()
            return
        end
        -- THE SETTLE IS A DURATION, NOT A FRAME. Counting it down here is the whole fix: resuming on
        -- the next tick (0.05s) reads 10x too early against vanilla's own 0.5s read-back delay.
        if waitLeft > 0 then waitLeft = waitLeft - tick; return end

        if not _run.job then                      -- start the next item
            i = i + 1
            if i > #list then return finish() end
            _run.cand = list[i]
            -- `body`, the handle this tick just resolved -- not the one captured when the scan began.
            -- A job carries it through every phase of a step, so it must be this session's.
            _run.job = PropProbe.NewJob(body, _run.cand.item, _run.slot)
        end
        -- pcall around the step, so ONE bad item cannot take the whole scan down silently. The
        -- coroutine version threw here on every tick and the run reported 79 candidates / 0 tested.
        local okS, done, res, wait = pcall(PropProbe.Step, _run.job)
        if not okS then
            collect({ item = _run.cand.item, record = 'unknown', why = tostring(done) })
        elseif done then
            collect(res or { item = _run.cand.item, record = 'unknown', why = 'no result' })
        elseif type(wait) == 'number' and wait > 0 then
            waitLeft = wait                       -- it attached something; let it spawn
        end
    end)
    return true, ('scanning %d candidate(s)'):format(#list)
end

--- Take back whatever a job had put on the body. Safe to call on a job in any phase, including one
--- that never reached `start` -- everything it touches is nil until GiveItem has run.
function PropProbe.Abandon(job)
    if type(job) ~= 'table' or not job.ts or not job.id then return end
    pcall(function() job.ts:RemoveItemFromAnySlot(job.npc, job.id) end)
    pcall(function() job.ts:RemoveItem(job.npc, job.id, 1) end)
end

--- Halt the scan. CLEANS UP THE IN-FLIGHT JOB, which is the whole reason this is not one line: a job
--- interrupted between attaching and reading is holding an item, and only its `cleanup` phase takes
--- it back. Stopping without this left a bottle in somebody's hand -- pressing Stop, or the body
--- walking away mid-scan, was enough.
function PropProbe.Stop()
    if _run then
        if _run.timer then
            local Cron = require('lib/Cron')
            pcall(function() Cron.Halt(_run.timer) end)
        end
        PropProbe.Abandon(_run.job)
    end
    _run = nil
end

function PropProbe.IsRunning() return _run ~= nil end
function PropProbe.Results() return _results end

--- Every id the last scan saw appear in a hand, best first (workspot-synced ones lead: those are the
--- ones the ANIMATION drives rather than the hand bone).
function PropProbe.Rendered()
    local out = {}
    for _, r in ipairs(_results) do
        if r.renderedIn then out[#out + 1] = r end
    end
    table.sort(out, function(a, b)
        if (a.workspotSynced == true) ~= (b.workspotSynced == true) then
            return a.workspotSynced == true
        end
        return tostring(a.item) < tostring(b.item)
    end)
    return out
end

-- ---- eyeball one -----------------------------------------------------------------------------

local _held = {}   -- eid -> itemId, so Release takes off what Hold put on

local keyOf = Eid.Of

-- Entity ids repeat across saves, so a surviving entry Releases the old NPC's item off a new body.
function PropProbe.ForgetHeld()
    local n = 0
    for _ in pairs(_held) do n = n + 1 end
    _held = {}
    return n
end
require('Lifecycle').OnDeactivate(function() PropProbe.ForgetHeld() end)

--- Attach one prop and LEAVE it, because "does it render" is finally a question about looking at it.
--- Returns ok, msg.
function PropProbe.Hold(npc, itemId, slot)
    if not IsDefined(npc) then return false, 'aim at an NPC first' end
    -- Before the give: a prop filed under a key we cannot reproduce can never be taken off.
    local key = keyOf(npc)
    if not key then return false, 'cannot read this body\'s entity id -- nothing attached' end
    slot = slot or DEFAULT_SLOT
    PropProbe.Release(npc)          -- one at a time; two props in one hand tells you nothing
    local r = { item = itemId, slot = slot }
    if not readRecord(itemId, r) then return false, tostring(r.why) end
    local ts = Game.GetTransactionSystem()
    local id = ItemID.FromTDBID(TweakDBID.new(itemId))
    pcall(function() ts:GiveItem(npc, id, 1) end)
    -- Ask before touching, same as Phase A and same as vanilla. If the item declares another slot,
    -- fall to that rather than reporting a failure the record already predicted.
    local use = slot
    if canPlace(ts, npc, id, slot) == false
       and r.placementSlot and r.placementSlot ~= '' and canPlace(ts, npc, id, r.placementSlot) then
        use = r.placementSlot
    end
    local slotted
    pcall(function() slotted = ts:AddItemToSlot(npc, TweakDBID.new(use), id) end)
    _held[key] = itemId
    -- NO read-back here. It would be within the spawn window and answer nil whatever the truth is --
    -- Hold exists so a person can look at the body, and their eyes are the instrument.
    return slotted == true, ('%s -> %s: slotted=%s%s  (look at them)'):format(
        itemId, use, tostring(slotted),
        r.appearance and ('  appearance=' .. r.appearance) or '')
end

function PropProbe.Release(npc)
    if not IsDefined(npc) then return end
    local k = keyOf(npc)
    if not k then return end
    local itemId = _held[k]
    if not itemId then return end
    local ts = Game.GetTransactionSystem()
    local id = ItemID.FromTDBID(TweakDBID.new(itemId))
    pcall(function() ts:RemoveItemFromAnySlot(npc, id) end)
    pcall(function() ts:RemoveItem(npc, id, 1) end)
    _held[k] = nil
end

return PropProbe
