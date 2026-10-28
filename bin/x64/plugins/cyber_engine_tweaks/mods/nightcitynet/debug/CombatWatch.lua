--- debug/CombatWatch.lua -- the combat watch's face (combat-accounting.md §7). The attack press watches
--- its two bodies; from then the DLL enrols whoever a hit touched, and a read once a second logs what
--- is new. Debug only: nothing registers until an attack press, Stop undoes it.
---
--- All of it is the DLL's -- the listeners, their registration, the enrolling. Every call into it is
--- named first in a flushed crumb, because a native crash is not a Lua error.
local CombatWatch = {}

local NCN = require('NCNNatives')

local KINDS = { 'hitDealt', 'hitTaken', 'miss', 'healthChanged', 'healthLimit', 'healthMin', 'tickRead' }
local SOURCES = { 'listener', 'tick' }
local EVERY_S = 1.0

local _since = 0        -- the last seq a Read printed
local _gen = nil        -- the DLL's watch generation that cursor belongs to
local _timer = nil      -- the read once a second, while the DLL watches anybody
local _said = {}        -- eid -> the read last printed: a body is logged again only when it changes
local _vSaid = nil
local _fullSaid = 0     -- bodies the full watch had turned away when last said
local _straySaid = 0    -- callbacks from listeners no longer ours, when last said

local function crumb(what) require('Log').CrashTrace('[NCN][cwatch] > ' .. what) end

-- A fresh watch in the DLL emptied its ring: start the cursor and every memo over with it.
local function startOver() _since, _gen, _said, _vSaid, _fullSaid, _straySaid = 0, nil, {}, nil, 0, 0 end

-- Bit `b` of a hit's flags (Natives_Combat.cpp kKillingBlow / kDamageRead / kKillingRead). Arithmetic,
-- not `&`: LuaJIT has no bitwise operators.
local function bitSet(v, b) return math.floor((tonumber(v) or 0) / b) % 2 == 1 end

-- A zero damage and an unread one must not print alike.
local function hitNote(e)
    if e.kind ~= 'hitDealt' and e.kind ~= 'hitTaken' then return '' end
    local note = ''
    if not bitSet(e.flags, 2) then note = note .. ' damage=?' end
    if bitSet(e.flags, 1) then note = note .. ' KILLING BLOW'
    elseif not bitSet(e.flags, 4) then note = note .. ' kill=?' end
    return note
end

-- The DLL takes the eid as a string: a u64 does not survive a Lua double. -> eid | nil
local function eidOf(body)
    if not IsDefined(body) then return nil end
    local ok, eid = pcall(function() return require('identity/Eid').Of(body) end)
    if not (ok and type(eid) == 'string' and eid ~= '') then return nil end
    return eid
end

-- What the DLL said to one watch. -> the line's tail, and whether the DLL is now watching the body
local function watchSaid(r, why)
    if not r then return 'DLL: ' .. tostring(why), false end
    if r.enrol == 'already' then return 'already watched', true end
    if r.enrol == 'full' then return 'not watched -- the watch is full', false end
    if r.enrol ~= 'added' then return 'not watched -- ' .. tostring(r.enrol), false end
    if r.listening then return 'C++ listeners on', true end
    return 'watched, but no C++ listeners: ' .. tostring(r.why), true
end

-- A behaviour argument's holder as the DLL read it.
local function holder(a)
    if type(a) ~= 'table' then return 'nil' end
    if a.why then return 'unread (' .. tostring(a.why) .. ')' end
    return tostring(a.eid) .. '/' .. tostring(a.type)
end

-- Absent is not false: a read that did not happen says why.
local function field(v, why)
    if v ~= nil then return tostring(v) end
    return '? (' .. tostring(why or 'not read') .. ')'
end

