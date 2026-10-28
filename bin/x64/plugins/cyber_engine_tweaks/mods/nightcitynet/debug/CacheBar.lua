--[[
debug/CacheBar.lua -- what this mod draws for the boot jobs the player did not start: the path-cache
build and the quest-voice index (native voice/QuestVoices).

WHY IT IS NOT IN A PANEL. Every other readout lives behind the CET overlay, which is a key the player
has to press, in a window they have to know exists. The path-cache build runs at the MAIN MENU on the
first launch after a mod is installed -- three minutes of disk on a stock install, measured -- and
until it finishes, mesh names come back as bare hashes. Somebody who does not know that is watching a
slow launch with no explanation. This is the explanation.

WHAT IT MAY TOUCH: `Bridge.live.redfs`, and nothing else. onDraw is the RENDER thread, where a game
or script call races the VM -- five wild-pointer CTDs, debug/Bridge.lua's header. The string is
sampled on the game thread by Bridge.IdleTick; this only formats it.

IT SHOWS ITSELF AND HIDES ITSELF. No toggle, because a toggle for a thing that appears once every few
weeks is a toggle nobody will find in time. It draws when the sampled status says a build is running
and at no other moment, which is also the whole of its off switch.
]]

local CacheBar = {}

local Bridge = require('debug/Bridge')
local _live  = Bridge.live

-- ONE STRIKE AND IT STOPS, the same rule ContactWatch.DrawOverlay follows and for the same reason:
-- this shares init.lua's single onDraw with the debug menu, so a throw in here can take that down
-- with it -- and then the menu you would use to investigate is gone. A failure costs one frame, says
-- why, and never fires again this session.
local _dead = false
local function bail(err)
    _dead = true
    print('[NCN][redfs] cache-build bar threw, drawing switched OFF for this session: '
          .. tostring(err))
end

-- The boot jobs on the depot, each a line of NCN_DepotStatus:
--   "cache build: RUNNING 276045/662534 files (41%), 2814 archive(s) left"
--   "quest voices: RUNNING 45000/106659 files (42%), reading mod files"
local JOBS = {
    { prefix = 'cache build:',  title = 'NightCityNet: reading archive names',
      note = 'One-off, after a mod changes. Safe to play; names fill in as it goes.' },
    { prefix = 'quest voices:', title = 'NightCityNet: reading quest voices',
      note = 'Every start, about 20 s on a big mod list. Safe to play.' },
}

-- PARSED, WITH THE TEXT AS THE FALLBACK. The numbers are folded into the status string rather than
-- carried by a native of their own, so this pattern is coupled to how that line is worded. A reword
-- therefore has to degrade to something honest, not to a broken bar: no match means the line is shown
-- verbatim and the bar is skipped. Wrong-looking beats wrong.
local function parse(status)
    if type(status) ~= 'string' then return nil end
    local rows = {}
    for _, job in ipairs(JOBS) do
        local line
        for l in status:gmatch('[^\n]+') do
            if l:sub(1, #job.prefix) == job.prefix then line = l break end
        end
        if line and line:find(job.prefix .. ' RUNNING', 1, true) then
            local seen, total = line:match('RUNNING%s+(%d+)/(%d+)%s+files')
            seen, total = tonumber(seen), tonumber(total)
            rows[#rows + 1] = { job = job, line = line,
                                frac = (seen and total and total > 0) and seen / total or nil }
        end
    end
    return #rows > 0 and rows or nil
end

-- ONE ATTEMPT AT THE REAL BINDING, then text forever. ImGui.ProgressBar appears nowhere else in this
-- repo and a stub cannot prove CET has it -- which is how ImGui.GetDisplaySize took the menu down.
-- Its own pcall, so a miss costs the graphic and not the row.
local _noProgressBar = false
local function drawBar(frac, width)
    if not _noProgressBar then
        if pcall(ImGui.ProgressBar, frac, width, 0) then return end
        _noProgressBar = true
        print('[NCN][redfs] ImGui.ProgressBar unavailable; drawing the bar as text instead')
    end
    -- Twenty cells of plain text. Ugly, and it cannot fail.
    local filled = math.floor(frac * 20 + 0.5)
    if filled < 0 then filled = 0 elseif filled > 20 then filled = 20 end
    ImGui.Text('[' .. string.rep('#', filled) .. string.rep('-', 20 - filled) .. ']  '
               .. math.floor(frac * 100 + 0.5) .. '%')
end

function CacheBar.Draw()
    if _dead then return end
    local rows = parse(_live.redfs)
    if not rows then return end

    -- GetDisplayResolution, NOT ImGui.GetDisplaySize -- the latter does not exist in CET and taking
    -- the whole menu down over it has happened once already (ContactWatch's header).
    local okR, w, h = pcall(GetDisplayResolution)
    if not okR then return bail(w) end
    if type(w) ~= 'number' or w <= 0 or type(h) ~= 'number' or h <= 0 then
        return bail('GetDisplayResolution gave ' .. tostring(w) .. ',' .. tostring(h))
    end

    -- Top right, clear of the main menu's own furniture and of the HUD if a build runs into gameplay
    -- -- it can, since nothing pauses it when a save loads. x is derived from the width so the right
    -- edge stays at 2% whatever the window is set to.
    local ww = w * 0.28
    ImGui.SetNextWindowPos(w - ww - (w * 0.02), h * 0.04)
    ImGui.SetNextWindowSize(ww, 0)
    -- NO AlwaysAutoResize: it overrides SetNextWindowSize above, and then TextWrapped has no width
    -- to wrap against -- ImGui grows the window to the longest line instead of wrapping it. The box
    -- would be as wide as its own longest sentence renders, wherever that lands on screen.
    local flags = ImGuiWindowFlags.NoInputs + ImGuiWindowFlags.NoDecoration
                + ImGuiWindowFlags.NoNav + ImGuiWindowFlags.NoSavedSettings
                + ImGuiWindowFlags.NoFocusOnAppearing

    -- Begin returns (open, shouldDraw); the SECOND is whether to paint. `open` is passed true so CET
    -- always calls the real Begin -- with false it returns early WITHOUT one and the End below is
    -- unbalanced, which surfaces as the game's mouse look dying rather than as an error.
    --
    -- Begin/End sit OUTSIDE the pcall on purpose: a pcall spanning them swallows the End on a throw,
    -- which is that same leak by another route.
    local _, visible = ImGui.Begin('##ncn_cache_build', true, flags)
    local okD, errD = true, nil
    if visible then
        okD, errD = pcall(function()
            for _, st in ipairs(rows) do
                ImGui.Text(st.job.title)
                if st.frac then drawBar(st.frac, w * 0.26) end
                ImGui.TextWrapped(st.line)
                -- What a player needs to know: without it, a slow launch has no explanation.
                ImGui.TextWrapped(st.job.note)
            end
        end)
    end
    ImGui.End()
    if not okD then bail(errD) end
end

return CacheBar
