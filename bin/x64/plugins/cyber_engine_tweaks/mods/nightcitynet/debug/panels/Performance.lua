--[[
panels/Performance.lua -- the frame budget's in-game read-out: the two switches and the verdict.

Its own tab because "the game feels slower" is reported from wherever the player happens to be, and a
profiler hidden inside another panel is one nobody switches on. The per-job TABLE, the frame trace and
the per-frame list are the web panel's Performance Metrics pane (frame-trace.md §6); this is what can be
read without a browser: whether Lua is inside one 60 fps frame and how often a frame dropped, plus the
HUD strip's switch (frame-trace.md §5), which draws the frames themselves on screen.

OFF BY DEFAULT and it must stay that way: enabled, every wrapped call pays two os.clock() reads.
]]

local Performance = {}

local _NCN
-- The strip's last answer {wanted, open}, written by _pending on the game thread and only READ here:
-- Draw is the render thread and asks the DLL nothing.
local _strip
local _stripAsked = false

local Ui = require('debug/Ui')
local S = Ui.S
local section = Ui.section
local help = Ui.help
local Bridge = require('debug/Bridge')
local _pending = Bridge.pending
local Perf = require('debug/Perf')

-- When the verdict line turns, as a share of one frame: amber over 3%, red over 10%.
local AMBER_PCT = 3.0
local RED_PCT   = 10.0

local function row(pct, text)
    if pct >= RED_PCT then
        ImGui.TextColored(1.0, 0.35, 0.35, 1.0, text)
    elseif pct >= AMBER_PCT then
        ImGui.TextColored(1.0, 0.75, 0.2, 1.0, text)
    else
        ImGui.Text(text)
    end
end

function Performance.Draw()
    if not section('Performance',
                   'Times every named onUpdate job against one 60 fps frame. Off by default; '
                   .. 'enabling costs two clock reads per wrapped call.', false) then
        return
    end

    local on = Perf.Enabled()
    if ImGui.Button(on and 'Perf: ON##pf' or 'Perf: off##pf', S(90), 0) then
        _pending[#_pending + 1] = function()
            local now = Perf.Enable(not on)
            -- The DLL recorder is the one switch Perf.Publish follows; flip it too or it flips us back.
            Perf.SyncDll(now, true)
            print('[NCN][perf] ' .. (now and 'started (counters reset)' or 'stopped'))
        end
    end
    ImGui.SameLine()
    if not _stripAsked then
        _stripAsked = true
        _pending[#_pending + 1] = function()
            if not (_NCN and _NCN.ReadFrameStrip) then return end
            local s, why = _NCN.ReadFrameStrip()
            if s then _strip = s else print('[NCN][perf] strip: ' .. tostring(why)) end
        end
    end
    local want = _strip and _strip.wanted == true
    local label = (_strip == nil) and 'Strip: ?##fs' or (want and 'Strip: ON##fs' or 'Strip: off##fs')
    if ImGui.Button(label, S(90), 0) then
        _pending[#_pending + 1] = function()
            if not (_NCN and _NCN.WriteFrameStrip) then return end
            local s, why = _NCN.WriteFrameStrip(not want)
            if s then
                _strip = s
                print('[NCN][perf] strip ' .. (s.wanted and 'on' or 'off'))
            else
                print('[NCN][perf] strip: ' .. tostring(why))
            end
        end
    end
    ImGui.SameLine()
    ImGui.TextColored(0.55, 0.55, 0.55, 1.0,
                      'per-job table and frame trace: web panel > Debug > Performance Metrics')
    help('The HUD strip: one bar per frame at the bottom of the screen, our share at its foot, our events '
         .. 'ticked under it. Needs the reds build; it switches itself off and says so if that is missing.')

    if not on then
        ImGui.Text('not running')
        help('Turn it on, then MARK right before the thing you are chasing -- walking into the bar, '
             .. 'summoning somebody -- and read the verdict line. Averaged over a whole session '
             .. 'every number here is diluted by the minutes nothing happened in.')
        return
    end

    ImGui.SameLine()
    -- MARK, NOT RESET: the same clear plus the wall clock it happened at, which turns "walk into the
    -- bar" into a measurement instead of an average over the session.
    if ImGui.Button('Mark##pf', S(70), 0) then
        _pending[#_pending + 1] = function()
            local at = Perf.Mark()
            Perf.SyncDll(Perf.Enabled(), true)
            print('[NCN][perf] window marked at ' .. tostring(at) .. ' (counters reset)')
        end
    end

    -- Read on the draw thread, allowed here for the one reason it is forbidden elsewhere: Perf touches
    -- nothing but its own Lua tables.
    local sum = Perf.Summary()
    ImGui.Separator()
    row(sum.pct, ('LUA %.2f ms/frame -- %.0f%% of %.1f ms (60 fps)'):format(
        sum.oursMs, sum.pct, sum.budgetMs))
    ImGui.Text(('%d frames, %.1fs since %s'):format(sum.frames, sum.wallS, sum.since or 'start'))
    ImGui.Text(('over %.0f ms: %d (%.1f%%)   over %.0f ms: %d   worst %.1f (Lua %.1f)'):format(
        sum.hitchMs, sum.hitches,
        (sum.frames > 0) and (sum.hitches / sum.frames * 100.0) or 0.0,
        sum.stutterMs, sum.stutters, sum.worstMs, sum.worstOursMs))

    help('Lua includes native calls made there. Which frames were the longest and what was on them '
         .. 'is the strip, live, and the Performance Metrics pane per job.')
end

function Performance.Init(deps)
    _NCN = deps and deps.NCN
end

return Performance
