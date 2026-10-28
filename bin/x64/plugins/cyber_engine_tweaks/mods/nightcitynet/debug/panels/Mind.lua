--[[
panels/Mind.lua -- what does this NPC know, and why does the retriever rank it that way.

The memory workbench lives here rather than in its own module because it is not separable: it reads
_mind.npcId to know whose memories to write, and calls inspectNpcMind() to refresh the panel after a
write. Two modules would mean a require cycle for one shared fact.
]]

local Mind = {}

local Ui = require('debug/Ui')
local S = Ui.S
local section = Ui.section
local help = Ui.help
local wrapped = Ui.wrapped
local Bridge = require('debug/Bridge')
local _pending = Bridge.pending

local Eid = require('identity/Eid')
local _NCN, _Bodies, _json

-- NPC MIND panel state: persona + story facts + memory for the aimed NPC. Gathered on the GAME
-- thread (Inspect button -> _pending); Draw only renders this cache. Reading TweakDB / RTTI / the
-- DLL from onDraw is the render-thread rule this file opens with.
--
-- MUST be declared BEFORE inspectNpcMind. A Lua local's scope begins AFTER its declaration, so when
-- this lived below the function, the `_mind = m` inside it compiled as a write to a GLOBAL while
-- Draw read the LOCAL -- two different variables with one name. The gather worked, the log line
-- printed real data, and the panel rendered nothing at all, forever. Nothing errors; it just goes
-- quiet. Keep this above.
local _mind = { npcId = '', err = '' }

-- Optional NAME box: inspect a character the pipeline knows about (Judy, Saul, ...) WITHOUT aiming
-- at a live body. '' => inspect whoever you are aiming at, the original behaviour. This is the only
-- way to check a character you cannot easily walk up to (or who is not spawned at all).
local _mindName = ''

