--[[
phone/NpcMenu.lua -- look at somebody who is with V, press interact, and what V can do with them
comes up in the game's own choice list. docs/design/npc-weapon-handoff.md §7b; the hub underneath
is phone/ChoiceHub. NCA's Interactions/ tree, ours:

    <name>
    ├─ Inventory            what the row says they carry, and what is in their hand now
    ├─ Give weapon          → Primary / Secondary → V's weapons, paged
    ├─ Take back <slot>     one per slot on file
    ├─ Draw / Stow          a gun V gave them, else the one their record gives
    └─ Close

EVERY LEAF IS THE DLL'S KIT (NCN.ReadArmory / ArmNpc / DisarmNpc / SendDraw / SendStow / ReadHandableWeapons). The menu owns nothing but "which body is open"; the row, the
record and the hand are theirs, so the [ACTION:] path and the debug panel do the same thing this
does. `Build` is pure -- a context in, a list of {label, callback} out -- which is what the headless
test drives; `Open` is the only thing that reads a body.

THE TRIGGER is NCA's button mode: `ChoiceApply` while the look-at is a party member, refused in
combat and in a car. The press that picked a leaf must not reopen the menu, so opening is latched
until `UI_Apply` releases -- `ChoiceApply` has no release event of its own (NCA init.lua:61-65).
]]

local NpcMenu = {}

local _hub, _party, _kit                    -- injected (Init), so the tree is testable; _kit is NCN
local _screen                               -- injected, optional: the DLL's inventory screen (phone/InvScreen)
local _bodies                               -- injected: identity/Bodies -- a leaf never holds a raw handle
local _open = nil                           -- { npcId, npc, name } while a menu is up
-- Frames left on the latch a leaf set. UI_Apply's release lifts it early, but that event only
-- arrives while an interaction context is up, and the pick just took ours down -- so it also expires.
local _closing = 0
local LATCH_FRAMES = 2
local _enabled = true
local _since = 0                            -- seconds since the look-at was last checked

local PAGE = 12

local ICONS = {
    gun = 'ChoiceCaptionParts.GunIcon', take = 'ChoiceCaptionParts.LootIcon',
    draw = 'ChoiceCaptionParts.DrawWeaponIcon', stow = 'ChoiceCaptionParts.HideWeaponIcon',
    list = 'ChoiceCaptionParts.LootIcon', talk = 'ChoiceCaptionParts.TalkIcon',
}

local function icon(kind)
    local rec
    pcall(function() rec = TweakDBInterface.GetChoiceCaptionIconPartRecord(ICONS[kind] or ICONS.talk) end)
    return rec
end

local function ctype(name)
    local t
    pcall(function() t = gameinteractionsChoiceType[name] end)
    return t
end

function NpcMenu.Init(deps)
    _hub, _party, _kit = deps.ChoiceHub, deps.Party, deps.Kit
    _screen = deps.Screen   -- optional: the inventory screen behind the Gear leaf
    _bodies = deps.Bodies or require('identity/Bodies')
end

function NpcMenu.SetEnabled(b) _enabled = (b ~= false) end
function NpcMenu.IsEnabled() return _enabled end
function NpcMenu.IsOpen() return _open ~= nil end

-- ---------------------------------------------------------------------------------------------
-- The tree. Pure: the context is a plain table, every leaf a callback that names what it did.
-- ---------------------------------------------------------------------------------------------

-- V's rows carry `path` + a localized `name`; a filed row carries `item` and no name, so the path
-- tail is made readable: Items.Preset_Saratoga_Maelstrom -> "Saratoga Maelstrom".
local function weaponLabel(row)
    local name = row.name
    if name == nil or name == '' then
        local path = tostring(row.path or row.item or '?')
        name = path:match('([^.]+)$') or path
        name = name:gsub('^Preset_', ''):gsub('_Default$', ''):gsub('_', ' ')
    end
    if (row.qty or 1) > 1 then name = name .. ' x' .. tostring(row.qty) end
    return name
end

--- Show one page of `items`, the rest behind "More ..." -- NCA's ui.lua, pages of 12.
local function showPaged(title, items)
    if #items <= PAGE + 1 then
        return _hub.Show(title, items)
    end
    local page = {}
    for i = 1, PAGE do page[i] = items[i] end
    local rest = {}
    for i = PAGE + 1, #items do rest[#rest + 1] = items[i] end
    page[#page + 1] = { label = 'More ...', icon = icon('talk'), type = ctype('AlreadyRead'),
                        callback = function() showPaged(title, rest) end }
    return _hub.Show(title, page)
end

