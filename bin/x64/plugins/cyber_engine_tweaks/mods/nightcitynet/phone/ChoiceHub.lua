--[[
phone/ChoiceHub.lua -- a hub of OURS in the game's own interaction-choice list.

keanuWheeze's "InteractionUI" community snippet (Cyberpunk 2077 Modding Discord, #cet-snippets), as
Night City Allies 1.4.3 ships it (Application/Lib/interactionUI.lua) -- the copy that runs its
reassert from onUpdate. All credit to keanuWheeze. Torn down in docs/research/dedra-joytoy-teardown.md
§1 (Dedra's copy) and night-city-allies.md §10a (this one); what sits above it is
npc-weapon-handoff.md §7b, which lives in phone/NpcMenu.

WHAT IT DOES. The dialogue-choice widget draws whatever the UIInteractions blackboard's
DialogChoiceHubs holds. OnDialogsData is overridden to append ONE hub of ours; scroll and apply are
observed on PlayerPuppet.OnAction and consumed while our hub is selected, with wrap-around into the
vanilla hubs either side; two more overrides stop the game stealing the selection back.

THREE PORT EDITS, each a rule of this repo rather than a change of behaviour:
  * Update() runs from onUpdate behind Lifecycle.Tick -- never onDraw, the render thread
    (memory: cet-ondraw-thread-crash). Dedra's copy runs it from onDraw; NCA's does not.
  * the OnAction observe is Hooks.Gated. The Overrides are NOT: an Override that skips `wrapped`
    suppresses the vanilla method (Hooks.lua's header), so each keeps the pass-through it shipped with.
  * the debug log calls are gone rather than commented.

The state machine below is the library's, variable names kept, so it can be diffed against the
shipped file. `OnAction` is a public function rather than a closure so a headless test can drive it.
]]

local Hooks = require('Hooks')

local ChoiceHub = {}

local H = {
    baseControler = nil,
    hub = nil,
    callbacks = {},
    hubShown = false,
    selectedIndex = 0,
    customHubSelected = false,
    input = false,
    -- 0 = top, 1 = bottom: where the NATIVE selection sits, so a scroll that crosses from our hub
    -- into the vanilla ones lands on the right end without a double step.
    lastNativeIndex = 0,
    shows = 0,   -- counts Show calls: a caller holding the count it got knows whether the hub up is still its own
}

local installed = false

-- ---------------------------------------------------------------------------------------------
-- The blackboard, read and written the way the widget reads it.
-- ---------------------------------------------------------------------------------------------

local function board()
    local ibd = GetAllBlackboardDefs().UIInteractions
    return Game.GetBlackboardSystem():Get(ibd), ibd
end

local function updateSelectedIndex(index)
    local ib, ibd = board()
    ib:SetInt(ibd.SelectedIndex, index)
end

local function updateSelectedHub(id)
    local ib, ibd = board()
    ib:SetInt(ibd.ActiveChoiceHubID, id)
end

local function getDialogChoiceHubs()
    local ibd = GetAllBlackboardDefs().UIInteractions
    if not ibd then return {} end
    local ib = Game.GetBlackboardSystem():Get(ibd)
    if not ib then return {} end
    local variant = ib:GetVariant(ibd.DialogChoiceHubs)
    if not variant then return {} end
    local hubs = FromVariant(variant)
    if not hubs or not hubs.choiceHubs then return {} end
    return hubs.choiceHubs
end

local function getActiveChoiceHubID()
    local ib, ibd = board()
    return ib:GetInt(ibd.ActiveChoiceHubID)
end

local function getSelectedIndex()
    local ib, ibd = board()
    return ib:GetInt(ibd.SelectedIndex)
end

-- The vanilla hub that is active, as {choices, index-in-list}; {} when none is.
local function getActiveHubData()
    local activeID = getActiveChoiceHubID()
    local hubs = getDialogChoiceHubs()
    for key, hub in pairs(hubs) do
        if hub.id == activeID then return { choices = hub.choices, index = key } end
    end
    return {}
end

local function isLastChoiceSelected()
    local data = getActiveHubData()
    if getSelectedIndex() == #(data.choices or {}) - 1 then
        return data.index == #getDialogChoiceHubs()
    end
    return false
end

local function isFirstChoiceSelected()
    local data = getActiveHubData()
    if getSelectedIndex() == 0 then return data.index == 1 end
    return false
end

-- ---------------------------------------------------------------------------------------------
-- Building the hub.
-- ---------------------------------------------------------------------------------------------

local function createChoice(localizedName, icon, choiceType)
    local choice = gameinteractionsvisListChoiceData.new()
    choice.localizedName = localizedName or 'Choice'
    choice.inputActionName = 'None'
    if icon then
        local part = gameinteractionsChoiceCaption.new()
        part:AddPartFromRecord(icon)
        choice.captionParts = part
    end
    if choiceType then
        local choiceT = gameinteractionsChoiceTypeWrapper.new()
        choiceT:SetType(choiceType)
        choice.type = choiceT
    end
    return choice
end

local function createHub(title, choices, activityState)
    local hub = gameinteractionsvisListChoiceHubData.new()
    hub.title = title or 'Title'
    hub.choices = choices or {}
    hub.activityState = activityState or gameinteractionsvisEVisualizerActivityState.Active
    hub.hubPriority = -1
    hub.id = 69420 + math.random(99999)
    return hub
end

local function showHub()
    if not H.hub or not H.baseControler then return false end
    H.hubShown = true
    H.customHubSelected = false
    H.selectedIndex = 0
    H.lastNativeIndex = 0
    local ib, ibd = board()
    local data = ib:GetVariant(ibd.DialogChoiceHubs)
    -- Force a refresh: the OnDialogsData override appends our hub on the way through. The active
    -- index is never moved onto our hub here -- only the player's scroll does that.
    H.baseControler:OnDialogsData(data)
    return true
end

local function hideHub()
    if not H.hub or not H.baseControler then return end
    H.hubShown = false
    H.hub = nil
    local ib, ibd = board()
    local data = ib:GetVariant(ibd.DialogChoiceHubs)
    H.baseControler:OnDialogsData(data)

    if not H.customHubSelected then return end
    H.customHubSelected = false
    local hubs = getDialogChoiceHubs()
    if #hubs ~= 0 then
        -- Back onto the vanilla end the selection last sat on.
        local lastHubIndex, lastNativeChoiceIndex = 1, 0
        if H.lastNativeIndex == 1 then
            lastHubIndex = #hubs
            lastNativeChoiceIndex = #hubs[#hubs].choices - 1
        end
        updateSelectedHub(hubs[lastHubIndex].id)
        updateSelectedIndex(lastNativeChoiceIndex)
    end
end

-- ---------------------------------------------------------------------------------------------
-- Public.
-- ---------------------------------------------------------------------------------------------

--- Show a hub. `items` = { { label, icon = <ChoiceCaptionParts record>|nil, type = <choice type>|nil,
--- callback = fn } … }. Callbacks fire on apply while our hub is selected, after the hub is hidden.
--- -> shown, why
function ChoiceHub.Show(title, items)
    if not installed then return false, 'ChoiceHub.Install has not run' end
    if not H.baseControler then return false, 'the dialogue widget has not initialised yet' end
    if type(items) ~= 'table' or #items == 0 then return false, 'no choices' end
    local choices = {}
    H.callbacks = {}
    for i, it in ipairs(items) do
        choices[#choices + 1] = createChoice(it.label, it.icon, it.type)
        H.callbacks[i] = it.callback
    end
    H.hub = createHub(title, choices)
    H.shows = H.shows + 1
    if not showHub() then return false, 'the hub could not be shown' end
    return true, nil
end

function ChoiceHub.Hide()
    hideHub()
end

function ChoiceHub.IsShown()
    return H.hubShown == true
end

--- Which Show the hub up now came from (a count), nil when none is up.
function ChoiceHub.ShownId()
    return H.hubShown == true and H.shows or nil
end

--- The world is going down: forget the hub and its leaves WITHOUT touching the widget (which is
--- the old world's). Left alone, the OnDialogsData override re-appended the stale hub in the next
--- world and Update re-asserted it, with every leaf closing over a body that no longer exists.
function ChoiceHub.Reset()
    H.hub, H.callbacks = nil, {}
    H.hubShown, H.customHubSelected, H.input = false, false, false
    H.selectedIndex, H.lastNativeIndex = 0, 0
end

--- The input half, public so a test can drive it. `consumer:Consume()` eats the vanilla handling.
function ChoiceHub.OnAction(actionName, actionType, consumer)
    if not H.hubShown then return end

    if actionName == 'ChoiceScrollDown' and actionType == 'BUTTON_PRESSED' then
        if H.input then consumer:Consume(); return end
        if H.customHubSelected then
            if H.selectedIndex == #H.hub.choices - 1 then
                -- Last of ours: wrap onto the first vanilla hub, or stay if there is none.
                H.selectedIndex = 0
                local hubs = getDialogChoiceHubs()
                if #hubs ~= 0 then
                    H.customHubSelected = false
                    updateSelectedHub(hubs[1].id)
                    if H.lastNativeIndex == 0 then H.input = true end
                    if #hubs[1].choices == 1 and #hubs == 1 then H.input = true end
                else
                    consumer:Consume()
                end
            else
                H.selectedIndex = H.selectedIndex + 1
                updateSelectedHub(H.hub.id)
                consumer:Consume()
            end
            updateSelectedIndex(H.selectedIndex)
        else
            if isLastChoiceSelected() then
                consumer:Consume()
                H.customHubSelected = true
                H.selectedIndex = 0
                H.lastNativeIndex = 1
                updateSelectedHub(H.hub.id)
                updateSelectedIndex(H.selectedIndex)
            end
        end
    end

    if actionName == 'ChoiceScrollUp' and actionType == 'BUTTON_PRESSED' then
        if H.input then consumer:Consume(); return end
        if H.customHubSelected then
            if H.selectedIndex == 0 then
                local hubs = getDialogChoiceHubs()
                if #hubs ~= 0 then
                    local hub = hubs[#hubs]
                    H.customHubSelected = false
                    H.selectedIndex = #hub.choices - 1
                    updateSelectedHub(hub.id)
                    if H.lastNativeIndex == 1 then H.input = true end
                    if #hubs[1].choices == 1 and #hubs == 1 then H.input = true end
                else
                    H.selectedIndex = #H.hub.choices - 1
                    consumer:Consume()
                end
            else
                H.selectedIndex = H.selectedIndex - 1
                updateSelectedHub(H.hub.id)
                consumer:Consume()
            end
            updateSelectedIndex(H.selectedIndex)
        else
            if isFirstChoiceSelected() then
                consumer:Consume()
                H.customHubSelected = true
                H.selectedIndex = #H.hub.choices - 1
                H.lastNativeIndex = 0
                updateSelectedHub(H.hub.id)
                updateSelectedIndex(H.selectedIndex)
            end
        end
    end

    if actionName == 'ChoiceApply' and actionType == 'BUTTON_PRESSED' then
        if H.customHubSelected then
            consumer:Consume()
            local cb = H.callbacks[H.selectedIndex + 1]
            if cb then cb() end
        end
        H.input = true
    end
end

--- Every frame, from onUpdate behind the session gate: keep our hub the active one when it is the
--- only one, and notice when the vanilla side moved the selection (looking at a device).
function ChoiceHub.Update()
    if not H.hubShown then H.input = false; return end
    local hubs = getDialogChoiceHubs()
    if H.customHubSelected and #hubs == 0 then
        updateSelectedHub(H.hub.id)
        updateSelectedIndex(H.selectedIndex)
    else
        H.customHubSelected = getActiveChoiceHubID() == H.hub.id
        if #hubs == 0 then
            updateSelectedHub(H.hub.id)
            updateSelectedIndex(0)
            H.customHubSelected = true
            H.selectedIndex = 0
        end
    end
    H.input = false   -- one input per frame
end

--- The hooks, once. The overrides keep their pass-through; the input observe is gated.
function ChoiceHub.Install()
    if installed then return end
    installed = true

    -- Append our hub to whatever the game hands the widget. `wrapped` runs EXACTLY ONCE, outside
    -- the pcall: with it inside, a throw from the vanilla method itself ran it a second time on the
    -- untouched value. A throw in our half is said, and the value goes through untouched.
    Override('InteractionUIBase', 'OnDialogsData', function(_, value, wrapped)
        local out = value
        local ok, err = pcall(function()
            if not H.hubShown then return end
            local data = FromVariant(value)
            local hubs = data.choiceHubs
            table.insert(hubs, H.hub)   -- last, so ours is always at the bottom
            data.choiceHubs = hubs
            out = ToVariant(data)
        end)
        if not ok then print('[NCN][hub] OnDialogsData: our hub was left off -- ' .. tostring(err)) end
        wrapped(out)
    end)

    Observe('InteractionUIBase', 'OnDialogsData', function(this) H.baseControler = this end)
    Observe('InteractionUIBase', 'OnInitialize', function(this) H.baseControler = this end)

    Observe('PlayerPuppet', 'OnAction', Hooks.Gated(function(_, action, consumer)
        if not H.hubShown then return end
        local actionName = Game.NameToString(action:GetName(action))
        local actionType = action:GetType(action).value
        ChoiceHub.OnAction(actionName, actionType, consumer)
    end))

    -- Keep the game from setting an index under us while ours is the only hub.
    Override('InteractionUIBase', 'OnDialogsSelectIndex', function(_, idx, wrapped)
        if H.hubShown and H.customHubSelected and #getDialogChoiceHubs() == 0 then
            if idx ~= H.selectedIndex then return end
        end
        wrapped(idx)
    end)

    -- A device's interaction data flickers the widget while ours is selected.
    Override('InteractionUIBase', 'OnInteractionData', function(_, value, wrapped)
        if H.hubShown and H.customHubSelected then return end
        wrapped(value)
    end)

    Override('dialogWidgetGameController', 'OnDialogsActivateHub', function(_, id, wrapped)
        if H.hubShown and H.customHubSelected and id ~= H.hub.id and #getDialogChoiceHubs() == 0 then
            return
        end
        wrapped(id)
    end)
end

--- Headless only: the state, so a test can assert on it.
function ChoiceHub.__state() return H end

return ChoiceHub
