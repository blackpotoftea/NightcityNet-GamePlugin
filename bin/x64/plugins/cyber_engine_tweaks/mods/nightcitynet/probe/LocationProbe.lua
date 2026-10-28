--[[
probe/LocationProbe.lua — can we read a named NPC's position while she is NOT spawned?

WHY (docs/research/npc-identity-and-location.md)
    Panam is a singleton: ONE community spawn entry ("panam", community 11284313788165891607)
    with 166 phases. She only EXISTS as a puppet when a quest phase activates her AND the player
    is within a distance gate. So "where is Panam" cannot be answered by looking for her entity.

    But the game answers it for itself. NPCPuppet.CheckStubData (vanilla scripts, 2.31) does:
        CreatePersistentID(entityID, gameEntityStubComponentPS.GetPSComponentName())
        GetPersistencySystem().GetConstAccessToPSObject(psid, n"gameEntityStubComponentPS")
        -> GetSpawnerID() / GetOwnerCommunityEntryName()
    and gameEntityStubComponentPS ALSO carries `entityLocalPosition` (RTTI prop, offset 0x80).
    The stub PS is SAVE-PERSISTED, so it exists whether or not the puppet is streamed in.

    The missing link -- getting her EntityID while she is unspawned -- is vanilla too:
        GetFixedEntityIdsFromSpawnerEntityID(spawnerID, entryNames, gi, out ids)
    "Fixed" = deterministic from (spawner, entryName), i.e. valid when she is NOT streamed.

WHAT THIS PROBE IS
    A DIAGNOSTIC, not a feature. Every link in that chain is a CET Lua binding we have not
    exercised before (only `Game.CreateEntityReference` is proven -- npc/AIControl.lua:93). So each
    step PRINTS what it got and says which call failed. A broken binding must be visible in the
    log, never a silent nil.

    Two unknowns it is designed to settle:
      1. Which of these natives CET can actually reach (esp. the GlobalNodeRef -> EntityID cast,
         which is an overloaded global `Cast` -- the likeliest thing to break).
      2. Whether `entityLocalPosition` is world-space or needs composing with the spawner's
         transform. The field name says LOCAL; nothing in the scripts says local to WHAT.
         We print it next to GetNodeTransform() of the same spawner so we can just LOOK.

USAGE
    Debug menu -> "NPC location (unspawned)" -> Probe. Or from another module:
        require('probe/LocationProbe').Run('#panam', 'panam')
    Compare the printed position against Panam's authored default spot,
    (3453.19, -364.96, 133.69) = the Aldecaldos camp.

SAFETY: read-only. No entity-handle deref (the whole point is that there IS no entity). Every
game call is pcall-wrapped and reports failure explicitly.
]]

local NCN             = require('NCNNatives')    -- VoiceKeyOf, ReadNamedPinAt
local json            = require('lib/json')

local LocationProbe = {}

-- Where the ACCUMULATED spawn spots persist. Each SpotDump merges the spots it could resolve THIS
-- run into this file, deduped -- so pressing the button across a few locations builds the full map
-- over time, from the game's own resolver (guaranteed correct), no offline hash archaeology.
local SPOTS_PATH = 'data/spawn_spots.json'

-- Every line ALSO goes to data/locprobe.log, so nobody has to scrape a 3 MB scripting.log or paste
-- console output by hand. Click the button, read the file. Truncated on each Run so the file is
-- always exactly one probe.
local LOG_PATH = 'data/locprobe.log'
local _fh = nil

-- APPEND, not truncate. Opening with 'w' meant pressing CommProbe after SUMMON WIPED the summon's
-- own log -- so the one thing I needed to know (did SetCommunityPhase and ActivateCommunity report
-- ok, or fail?) was destroyed by the very next click. A diagnostic that erases the previous
-- diagnostic is worse than no diagnostic.
local function logOpen(title)
    if _fh then pcall(function() _fh:close() end) end
    local ok, f = pcall(io.open, LOG_PATH, 'a')
    _fh = (ok and f) or nil
    if _fh then _fh:write('\n=== ' .. tostring(title) .. ' ===\n') end
end

-- Wipe the file. Its own button, so clearing is a DECISION rather than a side effect of looking.
function LocationProbe.ClearLog()
    if _fh then pcall(function() _fh:close() end) end
    _fh = nil
    pcall(function()
        local f = io.open(LOG_PATH, 'w')
        if f then f:close() end
    end)
    print('[NCN][loc] locprobe.log cleared')
end

local function log(fmt, ...)
    local line = string.format(fmt, ...)
    print('[NCN][loc] ' .. line)
    if _fh then
        pcall(function()
            _fh:write(line, '\n')
            _fh:flush()          -- flush every line: a CTD must not eat the evidence
        end)
    end
end

local function logClose()
    if _fh then pcall(function() _fh:close() end) end
    _fh = nil
end

-- pcall a game call, print what happened, return (ok, value).
--
-- Logs on SUCCESS too. The first run printed only the two failures, which made it impossible to see
-- how far down the chain it had actually got -- a probe whose job is "which link breaks" must show
-- the links that held.
local function step(name, fn)
    local ok, res = pcall(fn)
    if not ok then
        log('%-34s FAILED: %s', name, tostring(res))
        return false, nil
    end
    if res == nil then
        log('%-34s returned nil', name)
        return false, nil
    end
    log('%-34s ok', name)
    return true, res
end