local function summarize(b)
    if b.why then return 'unread (' .. tostring(b.why) .. ')' end
    local h = type(b.hostile) == 'table' and b.hostile or {}
    local list = {}
    for _, t in ipairs(h.list or {}) do list[#list + 1] = tostring(t.eid) end
    return ('active=%s state=%s hostile=%s [%s] combatTarget=%s commandCombatTarget=%s'):format(
        field(b.active, b.activeWhy), field(b.state, b.stateWhy), field(h.count, h.why),
        table.concat(list, ','), holder(b.combatTarget), holder(b.commandCombatTarget))
end

--- What is new since the last read: the events in order (the tick's own are counted, not listed -- its
--- read line says it), a body's read when it changed, V when that changed. -> lines, the DLL's reply | nil
function CombatWatch.Read()
    crumb('NCN_ReadCombatLog')
    local r, why = NCN.ReadCombatLog(_since)
    if not r then return { '[cwatch] read: ' .. tostring(why) }, nil end
    local out = {}
    -- The ring started over under us -- an Attack fight begins its own watch: read it from the start.
    -- The generation says so even once the new ring has passed the old cursor; lastSeq is the old DLL's tell.
    local restarted = (r.gen ~= nil and _gen ~= nil and r.gen ~= _gen) or (tonumber(r.lastSeq) or 0) < _since
    if restarted then
        startOver()
        out[#out + 1] = '[cwatch] the DLL started its log over -- reading it from the start'
        crumb('NCN_ReadCombatLog 0')
        r, why = NCN.ReadCombatLog(0)
        if not r then return { out[1], '[cwatch] read: ' .. tostring(why) }, nil end
    end
    _gen = r.gen
    if (tonumber(r.dropped) or 0) > 0 then
        out[#out + 1] = ('[cwatch] the ring lost %s event(s) before this read'):format(tostring(r.dropped))
    end
    for _, e in ipairs(r.events or {}) do
        if e.kind ~= 'tickRead' then
            out[#out + 1] = ('[cwatch] #%s %s/%s subject=%s other=%s value=%s value2=%s flags=%s%s'):format(
                tostring(e.seq), tostring(e.source), tostring(e.kind), tostring(e.subject), tostring(e.other),
                tostring(e.value), tostring(e.value2), tostring(e.flags), hitNote(e))
        end
    end
    local eids = {}
    for eid in pairs(r.reads or {}) do eids[#eids + 1] = tostring(eid) end
    table.sort(eids)
    for _, eid in ipairs(eids) do
        local line = summarize(r.reads[eid])
        if _said[eid] ~= line then
            _said[eid] = line
            out[#out + 1] = ('[cwatch] read %s: %s'):format(eid, line)
        end
    end
    local v = type(r.v) == 'table' and r.v or {}
    local vLine = field(v.inCombat, v.why)
    if vLine ~= _vSaid then
        _vSaid = vLine
        out[#out + 1] = '[cwatch] V inCombat=' .. vLine
    end
    local full = tonumber(r.refusedFull) or 0
    if full < _fullSaid then _fullSaid = full end   -- the DLL started over (a load)
    if full > _fullSaid then
        _fullSaid = full
        out[#out + 1] = ('[cwatch] the watch is full at %s -- %d body(ies) turned away'):format(tostring(r.cap), full)
    end
    local stray = tonumber(r.stray) or 0
    if stray < _straySaid then _straySaid = stray end
    if stray > _straySaid then
        _straySaid = stray
        out[#out + 1] = ('[cwatch] %d callback(s) from listeners no longer watched, ignored'):format(stray)
    end
    _since = tonumber(r.lastSeq) or _since
    return out, r
end

-- The per-type split, by name; '' when the DLL sent none (an unread hit carries no split).
local function splitOf(t)
    local parts = {}
    for k, v in pairs(type(t.byType) == 'table' and t.byType or {}) do
        parts[#parts + 1] = ('%s %.0f'):format(tostring(k), tonumber(v) or 0)
    end
    table.sort(parts)
    if #parts == 0 then return '' end
    return ' (' .. table.concat(parts, ', ') .. ')'
end

-- One horizon of one person. A row of ZEROS IS AN ANSWER -- they were watched and never traded a
-- shot -- so it is said as that, not as six zeros nobody reads.
local function tallyLine(t)
    if type(t) ~= 'table' then return 'not read' end
    local hits, took, misses = tonumber(t.hits) or 0, tonumber(t.hitsTaken) or 0, tonumber(t.misses) or 0
    if hits == 0 and took == 0 and misses == 0 then return 'nothing -- watched, never hit and never hit back' end
    local s = ('dealt=%.0f%s over %d'):format(tonumber(t.dealt) or 0, splitOf(t), hits)
    if took > 0 then s = s .. (' taken=%.0f over %d'):format(tonumber(t.taken) or 0, took) end
    if misses > 0 then s = s .. (' misses=%d'):format(misses) end
    if (tonumber(t.killingBlows) or 0) > 0 then s = s .. (' kills=%d'):format(t.killingBlows) end
    -- A hit whose damage would not read is not a zero: say how many, as the ring's `damage=?` does.
    if (tonumber(t.unreadDamage) or 0) > 0 then s = s .. (' damage=? on %d'):format(t.unreadDamage) end
    return s
end

-- Whom they last hit, and when. An absent age is "nothing has happened", never "just now".
local function lastOf(row)
    local target = tostring(row.lastTarget or '')
    if target == '' then return '' end
    local age = tonumber(row.ageMs)
    if not age then return (' last=%s (when: not read)'):format(target) end
    return (' last=%s %.0fs ago'):format(target, age / 1000)
end

--- WHAT A PERSON HAS DONE -- the DLL's row store, not the ring, so it outlives a fight starting, a
--- body dying and the ring wrapping. `npcId` nil reads every row. -> lines
function CombatWatch.Rows(npcId)
    crumb('NCN_ReadCombatRows')
    local r, why = NCN.ReadCombatRows(npcId)
    if not r then return { '[cwatch] rows: ' .. tostring(why) } end
    local rows = type(r.rows) == 'table' and r.rows or {}
    local ids = {}
    for id in pairs(rows) do ids[#ids + 1] = tostring(id) end
    table.sort(ids)
    if #ids == 0 then
        -- NOBODY WATCHED THEM is a different answer from "they did nothing" (combat-accounting.md §5).
        if npcId and npcId ~= '' then return { ('[cwatch] rows: nobody has watched %s'):format(tostring(npcId)) } end
        return { '[cwatch] rows: nobody has been watched yet' }
    end
    local out = {}
    for _, id in ipairs(ids) do
        local row = type(rows[id]) == 'table' and rows[id] or {}
        out[#out + 1] = ('[cwatch] row %s: %s%s'):format(id, tallyLine(row.thisFight), lastOf(row))
        out[#out + 1] = ('[cwatch]   lifetime: %s'):format(tallyLine(row.lifetime))
    end
    out[#out + 1] = ('[cwatch] %d row(s); %s body(ies) watched now'):format(#ids, tostring(r.watching))
    return out
end

-- The totals, said when the watch stops.
local function countLines(r)
    local out = {}
    for _, s in ipairs(SOURCES) do
        local c = type(r.counts) == 'table' and r.counts[s] or {}
        local parts = {}
        for _, k in ipairs(KINDS) do parts[#parts + 1] = k .. '=' .. tostring(c[k] or 0) end
        out[#out + 1] = ('[cwatch] counts %s: %s'):format(s, table.concat(parts, ' '))
    end
    local watched = type(r.watched) == 'table' and r.watched or {}
    out[#out + 1] = ('[cwatch] watched %d: %s | tick=%s C++ classes=%s scripted=%s bound=%s kept=%s'):format(
        #watched, table.concat(watched, ','), tostring(r.tick), tostring(r.nativeClasses),
        tostring(r.nativeScripted), tostring(r.nativeBound), tostring(r.nativeKept))
    return out
end

local function stopTimer()
    if _timer then require('lib/Cron').Halt(_timer) end
    _timer = nil
end

local function say(lines)
    for _, l in ipairs(lines) do print('[NCN] ' .. tostring(l)) end
end

-- Once a second. Stops itself when the DLL lets go -- a Forget, or a world we left -- or cannot answer.
local function tick()
    if not require('Lifecycle').IsActive() then return end   -- no native call through a load
    local out, r = CombatWatch.Read()
    if not r then
        stopTimer()
        out[#out + 1] = '[cwatch] the watch is off'
    elseif r.watching == false then
        stopTimer()
        for _, l in ipairs(countLines(r)) do out[#out + 1] = l end
        out[#out + 1] = '[cwatch] the DLL stopped watching -- the watch is off'
    end
    say(out)
end

--- The attack press's bodies, each once, with their C++ listeners, and the read once a second. -> lines
function CombatWatch.Watch(bodies)
    local todo, seen = {}, {}
    for _, b in ipairs(bodies or {}) do
        local eid = eidOf(b)
        if eid and not seen[eid] then
            seen[eid] = true
            todo[#todo + 1] = eid
        end
    end
    if #todo == 0 then return { '[cwatch] no body to watch' } end
    local out, any = {}, false
    -- Before any C++ listener is made: from here, never from inside a script (CET's order and context).
    crumb('NCN_PrepareCombatListeners')
    local p, pWhy = NCN.PrepareCombatListeners()
    if not p then
        out[#out + 1] = '[cwatch] C++ callbacks: ' .. tostring(pWhy)
    elseif p.ready ~= true then
        out[#out + 1] = '[cwatch] C++ callbacks not scripted: ' .. tostring(p.why)
    elseif not p.already then
        out[#out + 1] = ('[cwatch] C++ callbacks scripted: %d entries, script runtime rebuilt'):format(
            type(p.entries) == 'table' and #p.entries or 0)
        for _, e in ipairs(type(p.entries) == 'table' and p.entries or {}) do
            out[#out + 1] = '[cwatch]   ' .. tostring(e)
        end
    end
    for _, s in ipairs(p and type(p.skipped) == 'table' and p.skipped or {}) do
        out[#out + 1] = '[cwatch] C++ callback left out: ' .. tostring(s)
    end
    for _, eid in ipairs(todo) do
        crumb('NCN_WatchCombat ' .. eid)
        local r, why = NCN.WatchCombat(eid)
        if r and r.fresh then startOver() end
        local said, watching = watchSaid(r, why)
        out[#out + 1] = ('[cwatch] %s: %s'):format(eid, said)
        any = any or watching
    end
    if any and not _timer then
        _timer = require('lib/Cron').Every(EVERY_S, tick)
        out[#out + 1] = '[cwatch] logging every hit, and whoever it touches, until Stop'
    end
    return out
end

--- Stop: what is still unread and the totals, then every listener unregistered and the reads stopped. -> lines
function CombatWatch.Forget()
    stopTimer()
    local out, last = CombatWatch.Read()
    if last then
        for _, l in ipairs(countLines(last)) do out[#out + 1] = l end
    end
    -- BEFORE the Forget below: the rows outlive it, but reading them first keeps the watched count
    -- on the line meaningful rather than always zero.
    for _, l in ipairs(CombatWatch.Rows()) do out[#out + 1] = l end
    _said, _vSaid, _fullSaid, _straySaid = {}, nil, 0, 0   -- not the cursor: the ring empties at the next watch
    crumb('NCN_ForgetCombat')
    local f, why = NCN.ForgetCombat()
    if f then
        out[#out + 1] = ('[cwatch] DLL stopped reading %s body(ies); listeners unregistered on %s, %s gone with an '
            .. 'old world, %s refused; %s stray callback(s)'):format(tostring(f.forgot), tostring(f.unregistered),
            tostring(f.stale), tostring(f.failed), tostring(f.stray))
    else
        out[#out + 1] = '[cwatch] DLL forget: ' .. tostring(why)
    end
    return out
end

--- CommandCombatTarget written from C++ -- no target clears it -- and read back. -> lines
function CombatWatch.WriteTarget(owner, target)
    local ownerEid = eidOf(owner)
    if not ownerEid then return { '[cwatch] no owner body' } end
    -- No target clears it; a target whose id will not read is refused, never taken for no target.
    local targetEid = ''
    if target ~= nil then
        targetEid = eidOf(target)
        if not targetEid then return { '[cwatch] the target has no readable id -- nothing written' } end
    end
    crumb('NCN_WriteCombatTarget')
    local r, why = NCN.WriteCombatTarget(ownerEid, targetEid)
    if not r then return { '[cwatch] C++ set: ' .. tostring(why) } end
    if r.why then return { '[cwatch] C++ set refused: ' .. tostring(r.why) } end
    return { ('[cwatch] C++ set CommandCombatTarget=%s: %s, reads back %s'):format(
        targetEid ~= '' and targetEid or 'none', tostring(r.set), holder(r.readBack)) }
end

return CombatWatch
