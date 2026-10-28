--- debug/McpCommands.lua — the mod's commands, listed by /mcp as tools an agent finds on its own.
--- A feature calls Register once; the catalog goes to the DLL, which lists it and routes each call here.
--- docs/design/mcp-console.md §5c.
local NCN  = require('NCNNatives')
local json = require('lib/json')

local McpCommands = {}

local _defs, _order = {}, {}
local _live = false   -- after Init: a later Register pushes again

local function catalog()
    local out = {}
    for i, name in ipairs(_order) do
        local d = _defs[name]
        local params = {}
        for j, p in ipairs(d.params or {}) do
            params[j] = { name = p.name, type = p.type, description = p.description or '', required = p.required == true }
        end
        out[i] = { name = name, description = d.description, params = params }
    end
    return out
end

local function push()
    local ok, why = NCN.McpSetCommands(json.encode(catalog()))
    if ok then print(('[NCN][mcp] %d commands listed'):format(#_order))
    else print('[NCN][mcp] commands NOT listed: ' .. tostring(why)) end
    return ok == true
end

--- def = { name, description, params = { {name, type = 'string'|'number'|'boolean', description, required} },
---         run = function(args) -> ok, text }. The DLL refuses the whole catalog over one bad entry, and says why.
function McpCommands.Register(def)
    if type(def) ~= 'table' or type(def.name) ~= 'string' or type(def.run) ~= 'function' then
        print('[NCN][mcp] Register: needs name and run'); return false
    end
    if _defs[def.name] then print('[NCN][mcp] Register: "' .. def.name .. '" twice'); return false end
    if type(def.description) ~= 'string' or def.description == '' then
        print('[NCN][mcp] Register: "' .. def.name .. '" has no description'); return false
    end
    for _, p in ipairs(def.params or {}) do
        if p.type ~= 'string' and p.type ~= 'number' and p.type ~= 'boolean' then
            print(('[NCN][mcp] Register: "%s" param "%s" type is string, number or boolean'):format(def.name, tostring(p.name)))
            return false
        end
    end
    _defs[def.name] = def
    _order[#_order + 1] = def.name
    if not _live or push() then return true end
    -- Refused by the DLL: drop it, or every later Register pushes the same refused catalog.
    _defs[def.name] = nil
    _order[#_order] = nil
    push()
    return false
end

local function badArgs(def, args)
    for _, p in ipairs(def.params or {}) do
        local v = args[p.name]
        if v == nil then
            if p.required then return ('%s needs `%s`'):format(def.name, p.name) end
        elseif type(v) ~= p.type then
            return ('%s: `%s` is a %s, not a %s'):format(def.name, p.name, p.type, type(v))
        end
    end
    return nil
end

--- The DLL's snippet calls this. A refusal is raised, so the agent sees it as an error.
function McpCommands.Run(name, argsJson)
    local def = _defs[name]
    if not def then error('no command "' .. tostring(name) .. '" in this Lua', 0) end
    local okJ, args = pcall(json.decode, argsJson or '{}')
    if not okJ or type(args) ~= 'table' then error(name .. ': the arguments did not parse', 0) end
    local bad = badArgs(def, args)
    if bad then error(bad, 0) end
    local ok, text = def.run(args)
    if not ok then error(tostring(text or (name .. ' refused')), 0) end
    return text or 'done'
end

-- ---- the phone ------------------------------------------------------------------------------

-- Call.lua's resolve order. No fallback to the contact id: a text is filed under the npcId, and a
-- guessed one is a second identity holding their memory.
local function npcIdOf(contactId)
    local id = NCN.ReadContactNpcId(contactId)
    if id == nil or id == '' then id = NCN.CanonicalNpcId(contactId) end
    if id == nil or id == '' then id = NCN.CanonicalNpcId((NCN.ReadContactName(contactId))) end
    if id == nil or id == '' then return nil end
    return id
end

local function callRefusal(Call, who)
    if Call.Busy() then return 'a call is already up -- hang_up first' end
    if not Call.CanCall(who, true) then
        return ('"%s" cannot be called: no such contact, dead, or not answering in the story (contacts lists who can; the brain log\'s [call] lines say why)'):format(who)
    end
    return nil
end

local CONTACTS = {
    name = 'contacts',
    description = "Who is in V's phone, with the id every phone command takes as `who`, and whether they "
               .. 'can be called and texted right now.',
    run = function()
        local ok, raw = require('Reds').Call('NCN_MsgEnum')
        if not ok or type(raw) ~= 'string' then return false, 'the phone could not be read (reds not loaded?)' end
        local Call = require('phone/Call')
        local lines = {}
        for raw_name, id in raw:gmatch('%] ([^|\n]-) | avatar=[^|\n]* | id=([^|\n%s]+)') do
            -- The enum's name is an unresolved LocKey; this one is the text the phone shows.
            local name = NCN.ReadContactName(id)
            if name == '' then name = raw_name end
            local can = {}
            if Call.CanCall(id) then can[#can + 1] = 'call' end
            if NCN.CheckTextThread(id) then can[#can + 1] = 'text' end
            lines[#lines + 1] = ('%s -- %s (%s)'):format(id, name, #can > 0 and table.concat(can, ', ') or 'neither')
        end
        if #lines == 0 then return false, 'no contacts read from the phone' end
        return true, table.concat(lines, '\n')
    end,
}

local PHONE_CALL = {
    name = 'phone_call',
    description = "Someone phones V. The phone rings in game; once V picks up they talk, in their own words, "
               .. 'about `about` if given. One call at a time.',
    params = {
        { name = 'who', type = 'string', required = true, description = 'contact id, from the contacts command (e.g. "panam")' },
        { name = 'about', type = 'string', description = 'why they are calling, e.g. "ask if V wants a large pepperoni pizza"' },
    },
    run = function(a)
        local Call = require('phone/Call')
        local why = callRefusal(Call, a.who)
        if why then return false, why end
        local opening = (a.about and a.about ~= '') and ('(You are calling V about this: %s. Say it your own way.)'):format(a.about) or nil
        if not Call.Ring(a.who, 'npc', { opening = opening }) then return false, 'the phone would not ring (the brain log\'s [call] lines say why)' end
        return true, a.who .. "'s call is ringing -- pick up in game"
    end,
}

local PHONE_DIAL = {
    name = 'phone_dial',
    description = 'V phones someone. They pick up after a few rings and answer; V replies with the talk key or mic.',
    params = {
        { name = 'who', type = 'string', required = true, description = 'contact id, from the contacts command' },
    },
    run = function(a)
        local Call = require('phone/Call')
        local why = callRefusal(Call, a.who)
        if why then return false, why end
        if not Call.Dial(a.who) then return false, 'the dial did not go out (the brain log\'s [call] lines say why)' end
        return true, 'dialling ' .. a.who
    end,
}

local HANG_UP = {
    name = 'hang_up',
    description = 'End the phone call that is up.',
    run = function()
        if not require('phone/Call').End('hung up over MCP') then return false, 'no call is up' end
        return true, 'hung up'
    end,
}

local PHONE_TEXT = {
    name = 'phone_text',
    description = 'Someone texts V. Give `text` to send those exact words, or `about` to have them write it '
               .. 'themselves (the AI writes it, in their voice; it lands a few seconds later).',
    params = {
        { name = 'who', type = 'string', required = true, description = 'contact id, from the contacts command' },
        { name = 'text', type = 'string', description = 'the exact message' },
        { name = 'about', type = 'string', description = 'what the message is about, for them to write' },
    },
    run = function(a)
        local hasText, hasAbout = a.text ~= nil and a.text ~= '', a.about ~= nil and a.about ~= ''
        if hasText == hasAbout then return false, 'phone_text takes `text` or `about`, one of them' end
        local npcId = npcIdOf(a.who)
        if not npcId then return false, ('no character answers to "%s", so there is nobody to text as'):format(a.who) end
        if hasText then
            local sent, why = require('phone/Phone').Text(npcId, a.text, { contactId = a.who })
            if not sent then return false, 'not sent: ' .. tostring(why) end
            return true, 'sent'
        end
        if not require('phone/GmPhone').Dispatch('Text', npcId, a.about) then
            return false, 'not started (nightcitynet-lua.log has the [gm] line saying why)'
        end
        return true, a.who .. ' is writing it -- it lands when the reply finishes'
    end,
}

local _runTurn   -- init.lua's typed turn, handed in by Init

local TALK = {
    name = 'talk',
    description = 'V says `text` to the NPC V is facing (or names in the text), as if typed. A second talk '
               .. 'while they are still speaking cuts them off.',
    params = {
        { name = 'text', type = 'string', required = true, description = 'what V says' },
    },
    run = function(a)
        if not _runTurn then return false, 'no turn starter was handed to McpCommands.Init' end
        if not a.text or not a.text:match('%S') then return false, 'talk needs text' end
        local ok, why = _runTurn(a.text)
        if ok == false then return false, 'not started: ' .. tostring(why) end
        return true, 'sent -- nightcitynet-lua.log has the turn'
    end,
}

local PROMPT_ANSWER = {
    name = 'prompt_answer',
    description = 'Answer the yes/no card on screen (an NPC asking V for eddies, or any other question the mod '
               .. 'puts to V) as V pressing Y or N. It lands next frame, through the same path as the key.',
    params = {
        { name = 'answer', type = 'string', required = true, description = '"yes" or "no"' },
    },
    run = function(a)
        if a.answer ~= 'yes' and a.answer ~= 'no' then return false, 'answer is "yes" or "no"' end
        local ok, why = require('NCNNatives').AnswerPrompt(a.answer == 'yes')
        if not ok then return false, why end
        return true, 'answered ' .. a.answer .. ' -- nightcitynet-lua.log has the outcome'
    end,
}

local REACH = {
    name = 'reach',
    description = 'Debug: the next reach pass asks this one person what they want from V now, outside the hourly pick '
        .. '(reach-wake.md). The brain log\'s [reach] lines carry the answer; a want becomes their text or call.',
    params = {
        { name = 'who', type = 'string', required = true, description = 'npcId, e.g. wilson' },
    },
    run = function(a)
        local ok, why = NCN.StartReachFor(a.who)
        if not ok then return false, why end
        return true, a.who .. ' is asked on the next reach tick'
    end,
}

-- ---- the place probes (place-native.md §4) ------------------------------------------------------

local PROBE_WHERE = {
    name = 'probe_where',
    description = 'Where is V: every location source (district, enums, minimap, indoors, home, region box, map pin, '
        .. 'POI grid) graded OK / NONE / OFF / DARK, and a verdict. Adds the last NPC V aimed at, when there is one.',
    run = function()
        local aimed = NCN.LastAimed()
        local lines, why = NCN.ProbeWhere(aimed and tostring(aimed.eid) or '')
        if not lines then return false, 'probe_where: ' .. tostring(why) end
        return true, table.concat(lines, '\n')
    end,
}

local HARVEST_PIN_NAMES = {
    name = 'harvest_pin_names',
    description = "Every named map pin of this save (fast-travel names, the map's category labels, vendors and "
        .. 'ripperdocs) into data/mappin_names.json, which tools/bake_poi_grid.py reads. Returns the counts.',
    run = function()
        local lines, why = NCN.WriteMappinNames()
        if not lines then return false, 'harvest_pin_names: ' .. tostring(why) end
        return true, table.concat(lines, '\n')
    end,
}

local function seatLine(s)
    local occ = s.occupiedKnown and tostring(s.occupied) or '?'
    local res = s.reservedKnown and tostring(s.reserved) or '?'
    return ('    %-18s occupied=%s  reserved=%s'):format(tostring(s.name), occ, res)
end

--- What is around V, by kind, and the nearest vehicle's seats. The NpcControl button prints the same.
function McpCommands.NearbyLines(radius)
    local lines = { ('radius: %.0fm'):format(radius) }
    for _, kind in ipairs({ 'vehicle', 'npc', 'device', 'other' }) do
        local rows, why = NCN.ReadNearbyObjects(radius, kind, 8, false)
        local parts = {}
        for _, o in ipairs(rows or {}) do parts[#parts + 1] = ('%s@%.0fm'):format(tostring(o.name), o.distanceM or -1) end
        lines[#lines + 1] = rows and ('  %-8s %d: %s'):format(kind, #rows, #parts > 0 and table.concat(parts, ', ') or '(none)')
                                 or ('  %-8s not read: %s'):format(kind, tostring(why))
    end
    local r, why = NCN.NearbyVehicles(radius, 0, 0, '')
    local near = type(r) == 'table' and r.nearest or nil
    if not r then
        lines[#lines + 1] = 'nearest vehicle: not read: ' .. tostring(why)
    elseif type(near) ~= 'table' then
        lines[#lines + 1] = 'nearest vehicle: NONE'
    else
        lines[#lines + 1] = ('nearest vehicle: %s @%.0fm'):format(tostring(near.name), near.distanceM or -1)
        local seats, swhy = NCN.ReadSeats(near.eid)
        if not seats then lines[#lines + 1] = '    seats not read: ' .. tostring(swhy)
        else for _, s in ipairs(seats.seats or {}) do lines[#lines + 1] = seatLine(s) end end
    end
    return lines
end

local NEARBY_OBJECTS = {
    name = 'nearby_objects',
    description = 'What is around V: vehicles, people, devices and other objects by kind, nearest first, and the '
        .. "nearest vehicle's seats (occupied, reserved).",
    params = {
        { name = 'radius', type = 'number', description = 'metres, default 30' },
    },
    run = function(a)
        return true, table.concat(McpCommands.NearbyLines(a.radius or 30.0), '\n')
    end,
}

-- ---- the cars (vehicles-native.md) --------------------------------------------------------------------------------

local function mountLine(label, m, why)
    if not m then return ('%-10s not read: %s'):format(label, tostring(why)) end
    if m.mounted ~= true then return ('%-10s on foot'):format(label) end
    if m.car == '' then return ('%-10s in a car we cannot name, seat=%s'):format(label, tostring(m.seat)) end
    local motion = m.moving == nil and 'speed unread' or (m.moving and 'moving' or 'parked')
    return ('%-10s in %s (%s) seat=%s%s, %s'):format(label, tostring(m.name), m.car, tostring(m.seat),
                                                     m.isDriver and ' DRIVER' or '', motion)
end

local MOUNT = {
    name = 'mount',
    description = 'Which car somebody is in, by the mounting facility: V, the last NPC V aimed at and `who` -- the car, '
        .. 'seat, driver, moving -- and the car "get in" would mean.',
    params = {
        { name = 'who', type = 'string', description = 'npcId, e.g. panam' },
    },
    run = function(a)
        local lines = { mountLine('V', NCN.ReadMount('')) }
        local aimed = NCN.LastAimed()
        if aimed and aimed.eid then lines[#lines + 1] = mountLine('aimed', NCN.ReadMount(tostring(aimed.eid))) end
        if a.who and a.who ~= '' then
            local eid, why = NCN.BodyEidOf(a.who)
            lines[#lines + 1] = eid and mountLine(a.who, NCN.ReadMount(eid))
                                or ('%-10s no body: %s'):format(a.who, tostring(why or 'nobody found'))
        end
        local b, bwhy = NCN.ReadBoardableCar()
        lines[#lines + 1] = b and ('boardable: %s'):format(b.car ~= '' and b.car or 'none within 25m')
                            or ('boardable: not read: ' .. tostring(bwhy))
        return true, table.concat(lines, '\n')
    end,
}

local GARAGE = {
    name = 'garage',
    description = "V's garage from VehicleSystem: the cars V has unlocked, by record.",
    run = function()
        local owned, why = NCN.ReadGarage(true)
        if not owned then return false, 'garage: ' .. tostring(why) end
        local lines = { ('owned %d'):format(#owned.cars) }
        for _, c in ipairs(owned.cars) do lines[#lines + 1] = ('  %-22s %s'):format(tostring(c.name), tostring(c.record)) end
        return true, table.concat(lines, '\n')
    end,
}

--- onInit, after McpConsole.Init. deps.runTurn: init.lua's typed turn, for `talk`.
function McpCommands.Init(deps)
    _runTurn = deps and deps.runTurn
    for _, def in ipairs({ CONTACTS, PHONE_CALL, PHONE_DIAL, HANG_UP, PHONE_TEXT, TALK, PROMPT_ANSWER, REACH,
                           PROBE_WHERE, HARVEST_PIN_NAMES, NEARBY_OBJECTS, MOUNT, GARAGE }) do
        McpCommands.Register(def)
    end
    _live = true
    return push()
end

return McpCommands
