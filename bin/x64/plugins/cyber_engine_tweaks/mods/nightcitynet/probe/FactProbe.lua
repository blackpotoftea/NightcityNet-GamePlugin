--[[
probe/FactProbe.lua — diagnostic for SYSTEM B (quest-fact reminder timers).

STATUS 2026-08-03: THE QUESTION BELOW IS CLOSED, AND THE FACT ROUTE LOST. Reminder suppression went
to capture-filtering at DialogProbe ingestion instead, because the mq055 nag turned out to be a TIMER
with no per-nag fact to hold — there was nothing for this to find. So everything below is the record
of how that was established, not a lead to pick up.

KEPT ANYWAY, deliberately, and no longer called TEMPORARY. Two of these are general instruments that
have nothing to do with mq055 and answer questions that will be asked again by anything wanting to
read quest state:
  * Bench()       — is polling N real fact names affordable in the live game at all?
  * HookSetFact() — does CDPR route through the scripted SetFact, or set facts in native code?
The rest (HarvestScene, Snapshot, the watch list) is the mq055-specific scaffolding around them.

Wiring lives in debug/FactProbes.lua, not init.lua — see docs/design/lua-refactor-plan.md L2.

Context (memory: scene-reminder-suppression; docs/research/reminder-bark-suppression.md §6-7):
The mq055 Panam-hangout nag ("Well, do you have any thoughts?") is NOT a choice-node
`reminderParams` reminder (that's System A, covered by RemProbe). CDPR hand-authored it as a
QUEST FACT on a 20/30/40 s timer that fires lines through scene SECTION ("pause") nodes. There
is NO API to enumerate set facts (you can only GetFact(name)), so to find the gating fact we
WATCH a known list of `mq055_*` fact names and log which one FLIPS when the nag fires.

How to use (T3 loop — iterate in-game, read the console):
  1. Load the mq055 hangout save; open the debug menu; press "FactWatch" to harvest the scene's
     fact names + take a baseline. (Harvest is best-effort — see HarvestScene; if it finds
     nothing, hand-edit data/factwatch.json with candidate names and reload.)
  2. Let the wheel idle until the nag fires. DialogProbe (deleted 2026-09-28; the line is now a
     `[dlgn] show` in the brain log, on another clock) printed the line WITH an os.clock()
     timestamp ([NCN][dlg] t=12.34 ...); this probe prints fact transitions with the SAME clock
     ([NCN][factwatch] t=12.31 "mq055_xxx": 0 -> 1). The fact that flips ~immediately BEFORE the
     nag line = the gating/trigger fact.
  3. Next step (not this probe): hold/reset that fact during an NCN turn -> confirm the nag stops
     and the hangout isn't broken. If a fact reliably correlates => clean no-IDA per-conversation
     System-B suppression.

SAFETY: mirrors RemProbe's rules. Field reads are pcall-wrapped; we DISARM around
session transitions (Lifecycle) so polling never runs during a load. We only READ quest facts
and READ depot-resource node fields (stable, like RemProbe) — no writes, no entity-handle deref.
]]

local json = require('lib/json')

local FactProbe = {}

-- The mq055 hangout scene (same resource RemProbe walks). Harvest pulls fact names from here.
local DEFAULT_SCENE = 'base\\quest\\minor_quests\\mq055\\scenes\\mq055_01_megabuilding.scene'

local _armed     = false   -- gate: Lifecycle arms after a session settles, disarms on transition
local _watch     = {}      -- ordered list of fact names we poll
local _watchSet  = {}      -- name -> true (dedupe)
local _base      = {}      -- name -> last-seen Int value
local _haveBase  = false   -- false until the first poll establishes a baseline (no spurious diffs)
local _clock     = 0       -- 0.25 s throttle accumulator
local _getLastLine          -- injected: function() -> "Speaker: text" of the newest captured line

local function log(msg) print('[NCN][factwatch] ' .. tostring(msg)) end

-- Monotonic clock for the transition prints.
local function stamp() return string.format('%.2f', os.clock()) end

-- Read one quest fact -> Int (0 if unset/unreadable). Try a plain-string arg first (CET
-- auto-converts to CName), then an explicit CName.new fallback.
local function getFact(name)
    local v
    local ok = pcall(function() v = Game.GetQuestsSystem():GetFact(name) end)
    if not ok or v == nil then
        pcall(function() v = Game.GetQuestsSystem():GetFact(CName.new(name)) end)
    end
    return tonumber(v) or 0
end

function FactProbe.Init(deps)
    deps = deps or {}
    _getLastLine = deps.getLastLine
end

function FactProbe.Arm()    _armed = true  end
function FactProbe.Disarm() _armed = false end

-- Add a fact name to the watch list (deduped). Resets the baseline so it's picked up cleanly.
function FactProbe.AddWatch(name)
    if type(name) ~= 'string' or name == '' or _watchSet[name] then return false end
    _watchSet[name] = true
    _watch[#_watch + 1] = name
    _haveBase = false
    return true
end

-- Load candidate fact names from data/factwatch.json. Accepts either a bare JSON array
-- ["a","b"] or { "facts": ["a","b"] } (a header/comment can live under any other key).
function FactProbe.LoadList()
    local added, f = 0, io.open('data/factwatch.json', 'r')
    if not f then log('data/factwatch.json not found — using harvest / manual AddWatch only'); return 0 end
    local raw = f:read('*a'); f:close()
    local ok, t = pcall(json.decode, raw)
    if not ok or type(t) ~= 'table' then log('factwatch.json parse failed'); return 0 end
    local list = t.facts or t
    if type(list) == 'table' then
        for _, name in ipairs(list) do
            if FactProbe.AddWatch(name) then added = added + 1 end
        end
    end
    log('loaded ' .. added .. ' fact name(s) from data/factwatch.json (watch list now ' .. #_watch .. ')')
    return added
end

-- Coerce a fact-name field to a usable string and add it. questSetVar_NodeType.factName is a
-- plain String (RTTI-confirmed); fact CONDITIONS use a CName (userdata with .value). Handle
-- both — the original CName-only version turned a String into "nil" (string has no .value) and
-- then rejected it, which is why the first harvests found 0 names.
local function tryAddName(v)
    if v == nil then return end
    local s
    local tv = type(v)
    if tv == 'string' then
        s = v
    elseif tv == 'userdata' or tv == 'table' then
        pcall(function() if v.value ~= nil then s = tostring(v.value) end end)  -- CName -> .value
        if s == nil or s == '' or s == 'nil' then s = nil; pcall(function() s = tostring(v) end) end
    else
        return  -- number/bool: not a fact name
    end
    if s and s ~= '' and s ~= 'None' and s ~= 'nil' then FactProbe.AddWatch(s) end
end

-- Recursive fact-name miner (shared by scene + questphase harvest). The fact name is nested
-- INSIDE the quest-node def: scnQuestNode.questNode (questFactsDBManagerNodeDefinition) .type
-- (questSetVar_NodeType) .factName [String, RTTI-confirmed]. So we recurse a bounded depth
-- through likely "child object" fields and "array of ops" fields, trying the scalar fact-name
-- fields at every level. Absent fields read as nil in CET (safe); all reads pcall-wrapped on
-- stable depot-resource objects. Mining EVERY node (not just scnQuestNode) also catches fact
-- CONDITIONS on scene section/interrupt nodes — the "pause" nodes §6 says fire the nag lines.
local SCALAR_FIELDS  = { 'factName', 'fact', 'variableName' }
local ARRAY_FIELDS   = { 'setOperations', 'factOperations', 'setExpressions', 'operations',
                         'expressions', 'facts', 'conditions', 'definitions', 'events' }
local DESCEND_FIELDS = { 'type', 'condition', 'params', 'setExpression', 'expression',
                         'definition', 'event', 'var', 'variable', 'data',
                         'questNode', 'questNodeDefinition', 'interruptCondition', 'cancelCondition' }
local function mineObject(obj, depth)
    if obj == nil or depth > 4 then return end
    for _, fn in ipairs(SCALAR_FIELDS) do
        pcall(function() tryAddName(obj[fn]) end)
    end
    for _, af in ipairs(ARRAY_FIELDS) do
        local arr; pcall(function() arr = obj[af] end)
        if arr ~= nil then
            local n = 0; pcall(function() n = #arr end)
            for i = 1, n do
                local e; pcall(function() e = arr[i] end)
                if e ~= nil then mineObject(e, depth + 1) end
            end
        end
    end
    for _, df in ipairs(DESCEND_FIELDS) do
        local child; pcall(function() child = obj[df] end)
        if child ~= nil then mineObject(child, depth + 1) end
    end
end

-- Walk a questphase quest-graph (questGraphDefinition.nodes), mining each node and recursing
-- into nested phase graphs. Separate, higher depth budget than mineObject's in-node descent.
local function walkPhaseGraph(graph, depth)
    if graph == nil or depth > 8 then return 0 end
    local nodes; pcall(function() nodes = graph.nodes end)
    if nodes == nil then return 0 end
    local n = 0; pcall(function() n = #nodes end)
    for i = 1, n do
        local node; pcall(function() node = nodes[i] end)
        if node ~= nil then
            mineObject(node, 0)
            local pg; pcall(function() pg = node.phaseGraph end)   -- nested questPhaseNodeDefinition
            if pg ~= nil then walkPhaseGraph(pg, depth + 1) end
            local g2; pcall(function() g2 = node.graph end)
            if g2 ~= nil then walkPhaseGraph(g2, depth + 1) end
        end
    end
    return n
end

-- Harvest fact names from a quest's .questphase graph (where hangout idle-timer / gating facts
-- often live, separate from the .scene). Best-effort: derives candidate paths from the scene
-- path; logs which one loaded. Read-only, additive to the watch list.
function FactProbe.HarvestQuestPhase(phasePath)
    local before = #_watch
    local candidates
    if phasePath then
        candidates = { phasePath }
    else
        local base = DEFAULT_SCENE:gsub('%.scene$', '')
        candidates = {
            base .. '.questphase',                                  -- same dir + name
            base:gsub('\\scenes\\', '\\') .. '.questphase',         -- one dir up from scenes\
            'base\\quest\\minor_quests\\mq055\\mq055.questphase',
            'base\\quest\\minor_quests\\mq055\\quest\\mq055.questphase',
        }
    end
    log('--- harvest questphase ---')
    local ok, err = pcall(function()
        local depot = GetResourceDepot and GetResourceDepot() or Game.GetResourceDepot()
        for _, path in ipairs(candidates) do
            local token = depot:LoadResource(ResRef.FromName(path))
            local loaded = false
            if token ~= nil then pcall(function() loaded = token:IsLoaded() end) end
            if loaded then
                local res = token:GetResource()
                local graph; pcall(function() graph = res.graph end)
                local n = walkPhaseGraph(graph, 0)
                log('loaded ' .. path .. '  (' .. tostring(n) .. ' top-level nodes)')
            else
                log('not in memory: ' .. path)
            end
        end
    end)
    if not ok then log('questphase harvest ERROR: ' .. tostring(err)) end
    log('harvested ' .. (#_watch - before) .. ' new fact name(s) from questphase; watch list = ' .. #_watch)
    _haveBase = false
    log('--- harvest questphase end ---')
    return #_watch - before
end

-- Harvest fact names referenced by the loaded .scene resource. We can't enumerate engine facts,
-- so we mine the scene graph (the data the offline research read to count the mq055_* facts).
-- Now mines EVERY node (catches section/interrupt condition facts), and tallies the scnQuestNode
-- sub-definition classes one-per-line. Purely additive to the watch list. Read-only.
function FactProbe.HarvestScene(scenePath)
    scenePath = scenePath or DEFAULT_SCENE
    log('--- harvest ' .. scenePath .. ' ---')
    local before = #_watch
    local clsTally = {}
    local ok, err = pcall(function()
        local depot = GetResourceDepot and GetResourceDepot() or Game.GetResourceDepot()
        local token = depot:LoadResource(ResRef.FromName(scenePath))
        if token == nil then log('no token'); return end
        local loaded = false
        pcall(function() loaded = token:IsLoaded() end)
        if not loaded then log('resource not in memory (load the mq055 hangout first) — aborting'); return end
        local res = token:GetResource()
        local graph = res and res.sceneGraph and res.sceneGraph.graph
        if graph == nil then log('no sceneGraph'); return end
        local n = #graph
        log('graph nodes: ' .. tostring(n))
        for i = 1, n do
            local node = graph[i]
            -- mine EVERY node (section/interrupt-condition facts live off non-quest nodes too).
            mineObject(node, 0)
            -- additionally tally the scnQuestNode sub-definition class for diagnostics.
            local okC, cls = pcall(function() return node:GetClassName().value end)
            if okC and cls == 'scnQuestNode' then
                local qn; pcall(function() qn = node.questNode end)
                if qn ~= nil then
                    local okQ, qcls = pcall(function() return qn:GetClassName().value end)
                    if okQ and qcls then clsTally[qcls] = (clsTally[qcls] or 0) + 1 end
                end
            end
        end
    end)
    if not ok then log('harvest ERROR: ' .. tostring(err)) end
    -- report the quest-node-def class tally ONE PER LINE (the game console truncates long lines)
    -- so we can extend the field probes if names were missed.
    log('quest-node-def classes seen:')
    for cls, c in pairs(clsTally) do log('    ' .. cls .. ' = ' .. c) end
    log('harvested ' .. (#_watch - before) .. ' new fact name(s); watch list = ' .. #_watch .. ' total')
    _haveBase = false
    log('--- harvest end ---')
    return #_watch - before
end

-- Print the current value of every watched fact and (re)establish the baseline.
function FactProbe.Snapshot()
    log('--- snapshot (' .. #_watch .. ' facts) @t=' .. stamp() .. ' ---')
    if #_watch == 0 then log('watch list EMPTY — press FactWatch to harvest, or edit data/factwatch.json') end
    for _, name in ipairs(_watch) do
        local v = getFact(name)
        _base[name] = v
        if v ~= 0 then log(string.format('  %-40s = %d', name, v)) end
    end
    _haveBase = true
    log('--- snapshot end (non-zero facts shown; baseline set) ---')
end

-- Clear the baseline so the next poll re-reads without reporting spurious transitions.
function FactProbe.Reset()
    _base = {}; _haveBase = false
    log('baseline cleared')
end

-- Per-frame poll (call from the gated 4 Hz block). Establishes a baseline on first run, then
-- logs every value change with a timestamp + the newest captured dialog line for correlation.
function FactProbe.Poll(delta)
    if not _armed or #_watch == 0 then return end
    _clock = _clock + (delta or 0)
    if _clock < 0.25 then return end
    _clock = 0
    if not _haveBase then
        for _, name in ipairs(_watch) do _base[name] = getFact(name) end
        _haveBase = true
        log('baseline established for ' .. #_watch .. ' facts @t=' .. stamp())
        return
    end
    for _, name in ipairs(_watch) do
        local v = getFact(name)
        local prev = _base[name]
        if v ~= prev then
            _base[name] = v
            local line = ''
            if _getLastLine then
                local ok, l = pcall(_getLastLine)
                if ok and l and l ~= '' then line = '   | last line: ' .. l end
            end
            log(string.format('t=%s  "%s": %s -> %s%s', stamp(), name, tostring(prev), tostring(v), line))
        end
    end
end

function FactProbe.Count() return #_watch end

-- =============================================================================================
-- FACT HOOK — the experiment that decides the whole design.
--
-- THE PROBLEM IT IS TRYING TO KILL
--   There is no API to ENUMERATE set facts; you can only GetFact(name) a name you already have.
--   Everything else we have built around that is a workaround: a watch list (hand-fed), a scene
--   harvest (needs the scene PATH, which is hardcoded to mq055), or an offline quest->facts index
--   (needs to know which quest is live). Each one answers "which facts, when, for which quest" by
--   knowing something in advance.
--
--   If we can OBSERVE the game SETTING a fact, all of that evaporates. We would get
--
--       [NCN][facthook] SetFact("mq055_cuddle_loop_finished") = 1
--
--   the instant it happens -- with no index, no quest detection, no scene path, and it would work
--   for quests we have never looked at and for MODS we cannot anticipate. That is the emergent
--   property; nothing else on the table has it.
--
-- THE RISK, STATED PLAINLY
--   CDPR's quest graphs may set facts in native C++ that never passes through the scripted RTTI
--   method. If so this hook fires for script-initiated sets ONLY and stays silent through the
--   entire date -- which is a definitive NO, and worth one run to find out.
--
-- SAFETY
--   SetFact's arguments are a CName and an Int -- primitives. There is no entity handle to
--   dereference, so this does not touch the class of Observe crash this file's header warns about
--   (reading RTTI fields off a null/invalid handle). Everything is pcall'd anyway, and it
--   registers ONCE.
-- =============================================================================================
local _hooked = false

function FactProbe.HookSetFact()
    if _hooked then log('fact hook already registered'); return end

    -- We do not know the RTTI class/method name, so try the plausible spellings and let the ones
    -- that do not exist fail harmlessly. Whichever fires is the answer.
    local targets = {
        { 'QuestsSystem',     'SetFact' },
        { 'questQuestsSystem','SetFact' },
        { 'gameQuestsSystem', 'SetFact' },
        { 'QuestsSystem',     'SetFactStr' },
    }

    local registered = 0
    for _, t in ipairs(targets) do
        local cls, method = t[1], t[2]
        local ok = pcall(function()
            Observe(cls, method, function(_, name, value)
                -- CName -> string, defensively: this runs on the game thread inside the engine's
                -- own call, so a throw here is not ours to recover from.
                local n, v
                pcall(function() n = tostring(name) end)
                pcall(function() v = tonumber(value) end)
                if n and n ~= '' and n ~= 'None' then
                    log(string.format('t=%s  SetFact("%s") = %s   [via %s:%s]',
                                      stamp(), n, tostring(v), cls, method))
                end
            end)
        end)
        if ok then registered = registered + 1; log('hooked ' .. cls .. ':' .. method)
        else           log('no such method: ' .. cls .. ':' .. method) end
    end

    _hooked = true
    log('fact hook armed (' .. registered .. ' observer(s)). Now PLAY THE SCENE.')
    log('If nothing prints while facts demonstrably change, the game sets them in native code')
    log('and this route is DEAD -- fall back to the offline quest->facts index.')
end

-- =============================================================================================
-- FACT BENCH — is polling actually affordable?
--
-- The offline quest->facts index route hinges on ONE cost question: we would poll a live quest's
-- facts once per turn (mq055 is the worst realistic case at 425, plus ~72 <quest>_active markers
-- to find WHICH quest is live). If GetFact is a cheap hash lookup, that is free and the route is
-- open. If it is expensive, the route is dead no matter how elegant the index is.
--
-- So: measure it, on the real names, in the real game. data/factbench.json holds 500 REAL fact
-- names -- not synthetic ones, because a synthetic name might miss the hash table entirely and
-- measure the fast path only.
--
-- Also answers the second half of the question: there is NO API to iterate all facts, so this is
-- the only shape polling can take. If 500 lookups cost ~nothing, "iterate everything we know about"
-- becomes viable and the whole which-fact-when problem gets much smaller.
-- =============================================================================================
function FactProbe.Bench()
    local names = {}
    local f = io.open('data/factbench.json', 'r')
    if f then
        local raw = f:read('*a'); f:close()
        local ok, doc = pcall(json.decode, raw)
        if ok and type(doc) == 'table' and type(doc.facts) == 'table' then names = doc.facts end
    end
    if #names == 0 then
        log('bench: data/factbench.json missing or empty — nothing to measure')
        return
    end

    local qs = Game.GetQuestsSystem()
    if not qs then log('bench: no QuestsSystem'); return end

    -- Warm-up: the FIRST call can pay for lazy init and would otherwise land in the measurement.
    pcall(function() qs:GetFact(names[1]) end)

    local set, t0 = 0, os.clock()
    for i = 1, #names do
        local v
        pcall(function() v = qs:GetFact(names[i]) end)
        if (tonumber(v) or 0) ~= 0 then set = set + 1 end
    end
    local ms = (os.clock() - t0) * 1000.0

    log(string.format('bench: %d GetFact calls in %.3f ms  (%.1f us each)',
                      #names, ms, (ms * 1000.0) / #names))
    log(string.format('bench: %d of %d were SET  -- that is the filter that makes the prompt small',
                      set, #names))
    if ms < 5.0 then
        log('bench: VERDICT free. Polling a live quest once per turn costs nothing.')
    elseif ms < 25.0 then
        log('bench: VERDICT affordable once per TURN (never per frame).')
    else
        log('bench: VERDICT expensive — the polling route is in trouble, prefer the SetFact hook.')
    end
end

return FactProbe
