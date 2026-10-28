--[[
debug/Perf.lua -- WHERE THE FRAME WENT. A sampling timer for the onUpdate steps and anything else
worth naming.

OFF BY DEFAULT: enabled, every wrapped call pays two os.clock() reads; off, one boolean test.

WALL TIME, not process CPU. MSVC's CRT clock() counts wall time since CRT init -- measured, os.clock()
around a 2-second blocking child returns 2.08 -- so a step stalled on the engine is measured with the
stall in. RESOLUTION IS 1 ms (MSVC CLOCKS_PER_SEC = 1000): an average over many calls is meaningful, a
single sample is quantised, `max`/`last` are +/-1 ms and any sub-millisecond call reads 0.000.

READ IT PER FRAME, not per call: a 40 ms call once a minute is nothing, a 0.4 ms call every frame is
24 ms a second. The report sorts on total and prints per-call and calls-per-frame beside it.

AND READ THE LONGEST-FRAMES LIST, which answers the question no average can: `max` is ONE sample, so
a 192 ms frame in the table might have happened once or forty times. Frame() measures the gap between
consecutive onUpdate entries -- the WHOLE frame, engine included -- and keeps the longest, with our
measured Lua time beside each. A low Lua value does not exclude native ticks or engine hooks.

A NUMBER WITHOUT A BUDGET DECIDES NOTHING, which is why Summary() exists: six millisecond columns
say how much and never whether it is bad. Summary puts our own self time against one 60 fps frame
and counts how many frames dropped, and Blame() says whether a long frame may name one of our jobs
at all -- the list ranks on frame LENGTH, so without it a 200 ms engine stall prints 0.2 ms of Cron
beside it and reads as an accusation.
]]

local Perf = {}

local json = require('lib/json')

-- One frame at 60 fps. Everything percentage-shaped here is against this; the panel colours on it.
local BUDGET_MS = 1000.0 / 60.0

-- HOW OFTEN, which no average answers. A frame over 33 ms dropped at least one at 60 Hz; one over
-- 100 ms is a stutter somebody felt. Two comparisons a frame, counted rather than inferred from the
-- kept list -- that list is capped at WORST_KEPT and cannot count past it.
local HITCH_MS   = 33.3
local STUTTER_MS = 100.0

-- WHEN A HITCH ROW MAY NAME ONE OF OUR JOBS. Mostly ours, mostly not, and an honest middle rather
-- than a coin flip at the boundary. See Blame.
local OURS_MOSTLY = 0.5
local OURS_LITTLE = 0.2

-- BELOW THIS, A ROW IS NOISE: os.clock resolves to 1 ms, so two thirds of the table reads 0.000 and
-- the eye scrolls past it to reach anything. Collapsed into a count rather than dropped -- "17 rows
-- under the floor" is a fact, an absent row is a question.
local FLOOR_MS = 0.05

-- WHERE A NATIVE ROOT BELONGS IN THE TABLE. The DLL's tree and this one measure the same work from
-- two sides, and apart they are two tables with two denominators and nothing comparable in either.
-- Only the roots need naming; what hangs off them comes with them. The fold itself is the web
-- server's (web/PerfRows.cpp): sent with the snapshot, the tree is never decoded here.
local NATIVE_UNDER = { NearbyNpcs = 'cls:native' }

-- THE LONGEST FRAMES, AND NOTHING ELSE DECIDED. No threshold, no exclusion: a bar has to be picked
-- per machine and gets it wrong both ways -- a fixed 8 ms flagged 1337 of 1338 frames in play, and
-- a 250 ms load ceiling hid a 310 ms stall of our own. The list answers frequency by itself: a 100th
-- place of 190 ms means constant, a 100th place of 20 ms means the worst one was a one-off.
local WORST_KEPT = 100

