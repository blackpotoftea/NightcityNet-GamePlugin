--[[
Lifecycle.lua — single owner of the mod's session-active state.

WHY THIS EXISTS: executing game/script functions while the engine tears down or
spins up a session (load-save, exit to menu, quit) crashes with an uncatchable
wild indirect call — proven by four identical minidumps, each from a DIFFERENT
ad-hoc-gated caller. The lesson: session-state handling must live in ONE place,
with modules registering their cleanups here, instead of every handler
remembering to disarm every subsystem.

Contract:
  Lifecycle.Init({ GameSession = GameSession })   -- once, in onInit, BEFORE
                                                  -- other GameSession listeners
  Lifecycle.OnDeactivate(cb)  -- cb(reason) runs the moment a transition starts
  Lifecycle.OnActivate(cb)    -- cb() runs once gameplay is safely live again
  Lifecycle.Tick(delta) -> Bool   -- drive from onUpdate; true = safe for game
                                  -- calls. EVERYTHING game-touching in onUpdate
                                  -- must sit behind `if not Tick() then return`.
  Lifecycle.IsActive() -> Bool    -- for handlers outside onUpdate (hotkeys etc.)
  Lifecycle.IsFlatlined() -> Bool -- V is dead and the death screen is up or coming;
                                  -- Tick holds the gate shut until the load
  Lifecycle.IsLoaded() -> Bool, Bool  -- HUD up, load screen dismissed; (value, known)
  Lifecycle.IsPaused() -> Bool    -- a menu, photo mode or a tutorial popup has
                                  -- the game frozen. Anything that models
                                  -- elapsed time must ask: CET keeps ticking
                                  -- with a POSITIVE dt behind a menu, so a
                                  -- delta cannot tell you the world has stopped.

Activation: GameSession.IsLoaded() (precise gameplay-handoff signal) + a short
streaming margin. If that signal never fires (defensive: a dead gate disables
the whole mod, which is worse than a generous margin), a longer plain timer
activates anyway and says so in the console.
Deactivation has FOUR entrances, not two, and the missing pair has misled two
separate changes. GameSession gives OnClean (load-requested), OnLoadData
(load-save) and OnEnd (exit to menu/quit); Tick's backstop below gives
'player-gone' when the player handle goes invalid on a path GameSession missed.
Measured 2026-08-29: in two full days of play the GameSession load reasons fired
ZERO times and 'player-gone' fired 14, every one of them a load. A fast travel
reaches NONE of these -- it does not deactivate at all.
]]

local Lifecycle = {}

local _active = false
local _paused = false
local _settle = 0.0
local _gs                       -- GameSession (injected)
local _onActivate   = {}
local _onDeactivate = {}

local SETTLE_PRIMARY  = 1.5     -- after IsLoaded(): nearby objects still streaming in
local SETTLE_FALLBACK = 5.0     -- IsLoaded() never fired: arm anyway, loudly

-- WHY THE PRIMARY SIGNAL IS NEVER USED. GameSession sets isLoaded from
-- QuestTrackerGameController::OnInitialize (lib/GameSession.lua:571); its other two writers
-- (:583 OnUninitialize, and :142 in refreshCurrentState, which runs once behind `initialized.state`)
-- can only ever CLEAR it, so nothing else can turn it true later.
--
-- ANSWERED, 8 samples over 21 fallback activations (2026-08-30). The signal is LATE, not missing --
-- and it is late by an amount that varies more than the wait itself:
--
--     arrived   7.7s / 11.0s / 13.1s after the 5s fallback armed
--     never     4 sessions, still false at 20s
--
-- Observed in play 2026-09-26: it turns true on the load screen's "press any key", so the wait is the player's.
--
-- So roughly half the time it does not come within 20s at all. **That rules out raising
-- SETTLE_FALLBACK**: no constant is both short enough to avoid delaying every load and long enough
-- to catch the slow half. Whatever fixes this is a different signal, not a bigger number.
--
-- The probe stays because the question it answers reopens whenever GameSession or the HUD changes,
-- but it is OFF now that the distribution is in -- `Lifecycle.SetLateWatch(true)` re-arms it at
-- runtime, no deploy. It watches AFTER activation rather than adding an Observe: a raw Observe is
-- the save-load CTD family (AGENTS.md hazard 5) and Hooks.Gated would suppress it during exactly
-- the window in question.
local LATE_WATCH_S = 20.0
local _lateWatchOn = false
local _lateWatch   = nil        -- seconds since a FALLBACK activation, nil when not watching
local _toldLoaded  = nil        -- the load state native last heard; nil = not told this session

