--[[
debug/DebugMenu.lua — NightCityNet in-game diagnostics overlay (CET ImGui).

Scope: Status + Context + Event log. This is a PLUMBING inspector — it tells you
whether the DLL loaded, what the bridge is gathering, and how the event pipeline
fires. It is independent of the dialogue UI.

Wiring (done in init.lua):
  local DebugMenu = require('debug/DebugMenu')
  DebugMenu.Init({ NCN=NCN, json=json })
  -- in dispatchEvent(ev):        DebugMenu.PushEvent(ev)
  -- registerForEvent('onDraw',   DebugMenu.Draw)
  -- registerForEvent('onUpdate', function(dt) DebugMenu.Tick(dt) end)
  -- registerHotkey('ToggleDebug', ..., DebugMenu.Toggle)

THREADING (hard rule): CET's onDraw runs on the RENDER thread. Executing game
script functions there races the script VM and intermittently crashes with a
wild indirect call — five CTDs across 2026-06-09/10 were traced (minidumps) to
GetTweakDBFullDisplayName running per-frame from Draw. Therefore Draw renders
ONLY the _live cache and ImGui state; every game call (probes, rebuild, status,
quest/activity reads, turns) happens in Tick(), which init.lua runs in onUpdate
on the game thread. Button clicks enqueue work; Tick executes it next frame.
]]

local DebugMenu = {}

-- The menu's own infrastructure.
local Ui     = require('debug/Ui')      -- S / section / statusLine: render-only, no game calls
local Bridge = require('debug/Bridge')  -- the render/game thread seam. Read its header first.
local Probe  = require('debug/Probe')   -- the probe runner, exposed here for the console command
local Outfit = require('debug/Outfit')  -- the dress/undress console globals (no UI of its own)

local S, section, statusLine = Ui.S, Ui.section, Ui.statusLine
local _live, _pending = Bridge.live, Bridge.pending

-- The panels. Each owns its own state and helpers and takes the same deps table; none of them can
-- reach into another's. Order of appearance in the window is PANELS, below Init.
local Talk       = require('debug/panels/Talk')
local NpcControl = require('debug/panels/NpcControl')
local Anim       = require('debug/panels/Anim')
local Mind       = require('debug/panels/Mind')
local Facial     = require('debug/panels/Facial')
local Mic        = require('debug/panels/Mic')     -- stt.*: what listens, and the voice dip while it does
local Where      = require('debug/panels/Where')
local Schedule   = require('debug/panels/Schedule')
local Probes     = require('debug/panels/Probes')
local Phone      = require('debug/panels/Phone')
local CallPanel  = require('debug/panels/Call')
local Eyes       = require('debug/panels/Eyes')
local Johnny     = require('debug/panels/Johnny')  -- his own tab: our record, our effect palette
local Vision     = require('debug/panels/Vision')
local Gm         = require('debug/panels/Gm')
local Internals  = require('debug/panels/Internals')
local VBody      = require('debug/panels/VBody')   -- spawn a copy wearing the baked V-body look
local Vehicle    = require('debug/panels/Vehicle') -- every car and AV we spawn (av-flight.md)
local Performance = require('debug/panels/Performance') -- the frame budget's verdict; the table is the web pane's
-- The body panel's door onto the native body shape. The menu owns it: only the panel talks to it.
local BodyShape  = require('npc/BodyShape')

-- Re-exported for NPC-context code that reuses the POI lookup; the implementation is Probes'.
DebugMenu.PoiNearPos, DebugMenu.clusterPois = Probes.PoiNearPos, Probes.clusterPois

-- The shell uses no injected collaborator itself (the rescue button asks the DLL); deps are forwarded untouched.

-- UI state.
-- Visible by default: CET onDraw only runs while the overlay is open, and the
-- ToggleDebug hotkey only fires during gameplay (not with the overlay open), so
-- starting hidden would mean you'd never see the window. Start shown; the hotkey
-- (pressed during gameplay) hides/shows it for next time you open the overlay.
local _visible   = true
local _events    = {}     -- ring buffer of recent events {id,type,text}
local _maxEvents = 40

-- Bump on every Lua change that needs a CET "Reload all mods". Shown in the emotion header and
-- printed at load. Without it there is no way to tell a BROKEN build from a STALE one -- they look
-- identical from the couch, and several rounds were lost to exactly that ambiguity.
local BUILD = 'native8'