--- The weapon page for one slot: V's weapons, each a leaf that arms the open NPC.
--- -> items
function NpcMenu.BuildWeaponPage(ctx, slot)
    local items = {}
    for _, w in ipairs(ctx.weapons or {}) do
        local path = w.path
        items[#items + 1] = { label = weaponLabel(w), icon = icon('gun'), type = ctype('QuestImportant'),
            callback = function() return 'arm', { item = path, slot = slot } end }
    end
    if #items == 0 then
        items[1] = { label = 'V carries no weapon to hand over', icon = icon('talk'), type = ctype('Blueline'),
                     callback = function() return 'close' end }
    end
    return items
end

--- The root. -> items, each callback returning (verb, args) that `Open` dispatches.
--- ctx = { name, filed = { primary = row|nil, secondary = row|nil }, record = NCN.ReadArmory's record|nil,
---         draw = { slot, known }, inHand = item|nil, read = bool, weapons = rows, hasBody = bool }
function NpcMenu.Build(ctx)
    local items = {}
    -- SOMEBODY ON THE GROUND GETS ONE THING AND IT IS FIRST. Guns and inventory are not what you
    -- want from a body at your feet, and the get-up is the only leaf that changes their situation.
    if ctx.down then
        items[#items + 1] = { label = 'Heal', icon = icon('take'), type = ctype('QuestImportant'),
                              callback = function() return 'heal' end }
        items[#items + 1] = { label = 'Close', icon = icon('talk'), type = ctype('AlreadyRead'),
                              callback = function() return 'close' end }
        return items
    end
    -- With the screen there, it IS the inventory: one Gear leaf, and the hub's own Inventory / Give
    -- weapon / Take back tree below is DEPRECATED (2026-09-08) -- offered only when the screen is off
    -- or its reds did not compile, deleted once the screen has been through a few sessions.
    if ctx.screen then
        items[#items + 1] = { label = 'Gear', icon = icon('list'), type = ctype('Blueline'),
                              callback = function() return 'gear' end }
    else
        items[#items + 1] = { label = 'Inventory', icon = icon('list'), type = ctype('Blueline'),
                              callback = function() return 'inventory' end }
        items[#items + 1] = { label = 'Give weapon', icon = icon('gun'), type = ctype('Blueline'),
                              callback = function() return 'slots' end }
        for _, slot in ipairs({ 'primary', 'secondary' }) do
            local w = ctx.filed and ctx.filed[slot] or nil
            -- Their own gun was never V's: taking it would hand V nothing (npc-weapon-handoff.md §4c).
            if w and not (w.recipe and w.recipe.from == 'own') then
                items[#items + 1] = { label = ('Take back %s (%s)'):format(slot, weaponLabel(w)), icon = icon('take'),
                                      type = ctype('QuestImportant'),
                                      callback = function() return 'disarm', { slot = slot } end }
            end
        end
    end
    if ctx.hasBody then
        -- The one draw rule is the DLL's; ctx carries its answer.
        local slot = type(ctx.draw) == 'table' and ctx.draw.slot or nil
        if ctx.read and ctx.inHand then
            items[#items + 1] = { label = 'Stow weapon', icon = icon('stow'), type = ctype('QuestImportant'),
                                  callback = function() return 'stow' end }
        elseif slot then
            items[#items + 1] = { label = 'Draw weapon', icon = icon('draw'), type = ctype('QuestImportant'),
                                  callback = function() return 'draw', { slot = slot } end }
        end
    end
    items[#items + 1] = { label = 'Close', icon = icon('talk'), type = ctype('AlreadyRead'),
                          callback = function() return 'close' end }
    return items
end