--- Turn the late-signal probe off (or back on) without a deploy. Returns the new state.
function Lifecycle.SetLateWatch(on)
    _lateWatchOn = (on == true)
    if not _lateWatchOn then _lateWatch = nil end
    return _lateWatchOn
end

--- Is this reason a GENUINE LOAD -- a world we will never see again? One home for the answer;
--- `core/Session.h::IsWorldChange` is the native twin and must move with this, and test_lifecycle.lua
--- reads that file to assert they agree.
---
--- ALL FOUR, INCLUDING 'player-gone', and that was measured. In two live logs on 2026-08-29
--- 'load-save' and 'load-requested' fired ZERO times; the only reasons that occur are 'session end'
--- (19) and 'player-gone' (14), and every player-gone is a LOAD -- each followed ~15s later by ACTIVE.
--- A fast travel never reaches deactivate at all. Excluding it left the native epoch idle through the
--- commonest real load. session-epoch.md §2.1.
function Lifecycle.IsWorldChange(reason)
    return reason == 'load-requested' or reason == 'load-save' or reason == 'session end'
        or reason == 'player-gone'
end

-- V FLATLINED HOLDS THE GATE SHUT -- no turn, no voice, no tick below it -- WITHOUT deactivating. The death screen
-- ends only in a load or the main menu, and that deactivate must still find us active, or the epoch never moves.
local _flatlined = false
local _saidFlatlineUnread = false

-- Memoised: a CET require is ~0.25 ms even when loaded, and this read runs every active frame.
local _NCN
local function readFlatlinedNative()
    if _NCN == nil then _NCN = require('NCNNatives') end
    return _NCN.ReadFlatlined()
end

local function readFlatlined()
    local ok, dead = pcall(readFlatlinedNative)
    if not ok and not _saidFlatlineUnread then
        _saidFlatlineUnread = true
        print('[NCN][lifecycle] the flatline read threw: ' .. tostring(dead) .. ' -- treated as alive (said once)')
    end
    return ok and dead == true
end

