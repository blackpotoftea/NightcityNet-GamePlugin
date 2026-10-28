--[[
identity/Eid.lua — ONE entity-id string, for every table keyed on a body.

WHY THIS EXISTS
  `tostring(npc:GetEntityID().hash)` does not return a stable string. CET hands back a uint64 wrapper
  whose tostring appends a suffix, so the same body reads as "9001439" in one place and "9001439ULL"
  in another. Four helpers derived that string independently -- eidOf (Promote), eidHashOf (Party),
  eidKey (AppearanceProbe) and durableIdOf (now NCN.DurableIdOf) -- and only the last one stripped it.

  That is not cosmetic. Promote WROTE aliasByEid under the unstripped form and durableIdOf READ it
  under the stripped one, so a promoted NPC's copy could miss its own alias and be handed a fresh
  `anon_` id -- losing her name, her memory and her voice to a formatting difference.

  The native already learned this: `NormalizeEntityId` (native/src/core/Config.cpp) is digits-only for
  the same reason, and `SqliteMemoryStore::MergeUllKeys()` exists to repair the histories that got
  split before it did. This is that function, on this side of the bridge, so the two agree by
  construction instead of by coincidence.

PURE, in the sense Perception.lua is: `Norm` touches no globals at all, and `Of` uses `IsDefined` only
when the CET global exists, so cet/tests can drive both with a plain table.
]]

local Eid = {}

--- Digits only -- the exact rule NormalizeEntityId applies in C++. "9001439ULL" -> "9001439".
--- Returns '' for nil/garbage, never nil, so callers can compare without a type check first.
---@param raw any
---@return string
function Eid.Norm(raw)
    if raw == nil then return '' end
    return (tostring(raw):gsub('%D', ''))   -- extra parens: gsub returns (s, count)
end

--- A TweakDBID's numeric key, normalised, or '' when it has none we can read.
---
--- ONE PLACE, because it was about to be two. The record STRING is empty on this build, so the hash
--- is what the cast map and rule 2 actually join on -- and two readers of it that disagree would be
--- the same class of bug this module exists for. Takes the id the caller ALREADY read: both callers
--- have one in hand, and a second GetRecordID per body is an RTTI read for nothing.
---
--- `.hash` is the 32-bit half, `.value` the packed 64-bit; native indexes both, so take whichever
--- this binding exposes. `== nil or == 0`, NOT `or`: an unstreamed TweakDBID reads hash 0, which is
--- TRUTHY in Lua, so `or` never reached `.value` and this returned "0" -- a non-empty string that is
--- not a record and that native would then look up.
---@param rid any TweakDBID
---@return string
function Eid.HashOf(rid)
    if rid == nil then return '' end
    local h
    pcall(function()
        h = rid.hash
        if h == nil or h == 0 then h = rid.value end
    end)
    if h == nil or h == 0 then return '' end
    -- A NEGATIVE VALUE IS THE SAME 32 BITS READ AS SIGNED, and it must be folded back before Norm --
    -- whose %D strip would silently delete the '-' and leave a DIFFERENT, valid-looking key. Native
    -- joins on an unsigned decimal (`Crc32Key` = to_string(uint32_t)), and 189 of the 374 records in
    -- the cast map have CRC32 >= 2^31, so this is half the map, not an edge: Character.Ash is
    -- 3795167784 unsigned and -499799512 signed, and stripping the sign yields "499799512".
    -- Whether this binding hands back signed or unsigned is not settled; this makes it not matter.
    if type(h) == 'number' and h < 0 then h = h + 4294967296 end
    -- Norm, because `.value` is a CET uint64 and those stringify with a `ULL` suffix. Unstripped,
    -- "146009537641ULL" misses every key in the map, silently.
    return Eid.Norm(tostring(h))
end

--- A body's normalised entity id, or nil when it has none we can read.
---
--- nil rather than '' here, because "no id" is a real answer a caller must branch on: an undefined
--- handle, a body mid-stream-in, or an entity the engine has already dropped. Every table keyed on a
--- body should key on THIS.
---@param entity any ScriptedPuppet/Entity, or a stub exposing GetEntityID()
---@return string|nil
function Eid.Of(entity)
    if entity == nil then return nil end
    -- IsDefined guards a STALE handle, which a pcall does not: an RTTI read on a dead handle can take
    -- the process down uncatchably (see the CET Observe notes), so the guard is load-bearing, not
    -- defensive. Skipped when the global is absent, i.e. headless tests.
    if IsDefined and not IsDefined(entity) then return nil end

    local raw
    local ok = pcall(function() raw = entity:GetEntityID().hash end)
    if not ok then return nil end

    local s = Eid.Norm(raw)
    return s ~= '' and s or nil
end

--- A body as an event carries it (`actorEid`, `<key>Eid`): nil = no body, so the scan is around V;
--- '' = a body whose id will not read, so the door reaches the participants only -- never a scan
--- around V, which is how a pose 8.7 km away once got a whole camp as witnesses.
---@param body any
---@return string|nil
function Eid.ForEvent(body)
    if body == nil then return nil end
    return Eid.Of(body) or ''
end

-- A decimal string as a full 64-bit value (a node hash, an entity id); nil, why when it is not one.
function Eid.U64(decimal)
    if type(decimal) ~= 'string' or not decimal:match('^%d+$') or decimal == '0'
       or #decimal > 20 or (#decimal == 20 and decimal > '18446744073709551615') then
        return nil, 'invalid decimal entity id'
    end
    -- LuaJIT's integer literal preserves all 64 bits; tonumber would round them.
    local compiled, fn, why = pcall(loadstring, 'return ' .. decimal .. 'ULL')
    if not compiled or not fn then return nil, 'uint64 literal failed: ' .. tostring(why or fn) end
    local ok, value = pcall(fn)
    if not ok then return nil, 'uint64 literal threw: ' .. tostring(value) end
    return value
end

function Eid.Raw(decimal)
    local value, why = Eid.U64(decimal)
    if value == nil then return nil, why end
    local made, raw = pcall(EntityID.new, { hash = value })
    if not made then return nil, 'EntityID.new threw: ' .. tostring(raw) end
    return raw
end

return Eid
