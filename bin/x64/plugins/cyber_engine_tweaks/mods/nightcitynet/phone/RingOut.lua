-- RingOut.lua -- V dialled somebody asleep: the ring nobody answers (docs/design/npc-sleep-phone.md §3.2).
--
-- Call.lua keeps the pending record and the lane; this file decides whether a dial rings out and what one
-- poll of that ring does. Pure over what Call hands in: the NCN wrappers, the reds globals through `Game`,
-- and Call's own trace.
local RingOut = {}

-- Inside reds' 8 s failsafe with margin: the hang-up is ours and clean, never the game's.
RingOut.SECONDS = 6.0

-- The opening event of a call that woke them (§3.3): what the model is handed instead of the plain pickup.
RingOut.WOKEN_OPENING = "(V's calls just woke you up in the middle of your sleep -- you answer the phone, groggy)"

--- The dial reached the reds bridge. Asleep, and the ring filed for their morning -> the pending record Call
--- keeps for the ring; nil = they pick up as today (awake, no npcId, or a row the store refused: a call nobody
--- would ever return is not placed). nil, 'woken' = asleep, but this ring got through (somebody close, the
--- second or third ring): they pick up, and the opening says so.
function RingOut.Place(NCN, contactId, npcId, trace)
    if npcId == '' then return nil end
    local sleep = NCN.AsleepNow(npcId)
    if not sleep.asleep then return nil end
    local ring = NCN.DeferRing(npcId, contactId, sleep.wakeGts)
    if not ring.ok then
        trace(('DIAL: %s is asleep (%s) but the ring was NOT filed (%s) -- they pick up instead'):format(npcId, sleep.rung, ring.why))
        return nil
    end
    if ring.woken then
        trace(('DIAL wakes them: ring %d got through to %s (%s%s)'):format(ring.calls, npcId, ring.familiarity,
              ring.type ~= '' and (', ' .. ring.type) or ''))
        return nil, 'woken'
    end
    trace(('DIAL rings out: %s is asleep (%s) until %s -- ring %d%s'):format(npcId, sleep.rung, sleep.wakeClock, ring.calls,
          ring.rings > 0 and (', ring ' .. ring.rings .. ' wakes them') or ''))
    return { contactId = contactId, dialledBy = 'player', ringOut = RingOut.SECONDS, grace = 0.75 }
end

--- One poll of a ring-out. -> 'ringing' (keep the record), 'declined' or 'rang out' (let it go). The grace is
--- the beat Dial gets before the phase is believed; after it a line V rejected is let go at once, and the
--- ring-out ends with End, never Start -- the far end is in bed.
function RingOut.Tick(pending, elapsed, trace)
    if pending.grace then
        pending.grace = pending.grace - elapsed
        if pending.grace <= 0 then pending.grace = nil end
    end
    if not pending.grace and Game and Game.NCN_CallIsLive then
        local okL, live = pcall(Game.NCN_CallIsLive)
        if okL and live == false then
            trace(('  -> ring to %s declined (asleep; the missed call is still theirs to find)'):format(pending.contactId))
            return 'declined'
        end
    end
    pending.ringOut = pending.ringOut - elapsed
    if pending.ringOut > 0 then return 'ringing' end
    local ended = false
    if Game and Game.NCN_CallEnd then
        local okE, r = pcall(Game.NCN_CallEnd)
        ended = okE and r == true
    end
    trace(('  -> rang out: %s did not pick up (asleep)%s'):format(pending.contactId,
          ended and '' or ' -- End refused; the failsafe hangs up'))
    return 'rang out'
end

return RingOut
