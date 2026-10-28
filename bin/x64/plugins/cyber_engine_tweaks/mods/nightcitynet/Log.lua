--[[
Log.lua -- everything this mod print()s, on disk, with a timestamp.

WHY. CET's own scripting.log stops forever at 5 MiB. Ours did, on 2026-07-26 15:41, and every
generation before it sits at exactly 5,242,8xx bytes. So for the rest of that session and every
session after, the ONLY record of 524 print() sites was the console overlay -- which scrolls, does
not persist, and cannot be read after a crash. Four defects in one day were found by a person
watching behaviour because there was nothing to grep.

The probes already write their own files (data/probe.log, locprobe.log, ...) for
exactly this reason. This is the same idea for the ACTION path, which had none.

HOW. Install() tees the global print: the original still reaches the CET console, and a copy goes to
data/nightcitynet-lua.log -- the Lua-side twin of the native data/nightcitynet-brain.log. No call
site changes, because 524 of them is not a refactor anybody should do by hand.

IT ALSO GOES THE OTHER WAY. Log.Trace writes to the file and NOT the console, for the lines that are
diagnostics rather than news -- one per body V walks past, one per frame of a retrying flush. Those
belong in something greppable, not in an overlay somebody is watching for something else.

THE CAP IS THE POINT. A log that stops is worse than no log, because it looks like silence rather
than absence -- that is precisely how CET's failure read. So this ROTATES: at the cap the current
file becomes .1 (replacing any previous .1) and a fresh one opens. Two generations, bounded disk,
never a dead logger.
]]

local Log = {}

local PATH     = 'data/nightcitynet-lua.log'
local PREV     = 'data/nightcitynet-lua.1.log'
local CAP      = 4 * 1024 * 1024     -- rotate BELOW CET's 5 MiB, so we never share its failure
local CHECK_N  = 200                 -- lines between size checks; a stat per print is wasteful

local _fh, _realPrint, _installed = nil, nil, false
local _writes, _bytes = 0, 0
local _inWrite = false               -- a failing write must not print its way into recursion

-- The two Trace gates, from config ui.log_trace / ui.log_trace_console (see Log.Configure).
-- DEFAULTS MATTER: an install whose config predates these keys must still get its traces.
local _trace        = true           -- write Trace lines at all
local _traceConsole = false          -- ...and ALSO put them on screen

local function openLog(mode)
    local ok, f = pcall(io.open, PATH, mode)
    return (ok and f) or nil
end

-- Size is tracked, not stat'ed: io's seek on the live handle is the only portable read here, and
-- doing it per line would be a syscall per print.
local function rotateIfNeeded()
    if _bytes < CAP then return end
    if _fh then pcall(function() _fh:close() end) end
    pcall(os.remove, PREV)
    pcall(os.rename, PATH, PREV)
    _fh, _bytes = openLog('w'), 0
    if _fh then
        _fh:write('=== rotated (previous generation: ' .. PREV .. ') ===\n')
        pcall(function() _fh:flush() end)
    end
end

-- The one place bytes reach disk. The print tee and Log.Trace both come through here, so rotation
-- and the recursion guard are counted once rather than in two drifting copies. Returns false when
-- there is no sink, which is how Trace knows the line would otherwise vanish.
local function fileWrite(text)
    if not _fh then return false end
    if _inWrite then return true end
    _inWrite = true
    pcall(function()
        -- THE DATE IS ON EVERY LINE, and this is not tidiness -- it is the single change that would
        -- have prevented three wrong diagnoses on 2026-07-30.
        --
        -- The date used to live ONLY in the session banner, so a line said `16:05:00` and nothing
        -- more. This file spans days (two generations of 4 MiB), so `grep '^16:0'` returns lines from
        -- every day it covers, interleaved with each other, and attributing one to a session means
        -- finding its banner and working in line RANGES. That is a discipline, and a discipline is
        -- something a person under pressure skips: a session end from a previous day was read as this
        -- session's, an entire causal chain was built on it, and the fix shipped with a fictional
        -- explanation. Twice more the same shape -- an earlier day's summon, an earlier day's boot.
        --
        -- Six bytes a line (~200 KB across a full generation) buys `grep '^07-30 16:0'` and makes the
        -- mistake unavailable. Cheap, next to the cost of being confidently wrong about a log.
        local line = os.date('%m-%d %H:%M:%S ') .. text .. '\n'
        _fh:write(line)
        _bytes  = _bytes + #line
        _writes = _writes + 1
        -- Flush every line: a CTD must not eat the last thing said before it, which is usually
        -- the thing worth reading. Same rule the probe logs already follow.
        _fh:flush()
        if _writes % CHECK_N == 0 then rotateIfNeeded() end
    end)
    _inWrite = false
    return true