-- Gather everything the LLM is given about this NPC. Runs on the GAME thread.
--
-- Keyed on NCN.NpcIdOf -- the SAME id the turn pipeline, the memory store, the profile
-- loader and the voice all use. Deriving it any other way here would show a different character's
-- mind and send us hunting a bug that does not exist.
local function inspectNpcMind()
    local npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
    if not IsDefined(npc) then
        _mind = { npcId = '', err = 'no NPC targeted — aim at one first' }
        return
    end

    local id = ''
    if _NCN then
        local ok, v = pcall(_NCN.NpcIdOf, npc)
        if ok then id = v or '' end
    end
    if id == '' then
        _mind = { npcId = '', err = 'could not resolve an npcId for this NPC' }
        return
    end

    local m = { npcId = id, err = '' }

    -- The panel's ONE rule: never re-derive what the pipeline derives. It reported
    -- "FALLBACK, no profile for panam / facts=0" for an NPC whose persona AND facts were being
    -- injected perfectly, because it keyed both on npcId ("panam") while the pipeline keys them on
    -- sanitizeName(displayName) ("PanamPalmer"). Two derivations, one of them wrong, and the wrong
    -- one is the one you read. So: ask the real builder and the real loader for their real answers.

    -- The EXACT ctx the turn pipeline would send for this NPC. Gives us the display name, the world
    -- facts and the relationship facts, all keyed the way the pipeline keys them.
    local ctx
    if _NCN then
        local okc, raw = pcall(_NCN.BuildContext, Eid.Of(npc) or '', '', 'debug')
        if okc and type(raw) == 'string' and raw ~= '' then
            local okd, c = pcall(_json.decode, raw)
            if okd and type(c) == 'table' then ctx = c end
        end
        -- Loudly, not silently: a nil ctx here means every fact below reads as empty, and a silent
        -- guard would present that as "this NPC knows nothing" -- a fact bug that does not exist.
        if not ctx then m.err = 'the context build failed — facts below are NOT trustworthy' end
    else
        m.err = 'the context build is unavailable'
    end

    local name = (ctx and ctx.target and ctx.target.name) or ''
    m.name = name

    -- DOING — the live situation fields, shown because "why is this NPC flat?" is almost always one
    -- of these reading wrong, and until now there was no way to look at them.
    m.activity        = (ctx and ctx.target and ctx.target.activity) or ''
    -- Perceived archetype (profession + dress) from the record/appearance/community stub. Empty for
    -- a named character (no keyword match) or an NPC with no community stub. See native/src/core/ArchetypeCatalog.
    m.role            = (ctx and ctx.target and ctx.target.role) or ''
    m.dress           = (ctx and ctx.target and ctx.target.dress) or ''
    -- Which catalog row matched, and the WORKING POSTURE it carries (service/gate/law/gang/solicit).
    -- The class is what archetype.tpl branches on, so this is where you check it in game.
    m.archetype       = (ctx and ctx.target and ctx.target.archetype) or ''
    m.archClass       = (ctx and ctx.target and ctx.target.archClass) or ''
    m.wearing         = (ctx and ctx.target and ctx.target.wearing) or ''
    m.quest           = (ctx and ctx.quest) or ''
    m.questInvolvesYou = (ctx and ctx.target and ctx.target.questInvolvesYou) and true or false
    -- "Knows V" is NOT a field any more. It was a boolean the bridge computed from the relationship
    -- facts and sent NEXT TO them -- two representations of one truth, which duly disagreed (the
    -- flat-Panam bug: "you are lovers" followed by "they are a stranger to you"). The templater now
    -- derives it from the facts as it renders them (InjaTemplater::KnowsV), so the panel derives it
    -- the same way, FROM THE SAME rel table it displays two sections below. Read the data, not a
    -- summary of the data.
    local rel = (ctx and ctx.relationship) or {}
    m.knownToNpc = (rel.trust ~= nil or rel.romance ~= nil or rel.faction ~= nil
                    or (type(rel.events) == 'table' and #rel.events > 0)) and true or false

    -- THINKS — ask the DLL which persona file it ACTUALLY loads. It knows; we don't.
    if _NCN and _NCN.GetProfile then
        local pr = _NCN.GetProfile(id, name)
        if pr then
            m.profile    = pr.profile
            m.profileSrc = tostring(pr.path ~= '' and pr.path or 'none (minimal stub)')
                        .. (pr.isFallback and '   <-- FALLBACK, no profile for ' .. id or '')
        else
            m.profileSrc = 'NCN.GetProfile failed — see console'
        end
    else
        m.profileSrc = 'NCN.GetProfile unavailable (DLL not reloaded?)'
    end

    -- KNOWS — the story facts as the pipeline resolved them, straight out of that ctx. Both halves:
    -- worldState is what this NPC knows about the world (scoped -- a stranger doesn't know V is
    -- dying); relationship is their history with V. The old panel showed only the second one.
    m.world        = (ctx and ctx.worldState)   or {}
    m.relationship = (ctx and ctx.relationship) or {}

    -- REMEMBERS — diary + recent turns out of the DLL's SQLite.
    if _NCN and _NCN.GetMemory then
        m.memory = _NCN.GetMemory(id)
    end
    -- CONTEXT -- the LAST turn's estimated prompt sizes, for the token-window panel below.
    if _NCN and _NCN.GetTokenStats then
        m.tokens = _NCN.GetTokenStats(id)
    end

    local function count(t)
        local n = 0
        for _ in pairs(t or {}) do n = n + 1 end
        return n
    end
    local nturns = (m.memory and m.memory.recent) and #m.memory.recent or 0

    _mind = m
    print(string.format('[NCN][mind] %s (%s)   profile=%s   world=%d   rel=%d   turns=%d%s',
                        id, name ~= '' and name or '?', tostring(m.profileSrc or 'NONE'),
                        count(m.world), count(m.relationship), nturns,
                        m.err ~= '' and ('   ERR: ' .. m.err) or ''))
end

-- The NO-BODY twin of inspectNpcMind: gather a named character's mind from DATA alone.
--
-- Everything the panel shows is resolvable offline EXCEPT the live-situation fields (activity /
-- quest / nearby), which need an entity -- those are left blank and the panel says so. Persona and
-- memory key on the voiceTag (resolved from the name via NCN.CanonicalNpcId, no entity);
-- the story facts key on sanitize(displayName), exactly as the turn pipeline does. Runs on the GAME
-- thread (TweakDB + DLL + quest system), so the UI queues it into _pending like every other gather.
local function inspectNpcMindByName(name)
    name = tostring(name or ''):gsub('^%s+', ''):gsub('%s+$', '')
    if name == '' then
        _mind = { npcId = '', err = 'type a character name in the box first' }
        return
    end

    -- Memory key (voiceTag) from the NAME alone. '' is not fatal here: the persona still loads by
    -- name and the facts key on the name, so only the memory section goes dark.
    local id = ''
    if _NCN then
        local ok, v = pcall(_NCN.CanonicalNpcId, name)
        if ok then id = v or '' end
    end

    local m = {
        npcId = (id ~= '' and id or ('name:' .. name)),
        err   = '',
        name  = name,
        note  = 'inspected BY NAME from data -- no live body, so activity/quest/nearby are omitted',
        -- live-only, unknowable without an entity (role/dress read off the live puppet + stub)
        activity = '', quest = '', questInvolvesYou = false, role = '', dress = '',
    }

    -- KNOWS -- the two story blocks, keyed by the display name (the native sanitises it), NOT the voiceTag.
    local story = _NCN.EvaluateStory('', name)
    m.world, m.relationship = story.worldState, story.relationship

    -- Derive "knows V" the same way the templater's KnowsV does. `faction` is a SELF dim (she is
    -- estranged from the Aldecaldos whether or not she has met V), so it is NOT counted -- counting
    -- it made this readout say "knows V: true" for a pre-meet stranger. trust/romance are dropped
    -- entirely for a stranger upstream (forgetV), so their presence here is genuine standing.
    -- See InjaTemplater::KnowsV.
    local rel = m.relationship
    m.knownToNpc = (rel.trust ~= nil or rel.romance ~= nil
                    or (type(rel.events) == 'table' and #rel.events > 0)) and true or false

    -- THINKS -- ask the DLL which persona it loads. LoadProfile does the display-name search, so an
    -- empty id still finds JudyAlvarez.json from the name.
    if _NCN and _NCN.GetProfile then
        local pr = _NCN.GetProfile(id, name)
        if pr then
            m.profile    = pr.profile
            m.profileSrc = tostring(pr.path ~= '' and pr.path or 'none (minimal stub)')
                        .. (pr.isFallback and '   <-- FALLBACK, no profile for ' .. name or '')
        else
            m.profileSrc = 'NCN.GetProfile failed -- see console'
        end
    else
        m.profileSrc = 'NCN.GetProfile unavailable (DLL not reloaded?)'
    end

    -- REMEMBERS -- only with a real memory key; a name that has no voiceTag has no store to read.
    if id ~= '' and _NCN and _NCN.GetMemory then
        m.memory = _NCN.GetMemory(id)
    end

    local function count(t)
        local n = 0
        for _ in pairs(t or {}) do n = n + 1 end
        return n
    end
    local nturns = (m.memory and m.memory.recent) and #m.memory.recent or 0

    _mind = m
    print(string.format('[NCN][mind] (by name) %s -> id=%s   profile=%s   world=%d   rel=%d   turns=%d',
                        name, id ~= '' and id or 'NONE', tostring(m.profileSrc or 'NONE'),
                        count(m.world), count(m.relationship), nturns))
end

-- Everything this NPC is given, plus WHY, appended to data/minddump.log by the DLL (docs/design/mind-dump.md) --
-- the same dump the web panel's MIND DUMP shows. Lua only says who: the typed name, else the aimed body.
local MIND_LOG = 'data/minddump.log'

local function dumpNpcMind()
    local npcId, name, eid = '', '', ''
    if _mindName ~= nil and _mindName ~= '' then
        name = _mindName:gsub('^%s+', ''):gsub('%s+$', '')
        npcId = _NCN.CanonicalNpcId(name) or ''
        if npcId == '' then
            print('[NCN][mind] dump skipped: no profile answers to ' .. name)
            return
        end
    else
        local npc = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
        if not IsDefined(npc) then
            print('[NCN][mind] dump skipped: no NPC targeted -- aim at one first')
            return
        end
        npcId, eid = _NCN.NpcIdOf(npc) or '', Eid.Of(npc) or ''
        if npcId == '' then
            print('[NCN][mind] dump skipped: could not resolve an npcId for this NPC')
            return
        end
    end
    local r, why = _NCN.StartMindDump(npcId, name, eid, true)
    print(r and ('[NCN][mind] dump of ' .. npcId .. ' queued (' .. r.id .. ') -> ' .. MIND_LOG)
            or ('[NCN][mind] dump of ' .. npcId .. ' refused: ' .. tostring(why)))
end

local function clearMindDump()
    local f = io.open(MIND_LOG, 'w')
    if f then f:close() end
    print('[NCN][mind] cleared ' .. MIND_LOG)
end
-- ===================== memory workbench =====================
--
-- Write a memory by hand, drop one, and ask the scorer WHY it ranked what it ranked.
--
-- The scoring view is the point. When an NPC fails to bring something up there are three completely
-- different causes and they are indistinguishable from outside -- she just says nothing:
--     the memory is written too vaguely to match anything,
--     the query and the memory share no words (the lexical scorer's known blind spot),
--     or it DID score, and the relevance gate / score floor / top-N cap dropped it.
-- NCN_MemScore scores every memory INCLUDING the losers and names the rule that bit, so the three
-- are finally distinguishable. It is read-only: it must not mark memories recalled the way a real
-- Recall does, or opening this panel would warm the memories it displays and change the next turn.
--
-- Declared ABOVE the Draw function that calls it, and the state above that. A local's scope starts
-- AFTER its declaration -- state declared below its writer silently becomes a GLOBAL write and a
-- LOCAL read: two variables, one name, panel renders nothing, no error. That already cost this file
-- an evening (see the note on _mind).
local _memText  = ''
local _memTags  = ''
local _memParts = 'V'
local _memImp   = 0.5
local _memQuery = ''
local _memScore = nil    -- decoded NCN_MemScore result
local _memNote  = ''     -- last action's outcome, shown in the panel (never silently)

-- Graph fact store (LadybugDB) CRUD panel state.
local _gfSubject   = 'V'
local _gfType      = 'relationship'
local _gfKey       = 'sibling'
local _gfValue     = ''
local _gfCertainty = 'explicit'
local _gfFacts     = nil   -- decoded { npcId, facts[] } from NCN_GetGraphFacts
local _gfNote      = ''    -- last action's outcome

-- Vector search (usearch, exact) panel state.
local _vecQuery = 'who took something from the Aldecaldos?'
local _vecScope = 1        -- 1 = this NPC's memories, 2 = world names/places
local _vecK     = 8
local _vecStats = nil      -- decoded NCN_VectorBuild result
local _vecRes   = nil      -- decoded NCN_VectorSearch result
local _vecNote  = ''

-- How far ahead of the game clock the decay probe pretends to be, in game days.
local _sweepDays = 3
local _sweepLast = ''   -- the last sweep's verdict, shown beside the button

local function drawMemoryBench()
    -- STORE-WIDE, so it renders BEFORE the per-NPC gate below. The sweep has nothing to do with who is
    -- inspected -- the bodies that accumulate overheard lines are exactly the ones V never targets --
    -- and hiding it behind "press Inspect first" made a store-wide control look like it needed a
    -- selection it never reads.
    -- ---- DECAY, ON DEMAND
    --
    -- The horizons are in game DAYS (overheard 2 / spoken 7 / acquaintance 30, familiar never), so
    -- sweeping at the real clock inside one session drops nothing -- nothing is old enough yet. This
    -- runs the SAME sweep the turn path runs, at a clock N days ahead, which is the only way to see
    -- decay without sleeping through two in-game days.
    --
    -- What it can never do is drop something no memory was written from: only consolidated rows are
    -- eligible, so a conversation that has not been distilled yet is immune at any age.
    ImGui.Separator()
    ImGui.Text('  Decay (forget verbatim lines past their horizon)')
    -- CET's binding returns the VALUE first, not a changed-flag -- the other call sites in this file
    -- are the spec (`_vecK = ImGui.InputInt('k##ncn_vec', _vecK)`). Read as (changed, value) it
    -- compares a boolean against a number, the draw throws HERE, and everything below this line
    -- silently stops rendering: the section showed a stepper and nothing else.
    -- Guarded like the others because the binding is not present in every CET build.
    if ImGui.InputInt then
        ImGui.SetNextItemWidth(S(120))
        local d = ImGui.InputInt('days ahead##ncn_sweepd', _sweepDays)
        if type(d) == 'number' then _sweepDays = (d < 0) and 0 or math.floor(d) end
        ImGui.SameLine()
    end
    if ImGui.Button('Sweep now', S(120), 0) then
        -- Queued: the clock and the sweep are native calls, and Draw runs on the render thread.
        local days = _sweepDays
        table.insert(_pending, function()
            local now = require('NCNNatives').GameSeconds()
            if now <= 0 then
                print('[NCN][decay] no game clock -- nothing swept (a zero clock sweeps nothing by design)')
                return
            end
            local at = now + (days * 86400)
            -- _NCN, the injected handle: this file takes every sibling by injection and may not
            -- reach for the global (luacheck enforces it).
            local r = (_NCN and _NCN.SweepForgotten) and _NCN.SweepForgotten(at)
                      or { dropped = 0, events = 0, consolidated = 0 }
            -- SAY WHY, do not guess. This used to end with a fixed sentence blaming consolidation,
            -- which is only right when it IS consolidation -- and answering "why zero" otherwise meant
            -- reading the database. The counts come from the same locked snapshot as the delete.
            local why = ''
            if r.dropped == 0 then
                if r.events == 0 then          why = ' -- the store is empty'
                elseif r.consolidated == 0 then why = ' -- NOTHING IS CONSOLIDATED, so nothing is '
                                                     .. 'eligible at any age (talk longer, or end a '
                                                     .. 'conversation, then sweep again)'
                else                            why = ' -- everything consolidated is still inside '
                                                     .. 'its horizon (try more days ahead)'
                end
            end
            -- "had", not "has": the two counts are sampled BEFORE the delete, under the same lock, so
            -- they say what the sweep was working with rather than what it left behind. They used to
            -- be read afterwards, which made a sweep that cleared everything eligible report
            -- "40 forgotten (0 events, 0 consolidated)" -- reading as though nothing had ever been
            -- consolidated, in the one case where it plainly had.
            _sweepLast = string.format('%d forgotten  (had %d events, %d consolidated)',
                                       r.dropped, r.events, r.consolidated)
            print(string.format('[NCN][decay] swept at now+%dd (gameTs %d): %s%s',
                                days, at, _sweepLast, why))
        end)
    end
    -- On screen as well as in the log: the panel is where the button was pressed, and going to a log
    -- file to read the result of a button is how a diagnostic stops getting used.
    if _sweepLast ~= '' then
        ImGui.SameLine()
        ImGui.Text('  ' .. _sweepLast)
    end


    local id = _mind.npcId or ''
    if id == '' then
        ImGui.Text('  target an NPC and press Inspect first')
        return
    end
    ImGui.Text('  npcId: ' .. id)

    -- ---- ADD
    ImGui.Separator()
    ImGui.Text('  Add a memory (written exactly like a consolidated one — same tokenise, same recall)')
    ImGui.SetNextItemWidth(S(460))
    _memText = ImGui.InputText('text##ncn_mem', _memText, 300)
    ImGui.SetNextItemWidth(S(220))
    _memParts = ImGui.InputText('participants##ncn_mem', _memParts, 120)
    ImGui.SameLine()
    ImGui.SetNextItemWidth(S(220))
    _memTags = ImGui.InputText('tags##ncn_mem', _memTags, 120)
    ImGui.SetNextItemWidth(S(220))
    _memImp = ImGui.SliderFloat('importance##ncn_mem', _memImp, 0.0, 1.0)

    if ImGui.Button('Add##ncn_mem', S(90), 0) then
        local text, parts, tags, imp = _memText, _memParts, _memTags, _memImp
        table.insert(_pending, function()
            if text == '' then _memNote = 'nothing to add — text is empty'; return end
            local rowid = _NCN.MemAdd(id, text, 'experience', '', parts, tags, imp)
            if rowid and rowid > 0 then
                _memNote = string.format('added memory #%d to %s', rowid, id)
                _memText = ''
                inspectNpcMind()          -- refresh the list so the new row shows immediately
            else
                _memNote = 'add FAILED — see console'
            end
            print('[NCN][mem] ' .. _memNote)
        end)
    end

    -- ---- LIST + DELETE
    ImGui.Separator()
    local mems = (_mind.memory and _mind.memory.memories) or {}
    ImGui.Text(string.format('  Memories (%d)', #mems))
    if #mems == 0 then
        ImGui.Text('    none — written in batches (memory.consolidate_every), or add one above')
    end
    for _, m in ipairs(mems) do
        local mid = tonumber(m.id) or 0
        -- The id is in the button's ImGui label, so every row's button is a DISTINCT widget. Two
        -- buttons sharing a label are ONE widget to ImGui: clicking either fires the first.
        if ImGui.Button('X##ncn_memdel' .. tostring(mid), S(24), 0) then
            table.insert(_pending, function()
                _memNote = _NCN.MemDelete(id, mid) and ('deleted memory #' .. mid)
                                                    or  ('delete FAILED for #' .. mid)
                print('[NCN][mem] ' .. _memNote)
                inspectNpcMind()
            end)
        end
        ImGui.SameLine()
        wrapped(string.format('[#%d  %.2f imp  %dx] ', mid,
                              tonumber(m.importance) or 0, tonumber(m.recallCount) or 0),
                tostring(m.text or ''))
    end

    -- ---- SCORE
    ImGui.Separator()
    ImGui.Text('  Score a query — what WOULD this NPC recall if V said this?')
    ImGui.SetNextItemWidth(S(460))
    _memQuery = ImGui.InputText('query##ncn_mem', _memQuery, 200)
    ImGui.SameLine()
    if ImGui.Button('Score##ncn_mem', S(90), 0) then
        local q = _memQuery
        table.insert(_pending, function()
            -- Recency decays on the GAME clock, so the score is only meaningful with game time --
            -- pass 0 and every memory scores as maximally fresh, which is a different ranking.
            local gts = require('NCNNatives').GameSeconds()
            _memScore = _NCN.MemScore(id, q, gts)
            _memNote  = _memScore
                and string.format('scored %d memories against "%s" (game t=%d)',
                                  #(_memScore.scored or {}), q, gts)
                or  'score FAILED — see console'
            print('[NCN][mem] ' .. _memNote)
        end)
    end

    if _memScore then
        local s = _memScore
        ImGui.Text(string.format('  gate: relevance >= %.2f   floor: score >= %.2f   cap: top %d',
                                 tonumber(s.minRelevance) or 0, tonumber(s.floorScore) or 0,
                                 tonumber(s.limit) or 0))
        local scored = s.scored or {}
        if #scored == 0 then
            ImGui.Text('    no memories to score')
        end
        for _, r in ipairs(scored) do
            -- INJECT means this memory would actually reach the prompt. Everything else is shown
            -- WITH THE RULE THAT DROPPED IT -- a memory that missed the gate by 0.01 looks exactly
            -- like one that matched nothing at all, until you can see the number.
            local mark = r.injected and '>> INJECT' or ('   drop: ' .. tostring(r.rejectedBy or '?'))
            wrapped(string.format('    %s  rel=%.2f imp=%.2f rec=%.2f -> %.2f  | ',
                                  mark, tonumber(r.relevance) or 0, tonumber(r.importance) or 0,
                                  tonumber(r.recency) or 0, tonumber(r.score) or 0),
                    tostring(r.text or ''))
        end
    end

    if _memNote ~= '' then
        ImGui.Separator()
        ImGui.Text('  ' .. _memNote)
    end
end

-- Graph fact store (LadybugDB) CRUD. Unlike npc_facts (one row per subject+key), the graph keeps
-- set-valued facts as edges -- so add two `sibling` values for V and BOTH survive. Buttons enqueue
-- to _pending so the native runs on the game thread, never the render thread.
local function drawGraphFacts()
    local id = _mind.npcId or ''
    if id == '' then
        ImGui.Text('  target an NPC and press Inspect first')
        return
    end
    ImGui.Text('  npcId: ' .. id)

    -- ---- ADD / UPDATE
    ImGui.Separator()
    ImGui.Text('  Add a fact  (type routes the shape: relationship/preference accrue; else scalar upsert)')
    ImGui.SetNextItemWidth(S(200)); _gfSubject = ImGui.InputText('subject##ncn_gf', _gfSubject, 80)
    ImGui.SameLine()
    ImGui.SetNextItemWidth(S(180)); _gfType = ImGui.InputText('type##ncn_gf', _gfType, 40)
    ImGui.SetNextItemWidth(S(200)); _gfKey = ImGui.InputText('key##ncn_gf', _gfKey, 80)
    ImGui.SameLine()
    ImGui.SetNextItemWidth(S(180)); _gfCertainty = ImGui.InputText('certainty##ncn_gf', _gfCertainty, 40)
    ImGui.SetNextItemWidth(S(390)); _gfValue = ImGui.InputText('value##ncn_gf', _gfValue, 200)

    if ImGui.Button('Add / Update##ncn_gf', S(120), 0) then
        local s, t, k, v, c = _gfSubject, _gfType, _gfKey, _gfValue, _gfCertainty
        table.insert(_pending, function()
            if s == '' or k == '' or v == '' then _gfNote = 'need subject, key and value'; return end
            local ok = _NCN.GraphFactAdd(id, s, t, k, v, c)
            _gfNote = ok and string.format('added %s.%s = %s', s, k, v) or 'add FAILED — see console'
            print('[NCN][graph] ' .. _gfNote)
            _gfFacts = _NCN.GetGraphFacts(id)          -- refresh the list
        end)
    end
    ImGui.SameLine()
    if ImGui.Button('Refresh##ncn_gf', S(90), 0) then
        table.insert(_pending, function() _gfFacts = _NCN.GetGraphFacts(id) end)
    end

    -- ---- LIST + DELETE
    ImGui.Separator()
    local facts = (_gfFacts and _gfFacts.facts) or {}
    ImGui.Text(string.format('  Facts (%d)', #facts))
    if #facts == 0 then
        ImGui.Text('    none loaded — press Refresh, or Add one above (the mirror may simply be empty)')
    end
    for _, fct in ipairs(facts) do
        local s = tostring(fct.subject or '?')
        local k = tostring(fct.key or '?')
        local v = tostring(fct.value or '')
        -- id in the label makes each row's X a DISTINCT widget (shared labels are one widget to ImGui).
        if ImGui.Button('X##ncn_gfdel' .. s .. k .. v, S(24), 0) then
            table.insert(_pending, function()
                local n = _NCN.GraphFactDelete(id, s, k, v)
                _gfNote = string.format('deleted %d row(s) of %s.%s', n, s, k)
                print('[NCN][graph] ' .. _gfNote)
                _gfFacts = _NCN.GetGraphFacts(id)
            end)
        end
        ImGui.SameLine()
        wrapped(string.format('[%s] %s.%s = ', tostring(fct.type or '?'), s, k), v)
    end

    if _gfNote ~= '' then
        ImGui.Separator()
        ImGui.Text('  ' .. _gfNote)
    end
end


-- VECTOR SEARCH — the debug view onto EmbeddingIndex (usearch, exact search).
--
-- Two things it is for, in order of value:
--   1. The dense ranking NEXT TO the lexical one for the same query. The plan is to FUSE them (RRF),
--      not to replace one with the other, so where they disagree is the interesting data.
--   2. Places: resolving an imprecise name ("ramen joint") against the world-name corpus.
--
-- The embedder is a PLACEHOLDER (hashed bag-of-words) until a model is picked, and this panel says
-- so on screen rather than quietly presenting word overlap as semantic search.
local function drawVectorSearch()
    local id = _mind.npcId or ''

    if _vecStats and _vecStats.placeholder then
        ImGui.TextColored(1.0, 0.75, 0.2, 1.0, '  PLACEHOLDER embedder: ' .. tostring(_vecStats.embedder))
        help('Hashed bag-of-words: it matches SHARED WORDS, not meaning. A true paraphrase scores ~0 '
             .. 'here, exactly as it does lexically. Swapping in a real model changes only Embed().')
    end

    -- ---- BUILD
    ImGui.Separator()
    if ImGui.Button('Build index##ncn_vec', S(130), 0) then
        local who = id
        table.insert(_pending, function()
            _vecStats = _NCN.VectorBuild(who)
            _vecRes = nil
            if _vecStats then
                _vecNote = string.format('%d rows (%d memories, %d places) in %.1f ms, %.1f MB',
                    tonumber(_vecStats.rows) or 0, tonumber(_vecStats.memories) or 0,
                    tonumber(_vecStats.places) or 0, tonumber(_vecStats.buildMs) or 0,
                    tonumber(_vecStats.megabytes) or 0)
            else
                _vecNote = 'build FAILED - see console'
            end
            print('[NCN][vector] ' .. _vecNote)
        end)
    end
    help('Rebuilds ONE index holding both corpora: scope 1 = this NPC\'s memories, scope 2 = world '
         .. 'names. One index, because an index costs ~16 MB regardless of how little it holds.')
    ImGui.SameLine()
    ImGui.Text(id == '' and '  (no NPC targeted - places will still build)' or ('  npcId: ' .. id))

    if _vecStats then
        ImGui.Text(string.format('  rows %d   memories %d   places %d   dims %d   build %.1f ms   %.1f MB',
            tonumber(_vecStats.rows) or 0, tonumber(_vecStats.memories) or 0,
            tonumber(_vecStats.places) or 0, tonumber(_vecStats.dims) or 0,
            tonumber(_vecStats.buildMs) or 0, tonumber(_vecStats.megabytes) or 0))
        if _vecStats.error and _vecStats.error ~= '' then
            ImGui.TextColored(1.0, 0.4, 0.4, 1.0, '  error: ' .. tostring(_vecStats.error))
        end
        if (tonumber(_vecStats.memories) or 0) == 0 and id ~= '' then
            ImGui.TextColored(1.0, 0.75, 0.2, 1.0, '  this NPC has no memories yet - scope 1 will return nothing')
        end
        if _vecStats.placesNote and _vecStats.placesNote ~= '' then
            ImGui.TextColored(1.0, 0.75, 0.2, 1.0, '  ' .. tostring(_vecStats.placesNote))
        end
    else
        ImGui.Text('  not built yet')
    end

    -- ---- SEARCH
    ImGui.Separator()
    -- Plain Buttons, not RadioButton: RadioButton is not used anywhere else in this file, and an
    -- unproven ImGui binding throws on the RENDER thread, which takes the whole panel with it.
    if ImGui.Button((_vecScope == 1 and '[memories]' or ' memories ') .. '##ncn_vecs1', S(110), 0) then
        _vecScope = 1
    end
    ImGui.SameLine()
    if ImGui.Button((_vecScope == 2 and '[places]' or ' places ') .. '##ncn_vecs2', S(110), 0) then
        _vecScope = 2
    end
    ImGui.SameLine()
    ImGui.SetNextItemWidth(S(70))
    if ImGui.InputInt then
        _vecK = ImGui.InputInt('k##ncn_vec', _vecK)
    else
        -- Older CET without InputInt (same fallback the money panel uses).
        local s = ImGui.InputText('k##ncn_vec', tostring(_vecK), 4)
        _vecK = math.floor(tonumber(s) or _vecK)
    end
    if _vecK < 1 then _vecK = 1 elseif _vecK > 50 then _vecK = 50 end

    ImGui.SetNextItemWidth(S(430)); _vecQuery = ImGui.InputText('query##ncn_vec', _vecQuery, 200)
    ImGui.SameLine()
    if ImGui.Button('Search##ncn_vec', S(90), 0) then
        local q, sc, k = _vecQuery, _vecScope, _vecK
        table.insert(_pending, function()
            _vecRes = _NCN.VectorSearch(sc, q, k)
            _vecNote = _vecRes and string.format('%d hit(s) in %.3f ms', #(_vecRes.hits or {}),
                                                 tonumber(_vecRes.searchMs) or 0)
                                or 'search FAILED - see console'
            print('[NCN][vector] ' .. _vecNote)
        end)
    end

    if _vecNote ~= '' then ImGui.Text('  ' .. _vecNote) end

    if _vecRes then
        if _vecRes.error and _vecRes.error ~= '' then
            ImGui.TextColored(1.0, 0.4, 0.4, 1.0, '  error: ' .. tostring(_vecRes.error))
        end
        if _vecRes.warning and _vecRes.warning ~= '' then
            ImGui.TextColored(1.0, 0.75, 0.2, 1.0, '  ' .. tostring(_vecRes.warning))
        end

        local hits = _vecRes.hits or {}
        ImGui.Separator()
        ImGui.Text(string.format('  VECTOR  (%d)', #hits))
        if #hits == 0 then ImGui.Text('    nothing scored above zero') end
        for i, h in ipairs(hits) do
            local sim = tonumber(h.similarity) or 0
            -- Colour the confidence: a bag of words routinely returns near-zero "hits" that are just
            -- the least-bad row, and an uncoloured list makes 0.02 look like a match.
            if sim >= 0.5 then ImGui.TextColored(0.5, 1.0, 0.5, 1.0, string.format('   %2d. %.3f', i, sim))
            elseif sim >= 0.2 then ImGui.TextColored(0.9, 0.9, 0.5, 1.0, string.format('   %2d. %.3f', i, sim))
            else ImGui.TextColored(0.7, 0.7, 0.7, 1.0, string.format('   %2d. %.3f', i, sim)) end
            ImGui.SameLine()
            ImGui.TextWrapped(tostring(h.text or '?') .. (h.key and ('   [' .. tostring(h.key) .. ']') or ''))
        end

        -- The comparison. Only meaningful for memories: places have no lexical scorer behind them.
        local lex = _vecRes.lexical or {}
        if _vecScope == 1 then
            ImGui.Separator()
            ImGui.Text(string.format('  LEXICAL, same query  (%d)   <- what ships today', #lex))
            if #lex == 0 then ImGui.Text('    nothing (or no NPC targeted)') end
            for i, m in ipairs(lex) do
                ImGui.Text(string.format('   %2d. %.3f  ev %.1f', i, tonumber(m.score) or 0,
                                         tonumber(m.evidence) or 0))
                ImGui.SameLine()
                ImGui.TextWrapped(tostring(m.text or '?'))
            end
            if #hits > 0 and #lex > 0 and hits[1].id ~= lex[1].id then
                ImGui.TextColored(0.6, 0.8, 1.0, 1.0,
                    '  the two rankings DISAGREE on the top hit - this is what a fused ranker has to arbitrate')
            end
        end
    end
end


function Mind.Draw()
    -- =========================================================================================
    -- NPC MIND — the three inputs the LLM actually gets, side by side.
    --
    -- When an NPC says something wrong the cause is almost always one of these, not the prompt
    -- template: a stale MEMORY, a FACT that reads 0 on a save where the beat plainly happened,
    -- or a PERSONA that was never loaded and silently fell back to default.json. All three are
    -- keyed on the SAME npcId the turn pipeline uses (NCN.NpcIdOf), or the panel would
    -- be showing a different character's mind.
    -- =========================================================================================
    if section('NPC mind' .. (_mind.npcId ~= '' and ('  [' .. _mind.npcId .. ']') or ''),
               'Why did she say THAT? Persona + situation + story facts + memory, as the LLM sees them.', true) then
        -- Name box: load a character the pipeline knows (Judy, Saul, ...) from DATA, no body
        -- needed. Blank => inspect whoever you are aiming at (the original behaviour).
        _mindName = ImGui.InputText('name  (blank = aimed NPC)##ncn_mindname', _mindName, 64)
        help('Type a character name -- e.g. Judy -- to load their mind from data (persona + story facts '
             .. '+ memory), even if they are far away or not spawned. Blank = the NPC in your sights.')
        if ImGui.Button('Inspect NPC', 0, 0) then
            if _mindName ~= '' then
                local nm = _mindName                -- capture: _mindName can change before _pending runs
                _pending[#_pending + 1] = function() inspectNpcMindByName(nm) end
            else
                _pending[#_pending + 1] = inspectNpcMind
            end
        end
        ImGui.SameLine()
        -- Queued, not called: this reads TweakDB + the DLL + the quest system, and Draw is the
        -- render thread. See the note on _pending.
        if ImGui.Button('Dump memory + facts##mind', 0, 0) then
            _pending[#_pending + 1] = dumpNpcMind
        end
        ImGui.SameLine()
        if ImGui.Button('Clear panel##mind', 0, 0) then _mind = { npcId = '', err = '' } end
        ImGui.SameLine()
        if ImGui.Button('Wipe minddump.log##mind', 0, 0) then _pending[#_pending + 1] = clearMindDump end
        ImGui.Text('  (aim at an NPC — Dump writes EVERYTHING, incl. WHY each fact resolved, to data/minddump.log)')

        -- An error no longer HIDES the panel: it annotates it. The old code returned early on
        -- err, so a failure to build the context looked identical to an NPC that knows nothing.
        if _mind.err ~= '' and _mind.err ~= nil then
            ImGui.Text('  [!] ' .. _mind.err)
        end
        -- The by-name path leaves the live-situation fields blank on purpose; say why, so an empty
        -- 'activity' does not read as a bug.
        if _mind.note and _mind.note ~= '' then
            ImGui.Text('  [i] ' .. _mind.note)
        end
        if _mind.npcId ~= '' then
            -- ---- THINKS: the persona the templater renders into the system prompt
            if ImGui.CollapsingHeader('Thinks (persona)##mind') then
                if _mind.profile then
                    local p = _mind.profile
                    ImGui.Text('  source:      ' .. tostring(_mind.profileSrc))
                    ImGui.Text('  name:        ' .. tostring(p.name))
                    -- voice_id is what the brain stamps; inworld_voice_id is a hand-pinned profile's
                    if p.voice and (p.voice.voice_id or p.voice.inworld_voice_id) then
                        ImGui.Text('  voice:       ' .. tostring(p.voice.voice_id or p.voice.inworld_voice_id))
                    end
                    -- These are the keys system.tpl ACTUALLY reads. The old list asked for
                    -- 'background' and 'speech_style', which no profile has (they are
                    -- 'backstory' and 'speaking_style'), so the panel silently showed neither.
                    for _, k in ipairs({ 'backstory', 'personality', 'speaking_style' }) do
                        if p[k] then wrapped('  ' .. k .. ': ', tostring(p[k])) end
                    end
                else
                    ImGui.Text('  no profile — see console')
                end
            end

            -- ---- DOING: the live situation. A flat NPC is usually one of these reading wrong.
            if ImGui.CollapsingHeader('Doing (right now)##mind') then
                -- WHO THEY READ AS -- perceived profession + dress (core/ArchetypeCatalog). This is the
                -- whole identity a GENERIC NPC has; blank for named cast (persona wins) or an NPC
                -- with no community stub. Shown first because it frames everything below it.
                if (_mind.role or '') ~= '' or (_mind.dress or '') ~= '' then
                    ImGui.Text('  reads as:    ' .. ((_mind.role ~= '' and _mind.role) or '(no role)')
                               .. ((_mind.dress or '') ~= '' and ('  |  ' .. _mind.dress) or ''))
                else
                    ImGui.Text('  reads as:    (no archetype — named char, or no community stub)')
                end
                -- The POSTURE archetype.tpl renders from. '' means no branch fires at all, which
                -- is correct for a passer-by and a bug for anyone standing behind a counter.
                ImGui.Text('  posture:     ' .. ((_mind.archClass or '') ~= ''
                                                 and (_mind.archClass .. '  (' .. tostring(_mind.archetype) .. ')')
                                                 or '(none — no working posture in the prompt)'))
                ImGui.Text('  activity:    ' .. (_mind.activity ~= '' and _mind.activity
                                                 or '(none — reads as standing idle)'))
                ImGui.Text('  quest:       ' .. (_mind.quest ~= '' and _mind.quest or '(none tracked)'))
                ImGui.Text('  about them:  ' .. tostring(_mind.questInvolvesYou)
                           .. (_mind.questInvolvesYou and '   (told "this objective is about YOU")'
                                                       or '   (objective does not name them)'))
                -- The flatness switch: false + empty memory = the prompt says "treat V as a
                -- stranger", even to a lover. If this reads false for a main-cast NPC, their
                -- relationship facts are not resolving.
                ImGui.Text('  knows V:     ' .. tostring(_mind.knownToNpc)
                           .. (_mind.knownToNpc and '   (greets V as someone they know)'
                                                 or '   (!) with no memory, V is treated as a STRANGER'))
            end

            -- ---- KNOWS: story facts as the TURN PIPELINE resolved them (NCN.BuildContext).
            -- Both halves, because the prompt gets both: world = what this NPC knows has happened
            -- (scoped -- a stranger never learns V is dying); relationship = their history with V.
            if ImGui.CollapsingHeader('Knows (story facts)##mind') then
                local function facts(label, t2)
                    ImGui.Text('  ' .. label .. ':')
                    if t2 and next(t2) ~= nil then
                        for k, v in pairs(t2) do
                            if type(v) == 'table' then
                                for _, e in ipairs(v) do wrapped('    - ', tostring(e)) end
                            else
                                wrapped('    ' .. tostring(k) .. ': ', tostring(v))
                            end
                        end
                    else
                        ImGui.Text('    (none)')
                    end
                end
                facts('world (what they know happened)', _mind.world)
                facts('relationship with V',             _mind.relationship)
            end

            -- ---- REMEMBERS: two subsystems, not two tiers (docs/modules/memory.md).
            --
            --   SHORT TERM  the last N EVENTS. Verbatim, LLM-free, always injected. Dialogue is
            --               just one KIND -- combat and world events land here too.
            --   LONG TERM   MEMORIES. LLM-written, distilled, injected ONLY when relevant.
            local nrec = (_mind.memory and _mind.memory.recent) and #_mind.memory.recent or 0
            local nmem = (_mind.memory and _mind.memory.memories) and #_mind.memory.memories or 0
            if ImGui.CollapsingHeader('Remembers (' .. tostring(nrec) .. ' events, '
                                      .. tostring(nmem) .. ' memories)##mind') then
                if _mind.memory then
                    local sum = _mind.memory.summary or ''
                    if sum ~= '' then wrapped('  diary: ', sum)
                    else ImGui.Text('  diary: (empty — not enough events to consolidate yet)') end

                    ImGui.Text('  short term (events, always injected):')
                    if nrec == 0 then
                        ImGui.Text('    nothing yet — V has never interacted with this NPC')
                    end
                    for _, tt in ipairs(_mind.memory.recent or {}) do
                        local role = tostring(tt.role or '')
                        local who
                        if role == 'user' then who = 'V'
                        elseif role == 'assistant' then who = (_mind.name ~= '' and _mind.name or 'NPC')
                        else who = '(' .. role .. ')' end   -- combat / world / action
                        -- The channel, or a text reads here exactly like something said in the room
                        -- -- which is the blind spot this panel exists to show.
                        local via = tostring(tt.channel or '')
                        via = (via ~= '') and (' (' .. via .. ')') or ''
                        wrapped('    ' .. who .. via .. ': ', tostring(tt.text or ''))
                    end

                    -- LONG TERM. Shows importance and how often it has been recalled, because
                    -- when recall goes wrong those two numbers are the explanation: a memory
                    -- nobody ever retrieves is either badly written (too vague to match) or was
                    -- never worth keeping, and both are actionable.
                    ImGui.Text('  long term (memories, injected only when RELEVANT):')
                    if nmem == 0 then
                        ImGui.Text('    none yet — written in batches (memory.consolidate_every)')
                    end
                    for _, m in ipairs(_mind.memory.memories or {}) do
                        wrapped(string.format('    [%.2f imp, %dx recalled] ',
                                              tonumber(m.importance) or 0,
                                              tonumber(m.recallCount) or 0),
                                tostring(m.text or ''))
                    end
                else
                    ImGui.Text('  memory unavailable (DLL not reloaded?)')
                end
            end

            -- ---- CONTEXT: how full the sliding window is, from the LAST turn's prompt. Estimated
            -- (chars/4, ~10% high); modelWindow is a static sonnet-4 reference, not a live cap.
            if ImGui.CollapsingHeader('Context - token window##mind') then
                local t = _mind.tokens
                if not t then
                    ImGui.Text('  no data yet - aim at an NPC you have spoken to (needs the reloaded DLL)')
                elseif not t.valid then
                    ImGui.Text('  no turn yet for this NPC - talk to them once')
                else
                    local used  = tonumber(t.history) or 0
                    local limit = tonumber(t.conversationLimit) or 0
                    local pct   = (limit > 0) and math.floor(100 * used / limit) or 0
                    local fill  = math.floor(pct / 10)
                    local bar   = string.rep('#', fill) .. string.rep('.', 10 - fill)
                    ImGui.Text('  (estimated, chars/4)')
                    ImGui.Text(string.format('  system  %6d tok   (persona + story + memory)',
                                             tonumber(t.system) or 0))
                    ImGui.Text(string.format('  window  %6d / %d  [%s] %d%%  (rollup at 100%%)',
                                             used, limit, bar, pct))
                    ImGui.Text(string.format('  user    %6d tok    reply cap %d',
                                             tonumber(t.user) or 0, tonumber(t.replyCap) or 0))
                    local total = tonumber(t.promptTotal) or 0
                    local win   = tonumber(t.modelWindow) or 0
                    ImGui.Text(string.format('  -> prompt %5d tok   of ~%d window  (%.1f%%)',
                                             total, win, (win > 0) and (100 * total / win) or 0))
                end
            end

            -- ---- WORKBENCH: write a memory, drop one, and ask WHY recall did what it did.
            if ImGui.CollapsingHeader('Memory workbench (add / delete / score)##mind') then
                drawMemoryBench()
            end

            if ImGui.CollapsingHeader('GraphDB facts — CRUD (LadybugDB)##mind') then
                drawGraphFacts()
            end
            if ImGui.CollapsingHeader('Vector search — usearch, exact##mind') then
                drawVectorSearch()
            end
        end
    end
end


function Mind.Init(d)
    _NCN, _Bodies, _json = d.NCN, require('identity/Bodies'), d.json
end

return Mind
