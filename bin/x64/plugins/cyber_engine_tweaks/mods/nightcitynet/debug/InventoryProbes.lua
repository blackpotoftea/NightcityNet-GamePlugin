--- debug/InventoryProbes.lua -- phase 0 of the NPC inventory screen (npc-equipment-panel.md S6): one
--- popup, three answers. The popup is redscript (NCNInventoryProbe.reds); this side opens it and pulls
--- its event log into probe.log until it closes, so the verdict is read off the file, not the screen.
---
--- THE PRESS IS THE PLAYER'S. A hover, a click on the stack and Esc are what the probe measures, so
--- nothing here can drive them -- it only reports what the popup saw, in order, with the time.
local InventoryProbes = {}

InventoryProbes.POLL_S = 0.25   -- how often the reds log is pulled
InventoryProbes.MAX_S  = 180    -- stop pulling after this even if the popup still says open

local function reporter()
    local lines = {}
    local function L(fmt, ...)
        lines[#lines + 1] = (select('#', ...) > 0) and string.format(fmt, ...) or tostring(fmt)
    end
    return lines, L
end

--- Open the popup and follow its log. -> lines (the opening report; the rest lands as it happens)
function InventoryProbes.ProbeCards()
    local lines, L = reporter()
    local Reds = require('Reds')
    local ok, opened = Reds.Call('NCN_InvProbeOpen')
    if not ok then
        L('NCN_InvProbeOpen: not compiled -- %s', tostring(opened))
        L('(delete r6/scripts/nightcitynet/NCNInventoryProbe.reds if redscript_rCURRENT.log names it)')
        return lines
    end
    if opened ~= true then
        L('NCN_InvProbeOpen -> false: no HUD layer, or the popup manager is not up, or its queue is busy')
        local okP, text = Reds.Call('NCN_InvProbePoll')
        if okP and type(text) == 'string' and text ~= '' then L('reds: %s', text) end
        return lines
    end
    L('popup requested -- hover each card, click the stack, pick a number, Esc closes')
    L('the popup\'s own log follows as [reds] lines, every %.2fs, until it closes', InventoryProbes.POLL_S)
    InventoryProbes.Follow()
    return lines
end

--- Pull the reds log every POLL_S until the popup is closed or MAX_S is up. Re-armed one-shots, never
--- a recurring timer halted from inside its own callback.
function InventoryProbes.Follow()
    local Cron  = require('lib/Cron')
    local Probe = require('debug/Probe')
    local Reds  = require('Reds')
    local elapsed, wasShown = 0, false
    local function tick()
        elapsed = elapsed + InventoryProbes.POLL_S
        local out = {}
        local okP, text = Reds.Call('NCN_InvProbePoll')
        if okP and type(text) == 'string' and text ~= '' then
            -- The reds side joins with "||": a literal, so no escape has to agree across the boundary.
            for line in (text .. '||'):gmatch('(.-)||') do
                if line ~= '' then out[#out + 1] = ('  [reds %5.2fs] %s'):format(elapsed, line) end
            end
        end
        local okS, state = Reds.Call('NCN_InvProbeState')
        if not okS then state = 'closed' end
        if state == 'shown' then wasShown = true end
        -- "requested" that never becomes "shown" is the manager dropping the request; give it 5 s.
        local dropped = (state == 'requested') and elapsed >= 5 and not wasShown
        local closed = state == 'closed' or (state == 'requested' and wasShown)
        local done = closed or dropped or elapsed >= InventoryProbes.MAX_S
        if done then
            if dropped then
                out[#out + 1] = '=== inventory cards: the popup never attached (manager dropped it) ==='
            elseif elapsed >= InventoryProbes.MAX_S and not closed then
                out[#out + 1] = ('=== inventory cards: stopped reading after %ds ==='):format(InventoryProbes.MAX_S)
            else
                out[#out + 1] = ('=== inventory cards: popup closed after %.1fs%s ==='):format(
                    elapsed, wasShown and '' or ' (never shown)')
            end
        end
        if #out > 0 then
            for _, l in ipairs(out) do print('[NCN] ' .. l) end
            Probe.Write(out)
        end
        if not done then Cron.After(InventoryProbes.POLL_S, tick) end
    end
    Cron.After(InventoryProbes.POLL_S, tick)
end

return InventoryProbes
