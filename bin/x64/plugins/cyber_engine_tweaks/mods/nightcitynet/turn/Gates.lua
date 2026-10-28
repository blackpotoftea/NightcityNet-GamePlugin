--[[
turn/Gates.lua — MAY A TURN HAPPEN AT ALL.

Five refusals that every entry point has to ask before it starts anything, lifted out of init.lua
where they could not be tested: each one mixes a DECISION with a warning on the HUD, and the HUD is
unreachable from cet/tests. Injected here, so the decision is provable at the desk and the message
is still exactly what the player sees.

Each returns TRUE to mean "refuse this turn", and says so on the HUD and in the log. A refusal the
player cannot see reads as the mod being broken, which is why the message is part of the gate rather
than left to the caller.

WHY THEY ARE TOGETHER. "Can V talk right now" had three answers in three places and six callers each,
so a fourth entry point either remembered all three or silently skipped one. One module, one list.
--]]

local Gates = {}

local Log = require('Log')   -- file-only traces; the HUD/console half stays in warn() below

local NCN, Identity
local _refuseNonHuman = true   -- config `conversation.refuse_non_human`; the key is the OFF switch
local _typeUnreadSaid = {}     -- once per label: an unreadable type passes silently otherwise
local _pauseReadErrorSaid = false

--- Injected, never required: this has to be drivable by a test with no game. The warning is NCN.ShowWarning.
function Gates.Init(d)
    d = d or {}
    NCN             = d.NCN
    Identity        = d.Identity
end

--- `conversation.refuse_non_human`. Absent is ON: only an explicit `false` turns the rule off.
---@return boolean on
function Gates.Configure(tbl)
    _refuseNonHuman = not (type(tbl) == 'table' and tbl.refuse_non_human == false)
    return _refuseNonHuman
end

local function warn(msg, secs, logLine)
    if NCN and NCN.ShowWarning then NCN.ShowWarning(msg, secs) end
    if logLine then print('[NightCityNet] ' .. logLine) end
end

--- The game is running its OWN dialogue or a scene. Ours would talk over it.
---@return boolean blocked
function Gates.SceneBlocks()
    if not (NCN and NCN.IsSceneActive) then return false end
    if not NCN.IsSceneActive() then return false end
    warn('Busy: the game is in dialogue / a scene', 4,
         'turn suppressed: scene tier = ' .. tostring(NCN.SceneTier()))
    return true
end

--- THE BODY CANNOT ANSWER: dead, choked out, or an android switched off.
---
--- NOT `defeated`. Somebody V beat and left conscious on the ground is exactly who
--- `combat.defeated` exists to let V talk to -- measured 2026-08-26 18:32, and closing it here would
--- undo that whole channel. See `Condition::Unresponsive` (core/NpcState.h).
---
--- This gate is NEW because the claim it replaces was false. `DeceasedBlocks` below said
--- "physically-dead bodies are already filtered by NCN.IsActive" -- nothing on the turn
--- path has ever called IsActive, so V could hold a conversation with a corpse and it answered.
---@return boolean blocked
function Gates.UnresponsiveBlocks(target)
    -- A MISSING DEP READS AS "we could not ask", never as "yes" -- the rule every gate in this file
    -- keeps and test_turn_gates asserts by name.
    if not (NCN and NCN.ReadCondition) then return false end
    if not IsDefined(target) then return false end
    local cond = NCN.ReadCondition(require('identity/Eid').Of(target))
    if type(cond) ~= 'table' then return false end   -- could not read: not a refusal, same rule as the guard
    if cond.unresponsive ~= true then return false end
    local term = (type(cond.downTerm) == 'string' and cond.downTerm ~= '') and cond.downTerm or 'not responsive'
    warn('No answer.', 4, 'turn refused: the body is ' .. term)
    return true
end

