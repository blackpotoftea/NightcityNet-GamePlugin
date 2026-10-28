--- world/MinimapDate.lua — our clock and the story date beside the minimap, formatted natively.
---
--- docs/design/npc-time-awareness.md §4f. The widget is reds/NCNMinimapDate.reds, a child of the
--- minimap's own row, so hiding the minimap hides it; this only pushes the native's `minimap` string
--- (config.json `calendar`), and only when it changes. '' shows nothing and gives the game its clock back.
local MinimapDate = {}

local D = {}               -- { ReadClock, Reds }
local _last = nil          -- the string the widget holds
local _loggedDay = nil     -- the date the last log line named
local _misses = 0          -- consecutive pushes with no widget to take them
local _said = {}           -- one line per distinct fault
local SAY_AFTER = 10       -- a new world builds its HUD late; only a lasting miss is worth a line

local function sayOnce(key, msg)
    if _said[key] then return end
    _said[key] = true
    print('[NCN][clock] minimap date: ' .. msg)
end

--- deps = { ReadClock = NCN.ReadClock, Reds = Reds }
function MinimapDate.Init(deps)
    D = deps or {}
    return type(D.ReadClock) == 'function' and D.Reds ~= nil
end

--- A new world has a new minimap: push again.
function MinimapDate.Reset()
    _last, _loggedDay, _misses = nil, nil, 0
end

function MinimapDate.Tick()
    local c = D.ReadClock()
    local text = (type(c) == 'table' and type(c.minimap) == 'string') and c.minimap or ''
    if text == _last then return end
    local ok, attached = D.Reds.Call('NCN_MinimapDateSet', text)
    if not ok then
        sayOnce('reds', 'NCN_MinimapDateSet not callable (reds not compiled?): ' .. tostring(attached))
        _last = text   -- not retried every second; a restart recompiles reds
        return
    end
    if attached ~= true then
        _misses = _misses + 1
        if _misses >= SAY_AFTER then
            sayOnce('row', 'no minimap row to attach to (replaced by a HUD mod?) -- no date shown')
        end
        return   -- kept stale, so the next tick retries once the minimap exists
    end
    _misses = 0
    _last = text
    local day = (type(c) == 'table' and type(c.date) == 'table' and c.date.iso) or ''
    if day ~= _loggedDay then   -- the text moves each game minute; the line is once a game day
        _loggedDay = day
        print('[NCN][clock] minimap date: "' .. text .. '"')
    end
end

return MinimapDate
