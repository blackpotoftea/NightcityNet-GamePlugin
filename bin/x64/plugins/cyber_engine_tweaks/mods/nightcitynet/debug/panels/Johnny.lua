--[[
panels/Johnny.lua -- the one NPC that needs a workbench of his own.

WHY ITS OWN TAB, when the rule is that new debug UI joins an existing panel. Johnny is not a case of
the NPC machinery, he is an exception to it: the only body in the game with senses and a gaze that
the engine refuses to draw, so we ship our own record (Character.ncn_johnny, baked by
tools/make_johnny_npc.py) and our own effect palette to put the apparition back on top. None of that
generalises to anybody else, and filing it under Where/NpcControl would put fifteen Johnny-only
buttons in front of everyone looking for a crowd extra.

Read docs/design/johnny-apparition.md first -- it holds the palette, CDPR's own effect bindings, and
what is still unmeasured.

THE POINT OF THIS PANEL is that effects apply to a LIVE body: spawn once, then flip through the
palette on the man standing in front of you. Every open question in that doc's S6 -- which effect
reads as "arriving", whether three idles are worth three rows -- is answerable here without a restart.

GAME THREAD: every button defers through Bridge's _pending drain. Draw makes no engine calls.
]]

local Johnny = {}

local Ui = require('debug/Ui')
local S = Ui.S
local section = Ui.section
local help = Ui.help
local tip = Ui.tip
local Bridge = require('debug/Bridge')
local _pending = Bridge.pending
local NCN = require('NCNNatives')   -- AmbientInfo, and his effect palette (the DLL's BodyEffects)

local _AIControl

-- The spawn key. Everything about Johnny keys on the voiceTag, not an EntityID -- a fresh copy IS
-- "johnny" to voice, memory and AI (identity/Eid, [[npcid-is-four-keys]]).
local KEY = 'johnny'

-- OURS, not Character.Silverhand. Silverhand is the only Johnny with senses, gaze and target
-- tracking, but johnny_ep1.ent gates him behind a gamePhantomEntityComponent whose
-- phantomVisibleStates are { RootMotion, Workspot } -- under a walk order he is a real puppet the
-- engine declines to draw. ncn_johnny.ent is that template with the one component deleted.
-- Editable, because A/B against Character.Silverhand is how the gate was found.
local _record = 'Character.ncn_johnny'
-- `_look`, not `_appear`: his `appear` slot is an EFFECT. Two different things one letter apart is the
-- drift this repo keeps paying for.
--
-- silverhand_default is the template's own `defaultAppearance` and what CDPR's 648 placements mostly
-- carry; silverhand_riot__no_glasses is the q115/q307 scene look, kept here as the obvious A/B.
local _look = 'silverhand_default'

-- Cached: `Draw` is the render thread and may not call the game. Refreshed via Bridge.pending.
-- Above Draw, or the writes below compile as a global.
local _ambient      = { fidelity = 'low', witnesses = {}, hidden = {} }
local _ambientAsked = false

-- His palette and slots, read off the DLL on the game thread (refreshFx) and only drawn from Draw. The
-- label carries the duration because picking a LOOP as a transition would shimmer forever after the spawn.
local _fx = { list = {}, names = {}, labels = {}, appear = 1, vanish = 1, running = 0, asked = false }

-- GAME THREAD: a native call, so only from a _pending closure.
local function refreshFx()
    local t, why = NCN.BodyEffects()
    if not t then print('[NCN][johnnyfx] palette unreadable: ' .. tostring(why)); return end
    local list, names, labels = t.johnny or {}, {}, {}
    for i, e in ipairs(list) do
        names[i]  = e.name
        labels[i] = ('%s  [%s]'):format(e.name, e.loop and 'LOOPS' or ('%.2fs'):format(e.secs))
    end
    -- 1-based, the way the rest of this codebase indexes; ImGui.Combo is 0-based and converted at the call.
    local function indexOf(name)
        for i, n in ipairs(names) do if n == name then return i end end
        return 1
    end
    _fx = { list = list, names = names, labels = labels, appear = indexOf(t.appear), vanish = indexOf(t.vanish),
            running = tonumber(t.running) or 0, asked = true }
end

-- GAME THREAD. Held until released for a loop; a one-shot ends itself.
local function play(ent, name)
    local ok, why = NCN.BodyEffect(ent, name, -1)
    if not ok then print('[NCN][johnnyfx] ' .. tostring(name) .. ' refused: ' .. tostring(why)) end
    refreshFx()
end

--- Is there a copy filed under his key, as Bridge sampled it on the game thread -- so Draw may call it.
local function haveBody() return Bridge.live.held[KEY] == true end

--- The spawned copy, or nil. GAME CALL -- only ever from inside a _pending closure, never from Draw,
--- which runs on the render thread (hazard 4).
---
--- Asked of AIControl rather than remembered here: a panel-local handle is the trap identity/Bodies
--- exists to close, and AIControl already owns the registry.
local function body()
    local id = _AIControl and _AIControl.GetCopyId and _AIControl.GetCopyId(KEY)
    if not id then return nil end
    local ent
    pcall(function() ent = Game.FindEntityByID(id) end)
    if not IsDefined(ent) then return nil end
    return ent
end

function Johnny.Draw()
    if not section('Johnny', 'spawn our un-gated Johnny, then apply his apparition effects live') then
        return
    end

    -- ---------------------------------------------------------------------------------- the body
    -- What he is taking in, true with no body summoned. The list is read-only (unwitnessed.json);
    -- the fidelity toggle is session-only, so the file stays the persistent home.
    do
        -- Ask once. An append is not a game call; without it the tab reads "nobody" until refresh.
        if not _ambientAsked then
            _ambientAsked = true
            _pending[#_pending + 1] = function() _ambient = NCN.AmbientInfo() end
        end
        local info = _ambient
        if #info.witnesses == 0 then
            ImGui.Text('ambient: nobody -- `ambient` in data/unwitnessed.json is empty')
        else
            for _, w in ipairs(info.witnesses) do
                ImGui.Text(('  %-20s %4d rows  %4d pending  %3d memories')
                           :format(w.name ~= '' and w.name or w.npcId,
                                   w.events, w.pending, w.memories))
            end

            -- Read back from the native, not held locally: config-apply changes it underneath us.
            local isHigh = (info.fidelity == 'high')
            -- select(1): Checkbox returns a tuple and the value is the first.
            local want = select(1, ImGui.Checkbox('high fidelity (verbatim, per turn)##ncn_jfid',
                                                  isHigh))
            if want ~= isHigh then
                _pending[#_pending + 1] = function()
                    NCN.SetAmbientFidelity(want and 'high' or 'low')
                    _ambient = NCN.AmbientInfo()   -- read it back; the native is the authority
                end
            end
        end
        -- WHO MAY SEE HIM. The one place that tells a loaded exception from a misspelled id, which
        -- is otherwise silent all the way to "why did Alt not react".
        for id, who in pairs(info.hidden or {}) do
            if #who == 0 then
                ImGui.Text(('  %-20s unwitnessed -- NOBODY may perceive them'):format(id))
            else
                ImGui.Text(('  %-20s unwitnessed -- seen only by %s')
                           :format(id, table.concat(who, ', ')))
            end
        end

        if ImGui.Button('refresh##ncn_jambient', S(120), 0) then
            _pending[#_pending + 1] = function() _ambient = NCN.AmbientInfo() end
        end
        help('low = one summary per conversation, written when it ends. high = the verbatim pair '
             .. 'every witness gets, per turn, with facts and affect.')
        tip('THE CHECKBOX IS THIS SESSION ONLY. data/unwitnessed.json -> ambient_fidelity is the',
            'persistent value, and applying config in the web panel re-reads it and overwrites',
            'whatever you set here. That is deliberate: one home for the fact, one knob for A/B.')
        tip('PENDING is the number to watch. It is what the consolidation quota counts',
            '(memory.consolidate_ambient_every), and the right quota is a measurement rather than',
            'an argument -- play, watch how fast it climbs, then set it.',
            '',
            'Rows only become recallable once they consolidate: Recall reads the memories table and',
            'never raw events. So `pending` sitting high forever means he is accumulating things he',
            'can never actually remember.')
        ImGui.Separator()
    end

    ImGui.SetNextItemWidth(S(360))
    -- InputText RETURNS A TUPLE and the text is the FIRST; taking the second turns the field into a
    -- boolean, which is this codebase's own history (cet-imgui-returns-tuples).
    local rv = ImGui.InputText('record##ncn_jrec', _record, 128)
    if type(rv) == 'string' then _record = rv end
    ImGui.SetNextItemWidth(S(360))
    local av = ImGui.InputText('appearance##ncn_japp', _look, 128)
    if type(av) == 'string' then _look = av end

    -- THE ONE THAT MATCHES THE FICTION: npc/Johnny picks a seat facing V or a standing spot near
    -- them, spawns him already turned toward V and already in a pose, and arms the leash. The old
    -- button below is kept for A/B -- it is the raw spawn, and what it looks like (a follower
    -- wandering with his back to you) is the reason this one exists.
    if ImGui.Button('Summon Johnny (posed, facing V)', S(240), 0) then
        _pending[#_pending + 1] = function()
            local ok, why = require('npc/Johnny').Summon()
            if not ok then print('[NCN][johnny] summon refused: ' .. tostring(why)) end
        end
    end
    -- HIS NAME CONJURES HIM (johnny-conjure.md §3.4): config.json ui.johnny_appears_when_named, saved.
    local JohnnyNpc = require('npc/Johnny')
    local conjureOn = JohnnyNpc.ConjureOn()
    local wantConjure = select(1, ImGui.Checkbox('appears when addressed ("Johnny, ...")##ncn_jconjure', conjureOn))
    if wantConjure ~= conjureOn then
        _pending[#_pending + 1] = function()
            JohnnyNpc.SetConjure(wantConjure)
            local ok, err = require('debug/Cfg').set('ui.johnny_appears_when_named', wantConjure)
            if not ok then print('[NCN][johnny] switch applied, not saved: ' .. tostring(err)) end
        end
    end
    help('Saved (ui.johnny_appears_when_named). Off, his name never brings him; the TalkJohnny keys still do. '
         .. 'Gated on q101_done (the heist is over). A bare "hey" never reaches him.')
    ImGui.SameLine()
    if ImGui.Button('Dismiss##ncn_jdismiss', S(120), 0) then
        _pending[#_pending + 1] = function() require('npc/Johnny').Dismiss('panel') end
    end
    help('Seat facing V if one is within 12m, else standing 2-3m off inside a 55 deg arc.')
    tip('He never walks and never follows. Walk 13m away and he is dismissed; the spawn edge is 10m',
        'and the gap between them is what stops him blinking at the boundary.',
        '',
        'Talk to him, or walk round behind him, and he glitches round to face you -- that rides the',
        'turn triggers every NPC already has (submit, and the proximity ring), branching at the',
        '`our-anim` refusal in Facing.FaceTarget.')

    -- ONE BUTTON, because a "Shotgun" one could never differ from it. `want` is a PREFERENCE moved to
    -- the front of the boarding order, and seat_front_right is already first in it -- so both logged
    -- `enter: seat_front_right` in the same car, and both fell back the same way when it was taken.
    -- Measured 2026-08-31 15:17. A control that cannot produce a second outcome teaches the wrong
    -- thing about the API it fronts.
    if ImGui.Button('Summon into a car seat', S(240), 0) then
        _pending[#_pending + 1] = function()
            local ok, why = require('npc/Johnny').SummonToCar()
            if not ok then print('[NCN][johnny] car summon refused: ' .. tostring(why)) end
        end
    end
    help('The car V is in, else the nearest within 12m. No walk to the door -- an instant mount.')
    tip('His seat stays available to real NPCs: PickSeat treats a seat held by something that is not',
        'a person as free -- but only once nothing real is, so a free seat never evicts him. He is',
        'dismissed rather than shuffled when somebody does take it.',
        '',
        'He never reserves, so the game\'s own AI cannot end up queueing behind him. The leash is off',
        'while he and V share a car: a mounted body\'s position lags the vehicle at speed and would',
        'otherwise read as 20m at the first corner.')
    ImGui.Separator()

    if ImGui.Button('Raw spawn near V (follows)', S(240), 0)
       and _AIControl and _AIControl.SpawnCopyNearV then
        local rec, app = _record, _look
        _pending[#_pending + 1] = function()
            -- THE SPEC TRAVELS WITH THE REQUEST: the panel's own record and look, over his sheet's.
            --
            -- onSpawned, NOT after the call: CreateEntity is asynchronous and the body streams in
            -- over the following moments, so firing the appear effect here would aim it at nothing.
            _AIControl.SpawnCopyNearV(KEY, {
                spec = { record = rec, appearance = app },
                onSpawned = function(ent)
                    if IsDefined(ent) then
                        -- NOT A PERSON IN THE SCAN. He is an engram in V's head, so no other NPC may
                        -- have him in their nearby list, target him, or be handed his name --
                        -- Bodies.Nearby drops a marked body before `candidates`, which closes all
                        -- ~20 consumers of that scan at once. docs/design/johnny-presence.md §3a.1.
                        --
                        -- BOOLEAN, NEVER THE NAME FORM. `IgnoreBody(ent, true, 'johnny')` makes
                        -- StandsFor resolve, which nulls his npcId in AnimLibrary.actorOf -- so his
                        -- own events lose their `actor` key, he gets no memory of what he did, and
                        -- bystanders get one reading "johnny started smoking." Inverted, and silent.
                        -- BOUND AND SAID. An unmarked Johnny is a full person to every consumer of
                        -- the scan -- named, targetable, remembered -- and the two ways this can
                        -- fail are both silent. A swallowed result here reads exactly like success.
                        local okM, marked, whyM = pcall(function()
                            return require('NCNNatives').IgnoreBody(ent, true)
                        end)
                        if not okM or marked ~= true then
                            print('[NCN][johnny] NOT HIDDEN from the scan: '
                                  .. tostring(okM and whyM or marked)
                                  .. ' -- other NPCs will see, name and target him.')
                        end
                        play(ent, NCN.JohnnyFx('appear'))
                    end
                    return true
                end,
            })
        end
    end
    ImGui.SameLine()
    if ImGui.Button('Unsummon##ncn_junsummon', S(120), 0) then
        _pending[#_pending + 1] = function()
            -- BREAK BEFORE DELETE. A loop filed against a body that is about to stop existing has no
            -- handle left to reach it with, and entity ids repeat across saves -- so the shimmer
            -- lands on whoever inherits the id.
            local ent = body()
            if ent then
                NCN.BodyEffectStop(ent)
                -- Unmark before the delete, while the handle still resolves. A LEFT-BEHIND ENTRY IS
                -- NOT A LEAK, IT IS A HIDDEN STRANGER: the key is an entity-id hash and ids repeat
                -- across saves, so whoever inherits it becomes invisible to every scan in the mod.
                -- Not the last strap either -- NCN.ForgetHiddenMarks clears the table on the
                -- session edge, which is what covers the path where this button is never pressed.
                local okU, unmarked = pcall(function()
                    return require('NCNNatives').IgnoreBody(ent, false)
                end)
                if not okU or unmarked ~= true then
                    print('[NCN][johnny] could not clear the not-a-person mark before deleting the '
                          .. 'body -- the session-edge clear will catch it.')
                end
                -- The vanish effect goes out BEFORE the delete and is not waited on: the unsummon
                -- already holds the body for 0.30s behind its glitch, which is longer than
                -- johnny_teleport_start's authored 0.17s.
                play(ent, NCN.JohnnyFx('vanish'))
            end
            NCN.UnsummonCopy(KEY)
        end
    end
    help('Spawn: ~2 m in front of V, transient (gone on save/load), "johnny" to voice/memory/AI.')
    tip('Character.ncn_johnny is Character.Silverhand with the gamePhantomEntityComponent deleted',
        '(tools/make_johnny_npc.py -> archive/pc/mod/ncn_johnny.archive, record in',
        'r6/tweaks/ncn_johnny.yaml). Type Character.Silverhand into the record box to see the gate:',
        'the same body, the same appearance, spawned and following and never once rendered.',
        '',
        'Blank the appearance to let the record choose. The log names both on every spawn.')

    -- --------------------------------------------------------------------------------- the effects
    ImGui.Separator()
    if not _fx.asked then
        _fx.asked = true
        _pending[#_pending + 1] = refreshFx
    end
    ImGui.Text(haveBody() and ('body: spawned   effects held (every body): ' .. tostring(_fx.running))
                           or 'body: none -- spawn him first')
    ImGui.SameLine()
    if ImGui.Button('refresh##ncn_jfxrefresh', S(80), 0) then _pending[#_pending + 1] = refreshFx end

    -- ---- THE TWO TRANSITION SLOTS -------------------------------------------------------------
    -- One pair for the whole mod, held by the DLL, so what is picked here is what an arrival plays. Fire
    -- buttons beside each: "which of these reads as arriving" is only answered by watching them back to back.
    for _, slot in ipairs({ { key = 'appear', label = 'appear', id = 'app' },
                            { key = 'vanish', label = 'disappear', id = 'van' } }) do
        ImGui.SetNextItemWidth(S(300))
        -- Combo RETURNS A TUPLE and the INDEX is first; reading the second turns this into a boolean and
        -- takes out every panel drawn after it (cet-imgui-returns-tuples).
        local pick = ImGui.Combo(slot.label .. '##ncn_j' .. slot.id, _fx[slot.key] - 1, _fx.labels, #_fx.labels)
        if type(pick) == 'number' and (pick + 1) ~= _fx[slot.key] and _fx.names[pick + 1] then
            _fx[slot.key] = pick + 1
            local key, nm = slot.key, _fx.names[pick + 1]
            _pending[#_pending + 1] = function()
                if not NCN.SetJohnnyFx(key, nm) then print('[NCN][johnnyfx] ' .. key .. ' not set to ' .. nm) end
                refreshFx()
            end
        end
        ImGui.SameLine()
        if ImGui.Button('fire##ncn_jfire' .. slot.id, S(60), 0) then
            local nm = _fx.names[_fx[slot.key]]
            _pending[#_pending + 1] = function()
                local ent = body()
                if ent and nm then play(ent, nm) end
            end
        end
    end
    help('appear / disappear: what the spawn and unsummon paths will play. [LOOPS] never ends by')
    help('  itself -- picking one as a transition leaves him shimmering until Break every loop.')

    if ImGui.Button('Break every loop on him##ncn_jbreakall', S(240), 0) then
        _pending[#_pending + 1] = function()
            local ent = body()
            if ent then NCN.BodyEffectStop(ent) end
            refreshFx()
        end
    end
    help('Play fires the effect on the standing body -- no respawn, nothing rebuilt.')
    tip('A LOOP HAS NO HANDLE once it is running: the engine offers no way to list what is playing,',
        'so the only record is the DLL\'s. Break it here, on unsummon, or at shutdown -- otherwise Johnny',
        'shimmers until he despawns.',
        '',
        'One-shots need no Break; they end themselves. The idles are self-paced (a 15.2s emitter',
        'with a loop marker and six scattered audio glitches), so there is nothing to tick.')

    -- ONE ROW PER EFFECT, grouped by the role CDPR gave it. `Break` only where it can do something.
    local shown = nil
    for _, e in ipairs(_fx.list) do
        if e.role ~= shown then
            shown = e.role
            ImGui.Text(('-- %s'):format(tostring(e.role)))
        end
        if ImGui.Button('Play##ncn_jfx_' .. e.name, S(60), 0) then
            local nm = e.name
            _pending[#_pending + 1] = function()
                local ent = body()
                if not ent then print('[NCN][johnnyfx] no Johnny in the world'); return end
                play(ent, nm)
            end
        end
        ImGui.SameLine()
        if e.loop then
            if ImGui.Button('Break##ncn_jfxs_' .. e.name, S(60), 0) then
                local nm = e.name
                _pending[#_pending + 1] = function()
                    local ent = body()
                    if not ent then return end
                    NCN.BodyEffectStop(ent, nm)
                    refreshFx()
                end
            end
        else
            ImGui.Dummy(S(60), 1)
        end
        ImGui.SameLine()
        ImGui.Text(('%-38s %s%s'):format(e.name,
                   e.loop and 'loops' or ((e.secs > 0) and ('%.2fs'):format(e.secs) or 'one-shot'),
                   (e.note and e.note ~= '') and ('   -- ' .. e.note) or ''))
    end
end

function Johnny.Init(d)
    _AIControl = d.AIControl
end

return Johnny