--- NOT A PERSON: a drone, a mech, an android, an animal -- unless somebody wrote them a profile.
--- Perceived, never speaking: only the TURN is refused. docs/design/non-human-talk.md.
---
--- Two facts, and BOTH must be known: the record's CharacterType is not Human, and no authored file
--- answers to this body's id or label. An unreadable type, a missing dep or a loader that could not
--- be asked is "could not ask" and passes -- the rule every gate in this file keeps. The profile is
--- never asked of a human, and a generated sheet (Keep) is not a profile.
---@return boolean blocked
function Gates.CannotAnswerBlocks(target)
    if not _refuseNonHuman then return false end
    if not (NCN and NCN.MachineOf) then return false end
    if not (Identity and Identity.HasProfile) then return false end
    if not IsDefined(target) then return false end
    local okN, label = pcall(function() return tostring(target:GetTweakDBFullDisplayName(true)) end)
    label = (okN and type(label) == 'string') and label or ''
    local okT, nonHuman, typeKnown, nt = pcall(NCN.MachineOf, target)
    if not okT then nonHuman, typeKnown, nt = false, false, '' end
    nt = type(nt) == 'string' and nt or ''
    if not typeKnown then
        -- Said to the file, once: a pass for "could not read" must be tellable from a pass for human.
        local key = label ~= '' and label or '?'
        if not _typeUnreadSaid[key] then
            _typeUnreadSaid[key] = true
            Log.Trace('[NCN][gate] type unreadable for "' .. key .. '" (' .. tostring(nt) .. ') -- not refused')
        end
        return false
    end
    if not nonHuman then return false end

    -- The id only now, and only for a machine: the one-body door is a boundary crossing.
    local id = ''
    if NCN.DurableIdOf then
        local okI, d = pcall(NCN.DurableIdOf, target)
        if okI and type(d) == 'string' then id = d end
    end
    local okP, has, known = pcall(Identity.HasProfile, id, label)
    if not okP or not known or has then return false end
    -- The TYPE, not the label: the droid's label was "NC Resident", which explains nothing.
    local kind = nt:lower()
    local article = kind:find('^[aeiou]') and 'An' or 'A'
    warn(article .. ' ' .. kind .. " doesn't talk.", 4,
         'turn refused: ' .. (label ~= '' and label or 'this body') .. ' is ' .. kind
         .. ', no profile' .. (id ~= '' and (' (' .. id .. ')') or ''))
    return true
end

--- The three body refusals a turn owes before it starts, in one call so a new entry point cannot
--- pick up one and miss another -- which is how the corpse case survived: five call sites, one gate.
---@return boolean blocked
function Gates.Blocks(target)
    return Gates.UnresponsiveBlocks(target) or Gates.DeceasedBlocks(target)
        or Gates.CannotAnswerBlocks(target)
end

--- The STORY has killed them (world_state `deceased`), or put them out of reach.
---
--- The OFF-SCREEN death the fact records and the world hides, reached through a summoned copy, a
--- name match or an SMS thread. The body in front of V is `UnresponsiveBlocks` above.
---@return boolean blocked
function Gates.DeceasedBlocks(target)
    if not IsDefined(target) or not (NCN and NCN.ReadStoryGate) then return false end
    -- A KEY INTO THE STORY'S OWN NAMES, so it wants the CANONICAL name -- and the record label is
    -- not one. naming.md section 3: it is shared by hundreds of bodies and is sometimes
    -- person-shaped, so matching it against the deceased list can answer for somebody else entirely.
    -- NCN.NameOf needs an npcId this gate is not given; threading one is its own change.
    local okN, name = pcall(function() return tostring(target:GetTweakDBFullDisplayName(true)) end)
    if not (okN and type(name) == 'string' and name ~= '') then return false end

    local gate = NCN.ReadStoryGate('', name)
    if gate.dead then
        warn(name .. ' is dead.', 5,
             'turn refused: ' .. name .. ' is deceased (world_state gate).')
        return true
    end

    -- ALIVE, BUT NOT REACHABLE. Its own answer: "is dead" about somebody the story has only made
    -- MISSING is a lie and a spoiler at once. Same refusal, honest wording.
    if gate.away then
        warn(name .. " isn't reachable.", 5,
             'turn refused: ' .. name .. ' is unreachable -- ' .. gate.why)
        return true
    end
    return false
end

--- Another fullscreen menu (inventory, map, pause, phone) is up.
---
--- Our box pushes ModalPopup, which would stack on top of it, and there is no NPC to target from
--- inside a menu. Ask both layers: the hub can already have the game paused while the IsInMenu
--- blackboard still holds the previous frame. This closes that observable disagreement; the exact
--- callback order behind the reported Inventory/Cyberware lockout still needs a live trace.
---@return boolean blocked
function Gates.MenuBlocks()
    local okMenu, inMenu = pcall(function()
        local defs = Game.GetAllBlackboardDefs()
        local bb   = Game.GetBlackboardSystem():Get(defs.UI_System)
        return bb:GetBool(defs.UI_System.IsInMenu)
    end)
    local okPause, paused = pcall(function()
        return GetSingleton('inkMenuScenario'):GetSystemRequestsHandler():IsGamePaused()
    end)
    if not okPause and not _pauseReadErrorSaid then
        _pauseReadErrorSaid = true
        Log.Trace('[NCN][gate] IsGamePaused unreadable -- menu gate is using UI_System.IsInMenu only: '
                  .. tostring(paused))
    end
    if (okMenu and inMenu) or (okPause and paused) then
        local source = (okMenu and inMenu) and 'UI_System.IsInMenu' or 'IsGamePaused'
        warn('Close the menu first', 3,
             'turn suppressed: a menu is open (' .. source .. ')')
        return true
    end
    return false
end

return Gates