function DebugMenu.Init(deps)
    deps = deps or {}
    print('[NCN] DebugMenu loaded — build <' .. BUILD .. '>')
    deps.buildTag = BUILD       -- the Facial panel shows it, so a stale build is visible there too

    -- ONE deps table, fanned out unchanged. Each module picks the keys it needs and ignores the
    -- rest, so wiring a new collaborator stays a one-line change in init.lua and nothing here.
    for _, m in ipairs({ Bridge, Probe, Outfit, BodyShape,
                         Talk, NpcControl, Anim, Mind, Facial, Mic, Where, Schedule, Probes, Phone,
                         CallPanel, Eyes, Johnny, Vision, Gm, Internals, VBody, Vehicle, Performance }) do
        m.Init(deps)
    end
end


function DebugMenu.Toggle()
    _visible = not _visible
end

function DebugMenu.IsVisible()
    return _visible
end

-- Thread-seam entry points. init.lua still calls these on DebugMenu; the work is Bridge's.
function DebugMenu.Tick(delta)
    Bridge.Tick(delta, _visible)
    BodyShape.Tick(delta)
end
-- The half that must run WITHOUT a session -- RedFS builds its cache at the main menu, where Tick
-- above is gated off. Reads only; touches no game object. See Bridge.IdleTick.
function DebugMenu.IdleTick(delta)  Bridge.IdleTick(delta) end
function DebugMenu.ResetLive()
    Bridge.ResetLive()
    -- Bridge drops the queued closures; a panel whose note PROMISES one has to be told separately.
    pcall(function() if Vision.Reset then Vision.Reset() end end)
end

--- init.lua's session-end block reaches the panels through this one door. Any panel that grows
--- session-scoped state joins here, not in init.lua.
---
--- The studio's own ENTITIES are not this door's business: the DLL FORGETS them on the epoch rather
--- than undoing (holo-studio.md 2.3), because a dying world takes no engine calls. What panels own is their timers -- a fact poller that survives into the
--- next session logs three minutes of noise that looks like the new session's facts.
function DebugMenu.OnSessionEnd()
    pcall(function() if CallPanel.OnSessionEnd then CallPanel.OnSessionEnd() end end)
    pcall(function() if VBody.OnSessionEnd then VBody.OnSessionEnd() end end)
    pcall(function() if Vehicle.OnSessionEnd then Vehicle.OnSessionEnd() end end)
    BodyShape.OnSessionEnd()   -- plain Lua, forgets only: the native forgets on its own session edge
end
function DebugMenu.SetOverlayOpen(b)
    Bridge.SetOverlayOpen(b)
    BodyShape.SetOverlayOpen(b)
end
function DebugMenu.ClearProbeLog()  Probe.Clear() end

-- Per-clip audio cues: one row per spoken SENTENCE, which fills a 40-row buffer in two replies and
-- evicts the speak/action/error rows this log exists for. They are traced to the file instead.
local NOT_WORTH_A_ROW = { lineStart = true }

-- Called from init.lua's dispatchEvent for every event drained from PollEvents.
function DebugMenu.PushEvent(ev)
    if type(ev) ~= 'table' then return end
    if NOT_WORTH_A_ROW[ev.type or ''] then return end
    local text = ev.text or ev.action or ev.message or ev.fullText
    -- bg rows (background LLM calls) carry task/note, not a text field.
    if text == nil and ev.task ~= nil then
        text = tostring(ev.task) .. ': ' .. tostring(ev.note or '')
    end
    text = text or ''
    _events[#_events + 1] = {
        id   = ev.requestId,
        type = ev.type or '?',
        text = tostring(text),
    }
    while #_events > _maxEvents do
        table.remove(_events, 1)
    end
end

-- THE PANELS, in the order they appear in the window.
--
-- This list is what replaced the `_act` table. That table existed to buy upvalue headroom -- sixteen
-- captures folded into one -- because Draw was a single ~3000-line function and had crossed LuaJIT's
-- 120-upvalue ceiling, which made the whole mod fail to load with no usable error. Upvalues are
-- counted PER FUNCTION, so the fix was never fewer names: it was for the sections to stop sharing a
-- function. Adding a panel now costs this list one line and Draw nothing.
-- Which panels have already been reported as throwing, so the complaint is made once, not per frame.
local _panelFailed = {}

