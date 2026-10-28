--[[
npc/CombatReadiness.lua -- CAN THIS PERSON FIGHT, and if not, which half is missing?

THE QUESTION THIS ANSWERS. Panam fights; a promoted crowd civilian stands there. Both are
DynamicEntitySystem copies, both get the same AIFollowerRole, both are commanded identically -- so
"we made them a follower" tells you nothing about whether they will ever pull a trigger.

TWO INDEPENDENT HALVES, and they fail for different reasons:

  ARMED   -- the weapon comes from the CHARACTER RECORD, not the appearance. Character_Record
             .PrimaryEquipment() -> NPCEquipmentGroup_Record -> items materialised into a real
             inventory and put in AttachmentSlots.WeaponRight. A civilian record's PrimaryEquipment
             is EMPTY, so a promoted crowd body is unarmed and NO amount of AI wiring changes that.
             The fix is TransactionSystem GiveItem + AddItemToSlot, or a cloned record.

  WILLING -- attitude has to be able to reach Hostile toward somebody. AIActionHelper
             .TryChangingAttitudeToHostile (aiActionHelper.swift:190-216) refuses to escalate
             Neutral -> Hostile unless ScriptedPuppet.IsAggressive() -- which is true only for a
             FistFight status effect, an aggressive ReactionPreset on the record, registration in
             the ReactionSystem, or already being hostile to V. A civilian record is none of those.

Both can be false at once and they look identical from outside: an NPC standing still in a
firefight. This says which.

EVERY FIELD IS (value, known). "Could not ask" is not "no" -- a body mid-stream answers nothing, and
reporting that as "cannot fight" would send you looking for a record problem that is not there.
Fields are nil when unreadable and the report says `?`.

Read-only: every call here is a getter. Nothing is set, nothing is commanded.
]]

local CombatReadiness = {}

local function try(fn)
	local ok, v = pcall(fn)
	if ok then return v end
	return nil
end

-- EquipmentPriority (orphans.swift:11025). A local table, not the game global: this module is
-- required by the debug panel and must not depend on an enum binding to load.
local PRIORITY_PRIMARY = 0