local _on      = false
local _stats   = {}    -- name -> {calls, total, max, last, frames}
local _frames  = 0
local _t0      = 0.0
-- The hitch side. _frameAt is the previous Frame() clock; the per-frame accumulators are read when
-- the NEXT frame starts (that is when its length is known) and cleared immediately after.
local _frameAt = nil
local _worst   = {}    -- WORST_KEPT rows, descending by frame ms
local _closedFrame = nil  -- the row just closed; a gated native read attaches hook cost below
local _fOurs   = 0.0   -- self time we measured this frame
local _fWorstName, _fWorstDt = nil, 0.0
-- Time spent inside nested Wraps, subtracted from the parent's `self` so the outermost wrapper does
-- not look like the problem while the real hot spot hides inside it.
local _childTime = 0.0
-- Open Begin/End regions: name -> { t, childBefore, parentBefore }. Declared here, beside the rest
-- of the state, because Reset clears it and a local must exist before the function that closes over it.
local _open = {}
-- WHO WAS RUNNING WHEN THIS ONE STARTED, so the report can nest a row under its caller and a
-- dispatcher stops looking like a leaf. FIRST PARENT WINS: a region reached from two call sites
-- would otherwise flap between them every frame, and a row that moves is worse than one slightly
-- misfiled.
local _parent = nil
-- Frames past the two bars above. Counted as they close, because _worst is capped.
local _overHitch, _overStutter = 0, 0
-- When this measurement window started, wall clock. nil until Mark() stamps one.
local _since = nil

--- Turn it on or off. Returns the new state.
function Perf.Enable(on)
    _on = (on == true)
    if _on then Perf.Reset() end
    return _on
end

function Perf.Enabled() return _on end

function Perf.Reset()
    _stats  = {}
    _frames = 0
    _t0     = os.clock()
    _open   = {}     -- a region left open across a reset would charge the new run for the old one
    _frameAt = nil   -- the first frame after a reset has no previous one to measure against
    _worst  = {}
    _closedFrame = nil
    _fOurs, _fWorstName, _fWorstDt = 0.0, nil, 0.0
    _parent = nil
    _overHitch, _overStutter = 0, 0
    _since  = nil    -- Mark re-stamps it; a plain Reset has no stamp to offer
    -- Cleared too: _open goes above, so a Begin open across a Reset loses its End and would leave
    -- this non-zero, making the next parent Wrap over-report its children.
    _childTime = 0.0
end

--- START A MEASUREMENT WINDOW. Reset, plus the wall clock it happened at -- so numbers pasted into
--- a report say WHEN they were taken. "Mark, then walk into the bar" is the whole method, and it is
--- the step that a bare Reset button never managed to suggest.
function Perf.Mark()
    Perf.Reset()
    _since = os.date('%H:%M:%S')
    return _since
end

-- Keep the longest WORST_KEPT frames, descending. The sort runs only when a frame actually makes
-- the list -- sorting 100 rows every frame would make the instrument the thing it is measuring.
local function longer(x, y) return x.frameMs > y.frameMs end
local function noteWorst(row)
    local n = #_worst
    if n >= WORST_KEPT then
        if row.frameMs <= _worst[n].frameMs then return end
        _worst[n] = row
    else
        _worst[n + 1] = row
    end
    table.sort(_worst, longer)
end

--- Count a frame. Called once per onUpdate; the report divides by it.
---
--- ALSO CLOSES THE PREVIOUS FRAME. Its length is only knowable here, at the start of the next one,
--- so the accumulators read below still hold the frame that just ended.
function Perf.Frame()
    if not _on then return end
    local t = os.clock()
    if _frameAt then
        local ms = (t - _frameAt) * 1000.0
        -- Counted here, not derived from _worst: that list is capped at WORST_KEPT, so past 100
        -- dropped frames it can no longer say how many there were -- which is the question.
        if ms >= HITCH_MS   then _overHitch   = _overHitch + 1 end
        if ms >= STUTTER_MS then _overStutter = _overStutter + 1 end
        _closedFrame = { frameMs = ms, oursMs = _fOurs * 1000.0,
                         name = _fWorstName, nameMs = _fWorstDt * 1000.0 }
        noteWorst(_closedFrame)
    else
        _closedFrame = nil
    end
    _frameAt = t
    _fOurs, _fWorstName, _fWorstDt = 0.0, nil, 0.0
    _frames = _frames + 1
end