end

-- Flatten varargs OUTSIDE fileWrite: its pcall'd closure is not a vararg function, so `...` inside
-- it is a different (empty) thing entirely -- legal to write and silently logs blank lines.
local function flatten(...)
    local n, parts = select('#', ...), {}
    for i = 1, n do parts[i] = tostring((select(i, ...))) end
    return table.concat(parts, '\t')
end

--- Tee `print` into our own file. Idempotent: CET's "reload all mods" re-runs init.lua, and
--- wrapping an already-wrapped print would double every line and grow a chain of closures.
function Log.Install()
    if _installed then return false end
    _realPrint = print
    _fh = openLog('a')
    if _fh then
        local ok, size = pcall(function() return _fh:seek('end') end)
        _bytes = (ok and type(size) == 'number') and size or 0
        _fh:write(('\n=== NightCityNet Lua session %s ===\n'):format(os.date('%Y-%m-%d %H:%M:%S')))
        pcall(function() _fh:flush() end)
    end

    print = function(...)                          -- luacheck: ignore 121
        _realPrint(...)
        if not _fh then return end
        fileWrite(flatten(...))
    end

    _installed = true
    return true
end

--- FILE ONLY -- never the CET console. For a line that is a diagnostic rather than news: correct,
--- repetitive, and read afterwards by grepping. The overlay is a fixed number of visible lines
--- shared with every other mod, so one line per body or per frame there costs the lines somebody is
--- actually watching for.
---
--- Falls back to the real print when the file log is not running. A trace with nowhere to go must
--- be loud instead of absent -- silence reading as "it never happened" is the exact failure this
--- module was written for. ui.log_trace=false is the one exception: that is somebody asking for the
--- silence, so it is honoured all the way down and nothing is written anywhere.
function Log.Trace(...)
    if not _trace then return end
    local text  = flatten(...)
    local wrote = fileWrite('[trace] ' .. text)
    if _traceConsole or not wrote then (_realPrint or print)(text) end
end

--- Trace, but UNGATED: for crash instruments, where the last flushed line IS the answer and
--- ui.log_trace must not be able to silence it (same rule as the step-trace file below). File only,
--- loud fallback when the file is not running.
function Log.CrashTrace(...)
    local text = flatten(...)
    if not fileWrite('[trace] ' .. text) then (_realPrint or print)(text) end
end

--- THE FIRST FRAMES AFTER A LOAD, and only those.
---
--- A load-time CTD leaves no Lua error and no stack -- the process is gone. What it leaves is a file,
--- and every line here is flushed as it is written, so the last line IS the last thing that ran. That
--- turns a per-frame, per-step line into an answer, and the window is what makes it affordable:
--- outside it each call costs one integer test. It named AIControl.UpdateTasks on the first repro
--- after it was added (2026-08-04 18:12:59), where three minidumps had named no caller at all.
---
--- ITS OWN FILE, not the main log. ~2400 lines per load is the right price for naming a CTD and the
--- wrong price for reading anything else: in nightcitynet-lua.log it would bury every ordinary
--- diagnostic under two thousand lines of scaffolding on every single load. Same rule the probes
--- already follow (their own files under data/).
---
--- TRUNCATED PER LOAD, not appended. The only question this file answers is "what ran last, this
--- load" -- history is noise, and a fresh file makes the last line unambiguous.
---
--- NOT gated on ui.log_trace. That flag exists so somebody can quiet the ordinary trace lines in the
--- main log; this file is not in their way, and a crash instrument that a config flag can silently
--- disarm is the failure it was built to end.
---
--- Armed and counted down by init.lua -- at the lifecycle gate's opening edge, and once per frame
--- after it. Kept HERE rather than in init.lua so a module further down the call chain can trace
--- inside the same window without init.lua handing the counter down to it.
local STEP_LOG  = 'data/steptrace.log'
local _loadLeft = 0
local _stepFh                     -- held open for the window; a reopen per line is 2400 opens a load

