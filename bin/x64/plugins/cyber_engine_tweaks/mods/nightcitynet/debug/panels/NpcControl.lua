--[[
panels/NpcControl.lua -- every action the LLM can take, fired by hand at the NPC you are aiming at.

These are not second copies of the behaviours. Each button calls _applyAction, the SAME path the
model's [ACTION: ...] tag takes -- same guards, same workspot check. A button that re-implemented
Follow would be a second copy of the judgement, and this codebase has been bitten by exactly that
four times. Money and VFX live here for the same reason: they act on the same target.
]]

local NpcControl = {}

local Ui = require('debug/Ui')
local S = Ui.S
local section = Ui.section
local help = Ui.help
local Bridge = require('debug/Bridge')
local _live = Bridge.live
local _pending = Bridge.pending
local Probe = require('debug/Probe')
local runProbe = Probe.Run
local Party = require('npc/Party')
local _cfg = require('debug/Cfg')
-- The DLL's `down` settings, read on the game thread; the why when they would not read.
local _downCfg, _downCfgWhy, _downCfgAsked, _downCfgAt = nil, nil, false, -math.huge
-- The DLL's spacing table (profiles and pin), read the same way.
local _spTab, _spWhy, _spAsked, _spAt = nil, nil, false, -math.huge
local _spLast   -- NCN.ReadFollowProfile's answer, read with the table on the game thread
-- Direct, not through _AIControl's re-export table: the facing knobs are session probes AIControl
-- has no reason to carry, and Facing reaches nothing that reaches back to a panel.
local Facing = require('npc/Facing')
-- The step-distance knob: the DLL's (NCN.WriteStepDistance), mirrored here because Draw is the RENDER thread.
-- One write queued at a time, carrying the latest value: a drag must not leave a backlog of closures.
local _stepM, _stepWant, _stepQueued = 0.33, nil, false
local _face, _faceAsked, _faceWhy = nil, false, nil   -- the DLL's body turn settings {deadband, step}, read off the draw
local LookPickLog = require('debug/LookPickLog')   -- same reason: its body registers a Lifecycle callback

local _AIControl, _Bodies, _applyAction
local _pinsText, _pinsAsked   -- the pin list and when it was last asked, off the render thread
local _ActionArgs, _NCN   -- phase two: fire a resolution by hand, and see whether one came back
local _liftClicked        -- the lift switch as clicked, until the write lands; nil = show the sample
-- One implementation, two callers -- the web route calls these too. This panel is not the owner.
local _Verbs = require('npc/RosterVerbs')

-- A verb answers (ok, said) so the web caller can report it; here `said` is the log line.
local function sayVerb(_, said) print('[NCN] ' .. tostring(said)) end

-- THE GO/NO-GO FOR THE LIFT RIDE, and it is deliberately not part of the feature. Every elevator
-- mount rests on constructing three RTTI types no script in the game constructs -- the game does it
-- from a native quest node -- so "can CET build the request at all" is a question worth answering
-- before a behaviour is switched on and its silence read as a broken mod.
--
-- READS AND BUILDS ONLY. Nothing is mounted, nobody is touched, and it is safe to press anywhere.
-- Queued through _pending like every other button: Draw is the render thread.
local function runLiftProbe()
    local out = {}
    local function try(name, fn)
        local ok, v = pcall(fn)
        out[#out + 1] = ('  %-22s %s'):format(name, ok and (v ~= nil and 'OK' or 'nil -- ctor returned nothing')
                                                       or ('FAILED: ' .. tostring(v)))
        return ok and v or nil
    end
    print('[NCN][lift] probe: can we build a mount request?')
    local info = try('MountingInfo',    function() return MountingInfo.new() end)
    local slot = try('MountingSlotId',  function() return MountingSlotId.new() end)
    local req  = try('MountingRequest', function() return MountingRequest.new() end)
    try('UnmountingRequest', function() return UnmountingRequest.new() end)
    try('GetMountingFacility', function() return Game.GetMountingFacility() end)

    -- THE ASSIGNMENTS, NOT JUST THE CONSTRUCTORS. A CET struct can construct and still refuse a
    -- field write, which would fail at the exact line the real mount fails on and nowhere earlier.
    if info and slot then
        try('info.slotId = slot', function() info.slotId = slot; return true end)
    end
    if req and info then
        try('req.lowLevelMountingInfo', function() req.lowLevelMountingInfo = info; return true end)
        try('req.preservePosition',     function() req.preservePositionAfterMounting = true; return true end)
    end
    for _, line in ipairs(out) do print(line) end
    print('[NCN][lift] probe done. Every line OK = the design is buildable as written.')
end

-- The sticky last-aimed body (aim-native.md §2b), sticky so aiming then opening the menu works.
-- GAME THREAD ONLY -- inside a queued closure. Draw reads aimedRow() instead.
local function lookAtNpc()
    return _Bodies and _Bodies.LastAimed
           and _Bodies.LastAimed() or nil
end

-- Who the tab names, as Bridge sampled it on the game thread: {eid, epoch, following} | nil.
local function aimedRow() return _live.aimed end

-- That row's body, resolved where the queued action runs; said when they have gone since the click.
local function bodyOf(a)
    local b = _Bodies.OfAimed(a)
    if not b then print('[NCN] the NPC the panel named is gone (' .. tostring(a and a.eid) .. ')') end
    return b
end

-- The carried owner of the row's body, as Bridge sampled it on the game thread -- Draw-safe.
local function carriedOf(a) return a and a.owner or nil end

-- Said by every section that needs a target and has none, so the answer is the same everywhere.
local function noTarget()
    ImGui.Text('No NPC in the look-at cone. Press "Why no target?" on the NPC target section --')
    ImGui.Text('it prints every person in range with the exact gate that rejected them.')
end

local _BodyShape = require('npc/BodyShape')   -- the native body shape's door; DebugMenu inits and ticks it

