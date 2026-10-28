--- debug/TargetingProbes.lua — the five console probes that used to live in npc/TargetingHelper (deleted).
---
--- Extracted 2026-08-03 (docs/design/lua-refactor-plan.md, L3). Called from NOWHERE but cet/debug/:
--- ProbeLookAt from panels/NpcControl, the other four from panels/Probes.
---
--- That is the whole risk argument: a bug in here breaks a debug button and nothing else. The
--- opposite of L8, where the moved loop drove every face in the game.
---
--- SITS BESIDE debug/Probe.lua, which is the probe RUNNER (panels queue a probe through Bridge, it
--- executes on the game thread and tees to a file). This is the probes themselves.
---
--- The panels require this directly; it reads through NCNNatives and identity/Bodies, looked up when a
--- probe runs.
local TargetingProbes = {}

local function NCN() return require('NCNNatives') end
local function Bodies() return require('identity/Bodies') end

function TargetingProbes.Init() end   -- nothing injected any more

-- GetWorkspotInstance is safe only with Codeware >= 1.20.3: the vanilla RTTI entry has a NULL handler
-- and calling it is an uncatchable CTD (minidump 2026-06-10). That Codeware adds `animName`, so the dump proves it.
local _wsInstanceSafe = nil   -- nil = not yet known
local function _workspotInstanceSafe()
    if _wsInstanceSafe ~= nil then return _wsInstanceSafe end
    local s = require('NCNNatives').DumpType('workWorkspotInstance')   -- '' = DLL not up: ask again later
    if s ~= '' then _wsInstanceSafe = s:find('animName', 1, true) ~= nil end
    return _wsInstanceSafe == true
end