local function deactivate(reason)
    if not _active and _settle == 0.0 then return end
    _flatlined = false
    _active, _settle = false, 0.0
    _lateWatch = nil   -- a watch left open would charge the next session for this one's wait
    _toldLoaded = nil  -- the next world tells native afresh
    -- EVERY OUTSTANDING BODY REFERENCE DIES HERE, before a single cleanup runs.
    --
    -- This is the one place that knows a world is going away, so it is the one place the session
    -- counter moves. Bumping it invalidates every identity/Bodies ref at once -- without this module
    -- knowing who is holding them, and without the holder having had to register anything. That is
    -- the difference between the rule being enforced and the rule being remembered: the ~20 clears
    -- below this line are each a module that DID remember, and four CTDs on 2026-08-04 were the two
    -- that had not (AIControl's `gaze`, then its `noticed`).
    --
    -- FIRST, not last: a cleanup callback that reads a body must find it already dead, not be racing
    -- the bump. The counter is native's (core/Session.h): it moves first, and the Lua refs take its new
    -- value, so one number means one world on both sides. The reason is relayed UNJUDGED -- one filter,
    -- and it lives in core/Session.h::IsWorldChange.
    local native
    local okN, errN = pcall(function()
        local NCN = require('NCNNatives')
        NCN.SessionBump(reason)
        native = NCN.SessionEpoch()
    end)
    if native == nil then
        print('[NCN][lifecycle] native epoch unread (' .. tostring(okN and 'no answer' or errN)
              .. ') -- the Lua refs count on their own')
    end
    -- Not wrapped: with no answer from native, Bump still moves the counter itself.
    require('identity/Bodies').Bump(native)
    for _, cb in ipairs(_onDeactivate) do pcall(cb, reason) end
    print('[NCN][lifecycle] DEACTIVATED (' .. tostring(reason) .. ')')
end

function Lifecycle.Init(deps)
    _gs = deps.GameSession
    -- The transition entrances. (Registration order matters: init.lua must
    -- call Lifecycle.Init BEFORE adding its own OnLoadData listener, so module
    -- cleanups run before e.g. the memory-snapshot restore.)
    --
    -- Clean fires FIRST and is the only early signal for an IN-GAME load (loading
    -- a save while already in a session): psiberx dispatches it from
    -- LoadGameMenuGameController.LoadSaveInGame the instant the save is picked,
    -- BEFORE the old world tears down. OnLoadData is too late here — it fires
    -- from the NEW player's OnTakeControl — and OnEnd needs GetPlayer()==nil,
    -- which an in-game load does not satisfy. Without Clean the gate stayed
    -- _active through teardown and a stale poll crashed in a freed NPC's
    -- GetTweakDBFullDisplayName (see cet-ondraw-thread-crash memory).
    -- REGISTERING THESE IS WHAT ARMS THE PAUSE SCOPE. GameSession only wires its menu/photo-mode/
    -- tutorial observers for a scope somebody asked for, so unasked its own IsPaused() never moves.
    -- We read the LEVEL, not these edges -- see IsPaused -- because `Resume` is the off event for
    -- BOTH pause and blur, so a popup's blur ending while the pause menu is still up fires it. The
    -- flag they keep is the fallback for when the level cannot be trusted, and nothing else.
    _gs.OnPause(function()  _paused = true  end)
    _gs.OnResume(function() _paused = false end)

    _gs.OnClean(function() deactivate('load-requested') end)
    _gs.OnLoadData(function() deactivate('load-save') end)
    _gs.OnEnd(function() deactivate('session end') end)
end

function Lifecycle.OnActivate(cb)   _onActivate[#_onActivate + 1] = cb end
function Lifecycle.OnDeactivate(cb) _onDeactivate[#_onDeactivate + 1] = cb end
function Lifecycle.IsActive()       return _active and not _flatlined end
--- Is V flatlined -- the death screen up or on its way. The gate is shut until the load that ends it.
function Lifecycle.IsFlatlined()    return _flatlined end
--- Is the HUD up -- the load screen's "press any key" dismissed? GameSession sets this from the quest
--- tracker's OnInitialize, which is why it arrives late on the fallback path. (value, known).
function Lifecycle.IsLoaded()
    if _gs == nil then return false, false end
    local ok, loaded = pcall(_gs.IsLoaded)
    if not ok then return false, false end
    return loaded == true, true
end
--- THE LEVEL, NOT THE EDGES. GameSession keeps `isPaused` as a reconciled boolean and separately
--- dispatches `Resume` for two unrelated axes -- pause and blur -- so a callback pair that tracks
--- the edges reports "running" the moment a blur ends, pause menu still up. The level never has
--- that problem, because only updatePaused writes it.
---
--- Trusted only when GameSession agrees the session is loaded: it derives `isPaused` as
--- `not isLoaded or menuActive`, so on our FALLBACK activation path -- where IsLoaded() never fired,
--- which is exactly the path the original incident took -- a bare level read says frozen forever.
--- There the edge flag is all there is.
function Lifecycle.IsPaused()
    if not _active or _flatlined then return true end
    local loaded, level = false, false
    local ok = pcall(function()
        loaded = _gs ~= nil and _gs.IsLoaded() == true
        level  = _gs ~= nil and _gs.IsPaused() == true
    end)
    if ok and loaded then return level end
    return _paused
end

--- THE FRAME NUMBER, one per onUpdate, for log lines that have to read as an ORDER. The log's
--- timestamps are whole seconds, and a teardown puts three deletes in one of them; +0x53F9D4 has
--- crashed within a second of a studio free nine times and the second could never say which
--- free came last. Counted here because Tick is the one call every game-touching step passes.
local _frame = 0
function Lifecycle.Frame() return _frame end

-- THE LOAD STATE, TOLD TO NATIVE ON CHANGE (core/Session.h LoadState): native cannot ask GameSession
-- itself. The subtitle filter drops the load screen's broadcast on it; the weather holds at the menu.
local function tellLoaded()
    local loaded, known = Lifecycle.IsLoaded()
    local key = known and (loaded and 'loaded' or 'loading') or 'unknown'
    if key == _toldLoaded then return end
    _toldLoaded = key
    local ok, err = pcall(function() require('NCNNatives').NoteLoadState(loaded, known) end)
    if not ok then print('[NCN][lifecycle] telling native the load state threw: ' .. tostring(err)) end
end

-- THE PAUSE, TOLD TO NATIVE ON CHANGE (core/Session.h PauseState): the HUD bar's clock stops on it.
local _toldPaused = nil
local function tellPaused()
    local paused = Lifecycle.IsPaused()
    if paused == _toldPaused then return end
    _toldPaused = paused
    local ok, err = pcall(function() require('NCNNatives').NotePaused(paused, true) end)
    if not ok then print('[NCN][lifecycle] telling native the pause threw: ' .. tostring(err)) end
end

function Lifecycle.Tick(delta)
    _frame = _frame + 1
    -- BACKSTOP: even while active, re-check the player handle every frame. If a
    -- load/teardown begins on a path that fires no GameSession event we caught
    -- (e.g. quick-load), the player handle goes invalid here and we close the
    -- gate immediately — before the per-frame game-state pollers run on stale
    -- handles. IsDefined(GetPlayer()) is a handle-validity check (no script
    -- bytecode), safe in any state.
    if _active then
        if not IsDefined(Game.GetPlayer()) then
            deactivate('player-gone')
            return false
        end
        if _flatlined or readFlatlined() then
            if not _flatlined then print('[NCN][lifecycle] V FLATLINED -- the gate is held shut until the load') end
            _flatlined = true
            tellPaused()   -- IsPaused is true now; the HUD bar's clock must stop with the world
            return false
        end
        tellLoaded()
        tellPaused()
        if _lateWatch then
            _lateWatch = _lateWatch + (tonumber(delta) or 0)
            local late = false
            local ok, err = pcall(function() late = _gs ~= nil and _gs.IsLoaded() == true end)
            if not ok then
                print('[NCN][lifecycle] IsLoaded() THREW during the late watch: ' .. tostring(err))
                _lateWatch = nil
            elseif late then
                print(('[NCN][lifecycle] IsLoaded() turned true %.1fs AFTER the fallback armed -- '
                       .. 'the signal fires LATE, it is not missing'):format(_lateWatch))
                _lateWatch = nil
            elseif _lateWatch >= LATE_WATCH_S then
                print(('[NCN][lifecycle] IsLoaded() still false %.0fs after the fallback armed -- '
                       .. 'not seen within the watch window'):format(LATE_WATCH_S))
                _lateWatch = nil
            end
        end
        return true
    end
    if not IsDefined(Game.GetPlayer()) then
        _settle = 0.0
        return false
    end
    _settle = _settle + (tonumber(delta) or 0)
    local loaded = false
    pcall(function() loaded = _gs ~= nil and _gs.IsLoaded() == true end)
    if (loaded and _settle >= SETTLE_PRIMARY) or _settle >= SETTLE_FALLBACK then
        _active = true
        -- Gameplay is live by definition here. Without this, a session where Resume never arrived
        -- (the fallback path is exactly that case) would start frozen and never thaw.
        _paused = false
        -- A THROWING CALLBACK IS NOT NOTHING. `pcall(cb)` alone made an activation step fail in total
        -- silence -- and these callbacks are long, so a throw near the top skips everything under it.
        -- One bare call in init.lua's callback took the companion rebuild down with it and the only
        -- symptom, minutes later, was a summon reporting FAILED. Say which one and why.
        for i, cb in ipairs(_onActivate) do
            local ok, err = pcall(cb)
            if not ok then
                print('[NCN][lifecycle] activation step ' .. i .. ' of ' .. #_onActivate
                      .. ' FAILED: ' .. tostring(err) .. ' -- everything after it in that callback was '
                      .. 'skipped.')
            end
        end
        -- "investigate" IS ANSWERED, so it stops asking. Measured 2026-08-30 over 8 activations:
        -- the fallback took EVERY ONE of them, and the late watch caught IsLoaded() turning true
        -- 7.7s, 11.0s and 13.1s after the fallback armed, while three more never showed it inside
        -- the 20s window. So the signal is late-or-absent, never early, and the fallback is not a
        -- degraded path -- it is the normal one. What it costs is Lifecycle.IsPaused, which cannot
        -- trust the level read until IsLoaded agrees and runs on the weaker edge flag until then.
        print('[NCN][lifecycle] ACTIVE (' ..
              (loaded and 'session-loaded signal' or
               'fallback timer -- IsLoaded() not up yet; it arrives ~8-13s later or not at all, '
               .. 'and IsPaused runs on the edge flag until it does') .. ')')
        -- Only on the fallback: on the primary path the signal already answered.
        _lateWatch = (_lateWatchOn and not loaded) and 0.0 or nil
    end
    return _active
end

return Lifecycle
