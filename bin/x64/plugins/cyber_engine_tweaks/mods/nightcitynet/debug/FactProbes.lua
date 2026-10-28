--- debug/FactProbes.lua — the System-B investigation's instruments, kept rather than deleted.
---
--- WHAT THIS IS. Two diagnostics that were wired into init.lua as TEMP and stayed there:
---   * FactProbe — watches quest facts flip, to find which one gates the mq055 hangout nag
---   * RunReminderProbe — reads a scene resource's choice nodes to see whether the live reminder
---     timer (scnReminderCondition) is stored where script can reach it
---
--- THE QUESTION THEY EXISTED TO ANSWER IS CLOSED, and they lost. Reminder suppression went to
--- capture-filtering at DialogProbe ingestion, because the fact route turned out to be a timer with
--- no per-nag fact to hold (docs/research/reminder-bark-suppression.md §6-7). So this is EVIDENCE
--- FOR A SETTLED DECISION, not unfinished work someone should pick up.
---
--- WHY IT IS NOT DELETED. `FactProbe.Bench` (is polling 500 real fact names affordable?) and
--- `FactProbe.HookSetFact` (does CDPR route through the scripted SetFact at all?) are general
--- instruments — neither is mq055-specific, and both answer questions that will be asked again the
--- next time anything wants to read quest state. probe/FactProbe.lua's own header is a good manual
--- for them. Deleting working instruments to save 100 lines in a file they were merely PASSING
--- THROUGH is the wrong trade.
---
--- So they moved here instead: out of init.lua, into the debug tree beside TargetingProbes, reachable
--- from the same four panel buttons as before. Nothing was thrown away and nothing needs a decision.
---
local FactProbes = {}

-- Injected by init.lua. FactProbe is the instrument; the native scene window supplies the last
-- captured line so a fact transition can be timestamp-correlated against what was said.
local FactProbe, NCN

function FactProbes.Init(d)
    d = d or {}
    FactProbe = d.FactProbe
    NCN       = d.NCN

    -- TEMP: System-B fact-watch probe. Polls a list of quest facts (harvested from the mq055
    -- scene graph + data/factwatch.json) and logs which one FLIPS when the hangout nag fires,
    -- timestamp-correlated with the last captured line. See probe/FactProbe.lua / research §7.
    -- Stays disarmed until Lifecycle.OnActivate arms it.
    FactProbe.Init({
        getLastLine = function()
            local t = NCN and NCN.ReadSceneLines and NCN.ReadSceneLines()
            local l = t and t.lines and t.lines[#t.lines]
            if l then return tostring(l.speaker) .. ': ' .. tostring(l.text) end
        end,
    })
    pcall(function() FactProbe.LoadList() end)        -- seed names from data/factwatch.json

    -- Direct refs, so they have to be taken AFTER FactProbe is assigned -- which is why they live in
    -- Init rather than at file scope.
    FactProbes.Snapshot = FactProbe.Snapshot          -- print current watched values
    FactProbes.Reset    = FactProbe.Reset
end

-- Mine the scene graph + questphase for candidate fact names. The menu's "Harvest mq055 facts".
function FactProbes.Harvest(p)
    FactProbe.HarvestScene(p)
    FactProbe.HarvestQuestPhase()
end

-- Lifecycle + per-frame, forwarded so init.lua does not have to know this is FactProbe underneath.
-- Disarmed until the session activates: reading native RTTI during the load transition is what
-- crashed the broad version of the old subtitle hook.
function FactProbes.Arm()          pcall(function() FactProbe.Arm() end) end
function FactProbes.Disarm()       pcall(function() FactProbe.Disarm() end) end

-- Self-throttles to 4 Hz internally and no-ops until armed AND the watch list is non-empty.
function FactProbes.Poll(delta)    return FactProbe.Poll(delta) end

-- The two GENERAL instruments, the reason this file exists rather than a deletion.
function FactProbes.HookSetFact()  return FactProbe.HookSetFact() end
function FactProbes.Bench()        return FactProbe.Bench() end


-- Probe: while a dialogue wheel with reminders is up (Panam hangout), checks
-- whether the engine stores the LIVE reminder timer (scnReminderCondition) on
-- the scene resource's choice nodes — i.e. whether we can reset it from script
-- while a turn is live. Read-only. Run via the debug menu "RemProbe" button
-- (the CET console can't see mod globals).
function FactProbes.RunReminderProbe(scenePath)
    scenePath = scenePath or 'base\\quest\\minor_quests\\mq055\\scenes\\mq055_01_megabuilding.scene'
    print('[NCN][remprobe] --- ' .. scenePath .. ' ---')
    local ok, err = pcall(function()
        local depot = GetResourceDepot and GetResourceDepot() or Game.GetResourceDepot()
        local token = depot:LoadResource(ResRef.FromName(scenePath))
        if token == nil then print('[NCN][remprobe] no token'); return end
        local loaded = false
        pcall(function() loaded = token:IsLoaded() end)
        print('[NCN][remprobe] token loaded=' .. tostring(loaded))
        if not loaded then
            print('[NCN][remprobe] resource not in memory (scene not active?) — aborting')
            return
        end
        local res = token:GetResource()
        if res == nil then print('[NCN][remprobe] GetResource nil'); return end
        local graph = res.sceneGraph and res.sceneGraph.graph
        if graph == nil then print('[NCN][remprobe] no sceneGraph'); return end
        local n = #graph
        print('[NCN][remprobe] graph nodes: ' .. tostring(n))
        local found = 0
        for i = 1, n do
            local node = graph[i]
            local okC, cls = pcall(function() return node:GetClassName().value end)
            if okC and cls == 'scnChoiceNode' then
                local hasRP = false
                pcall(function() hasRP = node.reminderParams ~= nil end)
                if hasRP then
                    found = found + 1
                    local id = '?'
                    pcall(function() id = tostring(node.nodeId.id) end)
                    local rc = nil
                    pcall(function() rc = node.reminderCondition end)
                    if rc == nil then
                        print(('[NCN][remprobe] choiceNode %s: reminderParams SET, reminderCondition = NIL'):format(id))
                    else
                        local line = ('[NCN][remprobe] choiceNode %s: reminderCondition PRESENT'):format(id)
                        pcall(function() line = line .. '  running=' .. tostring(rc.running) end)
                        pcall(function() line = line .. ' playing=' .. tostring(rc.playing) end)
                        pcall(function() line = line .. ' step=' .. tostring(rc.processStep) end)
                        pcall(function() line = line .. ' startTime.stu=' .. tostring(rc.startTime.stu) end)
                        pcall(function() line = line .. ' waitA.stu=' .. tostring(rc.waitTimeForReminderA.stu) end)
                        print(line)
                    end
                end
            end
        end
        print('[NCN][remprobe] choice nodes with reminderParams: ' .. tostring(found))
    end)
    if not ok then print('[NCN][remprobe] ERROR: ' .. tostring(err)) end
    print('[NCN][remprobe] --- end ---')
end

return FactProbes
