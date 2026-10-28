--[[
turn/PickTarget.lua -- WHO IS V TALKING TO? The rules are native (conversation/TargetSelect, test_target_select;
docs/design/aim-native.md §7): named, aimed at, the last partner if still here, the only person here --
several, one at random -- else nobody. This fetches what they need from the game and keeps the bodies:

    lookAt      -- who V is pointing at (Bodies.LookedAt, itself native)
    candidates  -- everyone V can SEE nearby, nearest-first. The SAME scan the prompt's `nearby` list
                   comes from, so who ANSWERS cannot disagree with who was THERE.
    lastPartner -- the brain's (Brain::LastPartner), read natively: one record of who V talks to

userInput is nil at key-press (no text exists yet): the name rule cannot fire, the rest do not need it.
The TYPE path re-runs this at submit WITH the text and re-targets; the mic resolves only at press.
]]

local PickTarget = {}

local D = {}
local _nativeSaid = false

--- deps: Bodies, NCN, Johnny (KEY, IsUp, Body, Conjurable -- johnny-conjure.md §3.2; optional).
function PickTarget.Init(deps) D = deps or {} end

--- JOHNNY'S ROW, at most one, appended last so no body's index moves (johnny-conjure.md §3.2). Every form is
--- namedOnly: his name or the aim reaches him, a bare "hey" never does. -> row|nil, body|nil, conjure
---   his body is in the scan      -> nil (the scan's row is flagged by the caller)
---   up, but the scan missed him  -> his body: he answers from where he is
---   not up, and conjurable       -> a row with no body: picking it is the conjure
local function johnnyRow(candidates)
    local J = D.Johnny
    if not (J and J.KEY) then return nil end
    for _, c in ipairs(candidates or {}) do
        if c.npcId == J.KEY then return nil end
    end
    if J.IsUp and J.IsUp() then
        local body = J.Body and J.Body()
        if IsDefined(body) then return { name = 'Johnny Silverhand', npcId = J.KEY, namedOnly = true }, body, false end
        return nil
    end
    if J.Conjurable and J.Conjurable() then
        return { name = 'Johnny Silverhand', npcId = J.KEY, namedOnly = true }, nil, true
    end
    return nil
end

--- What the HUD says when Pick found nobody: a rule that could not be asked is not an empty room.
function PickTarget.NobodyLine(why)
    if type(why) == 'string' and why:find('^native: ') then
        return 'Targeting unavailable -- the NightCityNet DLL is out of date'
    end
    return 'Nobody here to talk to'
end

--- -> body|nil, why, npcId|nil, candidates, carrier|nil, conjure. why: addressed | lookat | last | sole | random |
--- aboard | none, or 'native: <reason>' when the rules could not be asked -- never a guess in their place. `carrier` is
--- NCN.ReadAboard's answer when the pick is the voice of the AV V rides in: no body, and body is nil. `conjure` true:
--- V named Johnny and he has no body yet -- the caller summons him and runs the turn on the body that comes.
function PickTarget.Pick(userInput)
    local lookAt = D.Bodies.LookedAt()

    -- los=true and includeHidden=true, NOT OPTIONAL: the last-partner and only-person rules read this
    -- list, so a through-walls one lets a neighbour answer "hey" from next door; and hiding Johnny from
    -- other NPCs must not hide him from V. Stand-ins stay dropped; see Bodies.Nearby.
    local candidates = D.Bodies.Nearby(12.0, 8, nil, nil, true, true)

    local johnnyKey = D.Johnny and D.Johnny.KEY or nil
    local room = {}
    for i, c in ipairs(candidates or {}) do
        local npcId = (type(c.npcId) == 'string') and c.npcId or ''
        room[i] = { name = tostring(c.name or ''), npcId = npcId }
        if johnnyKey and npcId == johnnyKey then room[i].namedOnly = true end
    end
    -- JOHNNY, when the scan has no row for him: his body out of sight, or the name that conjures him.
    local jRow, jBody, jConjure = johnnyRow(candidates)
    local johnnyRowIx = nil
    if jRow then
        room[#room + 1] = jRow
        johnnyRowIx = #room
    end
    -- THE VEHICLE V RIDES IN, when it has a voice: a candidate with no body (speaker-carriers.md §8a), last so
    -- its row never shifts a body's index. Unreadable is not "not aboard", and both just leave it out.
    local aboard = D.NCN.ReadAboard and D.NCN.ReadAboard() or nil
    local carrierRow = nil
    if type(aboard) == 'table' and aboard.aboard == true and type(aboard.npcId) == 'string' then
        room[#room + 1] = { name = tostring(aboard.name or ''), npcId = aboard.npcId, carrier = 'vehicle' }
        carrierRow = #room
    end
    -- notAPerson: the look-at is a RAW crosshair handle, not a member of `candidates`, so the filter that
    -- list applies is carried across. StandsFor, not IsIgnoredBody: that is true of a hidden person too.
    local r, why = D.NCN.ResolveTarget({
        input       = tostring(userInput or ''),
        candidates  = room,
        lookAt      = IsDefined(lookAt) and { notAPerson = D.NCN.StandsFor(lookAt) ~= nil } or nil,
    })
    local npc, carrier, conjure
    if type(r) ~= 'table' then
        why = 'native: ' .. tostring(why)
        if not _nativeSaid then
            _nativeSaid = true
            print('[NightCityNet] TARGETING IS DOWN -- the rules could not be asked: ' .. tostring(why))
        end
    else
        why = tostring(r.why)
        if why == 'lookat' then npc = lookAt
        elseif carrierRow ~= nil and tonumber(r.index) == carrierRow then carrier = aboard
        elseif johnnyRowIx ~= nil and tonumber(r.index) == johnnyRowIx then
            if jConjure then conjure = true else npc = jBody end
        elseif (tonumber(r.index) or 0) > 0 then npc = (candidates[r.index] or {}).npc end
    end
    if carrier then
        print('[NightCityNet] target: ' .. tostring(carrier.name) .. '/' .. tostring(carrier.npcId)
              .. ' (' .. why .. ', the voice of the AV V rides in)')
        return nil, why, carrier.npcId, candidates, carrier
    end
    if conjure then
        print('[NightCityNet] target: Johnny Silverhand/' .. tostring(johnnyKey) .. ' (' .. why .. ', not here yet -- conjured)')
        return nil, why, johnnyKey, candidates, nil, true
    end

    -- Log WHY: the reason is the only thing separating a correct pick from a targeting bug.
    local pickedNpcId = nil
    if IsDefined(npc) then
        local okN, n = pcall(function() return tostring(npc:GetTweakDBFullDisplayName(true)) end)
        -- The record label (WHICH BODY is half a targeting answer) and the npcId to grep a store by.
        -- ExistingName, never NameOf: a log line must not mint anybody a name.
        local key, held = '', nil
        pcall(function()
            local id = D.NCN.NpcIdOf(npc)
            if type(id) == 'string' and id ~= '' then
                pickedNpcId = id
                key  = '/' .. id
                held = D.NCN.ExistingName(id)
            end
        end)
        local shown = (type(held) == 'string' and held ~= '') and held or ((okN and n) or '?')
        print('[NightCityNet] target: ' .. shown .. key .. ' (' .. why .. ')')
    else
        print('[NightCityNet] target: none (' .. why .. ')')
    end

    -- THE ID COMES BACK WITH THE BODY: a body still streaming can answer differently on a second ask. The
    -- room comes back too, so a turn can offer those bodies to the namer without a second scan.
    return npc, why, pickedNpcId, candidates, nil, false
end

return PickTarget