-- ProbeLookAt: prints the gate that killed each NPC in range. One click, one fact.
---@return table lines
function TargetingProbes.ProbeLookAt()
	local lines = {}
	local function L(fmt, ...) lines[#lines + 1] = string.format(fmt, ...) end

	-- THE NATIVE'S OWN ROWS (aim-native.md): the probe prints the rule the picker applied, never a
	-- second copy of it. 25 m, wider than the cone, so the range gate's rejects are visible too.
	local r, why = require('NCNNatives').ReadLookAt(true)
	if type(r) ~= 'table' or not r.known then
		L('*** the look-at could not be asked: %s', tostring(r and r.why or why))
		return lines
	end
	local c = r.cone or {}
	L('cone: %.1f deg half-angle, min %.2fm lateral, max %.1fm along the ray; score = deg off + %.1f/m',
	  tonumber(c.deg) or -1, tonumber(c.minLateralM) or -1, tonumber(c.maxM) or -1, tonumber(c.degPerM) or -1)
	local e, d = r.eye or {}, r.dir or {}
	L('eye (camera) at (%.2f, %.2f, %.2f)  dir (%.3f, %.3f, %.3f)', tonumber(e[1]) or 0, tonumber(e[2]) or 0,
	  tonumber(e[3]) or 0, tonumber(d[1]) or 0, tonumber(d[2]) or 0, tonumber(d[3]) or 0)

	local rows = {}
	for _, row in ipairs(r.rows or {}) do
		local nm = tostring(row.eid)
		pcall(function()   -- a name for the line only; an unreadable one prints the eid
			local body = Game.FindEntityByID(require('identity/Eid').Raw(row.eid))
			if IsDefined(body) then nm = tostring(body:GetTweakDBFullDisplayName(true)) end
		end)
		local s = row.sight
		local verdict
		if row.gate ~= '' then
			verdict = (row.gate == 'outside the cone')
				and ('OUTSIDE THE CONE (%.2fm off, allowed %.2fm)'):format(row.offset, row.allowedM)
				or row.gate:upper()
		elseif type(s) == 'table' and s.ok and s.visible == false then
			verdict = 'NO LINE OF SIGHT'
		elseif type(s) == 'table' and (tonumber(s.rays) or 0) == 0 then
			verdict = ('CANDIDATE (%s -- no ray cast)'):format(tostring(s.via or s.why))
		else
			verdict = 'CANDIDATE'
		end
		if row.lying then verdict = verdict .. ' (lying)' end
		rows[#rows + 1] = { nm = nm, dist = row.dist, along = row.along, offset = row.offset,
		                    score = tonumber(row.score) or math.huge,
		                    rays = type(s) == 'table' and tonumber(s.rays) or 0, verdict = verdict }
	end
	table.sort(rows, function(a, b) return a.score < b.score end)   -- lowest score first: the picker's order

	L('%-26s %6s %7s %8s %6s %5s  %s', 'who', 'dist', 'along', 'offset', 'score', 'rays', 'verdict')
	for i, row in ipairs(rows) do
		if i > 12 then L('  ... and %d more', #rows - 12) break end
		L('%-26s %5.1fm %6.1fm %7.2fm %6.1f %5d  %s', row.nm, row.dist, row.along, row.offset, row.score, row.rays,
		  row.verdict)
	end
	if #rows == 0 then L('NOBODY in 25m at all. The scan itself returned no NPCs -- this is not the cone.') end

	local winner = Bodies().LookedAt()
	if IsDefined(winner) then
		local nm = '?'
		pcall(function() nm = tostring(winner:GetTweakDBFullDisplayName(true)) end)
		L('-> Bodies.LookedAt picked: %s', nm)
	else
		L('-> Bodies.LookedAt picked: NOBODY. The verdict column above says why.')
	end

	return lines
end

-- -------------------------------------------------------------------------
-- Workspot probe: empirically discover what the workspot API exposes for a
-- given NPC at runtime (the RED4ext.SDK headers are opaque stubs, so we can't
-- know from headers whether GetWorkspotInstance/.resource/.animName exist).
-- Returns a list of diagnostic strings; the debug menu prints them to console.
-- Run this while the NPC is doing something distinctive (e.g. dancing).
-- -------------------------------------------------------------------------
function TargetingProbes.ProbeWorkspot(npc)
    local out = {}
    local function line(s) out[#out + 1] = s end
    local function probe(label, fn)
        local ok, v = pcall(fn)
        if ok then line(label .. ' = ' .. tostring(v))
        else        line(label .. ' : ERROR ' .. tostring(v)) end
    end

    if not IsDefined(npc) then line('no NPC'); return out end

    local ws = Game.GetWorkspotSystem()
    probe('IsActorInWorkspot', function() return ws:IsActorInWorkspot(npc) end)

    -- GetExtendedInfo + candidate fields.
    probe('GetExtendedInfo', function() return ws:GetExtendedInfo(npc) end)
    local ext = select(2, pcall(function() return ws:GetExtendedInfo(npc) end))
    if ext ~= nil then
        for _, f in ipairs({ 'exiting', 'workspotHash', 'workspotId', 'activeWorkspotID',
                             'nodeRef', 'workspotNodeId', 'animName' }) do
            probe('  ext.' .. f, function() return ext[f] end)
        end
    end

    -- Route A (vanilla): workspot tags cached on the puppet itself
    -- (set by OnWorkspotStartedEvent; see docs/research/npc-animation-detection.md).
    probe('GetCurrentWorkspotTags', function() return npc:GetCurrentWorkspotTags() end)
    local tags = select(2, pcall(function() return npc:GetCurrentWorkspotTags() end))
    if tags ~= nil then
        local n = 0; pcall(function() n = #tags end)
        line('  tag count = ' .. tostring(n))
        for i = 1, math.min(n, 16) do
            probe('  tag[' .. i .. ']', function() return tags[i].value end)
        end
    end

    -- Route B: GetWorkspotInstance(entityID). NEVER call this on vanilla RTTI --
    -- the stub has a NULL native handler and invoking it is an instant CTD that
    -- pcall cannot catch (confirmed via minidump 2026-06-10). Only probe it when
    -- the Codeware (>=1.20.3) implementation is verified loaded.
    if not _workspotInstanceSafe() then
        line('GetWorkspotInstance: SKIPPED (vanilla stub = NULL handler = instant CTD).')
        line('  Install/update Codeware to >= 1.20.3 to enable the anim-clip read.')
    else
        probe('GetWorkspotInstance', function() return ws:GetWorkspotInstance(npc:GetEntityID()) end)
        local inst = select(2, pcall(function() return ws:GetWorkspotInstance(npc:GetEntityID()) end))
        if inst ~= nil then
            for _, f in ipairs({ 'resource', 'animName', 'idleAnim', 'tree', 'entryId', 'workspotResource' }) do
                probe('  inst.' .. f, function() return inst[f] end)
            end
            probe('  inst.resource.path', function() return inst.resource.path end)
            probe('  inst.tree.tags',     function() return inst.tree.tags end)
        end
    end

    -- What NCN.ActivityOf will actually use.
    probe('WorkspotDetail', function()
        local d = NCN().WorkspotDetail(npc)
        if d == nil then return nil end
        return ('label=%s anim=%s idle=%s tags=[%s]'):format(
            tostring(d.label), tostring(d.animName), tostring(d.idleAnim),
            table.concat(d.tags or {}, ','))
    end)

    -- AnimationControllerComponent — any readable current state?
    probe('GetAnimationControllerComponent', function() return npc:GetAnimationControllerComponent() end)

    return out
end

-- -------------------------------------------------------------------------
-- Anim probe: can we reach the NPC's AnimatedComponent and read animTags
-- (and do those tags reflect the CURRENT activity, e.g. a 'dance' tag)? The
-- SDK confirms entAnimatedComponent.animTags exists; the unknowns are (a) can
-- Lua get the component instance, (b) is animTags live state vs static graph tags.
-- Returns diagnostic lines; the debug menu prints them to console. Run on a
-- distinctively-animating NPC (dancing).
-- -------------------------------------------------------------------------
function TargetingProbes.ProbeAnim(npc)
    local out = {}
    local function line(s) out[#out + 1] = s end
    local function probe(label, fn)
        local ok, v = pcall(fn)
        if ok then line(label .. ' = ' .. tostring(v))
        else        line(label .. ' : ERROR ' .. tostring(v)) end
    end
    if not IsDefined(npc) then line('no NPC'); return out end

    probe('GetAnimationControllerComponent', function() return npc:GetAnimationControllerComponent() end)

    -- Try to reach the AnimatedComponent by a few likely names, then read animTags.
    local function dumpTags(comp, who)
        local ok, tl = pcall(function() return comp.animTags end)
        if not ok or tl == nil then line('  ' .. who .. '.animTags : nil/err'); return end
        line('  ' .. who .. '.animTags = ' .. tostring(tl))
        local okT, tags = pcall(function() return tl.tags end)
        if not okT or tags == nil then line('  ' .. who .. '.animTags.tags : nil/err'); return end
        local okC, cnt = pcall(function() return #tags end)
        if not okC then line('  animTags.tags: # not supported (userdata)'); return end
        line('  animTags.tags count = ' .. tostring(cnt))
        for i = 1, math.min(cnt, 24) do
            probe('    tag[' .. i .. ']', function() return tags[i] end)
        end
    end

    for _, name in ipairs({ 'AnimatedComponent', 'Animated', 'anim', 'AnimationController' }) do
        local ok, comp = pcall(function() return npc:FindComponentByName(CName.new(name)) end)
        if ok and IsDefined(comp) then
            line('FindComponentByName("' .. name .. '") -> ' .. tostring(comp))
            dumpTags(comp, name)
        end
    end

    return out
end

function TargetingProbes.ProbeNearbyWorkspots()
    local out = {}
    local function line(s) out[#out + 1] = s end
    local function probe(label, fn)
        local ok, v = pcall(fn)
        if ok then line(label .. ' = ' .. tostring(v))
        else        line(label .. ' : ERROR ' .. tostring(v)) end
    end

    local player = Game.GetPlayer()
    if not IsDefined(player) then line('no player'); return out end
    local ppos
    pcall(function() ppos = player:GetWorldPosition() end)
    if ppos then
        line(('V at (%.1f, %.1f, %.1f)'):format(ppos.x, ppos.y, ppos.z))
        line(('  offline node list: python tools/find_nodes.py --pos %d %d %d --radius 30')
            :format(ppos.x, ppos.y, ppos.z))
    end

    -- [0] Our own DLL's sector-hook spot index (WorldNodeIndex.cpp, RHT port): every
    -- worldAISpotNode in loaded sectors, radius query, no camera constraint, no captures
    -- needed. THE discovery primitive if active.
    line('')
    line('[0] DLL spot index:')
    probe('  status', function() return Game.NCN_WorldNodeStatus() end)
    if ppos then
        probe('  spots within 25m (max 12)', function()
            return Game.NCN_WorkspotSpotsNear(ppos.x, ppos.y, ppos.z, 25.0, 12)
        end)
    end

    -- [1] Captured workspot-entry events. GetNodeTransform wants a GlobalNodeRef;
    -- Cast(GlobalNodeID)->GlobalNodeRef exists natively, so try the call shapes
    -- CET might expose and log what sticks.
    line('')
    local nFree = 0
    local caps = NCN().WorkspotNodeCaptures()   -- read once: each read is a native call over the ring
    for _, r in ipairs(caps) do if r.free then nFree = nFree + 1 end end
    line(('[1] workspot node captures this session: %d (%d FREE, newest first)'):format(#caps, nFree))
    local shown = 0
    for i = #caps, 1, -1 do
        if shown >= 10 then line('  ... (older captures omitted)'); break end
        shown = shown + 1
        local r = caps[i]
        local d
        if ppos and r.x then
            d = math.sqrt((ppos.x - r.x)^2 + (ppos.y - r.y)^2 + (ppos.z - r.z)^2)
        end
        line(('  %s %s%s  hash=%s tags=[%s]'):format(
            r.free and 'FREE' or 'busy', tostring(r.npc or '?'),
            d and (('  %.0fm away'):format(d)) or '',
            tostring(r.hash), tostring(r.tags or '')))
        -- RedHotTools (if installed): GlobalNodeID -> authored ref path, node type, and
        -- the .workspot RESOURCE the spot hosts -- i.e. WHAT activity this node is for.
        local insp
        pcall(function() insp = Game.GetWorldInspector() end)
        if insp and r.hashRaw then
            probe('    RHT nodeRef', function() return insp:ResolveNodeRefFromNodeHash(r.hashRaw) end)
            probe('    RHT nodeType', function()
                local sd = insp:ResolveSectorDataFromNodeID(r.hashRaw)
                if sd == nil then return nil end
                local t = sd.nodeType
                return tostring(t and t.value or t)
            end)
            probe('    RHT workspotRes', function()
                local sn = insp:FindStreamedNode(r.hashRaw)
                local def = sn and sn.nodeDefinition
                if def and def.spot and def.spot.resource then
                    return RedHotTools.GetResourcePath(def.spot.resource.hash)
                end
                return nil
            end)
        end
        if r.hashRaw ~= nil then
            -- The ring keeps the node's hash, not its GlobalNodeID: this asks whether CET coerces a hash too
            -- (the struct form was PROVEN 2026-07-21).
            probe('    GetNodeTransform(hash)', function()
                local res = { Game.GetNodeTransform(r.hashRaw) }
                local t = res[2]
                if t == nil then return tostring(res[1]) .. ' | no transform returned' end
                local p
                pcall(function() p = t.position end)
                if p == nil then return tostring(res[1]) .. ' | transform=' .. tostring(t) end
                local s = ('%s | node at (%.1f, %.1f, %.1f)'):format(tostring(res[1]), p.x, p.y, p.z)
                if r.x then
                    s = s .. ((' -- %.1fm from the spot read off its body'):format(
                        math.sqrt((p.x - r.x)^2 + (p.y - r.y)^2 + (p.z - r.z)^2)))
                end
                return s
            end)
        end
    end
    if #caps == 0 then
        line('  (none yet -- stay near ambient NPCs, they mount workspots on their own; re-run later)')
    end

    -- [2] Entity sweep: is any workspot HOST visible as an entity at all, or are
    -- ambient hosts pure world nodes (invisible to entity queries)?
    line('')
    line('[2] entities within 25m (kind / class / name / dist):')
    local objs = Bodies().NearbyObjects(25.0, nil, 40)
    line(('  %d entities returned (cap 40)'):format(#objs))
    local ws = Game.GetWorkspotSystem()
    for _, o in ipairs(objs) do
        local cls = tostring(o.cls or '?')
        local extra = ''
        if o.kind == 'device' then
            pcall(function()
                local u = ws:GetDeviceUser(o.obj:GetEntityID())
                if IsDefined(u) then extra = extra .. '  workspotUser=' .. require('NCNNatives').BodyName(u) end
            end)
            for _, cn in ipairs({ 'workspot', 'workspot01', 'workspot_01', 'workspot1', 'deviceWorkspot' }) do
                local okC, comp = pcall(function() return o.obj:FindComponentByName(CName.new(cn)) end)
                if okC and IsDefined(comp) then extra = extra .. '  comp:' .. cn; break end
            end
        end
        line(('  %-8s %-34s %-24s %5.1fm%s'):format(o.kind, cls, tostring(o.name), o.distanceM, extra))
    end

    -- [3] Nearby NPCs currently in workspots (the read side, for cross-reference:
    -- these NPCs' nodes are exactly what [1] would have captured had we seen them enter).
    line('')
    line('[3] nearby NPCs in workspots:')
    local npcs = Bodies().NearbyObjects(25.0, 'npc', 20)
    local inWs = 0
    for _, o in ipairs(npcs) do
        local isIn = false
        pcall(function() isIn = ws:IsActorInWorkspot(o.obj) end)
        if isIn then
            inWs = inWs + 1
            local dtl = NCN().WorkspotDetail(o.obj)
            line(('  %-24s %5.1fm  label=%s anim=%s tags=[%s]'):format(
                tostring(o.name), o.distanceM,
                tostring(dtl and dtl.label), tostring(dtl and dtl.animName),
                dtl and table.concat(dtl.tags or {}, ',') or ''))
        end
    end
    line(('  %d/%d nearby NPCs are in a workspot'):format(inWs, #npcs))

    return out
end

-- -------------------------------------------------------------------------
-- Voice-identity probe: find a runtime key that matches our offline VO character
-- keys (the voiceovermap filename prefix, e.g. "panam"). Best candidate is the
-- NPC's voiceTag from its TweakDB character record. Tries several reads and reports
-- what works, so we can confirm e.g. Panam -> "panam". Debug only.
-- -------------------------------------------------------------------------
function TargetingProbes.ProbeVoice(npc)
    local out = {}
    local function line(s) out[#out + 1] = s end
    local function probe(label, fn)
        local ok, v = pcall(fn)
        if ok then line(label .. ' = ' .. tostring(v))
        else        line(label .. ' : ERR ' .. tostring(v)) end
    end
    if not IsDefined(npc) then line('no NPC'); return out end

    -- probe('displayName', function() return tostring(npc:GetTweakDBFullDisplayName(true)) end)
    --- npc should have full name 
    probe('fullDisplayName', function() return tostring(npc:GetTweakDBFullDisplayName(true)) end)
    probe('displayName    ', function() return tostring(npc:GetTweakDBDisplayName(true)) end)
    probe('isCivilian     ', function() return tostring(npc:IsCharacterCivilian()) end)

    -- character record: the one read (NCN.RecordOf) -- name, hash, and the id for the flats below
    local rec = require('NCNNatives').RecordOf(npc)
    local rid = rec and rec.id or nil
    if rec then
        probe('recordID', function() return rec.name ~= '' and rec.name or ('(unnamed) hash=' .. rec.hash) end)
    end

    -- voiceTag, tried a few ways (TweakDB flat on the record + the appearance/audio).
    if rid then
        probe('voiceTag (flat rid.voiceTag)', function()
            return tostring(TweakDB:GetFlat(TweakDBID.new(rid, '.voiceTag')))
        end)
        probe('voiceTag (.value)', function()
            local v = TweakDB:GetFlat(TweakDBID.new(rid, '.voiceTag'))
            return tostring(v.value)
        end)
    end

    -- appearanceName has proven to carry the character key as a prefix,
    -- e.g. "panam__mq055__apartment_01" -> "panam" (== our offline VO key).
    local appName
    local okA, a = pcall(function() return tostring(npc:GetCurrentAppearanceName().value) end)
    if okA then
        appName = a
        line('appearanceName = ' .. tostring(a))
        local key = tostring(a):match('^([%w]+)__') or tostring(a):match('^([%w]+)_')
        line('  => derived voiceKey = ' .. tostring(key))
    end

    return out
end

return TargetingProbes