--- Attach the native hook read to the interval just closed by Frame(). Only the game-thread
--- caller below Lifecycle.Tick may call this; a transition's backlog is discarded there.
function Perf.AttachHookFrame(hookFrame)
    if not _closedFrame or type(hookFrame) ~= 'table' then return end
    _closedFrame.hookMs = (tonumber(hookFrame.totalUs) or 0) / 1000.0
    _closedFrame.hookMaxMs = (tonumber(hookFrame.maxUs) or 0) / 1000.0
    _closedFrame.hookName = hookFrame.maxName
    _closedFrame.hookCalls = hookFrame.calls
end

local function rec(name, dt, nested, parent)
    local s = _stats[name]
    if not s then
        s = { calls = 0, total = 0.0, max = 0.0, last = 0.0, nested = 0.0 }
        _stats[name] = s
    end
    -- First parent wins, and never itself: a re-entrant region filed under its own name would draw
    -- a row nested inside itself forever.
    if s.parent == nil and parent ~= nil and parent ~= name then s.parent = parent end
    s.calls  = s.calls + 1
    s.total  = s.total + dt
    s.last   = dt
    s.nested = s.nested + (nested or 0.0)
    if dt > s.max then s.max = dt end
    -- SELF time on both counts. For the frame total, so a parent and its children are not both
    -- charged; for the worst row, so a hitch names the LEAF that burned -- ranking on total would
    -- hand every stall to whichever dispatcher happens to contain it, which names nothing.
    local self_ = dt - (nested or 0.0)
    _fOurs = _fOurs + self_
    if self_ > _fWorstDt then _fWorstDt, _fWorstName = self_, name end
end

--- TIME ONE CALL. Returns whatever fn returned, and re-throws whatever it threw.
function Perf.Wrap(name, fn, a, b, c)
    if not _on then return fn(a, b, c) end

    -- A pcall, not a straight call: step() pcalls OUTSIDE Wrap, so a throwing job would skip rec()
    -- (absent from the table rather than showing as a row) and leave _childTime at zero, making the
    -- enclosing wrapper over-report its own cost.
    local childBefore  = _childTime
    local parentBefore = _parent
    _childTime = 0.0
    _parent    = name

    local t = os.clock()
    local ok, r1, r2, r3 = pcall(fn, a, b, c)
    local dt = os.clock() - t

    local mine = _childTime
    _childTime = childBefore + dt
    _parent    = parentBefore
    rec(name, dt, mine, parentBefore)

    -- RE-THROWN, not swallowed: the caller's pcall is what reports it.
    if not ok then error(r1, 0) end
    return r1, r2, r3
end

--- THE VARARG FORM, for a callback whose arity is the engine's business rather than ours. Same
--- accounting as Wrap; `pcall(fn, ...)` forwards without building a table, so it allocates nothing.
--- Wrap stays the default because a fixed arity is cheaper to read and covers every onUpdate job.
---
--- IT CARRIES THREE RESULTS, like Wrap. Every hook wrapped with it today is void or single-valued;
--- a fourth return would be dropped silently, so check before naming a handler that has one.
function Perf.WrapVA(name, fn, ...)
    if not _on then return fn(...) end

    local childBefore  = _childTime
    local parentBefore = _parent
    _childTime = 0.0
    _parent    = name

    local t = os.clock()
    local ok, r1, r2, r3 = pcall(fn, ...)
    local dt = os.clock() - t

    local mine = _childTime
    _childTime = childBefore + dt
    _parent    = parentBefore
    rec(name, dt, mine, parentBefore)

    if not ok then error(r1, 0) end
    return r1, r2, r3
end

--- NAME A CALLBACK SOMEBODY ELSE CALLS -- an Observe body, a hook handler. Returns a wrapper to
--- register in place of `fn`, so the call site keeps its shape and no handler body has to be lifted
--- out into a local to be measured.
---
--- The wrapper is built once, at registration, and cannot be `fn` itself: Perf toggles at runtime,
--- long after every hook is installed. Off, it costs one boolean test and one call frame.
function Perf.Named(name, fn)
    return function(...) return Perf.WrapVA(name, fn, ...) end
end

