--[[
panels/Gm.lua -- the game master: what it would see, what it decided, and why it is quiet.

THE PANEL EXISTS BECAUSE A SILENT LOOP AND A BROKEN ONE ARE IDENTICAL FROM OUTSIDE. The GM's usual
answer is `None`, so "nothing happened" is both the healthy state and every failure state. Native
carries a whyQuiet field for exactly this reason and nothing was reading it.

Three things it shows, in the order you need them when something looks wrong:

  1. WHY IT IS QUIET     disabled / interval / budget / in flight / no model -- native's own answer
  2. WHAT IT DECIDED     the last act, who, the topic, and the raw reply when it refused
  3. WHAT IT WOULD SEE   the digest as it would be built RIGHT NOW, without spending a call

And three ways to make something happen now rather than on the 20s interval behind the 120s floor:

  Ask now         the loop's own open question, forced
  Run scenario    the same ask NARROWED by a droplist -- the model still picks who and what about,
                  and `two NPCs talk to each other` is the npc-to-npc trigger. See Gm.Scenarios
  Party talk      the model-free one: names the pair itself and goes straight to Reply.Open

THREAD RULE (debug/Bridge.lua): Draw runs on the RENDER thread and may not make a game call. Every
button here reads entities -- the digest walks the proximity ring -- so they queue a closure into
_pending and it runs on the game thread next frame. Calling the digest natives from Draw directly
is the wild-pointer CTD this menu is built to prevent.
]]

local Gm = {}

local Ui      = require('debug/Ui')
local S       = Ui.S
local section = Ui.section
local help    = Ui.help
local tip     = Ui.tip
local Bridge  = require('debug/Bridge')
-- Pure arithmetic about points, so a deps-injected module may require it directly (AGENTS.md).
local Geo     = require('world/Geo')

