--- world/WeatherScreens.lua — our weather screens in V's homes: where they stand, and putting them in
--- the world. The text on them is native and drawn by reds/NCNWeatherScreen.reds; this file only
--- spawns. docs/design/weather-window.md.
---
--- A vanilla LCD screen (not a SmartWindow, so E3 Smart Windows never draws on it), spawned per
--- placement under two tags: `ncn_wxscreen` (what the reds checks, and what the activation sweep
--- reclaims) and `ncn_wxscreen_<n>` (the claim, so one can go without the others).
--- Placements are the player's: "place here" in the debug menu saves V's spot to data/weather_screens.json.
local NCN     = require('NCNNatives')
local Geo     = require('world/Geo')
local json    = require('lib/json')
local Cron    = require('lib/Cron')

local WeatherScreens = {}

local TAG        = 'ncn_wxscreen'
local ENT        = 'base\\gameplay\\devices\\lcd_screens\\lcd_screen_1.ent'
local LOOK       = 'lcd_screens_holo_screen_a'
local FILE       = 'data/weather_screens.json'
local AHEAD_M    = 1.5    -- in front of V
local UP_M       = 1.5    -- about eye height above V's feet
local NEAR_M     = 5.0    -- "remove nearest" reaches this far
local SPAWN_WAIT = 3.0    -- after activation, so the activation sweep has run
local STREAM_S   = 10.0

NCN.SpawnRegister(TAG, true)

local _places = nil    -- { {x,y,z,yaw}, ... } once read
local _claims = {}     -- key -> claim, this session only
local _polls  = {}     -- key -> Cron timer waiting for that screen to stream in
local _gen    = 0      -- bumped on every deactivate: a timer from an older session stops itself
local _Lifecycle       -- set by Init

local function log(s) print('[NCN][wxscreen] ' .. s) end

-- Cron is pumped OUTSIDE the session gate (init.lua runUpdate), so every callback here asks this
-- first: an engine call on a world being torn down is the uncatchable crash (AGENTS.md hazard 5).
local function live(gen)
    return _Lifecycle ~= nil and _Lifecycle.IsActive() and (gen == nil or gen == _gen)
end