-- The three a session starts with, then every other section in alphabetical order of its header, so a
-- section is found by its name and not by remembering a grouping (2026-10-20). Every section re-reads the
-- look-at target itself, so the order is free to be this. A new panel goes in at its letter.
local PANELS = {
    Talk.Draw,                     -- Talk to an NPC (and Subtitles under it)
    NpcControl.Draw,               -- NPC target and party
    NpcControl.DrawActions,        -- NPC actions (by hand)
    -- A to Z from here, by the header each one draws first.
    Anim.Draw,                     -- Animations
    Schedule.Draw,                 -- Commute
    Talk.DrawContext,              -- Context
    Talk.DrawConversations,        -- Conversations
    Eyes.Draw,                     -- Eyes
    Facial.Draw,                   -- Facial testing
    NpcControl.DrawFollowers,      -- Followers
    Gm.Draw,                       -- Game master
    CallPanel.DrawStudio,          -- Holo studio
    Johnny.Draw,                   -- Johnny
    Mic.Draw,                      -- Microphone
    NpcControl.DrawMoney,          -- Money
    NpcControl.DrawArmory,         -- NPC armory
    NpcControl.DrawBody,           -- NPC body
    NpcControl.DrawCombat,         -- NPC combat readiness
    Mind.Draw,                     -- NPC mind
    Where.DrawLocator,             -- NPC world location
    Phone.Draw,                    -- NPC-to-NPC phone (and the SMS probes)
    Where.DrawPathing,             -- Pathing
    Performance.Draw,              -- Performance
    CallPanel.Draw,                -- Phone call
    Probes.DrawItemTransfer,       -- Probes: item transfer
    Probes.Draw,                   -- Probes: NPC & world
    Probes.DrawQuestFacts,         -- Probes: story & quest facts
    Where.DrawUnspawned,           -- Probes: where is an NPC while unspawned
    NpcControl.DrawRoles,          -- Roles
    Where.DrawCover,               -- Roof over V / NPC
    Internals.Draw,                -- Typed decisions, and the rest of the mod's internals
    VBody.Draw,                    -- V body
    CallPanel.DrawRide,            -- Vanilla holocall
    Vehicle.Draw,                  -- Vehicles
    NpcControl.DrawVfx,            -- VFX
    Vision.Draw,                   -- Vision
    Facial.DrawVoice,              -- Voice & lipsync
}

