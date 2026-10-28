-- RoutineRoster.lua -- pure merge for the routine debug picker's authored and live people.
local RoutineRoster = {}

local function fold(v) return string.lower(tostring(v or '')) end

function RoutineRoster.Merge(profiles, located, nameOf)
    local rows, canonical, byId = {}, {}, {}
    for _, p in ipairs(type(profiles) == 'table' and profiles or {}) do
        local id = tostring(p.npcId or '')
        if id ~= '' then
            local row = { key = id, name = p.name }
            rows[#rows + 1] = row
            byId[fold(id)] = row
            canonical[fold(id)] = id
            for _, key in ipairs(type(p.keys) == 'table' and p.keys or {}) do
                canonical[fold(key)] = id
            end
        end
    end

    for _, live in ipairs(type(located) == 'table' and located or {}) do
        local raw = tostring(live.key or '')
        if raw ~= '' then
            local id = canonical[fold(raw)] or raw
            local row = byId[fold(id)]
            if row then
                row.dist = live.dist
            else
                local name = nameOf and nameOf(raw) or nil
                row = { key = id, name = name or live.name or raw, dist = live.dist }
                rows[#rows + 1] = row
                byId[fold(id)] = row
            end
        end
    end

    table.sort(rows, function(a, b)
        local an, bn = fold(a.name or a.key), fold(b.name or b.key)
        if an ~= bn then return an < bn end
        return fold(a.key) < fold(b.key)
    end)
    return rows
end

return RoutineRoster