local function load()
    if _places then return _places end
    _places = {}
    local f = io.open(FILE, 'r')
    if not f then return _places end
    local raw = f:read('*a'); f:close()
    local ok, t = pcall(json.decode, raw)
    if ok and type(t) == 'table' and type(t.screens) == 'table' then
        for _, p in ipairs(t.screens) do
            if type(p.x) == 'number' and type(p.y) == 'number' and type(p.z) == 'number' then
                _places[#_places + 1] = { x = p.x, y = p.y, z = p.z, yaw = tonumber(p.yaw) or 0 }
            end
        end
    else
        log(FILE .. ' unreadable: ' .. tostring(ok and 'no screens list' or t))
    end
    return _places
end

local function save()
    local f, err = io.open(FILE, 'w')
    if not f then log('cannot write ' .. FILE .. ': ' .. tostring(err)); return false end
    f:write(json.encode({ screens = _places or {} })); f:close()
    return true
end

local function des()
    local ok, d = pcall(function() return Game.GetDynamicEntitySystem() end)
    if not ok then log('GetDynamicEntitySystem threw: ' .. tostring(d)); return nil end
    return d
end

local function key(i) return TAG .. '_' .. i end

local function spawnOne(i, p)
    local d = des()
    if not d then log('no DynamicEntitySystem (Codeware missing?)'); return end
    local claimGen, why = NCN.SpawnClaim(key(i))
    if not claimGen then log('screen ' .. i .. ' not spawned: ' .. tostring(why)); return end
    local claim = { tag = key(i), gen = claimGen }
    local spec = DynamicEntitySpec.new()
    spec.templatePath   = ResRef.FromName(ENT)
    spec.appearanceName = CName.new(LOOK)
    spec.position       = Vector4.new(p.x, p.y, p.z, 1.0)
    spec.orientation    = EulerAngles.new(0.0, 0.0, p.yaw):ToQuat()
    spec.persistState   = false
    spec.persistSpawn   = false
    spec.alwaysSpawned  = false
    spec.active         = true
    spec.tags           = { CName.new(TAG), CName.new(key(i)) }
    local id = d:CreateEntity(spec)
    local okH, h = pcall(function() return tostring(id.hash) end)
    if not id or not okH or h == '0' or h == '0ULL' then
        log('screen ' .. i .. ': CreateEntity refused' .. (okH and '' or (' (' .. tostring(h) .. ')')))
        return     -- the claim stays unstreamed; nothing to free
    end
    _claims[key(i)] = claim
    -- Polled until it streams or the session ends, not for a fixed while: a screen in another home
    -- streams in only when V gets there, and an unvouched claim would be quarantined, not freed, on
    -- release (core/SpawnLedger rule 3) -- leaving it behind and doubling it on the next spawn.
    local gen, waited, said = _gen, 0.0, false
    local timer
    timer = Cron.Every(1.0, function()
        if not live(gen) then Cron.Halt(timer); _polls[key(i)] = nil; return end
        waited = waited + 1.0
        local ok, spawned = pcall(function() return d:IsSpawned(id) end)
        if not ok then
            Cron.Halt(timer); _polls[key(i)] = nil
            log('screen ' .. i .. ': IsSpawned threw (' .. tostring(spawned) .. ') -- not vouched')
        elseif spawned then
            Cron.Halt(timer); _polls[key(i)] = nil
            NCN.SpawnStreamed(claim.tag, claim.gen)
        elseif waited >= STREAM_S and not said then
            said = true
            log('screen ' .. i .. ' not in view after ' .. STREAM_S .. ' s -- far away; still waiting')
        end
    end)
    _polls[key(i)] = timer
end

local function despawnOne(i)
    if _polls[key(i)] then Cron.Halt(_polls[key(i)]); _polls[key(i)] = nil end
    local claim = _claims[key(i)]
    _claims[key(i)] = nil
    if claim then
        local _, why = NCN.SpawnRelease(claim.tag, claim.gen)
        if why then log('screen ' .. i .. ' release: ' .. why) end
    end
end

--- Every saved screen, once per session.
function WeatherScreens.SpawnAll()
    local places = load()
    for i, p in ipairs(places) do spawnOne(i, p) end
    if #places > 0 then log('spawning ' .. #places .. ' screen(s)') end
    return #places
end

function WeatherScreens.DespawnAll()
    for i = 1, #(load()) do despawnOne(i) end
end

--- A screen in front of V, facing V. Returns its index.
function WeatherScreens.PlaceHere()
    local player = Game.GetPlayer()
    if not player then return nil, 'no player' end
    local ok, pos, fwd = pcall(function() return player:GetWorldPosition(), player:GetWorldForward() end)
    if not ok then return nil, 'reading V threw: ' .. tostring(pos) end
    if not pos or not fwd then return nil, 'V has no position' end
    local p = { x = pos.x + fwd.x * AHEAD_M, y = pos.y + fwd.y * AHEAD_M, z = pos.z + UP_M }
    p.yaw = Geo.Yaw(pos.x - p.x, pos.y - p.y)
    local places = load()
    places[#places + 1] = p
    save()
    spawnOne(#places, p)
    log(('placed screen %d at (%.1f, %.1f, %.1f) yaw %.0f'):format(#places, p.x, p.y, p.z, p.yaw))
    return #places
end

--- The nearest screen within reach of V: turned half round (`flip`) or removed.
local function nearest()
    local player = Game.GetPlayer()
    local ok, pos = pcall(function() return player:GetWorldPosition() end)
    if not ok then log('reading V threw: ' .. tostring(pos)); return nil end
    if not pos then return nil end
    local best, bestD
    for i, p in ipairs(load()) do
        local dd = Geo.FlatDist({ x = pos.x, y = pos.y }, p)
        if dd and dd <= NEAR_M and (not bestD or dd < bestD) then best, bestD = i, dd end
    end
    return best
end

function WeatherScreens.FlipNearest()
    local i = nearest()
    if not i then return nil, 'no screen within ' .. NEAR_M .. ' m' end
    local p = _places[i]
    p.yaw = (p.yaw + 180) % 360
    save()
    despawnOne(i)
    local gen = _gen
    Cron.After(1.0, function() if live(gen) then spawnOne(i, p) end end)   -- after the free has run
    return i
end

--- Remove screen `i`. Indices shift, so every claim is released and what is left respawns under its new key.
function WeatherScreens.Remove(i)
    if not load()[i] then return nil, 'no screen ' .. tostring(i) end
    WeatherScreens.DespawnAll()
    table.remove(_places, i)
    save()
    local gen = _gen
    Cron.After(1.0, function() if live(gen) then WeatherScreens.SpawnAll() end end)
    return i
end

function WeatherScreens.RemoveNearest()
    local i = nearest()
    if not i then return nil, 'no screen within ' .. NEAR_M .. ' m' end
    return WeatherScreens.Remove(i)
end

function WeatherScreens.Count() return #(load()) end

--- Wire the session edges. Called once from init.lua after the activation sweep is registered.
function WeatherScreens.Init(deps)
    local Lifecycle = deps and deps.Lifecycle
    if not Lifecycle then return false, 'no Lifecycle' end
    _Lifecycle = Lifecycle
    Lifecycle.OnActivate(function()
        _claims = {}
        local gen = _gen
        Cron.After(SPAWN_WAIT, function()
            if live(gen) then WeatherScreens.SpawnAll() end
        end)
    end)
    -- The entities die with the world; the timers stop themselves on the bumped generation.
    Lifecycle.OnDeactivate(function()
        _gen = _gen + 1
        _claims, _polls = {}, {}
    end)
    return true
end

return WeatherScreens
