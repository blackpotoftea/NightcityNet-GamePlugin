--- integration/ModEvents.lua — other CET mods hear what we do: GetMod('nightcitynet').On('intimacy.climax', fn).
---
--- The DLL queues every event it also dispatches on Codeware's CallbackSystem (rtti/ModEvents.cpp) as a `modevent`;
--- init.lua hands it here. A listener gets { kind, sceneId, npcId, partnerNpcId, entityId, partnerId, value, data }: the ids are
--- entity-id hash strings, never a body handle. docs/design/mod-events.md §1.
local ModEvents = {}

local listeners = {}   -- kind -> { fn, ... }; '*' hears every kind

--- Another mod's listener for one kind ("intimacy.climax"), or '*' for all. False when the arguments are not that.
function ModEvents.On(kind, fn)
    if type(kind) ~= 'string' or type(fn) ~= 'function' then
        print('[modevents] On refused: wants (kind, function), got (' .. type(kind) .. ', ' .. type(fn) .. ')')
        return false
    end
    listeners[kind] = listeners[kind] or {}
    table.insert(listeners[kind], fn)
    return true
end

--- Removes a listener On added. False when it was not there.
function ModEvents.Off(kind, fn)
    for i, f in ipairs(listeners[kind] or {}) do
        if f == fn then
            table.remove(listeners[kind], i)
            return true
        end
    end
    return false
end

-- Over a copy of the list, each listener its own table: one that calls Off, or edits the event, changes no other's.
local function tell(list, ev)
    local now = {}
    for i, fn in ipairs(list or {}) do now[i] = fn end
    for _, fn in ipairs(now) do
        local evt = {
            kind = ev.kind, sceneId = ev.sceneId, npcId = ev.npcId, partnerNpcId = ev.partnerNpcId,
            entityId = ev.eid, partnerId = ev.partner, value = ev.value, data = ev.data,
        }
        local ok, err = pcall(fn, evt)
        if not ok then print('[modevents] a listener for ' .. tostring(ev.kind) .. ' threw: ' .. tostring(err)) end
    end
end

--- One queued `modevent`, to every listener of its kind and then the '*' ones; one that throws is named, never
--- stopping the next.
function ModEvents.Handle(ev)
    tell(listeners[ev.kind], ev)
    tell(listeners['*'], ev)
end

return ModEvents