--- DEPRECATED 2026-09-08 with the pages below it: the inventory screen (the DLL's phone/InvScreen) does
--- this with the game's own cards. Kept as the fallback while `ui.inventory_screen` can be off.
--- The slot page: which group the gun goes into. -> items
function NpcMenu.BuildSlotPage()
    return {
        { label = 'Primary weapon', icon = icon('gun'), type = ctype('QuestImportant'),
          callback = function() return 'weapons', { slot = 'primary' } end },
        { label = 'Secondary weapon', icon = icon('gun'), type = ctype('QuestImportant'),
          callback = function() return 'weapons', { slot = 'secondary' } end },
        { label = 'Back', icon = icon('talk'), type = ctype('AlreadyRead'),
          callback = function() return 'root' end },
    }
end

--- The inventory page: read-only rows. -> items
function NpcMenu.BuildInventoryPage(ctx)
    local items = {}
    for _, slot in ipairs({ 'primary', 'secondary' }) do
        local w = ctx.filed and ctx.filed[slot] or nil
        if w then
            local how = w.recipe and w.recipe.from
            local from = (how == 'transfer' and "V's own") or (how == 'own' and 'their own') or 'a copy'
            items[#items + 1] = { label = ('%s: %s (%s)'):format(slot, weaponLabel(w), from), icon = icon('gun'),
                                  type = ctype('AlreadyRead'), callback = function() return 'inventory' end }
        end
    end
    if ctx.hasBody then
        local hand = (not ctx.read) and 'could not be read' or (ctx.inHand or 'empty')
        items[#items + 1] = { label = 'In hand: ' .. hand, icon = icon('draw'), type = ctype('AlreadyRead'),
                              callback = function() return 'inventory' end }
    end
    if #items == 0 then
        items[1] = { label = 'Nothing on file', icon = icon('list'), type = ctype('AlreadyRead'),
                     callback = function() return 'inventory' end }
    end
    items[#items + 1] = { label = 'Back', icon = icon('talk'), type = ctype('AlreadyRead'),
                          callback = function() return 'root' end }
    return items
end

-- ---------------------------------------------------------------------------------------------
-- Opening, dispatching, closing.
-- ---------------------------------------------------------------------------------------------

-- `ref` is a Bodies ref everywhere below: a leaf fires frames after the page was built, and a load
-- in between hands a raw handle the next world's slot (hazard 5). Get resolves it, or nil.
local function contextFor(npcId, ref, name)
    local of = _kit.ReadArmory(npcId)
    local player
    pcall(function() player = Game.GetPlayer() end)
    local weapons = {}
    if IsDefined(player) then weapons = _kit.ReadHandableWeapons(player) end
    return {
        name = name, filed = of.filed or {}, record = of.record, draw = of.draw,
        inHand = of.live and of.live.inHand or nil, read = of.live and of.live.read or false,
        weapons = weapons, hasBody = _bodies.Get(ref) ~= nil,
        screen = (_screen ~= nil and _screen.IsEnabled()) == true,
        -- Only a down we can END. `(value, known)`: unreadable is not down.
        down = require('NCNNatives').CheckRecoverable(_bodies.Get(ref)) == true,
    }
end

-- Wrap a page's leaves so a pick closes the hub, latches the press, and dispatches.
local function wire(items, npcId, ref, name)
    local out = {}
    for i, it in ipairs(items) do
        out[i] = { label = it.label, icon = it.icon, type = it.type, callback = function()
            _closing = LATCH_FRAMES
            _hub.Hide()
            local verb, args = it.callback()
            NpcMenu.Dispatch(verb, args or {}, npcId, ref, name)
        end }
    end
    return out
end

local function showPage(title, items, npcId, ref, name)
    return showPaged(title, wire(items, npcId, ref, name))
end

--- What a leaf asked for. Public so the test can drive it without a hub. `ref` is a Bodies ref.
function NpcMenu.Dispatch(verb, args, npcId, ref, name)
    if verb == 'close' then _open = nil; return end
    if verb == 'gear' then
        local ok, why = false, 'no screen'
        if _screen then ok, why = _screen.Open(npcId, _bodies.Get(ref), name) end
        if not ok then print(('[NCN][menu] %s: the inventory screen did not open -- %s'):format(npcId, tostring(why))) end
        _open = nil
        return
    end
    if verb == 'heal' then
        -- Through the roster verb, so the panel button and this door do the same thing.
        local ok, said = require('npc/RosterVerbs').GetUp(npcId)
        print('[NCN][menu] ' .. tostring(said))
        _open = nil
        return ok
    end
    local ctx = contextFor(npcId, ref, name)
    if verb == 'root' then
        showPage(name, NpcMenu.Build(ctx), npcId, ref, name)
    elseif verb == 'inventory' then
        showPage(name .. ' -- inventory', NpcMenu.BuildInventoryPage(ctx), npcId, ref, name)
    elseif verb == 'slots' then
        showPage(name .. ' -- give weapon', NpcMenu.BuildSlotPage(), npcId, ref, name)
    elseif verb == 'weapons' then
        showPage(name .. ' -- ' .. tostring(args.slot), NpcMenu.BuildWeaponPage(ctx, args.slot), npcId, ref, name)
    elseif verb == 'arm' then
        -- draw = false: they carry it and draw it when combat starts; "Draw weapon" is explicit.
        local a, f, why = _kit.ArmNpc(npcId, { item = args.item, slot = args.slot, from = 'transfer', draw = false })
        print(('[NCN][menu] %s: give %s as %s -> applied=%s filed=%s%s'):format(
              npcId, tostring(args.item), tostring(args.slot), tostring(a), tostring(f), why and (' -- ' .. why) or ''))
        _open = nil
    elseif verb == 'disarm' then
        local a, f, why = _kit.DisarmNpc(npcId, args.slot)
        print(('[NCN][menu] %s: take back %s -> applied=%s filed=%s%s'):format(
              npcId, tostring(args.slot), tostring(a), tostring(f), why and (' -- ' .. why) or ''))
        _open = nil
    elseif verb == 'draw' then
        local body = _bodies.Get(ref)
        local ok, why = false, 'the body is gone'
        if body then ok, why = _kit.SendDraw(body, args.slot or 'primary') end
        if not ok then print('[NCN][menu] draw: ' .. tostring(why)) end
        _open = nil
    elseif verb == 'stow' then
        local body = _bodies.Get(ref)
        local ok, why = false, 'the body is gone'
        if body then ok, why = _kit.SendStow(body) end
        if not ok then print('[NCN][menu] stow: ' .. tostring(why)) end
        _open = nil
    else
        print('[NCN][menu] unknown verb ' .. tostring(verb))
        _open = nil
    end
end

--- Open the menu for a body. -> ok, why
function NpcMenu.Open(npc)
    if not _enabled then return false, 'disabled' end
    if not (_hub and _party and _kit) then return false, 'NpcMenu.Init has not run' end
    if not IsDefined(npc) then return false, 'no body' end
    if _open then return false, 'already open' end
    if _closing > 0 then return false, 'the press that closed it is still down' end
    local npcId = _party.NpcIdOf(npc)
    if not npcId then return false, 'no npcId for this body' end
    local name = require('NCNNatives').NameOf(npcId, npc)
    if name == '' then name = 'them' end
    local ref = _bodies.Ref(npc)
    local ctx = contextFor(npcId, ref, name)
    local shown, why = showPage(name, NpcMenu.Build(ctx), npcId, ref, name)
    if not shown then return false, why end
    _open = { npcId = npcId, ref = ref, name = name }
    return true, nil
end

function NpcMenu.Close()
    if _open then _hub.Hide() end
    _open = nil
end

-- Is this somebody the menu is for: a party member, while V is on foot and not fighting.
local function menuTarget()
    local player
    pcall(function() player = Game.GetPlayer() end)
    if not IsDefined(player) then return nil, 'no player' end
    local fighting, mounted = false, nil
    pcall(function() fighting = player:IsInCombat() == true end)
    pcall(function() mounted = Game.GetMountedVehicle(player) end)
    if mounted ~= nil then return nil, 'in a vehicle' end
    local target
    pcall(function() target = Game.GetTargetingSystem():GetLookAtObject(player, true, false) end)
    if not IsDefined(target) then return nil, 'nothing in the look-at' end
    local isNpc = false
    pcall(function() isNpc = target:IsNPC() == true end)
    if not isNpc then return nil, 'not an NPC' end
    if not _party.Is(target) then return nil, 'not with V' end
    -- Combat closes the menu, EXCEPT for somebody on the ground: the only leaf they get is the
    -- get-up, and a firefight is when you need it.
    if fighting and require('NCNNatives').CheckRecoverable(target) ~= true then
        return nil, 'in combat'
    end
    return target, nil
end

--- The input edge, public for the test. `ChoiceApply` pressed opens; `UI_Apply` released lifts
--- the latch a leaf set.
function NpcMenu.OnAction(actionName, actionType)
    if actionName == 'UI_Apply' and actionType == 'BUTTON_RELEASED' then
        _closing = 0
        return
    end
    if not _enabled then return end
    if actionName == 'ChoiceApply' and actionType == 'BUTTON_PRESSED' and not _open and _closing == 0 then
        local target = menuTarget()
        if target then NpcMenu.Open(target) end
    end
end

--- Every frame behind the session gate: run the latch down; while open, close when the look-at
--- leaves them.
function NpcMenu.Tick(dt)
    if _closing > 0 then _closing = _closing - 1 end
    if not _open then return end
    _since = _since + (tonumber(dt) or 0)
    if _since < 0.25 then return end
    _since = 0
    -- By id, never by handle: CET mints a fresh userdata per look-at read, so `~=` is always true.
    local target = menuTarget()
    if not target or _party.NpcIdOf(target) ~= _open.npcId then NpcMenu.Close() end
end

--- The world is going down: nothing of ours may hold a body across it -- the menu's record, and
--- the hub's leaves, which close over refs to it.
function NpcMenu.Reset()
    _open, _closing, _since = nil, 0, 0
    if _hub and _hub.Reset then _hub.Reset() end
end

function NpcMenu.Install()
    Observe('PlayerPuppet', 'OnAction', require('Hooks').Gated(function(_, action)
        local actionName = Game.NameToString(action:GetName(action))
        local actionType = action:GetType(action).value
        NpcMenu.OnAction(actionName, actionType)
    end))
end

return NpcMenu