function DebugMenu.Draw()
    if not _visible then return end

    ImGui.SetNextWindowSize(S(760), S(680), ImGuiCond.FirstUseEver)
    -- BUILD tag: bump this whenever Lua changes so a reload can be confirmed at a glance.
    -- Bump this WITH the BUILD tag above on every Lua change: it is the only way to see, from
    -- inside the game, whether the file you just deployed is the file that is running.
    if ImGui.Begin('NightCityNet — Debug  [build: ' .. BUILD .. ']') then

        -- =========================================================================================
        -- STATUS — always visible. If the mod is not working at all, the answer is here, and you
        -- should not have to open anything to see it.
        -- =========================================================================================
        -- All values below come from the _live cache (refreshed in Tick on the game thread); Draw
        -- makes NO game calls. See the THREADING note in the file header.
        local status = _live.status
        statusLine('natives:  ', status ~= nil, 'NCN_* detected', 'NOT FOUND (DLL not loaded?)')

        if status then
            statusLine('brain:    ', status.loaded == true, 'loaded', 'NOT loaded')
            statusLine('llm key:  ', status.keyPresent == true, 'set', 'MISSING (set it on the web panel\'s keys screen)')
            ImGui.Text('  model:    ' .. tostring(status.llmModel or '?'))
            ImGui.Text('  tts:      ' .. tostring(status.ttsBackend or '?'))
            ImGui.Text('  active turns: ' .. tostring(status.activeTurns or 0))
            ImGui.Text('  data dir: ' .. tostring(status.dataDir or '?'))
        else
            ImGui.Text('  (GetStatus unavailable — DLL not loaded or pre-Configure)')
        end

        -- STUCK IN A MENU. Shown only when the game says so, at the top, unmissable: by then the
        -- player has no cursor and every hotkey refuses, and this panel is the only surface left.
        if _live.inMenu then
            ImGui.Separator()
            ImGui.TextWrapped('A menu/modal is open. If you did not open one, our text box stranded it.')
            ImGui.Text('  ' .. tostring(_live.inputDiag or ''))
            if ImGui.Button('Unstick UI (close our box, give the state back)', 0, 0) then
                _pending[#_pending + 1] = function()
                    -- Only ever gives back what WE pushed; reports "not ours" and changes nothing
                    -- when the menu really is the game's. Safe to press on a hunch.
                    local verdict, why = require('NCNNatives').UnstickInputBox()
                    print('[NCN] unstick: ' .. tostring(verdict or why))
                end
            end
        end

        -- The live readout, also always visible: what the game currently thinks is going on. This is
        -- the thing you actually glance at while playing, so it does not live behind a header.
        ImGui.Separator()
        ImGui.TextWrapped('quest:    ' ..
            tostring((_live.quest ~= '') and _live.quest or '(none / not retrieved)'))
        ImGui.Text('location: ' .. tostring(_live.loc))
        do
            if _live.npcState == 'stale' then
                ImGui.Text('NPC:      (NCNNatives.lua is STALE — full game restart needed)')
            elseif _live.npcState == 'none' then
                ImGui.Text('NPC:      (none tracked yet — look at an NPC in gameplay)')
            elseif _live.npcState == 'err' then
                ImGui.Text('NPC:      (ActivityOf error: ' .. tostring(_live.npcErr) .. ')')
            elseif _live.activity then
                local a = _live.activity
                -- OURS first, because ours is the one every other surface uses. The game's label is
                -- shown beneath it as a diagnostic, clearly attributed: it is shared across bodies and
                -- has been seen to change under a stable key, so seeing them side by side is the only
                -- way to tell a naming bug from the two simply disagreeing (which is normal).
                ImGui.Text('NPC:      ' .. (_live.ourName ~= '' and _live.ourName or '(unnamed)')
                           .. (_live.ourNameSrc ~= '' and ('  [' .. _live.ourNameSrc .. ']') or '')
                           .. ' -> ' .. tostring(a.summary or '?'))
                ImGui.Text('  game:   "' .. tostring(_live.npcName) .. '"   no-fallback: "'
                           .. tostring(_live.npcNameNoFallback or '') .. '"'
                           .. ((_live.npcNameNoFallback or '') == ''
                               and '  <- empty = the engine never named this body' or ''))
                local flags = {}
                if a.inWorkspot  then flags[#flags+1] = a.workspotExiting and 'workspot(exiting)' or 'workspot' end
                if a.inVehicle   then flags[#flags+1] = 'vehicle' end
                if a.inCombat    then flags[#flags+1] = 'combat' end
                if a.dead        then flags[#flags+1] = 'dead' end
                if a.defeated    then flags[#flags+1] = 'defeated' end
                if a.unconscious then flags[#flags+1] = 'unconscious' end
                if (a.aiCommandCount or 0) > 0 then flags[#flags+1] = 'aiCmds=' .. tostring(a.aiCommandCount) end
                local extra = ''
                if a.workspotId   then extra = extra .. '  workspotId=' .. tostring(a.workspotId) end
                if a.workspotAnim then extra = extra .. '  anim=' .. tostring(a.workspotAnim) end
                if a.workspotTags and #a.workspotTags > 0 then
                    extra = extra .. '  tags=[' .. table.concat(a.workspotTags, ',') .. ']'
                end
                ImGui.Text('  flags:  [' .. table.concat(flags, ', ') .. ']' .. extra)
            end
        end

        ImGui.Separator()

        -- ONE PANEL MUST NOT TAKE THE WINDOW DOWN WITH IT. Unguarded, a throw in any panel skipped
        -- every panel below it AND the ImGui.End() at the bottom -- so the whole NightCityNet window
        -- silently vanished while every other mod's overlay kept working, with nothing naming the
        -- culprit. Same rule, and the same reason, as init.lua's step() guard on onUpdate.
        --
        -- Said ONCE per panel: a panel that throws throws every frame, and repeating it would bury
        -- the line you need under thousands of copies. Said again when it recovers.
        -- WHAT THIS GUARD DOES NOT DO. A panel that throws between `PushItemWidth`/`TreeNode`/
        -- `BeginCombo` and its matching pop leaves that state pushed, and catching the error does not
        -- unwind it -- ImGui's stacks are not ours to repair. So the window below a throwing panel
        -- may render wrong even though it renders. It is still far better than the alternative (the
        -- whole window vanishing with nothing named), but the message must not overclaim.
        for i, drawPanel in ipairs(PANELS) do
            local ok, err = pcall(drawPanel)
            if not ok and not _panelFailed[i] then
                _panelFailed[i] = true
                print(('[NCN][panel] panel #%d threw and was SKIPPED -- later panels still draw, but '
                       .. 'any ImGui state it had pushed is stranded, so the window below it may '
                       .. 'render oddly until this is fixed: %s'):format(i, tostring(err)))
            elseif ok and _panelFailed[i] then
                _panelFailed[i] = nil
                print(('[NCN][panel] panel #%d is drawing again.'):format(i))
            end
        end




        -- =========================================================================================
        -- EVENT LOG — what the DLL has emitted back to the bridge this session.
        -- =========================================================================================
        if section('Event log (' .. tostring(#_events) .. ')',
                   'Everything the DLL has pushed back to the bridge (speak, action, error). Newest first.') then
            if ImGui.Button('Clear##events', 0, 0) then _events = {} end
            for i = #_events, 1, -1 do
                local e = _events[i]
                local txt = e.text or ''
                if #txt > 56 then txt = txt:sub(1, 56) .. '…' end
                local line = '  #' .. tostring(e.id) .. '  ' .. tostring(e.type)
                if txt ~= '' then line = line .. '   ' .. txt end
                ImGui.Text(line)
            end
        end
    end
    ImGui.End()
end

return DebugMenu
