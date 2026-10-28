--[[
debug/Ui.lua -- ImGui helpers shared by every debug panel.

Render-thread only and deliberately dependency-free: nothing here may make a game call.
]]

local Ui = {}

-- ImGui has no wrapping for a plain Text; a long diary entry would run off the window and be
-- unreadable, which for a panel whose whole job is READING is a total failure. Hard-wrap on words.
local function wrapped(label, text)
    text = tostring(text or '')
    local width, line = 78, label
    for word in text:gmatch('%S+') do
        if #line + #word + 1 > width then
            ImGui.Text(line)
            line = string.rep(' ', #label) .. word
        else
            line = (line == label or line:match('%s$')) and (line .. word) or (line .. ' ' .. word)
        end
    end
    if line ~= '' then ImGui.Text(line) end
end
-- A coloured status dot helper (green ok / red bad). Falls back to text if the
-- coloured-text API is unavailable in this CET build.
local function statusLine(label, ok, okText, badText)
    local txt = '  ' .. label .. (ok and (okText or 'ok') or (badText or 'MISSING'))
    if ImGui.TextColored then
        if ok then ImGui.TextColored(0.4, 1.0, 0.4, 1.0, txt)
        else       ImGui.TextColored(1.0, 0.4, 0.4, 1.0, txt) end
    else
        ImGui.Text(txt)
    end
end

-- Font-relative scale. CET renders its overlay at a font size that varies per
-- machine (screen resolution + CET's own font-size setting); this menu was laid
-- out against the ~18px default. Multiplying pixel dimensions by S() makes them
-- track the live font, the way scale-aware CET menus (e.g. "Say Something Damn
-- It") do — so inputs/window never end up too narrow on high-DPI / large-font
-- setups. GetTextLineHeight == the font size in ImGui. (Buttons are auto-sized
-- to their labels instead, so their text can never be clipped.)
local _UI_BASE_FONT = 18.0
local function S(px)
    local h = (ImGui.GetTextLineHeight and ImGui.GetTextLineHeight()) or _UI_BASE_FONT
    if not h or h <= 0 then h = _UI_BASE_FONT end
    return math.floor(px * (h / _UI_BASE_FONT) + 0.5)
end
-- Greyed one-line explanation under a section header. A debug panel whose buttons are unlabelled
-- verbs ("FactHook", "RemProbe", "POI") is a panel only its author can use, and only for about a
-- week. Every section says what it is FOR and when you would reach for it.
local function help(text)
    if not pcall(ImGui.TextDisabled, '  ' .. text) then ImGui.Text('  ' .. text) end
end

-- THE SAME EXPLANATION, IN ONE CHARACTER OF PANEL. `help` costs a line of vertical space PER LINE,
-- and the honest hazard notes are the long ones -- "deleting a never-spawned copy crashes the next
-- spawn for that key" is six lines nobody can afford to delete and nobody wants on screen forever.
-- Eight such blocks pushed the buttons off the bottom of the menu.
--
-- So: a `(?)` welded to the end of the row above, and the whole block on hover. Nothing is shortened
-- and nothing is lost -- it is just not shouting when it is not being asked.
--
-- USE help() STILL for the one-liner that says what a section is FOR. That one earns its line: it is
-- read before you know which control you want, and a tooltip you have to find first cannot do it.
--
-- EVERY ImGui CALL IS GUARDED, and the ordering is load-bearing. This runs on the RENDER thread, so
-- a throw here takes the whole panel out -- and a BeginTooltip whose EndTooltip never runs corrupts
-- the ImGui stack for every panel drawn after it. Begin is checked before anything can throw inside
-- it, the lines cannot escape their own pcall, and End is unconditional once Begin succeeded.
local function tip(...)
    local lines = { ... }
    local ok = pcall(function()
        ImGui.SameLine()
        ImGui.TextDisabled('(?)')
    end)
    if not ok then return end
    local hovered = false
    if not pcall(function() hovered = ImGui.IsItemHovered() end) or not hovered then return end
    if not pcall(ImGui.BeginTooltip) then return end
    for _, ln in ipairs(lines) do pcall(ImGui.Text, tostring(ln)) end
    pcall(ImGui.EndTooltip)
end
-- A section: a collapsing header plus its one-line purpose. Returns whether it is open, so the
-- caller renders its body only when it is.
--
-- ImGuiTreeNodeFlags is a CET binding we have not used in this file before. If it is absent,
-- indexing it throws INSIDE Draw -- i.e. on the render thread, every frame, and the whole panel
-- disappears. So resolve it once, defensively, and SAY SO if it is missing: the cost of being wrong
-- is then "sections start collapsed" instead of "the debug menu is gone and you don't know why".
local _defaultOpenFlag = nil
local function defaultOpenFlag()
    if _defaultOpenFlag == nil then
        local ok, v = pcall(function() return ImGuiTreeNodeFlags.DefaultOpen end)
        _defaultOpenFlag = (ok and v) or 0
        if _defaultOpenFlag == 0 then
            print('[NCN][ui] ImGuiTreeNodeFlags.DefaultOpen unavailable — sections will start collapsed')
        end
    end
    return _defaultOpenFlag
end

local function section(title, purpose, openByDefault)
    local open = ImGui.CollapsingHeader(title, openByDefault and defaultOpenFlag() or 0)
    if open and purpose then help(purpose) end
    return open
end

Ui.S, Ui.section, Ui.statusLine, Ui.help, Ui.wrapped = S, section, statusLine, help, wrapped
Ui.tip = tip
return Ui