-- HOW FAR APART TWO PEOPLE MAY BE AND STILL BE TALKING. Sized against perception.hearing_range_m
-- (6m) with room for the pair to have drifted since the scan; past this they cannot hear each other
-- and the exchange is two monologues.
-- THE SAME NUMBERS THE LOOP USES, read off NCN.GmStatus (the native digest's earshot) whenever the
-- panel reads its status: two copies of "how far apart is too far" drift the moment one is tuned.
-- These are the fallbacks for a DLL that does not report them.
local MAX_PAIR_M  = 12
local MAX_LEVEL_M = 3
-- Rays one press may spend. Distance and storey reject most pairs for free; this bounds the rest.
local PAIR_RAY_BUDGET = 24

--- Height between two points, or nil when either is unreadable. nil is "we could not ask", and the
--- caller must not read it as "same floor" OR as "too far" -- signals rule 1.
local function level(a, b)
    if type(a) ~= 'table' or type(b) ~= 'table' then return nil end
    if a.z == nil or b.z == nil then return nil end
    return math.abs(a.z - b.z)
end
local _pending = Bridge.pending

local _NCN, _json
local _Reply, _Party, _Bodies, _Identity

-- What they are called, or `fallback` when the DLL has no name for them.
local function nameOr(id, body, fallback)
    local n = _NCN and _NCN.NameOf(id, body) or ''
    return n ~= '' and n or fallback
end

-- Results of the last button press. Render-thread-safe strings only: the game thread writes them,
-- Draw reads them, and neither holds a handle.
local _askResult   = ''
local _preview     = nil     -- the last digest built by "Preview", already flattened to strings
local _previewAt   = ''
local _partyResult = ''      -- what the last "party talk" press did, or why it did nothing
local _scenResult  = ''      -- what the last "Run scenario" press did
local _promiseResult = ''    -- what the last promise button did
local _promiseRows   = nil   -- the open promises, flattened to strings on the game thread

--- WHO A DIRECTIVE INVOLVES: the roster clause, the count it needs, and the `None` escape, in one
--- row. `minCandidates` and `directive` are DERIVED below and never authored, so a scenario cannot
--- hold a count that disagrees with its own prose.
---
--- A clause constrains WHO and WHAT SHAPE; it may never state a world fact -- npc-to-npc-
--- conversation.md §2. Every one leaves `None` open, because a directive cannot widen can[].
--- Full reasoning: docs/design/game-master.md §"`directive`".
--- @type table<string, {minCandidates:integer, lead:string|nil, close:string|nil}>
Gm.Shapes = {
    -- The control: no clause, so no `directive` field and the prompt the 20s tick sends.
    any = { minCandidates = 1 },

    npc_to_npc = {
        -- The roster decides whether this is possible, not the model -- AskNow checks it first.
        minCandidates = 2,
        lead = 'Two of the people listed should speak to EACH OTHER rather than to V. Choose '
            .. '`Speak`, pick the speaker, and set `target` to a different person on the roster; V '
            .. 'is a bystander to this one and is not part of why it is happening.',
        close = 'If only one person is listed, or if the two of them have nothing between them '
             .. 'worth a word, answer `None` instead of forcing it.',
    },

    to_v = {
        minCandidates = 1,
        lead = 'Somebody listed should speak to V. Choose `Speak`, pick whichever of them the '
            .. 'moment most belongs to, and leave `target` as `V`.',
        close = 'If nobody here has anything to say to V worth interrupting for, answer `None`.',
    },
}

Gm.Scenarios = {
    {
        name  = 'anything (the loop\'s own question)',
        shape = 'any',
        help  = 'Exactly what "Ask now" does. The baseline -- press this first when a scenario below '
             .. 'returns None, because a None here means the roster is the problem, not the wording.',
    },
    {
        name  = 'two NPCs talk to each other',
        shape = 'npc_to_npc',
        help  = 'The npc-to-npc case, with the model choosing the pair and the topic. The reply is '
             .. 'dispatched as a stage direction with an addressee, and the addressee classifier '
             .. 'opens the exchange from there -- so a hit shows up as "[reply] opened A -> B".',
    },
    {
        name  = 'two NPCs, and one wants an answer',
        shape = 'npc_to_npc',
        -- A note says what KIND of line this is. The shape already settled who it is between.
        note  = 'Make the topic something the speaker wants ANSWERED -- a question put to that '
             .. 'person, not a remark made near them.',
        help  = 'The same pair, aimed at the one branch of the stopping rule that can EXTEND an '
             .. 'exchange: a reply that is owed. Use it when the npc-to-npc scenario keeps closing '
             .. 'after a single beat and you need to see beat two.',
    },
    {
        name  = 'somebody speaks to V',
        shape = 'to_v',
        help  = 'The ordinary case, forced. Worth having next to the two above: if this one lands and '
             .. 'those return None, the roster is fine and the non-V target is what is being refused.',
    },
    -- THE MODEL-FREE HALF. `pairs` instead of `shape`: these skip the GM entirely and open N disjoint
    -- exchanges straight through Reply.Open, so the pairing repeats across presses and only the
    -- caption lanes are under test. Same droplist because they answer the same question -- "make
    -- something happen now" -- and a second droplist beside this one was the wrong shape.
    { name = '1 conversation, no model',  pairs = 1,
      help = 'One pair, straight through Reply.Open with no GM call. The deterministic baseline: if '
          .. 'this does not talk, nothing above will either, and the problem is the runner not the '
          .. 'prompt.' },
    { name = '2 conversations at once',   pairs = 2,
      help = 'The live proof parallel-voices.md still owes. Two unrelated groups, each with its own '
          .. 'caption lane -- the log should show two distinct "lineStart lane=group:<id>" and two '
          .. 'overhead bubbles that do not clear each other.' },
    { name = '3 conversations at once',   pairs = 3,
      help = 'Three groups, three workers. Still leaves V a worker at the shipped worker_threads=8.' },
    { name = '4 conversations at once',   pairs = 4,
      help = 'The ceiling this was built for. Four groups generating at once; V must still answer '
          .. 'instantly, and if V stalls here the worker raise did not apply -- check the boot log '
          .. 'for "Brain: 8 turn workers".' },
}

-- Derive, so no caller needs to know a shape exists. A half-built shape is refused rather than
-- concatenated: `lead .. nil` throws at require, which makes the module nil hundreds of lines away
-- (AGENTS.md hazard 6) -- and a lead with no close is a directive with no `None` escape anyway.
--
-- `broken` is a flag and never a rewritten name: the name is what SHAPE_OF and the log line match on,
-- and appending to it would also be the one statement here that a second run would double.
for _, s in ipairs(Gm.Scenarios) do
    local sh = Gm.Shapes[s.shape]
    if s.pairs then
        -- Model-free: `pairs` is the only authored number, and the people it needs follows from it.
        s.broken = nil
        s.minCandidates = 2 * s.pairs
        s.directive = nil
    elseif not sh or (sh.lead ~= nil) ~= (sh.close ~= nil) then
        print('[NCN][gm] scenario "' .. tostring(s.name) .. '" has no usable shape "'
              .. tostring(s.shape) .. '" -- it will ask the loop\'s own question instead')
        s.broken = true
        s.minCandidates = 1
        s.directive = nil
    else
        s.broken = nil
        s.minCandidates = sh.minCandidates
        s.directive = sh.lead
                      and (sh.lead .. (s.note and ('\n' .. s.note) or '') .. '\n' .. sh.close)
                      or nil
    end
end

-- 1-based like the rest of the codebase; ImGui.Combo is 0-based and converted at the call site.
local _scenIdx   = 1
local _scenNames = {}
for i, s in ipairs(Gm.Scenarios) do
    _scenNames[i] = s.name .. (s.broken and '  [BROKEN SHAPE]' or '')
end

function Gm.Init(deps)
    deps = deps or {}
    _NCN        = deps.NCN
    _json       = deps.json
    _Reply, _Party = deps.Reply, deps.Party
    _Bodies = require('identity/Bodies')
    _Identity = deps.Identity
end

-- The game master's status, and the earshot it reports adopted as the panel's pairing ranges.
local function gmStatus()
    local st = _NCN and _NCN.GmStatus and _NCN.GmStatus() or nil
    if type(st) == 'table' then
        MAX_PAIR_M  = tonumber(st.pairRangeM) or MAX_PAIR_M
        MAX_LEVEL_M = tonumber(st.pairLevelM) or MAX_LEVEL_M
    end
    return st
end

-- The digest the next ask would see: (digest, refused) or (nil, why). Looking is not spending.
local function gmPreview()
    if not (_NCN and _NCN.GmDigestNative) then return nil, 'NCN_GmDigestNative not registered -- old DLL?' end
    local built, why = _NCN.GmDigestNative(0, 0, 0)   -- 0: config.json's sizes, the loop's own
    if type(built) ~= 'table' then return nil, why end
    local refused = (type(built.refused) == 'string' and built.refused ~= '') and built.refused or nil
    if type(built.digest) ~= 'table' then return nil, refused or 'nobody nearby' end
    return built.digest, refused
end

local function gmAskNow(directive, minCandidates)
    if not (_NCN and _NCN.GmAskNow) then return false, 'NCN_GmAskNow not registered -- old DLL?' end
    return _NCN.GmAskNow(directive, minCandidates)
end

--- EVERYBODY WE COULD PAIR UP, ids and all. GAME THREAD ONLY -- it scans and it derives.
---
--- `people` from Bodies.Nearby carries an npcId only for bodies NCN.IsNpcKnown accepts; the crowd is
--- returned separately and namelessly, which is why a street full of bodies used to offer one
--- candidate. The 5th return is those visible crowd bodies, and Reply.Open needs nothing from them
--- but an id -- so derive it here, ONCE per body, which is the contract Reply.Open documents (a
--- second Derive in the same frame answers differently, so it may not be asked twice).
local function poolNearby(radius, want)
    local out, seen = {}, {}
    local function add(id, body, name)
        if type(id) ~= 'string' or id == '' or seen[id] or body == nil then return end
        seen[id] = true
        -- WHERE THEY STAND, as plain numbers, so PickPairs can pair by who is near WHOM and still be
        -- pure. Distance from V is not the same question: two people 20m from V on opposite sides
        -- are 40m apart, which is how Panam ended up talking to Saul across a camp.
        -- z as well as x,y: FlatDist ignores height by design, so the storey has to be checked
        -- separately or a body on a ledge overhead reads as touching.
        local pos
        local okP, p = pcall(function() return body:GetWorldPosition() end)
        if okP and p then pos = { x = p.x, y = p.y, z = p.z } end
        out[#out + 1] = { npcId = id, npc = body, name = name or id, pos = pos }
    end

    for _, m in ipairs((_Party and _Party.List and _Party.List()) or {}) do
        local id = m and m.npcId
        add(id, id and _Party.BodyOf and _Party.BodyOf(id) or nil, m and m.name)
    end
    -- THREE VALUES ON EVERY PATH. The caller destructures three, so a short return here makes
    -- `crowd` nil and the next `#pool + crowd` throw -- inside Bridge's pcall, where it degrades to
    -- one generic line and a panel stuck on '...'.
    if not _Bodies then return out, 0, 0 end

    -- los=true: these open REAL turns, so it is the same candidate question the digest asks.
    local okS, people, _crowdSeen, _bodies, _everyone, visible =
        pcall(_Bodies.Nearby, radius, 16, nil, nil, true)
    if not okS then return out, 0, 0 end
    for _, r in ipairs(people or {}) do add(r and r.npcId, r and r.npc, r and r.name) end

    -- CROWD, and only as many as the request still needs: Derive is not free and a body we are not
    -- going to pair does not want an id minted for it. `spare` is how many were there and untouched,
    -- so the diagnostic button can say what a scenario WOULD find without minting anything.
    local crowd, spare = 0, 0
    for _, row in ipairs(visible or {}) do
        -- `row.npc`, NOT the row: these are {npc, distanceM, bodyId}, and handing Derive the table
        -- takes its no-body path, which answers with the DISPLAY NAME. Every body then derived the
        -- same id and `seen` collapsed seventeen of them into one.
        local body = row and row.npc
        if body ~= nil then
            if #out >= want then
                spare = spare + 1
            elseif _Identity and _Identity.NpcId then
                -- NpcId, not Derive: Derive's second argument is the DISPLAY NAME and reaches the
                -- resolver as one, so passing a body key there probes the profile index with a hash
                -- and leaves `complete` set on a body whose name was never read. NpcId reads the
                -- display name itself and is the one caller shape that is right.
                local okD, id = pcall(_Identity.NpcId, body)
                if okD and type(id) == 'string' and id ~= '' and not seen[id] then
                    add(id, body, nameOr(id, body, id))
                    crowd = crowd + 1
                end
            end
        end
    end
    return out, crowd, spare
end

--- N DISJOINT PAIRS. Pure over its inputs so it can be tested without a game -- the panel around it
--- cannot be, and a picker that hands the same body to two exchanges looks exactly like a broken
--- runner. Replaced the single-pair PickPair when the party button folded into the droplist as
--- "1 conversation, no model"; two pickers for one job is the duplication this repo keeps paying for.
---
--- The live proof parallel-voices.md asks for is two UNRELATED conversations overlapping, so the one
--- rule that matters is disjointness -- Reply.ActiveForNpc would refuse a repeat anyway, and a
--- refusal here is a silent short pair rather than a diagnosis.
---
--- PAIRED BY WHO IS NEAR WHOM, not by scan order. The pool arrives sorted by distance from V, and
--- that is a different question: two people 20m from V on opposite sides are 40m apart. Taking them
--- in twos put Panam in conversation with Saul across a camp (measured 2026-09-05). Each pass takes
--- the first unpaired person and their NEAREST unpaired neighbour, and refuses one further than
--- MAX_PAIR_M -- people who cannot see or hear each other have no business talking.
---
--- A row with no `pos` still pairs (an unreadable position is not a reason to refuse), it simply
--- cannot be ranked, so it is taken in list order after the ranked ones.
--- Returns as many WHOLE pairs as it can build, never a trailing single.
---@param canSee fun(a,b):boolean|nil  optional sight test, so this stays pure and testable while the
---                                    raycast lives in the panel. nil = nobody asked, nothing refused.
---@return table pairs, string|nil why  -- pairs[i] = { a = {...}, b = {...} }
function Gm.PickPairs(n, roster, bodyOf, nearby, canSee)
    n = math.floor(tonumber(n) or 1)
    if n < 1 then return {}, 'asked for no pairs' end

    local pool, seen = {}, {}
    local function add(id, body, name, pos)
        if type(id) ~= 'string' or id == '' or seen[id] or body == nil then return end
        seen[id] = true
        pool[#pool + 1] = { body = body, npcId = id, name = name or id, pos = pos }
    end
    for _, m in ipairs(roster or {}) do
        add(m and m.npcId, m and m.npcId and bodyOf and bodyOf(m.npcId) or nil, m and m.name,
            m and m.pos)
    end
    for _, r in ipairs(nearby or {}) do
        add(r and r.npcId, r and r.npc, r and r.name, r and r.pos)
    end

    local out, taken, tooFar = {}, {}, 0
    for i = 1, #pool do
        if #out >= n then break end
        if not taken[i] then
            -- The nearest unpaired partner. No position on either side = unranked, and an unranked
            -- candidate is only taken once every ranked one has been considered.
            local bestJ, bestD, anyFree = nil, nil, false
            for j = i + 1, #pool do
                if not taken[j] then
                    anyFree = true
                    local d = Geo.FlatDist(pool[i].pos, pool[j].pos)
                    -- THREE GATES, CHEAPEST FIRST. Flat distance, then the storey -- FlatDist
                    -- ignores height, so a body on a ledge overhead reads as touching -- and only
                    -- then the ray, which is the one that costs. `canSee` absent means nobody
                    -- injected sight, and an unasked question is not a wall.
                    local dz = level(pool[i].pos, pool[j].pos)
                    if d == nil then
                        if bestJ == nil then bestJ, bestD = j, nil end
                    elseif d <= MAX_PAIR_M and (dz == nil or dz <= MAX_LEVEL_M)
                           and (bestD == nil or d < bestD)
                           and (canSee == nil or canSee(pool[i], pool[j]) ~= false) then
                        bestJ, bestD = j, d
                    end
                end
            end
            if bestJ then
                taken[i], taken[bestJ] = true, true
                out[#out + 1] = { a = pool[i], b = pool[bestJ], apartM = bestD }
            elseif anyFree then
                -- ONLY when somebody was actually available and out of range. Counting the last
                -- unpaired person here reported "nobody is within 12m" for a pool of one, which is
                -- a different fact and sends you looking for the wrong problem.
                tooFar = tooFar + 1
            end
        end
    end

    if #out == 0 then
        if tooFar > 0 then
            return out, ('%d people here, but nobody is within %dm of anybody else')
                        :format(#pool, MAX_PAIR_M)
        end
        return out, ('%d person here, and a conversation needs two'):format(#pool)
    end
    if #out < n then
        return out, ('only %d pair(s) -- %d people here, %d with nobody within %dm')
                    :format(#out, #pool, tooFar, MAX_PAIR_M)
    end
    return out
end

--- OPEN N DISJOINT EXCHANGES, no model. GAME THREAD ONLY. Returns one line for the panel and the log.
---
--- ONE IMPLEMENTATION, TWO CALLERS -- the `pairs` scenarios and the party button below. The second
--- copy of "who talks to whom, and who remembers it" is the bug this codebase keeps paying for.
function Gm.RunPairs(n)
    if not (_Reply and _Party) then return 'bridge not initialised' end
    local pool, crowd = poolNearby(25.0, n * 2)
    -- THE RAY, INJECTED. PickPairs stays pure and testable; the engine call lives out here, and it
    -- only ever runs on pairs that already passed the free distance and storey gates.
    local rays = 0
    local canSee = function(a, b)
        if rays >= PAIR_RAY_BUDGET then return true end   -- out of budget is unasked, not blind
        if not (a.body and b.body) then
            return true
        end
        rays = rays + 1
        local ok, clear = pcall(require('NCNNatives').LineOfSight, b.body, nil, a.body)
        return (not ok) or (clear ~= false)               -- a failed ask is not a wall
    end
    local prs, why = Gm.PickPairs(n, {}, nil, pool, canSee)   -- pool is already ordered and deduped

    local opened, refused = 0, {}
    for _, pr in ipairs(prs) do
        -- Names off NameOf, not the row: a crowd body that joined as "Citizen" is named later.
        -- `.body`, not `.npc`: PickPairs emits Reply.Open's own row shape, while the `nearby` rows it
        -- CONSUMES are Bodies.Nearby's and carry `.npc`. Reading the input key here handed
        -- Reply.Open body=nil and it refused every pair as 'no body'.
        pr.a.name = nameOr(pr.a.npcId, pr.a.body, pr.a.name)
        pr.b.name = nameOr(pr.b.npcId, pr.b.body, pr.b.name)
        -- NAMES ONLY, no topic -- npc-to-npc-conversation.md §2.
        local ok, err = _Reply.Open(pr.a, pr.b,
                                    '(something occurs to you, and you say it to '
                                    .. tostring(pr.b.name) .. ')')
        if ok then
            opened = opened + 1
            print(('[NCN][gm] pair %d: %s -> %s  (%s apart)'):format(
                opened, pr.a.name, pr.b.name,
                pr.apartM and ('%.1fm'):format(pr.apartM) or 'distance unreadable'))
        else
            refused[#refused + 1] = pr.a.name .. '->' .. pr.b.name .. ': ' .. tostring(err)
        end
    end
    return ('opened %d of %d  (%d nearby, %d of them crowd)%s%s'):format(
        opened, n, #pool, crowd,
        why and ('  ' .. why) or '',
        #refused > 0 and ('  refused: ' .. table.concat(refused, '; ')) or '')
end

-- Flatten a digest into lines the render thread can print without touching a table it does not own.
-- `refused` is Digest's second return: without it, "one candidate, three refused" and "one person
-- on the street" print identically, which is the question this preview exists to answer.
local function flatten(d, refused)
    local out = {}
    local w = d.world or {}
    out[#out + 1] = ('world: %s  %s (%s)'):format(
        tostring(w.location or '?'), tostring(w.timeOfDay or '?'), tostring(w.dayPart or '?'))
    out[#out + 1] = ('candidates: %d'):format(#(d.candidates or {}))
    if refused and refused ~= '' then out[#out + 1] = '  turned away: ' .. tostring(refused) end
    for _, c in ipairs(d.candidates or {}) do
        out[#out + 1] = ('  %s (%s)  %s  can=[%s]'):format(
            tostring(c.name), tostring(c.npcId),
            c.distanceM and (tostring(c.distanceM) .. 'm') or 'party',
            table.concat(c.can or {}, ', '))
        -- The rung and the clock together: "stranger" alone is the reading the gate overrules.
        if c.familiarity or c.hired then
            out[#out + 1] = ('      to V: %s%s'):format(tostring(c.familiarity or '?'),
                c.hired and ('  hired: ' .. tostring(c.hired.termText) .. ', until ' .. tostring(c.hired.untilText)) or '')
        end
        if c.stateSinceSec then
            out[#out + 1] = ('      %s for %ds'):format(tostring(c.state or '?'), c.stateSinceSec)
        end
    end
    out[#out + 1] = ('scene lines: %d'):format(#(d.events or {}))
    for _, e in ipairs(d.events or {}) do
        out[#out + 1] = ('  [%ds] %s: %s'):format(
            e.agoSec or 0, tostring(e.who ~= '' and e.who or '(world)'), tostring(e.text))
    end
    return out
end

function Gm.Draw()
    if not section('Game master') then return end

    if not _NCN then
        Ui.statusLine('NCN: ', false, '', 'not injected -- init.lua did not wire the panel')
        return
    end

    local st = gmStatus()
    if not st then
        Ui.statusLine('status: ', false, '', 'no NCN_GmStatus -- stale DLL, needs a full restart')
        return
    end

    -- 1. WHY IT IS QUIET. The first question, and the one nothing was answering.
    if st.enabled then
        if st.ready then
            ImGui.Text('  state: READY')
        else
            -- The interval gets its remaining seconds: with the timer turned up below, "waiting --
            -- interval" is the state it sits in for most of a session and the number is the answer.
            local wait = math.floor(tonumber(st.intervalWaitSec) or 0)
            local why  = tostring(st.whyQuiet or '?')
            if why == 'interval' and wait > 0 then why = why .. (' (%ds left)'):format(wait) end
            ImGui.Text('  state: waiting -- ' .. why)
        end
    else
        ImGui.Text('  state: DISABLED  (config gm.enabled = false, or the switch below)')
    end
    ImGui.Text(('  budget: %d / %d calls this hour%s')
               :format(st.callsThisHour or 0, st.budget or 0,
                       st.inFlight and '   [call in flight]' or ''))
    if (st.cooldowns or 0) > 0 then
        ImGui.Text(('  cooldowns held: %d  (per npc+act)'):format(st.cooldowns))
    end
    -- THE ROOM'S FLOOR, shown as a countdown. "waiting -- global cooldown" above cannot distinguish a
    -- gate that lifts in three seconds from one that lifts in two minutes, and those are different
    -- answers when somebody is stood in front of an NPC waiting for a line.
    if (st.globalQuietSec or 0) > 0 then
        ImGui.Text(('  room quiet for another %ds  (nobody may act, not just the last speaker)')
                   :format(st.globalQuietSec))
    end

    -- 1b. THE PACING, LIVE. Off, or slower, without a restart -- the one thing you want at the
    -- moment the loop is being annoying, and the moment you cannot close the game to edit a file.
    --
    -- EVERY WIDGET READS BACK FROM `st`, never from a local copy. The override is runtime-only, so a
    -- host rebuild (a config edit in the web panel) drops it -- and a slider holding its own value
    -- would keep showing a setting that no longer exists anywhere.
    ImGui.Separator()
    ImGui.Text('  pacing -- live, and only until the next restart')
    -- The detail hangs off a (?) rather than sitting on screen: six lines of prose here is what
    -- pushed the buttons off the bottom of the menu once already (debug/Ui.lua).
    tip('A RUNTIME override. gm.enabled / gm.interval_real_sec / gm.global_cooldown_real_sec in',
        'config.json are what lasts, and a config edit in the web panel rebuilds the host and',
        'takes this back.',
        '',
        '"Ask now" below still works with the loop switched off.',
        '',
        'The two numbers are DIFFERENT GATES:',
        '  seconds between asks    how often it may ask the model at all',
        '  seconds of quiet        how long the room stays shut after somebody actually spoke',
        'Turn the SECOND one up to be interrupted less; the first only paces the asking.')

    local on = st.enabled == true
    -- A binding that answers nothing has not asked for a change -- absent is not false, and the
    -- alternative is a panel that switches the loop off every frame on a build without Checkbox.
    local wantOn = select(1, ImGui.Checkbox('run the loop##ncn_gm_on', on))
    if type(wantOn) ~= 'boolean' then wantOn = on end

    -- PRESENCE, not a positive number: `interval_real_sec: 0` is a legal config (no interval gate),
    -- and hiding the sliders on it would look exactly like the stale DLL that really cannot report.
    local iv = tonumber(st.intervalRealSec)
    local gc = tonumber(st.globalCooldownRealSec)
    local has = (iv ~= nil) and (gc ~= nil)
    iv, gc = math.floor(iv or 0), math.floor(gc or 0)
    local wantIv, wantGc, done = iv, gc, false
    -- Guarded: not every CET build binds DragInt, and the checkbox alone is still worth having.
    if ImGui.DragInt and has then
        local function released()
            return ImGui.IsItemDeactivatedAfterEdit ~= nil
               and ImGui.IsItemDeactivatedAfterEdit() == true
        end
        -- BIND THE CALL, THEN COERCE. DragInt returns (value, changed), and `tonumber(DragInt(...))`
        -- hands that boolean to tonumber as its BASE -- it throws, the panel is skipped from here
        -- down, and the widgets above still draw, so the switch moves and nothing applies. Measured
        -- in game 2026-09-02 (Gm.lua:194). An assignment truncates to one value; that is the fix.
        ImGui.SetNextItemWidth(S(200))
        local vIv = ImGui.DragInt('seconds between asks##ncn_gm_int', iv, 1, 1, 3600)
        wantIv = math.floor(tonumber(vIv) or iv)
        done = released()
        ImGui.SetNextItemWidth(S(200))
        local vGc = ImGui.DragInt('seconds of quiet after a line##ncn_gm_floor', gc, 5, 0, 7200)
        wantGc = math.floor(tonumber(vGc) or gc)
        done = done or released()
    end
    if wantOn ~= on or wantIv ~= iv or wantGc ~= gc then
        -- LIVE ON EVERY CHANGE, and the drag is why that is safe: this is a mutex and three ints,
        -- not a rebuild. Same split the placement editor keeps (panels/Anim.lua:1560) -- the cheap
        -- write follows the slider, and the LOG waits for the release below.
        --
        -- No _pending: this reads no entity. It is the same shape as Status() above, which Draw
        -- already calls straight -- the thread rule is about GAME objects, not about a native.
        if not (_NCN.GmSetPacing and _NCN.GmSetPacing(wantOn, wantIv, wantGc)) then
            print('[NCN][gm] pacing not applied -- stale DLL (no NCN_GmSetPacing), needs a restart')
        end
    end
    -- One line per gesture, not per frame. The on/off flip is logged natively, where it can still be
    -- read in a session that never opened this panel again.
    if done then
        print(('[NCN][gm] pacing: ask every %ds, room quiet %ds'):format(wantIv, wantGc))
    end

    -- 2. WHAT IT DECIDED. lastAct is "None" both when it chose None and when it REFUSED the model's
    -- answer -- lastReason is what tells those apart, so it is always shown.
    ImGui.Separator()
    if (st.lastAgoSec or -1) < 0 then
        ImGui.Text('  no decision yet this session.')
    else
        ImGui.Text(('  last decision (%ds ago): %s'):format(st.lastAgoSec, tostring(st.lastAct)))
        if st.lastNpcId and st.lastNpcId ~= '' then
            ImGui.Text(('    who: %s    topic: %s')
                       :format(tostring(st.lastNpcId), tostring(st.lastTopic or '')))
        end
        if st.lastReason and st.lastReason ~= '' then
            Ui.wrapped('    why: ', st.lastReason)
        end
        -- The raw reply, only when it was refused: that is the one case where the model's own words
        -- are the diagnosis (cut at the cap? ignored the format? named somebody absent?).
        if st.lastAct == 'None' and st.lastRaw and st.lastRaw ~= '' then
            Ui.wrapped('    raw: ', st.lastRaw)
        end
    end

    -- 3. THE BUTTONS. Both defer to the game thread; see the header.
    ImGui.Separator()
    if ImGui.Button('Ask now') then
        _askResult = '...'
        _pending[#_pending + 1] = function()
            local ok, detail = gmAskNow('', 0)
            _askResult = (ok and 'sent -- ' or 'declined -- ') .. tostring(detail)
            print('[NCN][gm] ask now: ' .. _askResult)
        end
    end
    help('Builds a digest and asks the model RIGHT NOW, skipping the interval and the enabled flag. '
      .. 'Still counts against the hourly budget, and still refuses if a call is already in flight. '
      .. 'The answer arrives as a gm event a second or two later -- watch "last decision" above.')

    ImGui.SameLine()
    if ImGui.Button('Preview digest') then
        _pending[#_pending + 1] = function()
            -- Preview forwards Digest's SECOND return, which names who was refused and by which
            -- gate. This is the non-spending button -- the one you press first when the loop has
            -- gone quiet -- so printing the bare "no eligible candidates" while the answer sat in a
            -- discarded return was the worst place to lose it.
            local d, whyNot = gmPreview()
            _preview   = d and flatten(d, whyNot) or nil
            _previewAt = os.date('%H:%M:%S')
            if not d then
                print('[NCN][gm] preview: no eligible candidates -- '
                      .. tostring(whyNot or 'nobody nearby'))
            end
        end
    end
    help('Builds the digest and shows it WITHOUT calling the model. Looking is not spending -- the '
      .. 'same rule Signals keeps for its own preview. NOT the whole prompt: each candidate\'s '
      .. 'rolling summary is attached natively (GameMaster::AttachHistory) after this point, so an '
      .. 'NPC with twelve hours of history looks bare here and is not.')

    -- `Ask now` above asks the loop's open question; this asks a narrowed one. Same digest, same
    -- budget, same gates -- only the directive differs, and the model still picks who and what about.
    ImGui.Separator()
    ImGui.Text('  scenario -- the GM still picks who, and what about')
    ImGui.SetNextItemWidth(S(300))
    -- Bind then coerce: Combo returns (index, changed), and tonumber(bool) takes it as a BASE and
    -- throws, taking every widget below off screen. Same trap the DragInt pair above documents.
    local picked = ImGui.Combo('##ncn_gm_scenario', _scenIdx - 1, _scenNames, #_scenNames)
    picked = math.floor(tonumber(picked) or (_scenIdx - 1)) + 1
    if picked >= 1 and picked <= #Gm.Scenarios then _scenIdx = picked end
    local scen = Gm.Scenarios[_scenIdx]

    ImGui.SameLine()
    if ImGui.Button('Run scenario') then
        _scenResult = '...'
        -- Captured on the render thread: the closure must not re-index _scenIdx, or a droplist
        -- moved in between runs a scenario nobody chose.
        local want = scen
        _pending[#_pending + 1] = function()
            if want.pairs then
                _scenResult = ('%s -- %s'):format(want.name, Gm.RunPairs(want.pairs))
            else
                local ok, detail = gmAskNow(want.directive, want.minCandidates)
                -- No verdict in front: detail already opens with `sent:` or names the refusing gate.
                _scenResult = ('%s -- %s%s'):format(want.name, ok and '' or 'declined, ',
                                                    tostring(detail))
            end
            -- Model-visible, so logged: the directive is the one prompt input the digest cannot
            -- reconstruct. One line -- Log.lua stamps the date per WRITE, not per newline.
            print('[NCN][gm] scenario: ' .. _scenResult)
            if want.directive then
                print('[NCN][gm]   directive: ' .. (want.directive:gsub('\n', ' ')))
            end
        end
    end
    help(scen.help)
    if _scenResult ~= '' then Ui.wrapped('  scenario: ', _scenResult) end

    -- THE PARTY BUTTON. The GM can commission an NPC-to-NPC exchange too, but it does so on a 20s
    -- interval behind a 120s floor -- so "does a companion answer a companion" is a question you
    -- would be waiting minutes to ask. This asks it now, with the two people who are certainly here.
    --
    -- ITS OWN ROW. `Ask now` and `Preview digest` already share a line; a third SameLine ran the row
    -- past the panel edge and the button could not be reached at all.
    -- WHO IS PAIRABLE, without spending anything. The commonest reason a `pairs` scenario opens
    -- nothing is that the street is crowd: Bodies.Nearby names only bodies NCN.IsNpcKnown accepts, and
    -- the count below is the difference between "nobody is here" and "nobody here has a name yet".
    ImGui.Separator()
    if ImGui.Button('Who could pair up?') then
        _partyResult = '...'
        _pending[#_pending + 1] = function()
            -- want = 0: LOOKING IS NOT SPENDING, so nothing is derived -- but the crowd still has to
            -- be COUNTED, or this reports "1 pairable" on a street where a scenario would open four
            -- conversations, and reads as "crowd cannot be paired".
            local pool, _minted, crowd = poolNearby(25.0, 0)
            local names = {}
            for i, p in ipairs(pool) do names[i] = p.name end
            _partyResult = ('%d named + %d crowd = up to %d pair(s)%s'):format(
                #pool, crowd, math.floor((#pool + crowd) / 2),
                #names > 0 and ('  --  ' .. table.concat(names, ', ')) or '')
            print('[NCN][gm] ' .. _partyResult)
        end
    end
    help('Counts who can be paired RIGHT NOW, without spending anything. NAMED is who Bodies.Nearby '
      .. 'hands back with an id; CROWD is the visible unnamed bodies, which a `pairs` scenario pairs '
      .. 'too -- it derives one id per body it actually needs, and this button derives none. So the '
      .. 'pair count is what a scenario would find. Crowd is bounded by the ray budget (16), and 2 '
      .. 'people make 1 conversation.')
    if _partyResult ~= '' then Ui.wrapped('  ', _partyResult) end
    if _askResult ~= '' then Ui.wrapped('  ', _askResult) end

    -- A PROMISE, MADE BY HAND (conversation-events.md §10.5 step 4): proves clock -> cue -> GM -> text
    -- before any conversation can create one.
    ImGui.Separator()
    ImGui.Text('  promises -- what comes due wakes the GM with a cue')
    if ImGui.Button('Test promise: they check in with V in 2 game-min') then
        _promiseResult = '...'
        _pending[#_pending + 1] = function()
            local body = _Bodies and _Bodies.LastAimed and _Bodies.LastAimed()
            if body == nil then _promiseResult = 'nobody looked at -- aim at an NPC first' return end
            if not (_Identity and _Identity.NpcId) then _promiseResult = 'Identity not injected' return end
            local okI, id = pcall(_Identity.NpcId, body)
            if not okI or type(id) ~= 'string' or id == '' then
                _promiseResult = 'could not read their id: ' .. tostring(id)
                return
            end
            local name = nameOr(id, body, id)
            local r = _NCN.PromiseAdd and _NCN.PromiseAdd({
                npcId = id, npcName = name, kind = 'reminder', by = 'npc', action = 'check in with V',
                time = 'in a few minutes', inSeconds = 120, source = 'debug' }) or nil
            if r == nil then _promiseResult = 'no NCN_PromiseAdd -- stale DLL, needs a restart'
            elseif r.ok then _promiseResult = ('stored %s for %s'):format(tostring(r.eventId), name)
            else _promiseResult = 'refused -- ' .. tostring(r.why) end
            print('[NCN][promise] test promise: ' .. _promiseResult)
        end
    end
    help('The NPC you last looked at promises to check in with V, due in 120 game seconds (about 15s). '
      .. 'The native tick fires it once and raises npc.promise_due itself; the GM decides whether they '
      .. 'text, call, or let it pass -- watch "last decision" above and [promise] in the log. '
      .. 'V must have their number for a text to land.')
    ImGui.SameLine()
    if ImGui.Button('List open promises') then
        _pending[#_pending + 1] = function()
            local rows = _NCN.PromisesList and _NCN.PromisesList() or nil
            if rows == nil then _promiseRows = { 'no NCN_PromisesList -- stale DLL, needs a restart' } return end
            local out = {}
            for _, r in ipairs(rows) do
                out[#out + 1] = ('%s  %s  %s by %s  due=%s  %s%s'):format(
                    tostring(r.eventId), tostring(r.npcName ~= '' and r.npcName or r.npcId), tostring(r.kind),
                    tostring(r.by), tostring(r.dueGts), tostring(r.state),
                    (r.fired ~= '' and ('  fired=' .. tostring(r.fired)) or ''))
            end
            if #out == 0 then out[1] = 'no open promises' end
            _promiseRows = out
        end
    end
    if _promiseResult ~= '' then Ui.wrapped('  ', _promiseResult) end
    for _, line in ipairs(_promiseRows or {}) do ImGui.Text('    ' .. line) end

    if _preview then
        ImGui.Separator()
        ImGui.Text('  digest as of ' .. _previewAt .. ':')
        for _, line in ipairs(_preview) do ImGui.Text('  ' .. line) end
    end
end

return Gm