--- Everything we can learn about whether `npc` is able to fight.
---@param npc ScriptedPuppet
---@return table|nil  nil only when there is no puppet to ask at all
function CombatReadiness.Of(npc)
	if not IsDefined(npc) then return nil end

	local r = {}

	r.name = try(function() return require('NCNNatives').BodyName(npc) end)

	-- The one body-to-record read (NCN.RecordOf): nil when no stringifier names it, never the
	-- raw struct dump a tostring() would give.
	local rec = require('NCNNatives').RecordOf(npc)
	r.recordId = (rec and rec.name ~= '') and rec.name or nil

	-- WHAT KIND OF BODY. `IsCrowd` is a property of the RECORD, not of who spawned it -- our own
	-- DES copy of a crowd character is still crowd, which is the whole reason this file exists.
	r.isCrowd    = try(function() return npc:IsCrowd() end)
	r.isCivilian = try(function() return npc:IsCharacterCivilian() end)

	-- WILLING. The gate on Neutral -> Hostile.
	r.aggressive = try(function() return npc:IsAggressive() end)

	-- ARMED, asked three ways because they fail separately.
	--   hasPrimaryEquipment -- the RECORD grants a primary loadout at all
	--   weaponInHand        -- something is actually in the right hand right now
	local record = try(function() return npc:GetRecord() end)
	if record then
		r.hasPrimaryEquipment = try(function() return record:PrimaryEquipment() ~= nil end)
		-- `ArchetypeName()` IS THE BODY CLASS, whatever it is called. CDPR's own field holds
		-- `humanoid` / `drone` on Panam's record, while HOW SHE FIGHTS (`SniperT2`) hangs off
		-- `archetypeData.type`, two TweakDB hops away and reachable only natively. This read used to
		-- take the field with the right name and the wrong contents, so the gear screen said
		-- `archetype: humanoid` while the cold probe said `SniperT2` -- two reads of one character
		-- disagreeing. Natives_Record.cpp:806 already files the same flat as `bodyClass`.
		r.bodyClass           = try(function() return NameToString(record:ArchetypeName()) end)
		-- NameToString: EnumName() returns a CName, and tostring() on one gives the ToCName{...} dump.
		r.rarity              = try(function() return NameToString(record:Rarity():EnumName()) end)
	end

	-- HOW THEY FIGHT, off the record the native resolved. Nil when it could not be asked -- never the
	-- body class standing in for it, which is the bug above.
	r.archetype = nil
	if type(r.recordId) == 'string' and r.recordId ~= '' then
		local lo = try(function() return require('NCNNatives').ReadRecordLoadout(r.recordId) end)
		if type(lo) == 'table' and type(lo.archetype) == 'string' and lo.archetype ~= '' then
			r.archetype = lo.archetype
		end
	end
	r.hasEquipmentCalculated = try(function() return npc:HasEquipment(PRIORITY_PRIMARY) end)

	-- WHY ONE COMPANION FIGHTS AND ANOTHER DOES NOT. Measured 2026-08-03: Panam entered combat on her
	-- own in the same firefight where an armed, aggressive, promoted crowd body never did -- same
	-- role, same commands, same spawn path. So the difference is the RECORD, and these are the three
	-- fields that could carry it.
	--
	--   reactionPreset  decides whether a hostile STIMULUS (a gunshot) becomes a threat at all.
	--                   FistFight makes IsAggressive() true; it does NOT give them this.
	--   threatPreset    what their target tracker does with a threat once it has one.
	--   archetype stats melee vs ranged vs netrunner is a STAT, not a setting (npcStateComponent.swift
	--                   :488 reads it exactly this way). A record with none of them has no combat
	--                   behaviour to run, which no attitude or weapon can supply.
	-- TWO FIELDS, NOT ONE, and reading only the first is why a live preset change looked like no
	-- change at all. GetReactionPresetID reads the puppet's PERSISTENT STATE (scriptedPuppet.swift
	-- :1566 -> scriptedPuppetPS.swift:1164), and MapReactionPreset -- the function that applies
	-- ReactionPresets.Follower -- never writes it back (reactionComponent.swift:4541-4570; only
	-- SetReactionPreset at :4528 does). So the record's preset is all that field can ever say.
	r.reactionPresetRecord = try(function() return TDBID.ToStringDEBUG(npc:GetReactionPresetID()) end)

	-- What the ReactionComponent is ACTUALLY running right now. GetReactionPreset is public const
	-- (reactionComponent.swift:4038) and is what AIActionHelper.GetReactionPresetGroup reads.
	r.reactionPreset = try(function()
		return NameToString(npc:GetStimReactionComponent():GetReactionPreset():EnumName())
	end)
	if record then
		r.threatPreset = try(function()
			return TDBID.ToStringDEBUG(record:ThreatTrackingPreset():GetID())
		end)
	end

	-- NIL WHEN UNREADABLE, never an empty list: "no archetype stat is on" and "the stats could not
	-- be read" want opposite answers (the inventory screen says "not capable of combat" for the
	-- first and "unreadable" for the second), and both used to come back as {}. Read natively with
	-- the slots, in one crossing (NCN_ReadLiveLoadout).
	local carried, cwhy = require('NCNNatives').ReadLiveLoadout(npc)
	r.archetypeStats = type(carried) == 'table' and type(carried.archetypeStats) == 'table' and carried.archetypeStats or nil
	r.archetypeWhy   = type(carried) == 'table' and carried.archetypeWhy or tostring(cwhy)

	-- The right hand, off the same read (the record's declared slots). Nil when it could not ask.
	r.weaponInHand = nil
	if type(carried) == 'table' and carried.read == true then
		r.weaponInHand = false
		for _, e in ipairs(carried.items) do
			if e.slot == 'AttachmentSlots.WeaponRight' then r.weaponInHand = true end
		end
	end

	-- HOW WE HAVE WIRED THEM. Not a capability, but it is the half we control, and a mismatch here
	-- is our bug rather than the record's limitation.
	r.isFollower = try(function()
		local role = npc:GetAIControllerComponent():GetAIRole()
		return role ~= nil and role:IsA('AIFollowerRole')
	end)
	-- NO senseObjectType HERE. ScriptedPuppet has SetSenseObjectType (scriptedPuppet.swift:4398) and
	-- no getter, so it cannot be read back -- reporting it would be a permanent `?` pretending to be
	-- a measurement. What we SET is in MakeFollower; what the engine currently holds is unaskable.
	r.inCombat = try(function() return npc:IsInCombat() end)

	-- THE ENTITY TEMPLATE, and the COMPONENTS it actually built.
	--
	-- `0x164` is a null-pointer FIELD READ, i.e. the engine asking a puppet for something that is not
	-- there. Panam took the identical follow command mid-combat and lived; a promoted crowd body dies
	-- on it. So the difference is what the two puppets are BUILT from -- and the component list is
	-- that difference, readable directly rather than inferred.
	--
	-- The .ent path is here so the same pair can be extracted and diffed with WolvenKit if the live
	-- list is not enough.
	r.entTemplate = try(function()
		local rec = npc:GetRecord()
		return tostring(rec:EntityTemplatePath())
	end)

	r.components = {}
	local comps = try(function() return npc:GetComponents() end)
	for _, c in ipairs(comps or {}) do
		local cls = try(function() return NameToString(c:GetClassName()) end)
		if cls then r.components[#r.components + 1] = cls end
	end
	-- Classes, deduped with a count -- a puppet has dozens of mesh components and one of everything
	-- that matters, so the interesting line is which CLASSES exist, not sixty component names.
	local seen, order = {}, {}
	for _, cls in ipairs(r.components) do
		if not seen[cls] then seen[cls] = 0; order[#order + 1] = cls end
		seen[cls] = seen[cls] + 1
	end
	r.componentClasses = {}
	table.sort(order)
	for _, cls in ipairs(order) do
		r.componentClasses[#r.componentClasses + 1] = ('%s x%d'):format(cls, seen[cls])
	end

	return r
end

--- The verdict, as a sentence. Deliberately refuses to guess: an unreadable field yields "cannot
--- tell", never a confident no.
---@param r table  from CombatReadiness.Of
---@return string
function CombatReadiness.Verdict(r)
	if type(r) ~= 'table' then return 'no body to ask' end

	-- THESE THREE ARE A CHAIN, NOT ALTERNATIVES, and ORing them was wrong: a crowd civilian measured
	-- `record grants=yes  calculated=no  in hand=no` and this reported "armed, but...". A non-nil
	-- PrimaryEquipment() only means the FIELD is set -- it can point at a group that resolves to no
	-- items at this power level, which is exactly what a Trash-rarity humanoid does. Only the last
	-- two are evidence of an actual weapon.
	local armed   = r.weaponInHand == true or r.hasEquipmentCalculated == true
	local willing = r.aggressive == true

	-- Anything unreadable on the deciding side means we do not know, and say so.
	if r.weaponInHand == nil and r.hasEquipmentCalculated == nil then
		return 'cannot tell -- nothing about their loadout could be read'
	end
	if r.aggressive == nil then
		return 'cannot tell -- IsAggressive could not be read'
	end

	if armed and willing then return 'CAN FIGHT' end
	if not armed and not willing then
		return 'CANNOT FIGHT -- unarmed AND cannot be provoked (a civilian record)'
	end
	if not armed then
		local why = (r.hasPrimaryEquipment == true)
			and 'the record names an equipment group but it resolves to no items at this power level'
			or  'the record grants no weapon'
		return 'CANNOT FIGHT -- willing, but ' .. why
	end
	return 'CANNOT FIGHT -- armed, but will not escalate to hostile (not aggressive)'
end

--- One line per fact, for the log and the debug panel.
---@param r table
---@return string[]
function CombatReadiness.Lines(r)
	if type(r) ~= 'table' then return { 'no body to ask' } end
	local function yn(v)
		if v == true then return 'yes' end
		if v == false then return 'no' end
		return '?'          -- could not ask; NOT "no"
	end
	return {
		('record    %s  %s'):format(tostring(r.recordId or '?'), tostring(r.name or '')),
		-- BOTH, because the record's `archetypeName` field holds the BODY CLASS and reading it as the
		-- archetype is what made the gear screen say `humanoid` where the cold probe said `SniperT2`.
		('crowd=%s  civilian=%s  archetype=%s  body=%s  rarity=%s'):format(
			yn(r.isCrowd), yn(r.isCivilian), tostring(r.archetype or '?'),
			tostring(r.bodyClass or '?'), tostring(r.rarity or '?')),
		('ARMED     record grants=%s  calculated=%s  in hand=%s'):format(
			yn(r.hasPrimaryEquipment), yn(r.hasEquipmentCalculated), yn(r.weaponInHand)),
		-- live= what the component runs, record= what the PS holds. They differ whenever a mapped
		-- preset (Follower, Vehicle, Sleep) is in force, and only the first one answers "will they fight".
		('WILLING   aggressive=%s  reactionPreset live=%s  record=%s'):format(
			yn(r.aggressive), tostring(r.reactionPreset or '?'),
			tostring(r.reactionPresetRecord or '?')),
		('COMBAT AI threatPreset=%s  archetypeStats=%s'):format(
			tostring(r.threatPreset or '?'),
			-- Unread is '?', never NONE: NONE is the finding "nothing to run".
			(r.archetypeStats == nil and ('? (' .. tostring(r.archetypeWhy) .. ')'))
				or (#r.archetypeStats > 0 and table.concat(r.archetypeStats, ',') or 'NONE')),
		('ours      follower=%s  inCombat=%s'):format(yn(r.isFollower), yn(r.inCombat)),
		('ENTITY    %s'):format(tostring(r.entTemplate or '?')),
		('COMPONENTS(%d) %s'):format(#(r.components or {}),
			(r.componentClasses and #r.componentClasses > 0)
				and table.concat(r.componentClasses, '  ') or '?'),
		CombatReadiness.Verdict(r),
	}
end

-- =================================================================================================
-- MAKING SOMEBODY READY -- runtime only, and NOTHING here survives a save.
--
-- Deliberately not part of promotion. Promotion decides WHO somebody is; being armed is a thing that
-- happens to them later, and folding it in would arm every promoted NPC forever whether or not the
-- story ever called for it.
--
-- ⚠ NOT PERSISTED, and that is a known hole rather than an oversight. PersistNpcAt writes position,
-- rotation, the follow flag and a vehicle seat -- nothing else -- and Rebuild.Respawn rebuilds the
-- body from record + appearance. A weapon put in a hand here is in NEITHER, so it is gone after the
-- next save/load with no message. Persisting it needs an `equipment` column and a re-apply beside
-- the appearance re-apply in Respawn; that work is deliberately deferred until we know the AI
-- actually USES a hand-given weapon, which is the open question this exists to answer.
-- =================================================================================================

-- A verified-real record: it appears as a string literal in the decompiled scripts, so it is not a
-- guess at a TweakDB path. Any weapon item works; this is only the default for the debug button.
CombatReadiness.DEFAULT_WEAPON = 'Items.Preset_Lexington_Wilson_Rare'

-- The aggression gate. IsAggressive() (scriptedPuppet.swift:1578) is an OR of four sources, and this
-- is the only one that is both runtime-settable and semantically honest: FistFight is the game's own
-- "this person will throw hands" marker. The other three are the character's ReactionPreset (record,
-- so promotion-time), a ReactionSystem registration with no visible setter, and already-hostile-to-V.
CombatReadiness.AGGRO_EFFECT = 'GameplayRestriction.FistFight'

--- Put a weapon in their right hand. Reuses NCN.AttachProp, which is the same GiveItem +
--- AddItemToSlot pair measured working for 153 props on crowd bodies -- clothing is what fails on a
--- crowd record, not held items.
---@param npc ScriptedPuppet
---@param itemTdb string|nil  defaults to DEFAULT_WEAPON
---@return boolean ok, string detail
function CombatReadiness.Arm(npc, itemTdb)
	if not IsDefined(npc) then return false, 'no body' end
	local item = itemTdb or CombatReadiness.DEFAULT_WEAPON
	local ok, detail = require('NCNNatives').AttachProp(npc, item, 'AttachmentSlots.WeaponRight')
	return ok == true, ('%s -> %s'):format(item, tostring(detail))
end

---@return boolean ok, string detail
function CombatReadiness.Disarm(npc, itemTdb)
	if not IsDefined(npc) then return false, 'no body' end
	local item = itemTdb or CombatReadiness.DEFAULT_WEAPON
	local NCN = require('NCNNatives')
	local ok = try(function() return NCN.DetachProp(npc, item, 'AttachmentSlots.WeaponRight') end)
	return ok == true, tostring(item)
end

--- Flip the willingness gate. Reversible -- which is the point: a persona who becomes willing to
--- fight during one conversation should not stay that way for the session.
---@param npc ScriptedPuppet
---@param on boolean
---@return boolean ok
function CombatReadiness.SetAggressive(npc, on)
	if not IsDefined(npc) then return false end
	local id = TweakDBID.new(CombatReadiness.AGGRO_EFFECT)
	local ok
	if on == false then
		ok = try(function() return StatusEffectHelper.RemoveStatusEffect(npc, id) end)
	else
		ok = try(function() return StatusEffectHelper.ApplyStatusEffect(npc, id) end)
	end
	return ok ~= nil
end

-- The combat rank that replaced the Panam re-mint is combat/CombatRank (npc-combat-archetype.md §7).

-- EVERY field on Character_Record, taken from the decompile (orphans.swift:16188-16450) rather than
-- guessed. `*Handle` duplicates and the Get*/​*Contains array helpers are dropped -- they are
-- accessors for the same flats. Flat name = the method name with a lowercase first letter.
local CHARACTER_FLATS = {
	'abilities', 'actionMap', 'affiliation', 'alternativeDisplayName', 'archetypeData',
	'archetypeName', 'attachmentSlots', 'audioMeleeMaterial', 'audioResourceName',
	'baseAttitudeGroup', 'bossHealthBarThresholds', 'bountyDrawTable', 'canHaveGenericTalk',
	'characterType', 'communitySquad', 'contentAssignment', 'cpoCharacterBuild', 'cpoClassName',
	'crowdAppearanceNames', 'crowdMemberSettings', 'defaultCrosshair', 'defaultEquipment',
	'despawnChildCommunityWhenPlayerInVehicle', 'disableDefeatedState', 'displayName', 'driving',
	'dropsAmmoOnDeathChance', 'dropsControlledLoot', 'dropsMoneyOnDeath', 'dropsWeaponOnDeath',
	'enableSensesOnStart', 'equipmentAreas', 'forceCanHaveGenericTalk', 'forcedTBHZOffset',
	'fullDisplayName', 'genders', 'globalSquad', 'hasDirectionalStarts', 'hideUIDetection',
	'hideUIElements', 'holocallInitializerPath', 'idleActions', 'ignoreDetectionForAudioCue',
	'isBumpable', 'isChild', 'isCrowd', 'isLightCrowd', 'itemGroups', 'items', 'lootBagEntity',
	'lootDrop', 'lootInjectionParams', 'minigameInstance', 'onSpawnGLPs', 'primaryEquipment',
	'quest', 'rarity', 'reactionPreset', 'scannerModulePreset', 'secondaryEquipment',
	'securitySquad', 'sensePreset', 'squadParamsID', 'stateMachineName',
	'staticCommunityAppearancesDistributionEnabled', 'threatTrackingPreset', 'uiNameplate',
	'vendorID', 'voiceTag',
}

-- ---- LOADOUT: LIVE vs COLD ---------------------------------------------------------------------
--
-- TWO QUESTIONS, NOT ONE ANSWER FROM TWO PLACES -- the same split `NCN.ReadLook` / the cold
-- outfit read make, for the same reason:
--
--   LIVE (a body)   what is in her hands RIGHT NOW, and what the engine actually gave her to run
--   COLD (a record) what this character is GRANTED: an equipment group, an archetype name
--
-- They disagree constantly and the disagreement is the useful part. A record that grants a primary
-- weapon on a body holding nothing is "she has not drawn it, or cannot"; an archetype NAME with no
-- archetype STATS is the promoted-civilian case -- armed, aggressive, and she still stands there,
-- because there is no behaviour tree to run.
--
-- NEVER SUBSTITUTE. Ask for live on somebody who is not loaded and you get `read = false`, not the
-- cold answer wearing a live label. `source` is on every result so a caller can say "she is holding"
-- rather than "her record grants" -- and so the two cannot blur the first time somebody writes a
-- convenience wrapper over both.

--- LIVE: what this BODY has, right now. -> { source='body', read, weapons, items, stats, statsRead }
---
--- Only the parts that need an entity. The record half is deliberately NOT here: it is the same
--- answer for a body that is not loaded, and `ColdLoadout` (or NCN_ReadRecord, natively) gives it.
--- Repeating it here would be two derivations of one fact, which is this repo's recurring defect.
---@param npc ScriptedPuppet
function CombatReadiness.LiveLoadout(npc)
	local out = { source = 'body', read = false, weapons = {}, items = {},
	              stats = {}, statsRead = false }
	if not IsDefined(npc) then return out, 'no npc' end

	-- The slots and what is in them -- weapons included. One native read of "what is in this body's
	-- slots" (NCN_ReadLiveLoadout, inventory-native.md).
	local carried = require('NCNNatives').ReadLiveLoadout(npc)
	if type(carried) == 'table' then
		out.read    = carried.read == true
		out.items   = carried.items or {}
		out.weapons = carried.weapons or {}
		-- WHAT THE ENGINE GAVE HER TO RUN. A stat, not a setting: npcStateComponent reads melee vs
		-- ranged vs netrunner exactly this way, and a record with none of them has nothing to execute
		-- no matter what its archetypeName says. The ones on, off the same native read.
		if type(carried.archetypeStats) == 'table' then
			out.statsRead, out.stats = true, carried.archetypeStats
		end
		out.statsWhy = carried.archetypeWhy
	end

	if not out.read and not out.statsRead then return out, 'the body answered nothing' end
	return out, nil
end

-- The Is*Archetype flags a record GRANTS, off the native loadout read -- the list LiveLoadout's
-- `stats` answers from, so the two can be held against each other. nil when the read failed, never
-- {}: that is a record that grants none. -> names|nil, why
local function grantedArchetypes(recordId)
	local NCN = require('NCNNatives')
	if NCN.ReadRecordLoadout == nil then return nil, 'the loadout native is missing -- old DLL?' end
	local lo, why = NCN.ReadRecordLoadout(recordId)
	if type(lo) ~= 'table' then return nil, why end
	if type(lo.archetypeStats) ~= 'table' then return nil, 'this DLL does not answer archetypeStats' end
	return lo.archetypeStats, nil
end

--- COLD: what a RECORD grants, with no body anywhere. -> { source='record', read, fields...,
--- archetypeStats, archetypeWhy }
---
--- Reads through NCN_ReadRecord, which walks the record's RTTI class natively -- so this needs no
--- field list of its own and no entity. The same call the web panel makes.
---
--- ARCHETYPE HERE IS THE COMBAT ONE (`archetypeName`), not `core/ArchetypeCatalog`'s social read
--- ("a bartender"). One word, two questions; a record can have either and not the other.
---@param recordId string  e.g. 'Character.Panam'
function CombatReadiness.ColdLoadout(recordId)
	local out = { source = 'record', read = false, record = tostring(recordId or ''),
	              archetype = nil, rarity = nil, equipment = {} }
	if type(recordId) ~= 'string' or recordId == '' then return out, 'no record id' end

	local NCN = require('NCNNatives')
	if NCN.ReadRecord == nil then return out, 'the record native is missing -- old DLL?' end
	local row, why = NCN.ReadRecord(recordId)
	if type(row) ~= 'table' or type(row.fields) ~= 'table' then
		return out, why or 'the record could not be read'
	end
	out.read = true

	local function field(name)
		local e = row.fields[name]
		return (type(e) == 'table') and e.value or nil
	end
	out.archetype = field('archetypeName')
	out.rarity    = field('rarity')
	for _, f in ipairs({ 'primaryEquipment', 'secondaryEquipment', 'defaultEquipment',
	                     'equipmentAreas', 'items', 'itemGroups', 'attachmentSlots' }) do
		local v = field(f)
		if v ~= nil then out.equipment[f] = v end
	end
	out.archetypeStats, out.archetypeWhy = grantedArchetypes(recordId)
	return out, nil
end

--- FULLY COLD: what somebody's record grants, from their npcId, with NO body anywhere.
--- -> { source='record', read, record, archetype, rarity, equipment, archetypeStats, archetypeWhy }, why
---
--- `ColdLoadout` takes a RECORD id, and until now getting one meant holding the body -- so "cold"
--- still needed her standing there, which is the opposite of the point. The persisted row already
--- carries `record`, so this is the missing hop: npcId -> record -> the native read.
---
--- WORKS FROM ANYWHERE, including the main menu, because every step is a table read: the row is
--- ours, and the record is TweakDB.
---
--- ONLY FOR SOMEBODY WE HAVE FILED. Vanilla cast have no row until promoted; for them, pass the
--- record id straight to ColdLoadout ('Character.Panam') -- the answer is the same, we just cannot
--- look it up from an npcId we never wrote down.
---@param npcId string
function CombatReadiness.ColdLoadoutOf(npcId)
	local out = { source = 'record', read = false, record = nil, equipment = {} }
	if type(npcId) ~= 'string' or npcId == '' then return out, 'no npcId' end

	-- ONE NATIVE CALL, not a Lua hop between two. npcId -> row -> record all happens in the DLL,
	-- because the web panel makes this exact request and cannot call Lua -- glue here would have to
	-- be written twice, and the second copy is the one that drifts.
	local NCN = require('NCNNatives')
	if NCN.ReadNpcRecord == nil then return out, 'the record native is missing -- old DLL?' end
	local row, why = NCN.ReadNpcRecord(npcId)
	if type(row) ~= 'table' or type(row.fields) ~= 'table' then
		return out, why or 'the record could not be read'
	end
	out.read   = true
	out.record = row.record

	local function field(name)
		local e = row.fields[name]
		return (type(e) == 'table') and e.value or nil
	end
	out.archetype = field('archetypeName')
	out.rarity    = field('rarity')
	for _, f in ipairs({ 'primaryEquipment', 'secondaryEquipment', 'defaultEquipment',
	                     'equipmentAreas', 'items', 'itemGroups', 'attachmentSlots' }) do
		local v = field(f)
		if v ~= nil then out.equipment[f] = v end
	end
	if type(row.record) == 'string' and row.record ~= '' then
		out.archetypeStats, out.archetypeWhy = grantedArchetypes(row.record)
	else
		out.archetypeWhy = 'the row names no record'
	end
	return out, nil
end

--- BOTH HALVES FOR ONE NPC: what she is carrying now, and what her record grants.
--- -> { record, live, cold }, why
---
--- The reconcile view for a single body -- and the point is the DISAGREEMENT. A record that grants a
--- primary weapon on a body holding none is "she has not drawn it"; an archetype name with no stats
--- is "there is nothing for her to run".
---
--- STILL TWO LABELLED ANSWERS, not one merged one. `live.source` is 'body' and `cold.source` is
--- 'record', and neither is filled in from the other -- if she is not loaded, live simply reads
--- false.
---@param npc ScriptedPuppet
function CombatReadiness.LoadoutOf(npc)
	local out = { record = nil, live = nil, cold = nil }
	if not IsDefined(npc) then return out, 'no npc' end

	out.live = CombatReadiness.LiveLoadout(npc)

	-- A PROMOTED NPC ANSWERS THE CLONE, not the crowd record it was minted from -- `Character.ncn_*`.
	-- That is the right answer: the clone is what her body was built from and what a re-mint writes to.
	local rec, why = require('NCNNatives').RecordOf(npc)
	local id = rec and rec.name ~= '' and rec.name or nil
	out.record = id
	if not id then return out, why or 'the puppet would not name its record' end

	local cold, coldWhy = CombatReadiness.ColdLoadout(id)
	out.cold = cold
	return out, coldWhy
end

--- DIFF TWO CHARACTER RECORDS, every field, printing only what differs.
---
--- Built because the readiness model was WRONG and the component lists were IDENTICAL. Panam reads
--- `CANNOT FIGHT` by every condition this file tests -- aggressive=no, no weapon in hand,
--- reactionPreset=NoReaction -- and she fights anyway. So the operative difference is a field nobody
--- has looked at, and guessing which one produced five wrong answers in a row.
---
--- Read-only. Touches no entity, spawns nothing.
---@param a string  e.g. 'Character.Panam'
---@param b string  e.g. the crowd source record
function CombatReadiness.DiffRecords(a, b)
	if type(a) ~= 'string' or type(b) ~= 'string' then
		print('[NCN][diff] need two record names'); return
	end
	local recA = try(function() return TweakDB:GetRecord(a) end)
	local recB = try(function() return TweakDB:GetRecord(b) end)
	print(('[NCN][diff] %s -> %s   |   %s -> %s')
	      :format(a, recA and 'found' or 'NOT FOUND', b, recB and 'found' or 'NOT FOUND'))
	if not (recA and recB) then return end

	local same, diff, unreadable = 0, 0, 0
	for _, f in ipairs(CHARACTER_FLATS) do
		local va = try(function() return TweakDB:GetFlat(a .. '.' .. f) end)
		local vb = try(function() return TweakDB:GetFlat(b .. '.' .. f) end)
		if va == nil and vb == nil then
			unreadable = unreadable + 1
		else
			local sa, sb = tostring(va), tostring(vb)
			if sa == sb then
				same = same + 1
			else
				diff = diff + 1
				print(('[NCN][diff]   %-42s A=%s'):format(f, sa))
				print(('[NCN][diff]   %-42s B=%s'):format('', sb))
			end
		end
	end
	print(('[NCN][diff] %d differ, %d identical, %d unreadable on both')
	      :format(diff, same, unreadable))
end

--- Ask and print. The debug-panel entry point.
---@param npc ScriptedPuppet
-- A record we KNOW fights, to measure against. Panam because she is the one NPC observed entering
-- combat on her own in this session, and because she reads CANNOT FIGHT by every condition this
-- file tests -- so the difference that matters is a field none of those conditions look at.
CombatReadiness.FIGHTER_REFERENCE = 'Character.Panam'

function CombatReadiness.Report(npc)
	local r = CombatReadiness.Of(npc)
	if not r then print('[NCN][combat] no body to ask'); return nil end
	for _, line in ipairs(CombatReadiness.Lines(r)) do
		print('[NCN][combat] ' .. line)
	end

	-- ...and the RECORD DIFF against a known fighter, in the same press. Every field on
	-- Character_Record, only the ones that differ. The readiness lines above describe a model that
	-- has been wrong repeatedly; this is the raw data underneath it.
	local ref = CombatReadiness.FIGHTER_REFERENCE
	if type(r.recordId) == 'string' and r.recordId ~= '' and r.recordId ~= ref then
		CombatReadiness.DiffRecords(r.recordId, ref)
	end

	return r
end

return CombatReadiness