-- CET DOES NOT USE THE REDSCRIPT SIGNATURE. Two conventions, and the first run of this probe tripped
-- over both:
--
--   * an `out` parameter is NOT passed in -- it comes back as an EXTRA RETURN VALUE.
--   * a trailing GameInstance parameter is injected for you and must NOT be passed.
--
-- So redscript's
--     GetFixedEntityIdsFromSpawnerEntityID(eid, names, gameInstance, out ids)   -- 4 args
-- is, from Lua,
--     Game.GetFixedEntityIdsFromSpawnerEntityID(eid, names)                     -- 2 args -> ids
-- and CET says so, exactly: "requires 2 parameter(s)". Which is good news -- the native EXISTS and
-- CET can see its real arity; we were simply calling it wrong.
--
-- Since the RETURN shape is now the unknown (does the declared Bool come first, then the out-param?
-- or only the out-param?), capture EVERYTHING and report it, rather than guessing again.
local function callN(name, fn, ...)
    local rets = { pcall(fn, ...) }
    if not rets[1] then
        log('%-34s FAILED: %s', name, tostring(rets[2]))
        return nil
    end
    table.remove(rets, 1)   -- drop pcall's ok flag
    local kinds = {}
    for i, v in ipairs(rets) do
        kinds[#kinds + 1] = string.format('[%d]=%s', i, type(v))
    end
    log('%-34s ok -> %d value(s)  %s', name, #rets, table.concat(kinds, ' '))
    return rets
end

-- Find the first returned value that looks like the thing we want.
local function firstTable(rets)
    for _, v in ipairs(rets or {}) do
        if type(v) == 'table' or type(v) == 'userdata' then return v end
    end
    return nil
end

local function vecStr(v)
    if not v then return 'nil' end
    local ok, s = pcall(function()
        return string.format('(%.2f, %.2f, %.2f)', v.x, v.y, v.z)
    end)
    return ok and s or tostring(v)
end

--- Walk the vanilla chain: nodeRef string -> spawner EntityID -> NPC EntityID -> stub PS -> position.
-- @param refStr    community/spawner node ref, e.g. '#panam'
-- @param entryName community spawn entry name, e.g. 'panam'
function LocationProbe.Run(refStr, entryName)
    refStr    = refStr or '#panam'
    entryName = entryName or 'panam'
    logOpen('LocProbe (unspawned) ' .. tostring(refStr) .. ' / ' .. tostring(entryName))

    -- 1. string -> EntityReference. PROVEN binding (npc/AIControl.lua:93 uses this exact call).
    local ok, entRef = step('CreateEntityReference', function()
        return Game.CreateEntityReference(refStr, {})
    end)
    if not ok then return end

    -- The NodeRef lives on the EntityReference. Field name is `reference` in the scripts;
    -- print the whole thing if that lookup is wrong so we can see the real shape.
    local nodeRef = entRef.reference
    if nodeRef == nil then
        log('EntityReference has no .reference field -- dumping: %s', tostring(entRef))
        return
    end
    log('%-34s ok', 'nodeRef')

    -- 2. NodeRef -> GlobalNodeRef. Using the *WithEntityID* variant deliberately: it takes a
    --    plain EntityID as context, which avoids Cast<GlobalNodeRef>(GlobalNodeID.GetRoot())
    --    -- an overloaded global `Cast` that CET may not disambiguate.
    local player = Game.GetPlayer()
    if not player then log('no player'); return end
    local okG, globalRef = step('ResolveNodeRefWithEntityID', function()
        return Game.ResolveNodeRefWithEntityID(nodeRef, player:GetEntityID())
    end)
    if not okG then
        log('  ^ if this failed, try Game.ResolveNodeRef(nodeRef, Cast(GlobalNodeID.GetRoot()))')
        return
    end

    -- 3. GlobalNodeRef -> the spawner's entEntityID.
    --
    --    `Game.Cast(globalRef)` SUCCEEDS but hands back the wrong thing. Cast is overloaded in the
    --    scripts (GlobalNodeRef->EntityID and GlobalNodeRef->PersistentID) and Lua cannot pick the
    --    overload, so it returned an object that merely LOOKS right -- it has a .hash, exactly like
    --    an EntityID does -- and the failure only surfaced one call later, as
    --        GetFixedEntityIdsFromSpawnerEntityID: parameter 1 must be entEntityID
    --    Which is the most useful error we could have got: CET type-checks the argument, so it will
    --    tell us the moment we hand it something that is not a real entEntityID.
    --
    --    So build the EntityID EXPLICITLY. For a static entity the EntityID hash IS the resolved
    --    global node ref hash -- that is how the engine derives them -- so this is not a workaround,
    --    it is the actual construction.
    log('globalNodeRef hash = %s', tostring(globalRef.hash))
    local okE, spawnerId = step('EntityID.new{hash=globalRef.hash}', function()
        return EntityID.new({ hash = globalRef.hash })
    end)
    if not okE then return end
    log('spawner EntityID.hash = %s', tostring(spawnerId.hash))
    log('  (research doc: Panam community entityId.hash should be 11284313788165891607)')

    -- 3b. The spot's world transform, straight from the node -- no spawn required.
    --
    --     redscript: Bool GetNodeTransform(GlobalNodeRef, out Transform)
    --     CET:       found, transform = Game.GetNodeTransform(globalRef)      <- ONE argument
    --
    --     CHECK `found`. The first fixed run printed "(0.00, 0.00, 0.00)" and I read that as "the
    --     node is at the origin" -- it is not, it is the DEFAULT-CONSTRUCTED Transform you get back
    --     when found == false. An out-param you did not ask about is not evidence.
    --
    --     A false here is not necessarily a bug: #panam is a COMMUNITY SPAWNER ref, and a spawner
    --     is not required to be a streamed world node with a transform. The stub PS below is the
    --     route that matters; this is a bonus read.
    local trRets = callN('GetNodeTransform(spawner)', Game.GetNodeTransform, globalRef)
    if trRets then
        -- NOT `(type(x)=='boolean') and x or nil` -- the classic Lua and/or trap. When x is FALSE
        -- that expression evaluates `false or nil` and yields NIL, so a perfectly good `false`
        -- printed as "found=nil" and I read it as "the call did not tell us". It did tell us.
        local found = nil
        if type(trRets[1]) == 'boolean' then found = trRets[1] end
        local tr  = firstTable(trRets)
        local pos = nil
        pcall(function() pos = tr and tr.position end)
        if found == false then
            log('spawner node transform: NOT FOUND (the 0,0,0 is a default Transform, not a position)')
            log('  ^ expected-ish: a community spawner ref need not be a streamed node with a transform.')
        else
            log('spawner node world position = %s   (found=%s)', vecStr(pos), tostring(found))
        end
    end

    -- 4. spawner + entry -> the NPC's stable EntityID, valid WHILE SHE IS UNSPAWNED.
    --
    --    redscript: GetFixedEntityIdsFromSpawnerEntityID(eid, names, gameInstance, out ids)
    --    CET:       ids = Game.GetFixedEntityIdsFromSpawnerEntityID(eid, names)   <- TWO arguments
    --    (GameInstance is injected; the out-array comes back as a return value.)
    --
    --    The entry names are declared [CName], so hand it CNames rather than trusting an implicit
    --    string conversion -- param 1 already taught us that CET checks these types strictly.
    --
    --    IT SUCCEEDS AND RETURNS AN EMPTY ARRAY -- and we know that is NOT a wrong spawner id.
    --    The hash derived live above is 11284313788165891607, which is EXACTLY the community
    --    entityId this project extracted offline from the shipped archives (tools/npc_placements.py).
    --    Live game and static archive agree to the digit, so steps 1-3 of the chain are PROVEN and
    --    there is nothing left to control for. (A control was written for this and deleted: the
    --    experiment it would have run had already been answered by the hash printed two lines up.)
    --
    --    So the remaining explanation is that this enumerates entities the spawner has actually
    --    CREATED -- and it is empty because she is not spawned. RunOnNpc() below tests that directly,
    --    and does it with GROUND TRUTH to check the answer against.
    local function tryIds(label, eid, names)
        local rets = callN(label, Game.GetFixedEntityIdsFromSpawnerEntityID, eid, names)
        if not rets then return nil end
        local t = firstTable(rets)
        if type(t) ~= 'table' then return nil end
        -- Do NOT trust `#t`. Count with pairs() and DUMP it: a CET-marshalled array can come back
        -- with keys `#` does not see, and "empty" would then be a lie about a table that has data.
        local n = 0
        for k, v in pairs(t) do
            n = n + 1
            log('    %s[%s] = %s', label, tostring(k), tostring(v))
        end
        log('  -> %d entr%s', n, n == 1 and 'y' or 'ies')
        return (n > 0) and t or nil
    end

    local ids = tryIds('ids(derived, CName)', spawnerId, { CName.new(entryName) })
    if not ids then ids = tryIds('ids(derived, string)', spawnerId, { entryName }) end

    -- The spawner id is NOT the problem: the hash derived above matches the community entityId
    -- extracted from the archives exactly, so steps 1-3 are proven. An empty array therefore means
    -- this enumerates entities the spawner has actually CREATED -- empty because she is not spawned.
    -- RunOnNpc() tests that directly, with ground truth.
    if not ids then
        log('no fixed entity ids -- she is not spawned. Use LocProbe(NPC) with her in front of you.')
        return
    end

    -- pairs(), not ipairs(): tryIds already found this table can carry keys `#` does not report, and
    -- ipairs stops at the first integer gap -- it would silently walk zero entries over a table we
    -- have just proved has data in it.
    local i = 0
    for _, eid in pairs(ids) do
        i = i + 1
        local okH, h = pcall(function() return eid.hash end)
        if not okH then
            log('[%d] not an EntityID (%s) -- the array holds something else', i, tostring(eid))
            goto continue
        end
        -- The SDK bands: dynamic <= 0xFFFFFF; persistable = [9e6, 1e7). If she lands in the
        -- persistable pool, her id is save-stable -- see research doc §9.
        --
        -- pcall'd: on LuaJIT `h` is a uint64 cdata, and comparing cdata to a Lua number can throw.
        -- The band is a nicety; the hash is the finding. Never lose the finding to the nicety.
        local band = '?'
        pcall(function()
            band = 'static (>0xFFFFFF)'
            if h and h <= 0xFFFFFF then
                band = (h >= 9000000 and h < 10000000) and 'DYNAMIC/persistable [9e6,1e7)'
                                                        or 'dynamic/transient'
            end
        end)
        log('[%d] EntityID.hash = %s   band = %s', i, tostring(h), band)

        -- 5+6. EntityID -> PersistentID -> the save-persisted stub PS.
        local okP, ps = step('GetConstAccessToPSObject(stubPS)', function()
            local compName = gameEntityStubComponentPS.GetPSComponentName()
            local psid     = Game.CreatePersistentID(eid, compName)
            return Game.GetPersistencySystem():GetConstAccessToPSObject(psid, CName.new('gameEntityStubComponentPS'))
        end)
        if not okP then
            log('  ^ no stub PS -- she may never have been spawned in this save yet')
        else
            -- Vanilla getters (declared in the scripts) -- these confirm identity.
            local _, spId  = step('  stubPS:GetSpawnerID()', function() return ps:GetSpawnerID() end)
            local _, entId = step('  stubPS:GetOwnerCommunityEntryName()', function() return ps:GetOwnerCommunityEntryName() end)
            if spId  then log('  stub spawnerID = %s (expect %s)', tostring(spId.hash), tostring(spawnerId.hash)) end
            if entId then log('  stub entryName = %s (expect %q)', tostring(entId.value or entId), entryName) end

            -- THE PAYOFF: the persisted position. RTTI prop, not declared in vanilla scripts,
            -- but CET reads reflection-registered props straight off the handle.
            local okPos, pos = step('  stubPS.entityLocalPosition', function() return ps.entityLocalPosition end)
            if okPos then
                log('  entityLocalPosition = %s', vecStr(pos))
                log('  ^^ compare to Panam default spot (3453.19, -364.96, 133.69) = Aldecaldos camp.')
                log('     If it matches -> the field is WORLD space and we can track her unspawned.')
                log('     If it is small/near-origin -> it is LOCAL and needs the spawner transform.')
            end
        end
        ::continue::
    end
    log('--- done ---')
    logClose()
end

--- Probe a LIVE, SPAWNED NPC -- and this is the experiment that actually settles it.
--
-- WHY THIS BEATS THE UNSPAWNED CHAIN
--   The unspawned route hands us `entityLocalPosition` with nothing to check it against. We would be
--   staring at three numbers, guessing whether they are world-space, and "compare it to the camp
--   spot (3453.19, -364.96, 133.69)" only works if she happens to be standing on her authored spot.
--   If she is anywhere else, a mismatch tells us NOTHING -- is the field local, or has she simply
--   moved? That is not an experiment, it is a coin flip with extra steps.
--
--   With her SPAWNED, we have GROUND TRUTH: the entity's real world position. Print the two side by
--   side and the question answers itself, with no interpretation and no assumption about where she
--   is standing:
--
--       entityLocalPosition ~= worldPosition   -> the field is WORLD space. Tracking works.
--       entityLocalPosition ~= (0,0,0)-ish     -> it is LOCAL to the spawner, and must be composed.
--
--   It also settles the EntityID band (is her id save-stable?) from a real, live id rather than a
--   derived one -- research doc S9 Q3.
--
-- And it explains the empty array: GetFixedEntityIdsFromSpawnerEntityID with the CORRECT spawner id
-- (we proved it correct -- the derived hash matches the baked one exactly) returned zero entries
-- while she was not spawned. So it very likely enumerates entities the spawner has actually CREATED.
-- Run this while she is in front of you and we find out.
--
-- Aim at Panam (or any named NPC) and press the button. Read-only.
function LocationProbe.RunOnNpc(npc)
    if not IsDefined(npc) then
        log('no NPC -- look at one in gameplay first (this probes a SPAWNED npc)')
        return
    end
    logOpen('LocProbe (live NPC)')

    local name = require('NCNNatives').BodyName(npc)
    log('npc = %s', name ~= '' and name or '?')

    -- GROUND TRUTH. Whatever the stub says, the entity is really HERE.
    local worldPos = nil
    local okW = pcall(function() worldPos = npc:GetWorldPosition() end)
    log('world position (ground truth) = %s', okW and vecStr(worldPos) or 'FAILED')

    local eid = nil
    local okI = pcall(function() eid = npc:GetEntityID() end)
    if not okI or not eid then log('GetEntityID FAILED'); return end
    log('EntityID.hash = %s', tostring(eid.hash))
    -- Is her id save-stable? Research doc S9 Q3. persistable = [9e6, 1e7) inside the dynamic band.
    local band = '?'
    pcall(function()
        band = 'static (>0xFFFFFF)'
        if eid.hash and eid.hash <= 0xFFFFFF then
            band = (eid.hash >= 9000000 and eid.hash < 10000000)
                   and 'DYNAMIC/persistable [9e6,1e7) -- SAVE-STABLE' or 'dynamic/transient'
        end
    end)
    log('band = %s', band)

    -- The same stub PS the unspawned route was reaching for -- but now we can CHECK its answer.
    local okP, ps = step('GetConstAccessToPSObject(stubPS)', function()
        local compName = gameEntityStubComponentPS.GetPSComponentName()
        local psid     = Game.CreatePersistentID(eid, compName)
        return Game.GetPersistencySystem():GetConstAccessToPSObject(psid, CName.new('gameEntityStubComponentPS'))
    end)
    if not okP then
        log('no stub PS on a SPAWNED npc -- so this route does not apply to this character.')
        log('  (a crowd NPC has no community stub; a named one should. Try Panam / Judy / Vik.)')
        return
    end

    local _, spId  = step('  stubPS:GetSpawnerID()', function() return ps:GetSpawnerID() end)
    local _, entId = step('  stubPS:GetOwnerCommunityEntryName()', function() return ps:GetOwnerCommunityEntryName() end)
    if spId  then log('  stub spawnerID = %s', tostring(spId.hash)) end
    if entId then log('  stub entryName = %s', tostring((entId and entId.value) or entId)) end

    local okPos, pos = step('  stubPS.entityLocalPosition', function() return ps.entityLocalPosition end)
    if not okPos then return end

    log('  entityLocalPosition = %s', vecStr(pos))
    log('  world position      = %s', vecStr(worldPos))

    -- THE ANSWER, computed rather than eyeballed.
    local dx, dy, dz = nil, nil, nil
    pcall(function()
        dx = math.abs((pos.x or 0) - (worldPos.x or 0))
        dy = math.abs((pos.y or 0) - (worldPos.y or 0))
        dz = math.abs((pos.z or 0) - (worldPos.z or 0))
    end)
    -- A mismatch has TWO readings and they are not the same finding:
    --   * the field is local to the spawner and must be composed with its transform, or
    --   * it is world-space but STALE -- the position she was last persisted at, not where she is.
    -- Both are useful; they need different code. Move her (walk her somewhere), re-run, and see
    -- whether the value follows her. That is the only thing that tells them apart.
    if dx then
        local near = (dx < 1.0 and dy < 1.0 and dz < 2.0)
        log('  delta = (%.2f, %.2f, %.2f)  ==> %s', dx, dy, dz,
            near and 'WORLD SPACE — trackable unspawned'
                 or  'not live world-space (local, or a stale last-known position)')
    end
    log('--- done ---')
    logClose()
end

--- The COMMUNITY route, via Codeware. This is the one that matters now.
--
-- WHAT WE LEARNED FROM RunOnNpc
--   entityLocalPosition IS world space -- delta was (0.00, 0.00, 0.00) against her real position, to
--   the centimetre. The mechanism is proven. And it is save-persisted, so it exists while she is not
--   a body in the world. That is the whole feature.
--
--   But the Panam we measured was NOT the community singleton:
--       stub spawnerID = 10634   (her OWN entity id, not the community 11284313788165891607)
--       stub entryName = <empty>
--   She was minted by a SCENE (acquisitionPlan spawnDespawn -- mechanism #4 in the research doc),
--   which is exactly why GetFixedEntityIdsFromSpawnerEntityID(community, "panam") returned nothing:
--   that spawner never created her. Her EntityID is 10634, in the dynamic/TRANSIENT band -- not the
--   persistable [9e6,1e7) pool -- so it is not save-stable and cannot be a persistent key. (voiceTag
--   stays the memory key, now for a proven reason rather than a good one.)
--
-- SO: ask the COMMUNITY, not the spawner. Codeware's WorldStateSystem wraps it, and the same wrapper
-- carries SetCommunityPhase -- which is the SUMMON lever (research doc S8.4, option B: borrow the
-- singleton rather than spawn a second Panam).
--
-- Every call here is unproven from Lua, so it probes rather than assumes: it lists what the wrapper
-- actually exposes on THIS build before calling anything, and reports each result. Read-only --
-- nothing here activates or moves anybody.
-- THE API BELOW IS COPIED FROM CODEWARE'S OWN DECLARATIONS, not guessed. Source of truth:
--   <mods>/Codeware/red4ext/plugins/Codeware/Scripts/Codeware.Global.reds
--
--   line 43606  WorldStateSystem extends IGameSystem
--                 GetCommunity(community: NodeRef) -> ref<CommunityWrapper>
--                 ActivateCommunity(community: NodeRef, opt entry: CName)
--                 DeactivateCommunity(community: NodeRef, opt entry: CName)
--                 ResetCommunity(community: NodeRef)
--                 SetCommunityPhase(community: NodeRef, entry: CName, phase: CName)   <- THE SUMMON LEVER
--   line 43628  @addMethod(GameInstance) GetWorldStateSystem() -> ref<WorldStateSystem>
--
--   line 43388  CommunityWrapper
--                 GetEntries() -> array<ref<CommunityEntryWrapper>>
--                 GetActiveEntityIDs() -> array<EntityID>
--                 GetTemplateData() -> ref<communityCommunityTemplateData>
--
--   line 43378  CommunityEntryWrapper          <- the per-entry object. THIS is where it all lives.
--                 IsActive() -> Bool
--                 GetName() -> CName
--                 GetPhases() -> array<CName>
--                 GetSpawnedEntityIDs()  -> array<EntityID>
--                 GetRestoredEntityIDs() -> array<EntityID>
--                 GetReservedEntityIDs() -> array<EntityID>
--
-- I previously wrote this function against methods I had INVENTED (IsActive/GetPhases directly on
-- CommunityWrapper, GetSpawnedEntityIDs on the community). None of them exist -- those names are on
-- CommunityEntryWrapper and PopulationSpawnerWrapper, which are different classes. The declarations
-- were sitting on disk the whole time. Read the API; do not infer it from a doc.

function LocationProbe.RunCommunity(refStr)
    refStr = refStr or '#panam'
    logOpen('CommProbe ' .. tostring(refStr))

    local okS, wss = step('GetWorldStateSystem', function() return Game.GetWorldStateSystem() end)
    if not okS then
        log('  ^ Codeware not loaded? WorldStateSystem is a Codeware native.')
        return
    end

    local okR, nodeRef = step('nodeRef', function()
        return Game.CreateEntityReference(refStr, {}).reference
    end)
    if not okR then return end

    local okC, community = step('GetCommunity(NodeRef)', function()
        return wss:GetCommunity(nodeRef)
    end)
    if not okC then return end

    -- GetEntries -> CommunityEntryWrapper[]. Panam's community carries the "panam" entry (and the
    -- registry says a second, "panam_holo").
    -- WHERE ARE WE, AND WHERE IS THE SPOT? I have twice now told the user "she is 5 km away" and
    -- "you are probably at the new camp" WITHOUT MEASURING EITHER. Measure both.
    --
    -- The phase spot nodes are readable at runtime -- GetNodeTransform on the spot's NodeRef -- so
    -- there is no excuse for guessing which camp anybody is standing in.
    local pp = nil
    pcall(function() pp = Game.GetPlayer():GetWorldPosition() end)
    log('V is at %s', vecStr(pp))

    for _, spot in ipairs({ '#ws_panam_default', '#ws_panam_default_newcamp' }) do
        local sp = nil
        pcall(function()
            local sref = Game.CreateEntityReference(spot, {}).reference
            local sg   = Game.ResolveNodeRefWithEntityID(sref, Game.GetPlayer():GetEntityID())
            local rets = { Game.GetNodeTransform(sg) }
            for _, v in ipairs(rets) do
                if type(v) ~= 'boolean' then
                    local p2 = v and v.position
                    if p2 and p2.x then sp = p2 end
                end
            end
        end)
        if sp and pp then
            local dx, dy, dz = sp.x - pp.x, sp.y - pp.y, (sp.z or 0) - (pp.z or 0)
            local d = math.sqrt(dx * dx + dy * dy + dz * dz)
            log('  spot %-28s %s   %.0f m from V', spot, vecStr(sp), d)
        else
            log('  spot %-28s not resolvable', spot)
        end
    end

    local okE, entries = step('GetEntries()', function() return community:GetEntries() end)
    if not okE then return end

    local count = 0
    for _, e in pairs(entries) do
        count = count + 1
        local name = '?'
        pcall(function() local n = e:GetName(); name = tostring((n and n.value) or n) end)

        local active = nil
        pcall(function() active = e:IsActive() end)
        log('entry %q  active=%s', name, tostring(active))

        -- The phases ARE the move vocabulary: SetCommunityPhase(ref, entry, phase) is how a quest
        -- relocates her, and how we would. "default"/"default_newcamp" are CDPR's own idle slots.
        local phases = nil
        pcall(function() phases = e:GetPhases() end)
        if phases then
            local pn, shown = 0, {}
            for _, p in pairs(phases) do
                pn = pn + 1
                if pn <= 8 then shown[#shown + 1] = tostring((p and p.value) or p) end
            end
            log('  %d phase(s): %s%s', pn, table.concat(shown, ', '), pn > 8 and ', ...' or '')
        end

        -- THE PAYOFF. Any EntityID here can be fed to the stub PS, and RunOnNpc PROVED that read
        -- gives an exact world position -- so this is "where is she", spawned or not.
        for _, m in ipairs({ 'GetSpawnedEntityIDs', 'GetRestoredEntityIDs', 'GetReservedEntityIDs' }) do
            local ids = nil
            local okI = pcall(function() ids = e[m](e) end)
            if okI and ids then
                local n = 0
                for _, eid in pairs(ids) do
                    n = n + 1
                    local h = nil
                    pcall(function() h = eid.hash end)
                    log('  %s [%d] EntityID.hash = %s', m, n, tostring(h))
                    if h then LocationProbe.ReadStub(eid) end
                end
                if n == 0 then log('  %s: none', m) end
            else
                log('  %s: FAILED', m)
            end
        end
    end
    if count == 0 then log('community has NO entries') end
    log('--- done ---')
    logClose()
end

--- SUMMON. The first thing in this file that WRITES to game state.
--
-- WHAT WE LEARNED THAT MAKES THIS THE RIGHT MOVE
--   The community reserved EntityID 9003591 for entry "panam" -- in the save-stable [9e6,1e7) band --
--   but it has NO STUB: spawned none, restored none, active=false. RESERVED means the id is
--   ALLOCATED, not that anything was ever created under it. So entityLocalPosition is not a live
--   oracle of where the quest system thinks she is; it is where she was LAST PERSISTED, and it only
--   exists once she has actually been a body. Useful for "you last saw her at the camp" -- useless
--   for "where is she right now" when she has never been met.
--
--   The summon needs none of it. The lever is SetCommunityPhase + ActivateCommunity, both verified
--   against Codeware's declarations, and `default` is confirmed live as a real phase name.
--
-- WHY BORROW RATHER THAN SPAWN A COPY (research doc S8.4 option B)
--   Panam's body belongs to the quest system. Spawning our OWN Character.Panam is what every other
--   mod does and it works -- but then there are TWO Panams, and keeping the other one hidden is a
--   permanent policing job (CyberScript despawns 47x vs spawns 28x, which tells the whole story).
--   Borrowing the singleton makes double-Panam impossible BY CONSTRUCTION: the quest never asks, it
--   just takes, so the hand-back is automatic. We do not implement "release" -- we implement LET GO.
--
-- THE RULES, and they are not optional:
--   * Only ever write the IDLE phase. `default` / `default_newcamp` is CDPR's own "no quest wants
--     her" slot. We are writing the same slot the game writes when it has nothing for her -- not
--     competing for a quest phase.
--   * Lose every tie. If a quest takes her, we let go. The quest ALWAYS wins.
--
-- THIS IS A PROBE, NOT THE FEATURE. It does one write and gives you the undo, so we can find out
-- whether the community even honours the request before building anything on top of it.
--
-- SAVE FIRST. This writes to the community system.
function LocationProbe.Summon(refStr, entryName, phase)
    refStr    = refStr or '#panam'
    entryName = entryName or 'panam'
    phase     = phase or 'default'
    logOpen('SUMMON ' .. tostring(refStr) .. ' / ' .. tostring(entryName) .. ' -> ' .. tostring(phase))

    local okS, wss = step('GetWorldStateSystem', function() return Game.GetWorldStateSystem() end)
    if not okS then return end
    local okR, nodeRef = step('nodeRef', function()
        return Game.CreateEntityReference(refStr, {}).reference
    end)
    if not okR then return end

    -- Phase FIRST, then activate: setting the phase decides WHERE she is spawned, so activating
    -- before it is set would spawn her at whatever phase was left over.
    step('SetCommunityPhase', function()
        wss:SetCommunityPhase(nodeRef, CName.new(entryName), CName.new(phase))
        return true
    end)
    step('ActivateCommunity', function()
        wss:ActivateCommunity(nodeRef, CName.new(entryName))
        return true
    end)

    log('requested. Now press CommProbe: if GetSpawnedEntityIDs is non-empty, she is coming.')
    log('  (she still has to STREAM IN -- and vanilla gates her presence on player distance, so a')
    log('   community activated far away may not produce a body until you are near the phase spot.)')
    logClose()
end

--- Let go. The undo for Summon -- and the thing the real feature does on EVERY quest tie.
function LocationProbe.Release(refStr, entryName)
    refStr    = refStr or '#panam'
    entryName = entryName or 'panam'
    logOpen('RELEASE ' .. tostring(refStr) .. ' / ' .. tostring(entryName))

    local okS, wss = step('GetWorldStateSystem', function() return Game.GetWorldStateSystem() end)
    if not okS then return end
    local okR, nodeRef = step('nodeRef', function()
        return Game.CreateEntityReference(refStr, {}).reference
    end)
    if not okR then return end

    -- DEACTIVATE FIRST, then reset.
    --
    -- ResetCommunity alone did NOT remove her: it puts the entry's CONFIG back, it does not despawn a
    -- body that already exists. So the release was a no-op on the only thing anyone can see. Undo has
    -- to undo the thing that happened -- ActivateCommunity spawned her, so DeactivateCommunity is
    -- what un-spawns her, and ResetCommunity then puts the phase back where the game had it.
    step('DeactivateCommunity', function()
        wss:DeactivateCommunity(nodeRef, CName.new(entryName))
        return true
    end)
    step('ResetCommunity', function()
        wss:ResetCommunity(nodeRef)
        return true
    end)

    log('released. If she is still standing there she is still a FOLLOWER -- our AI is holding her,')
    log('  not the community. Untick "Allow Follow / Join" in Talk, or walk away and she frees.')
    logClose()
end

--- WHERE IS SHE -- all of her, because there can be more than one.
--
-- THE THING THAT MAKES THIS NECESSARY: a named character is not one body. Proven live --
--
--   the Panam in V's apartment for mq055 had     stub spawnerID = her OWN entity id
--                                                stub entryName = <empty>
--                                                EntityID 10634 (dynamic/TRANSIENT)
--   while the community entry, at the same time, was active=false with NOTHING spawned.
--
-- She was minted by the SCENE (acquisitionPlan spawnDespawn), not by the community. So:
--
--   * BORROWING protects us from fighting the quest over the COMMUNITY body -- that is real, and it
--     is why the hand-back is automatic.
--   * It does NOT stop a SCENE minting its own Panam. Walk a summoned Panam into the apartment while
--     mq055 is live and you can have TWO. That is the hazard, and it is why "lose every tie" is a
--     rule and not a nicety.
--
-- So "where is Panam" is not one question. This asks all of them and prints every body it finds:
--
--   1. THE COMMUNITY   -- GetSpawnedEntityIDs / GetRestoredEntityIDs, then the stub for each.
--   2. THE WORLD       -- every NPC near V whose voiceTag matches. This is the ONLY way to see a
--                         SCENE-spawned body, because the community does not know about it.
--   3. LAST KNOWN      -- the reserved id's stub, if she has ever been stubbed. Note this is where
--                         she was LAST PERSISTED, not where the quest system thinks she is: a
--                         RESERVED id with no stub means the id is allocated and nothing was ever
--                         created under it (measured -- reserved 9003591, stub nil).
function LocationProbe.WhereIs(refStr, entryName)
    refStr    = refStr or '#panam'
    entryName = entryName or 'panam'
    logOpen('WHERE IS ' .. tostring(entryName))

    local player = Game.GetPlayer()
    local pp = nil
    pcall(function() pp = player:GetWorldPosition() end)
    log('V is at %s', vecStr(pp))

    local function distTo(p)
        if not (p and pp) then return nil end
        local dx, dy, dz = (p.x or 0) - pp.x, (p.y or 0) - pp.y, (p.z or 0) - pp.z
        return math.sqrt(dx * dx + dy * dy + dz * dz)
    end

    local found = 0

    -- ---- 1. THE COMMUNITY (the singleton the quests move, and the one we summon)
    local okS, wss = step('GetWorldStateSystem', function() return Game.GetWorldStateSystem() end)
    if okS then
        local ok2, community = pcall(function()
            local nodeRef = Game.CreateEntityReference(refStr, {}).reference
            return wss:GetCommunity(nodeRef)
        end)
        if ok2 and community then
            local entries = nil
            pcall(function() entries = community:GetEntries() end)
            for _, e in pairs(entries or {}) do
                local nm = '?'
                pcall(function() local n = e:GetName(); nm = tostring((n and n.value) or n) end)
                if nm == entryName then
                    local active = nil
                    pcall(function() active = e:IsActive() end)
                    log('[community] entry %q active=%s', nm, tostring(active))
                    for _, m in ipairs({ 'GetSpawnedEntityIDs', 'GetRestoredEntityIDs' }) do
                        local ids = nil
                        pcall(function() ids = e[m](e) end)
                        for _, eid in pairs(ids or {}) do
                            found = found + 1
                            local p = LocationProbe.ReadStub(eid)
                            local d = p and distTo(p)
                            log('[community] BODY via %s  %s', m,
                                d and string.format('%.0f m from V', d) or '(no stub)')
                        end
                    end
                end
            end
        end
    end

    -- ---- 2. THE WORLD. The only way to see a SCENE-spawned body.
    local nearby = nil
    pcall(function() nearby = player:GetNPCsAroundObject() end)
    for _, npc in ipairs(nearby or {}) do
        if IsDefined(npc) then
            local key = nil
            local okK, k = pcall(NCN.VoiceKeyOf, npc)
            if okK then key = k end
            if type(key) == 'string' and key == entryName then
                found = found + 1
                local np, h = nil, nil
                pcall(function() np = npc:GetWorldPosition() end)
                pcall(function() h = npc:GetEntityID().hash end)
                local d = distTo(np)
                log('[world] BODY  EntityID=%s  %s  %s', tostring(h), vecStr(np),
                    d and string.format('%.0f m from V', d) or '')
                -- Whose body is it? An EMPTY entryName means a SCENE minted it, not the community.
                LocationProbe.ReadStub(npc:GetEntityID())
            end
        end
    end

    if found == 0 then
        log('NO BODY ANYWHERE. She does not currently exist.')
        log('  (the community reserves an id for her, but RESERVED != CREATED -- nothing was ever')
        log('   stubbed under it, so there is no last-known position either.)')
    elseif found > 1 then
        log('>>> %d BODIES. That is a DOUBLE-PANAM. A scene minted one while another exists.', found)
    end
    log('--- done ---')
    logClose()
end

--- CAN WE ADD A COMMUNITY PHASE AT RUNTIME? And does the engine already schedule?
--
-- WHY THIS MATTERS: SetCommunityPhase can only pick from the 166 phases CDPR authored. Two of the
-- three places we want Panam (camp, Afterlife) have authored spots. V's apartment does not. If we can
-- ADD a phase, we can put her anywhere -- and the schedule feature stops being a mod-side clock.
--
-- AND THE ENGINE ALREADY HAS THE CLOCK. From Codeware's own declarations:
--
--     communitySpawnEntry
--         phases: array<ref<communitySpawnPhase>>          <- all public native let = WRITABLE
--     communitySpawnPhase
--         phaseName: CName
--         timePeriods: array<communityPhaseTimePeriod>
--     communityPhaseTimePeriod
--         hour: communityECommunitySpawnTime               <- Morning/Day/Evening/Night/Midnight
--                                                             AND _1_00 .. _24_00 (hourly!)
--         quantity: Uint16
--         spotNodeRefs: array<NodeRef>                     <- WHERE she is at that hour
--
-- timePeriods is an array of (hour -> spot). That IS the Judy-routine feature, built into the engine:
-- CDPR's own NPC scheduling, which is how crowds already work. So "00:00-06:00 at the camp,
-- 20:00-02:00 at the Afterlife" may be DATA in one phase rather than a clock we run ourselves.
--
-- THREE UNKNOWNS, and this probe answers all three:
--   1. Does reading entry.phases / GetTemplateData() work at all from Lua?
--   2. Can we WRITE the array back -- i.e. does CET marshal a modified array of handles?
--   3. Does the community system RE-READ the template after we mutate it, or is it cached at load?
--
-- EVERY SPAWN SPOT SHE HAS, AND HOW MANY WE CAN ACTUALLY SEE.
--
-- Answers "how many spots can we LIST vs how many can we RESOLVE to a position?". The list is her
-- whole authored set (all phases, map-wide -- it is static template data). A position only comes back
-- for spots whose sector is currently STREAMED, so the resolved count is "spots near enough to place
-- her at right now". Read-only.
--
-- This is the data behind the "nearest authored spot to V" fallback: if any spot resolves close to V,
-- we could phase her there with zero save risk -- no stub write, no copy.
function LocationProbe.SpotDump(refStr, entryName)
    refStr    = refStr or '#panam'
    entryName = entryName or 'panam'
    logOpen('SPOT DUMP ' .. tostring(entryName))

    local pp = nil
    pcall(function() pp = Game.GetPlayer():GetWorldPosition() end)
    log('V is at %s', vecStr(pp))

    local okS, wss = step('GetWorldStateSystem', function() return Game.GetWorldStateSystem() end)
    if not okS then logClose(); return end

    local nodeRef = Game.CreateEntityReference(refStr, {}).reference
    local okC, community = step('GetCommunity', function() return wss:GetCommunity(nodeRef) end)
    if not okC then logClose(); return end

    local tmpl = nil
    pcall(function() tmpl = community:GetTemplateData() end)
    local entries = nil
    if tmpl then pcall(function() entries = tmpl.entries end) end
    if not entries then
        log('no template entries -- her community is not streamed enough to read its config.')
        logClose(); return
    end

    local entry = nil
    for _, e in pairs(entries) do
        local nm = nil
        pcall(function() local n = e.entryName; nm = tostring((n and n.value) or n) end)
        if nm == entryName then entry = e end
    end
    if not entry then log('entry %q not in template', entryName); logClose(); return end

    local phases = nil
    pcall(function() phases = entry.phases end)
    if not phases then log('entry.phases unreadable'); logClose(); return end

    -- Collect every spot, DEDUPED by hash: the same spot appears across many phases, and we want the
    -- count of distinct PLACES, not of references.
    local uniq = {}          -- [hash] = { ref = NodeRef, phases = {name...} }
    local order = {}
    local phaseCount, refCount = 0, 0
    for _, ph in pairs(phases) do
        phaseCount = phaseCount + 1
        local pnm = '?'
        pcall(function() local n = ph.phaseName; pnm = tostring((n and n.value) or n) end)
        local tps = nil
        pcall(function() tps = ph.timePeriods end)
        for _, tp in pairs(tps or {}) do
            local spots = nil
            pcall(function() spots = tp.spotNodeRefs end)
            for _, s in pairs(spots or {}) do
                refCount = refCount + 1
                local h = tostring((s and s.hash) or s)
                if not uniq[h] then
                    uniq[h] = { ref = s, phases = {} }
                    order[#order + 1] = h
                end
                uniq[h].phases[#uniq[h].phases + 1] = pnm
            end
        end
    end

    log('phases=%d   spot refs=%d   DISTINCT spots=%d', phaseCount, refCount, #order)
    log('')

    -- Resolve each distinct spot. A position back = its sector is streamed; nil = off-map/unstreamed.
    local resolved, nearest, nearestD = 0, nil, math.huge
    local nearestPhase = nil   -- phase of the nearest resolvable spot -> "Summon at nearest spot"
    local found = {}   -- resolved this run: { {x,y,z,name,district,phases} } -> merged into the file
    local pid = nil
    pcall(function() pid = Game.GetPlayer():GetEntityID() end)

    for _, h in ipairs(order) do
        local e = uniq[h]
        local sp = nil
        pcall(function()
            local sg   = Game.ResolveNodeRefWithEntityID(e.ref, pid)
            local rets = { Game.GetNodeTransform(sg) }
            for _, v in ipairs(rets) do
                if type(v) ~= 'boolean' then
                    local p2 = v and v.position
                    -- REJECT (0,0,0). An unstreamed node does NOT return nil -- GetNodeTransform
                    -- hands back a ZERO/identity transform, and in Lua 0.0 is truthy, so `p2.x`
                    -- passed and 167 off-map spots were counted as "visible at the world origin".
                    -- A real spot is never exactly at (0,0,0).
                    if p2 and (math.abs(p2.x) > 0.01 or math.abs(p2.y) > 0.01 or math.abs(p2.z) > 0.01) then
                        sp = p2
                    end
                end
            end
        end)

        local nph = #e.phases
        if sp then
            resolved = resolved + 1
            local d = nil
            if pp then
                local dx, dy, dz = sp.x - pp.x, sp.y - pp.y, (sp.z or 0) - (pp.z or 0)
                d = math.sqrt(dx * dx + dy * dy + dz * dz)
                if d < nearestD then nearestD, nearest, nearestPhase = d, sp, e.phases[1] end
            end
            -- NAME the spot by its nearest fast-travel marker -- "Nomad Camp", "Rocky Ridge" -- so a
            -- coordinate reads as a place. Same call that names V's own location.
            local place, whyPin = NCN.ReadNamedPinAt(sp.x, sp.y, sp.z)
            local where
            if place == nil then where = '(map pins not walked: ' .. tostring(whyPin) .. ')'
            elseif type(place.name) ~= 'string' then where = '(no marker near it)'
            else
                local district = type(place.district) == 'string' and place.district or ''
                where = place.name .. (district ~= '' and (' / ' .. district) or '')
                        .. string.format(' [%dm]', tonumber(place.distanceM) or 0)
            end
            -- Which PHASE puts her here -- that is what "Summon at nearest spot" needs.
            local phaseName = e.phases[1] or '?'
            log('  [visible] %s  %s   phase=%-22s %s   (%d phase%s)', vecStr(sp),
                d and string.format('%5.0f m from V', d) or '', tostring(phaseName), where,
                nph, nph == 1 and '' or 's')
            found[#found + 1] = {
                x = sp.x, y = sp.y, z = sp.z,
                name = place and place.name or nil,
                district = place and place.district or nil,
                markerM = place and place.distanceM or nil,
                phases = e.phases,
            }
        else
            log('  [off-map] %s  (%d phase%s)  -- sector not streamed, no position', h, nph,
                nph == 1 and '' or 's')
        end
    end

    log('')
    log('SEEN %d of %d distinct spots (the rest are in unstreamed sectors).', resolved, #order)
    if nearest then
        log('NEAREST visible spot: %.0f m from V, phase=%s, at %s',
            nearestD, tostring(nearestPhase), vecStr(nearest))
        -- REMEMBER it for the "Summon at nearest spot" button -- the spawn-distance test.
        LocationProbe._nearestSpot = { phase = nearestPhase, dist = nearestD,
                                       pos = { x = nearest.x, y = nearest.y, z = nearest.z } }
        log('  -> "Summon at nearest spot" will SetCommunityPhase(%s). If a body appears, the spawn',
            tostring(nearestPhase))
        log('     gate reaches %.0f m; then WhereIs to confirm, and we push farther.', nearestD)
    else
        log('No spot resolved to a position -- none of her spawn points are streamed where V stands.')
        LocationProbe._nearestSpot = nil
    end

    -- ACCUMULATE across runs. Merge what we resolved THIS run into data/spawn_spots.json, deduped by
    -- rounded position, so pressing the button in a few different places fills in the whole map from
    -- the game's OWN resolver -- exactly the "pre-fill this data" the offline hash route could not do
    -- without extracting thousands of sectors.
    local db = { total = #order, spots = {} }
    pcall(function()
        local fh = io.open(SPOTS_PATH, 'r')
        if fh then
            local raw = fh:read('*a'); fh:close()
            local ok, prev = pcall(json.decode, raw)
            if ok and type(prev) == 'table' and type(prev.spots) == 'table' then db = prev end
        end
    end)
    db.total = #order

    local byKey = {}
    for _, s in ipairs(db.spots) do
        byKey[string.format('%.0f_%.0f_%.0f', s.x or 0, s.y or 0, s.z or 0)] = s
    end
    local added = 0
    for _, s in ipairs(found) do
        local k = string.format('%.0f_%.0f_%.0f', s.x, s.y, s.z)
        if not byKey[k] then
            byKey[k] = s
            db.spots[#db.spots + 1] = s
            added = added + 1
        end
    end

    pcall(function()
        local fh = io.open(SPOTS_PATH, 'w')
        if fh then fh:write(json.encode(db)); fh:close() end
    end)

    log('')
    log('ACCUMULATED: %d new this run -> %d of %d distinct spots collected across all runs.',
        added, #db.spots, #order)
    log('  Saved to %s. Press this in a few different places (and after fast travels) to fill it in.',
        SPOTS_PATH)
    logClose()
end

-- THE SPAWN-DISTANCE TEST. SetCommunityPhase to the nearest RESOLVABLE spot (from the last SpotDump)
-- and see whether a body actually appears. "Resolves to a position" and "spawns a body" are two
-- different gates: node transforms resolve over a wide range (we saw spots at ~3900m resolve), but
-- the community only spawns a body within a tighter presence gate. This finds that gate empirically:
-- run SpotDump, press this, then WhereIs -- if she is there, the spawn gate reached this distance.
function LocationProbe.SummonNearest(refStr, entryName)
    local s = LocationProbe._nearestSpot
    if not s or not s.phase then
        print('[NCN][loc] no nearest spot -- press "List spawn spots" first (it finds the nearest '
              .. 'resolvable one).')
        return
    end
    print(string.format('[NCN][loc] summoning at nearest spot: phase=%s, %.0f m away. '
                        .. 'Then press WhereIs -- did a body appear?', tostring(s.phase), s.dist or -1))
    LocationProbe.Summon(refStr or '#panam', entryName or 'panam', s.phase)
end

-- THE TEST IS CHOSEN SO A PASS IS UNAMBIGUOUS: add a phase called "ncn_test" whose spot is COPIED
-- from default_newcamp. Then SetCommunityPhase(ncn_test) + Activate. If she appears at the camp via
-- OUR phase name, adding phases works -- and we proved it WITHOUT needing a new node first, which
-- keeps the two unknowns (can we add a phase / can we add a spot node) separate.
--
-- READ-ONLY until the last step, which is behind its own flag.
function LocationProbe.PhaseProbe(refStr, entryName, doWrite)
    refStr    = refStr or '#panam'
    entryName = entryName or 'panam'
    logOpen('PHASE PROBE ' .. tostring(refStr) .. ' / ' .. tostring(entryName) ..
            (doWrite and '   (WILL WRITE)' or '   (read-only)'))

    local okS, wss = step('GetWorldStateSystem', function() return Game.GetWorldStateSystem() end)
    if not okS then return end

    local okR, nodeRef = step('nodeRef', function()
        return Game.CreateEntityReference(refStr, {}).reference
    end)
    if not okR then return end

    local okC, community = step('GetCommunity', function() return wss:GetCommunity(nodeRef) end)
    if not okC then return end

    -- 1. THE TEMPLATE. This is the door to the phase list.
    local okT, tmpl = step('GetTemplateData()', function() return community:GetTemplateData() end)
    if not okT then
        log('  ^ no template -> the phase list is unreachable, and adding a phase is dead.')
        logClose(); return
    end

    local entries = nil
    if not pcall(function() entries = tmpl.entries end) or not entries then
        log('templateData.entries UNREADABLE -- CET cannot see the array field.')
        logClose(); return
    end
    log('templateData.entries              ok (%d)', #entries)

    -- 2. FIND PANAM'S ENTRY.
    local entry = nil
    for _, e in pairs(entries) do
        local nm = nil
        pcall(function() local n = e.entryName; nm = tostring((n and n.value) or n) end)
        log('  entry %q', tostring(nm))
        if nm == entryName then entry = e end
    end
    if not entry then
        log('entry %q not found in the template', entryName)
        logClose(); return
    end

    -- 3. READ THE PHASES + THEIR TIME PERIODS. This is where the engine's own schedule lives.
    local phases = nil
    if not pcall(function() phases = entry.phases end) or not phases then
        log('entry.phases UNREADABLE')
        logClose(); return
    end
    log('entry.phases                     ok (%d)', #phases)

    local sourceSpots = nil          -- we will COPY these, so the new phase needs no new node
    local shown = 0
    for _, ph in pairs(phases) do
        local nm = nil
        pcall(function() local n = ph.phaseName; nm = tostring((n and n.value) or n) end)

        local tps = nil
        pcall(function() tps = ph.timePeriods end)
        local nTp = tps and #tps or 0

        if nm == 'default_newcamp' or (shown < 3) then
            log('  phase %-24s timePeriods=%d', tostring(nm), nTp)
            for _, tp in pairs(tps or {}) do
                local hour, qty, spots = nil, nil, nil
                pcall(function() hour = tp.hour end)
                pcall(function() qty = tp.quantity end)
                pcall(function() spots = tp.spotNodeRefs end)
                local names = {}
                for _, s in pairs(spots or {}) do names[#names + 1] = tostring((s and s.hash) or s) end
                log('    hour=%s qty=%s spots=%d %s', tostring(hour), tostring(qty),
                    #names, table.concat(names, ','))
                if nm == 'default_newcamp' and spots and #spots > 0 and not sourceSpots then
                    sourceSpots = spots     -- the spot we will reuse
                end
            end
            shown = shown + 1
        end
    end

    if not sourceSpots then
        log('could not read default_newcamp spotNodeRefs -- nothing to copy, stopping.')
        logClose(); return
    end
    log('got default_newcamp spots to copy (%d)', #sourceSpots)

    if not doWrite then
        log('READ-ONLY. Everything above was reachable. Press "PhaseAdd" to try the WRITE.')
        logClose(); return
    end

    -- 4. THE WRITE. Construct a phase and push it in.
    local okW, err = pcall(function()
        local tp = communityPhaseTimePeriod.new()
        -- DO NOT set tp.hour. Assigning communityECommunitySpawnTime HARD-CRASHES the game -- psiberx
        -- confirmed the bare snippet `newTimePeriod.hour = communityECommunitySpawnTime.Day` crashes
        -- (Codeware Discord, 2024-08-26). We activate explicitly, so the hour is irrelevant anyway.
        tp.quantity     = 1
        tp.spotNodeRefs = sourceSpots                            -- COPIED. No new node needed.
        tp.isSequence   = false

        local ph = communitySpawnPhase.new()
        ph.phaseName   = CName.new('ncn_test')
        ph.appearances = { CName.new('default') }
        ph.timePeriods = { tp }

        -- Read-modify-write the array. THIS is unknown #2: does CET marshal a modified array of
        -- handles back into a native field?
        local list = entry.phases
        list[#list + 1] = ph
        entry.phases = list
    end)
    if not okW then
        log('WRITE FAILED: %s', tostring(err))
        log('  ^ so a phase cannot be constructed/pushed from Lua. The route is ArchiveXL, not runtime.')
        logClose(); return
    end

    -- 5. DID IT STICK? Re-read. If the count did not grow, CET accepted the assignment and threw it
    --    away -- which is the WORST outcome, because it looks like success.
    local after = nil
    pcall(function() after = entry.phases end)
    local n = after and #after or 0
    log('phases after write: %d (was %d)', n, #phases)
    if n <= #phases then
        log('  ^ THE WRITE DID NOT STICK. CET accepted it and dropped it. Route is ArchiveXL.')
        logClose(); return
    end

    log('>>> PHASE ADDED. Now: SetCommunityPhase(%q) + Activate, and see if she spawns at the camp.', 'ncn_test')
    step('SetCommunityPhase(ncn_test)', function()
        wss:SetCommunityPhase(nodeRef, CName.new(entryName), CName.new('ncn_test'))
        return true
    end)
    step('ActivateCommunity', function()
        wss:ActivateCommunity(nodeRef, CName.new(entryName))
        return true
    end)
    log('If Panam appears at the new camp, RUNTIME PHASE ADDITION WORKS and the schedule is open.')
    logClose()
end

--- Read the save-persisted stub for an EntityID and print its position.
-- Proven by RunOnNpc: entityLocalPosition is WORLD space, exact.
function LocationProbe.ReadStub(eid)
    local okP, ps = step('    stub PS', function()
        local compName = gameEntityStubComponentPS.GetPSComponentName()
        local psid     = Game.CreatePersistentID(eid, compName)
        return Game.GetPersistencySystem():GetConstAccessToPSObject(psid, CName.new('gameEntityStubComponentPS'))
    end)
    if not okP then return end
    local _, entry = step('    stub entryName', function() return ps:GetOwnerCommunityEntryName() end)
    if entry then log('      entryName = %s', tostring((entry and entry.value) or entry)) end
    local okPos, pos = step('    entityLocalPosition', function() return ps.entityLocalPosition end)
    if okPos then log('      position (WORLD) = %s', vecStr(pos)) end
end

return LocationProbe