-- THE MANUAL FORM, for a region that is not a function call. Deleted unused once; back because
-- AIControl.UpdateTasks' two follow blocks are inline and lifting them into functions to measure
-- them would be a refactor made to satisfy the instrument.
--
-- NESTS LIKE Wrap, using the same _childTime, so a Begin/End region inside a Wrap (or the reverse)
-- is subtracted from its parent's `self` rather than double-counted.
--
-- AN UNCLOSED Begin IS A LEAK, not a crash: the entry sits on the stack, the next End for that name
-- closes it, and a mismatched name is ignored rather than charged to the wrong row. There is no way
-- to pcall a region, so a throw between the two skips the End -- that is the cost of the manual
-- form and the reason Wrap is the default.
function Perf.Begin(name)
    if not _on then return end
    _open[name] = { t = os.clock(), childBefore = _childTime, parentBefore = _parent }
    _childTime = 0.0
    _parent    = name
end

function Perf.End(name)
    if not _on then return end
    local o = _open[name]
    if not o then return end     -- End without Begin: nothing to charge
    _open[name] = nil
    local dt = os.clock() - o.t
    local mine = _childTime
    _childTime = o.childBefore + dt
    _parent    = o.parentBefore
    rec(name, dt, mine, o.parentBefore)
end

--- THE REPORT, worst first. Returns a list of rows; the caller prints or draws them.
--- `self` is total minus time inside nested Wraps -- a forwarding wrapper against a costly one.
function Perf.Report()
    local rows = {}
    for name, s in pairs(_stats) do
        rows[#rows + 1] = {
            name    = name,
            parent  = s.parent,    -- who called it, for a table that nests rather than a flat sort
            calls   = s.calls,
            total   = s.total,
            self    = s.total - s.nested,
            max     = s.max,
            last    = s.last,
            perCall = (s.calls > 0) and (s.total / s.calls) or 0.0,
            perFrame = (_frames > 0) and (s.total / _frames) or 0.0,   -- the number that matters
            callsPerFrame = (_frames > 0) and (s.calls / _frames) or 0.0,
        }
    end
    table.sort(rows, function(x, y) return x.total > y.total end)
    return rows, _frames, (os.clock() - _t0)
end

--- WHOSE FRAME WAS IT. The longest-frames list ranks on frame LENGTH, and `name` is whichever of
--- our regions burned most in it -- so on a 200 ms engine stall the row still carries 0.2 ms of
--- Cron, and printed beside 200 ms that reads as an accusation. This is the rule that stops it.
---
--- THREE ANSWERS, not two, because the boundary is real: a frame half timed Lua and half outside it is
--- a finding of its own, and rounding it to either side throws that away.
---@return string label, string kind  -- kind: 'ours' | 'partly' | 'theirs'
function Perf.Blame(w)
    if type(w) ~= 'table' then return 'outside timed Lua', 'theirs' end
    local frameMs = tonumber(w.frameMs) or 0.0
    local oursMs  = tonumber(w.oursMs) or 0.0
    -- Nothing timed ran, or the frame has no length to divide by: there is no claim to make.
    if w.name == nil or frameMs <= 0.0 then return 'outside timed Lua', 'theirs' end
    if oursMs >= frameMs * OURS_MOSTLY then return w.name, 'ours' end
    if oursMs <= frameMs * OURS_LITTLE then return 'outside timed Lua', 'theirs' end
    return w.name .. ' (partly)', 'partly'
end

--- THE ONE LINE THAT ANSWERS "IS IT US", which no column in the table does on its own. Sums SELF
--- time across every row -- self, or a parent and its children are both charged -- and puts it
--- against one 60 fps frame.
---@return table {frames, wallS, oursMs, budgetMs, pct, hitches, stutters, hitchMs, stutterMs,
---               worstMs, worstOursMs, since}
function Perf.Summary()
    local ours = 0.0
    for _, s in pairs(_stats) do ours = ours + (s.total - s.nested) end
    local perFrame = (_frames > 0) and (ours / _frames * 1000.0) or 0.0
    local top = _worst[1]
    return {
        frames      = _frames,
        wallS       = os.clock() - _t0,
        oursMs      = perFrame,
        budgetMs    = BUDGET_MS,
        pct         = perFrame / BUDGET_MS * 100.0,
        hitches     = _overHitch,
        stutters    = _overStutter,
        hitchMs     = HITCH_MS,
        stutterMs   = STUTTER_MS,
        worstMs     = top and top.frameMs or 0.0,
        worstOursMs = top and top.oursMs or 0.0,
        since       = _since,
    }
