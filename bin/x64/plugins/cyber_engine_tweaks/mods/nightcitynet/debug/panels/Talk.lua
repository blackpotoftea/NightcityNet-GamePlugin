--[[
panels/Talk.lua -- fire a turn, see what the bridge sent, and watch a conversation end.

The three surfaces of one pipeline: what goes in, what the model was given, and what stops it.
]]

local Talk = {}

local _cfg = require('debug/Cfg')
local Ui = require('debug/Ui')
local S = Ui.S
local section = Ui.section
local help = Ui.help
local Bridge = require('debug/Bridge')
local _pending = Bridge.pending

local NCN = require('NCNNatives')
local Eid = require('identity/Eid')
local _ConversationEnd, _Bodies, _json, _runTurn
local _Reply
local _playerEcho   -- the DLL's flag, last read on the game thread

local _followEnabled  -- lazily loaded on first Draw
-- The bark mute, read natively on the GAME thread (queued from Draw) and drawn from this copy. Throttled on
-- time alone: a load empties the queue (Bridge.ResetLive), and a busy flag would then never clear.
local _bark, _barkAskedAt, _barkRead = nil, -1, false
local function askBark()
    if (os.clock() - _barkAskedAt) < 0.25 then return end
    _barkAskedAt = os.clock()
    _pending[#_pending + 1] = function()
        _barkRead = true
        local t, why = require('NCNNatives').BarkRead()
        if not t then print('[NCN][bark] panel read failed -- ' .. tostring(why)) end
        _bark = t
    end
end
local _ctxTable  = nil     -- last rebuilt context (decoded)
local _ctxTarget = nil     -- NPC handle captured at the last rebuild (for live activity)
local _ctxErr    = ''
local _testText  = ''      -- Test-turn input buffer
local _exchErr   = ''      -- why the last "make them talk" press did nothing
local _ohErr     = ''      -- why the last overhead press did nothing
-- Our bubbles still up, read natively on the GAME thread (queued from Draw) and drawn from this copy.
local _ohLive, _ohWhy, _ohAskedAt = nil, nil, -1
local function askOverheads()
    if (os.clock() - _ohAskedAt) < 0.25 then return end
    _ohAskedAt = os.clock()
    _pending[#_pending + 1] = function() _ohLive, _ohWhy = require('NCNNatives').ReadOverheads() end
end
-- The live exchange, the DLL's (Reply.Active is a native read): asked on the GAME thread, drawn from this copy.
local _exchLive, _exchAskedAt = nil, -1
local function askExchange()
    if (os.clock() - _exchAskedAt) < 0.25 then return end
    _exchAskedAt = os.clock()
    _pending[#_pending + 1] = function() _exchLive = _Reply.Active() end
end
-- Rebuild the context for the current look-at NPC (button-driven, not per-frame).
local function rebuildContext()
    _ctxErr  = ''
    _ctxTable = nil

    if not _Bodies then
        _ctxErr = 'bridge not initialised'
        return
    end

    local okT, target = pcall(function() return _Bodies.LookedAt() end)
    if not okT or not IsDefined(target) then
        _ctxErr = 'No NPC in look-at. Aim at an NPC and rebuild.'
        return
    end
    _ctxTarget = target   -- keep the handle so we can poll its live activity below

    -- 'debug', not 'text': this preview must PEEK a pending sleep/time-skip, never CONSUME it (it
    -- refreshes every tick; consuming would eat the scene break before the real turn fires).
    local okB, ctx, why = pcall(NCN.BuildContext, Eid.Of(target) or '', '', 'debug')
    if not okB or type(ctx) ~= 'string' then
        _ctxErr = 'the context build failed: ' .. tostring(okB and why or ctx)
        return
    end

    local okD, decoded = pcall(_json.decode, ctx)
    if okD and type(decoded) == 'table' then
        _ctxTable = decoded
    else
        _ctxErr = 'context JSON decode failed'
    end
end



--- OPEN AN NPC-TO-NPC EXCHANGE, from the panel. B is the aimed NPC, A is the nearest other person.
---
--- Runs on the game thread (queued into _pending), because every read here is game state.
---
--- THE IDS ARE DERIVED ONCE AND HANDED OVER: a body still streaming answers `anon_<eid>` and then
--- `stranger_<eid>` once its face reads. Reply threads what it is given through every beat, so both
--- speakers keep one id, one store and one voice for the whole exchange.
local function openExchange()
    _exchErr = ''
    if not (_Reply and _Bodies) then
        _exchErr = 'bridge not initialised'; print('[NCN][reply] ' .. _exchErr); return
    end

    local okT, b = pcall(function() return _Bodies.LookedAt() end)
    if not okT or not IsDefined(b) then
        _exchErr = 'aim at an NPC first'; print('[NCN][reply] ' .. _exchErr); return
    end
    local bId = NCN.NpcIdOf(b)

    -- `b` is excluded by the scan itself, so the nearest row IS somebody else. People first: they
    -- carry a name and an id already. Crowd bodies carry neither by design, so theirs is derived.
    -- los: `bodies` is the sight-filtered crowd, nil without rays.
    local okS, people, _cnt, bodies = pcall(_Bodies.Nearby, 15.0, 8, b, nil, true)
    local aBody, aId, aName
    if okS and type(people) == 'table' and people[1] then
        aBody, aId, aName = people[1].npc, people[1].npcId, people[1].name
    elseif okS and type(bodies) == 'table' and bodies[1] then
        aBody = bodies[1].npc
        aId   = NCN.NpcIdOf(aBody)
    end
    if not IsDefined(aBody) then
        _exchErr = 'nobody else within 15m'; print('[NCN][reply] ' .. _exchErr); return
    end

    local NCN = require('NCNNatives')
    local bName = NCN.NameOf(bId, b)
    if bName == '' then bName = bId end
    if not aName then
        aName = NCN.NameOf(aId, aBody)
        if aName == '' then aName = aId end
    end

    local ok, why = _Reply.Open({ body = aBody, npcId = aId, name = aName },
                                { body = b,     npcId = bId, name = bName },
                                '(something occurs to you about the two of you being here, and you '
                                .. 'say it to ' .. tostring(bName) .. ')')
    if not ok then
        _exchErr = tostring(why)
        print('[NCN][reply] could not open ' .. tostring(aId) .. ' -> ' .. tostring(bId)
              .. ': ' .. _exchErr)
    end
end

function Talk.Draw()
    -- =========================================================================================
    -- TALK — the thing you open this panel to do. Open by default.
    -- =========================================================================================
    if section('Talk to an NPC', 'Fire a real turn (LLM + TTS) without a keybind. Aim at an NPC first.', true) then
        ImGui.SetNextItemWidth(S(420))
        local t = ImGui.InputText('##ncn_testturn', _testText or '', 256)
        if type(t) == 'string' then _testText = t end
        ImGui.SameLine()
        if ImGui.Button('Send turn', 0, 0) then
            print('[NCN] Send turn clicked — text="' .. tostring(_testText) ..
                  '"  runTurn=' .. tostring(_runTurn ~= nil))
            local txt = _testText or ''
            _pending[#_pending + 1] = function()   -- the turn pipeline reads game state
                if _runTurn then _runTurn(txt) end
            end
            _testText = ''
        end

        -- MAKE TWO NPCs TALK TO EACH OTHER. B is who V is aiming at, A is the nearest other person.
        -- Deterministic and immediate: the game master can commission this too, but waiting on a 20s
        -- tick to find out whether a reply happens is not a way to test one.
        -- ITS OWN ROW, and the readout on the row BELOW it. The input box and `Send turn` already
        -- fill this line; hanging a long label and a status string off it ran both past the panel
        -- edge, so the button was there and unreachable.
        ImGui.Separator()
        if ImGui.Button('Make them talk', 0, 0) then
            _pending[#_pending + 1] = openExchange
        end
        if _Reply and _Reply.Active then
            -- tostring on every field: a readout must never be the thing that throws out of Draw.
            -- The panel test caught exactly that here, against a stub whose Active() answered a table
            -- with no members in it.
            askExchange()
            local a = _exchLive
            ImGui.Text('  ' .. (a and ('beat ' .. tostring(a.beat) .. ': ' .. tostring(a.a)
                                       .. ' <-> ' .. tostring(a.b))
                                  or (_exchErr ~= '' and _exchErr or 'idle')))
        end
        help('B is who V is aiming at, A is the nearest other person. A speaks, B answers on the '
             .. 'done edge, and it stops at conversation.npc_reply_max_beats.')

        if _followEnabled == nil then _followEnabled = _cfg.readFollowEnabled() end
        local nf = ImGui.Checkbox('Allow Follow / Join actions##ncn_follow', _followEnabled == true)
        if type(nf) == 'boolean' and nf ~= _followEnabled then
            _followEnabled = nf
            -- Both are natives, so both go to the game thread rather than run from Draw: live, then persisted.
            _pending[#_pending + 1] = function()
                require('NCNNatives').WriteFollowEnabled(nf)
                _cfg.writeFollowEnabled(nf)
            end
        end
        ImGui.SameLine()
        ImGui.Text('(also auto-skipped while the NPC is in a workspot)')

        -- THEIR OWN VANILLA BARKS, in the tiers the policy splits them into (carried is ALWAYS,
        -- conversation is while-talking). The counters are how you tell it is working without
        -- standing there listening: `dropped` climbing is the feature; `seen` climbing on its own
        -- only means the hook is installed and the world is talking.
        local TIERS = {
            { key = 'conversation', label = 'Silence the vanilla barks of whoever V is talking to' },
            { key = 'carried',      label = '...and of any carried companion, always (our name, our voice)' },
            { key = 'bystanders',   label = '...and of everyone nearby while a conversation is live' },
        }
        -- Native holds the tiers (config ui.bark_mute_*, applied by NCN_Configure); read on the game
        -- thread and drawn from the copy. A change applies live and is persisted to config.json.
        askBark()
        local b = _bark
        if b == nil then
            ImGui.Text(_barkRead and '  the native bark mute did not answer (old DLL?)' or '  reading...')
        else
            b.tiers = type(b.tiers) == 'table' and b.tiers or {}
            for _, t in ipairs(TIERS) do
                local was = b.tiers[t.key] == true
                local nb = ImGui.Checkbox(t.label .. '##ncn_barkmute_' .. t.key, was)
                if type(nb) == 'boolean' and nb ~= was then
                    local key = t.key   -- bind now: the closure would read the loop's last value
                    b.tiers[key] = nb
                    _pending[#_pending + 1] = function()
                        local ok, why = require('NCNNatives').BarkSetTier(key, nb)
                        if ok == nil then print('[NCN][bark] tier not set -- ' .. tostring(why)) end
                        _cfg.writeBarkMute(key, nb)
                    end
                end
            end
            -- `near` 0 with people around V means the ring's edges are not arriving; `seen` 0 after a
            -- while among crowds means the reds wrap is not compiled (redscript_rCURRENT.log).
            local live, expired = 0, 0
            for _, r in ipairs(b.rows or {}) do
                if r.expired then expired = expired + 1 else live = live + 1 end
            end
            ImGui.Text(string.format('  muted: %d (%d expired) | silenced bodies: %d | near: %d | greeting hook %d seen, %d dropped',
                                     live, expired, b.silenced or 0, b.near or 0,
                                     b.lookAt or 0, b.lookAtDropped or 0))
            for _, r in ipairs(b.rows or {}) do
                ImGui.Text(string.format('  %-22s %-10s muted %5.0fs   dropped %d%s',
                                         (r.name ~= '' and r.name) or r.key or '?',
                                         '(' .. tostring(r.eid) .. ')',
                                         r.held or 0, r.dropped or 0, r.expired and '  EXPIRED' or ''))
            end
            help('Greeting/bump/grunt lines aimed at V, dropped before the game ever queues them.')
            help('Promoted is always-on by design: that body has our name and voice, so a vanilla')
            help('  "hey" out of it is the wrong PERSON speaking, not just noise over a reply.')
            help('Not covered: NPC-to-NPC street chatter and vendor pitches (authored scenes, no hook).')
        end
    end

    -- =========================================================================================
    -- SUBTITLES — overhead status and the optional player-input echo.
    -- Closed by default: you set it once, not every session.
    -- =========================================================================================
    if section('Subtitles', 'NPC dialogue uses overhead bubbles; bodiless lines fall back to the HUD.') then
        local NCN = require('NCNNatives')
        -- Read on the game thread: this is onDraw.
        _pending[#_pending + 1] = function() _playerEcho = NCN.ReadPlayerEcho() end
        local playerEcho = _playerEcho
        if type(playerEcho) ~= 'boolean' then
            ImGui.Text('Player echo unreadable -- old DLL?')
        else
            ImGui.Text('NPC captions: overhead (phone/bodiless fallback: centre-screen)')
            local nextEcho = ImGui.Checkbox('Show V\'s typed/spoken input##ncn_playersubs', playerEcho)
            if type(nextEcho) == 'boolean' and nextEcho ~= playerEcho then
                _pending[#_pending + 1] = function()
                    _playerEcho = NCN.WritePlayerEcho(nextEcho)
                    _cfg.writeSubtitlePlayerInput(nextEcho)
                end
            end
            help('Off by default: the input box already shows typed text. Also controls mic transcripts.')
        end

        -- STILL UP, not "was said". Nothing in the game expires an overhead line, so the one failure
        -- this surface has that the banner does not is a bubble left parked over somebody's head --
        -- and the count is the only way to see it. Non-zero while nobody is talking is the bug.
        askOverheads()
        if _ohLive then
            ImGui.Text('  bubbles up: ' .. tostring(#_ohLive))
            if #_ohLive > 0 then
                ImGui.SameLine()
                if ImGui.Button('Take them down', 0, 0) then
                    _pending[#_pending + 1] = function()
                        local n, whyC = require('NCNNatives').ClearOverheads()
                        _ohErr = whyC and tostring(whyC) or ('took down ' .. tostring(n))
                    end
                end
            end
        else
            ImGui.Text('  bubbles up: unread -- ' .. tostring(_ohWhy or 'not asked yet'))
        end
        if _ohErr ~= '' then ImGui.Text('  ' .. _ohErr) end

        help('Draws within 30m and only as words when you are looking at them -- past 25m, or while')
        help('  you look elsewhere, the game collapses it to a bubble icon. That is vanilla behaviour.')
        help('Needs Settings > Subtitles > Overheads ON, or the line is dropped with no trace.')
        help('Our own lines come back on the subtitle board; the native reader counts them as ours.')
    end
end
-- Live conversations, read natively on the GAME thread (queued from Draw) and drawn from this copy.
local _convo, _convoAskedAt = nil, -1
local function askConversations()   -- time-throttled only, as askBark: a load empties the queue
    if (os.clock() - _convoAskedAt) < 0.25 or not _ConversationEnd then return end
    _convoAskedAt = os.clock()
    _pending[#_pending + 1] = function()
        local live, k = _ConversationEnd.Active(), _ConversationEnd.Knobs()
        _convo = (live and k) and { live = live, knobs = k } or nil
    end
end

function Talk.DrawConversations()
    -- This is how you WATCH an end fire: talk to someone, then walk away or go quiet, and see the row's
    -- idle climb and the row vanish.
    if section('Conversations (end detection)',
               'Who we are counted as mid-conversation with, and what will end it. ' ..
               'End = record the interaction + flush memory/fact consolidation.') then
        askConversations()
        local live = _convo and _convo.live or nil
        if live == nil then
            ImGui.Text('  the native conversation watch did not answer (old DLL?)')
        else
            -- The LIVE knobs, not the compiled defaults: these come from config.json.
            local k = _convo.knobs
            ImGui.Text(string.format('  config: follower %.0fs | leave %.0fm | sms %s | time skip %s',
                                     k.follower_idle_seconds, k.leave_metres,
                                     k.sms_idle_seconds > 0
                                         and string.format('%.0fs', k.sms_idle_seconds) or 'on close',
                                     k.end_on_time_skip and 'ends it' or 'ignored'))
            if #live == 0 then
                ImGui.Text('  (nobody -- start a turn with an NPC)')
            end
            for _, c in ipairs(live) do
                local ends
                if     c.kind == 'follower' then ends = string.format('silence (%.0fs)', k.follower_idle_seconds)
                elseif c.kind == 'phone'    then ends = 'hang-up'
                elseif c.kind == 'sms'      then
                    ends = k.sms_idle_seconds > 0
                           and string.format('closing the thread, or %.0fs quiet', k.sms_idle_seconds)
                           or  'closing the thread'
                else ends = string.format('walking apart (%.0fm)', k.leave_metres)
                end
                ImGui.Text(string.format('  %-22s %-9s quiet %5.1fs   ends on: %s',
                                         c.id, '[' .. c.kind .. ']', c.idle, ends))
            end
        end
        if ImGui.Button('End them all now', 0, 0) then
            _pending[#_pending + 1] = function()
                for _, c in ipairs((_ConversationEnd and _ConversationEnd.Active()) or {}) do
                    _ConversationEnd.End(c.id, 'debug button')
                end
            end
        end
        help('Fires the real end path -- counts the interaction and kicks off the background work.')
        Talk.DrawTimeSkip()
    end
end

-- Our narrative cut: the fade, the clock, V and V's party moved, the fade in.
local _cutWhy, _cut, _cutAskedAt = '', nil, -1
function Talk.DrawTimeSkip()
    if (os.clock() - _cutAskedAt) >= 0.25 then
        _cutAskedAt = os.clock()
        _pending[#_pending + 1] = function() _cut = require('NCNNatives').ReadTimeSkip() end
    end
    for _, w in ipairs({ 'here', 'outside' }) do
        if ImGui.Button('2 h later, ' .. w, 0, 0) then
            _pending[#_pending + 1] = function()
                -- The action itself, as the player or the game master will start it.
                local ok, why = require('npc/Actions').Apply('pass time', nil, { tail = '2 hours ' .. w })
                _cutWhy = ok and 'started' or tostring(why)
            end
        end
        ImGui.SameLine()
    end
    ImGui.NewLine()
    help("V's party comes along. Outside = the street V last stood on before going in.")
    if _cutWhy ~= '' then ImGui.TextWrapped('  ' .. _cutWhy) end
    if _cut then
        local last = _cut.last
        ImGui.Text(string.format('  cut: %s%s%s', tostring(_cut.phase),
                                 _cut.outside and string.format('  outside known %.0fs ago', _cut.outside.ageS or -1) or '  no outside yet',
                                 last and ('  last: ' .. (last.ok and 'ok' or 'FAILED') ..
                                           ((last.why or '') ~= '' and (' -- ' .. last.why) or '')) or ''))
    end
end
function Talk.DrawContext()

    if section('Context (what the bridge sends)',
               'The raw ctx table for the last Rebuild. Check here when the prompt has the wrong facts in it.') then
        -- Buttons ENQUEUE work; Tick executes it on the game thread next frame.
        if ImGui.Button('Rebuild context', 0, 0) then
            _pending[#_pending + 1] = rebuildContext
        end

        if _ctxErr ~= '' then
            ImGui.Text('  ' .. _ctxErr)
        elseif _ctxTable then
            local t2 = _ctxTable
            local tg = t2.target or {}
            local w  = t2.world  or {}
            ImGui.Text('  npcId:    ' .. tostring(t2.npcId or '?'))
            ImGui.Text('  target:   ' .. tostring(tg.name or '?') ..
                       '  ' .. tostring(tg.attitude or '?') ..
                       '  hp' .. tostring(tg.healthPct or '?') ..
                       '  ' .. tostring(tg.distanceM or '?') .. 'm')
            ImGui.Text('  combat:   ' .. tostring(tg.inCombat) ..
                       '   follower: ' .. tostring(tg.isFollower))
            ImGui.Text('  world:    ' .. tostring(w.timeOfDay or '?') .. ' ' ..
                       tostring(w.dayPart or '?') .. '  ·  ' .. tostring(w.location or '?'))
            -- `where`, not `place` (renamed 2026-08-04). Shows the RUNG and the IN/NEAR verdict too:
            -- this panel exists to catch the prompt having the wrong facts, and "which source
            -- answered" is the fact that goes wrong.
            local wh = w.where or {}
            ImGui.Text('  weather:  ' .. tostring(w.weather or '?') ..
                       '   place: ' .. tostring(wh.name or '-') ..
                       (wh.name and ((wh.inIt and ' (in)' or ' (near)') ..
                                     '  via ' .. tostring(wh.source or '?')) or ''))
            local nearby = t2.nearby or {}
            local names = {}
            for _, n in ipairs(nearby) do names[#names + 1] = tostring(n.name or '?') end
            ImGui.Text('  nearby:   ' .. tostring(#nearby) .. '  [' .. table.concat(names, ', ') .. ']')
            local pl = t2.player or {}
            ImGui.Text('  V activity: ' .. tostring(pl.activity or '?'))
            local q = t2.quest
            ImGui.TextWrapped('  quest:    ' .. tostring((q ~= nil and q ~= '') and q or '(none tracked)'))
        else
            ImGui.Text('  (aim at an NPC and press Rebuild context)')
        end
    end
end


function Talk.Init(d)
    _ConversationEnd, _Bodies, _json, _runTurn = d.ConversationEnd, require('identity/Bodies'), d.json, d.runTurn
    _Reply = d.Reply
end

return Talk