local _moneyAmount = 1000                -- eddies to transfer (Money panel)
local _armItem     = 'Items.Preset_Lexington_Wilson_Rare'   -- Armory: the gun to hand over
local _armSlot     = 'primary'           -- Armory: which equipment group
local RANKS       = { '(none)', 'civilian', 'armed', 'capable', 'hardened', 'veteran' }
local _rankIdx    = 1                   -- Rank: the pick, into RANKS
local _styles     = {}                  -- Rank: the table's styles, off the last read
local _styleIdx   = 1
local _rankLine   = 'press Read'        -- Rank: the last read's three legs
local _vfxHold     = 2.0                 -- VFX panel: seconds to hold an effect (0 = per-effect default)
-- The DLL's palette and held count, read on the game thread (Draw is the render thread: no natives there).
local _vfx         = { effects = nil, running = 0, asked = false }
-- Roles panel. _roleRead is the LAST game-thread read (nil = never pressed Read), not a per-frame
-- sample: NCN.ArchetypeOf touches the record and the persistence system, and Draw is the render thread.
local _roleRead    = nil
local _roleChoice  = ''                  -- the catalog id currently picked
local _roleNote    = ''                  -- last save/clear result, shown under the buttons
--- Who V is aiming at, what shape they are in, and who is riding with V. The first section because
--- every other one below acts on the target this one names.
function NpcControl.Draw()
    if section('NPC target and party',
               'Aim at somebody and act on them, and everyone currently with V.') then
        -- The basic verbs, beside the roster: you follow somebody, then you manage them. Splitting
        -- the two put Follow and Unfollow in different sections.
        do
            local row = aimedRow()
            if not row then
                ImGui.Text('target: (nobody -- aim at an NPC)')
            elseif not _applyAction then
                ImGui.Text('applyAction not wired -- reload all mods.')
            else
                local nm = (_live and _live.shownName) or '?'
                ImGui.Text('target: ' .. nm .. (row.following and '   [FOLLOWING]' or ''))

                -- Queued to onUpdate: Draw is the render thread. force = true, so a debug button
                -- breaks a workspot on purpose.
                local function act(a)
                    _pending[#_pending + 1] = function()
                        local t = bodyOf(row)
                        if t then _applyAction(a, t, true) end
                    end
                end
                if ImGui.Button('Follow##ncn_v_fol', 0, 0)   then act('follow') end
                ImGui.SameLine()
                -- The reversible body-only door is Unsummon, on the roster row below.
                if ImGui.Button('Dismiss##ncn_v_dis', 0, 0)  then act('leave') end
                ImGui.SameLine()
                if ImGui.Button('Wait here##ncn_v_wait', 0, 0) then act('wait') end

                -- Keep re-bodies them where they stand; promote spawns a copy that can be
                -- commanded. The id is derived on the game thread inside _pending.
                local carried = carriedOf(row)
                if carried then
                    ImGui.SameLine()
                    if ImGui.Button('Let them go##ncn_v_free', 0, 0) then
                        _pending[#_pending + 1] = function()
                            local acted, known = _NCN.ReleaseCarried(carried)
                            print('[NCN][carried] release -> ' .. (not known and 'the DLL could not be asked'
                                  or (acted and 'released' or 'nothing to release')))
                        end
                    end
                elseif _NCN then
                    local function persist(fn, label)
                        _pending[#_pending + 1] = function()
                            local t = bodyOf(row)
                            if not t then return end
                            local pid = _NCN.NpcIdOf(t)
                            if pid == '' then
                                print('[NCN][promote] no npcId for this body') return
                            end
                            local ok, msg = fn(t, pid)
                            print('[NCN][promote] ' .. label .. (ok and ' OK: ' or ' FAILED: ')
                                  .. tostring(msg))
                        end
                    end
                    ImGui.SameLine()
                    -- The carry an action makes (NCN_WriteCarryPerson), refusals and all: one path, not a debug copy.
                    if ImGui.Button('Promote##ncn_v_prom', 0, 0) then
                        persist(function(t, pid) return _NCN.CarryPerson(pid, t) end, 'promote')
                    end
                    ImGui.SameLine()
                    if ImGui.Button('Keep in place##ncn_v_keep', 0, 0) then
                        persist(function(t, pid) return _NCN.KeepPerson(pid, t) end, 'keep')
                    end
                else
                    -- Neither branch drew: say so rather than leaving a gap where two buttons were.
                    ImGui.SameLine()
                    ImGui.Text('(no persist: NCN not wired)')
                end

                if ImGui.Button('Move to look-at##ncn_v_mov', 0, 0) then act('move') end
                ImGui.SameLine()
                if ImGui.Button('Get in car##ncn_v_in', 0, 0)  then act('enter vehicle') end
                ImGui.SameLine()
                if ImGui.Button('Get out##ncn_v_out', 0, 0)    then act('exit vehicle') end
                ImGui.SameLine()
                if ImGui.Button('Distract##ncn_v_dst', 0, 0)   then act('distract') end
            end
            ImGui.Separator()
        end
        -- ABOVE the "no NPC" gate ON PURPOSE. The whole point of this button is the case where
        -- there IS no target -- "I am standing right in front of Rogue and the menu says no npc".
        -- A diagnostic you can only reach once the thing already works is not a diagnostic.
        if ImGui.Button('Why no target? (look-at probe)', 0, 0) then
            _pending[#_pending + 1] = function()
                runProbe('WHY NO LOOK-AT TARGET', function()
                    return require('debug/TargetingProbes').ProbeLookAt()
                end, false)
            end
        end

        -- THE WHOLE PARTY, in one press. Seats are per CAR TYPE, not a fixed three: a
        -- bike has none, a coupe one, a sedan three. The count below is probed off the
        -- vehicle's own record, so what you read here is what BoardParty will get.
        if _live.vInCar then
            -- COUNT ONLY MEMBERS WITH A BODY. Somebody streamed out cannot be put in a
            -- seat, so counting them here would promise "all 3 will fit" and then seat
            -- one -- a prediction that reads as a broken car rather than an absent
            -- person. BoardParty logs the two cases apart for the same reason.
            local n = 0
            for _, m in ipairs(_live.party or {}) do
                if m.hasBody then n = n + 1 end
            end
            ImGui.Text('  V\'s car: ' .. tostring(_live.seatSummary or '?'))
            if n > 0 then
                -- Say the shortfall BEFORE the press, not after. "2 of 3 got in" read
                -- after the fact looks like a bug; read beforehand it is a car.
                if _live.seatFree >= n then
                    ImGui.Text(('  all %d will fit.'):format(n))
                else
                    ImGui.Text(('  %d free vs %d in the party -- %d will walk.'):format(
                        _live.seatFree, n, n - _live.seatFree))
                end
            end
            -- The car ride is the DLL's (car-ride-native.md); its own [vehicle] lines say who got in.
            local function party(board)
                local r, why = _NCN.WriteCarParty(board)
                if not r then print('[NCN][vehicle] party ' .. (board and 'in' or 'out') .. ' did not reach the DLL -- ' .. tostring(why)) end
            end
            if ImGui.Button('Everyone IN (party)', 0, 0) then
                _pending[#_pending + 1] = function() party(true) end
            end
            ImGui.SameLine()
            if ImGui.Button('Everyone OUT', 0, 0) then
                _pending[#_pending + 1] = function() party(false) end
            end
        end

        -- ===== WHO IS WITH V =====
        -- The roster, not a scan. Every other follow control in this menu needs you to
        -- be AIMING at somebody, which is exactly no use for the case that keeps
        -- happening: they followed, then streamed out or wandered, and now there is no
        -- way to see that the mod still considers them a companion. This list is that
        -- view -- including members with no body at all, which no scan can show.
        --
        -- READ ONLY, like the vehicle block above: _live.party was decoded on the game
        -- thread by _refreshVehicles. Draw never calls into the roster itself.
        local roster = _live.party or {}

        -- The one setting the row's Down / Get up buttons live beside. select(1, ...) because
        -- Checkbox returns (value, pressed) -- read the other way round it rewrites the config
        -- every frame (the elevator-ride box above is the measured case).
        -- The DLL holds `down`; read on the game thread (a pending job), never from the draw, and again every
        -- few seconds so an edit from the web panel shows. A failed read is shown, not re-asked every frame.
        if not _downCfgAsked and os.clock() - _downCfgAt >= 5.0 then
            _downCfgAsked = true
            _pending[#_pending + 1] = function()
                local c, why = require('NCNNatives').ReadDownConfig()
                if c then _downCfg, _downCfgWhy = c, nil else _downCfgWhy = tostring(why) end
                _downCfgAt, _downCfgAsked = os.clock(), false
            end
        end
        if _downCfgWhy and not _downCfg then
            ImGui.Text('Auto recovery: the setting would not read -- ' .. _downCfgWhy)
        elseif _downCfg then
            local recOn  = _downCfg.autoRecover == true
            local wantRec = select(1, ImGui.Checkbox(
                ('Auto recovery: stand a downed member up %.0fs after the fight##ncn_party_autorec')
                :format(tonumber(_downCfg.recoverAfter) or 0), recOn))
            if wantRec ~= recOn then
                _downCfg.autoRecover = wantRec
                _pending[#_pending + 1] = function()
                    require('NCNNatives').WriteAutoRecover(wantRec)
                    _cfg.writeAutoRecover(wantRec)
                    print('[NCN][downed] auto recovery ' .. (wantRec and 'ON' or 'OFF')
                          .. ' -- a fistfight KO still ends on the engine\'s own clock either way')
                end
            end
        end

        if #roster == 0 then
            ImGui.Text('Party: nobody is with V.')
        else
            ImGui.Text(('Party (%d):'):format(#roster))
            ImGui.Text(('  %-18s %-14s %-9s %s'):format('who', 'npcId', 'kept as', 'where'))
            for i, m in ipairs(roster) do
                local who = (m.name ~= nil and m.name ~= '') and m.name or tostring(m.npcId)

                -- TWO STATES, because the position is resolved from the stored
                -- EntityID and so has NO range limit -- if the entity exists we can
                -- always say how far away it is, across the whole map.
                --   a distance          -- the entity resolved; this is how far.
                --   "no body in the
                --    world"             -- FindEntityByID gave nothing, so the game has
                --                          streamed the body out and destroyed it.
                --                          There is no position because there is
                --                          nothing there. NORMAL, and still following.
                local where
                if m.distM then where = ('%.0fm'):format(m.distM)
                else            where = 'no body in the world' end
                -- On the row: it belongs next to the buttons that act on them.
                if m.down then where = where .. '  [DOWN: ' .. tostring(m.down) .. ']' end

                ImGui.Text(('  %-18s %-14s %-9s %s'):format(
                    who, tostring(m.npcId), tostring(m.how or '?'), where))
                -- THREE OUTCOMES, THREE WORDS. This was "Stop following", which read smaller than it
                -- is and was indistinguishable from Unsummon beside it:
                --   Unfollow  -- body stays where it is, roster row dropped. They stop walking.
                --   Unsummon  -- body gone, roster row stays. Summon puts them back.
                --   Dismiss   -- body AND dot gone. Not undoable; nothing is left to re-embody.
                if ImGui.Button(('Unfollow##ncn_party_%d'):format(i), S(96), 0) then
                    local id = m.npcId
                    _pending[#_pending + 1] = function() sayVerb(_Verbs.Unfollow(id)) end
                end

                -- THE DOT IS WHY THIS IS A SEPARATE BUTTON. Unfollow drops the roster row and the
                -- body stays -- but the standing proximity rule reads the LOCATOR, not the roster,
                -- so a dot 2m from V is somebody who should obviously have a body and it hands one
                -- straight back (measured 2026-08-20: dismissed, re-embodied one second later).
                -- Forgetting the fix removes them from the sweep's roll entirely, so there is
                -- nothing left to reconcile. Identity is NOT touched: the promoted row keeps their
                -- name, memory and voice for when they are next seen.
                ImGui.SameLine()
                if ImGui.Button(('Dismiss##ncn_party_dis_%d'):format(i), S(88), 0) then
                    local id, how = m.npcId, tostring(m.how or '')
                    _pending[#_pending + 1] = function() sayVerb(_Verbs.Dismiss(id, how)) end
                end

                -- SUMMON / UNSUMMON, per member. The roster is where you look when somebody
                -- streamed out -- "no body in the world" -- and that is exactly when you want to
                -- bring them back, so the door belongs on the row rather than in a copy panel
                -- elsewhere that only ever knew about Panam.
                ImGui.SameLine()
                if ImGui.Button(('Summon##ncn_party_sum_%d'):format(i), S(78), 0) then
                    local id = m.npcId
                    _pending[#_pending + 1] = function() sayVerb(_Verbs.Summon(id)) end
                end
                ImGui.SameLine()
                if ImGui.Button(('Unsummon##ncn_party_uns_%d'):format(i), S(88), 0) then
                    local id = m.npcId
                    _pending[#_pending + 1] = function() sayVerb(_Verbs.Unsummon(id)) end
                end

                -- Down is scaffolding -- the only other way in is a real firefight. Both read the
                -- body through the roster's stored EntityID, which sees somebody on the floor.
                ImGui.SameLine()
                if ImGui.Button(('Down##ncn_party_dn_%d'):format(i), S(64), 0) then
                    local id = m.npcId
                    _pending[#_pending + 1] = function() sayVerb(_Verbs.PutDown(id)) end
                end
                ImGui.SameLine()
                if ImGui.Button(('Get up##ncn_party_up_%d'):format(i), S(72), 0) then
                    local id = m.npcId
                    _pending[#_pending + 1] = function() sayVerb(_Verbs.GetUp(id)) end
                end

                -- "GO THERE", aimed at a party member instead of at whoever V happens to be
                -- pointing at. The action itself is `move`, through _applyAction -- the same path
                -- the aim-target button and the LLM's [ACTION: Move] both take, so this is a new
                -- WAY IN, not a second copy of the behaviour.
                --
                -- It is also the only ORDER on the roster row. Dismiss / Summon / Unsummon
                -- all change what somebody IS; this one tells them to do something, which is the
                -- part of the mod that runs on the order queue (NCN.GiveOrders) and had no
                -- reachable test button unless you aimed at the person first -- awkward for a
                -- follower who is walking behind you.
                ImGui.SameLine()
                if ImGui.Button(('Go to look-at##ncn_party_go_%d'):format(i), S(96), 0) then
                    local id = m.npcId
                    _pending[#_pending + 1] = function() sayVerb(_Verbs.GoToLookAt(id, _applyAction)) end
                end
            end
        end

        -- =====================================================================================
        -- FOLLOW SPACING -- which profile is live, and pinning one to test it.
        --
        -- Spacing is chosen from V's state on an engine EDGE, which makes it awkward to test the
        -- honest way: reaching `crowd` means finding a bar, `combat` means picking a fight, and
        -- when the follower stands wrong you cannot tell whether the PROFILE is wrong or the
        -- RESOLVER picked the wrong one. Pinning separates those two questions.
        --
        -- The readout is the other half. `resolved` is what the state actually produces right now,
        -- so you can pin nothing, walk around, and watch it move -- which is the only way to see
        -- the edges firing without reading the log.
        -- =====================================================================================
    end
end

--- How a follower stands, which way they face, and the two doors out of a stuck one.
---
--- Spacing is chosen from V's state on an engine EDGE, which makes it awkward to test honestly:
--- reaching `crowd` means finding a bar, `combat` means picking a fight, and when the follower
--- stands wrong you cannot tell whether the PROFILE is wrong or the RESOLVER picked the wrong one.
--- Pinning separates those two questions; the readout is the other half, because `resolved` is what
--- the state produces right now, so you can pin nothing, walk around, and watch the edges fire.
function NpcControl.DrawFollowers()
    if not section('Followers (spacing, facing, release)',
                   'Which spacing profile is live, how a body turns, and how to free a stuck follower.') then
        return
    end

    do
        do
            -- The DLL holds the table: read on the game thread every few seconds, never from the draw.
            if not _spAsked and os.clock() - _spAt >= 5.0 then
                _spAsked = true
                _pending[#_pending + 1] = function()
                    local t, why = require('NCNNatives').ReadSpacingTable()
                    if t then _spTab, _spWhy = t, nil else _spWhy = tostring(why) end
                    _spLast = require('NCNNatives').ReadFollowProfile()
                    _spAt, _spAsked = os.clock(), false
                end
            end
            if _spWhy and not _spTab then
                ImGui.Text('Follow spacing: the profiles would not read -- ' .. _spWhy)
            end
            local tab = _spTab or { ids = {}, profiles = {} }

            local ids = tab.ids
            local names = { 'auto' }
            for _, id in ipairs(ids) do names[#names + 1] = id end

            local forced = tab.forced
            local cur = 1
            for i, n in ipairs(names) do if n == forced then cur = i end end

            ImGui.Text('Follow spacing')
            ImGui.SameLine()
            help('Which profile decides how close a follower stands. `auto` resolves it from where '
                 .. 'V is and what V is doing; anything else PINS that profile and ignores the '
                 .. 'state, including combat. Pinning is a probe -- it is never written to '
                 .. 'config.json, so it does not survive a reload.')

            local pick = ImGui.Combo('##ncn_spacing_pick', cur - 1, names, #names)
            if type(pick) == 'number' and (pick + 1) ~= cur then
                local chosen = names[pick + 1]
                _pending[#_pending + 1] = function()
                    -- The pin refuses an unknown id rather than inventing one, so a rename that
                    -- outruns this list fails loudly instead of pinning nothing.
                    local ok, fwhy = require('NCNNatives').WriteSpacingForce(chosen ~= 'auto' and chosen or nil)
                    _spAt = -math.huge   -- show the new pin on the next frame, not in five seconds
                    print(('[NCN][ai] follow spacing pinned to %s%s'):format(
                          tostring(chosen), ok and '' or (' -- REFUSED: ' .. tostring(fwhy))))
                end
            end

            -- The last profile tick:follow resolved, cached above: onDraw is the render thread.
            local last = type(_spLast) == 'table' and _spLast or {}
            local live, liveId = last.profile, last.id
            if live then
                ImGui.Text(('  last sent: %-15s %.1fm +/- %.1f   %s%s'):format(
                    tostring(liveId), live.distance, live.tolerance,
                    tostring(live.movement),
                    live.allowWarp == false and '   [no warp]' or ''))
            else
                ImGui.Text('  last sent: (nothing yet -- nobody is following)')
            end
            if forced then
                ImGui.Text('  PINNED -- V\'s actual state is being ignored.')
            end

            -- Live tuning of whichever profile is showing.
            --
            -- editId comes from Forced()/LastId(), NOT from the resolved id of a moment ago: a
            -- resolve that has not happened yet leaves it nil, the sliders are then not submitted,
            -- and ImGui drops ActiveId for an item it does not see -- which kills the drag after a
            -- single frame of movement. `outdoor` is the floor so there is always something to edit.
            local editId = forced or liveId or 'outdoor'
            local prof = tab.profiles[editId] or tab.profiles.outdoor
            if prof then
                ImGui.Text('editing: ' .. tostring(editId))

                -- HELD IN THE PANEL, WRITTEN ON DEMAND. Persisting per frame meant a full
                -- read + json.decode + json.encode + write of data/config.json on the game thread
                -- for every pixel of drag -- and this project's Lua json encoder does not preserve
                -- key order, so each write also reshuffles the file and scatters the `_comment_*`
                -- keys away from the sections they document. Once, on a button, instead.
                if _live.spacingEditId ~= editId then
                    _live.spacingEditId = editId
                    _live.spacingDist   = prof.distance
                    _live.spacingTol    = prof.tolerance
                end

                _live.spacingDist = ImGui.SliderFloat('distance##ncn_sp_d',
                                                      _live.spacingDist or prof.distance,
                                                      0.5, 12.0, '%.1f m')
                _live.spacingTol  = ImGui.SliderFloat('tolerance##ncn_sp_t',
                                                      _live.spacingTol or prof.tolerance,
                                                      0.1, 4.0, '%.1f m')

                local dirty = math.abs((_live.spacingDist or 0) - prof.distance) > 0.01
                           or math.abs((_live.spacingTol  or 0) - prof.tolerance) > 0.01

                if dirty then
                    if ImGui.Button('Apply##ncn_sp_apply', S(90), 0) then
                        local id, d, t = editId, _live.spacingDist, _live.spacingTol
                        _pending[#_pending + 1] = function()
                            _cfg.writeSpacing(id, 'distance', d)
                            _cfg.writeSpacing(id, 'tolerance', t)
                            -- warp_behind is derived from distance unless it was set by hand, so
                            -- let Configure re-derive it rather than patching the live table.
                            _cfg.applySpacing()
                            _spAt = -math.huge   -- re-read the table, so the sliders stop saying "unsaved"
                            print(('[NCN][ai] spacing %s -> %.1fm +/- %.1f (saved)'):format(id, d, t))
                        end
                    end
                    ImGui.SameLine()
                    if ImGui.Button('Revert##ncn_sp_revert', S(90), 0) then
                        _live.spacingDist, _live.spacingTol = prof.distance, prof.tolerance
                    end
                    ImGui.SameLine()
                    ImGui.Text('unsaved')
                end

                ImGui.Text(('  warp lands at %.1fm behind V%s'):format(
                    prof.warpBehind, prof.allowWarp == false and ' (disabled for this profile)' or ''))
            end

            -- BODY FACING -- when somebody turns their FEET instead of their neck, and how.
            -- Session probes, never written to config.json: how a turn READS is only judgeable
            -- against live footage, and CET cannot reload.
            ImGui.Separator()
            ImGui.Text('Body facing')
            ImGui.SameLine()
            help('An NPC turns when V walks up to them, when V speaks to them, or when another NPC '
                 .. 'addresses them -- never just for taking a turn. Above the deadband it is the '
                 .. 'whole body; below it the head and eyes cover it and NO command is sent. V beside '
                 .. 'somebody is about 90 degrees, so 100 keeps that a head turn and reserves the body '
                 .. 'for a back that is genuinely turned. Lower it if the neck looks like an owl.')

            -- The DLL's (ai/BodyTurn): read and written from _pending, never from the draw.
            if not _face then
                if not _faceAsked then
                    _faceAsked = true
                    _pending[#_pending + 1] = function()
                        local t, why = require('NCNNatives').ReadBodyTurn()
                        if t then _face = t else
                            _faceWhy = tostring(why)
                            print('[NCN][gaze] body turn settings did not read -- ' .. _faceWhy)
                        end
                    end
                end
                ImGui.Text(_faceWhy and ('  body turn settings did not read -- ' .. _faceWhy)
                    or '  body turn settings not read yet')
            else
                local dead = ImGui.SliderFloat('deadband##ncn_face_dead', _face.deadband, 20.0, 179.0, '%.0f deg')
                ImGui.Text('  mid-animation is HEAD ONLY -- no body turn at any angle')
                local stepped = ImGui.Checkbox('step the turn##ncn_face_step', _face.step == true)
                ImGui.SameLine()
                help('ON: a short walking MoveTo SIDEWAYS goes in front of the rotate, so the turn goes '
                     .. 'through the locomotion start/stop states and they STEP round. OFF: the bare '
                     .. 'AIRotateToCommand, which pivots on a planted root and reads as a spin. The '
                     .. 'rotate runs either way, so OFF still turns them.')
                local deadChanged = type(dead) == 'number' and math.abs(dead - _face.deadband) > 0.5
                local stepChanged = type(stepped) == 'boolean' and stepped ~= (_face.step == true)
                if deadChanged or stepChanged then
                    local want = { deadband = _face.deadband, step = _face.step == true }
                    if deadChanged then want.deadband = dead end
                    if stepChanged then want.step = stepped end
                    _face.deadband, _face.step = want.deadband, want.step
                    _pending[#_pending + 1] = function()
                        local held, why = require('NCNNatives').WriteBodyTurn(want.deadband, want.step)
                        if held then _face = held else print('[NCN][gaze] body turn not written -- ' .. tostring(why)) end
                        if stepChanged then
                            print(('[NCN][gaze] step turn %s'):format(want.step and 'ON' or 'OFF -- bare rotate'))
                        end
                    end
                end
            end

            -- 0.33 was a guess, and how much footwork the locomotion graph spends on a short walk is
            -- not answerable by reading -- 22:01:19 bought 14 degrees off a 0.33m step. Live, so the
            -- number is found in one session rather than one restart per guess.
            local stepM = ImGui.SliderFloat('step distance##ncn_face_stepm', _stepM, 0.10, 2.00, '%.2f m')
            if type(stepM) == 'number' and math.abs(stepM - _stepM) > 0.005 then
                _stepM, _stepWant = stepM, stepM
                if not _stepQueued then
                    _stepQueued = true
                    _pending[#_pending + 1] = function()
                        _stepQueued = false
                        local held = require('NCNNatives').WriteStepDistance(_stepWant)
                        if held then _stepM = held end
                    end
                end
            end
            ImGui.Text('  the step goes SIDEWAYS at any range (toward is walked backwards, away')
            ImGui.Text('  never turns) -- a LONGER step buys displacement, not more turn.')

            -- THE LOOK-LAYER PROBE (docs/design/npc-attention.md §6 step 0). Native; idle until pressed.
            if ImGui.Button('Look layer probe (46s)##ncn_lookprobe', 0, 0) then
                _pending[#_pending + 1] = function()
                    local npc = lookAtNpc()
                    if not IsDefined(npc) then
                        print('[NCN][lookprobe] no NPC targeted -- aim at one, then open the menu')
                        return
                    end
                    -- Our own glance cycle adds and clears a look of its own under the probe's.
                    Facing.EndGaze(npc)
                    local NCN = require('NCNNatives')
                    local ok, why = NCN.StartLookProbe(require('identity/Eid').Of(npc))
                    print(ok and '[NCN][lookprobe] armed -- close the menu and watch the head against the banner'
                          or ('[NCN][lookprobe] not started -- ' .. tostring(why)))
                    if ok then require('debug/LookProbeView').Start() end
                end
            end
            ImGui.SameLine()
            if ImGui.Button('Stop##ncn_lookprobe', 0, 0) then
                _pending[#_pending + 1] = function()
                    local was, why = require('NCNNatives').StopLookProbe()
                    print('[NCN][lookprobe] stop: ' .. (was == nil and tostring(why)
                          or (was and 'asked' or 'nothing was running')))
                end
            end
            ImGui.SameLine()
            if ImGui.Button('Print log##ncn_lookprobe', 0, 0) then
                _pending[#_pending + 1] = function()
                    local s, why = require('NCNNatives').ReadLookProbe()
                    print('[NCN][lookprobe] ' .. tostring(s or why))
                end
            end
            ImGui.SameLine()
            help('Stacks two engine looks on the targeted NPC from C++ -- at points 60 degrees to '
                 .. 'their LEFT and RIGHT -- and takes them off again three ways. The head is measured '
                 .. 'and logged, so you only press it and close the menu; stand anywhere, but do not '
                 .. 'talk to them. Load a save mid-run once to check the kept events are dropped cleanly.')

            -- Off by default: one log line per change of what each of ours looks at (npc-attention.md §12).
            local logPicks = select(1, ImGui.Checkbox('log every look pick##ncn_lookpick', LookPickLog.On()))
            if logPicks ~= LookPickLog.On() then
                _pending[#_pending + 1] = function() LookPickLog.Set(logPicks) end
            end
            ImGui.SameLine()
            help('Writes [NCN][lookpick] lines to nightcitynet-lua.log: who each of our NPCs looks at, '
                 .. 'for how long, idle or talking. Off by default; it stays on until unticked or the game closes.')
        end

        ImGui.Separator()

        -- Free EVERY follower. Still here because it is the one door that does not need
        -- the roster to be right: it walks the live handles. It is also the honest
        -- answer to the summon system's open debt -- there is still no auto-release, so
        -- a stuck follower needs a manual way out.
        if ImGui.Button('Dismiss ALL', 0, 0) and _AIControl and _AIControl.FreeFollowers then
            _pending[#_pending + 1] = function()
                _AIControl.FreeFollowers()
                print('[NCN] all followers freed')
            end
        end
        ImGui.SameLine()

        -- A CET RELOAD, MINUS THE RELOAD. Drops what Lua holds (bodies and the DLL's registry
        -- untouched) and checks the registry against the engine's tag index, as a reload does.
        -- A pass is: held N -> found N. Fewer means a body carries no ncn_copy_<key> tag; nil means
        -- the DynamicEntitySystem could not be asked at all.
        if ImGui.Button('Census test (forget + reacquire)', 0, 0)
           and _AIControl and _AIControl.ForgetCopies then
            _pending[#_pending + 1] = function()
                local held = #(_AIControl.CopyKeys() or {})
                _AIControl.ForgetCopies()
                local found = _AIControl.ReacquireCopies()
                print(('[NCN][census] held %d, found %s -- %s'):format(
                      held,
                      found == nil and 'NIL (could not ask the DES)' or tostring(found),
                      (found == held) and 'PASS' or 'MISMATCH, see the lines above'))
            end
        end

        -- ===== THE LIFT ===== (docs/design/npc-elevator-ride.md)
        -- The switch is the DLL's, read off the 4 Hz sample; a click is held here until the write lands,
        -- or the sample disagrees for ~15 frames and each one queues another config write.
        ImGui.Separator()
        local rideOn = _liftClicked
        if rideOn == nil then rideOn = _live.liftEnabled == true end
        -- select(1, ...): Checkbox returns (value, pressed), and the other way round rewrites false
        -- on a loop every frame the box sits ticked and unpressed.
        local want = select(1, ImGui.Checkbox('Followers ride the lift with V', rideOn))
        if want ~= rideOn then
            _liftClicked = want
            _pending[#_pending + 1] = function()
                local on, why = _NCN.WriteLiftRide(want)
                if on == nil then print('[NCN][lift] the switch did not reach the DLL -- ' .. tostring(why)) end
                _cfg.writeElevatorRide(want)   -- setOrWarn: a refused write must not go unprinted
                _live.liftEnabled, _liftClicked = on == true, nil
            end
        end
        help('Mounts party members to the cabin while V rides (the DLL\'s tick:lift).\n'
             .. 'Switching it off releases whoever is already up there.')

        -- nil is "unreadable", which must not draw as "not in a lift".
        if _live.vInLift == nil then
            ImGui.Text('  V in a lift: unreadable')
        else
            ImGui.Text(('  V in a lift: %s%s'):format(tostring(_live.vInLift),
                       _live.liftMoving and ' (moving)' or ''))
        end

        local nRiders = 0
        for id, phase in pairs(_live.liftRiders or {}) do
            ImGui.Text(('  riding: %s -- %s'):format(id, tostring(phase)))
            nRiders = nRiders + 1
        end

        if ImGui.Button('Probe: can we build a mount request?', 0, 0) then
            _pending[#_pending + 1] = runLiftProbe
        end
        help('Constructs MountingInfo / MountingSlotId / MountingRequest and reports what came\n'
             .. 'back. Reads nothing, mounts nobody -- this is the go/no-go for the whole feature.')

        if nRiders > 0 then
            ImGui.SameLine()
            if ImGui.Button('Release riders', 0, 0) then
                _pending[#_pending + 1] = function()
                    local n, why = _NCN.WriteLiftRelease('panel')
                    if n == nil then print('[NCN][lift] release did not reach the DLL -- ' .. tostring(why)) end
                end
            end
        end
    end
end

-- THE ATTACK VERB BY HAND (npc-attack.md §5): the aimed-at NPC's id off Actions.FightTargets -- the
-- list the dispatch re-finds it in -- then _applyAction, the path the model's tag takes. -> lines
local function fightFromPanel(attacker)
    if not IsDefined(attacker) then return { 'no attacker body -- is the follower streamed in?' } end
    local target = lookAtNpc()
    if not IsDefined(target) then return { 'no target -- aim at an NPC, then open the menu' } end
    local want = require('identity/Eid').Of(target)
    local rows, why = require('npc/Actions').FightTargets(attacker)
    if not rows then return { 'no target list: ' .. tostring(why) } end
    if #rows == 0 and type(why) == 'string' and why ~= '' then return { 'no targets: ' .. why } end
    for _, r in ipairs(rows) do
        if r.id == want then
            _applyAction('attack', attacker, { arg = r.id })
            return { ('sent Attack %s (%s) -- the "[NightCityNet] attack" line after it says what happened')
                     :format(r.id, tostring(r.label)) }
        end
    end
    return { 'the NPC you aimed at is not on their target list -- out of their sight, past 25m, or in the party' }
end

-- The offer gate the model's menu reads, asked now. -> lines
local function fightGateLines(body)
    if not IsDefined(body) then return { 'no body' } end
    local g, why = require('NCNNatives').ReadAttackGate(require('identity/Eid').Of(body))
    if not g then return { 'gate: ' .. tostring(why) } end
    local out = { ('offered: %s%s'):format(tostring(g.ok), g.why and (' -- ' .. tostring(g.why)) or '') }
    local keys = {}
    for k in pairs(type(g.asks) == 'table' and g.asks or {}) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do
        local a = g.asks[k]
        out[#out + 1] = ('  %s = %s'):format(k, a.why and ('UNREAD: ' .. tostring(a.why)) or tostring(a.value))
    end
    local free, freeWhy = require('npc/Actions').FreeToFight(body)
    out[#out + 1] = ('  body free = %s%s'):format(tostring(free), freeWhy and (' -- ' .. tostring(freeWhy)) or '')
    return out
end

-- A FOLLOWER ON WHOEVER YOU AIM AT (npc-attack.md §7). The target is the NPC you last aimed at; the
-- attacker is a party member. THIS ACTS -- a real fight starts. Drawn with no target too: Stop needs
-- none, and Attack, Read and Extra say so themselves.
local function drawAttackProbe()
    ImGui.Separator()
    ImGui.Text('Attack probe: a follower on your target')
    Ui.tip('npc-attack.md §7 presses 1-3, 5, 6 and the reads of 7. Groups, attitudes (both ways,',
           'a bystander of the target\'s group, a mate of the attacker\'s), heat, NoCombat and the',
           'zone go to data/probe.log before, 1 s and 5 s after. Stop takes back what every press',
           'did and relaxes them. Extra: the group relation, the threat list, the safe area and both',
           'bodies\' combat arguments -- the reads no press makes. After a crash, the last',
           '"[NCN][attack] >" line in nightcitynet-lua.log names the call.',
           'command: combat target = a persistent threat plus their CommandCombatTarget, what a',
           'quest combat node leaves; the readout then says whom they actually picked. command:',
           'follower combat = AIFollowerCombatCommand, which replaces their follow order.',
           'target fights back = the same two calls on the target, pointed at the attacker: a',
           'companion is otherwise a threat nobody may register, so the target only goes alert.',
           'Attack also starts the combat watch (combat-accounting.md §7): listeners on both bodies,',
           'then on everyone a watched body hits or is hit by, logged to nightcitynet-lua.log once a',
           'second until Stop, which prints the totals. Nothing to press during the fight.')
    local AP = require('debug/AttackProbes')
    local grp = ImGui.Checkbox("group call (Distract's)##ncn_atk_mode", AP.MODE == 'group')
    if type(grp) == 'boolean' then AP.MODE = grp and 'group' or 'one' end
    ImGui.SameLine()
    ImGui.Text(AP.MODE == 'group' and '-- whole groups' or '-- one-to-one')
    -- Hostile plus a threat leaves a follower Relaxed. Apart, so a fight is put down to the lever
    -- that started it.
    local pos = ImGui.Checkbox('force: combat posture##ncn_atk_posture', AP.FORCE_POSTURE)
    if type(pos) == 'boolean' then AP.FORCE_POSTURE = pos end
    ImGui.SameLine()
    local stop = ImGui.Checkbox('force: stop follow##ncn_atk_nofollow', AP.STOP_FOLLOW)
    if type(stop) == 'boolean' then AP.STOP_FOLLOW = stop end
    -- A companion fights only when commanded or when V fights (npc-attack.md §7).
    local ct = ImGui.Checkbox('command: combat target##ncn_atk_ctarget', AP.COMBAT_TARGET)
    if type(ct) == 'boolean' then AP.COMBAT_TARGET = ct end
    ImGui.SameLine()
    local fc = ImGui.Checkbox('command: follower combat##ncn_atk_fcmd', AP.FOLLOWER_CMD)
    if type(fc) == 'boolean' then AP.FOLLOWER_CMD = fc end
    ImGui.SameLine()
    local fb = ImGui.Checkbox('target fights back##ncn_atk_fightback', AP.FIGHT_BACK)
    if type(fb) == 'boolean' then AP.FIGHT_BACK = fb end
    local any = false
    for _, m in ipairs(_live.party or {}) do
        if m.hasBody then
            any = true
            local id, name = m.npcId, tostring(m.name or m.npcId)
            if ImGui.Button(('Attack: %s##ncn_atk_%s'):format(name, id), 0, 0) then
                _pending[#_pending + 1] = function()
                    runProbe('ATTACK ' .. name, function()
                        return AP.Attack(Party.BodyOf(id), lookAtNpc())
                    end, false)
                end
            end
            ImGui.SameLine()
            if ImGui.Button(('Stop##ncn_atk_stop_%s'):format(id), 0, 0) then
                _pending[#_pending + 1] = function()
                    runProbe('ATTACK STOP ' .. name, function() return AP.Stop(Party.BodyOf(id)) end, false)
                end
            end
            ImGui.SameLine()
            if ImGui.Button(('Read##ncn_atk_read_%s'):format(id), 0, 0) then
                _pending[#_pending + 1] = function()
                    runProbe('ATTACK READ ' .. name, function()
                        return AP.Read(Party.BodyOf(id), lookAtNpc(), 'now')
                    end, false)
                end
            end
            -- The reads no press makes, on their own button: a native crash names no call.
            ImGui.SameLine()
            if ImGui.Button(('Extra##ncn_atk_extra_%s'):format(id), 0, 0) then
                _pending[#_pending + 1] = function()
                    runProbe('ATTACK EXTRA ' .. name, function()
                        return AP.ReadExtra(Party.BodyOf(id), lookAtNpc())
                    end, false)
                end
            end
            -- The combat watch needs no button: Attack starts it and Stop ends it. This one writes
            -- CommandCombatTarget from C++ instead of Lua, on its own.
            if ImGui.Button(('C++ writes combat target##ncn_cw_t_%s'):format(id), 0, 0) then
                _pending[#_pending + 1] = function()
                    runProbe('CWATCH WRITE TARGET ' .. name, function()
                        return require('debug/CombatWatch').WriteTarget(Party.BodyOf(id), lookAtNpc())
                    end, false)
                end
            end
        end
    end
    if not any then ImGui.Text('  nobody in the party has a body here') end
    -- Not on a member's row: a downed follower is deleted and their row, Stop with it, goes too.
    if ImGui.Button('End combat watch##ncn_cw_end', 0, 0) then
        _pending[#_pending + 1] = function()
            runProbe('CWATCH END', function() return require('debug/CombatWatch').Forget() end, false)
        end
    end
    ImGui.SameLine()
    -- WHAT THEY DID, not what the ring holds: readable mid-fight, and it survives the watch ending.
    if ImGui.Button('Combat rows##ncn_cw_rows', 0, 0) then
        _pending[#_pending + 1] = function()
            runProbe('CWATCH ROWS', function() return require('debug/CombatWatch').Rows() end, false)
        end
    end

    -- THE VERB ITSELF, not the probe: one C++ fight that ends by itself.
    ImGui.Separator()
    ImGui.Text('Attack verb: the fight the model starts')
    Ui.tip('Fight: the party member attacks the NPC you last aimed at, through the same path as',
           '[ACTION: Attack <who>]. The fight is C++: the watch, every step, and it takes them back by',
           'itself when the enemies are down, V is out of combat, or the attacker is down.',
           'Gate: the offer gate behind the model\'s menu, read now. Stop fight: take it all back now.',
           'Read fight: what is running, and how the last one ended.')
    for _, m in ipairs(_live.party or {}) do
        if m.hasBody then
            local id, name = m.npcId, tostring(m.name or m.npcId)
            if ImGui.Button(('Fight: %s##ncn_fight_%s'):format(name, id), 0, 0) then
                _pending[#_pending + 1] = function()
                    runProbe('FIGHT ' .. name, function() return fightFromPanel(Party.BodyOf(id)) end, false)
                end
            end
            ImGui.SameLine()
            if ImGui.Button(('Gate##ncn_fight_gate_%s'):format(id), 0, 0) then
                _pending[#_pending + 1] = function()
                    runProbe('FIGHT GATE ' .. name, function() return fightGateLines(Party.BodyOf(id)) end, false)
                end
            end
        end
    end
    if ImGui.Button('Stop fight##ncn_fight_stop', 0, 0) then
        _pending[#_pending + 1] = function()
            runProbe('FIGHT STOP', function()
                local r, why = require('NCNNatives').StopFight()
                if not r then return { 'stop: ' .. tostring(why) } end
                return { 'stop: ' .. require('lib/json').encode(r) }
            end, false)
        end
    end
    ImGui.SameLine()
    if ImGui.Button('Read fight##ncn_fight_read', 0, 0) then
        _pending[#_pending + 1] = function()
            runProbe('FIGHT READ', function()
                local r, why = require('NCNNatives').ReadFight()
                if not r then return { 'read: ' .. tostring(why) } end
                return { 'read: ' .. require('lib/json').encode(r) }
            end, false)
        end
    end
end

--- Can this person fight, and the three Night City Allies behaviours we copied to find out why a
--- follower sometimes will not (companion-threat-gate.md).
function NpcControl.DrawCombat()
    if not section('NPC combat readiness',
                   'Whether a body is able to fight, and the follower-combat flags.') then
        return
    end

    -- Scaffolding: every down state in turn on a party member, the guard read natively and in Lua
    -- (gm-digest-native.md D3c). Party members only -- the sweep resolves the body through the roster.
    -- `_live.party`, the game thread's snapshot: Draw never calls into the roster itself.
    do
        for i, m in ipairs(_live.party or {}) do
            if ImGui.Button(('Guard sweep: %s##ncn_combat_gs_%d'):format(tostring(m.name or m.npcId), i), 0, 0) then
                local id = m.npcId
                _pending[#_pending + 1] = function() sayVerb(_Verbs.GuardSweep(id)) end
            end
            if i == 1 then
                ImGui.SameLine()
                help('Standing, knocked down, knocked out in turn, about 15 s. Each read is logged as '
                     .. '[NCN][guard-sweep] with a summary at the end.')
            end
        end
    end

    local row = aimedRow()
    if not row then noTarget(); drawAttackProbe(); return end

    do
        do
            -- CAN THIS PERSON FIGHT? Panam does and a promoted crowd civilian does not, and both are
            -- DES copies wired identically -- so "we made them a follower" answers nothing. This
            -- separates the two halves that fail independently: the RECORD's weapon loadout, and
            -- whether attitude can escalate to hostile at all.
            if ImGui.Button('Can they fight?##ncn_combat_probe', 0, 0) then                _pending[#_pending + 1] = function()
                    local target = bodyOf(row)
                    if target then require('npc/CombatReadiness').Report(target) end
                end
            end
            ImGui.SameLine()
            help('Reads the Character record loadout and the aggression gate. A civilian record '
                 .. 'grants no weapon and cannot be provoked -- no AI wiring changes either.')

            -- THE TWO NCA EXPERIMENTS, so a run can turn one off without a redeploy. Session-scoped:
            -- a restart puts both back on (companion-threat-gate.md §7). Who can die is config, not
            -- a toggle: down.crowd_permadeath (kept-with-v.md §6).
            ImGui.Separator()
            ImGui.Text('Follower combat (Night City Allies parity)')
            do
                local AC = require('npc/AIControl')
                local flags = AC.NcaFlags()
                local ui = {
                    { key = 'posture', label = 'combat posture##ncn_nca_posture',
                      tip = 'ON: every party body is moved to NPCHighLevelState.Combat when V enters '
                         .. 'combat and back to Relaxed on the way out. This is the call that took '
                         .. 'the process down on 2026-08-03; it is guarded by IsAttached plus a '
                         .. 'blackboard read now, which is not the same as proven safe.' },
                    { key = 'level',   label = 'level floor##ncn_nca_level',
                      tip = 'ON: a new follower\'s PowerLevel and Level are floored near V\'s '
                         .. '(RAISES only). The equipment pool is PowerLevel-gated, so this is the '
                         .. 'candidate for a record that grants a weapon and materialises none.' },
                }
                for i, row in ipairs(ui) do
                    local now = ImGui.Checkbox(row.label, flags[row.key] == true)
                    ImGui.SameLine()
                    help(row.tip)
                    if type(now) == 'boolean' and now ~= flags[row.key] then
                        _pending[#_pending + 1] = function() AC.SetNcaFlag(row.key, now) end
                    end
                    if i < #ui then ImGui.SameLine() end
                end
            end

            drawAttackProbe()

        end
    end
end

--- Hand this person a gun for a slot, take it back, read what is on file -- and the record-level
--- experiments that try to turn somebody who cannot fight into somebody who can.
---
--- The three armory calls are the same ones the choice-hub menu and the [ACTION:] path make
--- (npc-weapon-handoff.md §5); this is where the presses land first.
function NpcControl.DrawArmory()
    if not section('NPC armory',
                   'Give and take weapons, and the record experiments that make a body able to fight.') then
        return
    end

    local row = aimedRow()
    if not row then noTarget() return end

    do
        do
            ImGui.Text('Armory')
            ImGui.SetNextItemWidth(S(320))
            -- A TUPLE, not a string: CET's InputText hands back (text, changed). Bind the first.
            local typed = ImGui.InputText('item##ncn_arm_item', _armItem, 96)
            if type(typed) == 'string' then _armItem = typed end
            ImGui.SameLine()
            if ImGui.Button((_armSlot == 'primary') and 'slot: primary' or 'slot: secondary', 0, 0) then
                _armSlot = (_armSlot == 'primary') and 'secondary' or 'primary'
            end
            local function withId(fn)
                _pending[#_pending + 1] = function()
                    local target = bodyOf(row)
                    if not target then return end
                    local id = Party.NpcIdOf(target)
                    if not id then print('[NCN][armory] no npcId for this body'); return end
                    fn(id, target)
                end
            end
            if ImGui.Button('Arm##ncn_arm', 0, 0) then
                withId(function(id)
                    local a, f, why = require('NCNNatives').ArmNpc(id, { item = _armItem, slot = _armSlot, draw = true })
                    print(('[NCN][armory] Arm %s %s -> applied=%s filed=%s%s'):format(
                          id, _armSlot, tostring(a), tostring(f), why and (' -- ' .. why) or ''))
                end)
            end
            ImGui.SameLine()
            if ImGui.Button('Disarm##ncn_arm', 0, 0) then
                withId(function(id)
                    local a, f, why = require('NCNNatives').DisarmNpc(id, _armSlot)
                    print(('[NCN][armory] Disarm %s %s -> applied=%s filed=%s%s'):format(
                          id, _armSlot, tostring(a), tostring(f), why and (' -- ' .. why) or ''))
                end)
            end
            ImGui.SameLine()
            if ImGui.Button('Inventory##ncn_arm', 0, 0) then
                withId(function(id)
                    local o = require('NCNNatives').ReadArmory(id)
                    for slot, w in pairs(o.filed or {}) do
                        print(('[NCN][armory] %s on file: %s = %s (%s)'):format(id, slot, w.item,
                              tostring(w.recipe and w.recipe.from or '?')))
                    end
                    if next(o.filed or {}) == nil then print('[NCN][armory] ' .. id .. ': nothing on file' .. (o.why and (' -- ' .. o.why) or '')) end
                    if o.live then
                        print(('[NCN][armory] %s in hand: %s'):format(id, o.live.read and (o.live.inHand or '(empty)') or 'UNREADABLE'))
                    end
                    if o.record then
                        local function names(arr)
                            local t = {}
                            for _, e in ipairs(arr or {}) do t[#t + 1] = (e.name ~= '' and e.name or e.id) .. (e.pool and ' [pool]' or '') end
                            return #t > 0 and table.concat(t, ', ') or '(none)'
                        end
                        print(('[NCN][armory] %s record %s grants -- primary: %s   secondary: %s'):format(
                              id, o.record.id, names(o.record.primary), names(o.record.secondary)))
                    end
                end)
            end
            help('Arm gives a stock copy (V keeps theirs), writes the record, draws, files the row.')
            help('Disarm takes it back, restores the record, clears the row. Inventory reads all three.')

            -- THE OPEN QUESTION THESE ANSWER: does the combat AI fire a weapon it did not pick?
            -- AISwitchToPrimaryWeaponCommand re-resolves from the RECORD's equipment group, so a
            -- hand-given gun is not in the list the AI draws from. Nothing in the decompile says
            -- whether the behaviour tree will use it anyway -- it has to be measured.
            --
            -- NEITHER SURVIVES A SAVE. See the header in npc/CombatReadiness -- persisting a
            -- hand-given weapon needs a schema column and a re-apply in Rebuild.Respawn, and that
            -- is deliberately not built until this measurement says it is worth building.
            --
            -- THEIR OWN LINE. These were SameLine'd after help()'s two lines of prose, which draws
            -- inline -- so both buttons rendered off the right edge of the window and were invisible.
            -- Nothing after a help() may be SameLine'd.
            if ImGui.Button('Arm##ncn_combat_arm', S(60), 0) then
                _pending[#_pending + 1] = function()
                    local target = bodyOf(row)
                    if not target then return end
                    local CR = require('npc/CombatReadiness')
                    local ok, detail = CR.Arm(target)
                    print(('[NCN][combat] arm: %s -- %s'):format(ok and 'ok' or 'FAILED', detail))
                    CR.Report(target)
                end
            end
            ImGui.SameLine()
            if ImGui.Button('Make aggressive##ncn_combat_aggro', S(130), 0) then
                _pending[#_pending + 1] = function()
                    local target = bodyOf(row)
                    if not target then return end
                    local CR = require('npc/CombatReadiness')
                    local ok = CR.SetAggressive(target, true)
                    print('[NCN][combat] aggression: ' .. (ok and 'applied' or 'FAILED'))
                    CR.Report(target)
                end
            end

            -- THE COMBAT RANK (npc-combat-archetype.md §7): filed and written onto the record by the kit;
            -- the body takes it at its next spawn, which Rebuild forces.
            ImGui.Text('Combat rank')
            local function rankRead(id, target)
                local k, why = require('NCNNatives').ReadKit(id, require('identity/Eid').Of(target))
                local r = k and k.rank
                if not r then _rankLine = 'unread -- ' .. tostring(why); return end
                if type(r.styles) == 'table' then _styles = r.styles end
                local function names(t) return (type(t) == 'table' and #t > 0) and table.concat(t, ',') or '-' end
                _rankLine = ('%s | want %s/%s | record %s %s [%s] | body %s | %s'):format(
                    tostring(r.verdict), r.rank ~= '' and r.rank or '-', r.style ~= '' and r.style or '-',
                    r.record.archetype ~= '' and r.record.archetype or '-', r.record.rarity ~= '' and r.record.rarity or '-',
                    names(r.record.stats), r.body.present and names(r.body.stats) or 'none', tostring(r.why or ''))
                print('[NCN][rank] ' .. id .. ': ' .. _rankLine)
            end
            local function withRankId(fn)
                _pending[#_pending + 1] = function()
                    local target = bodyOf(row)
                    if not target then return end
                    local id = Party.NpcIdOf(target)
                    if not id then print('[NCN][rank] no npcId for this body'); return end
                    fn(id, target)
                end
            end
            ImGui.SetNextItemWidth(S(110))
            local ri = ImGui.Combo('##ncn_rank', _rankIdx - 1, RANKS, #RANKS)
            if type(ri) == 'number' then _rankIdx = ri + 1 end
            ImGui.SameLine()
            if #_styles > 0 then
                ImGui.SetNextItemWidth(S(110))
                local si = ImGui.Combo('##ncn_rank_style', math.min(_styleIdx, #_styles) - 1, _styles, #_styles)
                if type(si) == 'number' then _styleIdx = si + 1 end
                ImGui.SameLine()
            end
            if ImGui.Button('Read##ncn_rank_read', 0, 0) then withRankId(rankRead) end
            ImGui.SameLine()
            if ImGui.Button('Set##ncn_rank_set', 0, 0) then
                withRankId(function(id, target)
                    local rank = _rankIdx > 1 and RANKS[_rankIdx] or ''
                    local r, why = require('NCNNatives').WriteKit(id, target, 'rank',
                        { rank = rank, style = _styles[math.min(_styleIdx, #_styles)] or '' })
                    print(('[NCN][rank] set %s %s -> applied=%s filed=%s%s'):format(id, rank ~= '' and rank or '(none)',
                          tostring(r and r.applied), tostring(r and r.filed),
                          (r and r.why or why) and (' -- ' .. tostring(r and r.why or why)) or ''))
                    rankRead(id, target)
                end)
            end
            ImGui.SameLine()
            -- A delete now and a spawn after: asked of the studio first, or the refusal lands with no body left.
            if ImGui.Button('Rebuild##ncn_rank_rebuild', 0, 0) then
                withRankId(function(id)
                    local with, known = require('NCNNatives').ReadStudioUse()
                    if not known then print('[NCN][rank] the studio could not be asked -- not rebuilt'); return end
                    if with ~= '' then print('[NCN][rank] the holo studio is busy with ' .. with .. ' -- not rebuilt'); return end
                    require('NCNNatives').UnsummonCopy(id)
                    require('lib/Cron').After(1.2, function()
                        if not require('Lifecycle').IsActive() then print('[NCN][rank] ' .. id .. ': world went down -- not respawned'); return end
                        require('npc/AIControl').SpawnCopyNearV(id, { follow = true })
                        print('[NCN][rank] rebuilt ' .. id .. ' -- Read again')
                    end)
                end)
            end
            ImGui.TextWrapped(_rankLine)
        end
    end
end

--- Every action the LLM can take, fired by hand -- and the persistence block underneath it.
---
--- These are not second copies of the behaviours. Each button calls _applyAction, the SAME function
--- the model's [ACTION: ...] tag calls: same guards, same workspot check, same follow toggle. A
--- button that re-implemented Follow would be a second copy of the judgement, and this codebase has
--- been bitten by exactly that four times.
---
--- Why it earns its place: the only other way to make an NPC follow is to persuade the model to emit
--- the tag, so testing Follow meant testing the prompt, the model, the parser and the AI command at
--- once. Press the button instead: if they follow, the AI layer is fine and the problem is upstream.
function NpcControl.DrawActions()
    if not section('NPC actions (by hand)',
                   'Follow, join, dismiss, wait, move -- the same code path the LLM\'s [ACTION:] tag takes.') then
        return
    end

    local row = aimedRow()
    if not row then noTarget() return end

    do
        do
            -- From _live, never a fresh read: this is Draw, the render thread (DebugMenu.lua header).
            local nm = (_live and _live.shownName) or '?'
            ImGui.Text('target: ' .. nm .. (row.following and '   [FOLLOWING]' or ''))
            if not _applyAction then
                ImGui.Text('applyAction not wired -- reload all mods.')
            else
                -- Queue to onUpdate: these issue AI commands, and the debug menu draws on the
                -- RENDER thread. Calling into the game from onDraw races the script VM and has
                -- already cost this project a class of wild-pointer CTDs.
                -- force = true: debug buttons bypass the workspot guard (break her out on
                -- purpose). The LLM path never passes it.
                local function act(a)
                    _pending[#_pending + 1] = function()
                        local npc = bodyOf(row)
                        if npc then _applyAction(a, npc, true) end
                    end
                end

                if ImGui.Button('Follow', 0, 0)  then act('follow')  end
                ImGui.SameLine()
                -- `follow`, not `join`: Join is a SPELLING the model may write, and the catalog
                -- resolves it. Apply takes ids only, and a spelling here would fall to the anim
                -- branch and log "Unknown action" (action-catalog.md §7).
                if ImGui.Button('Join', 0, 0)    then act('follow')  end
                ImGui.SameLine()
                -- THE GOODBYE. Drops the roster row and vetoes rediscovery, so it does not undo --
                -- and for a copy it despawns the body too. The reversible body-only door is
                -- Unsummon, on the roster row above.
                if ImGui.Button('Dismiss', 0, 0) then act('leave') end
                ImGui.SameLine()
                -- The PAUSE, next to the goodbye. `wait` pins them on a workspot and suspends the
                -- follow upkeep; they stay in the party and `Follow` puts them back to work.
                if ImGui.Button('Wait here', 0, 0) then act('wait') end

                if ImGui.Button('Move to look-at', 0, 0) then act('move') end
                ImGui.SameLine()
                if ImGui.Button('None (no-op)', 0, 0) then act('none') end
                ImGui.SameLine()
                if ImGui.Button('Distract', 0, 0) then act('distract') end

                -- SHARE LOCATION -> a named pin on the world map. Through act(), so this is the
                -- same path the LLM's [ACTION: Share Location] takes, tell and memory included.
                if ImGui.Button('Share location (pin)', 0, 0) then act('share location') end
                ImGui.SameLine()
                if ImGui.Button('Clear pins', 0, 0) then
                    _pending[#_pending + 1] = function()
                        local n = require('NCNNatives').DropMarkerKind('npc')   -- people only, never a debug marker
                        print('[NCN][mappin] cleared ' .. tostring(n) .. ' person pin(s)')
                    end
                end
                help('Marks where this NPC is STANDING, titled with the name V may see (the\n'
                     .. 'archetype label until they have told V their name). Open the world map\n'
                     .. 'and hover it: the tooltip is ours. Pins are session-only -- a load\n'
                     .. 'clears them, because nothing co-saves them yet.')
                -- Asked on the game thread: this draws on the RENDER thread, where a native call may not run.
                -- Once a second at most; a request the queue dropped is asked again rather than awaited.
                do
                    local now = os.clock()
                    if not _pinsAsked or now - _pinsAsked > 1.0 then
                        _pinsAsked = now
                        _pending[#_pending + 1] = function()
                            local pins, why = require('NCNNatives').ReadPersonPins()
                            if not pins then _pinsText = 'pins: would not read -- ' .. tostring(why); return end
                            local names = {}
                            for _, p in ipairs(pins) do names[#names + 1] = p.who end
                            _pinsText = #names == 0 and 'pins: none' or ('pins: ' .. table.concat(names, ', '))
                        end
                    end
                    ImGui.Text(_pinsText or 'pins: ...')
                end

                -- PHASE TWO, BY HAND. docs/design/action-arguments.md.
                --
                -- The whole chain in one button: build the candidate list off this body, spend one
                -- background call, and let the pick come back through the ordinary `resolved` event.
                -- NOT a second implementation -- it enters at ActionArgs.Begin, exactly where the
                -- [ACTION:] tag enters, so a button that works proves the tag path works.
                --
                -- WHY IT IS WORTH A BUTTON AT ALL: the pick lands SECONDS later, out of band, and
                -- the only other way to see one is to talk an NPC into saying they are hungry. The
                -- status line under it is the answer to "is it thinking, or is it broken" -- a
                -- question the log can only answer after the fact.
                if _ActionArgs then
                    ImGui.Separator()
                    ImGui.Text('phase two -- resolve an action\'s argument')
                    local function resolve(verb)
                        _pending[#_pending + 1] = function()
                            local npc = bodyOf(row)
                            if not npc then return end
                            -- requestId 0: not a turn. The pick is matched on (npcId, verb), so it
                            -- comes back and dispatches exactly as it would mid-conversation.
                            -- No tail: the panel names the verb and nothing else, which is the
                            -- "the model wrote a bare verb" case the resolver exists for.
                            local phase, why = _ActionArgs.Begin(verb, '', npc, 0)
                            print(('[NCN][args] panel "%s": %s -- %s')
                                  :format(verb, tostring(phase), tostring(why)))
                        end
                    end
                    if ImGui.Button('eat (pick food)', 0, 0)         then resolve('eat') end
                    ImGui.SameLine()
                    if ImGui.Button('drink', 0, 0)                   then resolve('drink') end
                    ImGui.SameLine()
                    if ImGui.Button('share contact (pick who)', 0, 0) then resolve('share contact') end
                    if ImGui.Button('reach out (pick who)', 0, 0)    then resolve('reach out') end
                    help('Each button enters at the SAME place the LLM\'s [ACTION: ...] tag does.\n'
                         .. 'One candidate -> it dispatches immediately and spends nothing.\n'
                         .. 'Two or more -> one background call; the pick lands a few seconds\n'
                         .. 'later as a `resolved` event and acts then. "passthrough" means no\n'
                         .. 'call was made (no model, on cooldown, or a body we do not own) --\n'
                         .. 'the action still runs on its default argument.\n'
                         .. 'eat/drink need a body we OWN: promote them, or have them follow.')
                    -- WHAT IS IN FLIGHT, read from OUR table and from the DLL. Two sources because
                    -- they fail differently: a pending row with no native in-flight means the call
                    -- was never placed, which reads identically to "still thinking" without both.
                    local pend = _ActionArgs.Pending and _ActionArgs.Pending() or {}
                    if #pend > 0 then
                        local parts = {}
                        for _, p in ipairs(pend) do
                            parts[#parts + 1] = ('%s (%.1fs)'):format(tostring(p.verb), p.ageSec or 0)
                        end
                        ImGui.Text('waiting on: ' .. table.concat(parts, ', '))
                    else
                        ImGui.Text('waiting on: nothing')
                    end
                    if _NCN and _NCN.ResolveStatus then
                        local st = _NCN.ResolveStatus()
                        if not st then
                            ImGui.Text('resolver: no answer from the DLL (old build? full restart)')
                        elseif st.enabled == false then
                            ImGui.Text('resolver: OFF -- no model wired, every verb keeps its default')
                        else
                            ImGui.Text(('resolver: on, %d in flight, %d calls this session')
                                       :format(#(st.inFlight or {}), tonumber(st.calls) or 0))
                        end
                    end
                end

                -- KEEP HER. A community body cannot leave its spot's world and cannot survive a
                -- load, so "keep" means: store the RECIPE (record + her rolled face) under the id
                -- her memories already use, and re-body her as our copy. Same person, new body.
                -- The id is derived on the GAME thread inside _pending, never here: deriving it
                -- calls into the DLL, and this function runs on the render thread. The draw pass
                -- only reads the owner Bridge sampled.
                -- Keep / Promote / Let them go are in "NPC target and party", beside the verbs.
                local carriedId = carriedOf(row)
                if carriedId or _NCN then
                    -- THE CROWD NAMER (game-assigned-names.md): what speech has offered it this session.
                    if ImGui.Button('Crowd namer status', 0, 0) then
                        _pending[#_pending + 1] = function()
                            if not (_NCN and _NCN.ReadScanNamer) then
                                print('[NCN][namer] status unreadable: NCN not wired')
                                return
                            end
                            local r, why = _NCN.ReadScanNamer()
                            if not r then
                                print('[NCN][namer] status unreadable: ' .. tostring(why))
                                return
                            end
                            print(('[NCN][namer] installed=%s  named %s  declined %s  pending %s (marked %s, '
                                   .. 'V scanning %s)  dropped %s  from V\'s scans %s  scanned-before-seen %s  '
                                   .. 'ticks %s  mean %sus  max %sus  noController %s'):format(
                                  tostring(r.installed), tostring(r.named), tostring(r.declined),
                                  tostring(r.queued), tostring(r.marked), tostring(r.scanning),
                                  tostring(r.dropped), tostring(r.byPlayer), tostring(r.unseenScan),
                                  tostring(r.ticks), tostring(r.meanUs), tostring(r.maxUs),
                                  tostring(r.noController)))
                        end
                    end
                    help('What the crowd namer has done this session. Bodies are offered only when\n'
                         .. 'somebody speaks: V starting a turn, or an NPC line being captured.')
                end

                -- RIDING ALONG. Get in needs V to be sitting in a car ALREADY -- the NPC mounts
                -- the vehicle V is in, and there is no "which car did you mean" to guess at.
                -- They WALK to the door and open it, so give it a few seconds; nothing is broken
                -- if they are not in the seat the instant you click.
                --
                -- The follower is NOT always Panam -- Saul, Mitch and Jackie all follow too, so
                -- this text says "they", not "she". A label that guesses the NPC's gender is
                -- wrong for half the cast.
                -- READ ONLY. Every value below was sampled on the GAME thread by
                -- _refreshVehicles (0.25s cadence). Draw does not scan, does not call IsA, does
                -- not touch a record -- because Draw is the RENDER thread, and game calls there
                -- race the script VM. That is not a theory; it is the documented cause of a class
                -- of CTDs in this project, and the first cut of this very panel did it.
                ImGui.Separator()

                if ImGui.Button('Get in car (with V)', 0, 0) then act('enter vehicle') end
                ImGui.SameLine()
                if ImGui.Button('Get out', 0, 0)            then act('exit vehicle')  end
                ImGui.SameLine()
                if _live.npcInCar then
                    ImGui.Text('(' .. nm .. ' is IN a car)')
                elseif _live.vInCar then
                    ImGui.Text('(V is in a car — ' .. nm .. ' can get in)')
                else
                    ImGui.Text('(V is NOT in a car — "with V" will do nothing)')
                end

                -- The same tail the model writes: in a car it moves them, outside it is where they get in.
                local seatVerb = _live.npcInCar and 'change seat' or 'enter vehicle'
                ImGui.Text(_live.npcInCar and 'Move to:' or 'Get in at:')
                for _, where in ipairs({ 'front', 'back', 'driver' }) do
                    ImGui.SameLine()
                    if ImGui.Button(where .. '##ncn_seat_' .. where, 0, 0) then
                        _pending[#_pending + 1] = function()
                            local npc = bodyOf(row)
                            if npc then _applyAction(seatVerb, npc, { force = true, tail = where }) end
                        end
                    end
                end


                -- TAKE THE WHEEL. A different question from "get in with me": this one needs a
                -- car in the WORLD, not a car under V, and it needs seat_front_left specifically.
                -- If the driver's seat is taken they cannot drive, and we say so rather than
                -- quietly seating them in the back and calling it done.
                if _live.car then
                    if ImGui.Button('Get in NEAREST car as DRIVER', 0, 0) then
                        -- Capture the eid NOW: _live.car is replaced by the next sample, and
                        -- the closure runs a frame later on the game thread.
                        local c = _live.car
                        _pending[#_pending + 1] = function()
                            local npc = bodyOf(row)
                            if not npc then return end
                            local NCN = require('NCNNatives')
                            local r, why = NCN.EnterCar(require('identity/Eid').Of(npc), c, true)
                            if not (type(r) == 'table' and r.ok == true) then
                                print('[NCN][vehicle] enter: ' .. tostring(r and r.why or why))
                            end
                        end
                    end
                    ImGui.SameLine()
                    ImGui.Text(string.format('(%s, %.0fm — %s)',
                        tostring(_live.carName), _live.carDist or -1,
                        tostring(_live.nearSeatSummary or 'seats ?')))
                else
                    ImGui.Text('No car within 30m. (If you are STANDING next to one, the scan is')
                    ImGui.Text('broken, not the world — press "What is around me?" below.)')
                end

                -- Through runProbe, so it lands in data/probe.log; MCP's nearby_objects prints the same.
                if ImGui.Button('What is around me? (probe)', 0, 0) then
                    _pending[#_pending + 1] = function()
                        runProbe('WHAT IS AROUND V', function()
                            return require('debug/McpCommands').NearbyLines(30.0)
                        end, false)
                    end
                end

                ImGui.Text('(Move goes to whatever you are aiming at; Distract needs a second NPC in your sights)')
            end
        end
    end
end
function NpcControl.DrawVfx()
    -- =========================================================================================
    -- VFX — fire the game's own character effects (eye glow / flare / hack visuals) on the aimed
    -- NPC for a bounded time.
    --
    -- Purpose: SEE the effect before anything is wired to it. Every name here is registered in
    -- npc_base.ent, so no asset ships with us -- but no vanilla script ever starts the eye ones
    -- (they are scene/anim driven), so what they look like on a face is the one thing the offline
    -- research could not answer. Look first, then wire (docs/design/npc-eye-vfx.md S6).
    --
    -- The hold field is why this is a panel and not one button: most of these LOOP, so the
    -- duration is the interesting variable and a forgotten loop is a permanently lit NPC.
    -- The DLL owns the hold (npc-eye-vfx.md §11); Draw only enqueues.
    -- =========================================================================================
    if section('VFX (eye glow / flare / hack visuals)',
               'Fire a character effect on the NPC you are aiming at. Aim first, then click.') then
        -- The palette and the count come from the DLL on the game thread; Draw shows the last read.
        local function refresh()
            if not _NCN then print('[NCN][eyefx] the palette would not read -- NCN not wired'); return end
            local t, why = _NCN.BodyEffects()
            if not t then print('[NCN][eyefx] the palette would not read -- ' .. tostring(why)); return end
            _vfx.effects, _vfx.running = t.effects, tonumber(t.running) or 0
        end
        if not _vfx.asked then
            _vfx.asked = true
            _pending[#_pending + 1] = refresh
        end
        if not _vfx.effects then
            ImGui.Text('no effect palette from the DLL yet (the log says why)')
            if ImGui.Button('read again##vfxretry', S(120), 0) then _pending[#_pending + 1] = refresh end
        else
            -- SliderFloat, not InputFloat: the same widget the memory bench uses, so it is known
            -- to exist in this CET build (the Money panel had to guard InputInt for that reason).
            ImGui.SetNextItemWidth(S(240))
            local hv = ImGui.SliderFloat('hold (seconds)##vfx', _vfxHold, 0.0, 20.0)
            if type(hv) == 'number' then _vfxHold = hv end   -- a nil here would break all of Draw
            ImGui.Text(('held (last read): %d    0 = each effect\'s own default    ~ = loops'):format(
                _vfx.running))

            local fx = _vfx.effects
            for i, e in ipairs(fx) do
                if ImGui.Button(e.name .. (e.loop and ' ~' or '') .. '##vfx', S(180), 0) then
                    local nm, hold = e.name, (_vfxHold > 0 and _vfxHold or nil)
                    _pending[#_pending + 1] = function()
                        local npc = _Bodies and _Bodies.LastAimed
                                    and _Bodies.LastAimed() or nil
                        if not IsDefined(npc) then print('[NCN][eyefx] aim at an NPC first'); return end
                        local started, why = _NCN.BodyEffect(npc, nm, hold)
                        print(('[NCN][eyefx] %s -> %s (hold %.1fs)  %s'):format(
                            nm, started and 'started' or ('FAILED: ' .. tostring(why)), hold or e.secs, e.note))
                        refresh()
                    end
                end
                if (i % 3) ~= 0 and i < #fx then ImGui.SameLine() end
            end

            -- HER OWN COLOUR: the identity path (profile override, else a hash of her npcId) --
            -- the same resolve an action tell will use, so what you see here is what will fire.
            ImGui.Separator()
            if ImGui.Button('Her colour', S(180), 0) then
                local hold = (_vfxHold > 0 and _vfxHold or nil)
                _pending[#_pending + 1] = function()
                    local npc = _Bodies and _Bodies.LastAimed
                                and _Bodies.LastAimed() or nil
                    if not IsDefined(npc) then print('[NCN][eyefx] aim at an NPC first'); return end
                    local ok, name, src, why = _NCN.BodyEffectColor(npc, hold)
                    print(('[NCN][eyefx] %s -> %s (%s)%s'):format(
                        tostring((_NCN.NpcIdOf(npc))), tostring(name), tostring(src),
                        ok and '' or ('  FAILED: ' .. tostring(why))))
                    refresh()
                end
            end
            ImGui.SameLine()
            if ImGui.Button('Forget colours', S(140), 0) then
                _pending[#_pending + 1] = function()
                    _NCN.BodyEffectColorReset(); print('[NCN][eyefx] colour cache cleared (profiles re-read)')
                end
            end
            help('Her colour = authored profile vfx.eye_glow, else a hash of her npcId. Derived is ' ..
                 'STABLE (same NPC, same colour, every session) -- it is a hash, not a roll.')

            ImGui.Separator()
            if ImGui.Button('STOP all VFX', 0, 0) then
                _pending[#_pending + 1] = function()
                    print('[NCN][eyefx] stopped ' .. tostring(_NCN.BodyEffectStop()))
                    refresh()
                end
            end
            help('Looping effects are held for "hold" seconds then broken. STOP all is the escape ' ..
                 'hatch: nothing else can find a running effect once its timer is gone.')
        end
    end
end
function NpcControl.DrawMoney()
    -- =========================================================================================
    -- MONEY — move eddies to V (with the on-screen "+€$" popup) or hand some to the aimed NPC.
    --
    -- The popup is the game's OWN: currencyNotification.swift registers a listener on the player
    -- that fires for any non-silent Items.money change, so crediting V through the
    -- TransactionSystem IS the notification -- we never build one. NPC wallets have no listener,
    -- so money handed to an NPC is silent (invisible in vanilla UI), which is correct.
    --
    -- Every button enqueues to _pending: the transfer runs game calls, and Draw is the RENDER
    -- thread. Each button builds the SAME "give money 500" string the LLM emits and hands it to
    -- _applyAction -- the one money-action path (init.lua, applyMoneyAction), guards and memory
    -- write included. A button that called AIControl.GiveMoney* directly would be a second copy of
    -- the who-pays-whom judgement, the bug this codebase keeps paying for. The balance shown is
    -- _live.money, sampled on the game thread by _refreshLive.
    -- =========================================================================================
    if section('Money (eddies)',
               'Transfer eddies to V (shows on screen) or hand some to the NPC you are aiming at.') then
        ImGui.Text(string.format('  V balance: %d eddies', _live.money or 0))

        ImGui.SetNextItemWidth(S(160))
        if ImGui.InputInt then
            _moneyAmount = ImGui.InputInt('amount##ncn_money', _moneyAmount, 100, 1000)
        else
            -- Older CET without InputInt: fall back to a text field parsed to a number.
            local s = ImGui.InputText('amount##ncn_money', tostring(_moneyAmount), 12)
            _moneyAmount = math.floor(tonumber(s) or _moneyAmount)
        end
        if _moneyAmount < 0 then _moneyAmount = 0 end

        if not _applyAction then
            ImGui.Text('applyAction not wired -- reload all mods.')
        else
            -- force = true, like every other by-hand action button (the LLM path never passes it).
            local row = aimedRow()
            -- THE AMOUNT IS THE TAIL, not part of the verb. Apply takes a catalog id; concatenating
            -- the number onto it made a string no id matches, and the direction now comes off the
            -- verb rather than out of a re-parse (action-catalog.md §14).
            -- `optional`: Give V pays V with no NPC to debit, as it did before a body could be gone.
            local function money(a, r, optional)
                local amt = _moneyAmount
                _pending[#_pending + 1] = function()
                    local target = r and bodyOf(r) or nil
                    if not target and not optional then return end
                    _applyAction(a, target, { tail = tostring(amt), force = true })
                end
            end
            -- Same verb, but force=false: this is the LLM path, so V->NPC pops the yes/no card
            -- instead of paying. The one way to test the prompt without the LLM.
            local function moneyAsk(a, r)
                local amt = _moneyAmount
                _pending[#_pending + 1] = function()
                    local target = bodyOf(r)
                    if target then _applyAction(a, target, { tail = tostring(amt) }) end
                end
            end

            -- NPC -> V. Credits V and fires the game's own popup; best-effort debit of the aimed
            -- NPC (a no-op for the usual walletless NPC). This is request #1: "V gets paid".
            if ImGui.Button('Give V this amount', 0, 0) then money('give money', row, true) end

            ImGui.Separator()
            if row then
                -- From _live, never a fresh read: this is Draw, the render thread (file header).
                ImGui.Text('  NPC: ' .. tostring(_live.shownName or 'NPC'))
                -- V -> aimed NPC. "V pays" (request) is a real transfer (V debited, refused if
                -- short); "free" (grant) mints it without charging V. Request #2: give our NPC money.
                if ImGui.Button('Give NPC (V pays)', 0, 0) then money('request money', row) end
                ImGui.SameLine()
                if ImGui.Button('Give NPC (free)', 0, 0)  then money('grant money', row) end
                -- The LLM path: the NPC ASKS V -> pops the yes/no card instead of paying. This
                -- is the only way to test the prompt without waiting for the model to request.
                if ImGui.Button('NPC asks V (prompt)', 0, 0) then moneyAsk('request money', row) end
                -- NPC -> another NPC: the aimed NPC pays the nearest other named NPC.
                if ImGui.Button('Pay another NPC (NPC->NPC)', 0, 0) then money('pay npc', row) end
            else
                ImGui.Text('  (aim at an NPC to hand them eddies)')
            end
        end

        help('Give V: credits V and fires the game\'s own money popup. Any non-silent money change does.')
        help('Give NPC (V pays): real transfer, V is charged and refused if short. (free): no charge.')
        help('NPC asks V (prompt): the LLM path -- pops the yes/no card. Y = pay, N/Esc = refuse.')
        help('Pay another NPC: the aimed NPC pays the nearest OTHER named NPC (conserves money).')
        help('NPC wallets are invisible in vanilla, so giving an NPC money shows no popup -- by design.')
    end
end


function NpcControl.DrawRoles()
    -- =========================================================================================
    -- ROLES — correct what a body reads as, and SHARE the correction.
    --
    -- data/archetypes.json decides a trade by matching substrings against CDPR's recordId /
    -- appearance / community, which were not written to describe one. It is right most of the time
    -- and cannot be right always: Lizzie's barman ships as `wat_kab_foodshop_02`, so no keyword can
    -- read him as a bartender -- the record does not say it. This panel is where a human does.
    --
    -- IT WRITES A REPO FILE, not the co-save, and that is the point. "Mateo is a bartender" is true
    -- in everybody's game. persisted_npcs.archetype is one player's save and reaches nobody.
    --
    -- READ is a BUTTON, not a per-frame sample. NCN.ArchetypeOf walks the record, the appearance and
    -- the persistence system, and Draw is the RENDER thread -- calling into the game from here is
    -- the pattern behind five traced CTDs (file header). The read is enqueued to _pending and the
    -- result is stashed for the next frame to draw.
    -- =========================================================================================
    if section('Roles (what a body reads as)',
               'Override the trade for the NPC you are aiming at, and write it to a shareable file.') then
        local NCN       = require('NCNNatives')

        if ImGui.Button('Read aimed NPC', 0, 0) then
            local row = aimedRow()
            _pending[#_pending + 1] = function()
                local npc = row and bodyOf(row) or nil
                if not npc then _roleRead = { err = 'nothing aimed at' } return end
                local okA, a = pcall(require('NCNNatives').ArchetypeOf, npc)
                if not okA or type(a) ~= 'table' then
                    _roleRead = { err = 'archetype read failed: ' .. tostring(a) }
                    return
                end
                _roleRead = {
                    recordId = tostring(a.recordId or ''), appearance = tostring(a.appearance or ''),
                    community = tostring(a.community or ''), role = tostring(a.role or ''),
                    archetype = tostring(a.archetype or ''), by = tostring(a.overrodeBy or ''),
                    -- WHICH RUNG ANSWERED, and the two inputs to it. Without these the readout
                    -- cannot tell "the faction join fired" from "a keyword happened to match", which
                    -- is the only question this feature has (docs/design/archetype-to-native.md §6).
                    -- `hardened` is here because it is invisible everywhere else: it decides whether
                    -- somebody may be shocked by a killing and nothing on screen ever says so.
                    via = tostring(a.via or ''), faction = tostring(a.faction or ''),
                    hardened = a.hardened == true,
                }
                _roleRead.cur = {
                    byRecord     = { NCN.ReadRoleOverride('byRecord', _roleRead.recordId) },
                    byAppearance = { NCN.ReadRoleOverride('byAppearance', _roleRead.appearance) },
                    byCommunity  = { NCN.ReadRoleOverride('byCommunity', _roleRead.community) },
                }
                _roleChoice = _roleRead.archetype
            end
        end
        help('Aim at somebody first. Reads the exact strings the override keys on.')

        local r = _roleRead
        if not r then ImGui.Text('  (nothing read yet)') return end
        if r.err then ImGui.Text('  ' .. r.err) return end

        ImGui.Text('  reads as: ' .. (r.role ~= '' and r.role or '(nothing)')
                   .. (r.by ~= '' and ('   [OVERRIDDEN by ' .. r.by .. ']') or ''))
        -- '(none)' rather than blank for BOTH: an unreadable affiliation and a civilian render the
        -- same nothing downstream, and a rung that did not answer looks identical to a field the
        -- panel forgot to draw. Say which.
        ImGui.Text(string.format('  answered by: %s   |   faction: %s   |   hardened: %s',
                                 r.via ~= '' and r.via or '(no rung matched)',
                                 r.faction ~= '' and r.faction or '(none read)',
                                 r.hardened and 'YES' or 'no'))
        ImGui.Separator()

        -- THE KEY DECIDES THE BLAST RADIUS, so it is chosen rather than guessed for you. byRecord is
        -- usually what you want -- it corrects every body sharing that record, which is the whole
        -- point for a crowd role like the Jig-Jig bartenders. byNpcId is one named person.
        local keys = {
            { bucket = 'byRecord',     value = r.recordId,   label = 'record (all bodies like this)' },
            { bucket = 'byAppearance', value = r.appearance, label = 'appearance' },
            { bucket = 'byCommunity',  value = r.community,  label = 'community entry' },
        }
        for _, k in ipairs(keys) do
            if k.value ~= '' then
                local cur, known = r.cur[k.bucket][1], r.cur[k.bucket][2]
                ImGui.Text(string.format('  %s = %s%s', k.label, k.value,
                                         not known and '   -> (could not ask the DLL)'
                                         or cur ~= '' and ('   -> ' .. cur) or ''))
            end
        end
        ImGui.Separator()

        -- The picker is the CATALOG, not a free-text box: an id that is not a roles[] row renders
        -- nothing at all, which reads as a broken feature rather than a typo.
        local ids = NCN.RoleIds() or {}
        if #ids == 0 then
            -- NOT a cosmetic empty state: no ids means archetypes.json never loaded, and every body
            -- in the city is reading as nothing. A blank picker would look like a UI bug.
            ImGui.Text('  archetypes.json is not loaded -- no roles to pick, and no NPC has a trade.')
            return
        end
        ImGui.Text('  set role:')
        for i, id in ipairs(ids) do
            if i % 6 ~= 1 then ImGui.SameLine() end
            if ImGui.Button(id .. '##ncn_role_' .. id, 0, 0) then _roleChoice = id end
        end
        ImGui.Text('  chosen: ' .. (_roleChoice ~= '' and _roleChoice or '(none)'))

        for _, k in ipairs(keys) do
            if k.value ~= '' then
                -- Queued like the read: the write and the native both stay off the render thread.
                local function write(roleId, why, verb)
                    _pending[#_pending + 1] = function()
                        local ok, note = NCN.WriteRoleOverride(k.bucket, k.value, roleId, why)
                        _roleNote = (ok and verb or 'FAILED: ') .. tostring(note)
                        print('[NCN][roles] ' .. _roleNote)
                        r.cur[k.bucket] = { NCN.ReadRoleOverride(k.bucket, k.value) }
                    end
                end
                if ImGui.Button('Save to ' .. k.bucket .. '##ncn_role_save_' .. k.bucket, 0, 0) then
                    write(_roleChoice, 'set from the debug panel', 'saved: ')
                end
                ImGui.SameLine()
                -- CLEARING IS THE WAY BACK. Without it a wrong Save is permanent from in game.
                if ImGui.Button('Clear##ncn_role_clr_' .. k.bucket, 0, 0) then
                    write('', '', 'cleared: ')
                end
            end
        end
        if _roleNote ~= '' then ImGui.Text('  ' .. _roleNote) end
        help('Writes the GAME copy of data/npc_roles.json. Copy it over the repo file and commit it '
             .. 'to share -- the next deploy overwrites it (it is backed up first).')
    end
end

-- =============================================================================================
-- NPC BODY — live deform sliders (breast / butt), applied over Boneware to the look-at NPC.
--
-- Draw makes NO game calls here: sliders read BodyShape.View (published on the game thread) and
-- submit a plain-Lua request; BodyShape.Tick hands it to the native, which writes the bones once.
-- Same seam as Bridge, without the _pending queue -- a slider drag emits a request per frame,
-- and the queue drains one per frame, so queued closures would lag a 2-second drag by minutes.
-- =============================================================================================
function NpcControl.DrawBody()
    if section('NPC body (live deform: breast / butt)',
               'Scale deform bones on the NPC you are aiming at, over Boneware. Additive: rides '
               .. 'the live animation. Holds until reset; forgotten on save/load.') then
        local v = _BodyShape.View
        local aim = tostring(_live.shownName or 'nobody')
        ImGui.Text('aiming at: ' .. aim
                   .. (v.target.bound and '' or '   (unshaped -- drag a slider to bind)'))

        ImGui.SetNextItemWidth(S(300))
        local nb = ImGui.SliderFloat('breast##ncn_body_breast', v.target.breast, 0.6, 1.8, '%.2f')
        if type(nb) == 'number' and math.abs(nb - v.target.breast) > 0.001 then
            _BodyShape.Request({ group = 'breast', value = nb, label = aim })
        end
        -- Size and shape are separate axes: shape redistributes the scale toward the lower/
        -- underside bones. It tracks size (big = heavy) until dragged; 'auto' hands it back.
        ImGui.SetNextItemWidth(S(300))
        local ns = ImGui.SliderFloat('shape: perky <-> heavy##ncn_body_shape',
                                     v.target.shape, 0.0, 1.0, '%.2f')
        if type(ns) == 'number' and type(v.target.shape) == 'number'
           and math.abs(ns - v.target.shape) > 0.001 then
            _BodyShape.Request({ group = 'shape', value = ns, label = aim })
        end
        ImGui.SameLine()
        if v.target.shapeAuto == true then
            ImGui.Text('(auto: follows size)')
        elseif ImGui.Button('auto##ncn_body_shape_auto', 0, 0) then
            _BodyShape.Request({ shapeAuto = true })
        end
        ImGui.SetNextItemWidth(S(300))
        local ng = ImGui.SliderFloat('butt##ncn_body_butt', v.target.butt, 0.6, 1.8, '%.2f')
        if type(ng) == 'number' and math.abs(ng - v.target.butt) > 0.001 then
            _BodyShape.Request({ group = 'butt', value = ng, label = aim })
        end
        -- Keep: file the aimed NPC's current shape under their IDENTITY, so it re-applies to
        -- every body that resolves to them (copies, doubles, respawns) for this session.
        if ImGui.Button('Keep on this NPC##ncn_body_keep', 0, 0) then
            _BodyShape.Request({ keep = true })
        end
        ImGui.SameLine()
        ImGui.Text('(session only -- forgotten on save/load)')

        -- ===== TUNING LAB: find the right numbers IN GAME, then bake them into BodyShape.lua.
        -- Edits the module's live weight table (all shaped bodies update at once), plus a raw
        -- translation probe on the C row for the flat-underside problem -- the bone-local axes
        -- are unknowable offline, so "which way is down" is discovered here.
        if ImGui.TreeNode('tuning lab##ncn_body_lab') then
            ImGui.Text('live weight table -- Dump prints numbers to bake into native body/BodyShape.cpp')
            local tw = v.tuning and v.tuning.weights
            local dr = v.tuning and v.tuning.droop
            if tw then
                for _, pid in ipairs({ 'C_top', 'C_bot', 'B_top', 'B_bot', 'butt' }) do
                    local wt = tw[pid]
                    ImGui.SetNextItemWidth(S(150))
                    local nbw = ImGui.SliderFloat('base##ncn_lab_b_' .. pid,
                                                  wt.base, 0.0, 1.6, '%.2f')
                    ImGui.SameLine()
                    ImGui.SetNextItemWidth(S(150))
                    local nhw = ImGui.SliderFloat('heavy##ncn_lab_h_' .. pid,
                                                  wt.heavy, -0.6, 0.6, '%.2f')
                    ImGui.SameLine()
                    ImGui.Text(pid)
                    if type(nbw) == 'number' and type(wt.base) == 'number'
                       and math.abs(nbw - wt.base) > 0.001 then
                        _BodyShape.Request({ tunePair = pid, base = nbw })
                    elseif type(nhw) == 'number' and type(wt.heavy) == 'number'
                       and math.abs(nhw - wt.heavy) > 0.001 then
                        _BodyShape.Request({ tunePair = pid, heavy = nhw })
                    end
                end
            end
            if dr then
                ImGui.Text('droop probe: raw translation on C_top/C_bot (needs a size != 1 bound)')
                local ch = false
                local dx, dy, dz = dr.x, dr.y, dr.z
                ImGui.SetNextItemWidth(S(150))
                local nx = ImGui.SliderFloat('x##ncn_lab_dx', dx, -0.05, 0.05, '%.3f')
                ImGui.SameLine()
                ImGui.SetNextItemWidth(S(150))
                local nyv = ImGui.SliderFloat('y##ncn_lab_dy', dy, -0.05, 0.05, '%.3f')
                ImGui.SameLine()
                ImGui.SetNextItemWidth(S(150))
                local nz = ImGui.SliderFloat('z##ncn_lab_dz', dz, -0.05, 0.05, '%.3f')
                if type(nx) == 'number' and type(dx) == 'number'
                   and math.abs(nx - dx) > 0.0005 then dx, ch = nx, true end
                if type(nyv) == 'number' and type(dy) == 'number'
                   and math.abs(nyv - dy) > 0.0005 then dy, ch = nyv, true end
                if type(nz) == 'number' and type(dz) == 'number'
                   and math.abs(nz - dz) > 0.0005 then dz, ch = nz, true end
                local nm = ImGui.Checkbox('mirror x l/r##ncn_lab_dm', dr.mirror == true)
                -- ONE request for both controls: Request is last-writer-wins, so two separate
                -- sends in a frame would drop one. mirror rides along only when real (stub-nil safe).
                if ch or (type(nm) == 'boolean' and nm ~= (dr.mirror == true)) then
                    _BodyShape.Request({ droop = { x = dx, y = dy, z = dz,
                                                   mirror = (type(nm) == 'boolean') and nm or nil } })
                end
            end
            if ImGui.Button('Dump numbers##ncn_lab_dump', 0, 0) then
                _BodyShape.Request({ dump = true })
            end
            ImGui.SameLine()
            if ImGui.Button('Reset tuning##ncn_lab_reset', 0, 0) then
                _BodyShape.Request({ tuneReset = true })
            end
            ImGui.TreePop()
        end

        if type(v.note) == 'string' and v.note ~= '' then ImGui.Text('  ' .. v.note) end

        -- Crowd roll: everyone in range gets a small deterministic-random shape (hash of their
        -- eid, so re-pressing re-rolls nobody and a re-streamed body keeps its roll). Children
        -- excluded by record; already-shaped bodies (incl. by hand) are never touched.
        if ImGui.Button('Shape nearby crowd (f: breast+butt, m: butt, 20m)##ncn_body_crowd', 0, 0) then
            _BodyShape.Request({ crowd = true })
        end
        ImGui.SameLine()
        -- Continuous mode: the same pass on every ring sweep, so newcomers get shaped as they
        -- stream in. Off by default and forgotten on save/load -- opt-in per world.
        local na = ImGui.Checkbox('auto##ncn_body_crowd_auto', v.autoCrowd == true)
        if type(na) == 'boolean' and na ~= (v.autoCrowd == true) then
            _BodyShape.Request({ crowdAuto = na })
        end

        -- Everybody currently shaped -- the deform holds after you look away, so without this
        -- list there is no way to see who is still carrying one, or to take it off them.
        if #v.entries > 0 then
            ImGui.Separator()
            -- Hand entries get their own rows; the crowd is one line -- 26 rows of
            -- "NC Resident" would bury the entries somebody actually set.
            local crowdN = 0
            for _, e in ipairs(v.entries) do
                if e.kind == 'crowd' then
                    crowdN = crowdN + 1
                else
                    ImGui.Text(('  %-20s breast %.2f   shape %.2f%s   butt %.2f'):format(
                        tostring(e.label), e.breast, e.shape, e.shapeAuto and '(a)' or '   ', e.butt))
                    ImGui.SameLine()
                    if ImGui.Button('Reset##ncn_body_' .. e.key, 0, 0) then
                        _BodyShape.Request({ resetKey = e.key })
                    end
                end
            end
            if crowdN > 0 then
                ImGui.Text(('  + %d crowd bodies (f: breast+butt 1.00-1.20, m: butt 1.00-1.15)')
                           :format(crowdN))
            end
            if ImGui.Button('Reset ALL##ncn_body_all', 0, 0) then
                _BodyShape.Request({ resetAll = true })
            end
        end

        -- Kept identities: the recipes the scan re-applies to every matching body.
        if type(v.recipes) == 'table' and #v.recipes > 0 then
            ImGui.Separator()
            ImGui.Text('kept identities (re-applied to every matching body this session):')
            for _, r in ipairs(v.recipes) do
                ImGui.Text(('  %-16s breast %.2f   shape %.2f   butt %.2f'):format(
                    tostring(r.id), r.breast, r.shape, r.butt))
                ImGui.SameLine()
                if ImGui.Button('Forget##ncn_body_rc_' .. r.id, 0, 0) then
                    _BodyShape.Request({ forget = r.id })
                end
            end
        end
        help('Bones: the chest_front B/C stack and leg_buttock_mscl, leaf deform joints only. '
             .. 'Shape moves scale share from the upper row to the apex/underside bones -- heavy '
             .. 'fills the flat underside; auto couples it to size (big hangs bottom-heavy). '
             .. 'Weights are ShapeTuning::Defaults in native/src/body/BodyShape.cpp.')
    end
end

function NpcControl.Init(d)
    _AIControl, _Bodies, _applyAction = d.AIControl, require('identity/Bodies'), d.applyAction
    _ActionArgs, _NCN = d.ActionArgs, d.NCN
end

return NpcControl