end

--- THE LONGEST FRAMES, which is a different question from the table: not "what costs the most on
--- average" but "which frames dropped, and what was running in them".
--- `worst` is a COPY, like Report's rows: Draw walks it on the render thread while Frame() sorts.
---@return table {frames, kept, worst = {{frameMs, oursMs, name, nameMs}, …}}
function Perf.Hitches()
    local worst = {}
    for i = 1, #_worst do worst[i] = _worst[i] end
    return { frames = _frames, kept = WORST_KEPT, worst = worst }
end

--- THE TABLE AS IT IS READ: one ordered flat list, each parent before its children. ONE shaping,
--- drawn by the web panel's Performance Metrics pane and saved into its zip -- the CET Performance tab
--- draws the verdict and the longest frames only. The DLL's `dll` rows are folded in by /api/perf.
---@return table rows  {name, depth, dll, msFrame, pct, selfMs, callsPerFrame, msCall, maxMs}
---@return number hidden, number floorMs  -- rows left out for being under the clock floor
function Perf.Tree()
    local stats = Perf.Report()
    local byName, kids = {}, {}
    for _, r in ipairs(stats) do byName[r.name] = r end
    for _, r in ipairs(stats) do
        if r.parent and byName[r.parent] then
            kids[r.parent] = kids[r.parent] or {}
            table.insert(kids[r.parent], r)
        end
    end
    -- A row a DLL node is folded under stays listed when it is under the floor, or the node loses its place.
    local hostsNative = {}
    for _, parent in pairs(NATIVE_UNDER) do hostsNative[parent] = true end

    local out, hidden = {}, 0
    local function pctOf(ms) return ms / BUDGET_MS * 100.0 end

    -- A summary row, so a parent's children add up to it: `note` rows have only a name and ms/frame.
    -- `items` names what a small-steps row folded, costliest first: together they can be half the parent.
    local function noteRow(name, depth, msFrame, items)
        if items then table.sort(items, function(x, y) return x.msFrame > y.msFrame end) end
        out[#out + 1] = { name = name, depth = depth, dll = false, note = true, msFrame = msFrame,
                          pct = pctOf(msFrame), selfMs = msFrame, callsPerFrame = 0.0, msCall = 0.0,
                          items = items }
    end

    -- -> the row's ms/frame when it was folded under the floor, nil when it was listed.
    local function walk(r, depth)
        if depth > 6 then return nil end
        local msFrame = r.perFrame * 1000.0
        if msFrame < FLOOR_MS and not kids[r.name] and not hostsNative[r.name] then
            hidden = hidden + 1
            return msFrame, r.name
        end
        local selfMs = (_frames > 0) and (r.self / _frames * 1000.0) or 0.0
        out[#out + 1] = {
            name = r.name, depth = depth, dll = false,
            msFrame = msFrame, pct = pctOf(msFrame),
            selfMs = selfMs,
            callsPerFrame = r.callsPerFrame, msCall = r.perCall * 1000.0,
            maxMs = r.max * 1000.0,
        }
        local smallMs, small, items = 0.0, 0, {}
        for _, c in ipairs(kids[r.name] or {}) do
            local folded, name = walk(c, depth + 1)
            if folded then
                smallMs, small = smallMs + folded, small + 1
                items[#items + 1] = { name = name, msFrame = folded }
            end
        end
        if kids[r.name] then
            noteRow('(between steps)', depth + 1, selfMs)
            if small > 0 then noteRow(('(%d small steps)'):format(small), depth + 1, smallMs, items) end
        end
        return nil
    end

    -- Roots only; Report is already sorted by total, so each level comes out in cost order.
    local smallMs, small, items = 0.0, 0, {}
    for _, r in ipairs(stats) do
        if not (r.parent and byName[r.parent]) then
            local folded, name = walk(r, 0)
            if folded then
                smallMs, small = smallMs + folded, small + 1
                items[#items + 1] = { name = name, msFrame = folded }
            end
        end
    end
    if small > 0 then noteRow(('(%d small rows)'):format(small), 0, smallMs, items) end
    return out, hidden, FLOOR_MS
end

-- How many longest frames the web panel gets.
local WEB_WORST = 20
-- How many of a small-steps row's folded names the pane lists under it, costliest first (debug.js SMALL_LISTED).
local SMALL_LISTED = 10
Perf.SMALL_LISTED = SMALL_LISTED
local PUBLISH_S = 1.0
local _pubAt, _resetsSeen = -math.huge, nil

--- What the web panel's Performance Metrics pane draws: Summary, Blame and Tree, shaped once here.
--- `nativeUnder` rides along for the fold /api/perf does.
function Perf.Snapshot()
    local rows, hidden, floorMs = Perf.Tree()
    local h = Perf.Hitches()
    local worst = {}
    for i, w in ipairs(h.worst) do
        if i > WEB_WORST then break end
        local label, kind = Perf.Blame(w)
        worst[i] = { frameMs = w.frameMs, oursMs = w.oursMs, nameMs = w.nameMs,
                     hookMs = w.hookMs, hookMaxMs = w.hookMaxMs,
                     hookName = w.hookName, hookCalls = w.hookCalls,
                     label = label, kind = kind }
    end
    return { on = true, summary = Perf.Summary(), worst = worst, kept = #h.worst,
             rows = rows, hidden = hidden, floorMs = floorMs, nativeUnder = NATIVE_UNDER }
end

-- MEMOISED: a CET require is not a table lookup (frame-budget.md §1b-2).
local _NCN
local function natives()
    if _NCN == nil then _NCN = require('NCNNatives') end
    return _NCN
end

--- A BUTTON'S half of the DLL switch: set it, and take the reset count this caused in the same
--- frame, or Publish reads the count as a reset from the panel and wipes what was measured since.
function Perf.SyncDll(on, reset)
    local NCN = natives()
    if type(NCN) ~= 'table' or not NCN.ReadProfile then return end
    NCN.ReadProfile(on == true, reset == true)
    local state = NCN.PushLuaPerf and NCN.PushLuaPerf('')
    if state then _resetsSeen = state.resets end
end

--- Once a second, from onUpdate below the gate: follow the DLL recorder's switch and reset (the web
--- panel's buttons land there), then hand it this half. Lua -> native -> /api/perf.
function Perf.Publish()
    local now = os.clock()
    if now - _pubAt < PUBLISH_S then return end
    _pubAt = now
    local NCN = natives()
    if type(NCN) ~= 'table' or not NCN.PushLuaPerf then return end
    local state = NCN.PushLuaPerf('')
    if not state then return end
    if state.on ~= _on then
        Perf.Enable(state.on == true)
    elseif _resetsSeen ~= nil and state.resets ~= _resetsSeen then
        Perf.Mark()   -- Mark, not Reset: the stamp says WHEN the window the pane shows began
    end
    _resetsSeen = state.resets
    -- ASKING IS THE SUBSCRIPTION: the snapshot and the encode are built only while the web Perf pane
    -- polls. They allocated enough to land a 20-250 ms GC pause once a second while recording with
    -- nobody looking. `wanted` absent is an older DLL: build, as before.
    if _on and state.wanted == false then return end
    local snap = { on = false }
    if _on then
        Perf.Begin('publish:snapshot')
        snap = Perf.Snapshot()
        Perf.End('publish:snapshot')
    end
    snap.heapKb = collectgarbage('count')   -- /api/perf's memory.luaHeapMb: a Lua leak against a native one
    Perf.Begin('publish:encode')
    local okJ, blob = pcall(json.encode, snap)
    Perf.End('publish:encode')
    if not okJ then
        print('[NCN][perf] web snapshot not encoded: ' .. tostring(blob))
        return
    end
    NCN.PushLuaPerf(blob)
end

return Perf