local function stepClose()
    if _stepFh then pcall(function() _stepFh:close() end) end
    _stepFh = nil
end

function Log.ArmLoadTrace(frames)
    _loadLeft = tonumber(frames) or 0
    stepClose()
    if _loadLeft <= 0 then return end
    local ok, f = pcall(io.open, STEP_LOG, 'w')     -- 'w': this load only
    _stepFh = ok and f or nil
    if _stepFh then
        _stepFh:write(('=== step trace: %s, %d frames from the gate opening ===\n')
                      :format(os.date('%Y-%m-%d %H:%M:%S'), _loadLeft))
        _stepFh:flush()
    else
        -- Loud, because a silent instrument is indistinguishable from a step that never ran.
        (_realPrint or print)('[NCN][step] could NOT open ' .. STEP_LOG
                              .. ' -- a CTD in this window will name nothing.')
    end
end

function Log.LoadTraceTick()
    if _loadLeft > 0 then
        _loadLeft = _loadLeft - 1
        if _loadLeft == 0 then stepClose() end      -- window over; stop holding the handle
    end
end

function Log.LoadTraceLeft() return _loadLeft end

--- One line into data/steptrace.log, flushed. Nothing to the main log and nothing to the console.
function Log.LoadTrace(...)
    if _loadLeft <= 0 or not _stepFh then return end
    _stepFh:write(flatten(...) .. '\n')
    _stepFh:flush()                                 -- THE point: the last line must already be on disk
end

--- Where the step trace went, for the panel and for a reader who does not know the file exists.
function Log.StepLogPath() return STEP_LOG end

--- Apply the `ui` config block: ui.log_trace, ui.log_trace_console. Takes the whole block and picks
--- what it owns, so init.lua's config path hands over one table rather than tracking which keys are
--- this module's. A missing key keeps the current value -- an edit to one gate must not silently
--- reset the other. Returns what is now in force, for the log line and the panel.
function Log.Configure(ui)
    if type(ui) == 'table' then
        if type(ui.log_trace)         == 'boolean' then _trace        = ui.log_trace end
        if type(ui.log_trace_console) == 'boolean' then _traceConsole = ui.log_trace_console end
    end
    return _trace, _traceConsole
end

--- Put the real print back. For a clean shutdown, and so a reload starts from a known state.
function Log.Uninstall()
    if not _installed then return end
    if _realPrint then print = _realPrint end     -- luacheck: ignore 121
    if _fh then pcall(function() _fh:close() end) end
    _fh, _installed = nil, false
end

--- Wipe the log. Its own action, so clearing is a decision rather than a side effect of looking.
function Log.Clear()
    if _fh then pcall(function() _fh:close() end) end
    local f = openLog('w')
    if f then pcall(function() f:close() end) end
    _fh, _bytes = openLog('a'), 0
    if _realPrint then _realPrint('[NCN][log] ' .. PATH .. ' cleared') end
end

--- The two gates, for the probes that own their own file and so never pass through fileWrite. ONE switch has to govern every file-only line in the mod, or
--- ui.log_trace is a half-truth: silent in one log and still writing in another.
function Log.TraceGates() return _trace, _traceConsole end

--- {path, lines, bytes, installed} -- for the debug panel, so the log can say whether it is running.
function Log.Stats()
    return { path = PATH, lines = _writes, bytes = _bytes, installed = _installed, cap = CAP,
             trace = _trace, traceConsole = _traceConsole }
end

return Log
