--[[
NCNNatives.lua -- the native bridge (was section 1 of init.lua).

Thin pcall wrappers around the NCN_* RTTI globals that NightCityNet.dll registers
and CET surfaces through the Game proxy (Game.NCN_StartTurn, ...). The rest of the
mod sees only clean NCN.* names and never touches a raw native.

CET sandboxes mods and gives no writable _G, so resolved callables are cached in a
LOCAL table (_nat). Sibling modules the wrappers reach into are injected via
NCN.Init (see the footer) and held as upvalue locals, so the wrapper bodies below
read them by their plain names -- byte-identical to when they lived in init.lua.
]]

-- Injected by NCN.Init (upvalues; nil until then, but every wrapper runs post-init).
local json

-- identity/Eid, held after first use: a CET require is ~0.25 ms even when loaded, and body wrappers run per frame.
local _eidMod
local function eidMod()
    if _eidMod == nil then _eidMod = require('identity/Eid') end
    return _eidMod
end

-- A body handle or an eid, as the eid string a native takes; '' for neither.
local function eidArg(body)
    if body == nil then return '' end
    local t = type(body)
    if t == 'string' or t == 'number' then return eidMod().Norm(body) or '' end
    if not IsDefined(body) then return '' end
    return eidMod().Of(body) or ''
end

-- THE ONE HUD LINE LUA STILL WRITES: "the DLL is missing" cannot go through the DLL (rtti/Natives_Hud.cpp does
-- every other one). The same SimpleScreenMessage the native builds, on the warning board.
local function warnWithoutDll(text, seconds)
    local ok, err = pcall(function()
        local m = SimpleScreenMessage.new()
        m.message, m.duration, m.isShown = text, seconds, true
        local defs = Game.GetAllBlackboardDefs()
        Game.GetBlackboardSystem():Get(defs.UI_Notifications)
            :SetVariant(defs.UI_Notifications.WarningMessage, ToVariant(m), true)
    end)
    if not ok then print('[NightCityNet] the "DLL not detected" warning would not show: ' .. tostring(err)) end
end

-- Native-presence state (owned here; init.lua drives it via CheckNatives and WarnIfNativesMissing).
local _nativesPresent = false
local _nativeWarnSent = false
local _hudWarnSent    = false   -- the on-screen one, from the first gameplay (WarnIfNativesMissing)
local _saidNearbyFail    = false   -- the proximity scan threw; said once, or it is a line a frame
-- Said-once guards for per-frame calls: an unguarded print there is a log flood rather than a report.
local _saidNoStampBridge, _saidStampBridgeThrew = false, false   -- called every frame; said once
local _saidNoSpeakerRecord, _saidReadSpeakersFailed = false, false

-- The native RTTI functions registered by NightCityNet.dll, mapped
-- short-name -> full RTTI name. CET exposes RED4ext global functions through the
-- Game proxy (Game.NCN_StartTurn). IMPORTANT: CET sandboxes mods and does NOT
-- provide a writable _G, so we cache the resolved callables in a LOCAL table
-- (_nat). (Touching _G crashes with "table expected, got nil".)
local NATIVE_NAMES = {
    Configure       = 'NCN_Configure',
    StartTurn       = 'NCN_StartTurn',
    PushUserText    = 'NCN_PushUserText',
    BeginListen     = 'NCN_BeginListen',
    EndListen       = 'NCN_EndListen',
    CancelListen    = 'NCN_CancelListen',
    ReadChoiceMenu    = 'NCN_ReadChoiceMenu',
    StartChoiceListen = 'NCN_StartChoiceListen',
    StartChoiceText   = 'NCN_StartChoiceText',
    ReadWindowFocus = 'NCN_ReadWindowFocus',
    StopVoice       = 'NCN_StopVoice',
    StopVoiceFor    = 'NCN_StopVoiceFor',
    TestVoiceOverlap = 'NCN_TestVoiceOverlap',
    PlayTestClip     = 'NCN_PlayTestClip',
    SetSpeakerPlace  = 'NCN_SetSpeakerPlace',
    SetVoiceCone     = 'NCN_SetVoiceCone',
    ReadVoiceCone    = 'NCN_ReadVoiceCone',
    -- What a speaker's voice passes through: body, mouth, line (voice/VoiceFilter, voice-filter.md).
    WriteVoiceFilter = 'NCN_WriteVoiceFilter',
    ReadVoiceFilters = 'NCN_ReadVoiceFilters',
    WriteVoiceLevel  = 'NCN_WriteVoiceLevel',
    ActiveSpeakers   = 'NCN_ActiveSpeakers',
    CancelTurn      = 'NCN_CancelTurn',
    InterruptTurn   = 'NCN_InterruptTurn',
    LiveTurnFor     = 'NCN_LiveTurnFor',
    ReadFreeToSpeak = 'NCN_ReadFreeToSpeak',
    ReadTurnNpcId   = 'NCN_ReadTurnNpcId',
    ReadAnyRoomTurn = 'NCN_ReadAnyRoomTurn',
    CancelRoomTurns = 'NCN_CancelRoomTurns',
    CancelRoomTurnsFor = 'NCN_CancelRoomTurnsFor',
    PollEvents      = 'NCN_PollEvents',
    TakeWebAction   = 'NCN_TakeWebAction',
    SetActionVerbs  = 'NCN_SetActionVerbs',
    ClearWebAction  = 'NCN_ClearWebAction',
    Shutdown        = 'NCN_Shutdown',
    GetStatus       = 'NCN_GetStatus',
    ReleaseFaceBody  = 'NCN_ReleaseFaceBody',
    ReadVoiceBodyLive = 'NCN_ReadVoiceBodyLive',
    ReadVoicePlace   = 'NCN_ReadVoicePlace',   -- DEBUG: where a speaker's voice sits, against the camera
    BindSpeaker      = 'NCN_BindSpeaker',      -- a speaker bind on a body by eid (voice-native.md)
    NameFace         = 'NCN_NameFace',
    SpeakerEmotion   = 'NCN_SpeakerEmotion',
    SetPanelFace     = 'NCN_SetPanelFace',
    ReadFacialTick   = 'NCN_ReadFacialTick',
    StampBridge      = 'NCN_StampBridge',   -- CET is ticking; eleven native ticks gate on it
    WriteSpeaker     = 'NCN_WriteSpeaker',  -- one edge on the speaker record (core/SpeakerRecord)
    ReadVoiceTargetId = 'NCN_ReadVoiceTargetId',   -- whose turn is speaking, for the gaze
    SnapshotSession = 'NCN_SnapshotSession',
    RestoreSession  = 'NCN_RestoreSession',
    SessionBump     = 'NCN_SessionBump',   -- one world ended; see core/Session.h
    SessionEpoch    = 'NCN_SessionEpoch',  -- ...and which world this is
    ReadFlatlined   = 'NCN_ReadFlatlined', -- is V flatlined: the death screen decided
    ReadWeaponWheel = 'NCN_ReadWeaponWheel', -- is the weapon wheel up (the ALT hold)
    -- The look-layer probe (docs/design/npc-attention.md §6 step 0). Debug only.
    StartLookProbe  = 'NCN_StartLookProbe',
    StartArmProbe   = 'NCN_StartArmProbe',   -- the gun arm under a LookatPreset (npc-weapon-aim.md §2)
    WriteArmManual  = 'NCN_WriteArmManual',  -- one arm look moved by hand from the panel
    ClearArmManual  = 'NCN_ClearArmManual',
    WriteUpperBodyAim = 'NCN_WriteUpperBodyAim',   -- the upper body's aim animation, not the AI's state
    -- The power-grid probe (docs/design/power-grid.md §7): what Codeware's entity attach notices deliver. Debug only.
    StartPowerProbe = 'NCN_StartPowerProbe',
    StopPowerProbe  = 'NCN_StopPowerProbe',
    ReadPowerProbe  = 'NCN_ReadPowerProbe',
    WriteBlackout   = 'NCN_WriteBlackout',   -- off=true: blackout around V and the city; off=false: power back
    WriteMeshAppearance = 'NCN_WriteMeshAppearance',   -- placed meshes built from now on drawn in another appearance
    SpawnGeneric        = 'NCN_SpawnGeneric',          -- a new body from V's body, a face, any hair .ent and clothes
    WriteGenericClothes = 'NCN_WriteGenericClothes',   -- a standing generic body's clothes slots, on/off/changed
    ReadGenericLook     = 'NCN_ReadGenericLook',       -- a real NPC's look on V's body, answered as an event
    WriteGenericPerson  = 'NCN_WriteGenericPerson',    -- a kept or carried person on our body, kept on their row
    ReadSlotHeights     = 'NCN_ReadSlotHeights',       -- a body's origin, the ground under it, its slots' heights
    WriteGlowPower      = 'NCN_WriteGlowPower',        -- the city's glow per group live through REDGraph: 1 lit, 0 dark
    ReadGlowPower       = 'NCN_ReadGlowPower',         -- is REDGraph in the game, and what it did with the glow shaders
    WriteGlowVariant    = 'NCN_WriteGlowVariant',      -- debug look per glow group: 1 = the bake's debug version
    WriteStaticLights   = 'NCN_WriteStaticLights',     -- the sectors' baked light nodes near V hidden or shown
    -- The weapon aim (docs/design/npc-weapon-aim.md): a body holds its gun on one target.
    WriteWeaponAim  = 'NCN_WriteWeaponAim',
    ClearWeaponAim  = 'NCN_ClearWeaponAim',
    -- Gunpoint (docs/design/gunpoint.md): a gun held on V and the rules that end it, all native.
    GunpointHold          = 'NCN_GunpointHold',
    GunpointAimAtV        = 'NCN_GunpointAimAtV',
    GunpointRelease       = 'NCN_GunpointRelease',
    SpaceFightNow         = 'NCN_SpaceFightNow',   -- an NPC whose space V is in chose to fight V (personal-space.md §2.8)
    SpaceHolds            = 'NCN_SpaceHolds',
    ReadZoneFor           = 'NCN_ReadZoneFor',
    GunpointLatch         = 'NCN_GunpointLatch',
    GunpointRead          = 'NCN_GunpointRead',
    GunpointSetEnabled    = 'NCN_GunpointSetEnabled',
    -- Hold-ups (docs/design/holdup-robbery.md): somebody's gun on one person, all native.
    HoldupRead            = 'NCN_HoldupRead',
    HoldupSetEnabled      = 'NCN_HoldupSetEnabled',
    HoldupEnd             = 'NCN_HoldupEnd',
    HoldupRun             = 'NCN_HoldupRun',
    HoldupOpen            = 'NCN_HoldupOpen',
    -- The AI order queue (docs/design/order-queue-native.md): one order per body at a time.
    QueueOrders     = 'NCN_QueueOrders',
    ClearOrders     = 'NCN_ClearOrders',
    ReadOrders      = 'NCN_ReadOrders',
    WriteLensSpawn   = 'NCN_WriteLensSpawn',
    ReadLens         = 'NCN_ReadLens',
    WriteLensEnabled = 'NCN_WriteLensEnabled',
    WriteLensFree    = 'NCN_WriteLensFree',
    WriteFillSpawn   = 'NCN_WriteFillSpawn',
    WriteFillLook    = 'NCN_WriteFillLook',
    ReadFill         = 'NCN_ReadFill',
    WriteFillFree    = 'NCN_WriteFillFree',
    ReadMenuState    = 'NCN_ReadMenuState',
    ReadSaves        = 'NCN_ReadSaves',
    ReadSaveCount    = 'NCN_ReadSaveCount',
    ReadCanSave      = 'NCN_ReadCanSave',
    WriteSaveLoad    = 'NCN_WriteSaveLoad',
    WriteSaveDelete  = 'NCN_WriteSaveDelete',
    WriteSave        = 'NCN_WriteSave',
    StartMove       = 'NCN_StartMove',        -- the move action: walk to where V is looking
    StartDrive      = 'NCN_StartDrive',       -- the drive to action: the place, the pin, the car
    StartFlight     = 'NCN_StartFlight',      -- the fly to action: the AV's AI flies it there
    SpawnCar        = 'NCN_SpawnCar',         -- a car put down on a clear lane, out of sight (npc-car-spawn.md)
    StartCarFollow  = 'NCN_StartCarFollow',   -- a follower drives behind V in their own car (npc-car-follow.md)
    StopCarFollow   = 'NCN_StopCarFollow',
    ReadCarFollow   = 'NCN_ReadCarFollow',
    EnterCar        = 'NCN_EnterCar',        -- getting into and out of a car with V (car-ride-native.md)
    ExitCar         = 'NCN_ExitCar',
    WriteCarSeat    = 'NCN_WriteCarSeat',
    WriteCarParty   = 'NCN_WriteCarParty',
    WriteVSeat      = 'NCN_WriteVSeat',
    NoteCarMount    = 'NCN_NoteCarMount',
    ReadMount       = 'NCN_ReadMount',        -- which car a body is in, the boardable car, a seat, the garage
    ReadBoardableCar = 'NCN_ReadBoardableCar', -- (vehicles-native.md; was npc/Vehicles.lua)
    ReadFreeSeat    = 'NCN_ReadFreeSeat',
    ReadGarage      = 'NCN_ReadGarage',
    ReadCarRide     = 'NCN_ReadCarRide',
    SpawnAv         = 'NCN_SpawnAv',          -- an AV of ours: seated, flown, landed, emptied (av-flight.md)
    FlyAv           = 'NCN_FlyAv',
    UnloadAv        = 'NCN_UnloadAv',
    DepartAv        = 'NCN_DepartAv',
    BoardAv         = 'NCN_BoardAv',
    AlightAv        = 'NCN_AlightAv',
    ReadAvDoor      = 'NCN_ReadAvDoor',
    ReadAboard      = 'NCN_ReadAboard',
    WriteAvCabin    = 'NCN_WriteAvCabin',
    DeleteAv        = 'NCN_DeleteAv',
    ReadAv          = 'NCN_ReadAv',
    ReadCordon      = 'NCN_ReadCordon',
    RaiseCordon     = 'NCN_RaiseCordon',
    LiftCordon      = 'NCN_LiftCordon',
    WriteCordonPreset = 'NCN_WriteCordonPreset',
    ReadCordonUp    = 'NCN_ReadCordonUp',
    WriteCordonAttack = 'NCN_WriteCordonAttack',
    ProbeOverlap    = 'NCN_ProbeOverlap',     -- one box against one collision group, for the in-game check
    ReadInterior    = 'NCN_ReadInterior',     -- the lift, the door, the floors: NCN.ReadLift* / ReadFrontDoor
    -- When a conversation with V is over (docs/modules/conversation-end.md).
    ConvoNote       = 'NCN_ConvoNote',
    ConvoEnd        = 'NCN_ConvoEnd',
    ConvoEndKind    = 'NCN_ConvoEndKind',
    ConvoRead       = 'NCN_ConvoRead',
    -- Whose vanilla barks are silenced (docs/research/crowd-bark-suppression.md).
    BarkMute        = 'NCN_BarkMute',      -- NCN_BarkLookAt is called from reds only (NCNBarkGate.reds)
    BarkSetTier     = 'NCN_BarkSetTier',
    BarkRead        = 'NCN_BarkRead',
    ReadLookAt      = 'NCN_ReadLookAt',       -- who V is pointing at (aim-native.md)
    ReadLookAtPoint = 'NCN_ReadLookAtPoint',  -- where V's crosshair lands
    ReadAimedAt     = 'NCN_ReadAimedAt',      -- the ring tick's sticky "who V last aimed at"
    ResolveTarget   = 'NCN_ResolveTarget',    -- who V is talking to (conversation/TargetSelect)
    StopLookProbe   = 'NCN_StopLookProbe',
    ReadLookProbe   = 'NCN_ReadLookProbe',
    -- The look layers (docs/design/npc-attention.md §4.1): who each body is looking at.
    WriteLook       = 'NCN_WriteLook',
    ClearLook       = 'NCN_ClearLook',
    ReadLooks       = 'NCN_ReadLooks',
    -- The game's car events near V (docs/design/car-autodrive-info.md §1): the watch, and its counts.
    SetVehicleEventWatch = 'NCN_SetVehicleEventWatch',
    ReadVehicleEvents    = 'NCN_ReadVehicleEvents',
    ReadJamHead          = 'NCN_ReadJamHead',
    ReadHonkJam          = 'NCN_ReadHonkJam',   -- the jam read made at the last honk near V
    WriteLookSceneGate = 'NCN_WriteLookSceneGate',   -- the voice gate's tier, for the look's scene hold
    ReadSceneTier      = 'NCN_ReadSceneTier',        -- V's scene tier and that gate, one read
    -- The head, native (npc-attention.md §6.3): the cycle, the aims, the refusals.
    StartGaze       = 'NCN_StartGaze',
    EndGaze         = 'NCN_EndGaze',
    WriteGazeAim    = 'NCN_WriteGazeAim',
    WriteGazePose   = 'NCN_WriteGazePose',
    WriteGazeTarget = 'NCN_WriteGazeTarget',
    WriteGazeCamera = 'NCN_WriteGazeCamera',
    ReadGaze        = 'NCN_ReadGaze',
    -- The room a prompt showed, and who a [TO:] means against it (npc-attention.md §10).
    WriteShownNearby = 'NCN_WriteShownNearby',
    ReadShownNearby  = 'NCN_ReadShownNearby',
    ReadMentioned    = 'NCN_ReadMentioned',
    DumpType        = 'NCN_DumpType',
    -- RedFS (ON and required; -DENABLE_REDFS=OFF exists only to bisect). Absent from an older DLL ->
    -- the wrappers return '' and the buttons say so; a missing native must never look like a wrong answer.
    MeshPathFromHash = 'NCN_MeshPathFromHash',
    ResourceExists   = 'NCN_ResourceExists',
    MeshInfo         = 'NCN_MeshInfo',
    MeshFind         = 'NCN_MeshFind',
    DepotStatus      = 'NCN_DepotStatus',
    BodyScan         = 'NCN_BodyScan',
    BodyScanResult   = 'NCN_BodyScanResult',
    BodyScanProgress = 'NCN_BodyScanProgress',
    -- What a character WEARS, read from the archives -- no body, no vicinity, works at the main
    -- menu. Not RedFS: the game's own resource loader. Present in any DLL new enough.
    OutfitRead       = 'NCN_OutfitRead',
    OutfitResult     = 'NCN_OutfitResult',
    -- A CHARACTER RECORD: reads, and the writes to it. The verb leads so the name says which.
    ReadRecord                 = 'NCN_ReadRecord',
    ReadNpcRecord              = 'NCN_ReadNpcRecord',
    ReadRecordLoadout          = 'NCN_ReadRecordLoadout',
    ReadRecordSurvey           = 'NCN_ReadRecordSurvey',
    WriteRecordFlats           = 'NCN_WriteRecordFlats',
    WriteRecordLoadout         = 'NCN_WriteRecordLoadout',
    WriteRecordLoadoutOriginal = 'NCN_WriteRecordLoadoutOriginal',
    -- A person's own record, their recipe, and may an action copy them (docs/design/promote-native.md).
    WriteMintedRecord          = 'NCN_WriteMintedRecord',
    ReadCopySpec               = 'NCN_ReadCopySpec',
    WriteRecipe                = 'NCN_WriteRecipe',
    ReadRecipe                 = 'NCN_ReadRecipe',
    ReadWeaponPath             = 'NCN_ReadWeaponPath',
    WriteWeaponRecord          = 'NCN_WriteWeaponRecord',
    RequestRoom                = 'NCN_RequestRoom',
    WriteKeepPerson            = 'NCN_WriteKeepPerson',
    WriteExitWorkspot          = 'NCN_WriteExitWorkspot',
    WriteCarryPerson           = 'NCN_WriteCarryPerson',
    -- WHAT A LIVE BODY HOLDS, and moving it (docs/design/inventory-native.md). Needs a spawned body.
    ReadInventory              = 'NCN_ReadInventory',
    ReadInventoryCount         = 'NCN_ReadInventoryCount',
    ReadInventoryEquipped      = 'NCN_ReadInventoryEquipped',
    WriteInventoryGive         = 'NCN_WriteInventoryGive',
    WriteInventoryTake         = 'NCN_WriteInventoryTake',
    WriteInventoryMove         = 'NCN_WriteInventoryMove',
    ReadItemName               = 'NCN_ReadItemName',
    ReadHandableWeapons        = 'NCN_ReadHandableWeapons',
    FindItem                   = 'NCN_FindItem',
    WriteTrade                 = 'NCN_WriteTrade',
    WriteCastRecords           = 'NCN_WriteCastRecords',
    ReadKit                    = 'NCN_ReadKit',
    WriteKit                   = 'NCN_WriteKit',
    ReadArmory                 = 'NCN_ReadArmory',
    ReadInHand                 = 'NCN_ReadInHand',
    SendDraw                   = 'NCN_SendDraw',
    SendStow                   = 'NCN_SendStow',
    DropHeldWeapon             = 'NCN_DropHeldWeapon',   -- V's gun on the ground (weapon-drop.md)
    SendStopApproach           = 'NCN_SendStopApproach',      -- a police stop's officer walks up to V (penal-code.md §4b)
    WriteStopFine              = 'NCN_WriteStopFine',         -- ...writes V a citation, on the card
    WriteStopConfiscate        = 'NCN_WriteStopConfiscate',   -- ...takes V's gun, in hand or holstered
    WriteStopWarning           = 'NCN_WriteStopWarning',      -- ...lets V go with a verbal warning
    WriteStopClear             = 'NCN_WriteStopClear',        -- ...decides V is not the one called in
    WriteStopIdCheck           = 'NCN_WriteStopIdCheck',      -- ...asks V for their ID, on the card
    DropWeaponOf               = 'NCN_DropWeaponOf',
    ReadInventoryRecipe        = 'NCN_ReadInventoryRecipe',
    WriteInventoryRecipe       = 'NCN_WriteInventoryRecipe',
    WriteInventoryRebuild      = 'NCN_WriteInventoryRebuild',
    ReadLiveLoadout            = 'NCN_ReadLiveLoadout',
    -- The game clock and the calendar date (native/src/world/Clock.h); NCN.GameSeconds / ClockNow are the door.
    ReadClock        = 'NCN_ReadClock',
    ReadGameSeconds  = 'NCN_ReadGameSeconds',
    -- The weather model (native/src/world/weather/); NCN.WeatherAir is the door.
    ReadWeather      = 'NCN_ReadWeather',
    ReadWeatherForecast = 'NCN_ReadWeatherForecast',
    ReadWeatherScreen   = 'NCN_ReadWeatherScreen',
    WriteWeatherSkyOn   = 'NCN_WriteWeatherSkyOn',
    WriteWeatherSkyTest = 'NCN_WriteWeatherSkyTest',
    WriteWeatherOn   = 'NCN_WriteWeatherOn',
    ReseedWeather    = 'NCN_ReseedWeather',
    -- The crowd owner (native/src/world/crowd/, docs/design/crowd-density.md).
    WriteCrowdWant   = 'NCN_WriteCrowdWant',
    DropCrowdWant    = 'NCN_DropCrowdWant',
    ReadCrowd        = 'NCN_ReadCrowd',
    WriteCrowdOn     = 'NCN_WriteCrowdOn',
    WriteWalkOff     = 'NCN_WriteWalkOff',
    WardrobeDumpStart  = 'NCN_WardrobeDumpStart',
    WardrobeDumpStatus = 'NCN_WardrobeDumpStatus',
    -- THE COMPONENT-NAME GRAMMAR, which lives in native/src/body/NameGrammar.cpp.
    Archetype        = 'NCN_Archetype',
    PersonaProse     = 'NCN_PersonaProse',
    -- story/Perception, the rest of what identity/Perception.lua held (archetype-to-native.md §7b)
    ReadNearbyKnown  = 'NCN_ReadNearbyKnown',
    ReadHandles      = 'NCN_ReadHandles',
    ReadRowsAnswering = 'NCN_ReadRowsAnswering',
    ReadSightRange   = 'NCN_ReadSightRange',
    -- THE TRANSACTION MACHINE (native/src/companion/Trade.h) and item resolution (action/ItemMatch.h).
    -- npc/Actions.lua delegates rather than keeping a second copy, because the routine's `trade`
    -- step needs the same rules -- docs/design/npc-inventory.md.
    ItemMatch        = 'NCN_ItemMatch',
    TradePlan        = 'NCN_TradePlan',
    TradeSettle      = 'NCN_TradeSettle',
    TradeReset       = 'NCN_TradeReset',
    ArchetypeById    = 'NCN_ArchetypeById',
    RoleIds          = 'NCN_RoleIds',
    ReadRate         = 'NCN_ReadRate',
    ReadRoleOverride    = 'NCN_ReadRoleOverride',
    WriteRoleOverride   = 'NCN_WriteRoleOverride',
    ArchetypeStatus  = 'NCN_ArchetypeStatus',
    ReadLook        = 'NCN_ReadLook',      -- what a body wears now, every source apart (npc-kit.md §4.9)
    ReadTemplateLooks = 'NCN_ReadTemplateLooks', -- the looks a body's template authors (npc-kit.md §4.9)
    HideStandIn     = 'NCN_HideStandIn',   -- the low-detail stand-in off while real meshes draw (holo-studio.md)
    ForceHighestLod = 'NCN_ForceHighestLod', -- a body held at its highest LOD, as a scene's forceMaxVisibility does
    ReadQuestLook     = 'NCN_ReadQuestLook',     -- a quest-tagged or staged look, which a free change must not touch
    ReadAdultContent  = 'NCN_ReadAdultContent',  -- config content.adult_content (was npc/Content.lua)
    ReadOwnsBody       = 'NCN_ReadOwnsBody',        -- party, carried or our copy (was Actions.OwnsBody's three reads)
    ReadFollowEnabled  = 'NCN_ReadFollowEnabled',   -- config ui.follow_enabled (was AIControl.IsFollowEnabled)
    WriteFollowEnabled = 'NCN_WriteFollowEnabled',
    ReadHoloCast      = 'NCN_ReadHoloCast',      -- who vanilla's holocall can ring V as (was phone/HoloCast.lua)
    ReadShowingClothingSlots = 'NCN_ReadShowingClothingSlots',   -- V's slots minus the hidden areas
    ReadFitsBody      = 'NCN_ReadFitsBody',      -- does a garment mesh carry this body's cut
    -- the wardrobe's apply half (npc-kit.md §4.10)
    ApplyLook        = 'NCN_ApplyLook',
    HideGarments     = 'NCN_HideGarments',
    UnhideGarments   = 'NCN_UnhideGarments',
    ReadHides        = 'NCN_ReadHides',
    SaveLook         = 'NCN_SaveLook',
    ClearGarments    = 'NCN_ClearGarments',
    -- the look's policy over it (wardrobe-native.md)
    WriteOutfit          = 'NCN_WriteOutfit',
    ReadMayChangeOutfit  = 'NCN_ReadMayChangeOutfit',
    WriteRedress         = 'NCN_WriteRedress',
    WriteUndress         = 'NCN_WriteUndress',
    WriteWearIntent      = 'NCN_WriteWearIntent',
    WriteChooseLook      = 'NCN_WriteChooseLook',
    WriteCycleLook       = 'NCN_WriteCycleLook',
    ReadAccessories      = 'NCN_ReadAccessories',
    WriteAccessory       = 'NCN_WriteAccessory',
    NameFacts        = 'NCN_NameFacts',
    -- Implants is what a body is WIRED with; what it visibly wears is ReadLook's `chrome`. A body can
    -- have either without the other.
    Implants         = 'NCN_Implants',
    SetAudioVolume  = 'NCN_SetAudioVolume',
    SetPhonemeTimestamps = 'NCN_SetPhonemeTimestamps',
    -- THE BODY SHAPE, native/src/body/BodyShape.h: npc/BodyShape.lua is the panel's door onto it.
    WriteBodyShape  = 'NCN_WriteBodyShape',
    ReadBodyShapes  = 'NCN_ReadBodyShapes',
    ClearPoseAdditive = 'NCN_ClearPoseAdditive',
    SetFacialCharacter = 'NCN_SetFacialCharacter',
    SetEmotion      = 'NCN_SetEmotion',
    SetLipSolver    = 'NCN_SetLipSolver',
    ListLipSolvers  = 'NCN_ListLipSolvers',
    ListEmotions    = 'NCN_ListEmotions',
    -- per-speaker face set: an expression on more than one NPC at a time
    SetFacialCharacterFor = 'NCN_SetFacialCharacterFor',
    SetEmotionFor   = 'NCN_SetEmotionFor',
    EyeDroop        = 'NCN_EyeDroop',
    EyeRollUp       = 'NCN_EyeRollUp',
    ListEmotionsFor = 'NCN_ListEmotionsFor',
    WriteVFaceDouble = 'NCN_WriteVFaceDouble',
    ClearVFaceDouble = 'NCN_ClearVFaceDouble',
    FeelEmotionFor  = 'NCN_FeelEmotionFor',
    ReleaseEmotionFor  = 'NCN_ReleaseEmotionFor',
    SetEmotionFloorFor = 'NCN_SetEmotionFloorFor',
    SetEmotionHold     = 'NCN_SetEmotionHold',
    GetMemory       = 'NCN_GetMemory',
    GetProfile      = 'NCN_GetProfile',
    ProfileRoster   = 'NCN_ProfileRoster',   -- every authored character, canonical id + real name
    CanonicalNpcId  = 'NCN_CanonicalNpcId',  -- any authored spelling -> the profile's one id
    ReadNpcIdentity = 'NCN_ReadNpcIdentity', -- who a body is: the npcId every store keys on (was identity/Identity.lua)
    ReadBodyName    = 'NCN_ReadBodyName',    -- the game's name for a body
    ReadIdProvisional = 'NCN_ReadIdProvisional',
    PanelEvent      = 'NCN_PanelEvent',
    Event           = 'NCN_Event',        -- ONE door for a world event (docs/design/event-bus.md)
    EventLater      = 'NCN_EventLater',   -- the same, dispatched on the next live tick
    ReactionRequeue = 'NCN_ReactionRequeue',   -- a reaction group Lua could not answer yet goes back
    RecordSceneLine = 'NCN_RecordSceneLine',
    GmBump          = 'NCN_GmBump',
    GmSpoken        = 'NCN_GmSpoken',      -- a commissioned line was spoken: topic used, reply ours to mark
    GmRecent        = 'NCN_GmRecent',
    GmDigestNative  = 'NCN_GmDigestNative',   -- the digest as the next ask would see it (the panel's Preview)
    GmAskNow        = 'NCN_GmAskNow',         -- the panel's Ask now, past the pacing
    GmTick          = 'NCN_GmTick',
    GmStatus        = 'NCN_GmStatus',
    GmSetPacing     = 'NCN_GmSetPacing',  -- the debug panel's live on/off + the two timers
    -- PHASE TWO OF AN ACTION: the verb is decided, one background call picks WHICH out of a list Lua
    -- built. docs/design/action-arguments.md.
    ResolveAction   = 'NCN_ResolveAction',
    SetDecisions    = 'NCN_SetDecisions',
    ReadDecisions   = 'NCN_ReadDecisions',
    CheckSelfieOffer     = 'NCN_CheckSelfieOffer',
    StartSelfie          = 'NCN_StartSelfie',
    TakeSelfieShot       = 'NCN_TakeSelfieShot',
    WriteSelfieIgnoreRel = 'NCN_WriteSelfieIgnoreRel',
    ReadSelfieIgnoreRel  = 'NCN_ReadSelfieIgnoreRel',
    SelfieStatus    = 'NCN_SelfieStatus',
    ResolveStatus   = 'NCN_ResolveStatus',
    ReadOfferedVerbs = 'NCN_ReadOfferedVerbs',   -- the provider verbs a turn offers (was ActionArgs.OfferableVerbs)
    ReadCandidates  = 'NCN_ReadCandidates',      -- one verb's pick list (was ArgProviders' candidates)
    ActionOfferLeaves = 'NCN_ActionOfferLeaves',   -- the menu's condition leaves; static, asked once
    ParseActionTail = 'NCN_ParseActionTail',       -- what followed the verb: how many, how much, to whom
    ResolveReset    = 'NCN_ResolveReset',
    GmResolve       = 'NCN_GmResolve',
    RecentScene     = 'NCN_RecentScene',
    MemAdd          = 'NCN_MemAdd',
    MemDelete       = 'NCN_MemDelete',
    MemScore        = 'NCN_MemScore',
    PersistNpc         = 'NCN_PersistNpc',
    PersistNpcAt       = 'NCN_PersistNpcAt',
    GetPersistedNpc    = 'NCN_GetPersistedNpc',
    ReadSubject        = 'NCN_ReadSubject',
    ReadBodyRecord     = 'NCN_ReadBodyRecord',
    ReadIsCloneRecord  = 'NCN_ReadIsCloneRecord',
    PersistedNpcs      = 'NCN_PersistedNpcs',
    ReadCarriedKind       = 'NCN_ReadCarriedKind',
    ReadCarriedRow        = 'NCN_ReadCarriedRow',
    ReadCarriedList       = 'NCN_ReadCarriedList',
    WriteCarriedFollow    = 'NCN_WriteCarriedFollow',
    KeepSummoned          = 'NCN_KeepSummoned',
    ReadCarriedPerson     = 'NCN_ReadCarriedPerson',
    ReadCarriedPeople     = 'NCN_ReadCarriedPeople',
    ReadKeptRecipe        = 'NCN_ReadKeptRecipe',
    PlanCarriedRespawn    = 'NCN_PlanCarriedRespawn',
    BindCopy              = 'NCN_BindCopy',
    BindOrigin            = 'NCN_BindOrigin',
    RehydrateCarried      = 'NCN_RehydrateCarried',
    ArmRehydrate          = 'NCN_ArmRehydrate',
    StopCarrying          = 'NCN_StopCarrying',
    WriteReleaseCarried   = 'NCN_WriteReleaseCarried',
    WriteCarriedSeatUsed  = 'NCN_WriteCarriedSeatUsed',
    ReadScheduledRecord   = 'NCN_ReadScheduledRecord',
    SpawnRegister         = 'NCN_SpawnRegister',
    SpawnClaim            = 'NCN_SpawnClaim',
    SpawnStreamed         = 'NCN_SpawnStreamed',
    ReadSpawnStreamed     = 'NCN_ReadSpawnStreamed',
    SpawnRelease          = 'NCN_SpawnRelease',
    SpawnDeactivate       = 'NCN_SpawnDeactivate',
    SpawnActivate         = 'NCN_SpawnActivate',
    CopyClaim             = 'NCN_CopyClaim',
    CopyStreamed          = 'NCN_CopyStreamed',
    ReadCopyClaim         = 'NCN_ReadCopyClaim',
    CopyForgetClaim       = 'NCN_CopyForgetClaim',
    CopyReleaseLater      = 'NCN_CopyReleaseLater',
    CopyDelete            = 'NCN_CopyDelete',
    CopySummon            = 'NCN_WriteCopySummon',
    CheckCopyPinned       = 'NCN_CheckCopyPinned',
    ReadHowKept           = 'NCN_ReadHowKept',
    CopyRemoveAll         = 'NCN_WriteCopyRemoveAll',
    ReacquireCopies       = 'NCN_WriteReacquireCopies',
    StartReacquireCopies  = 'NCN_StartReacquireCopies',
    NoteFastTravel        = 'NCN_NoteFastTravel',
    NoteLiftArea          = 'NCN_NoteLiftArea',
    ReadLiftRide          = 'NCN_ReadLiftRide',
    WriteLiftRide         = 'NCN_WriteLiftRide',
    WriteLiftRelease      = 'NCN_WriteLiftRelease',
    CopySpawnStep         = 'NCN_CopySpawnStep',
    MakeFollower          = 'NCN_MakeFollower',
    SaveCarriedPlacements = 'NCN_SaveCarriedPlacements',
    HideBody           = 'NCN_HideBody',
    ShowBody           = 'NCN_ShowBody',
    ForgetHiddenBodies = 'NCN_ForgetHiddenBodies',
    CountHiddenBodies  = 'NCN_CountHiddenBodies',
    ReadHiddenBody     = 'NCN_ReadHiddenBody',
    KnowNpc            = 'NCN_KnowNpc',
    SeedKnownNpcs      = 'NCN_SeedKnownNpcs',
    IsNpcKnown         = 'NCN_IsNpcKnown',
    CountKnownNpcs     = 'NCN_CountKnownNpcs',
    NameOf             = 'NCN_NameOf',
    ExistingName       = 'NCN_ExistingName',
    ForgetNames        = 'NCN_ForgetNames',
    CountNames         = 'NCN_CountNames',
    DiscloseName       = 'NCN_DiscloseName',
    IsNameDisclosed    = 'NCN_IsNameDisclosed',
    NoteSpokenName     = 'NCN_NoteSpokenName',
    ReadPublicName     = 'NCN_ReadPublicName',
    ReadWitnessedName  = 'NCN_ReadWitnessedName',
    ReleasePersistedNpc = 'NCN_ReleasePersistedNpc',
    SetNpcBodyState    = 'NCN_SetNpcBodyState',
    -- What we handed somebody: items, and which are equipped (docs/design/npc-inventory.md).
    NpcItemsList       = 'NCN_NpcItemsList',
    NpcItemSet         = 'NCN_NpcItemSet',
    NpcItemRemove      = 'NCN_NpcItemRemove',
    -- Their eddies: a balance keyed on npcId, never an item (docs/design/npc-money.md).
    NpcMoneyGet        = 'NCN_NpcMoneyGet',
    NpcMoneySet        = 'NCN_NpcMoneySet',
    NpcMoneyAdd        = 'NCN_NpcMoneyAdd',
    NpcMoneyClear      = 'NCN_NpcMoneyClear',
    ReadMoney          = 'NCN_ReadMoney',      -- V's wallet or an NPC's (npc-money.md §11)
    WriteMoney         = 'NCN_WriteMoney',     -- eddies moved: add, remove, transfer, toPlayer, toNpc, mintToNpc
    -- V bought their time (docs/design/engagement.md). Verb first.
    OpenEngagement     = 'NCN_OpenEngagement',
    ReadEngagement     = 'NCN_ReadEngagement',
    CloseEngagement    = 'NCN_CloseEngagement',
    SweepEngagements   = 'NCN_SweepEngagements',
    NpcItemsClear      = 'NCN_NpcItemsClear',
    SetNpcAppearance   = 'NCN_SetNpcAppearance',
    PersonaReset   = 'NCN_PersonaReset',
    PartyAdd       = 'NCN_PartyAdd',
    PartyRemove    = 'NCN_PartyRemove',
    PartySetStance = 'NCN_PartySetStance',
    PartySetBody   = 'NCN_PartySetBody',
    PartyIs        = 'NCN_PartyIs',
    PartyCount     = 'NCN_PartyCount',
    PartyList      = 'NCN_PartyList',
    PartyReconcile = 'NCN_PartyReconcile',
    PartyClear     = 'NCN_PartyClear',
    PartyFileWithV = 'NCN_PartyFileWithV',
    PartyBeginWait = 'NCN_PartyBeginWait',
    PartyRestoreWait = 'NCN_PartyRestoreWait',
    PartyEndWait   = 'NCN_PartyEndWait',
    PartyWaitUntil = 'NCN_PartyWaitUntil',
    PartyWaitSpot  = 'NCN_PartyWaitSpot',
    PartyExpiredWaits = 'NCN_PartyExpiredWaits',
    WriteFollowerGodMode = 'NCN_WriteFollowerGodMode',
    WriteRegisterSpawned = 'NCN_WriteRegisterSpawned',
    WriteTransitionGlitch = 'NCN_WriteTransitionGlitch',
    WriteBodyEffect      = 'NCN_WriteBodyEffect',        -- eye glow / hack visuals on a body (npc-eye-vfx.md §11)
    WriteBodyEffectColor = 'NCN_WriteBodyEffectColor',
    WriteBodyEffectStop  = 'NCN_WriteBodyEffectStop',
    ReadBodyEffects      = 'NCN_ReadBodyEffects',
    ReadBodyEffectColor  = 'NCN_ReadBodyEffectColor',
    ReadBodyMeshes       = 'NCN_ReadBodyMeshes',         -- the live body's meshes and rigs (body-marks-native.md)
    WriteMark            = 'NCN_WriteMark',
    DropMark             = 'NCN_DropMark',
    WriteBodyEffectColorReset = 'NCN_WriteBodyEffectColorReset',
    WriteJohnnyFxSlot    = 'NCN_WriteJohnnyFxSlot',      -- Johnny's appear / vanish effect (johnny-apparition.md)
    ReadJohnnyFxSlot     = 'NCN_ReadJohnnyFxSlot',
    WriteUnsummonCopy = 'NCN_WriteUnsummonCopy',
    WriteStudioUse = 'NCN_WriteStudioUse',
    ReadStudioUse  = 'NCN_ReadStudioUse',
    -- The studio and the shoot (docs/design/studio-native.md): the DLL's, Lua holds only callbacks.
    StartStudio        = 'NCN_StartStudio',
    StopStudio         = 'NCN_StopStudio',
    ReadStudio         = 'NCN_ReadStudio',
    WriteStudioPresent = 'NCN_WriteStudioPresent',
    ReadStudioSettled  = 'NCN_ReadStudioSettled',
    WriteStudio        = 'NCN_WriteStudio',
    ReadStudioShot     = 'NCN_ReadStudioShot',
    -- The studio's light: the corridor lamp or the auto rig (docs/design/auto-light-rig.md, rtti/Natives_Lamp.cpp).
    WriteLightRig      = 'NCN_WriteLightRig',
    ReadLightRig       = 'NCN_ReadLightRig',
    StartShoot         = 'NCN_StartShoot',
    ReadShoot          = 'NCN_ReadShoot',
    WriteShoot         = 'NCN_WriteShoot',
    VisionRtt          = 'NCN_VisionRtt',
    PromiseAdd     = 'NCN_PromiseAdd',
    PromisesList   = 'NCN_PromisesList',
    ReadPromises   = 'NCN_ReadPromises',
    StartReachFor  = 'NCN_StartReachFor',
    PhonePlanText  = 'NCN_PhonePlanText',
    PhoneRecordSent  = 'NCN_PhoneRecordSent',
    PhoneReplyReady  = 'NCN_PhoneReplyReady',
    PhoneAbortWait   = 'NCN_PhoneAbortWait',
    PhoneTick        = 'NCN_PhoneTick',
    PhoneReadClaims  = 'NCN_PhoneReadClaims',
    SendText         = 'NCN_SendText',          -- V's threads in the journal: phone/Messenger
    LandTextReply    = 'NCN_LandTextReply',
    WriteTyping      = 'NCN_WriteTyping',
    TakePhotoLanded  = 'NCN_TakePhotoLanded',
    ArmCompose       = 'NCN_ArmCompose',
    CheckTextThread  = 'NCN_CheckTextThread',
    ClaimContact     = 'NCN_ClaimContact',
    ReadContactName  = 'NCN_ReadContactName',
    ReadContactNpcId = 'NCN_ReadContactNpcId',
    ReadNpcContact   = 'NCN_ReadNpcContact',
    ReadClaimedContact = 'NCN_ReadClaimedContact',
    PushPhoneReach   = 'NCN_PushPhoneReach',
    AsleepNow        = 'NCN_AsleepNow',
    DeferToWake      = 'NCN_DeferToWake',
    DeferRing        = 'NCN_DeferRing',
    RestorePhone     = 'NCN_RestorePhone',
    ArmPhone         = 'NCN_ArmPhone',
    TakeComposedText = 'NCN_TakeComposedText',
    TracePhone       = 'NCN_TracePhone',
    VitalsPct      = 'NCN_VitalsPct',
    BodyBind       = 'NCN_BodyBind',
    BodyRebind     = 'NCN_BodyRebind',
    BodyRetire     = 'NCN_BodyRetire',
    BodyForgetRetired = 'NCN_BodyForgetRetired',
    BodyUnbind     = 'NCN_BodyUnbind',
    BodyReset      = 'NCN_BodyReset',
    BodyOf         = 'NCN_BodyOf',
    BodyWhose      = 'NCN_BodyWhose',
    BodyList       = 'NCN_BodyList',
    ReadHeldBody   = 'NCN_ReadHeldBody',   -- the body we hold for a key, and the spot they vacated
    ReadHeldKeys   = 'NCN_ReadHeldKeys',
    OfferScanNames = 'NCN_OfferScanNames',
    ReadScanNamer  = 'NCN_ReadScanNamer',
    NoteLoadState           = 'NCN_NoteLoadState',
    ConfigureSubtitleFilter = 'NCN_ConfigureSubtitleFilter',
    ReadSceneLines          = 'NCN_ReadSceneLines',
    TaskStatus     = 'NCN_TaskStatus',
    TaskProbeScan   = 'NCN_TaskProbeScan',
    TaskProbeResult = 'NCN_TaskProbeResult',
    TaskProbeSoak   = 'NCN_TaskProbeSoak',
    McpCode         = 'NCN_McpCode',
    McpReply        = 'NCN_McpReply',
    McpSetCommands  = 'NCN_McpSetCommands',
    PlayerRep       = 'NCN_PlayerRep',
    PlayerRepRead   = 'NCN_PlayerRepRead',
    PlayerRepStatus = 'NCN_PlayerRepStatus',
    CoverProbe      = 'NCN_CoverProbe',
    CoverStatus     = 'NCN_CoverStatus',
    PrepareCombatListeners = 'NCN_PrepareCombatListeners',
    WatchCombat          = 'NCN_WatchCombat',
    UnwatchCombat        = 'NCN_UnwatchCombat',
    ForgetCombat         = 'NCN_ForgetCombat',
    ReadCombatLog        = 'NCN_ReadCombatLog',
    ReadCombatRows       = 'NCN_ReadCombatRows',
    WriteCombatTarget    = 'NCN_WriteCombatTarget',
    StartFight           = 'NCN_StartFight',
    StopFight            = 'NCN_StopFight',
    ReadFight            = 'NCN_ReadFight',
    ReadAttackGate       = 'NCN_ReadAttackGate',
    StateCan       = 'NCN_StateCan',
    StatePrepare   = 'NCN_StatePrepare',
    StateCommit    = 'NCN_StateCommit',
    StateAbort     = 'NCN_StateAbort',
    StatePop       = 'NCN_StatePop',
    StateSetPhase  = 'NCN_StateSetPhase',
    ReadStateIn    = 'NCN_ReadStateIn',
    StatePatch     = 'NCN_StatePatch',
    StateGet       = 'NCN_StateGet',
    StateSummary   = 'NCN_StateSummary',
    NpcStatus      = 'NCN_NpcStatus',
    StateSetLocation = 'NCN_StateSetLocation',
    StateSetCondition = 'NCN_StateSetCondition',
    StateAll       = 'NCN_StateAll',
    StateClear     = 'NCN_StateClear',
    StateClearAll  = 'NCN_StateClearAll',
    -- Who holds a body for a mover (docs/design/npc-state.md §"Who holds the body").
    ReadHolder     = 'NCN_ReadHolder',
    WriteHold      = 'NCN_WriteHold',
    ClearHolds     = 'NCN_ClearHolds',
    -- Keeping a follower following: tick:follow's doors (docs/design/follow-native.md §4).
    SendFollow          = 'NCN_SendFollow',
    StartNudge          = 'NCN_StartNudge',
    StartUnstick        = 'NCN_StartUnstick',
    WarpBehindV         = 'NCN_WarpBehindV',
    WriteFollowLookAt   = 'NCN_WriteFollowLookAt',
    ReadFollowCmd       = 'NCN_ReadFollowCmd',
    ForgetFollow        = 'NCN_ForgetFollow',
    ForgetFollowAll     = 'NCN_ForgetFollowAll',
    WriteFollowDuplicates = 'NCN_WriteFollowDuplicates',
    ReadFollowProfile   = 'NCN_ReadFollowProfile',
    CheckVFight         = 'NCN_CheckVFight',
    -- Routines: a named group of actions run as one unit (native/src/core/Routines.h). The DLL owns
    -- the cursor and the step clock; Lua owns the bodies. Joined by an npcId.
    RoutineLoad      = 'NCN_RoutineLoad',
    RoutineFire      = 'NCN_RoutineFire',
    RoutineSetLeaves = 'NCN_RoutineSetLeaves',
    RoutineWanted      = 'NCN_RoutineWanted',
    RoutineGuardLeaves = 'NCN_RoutineGuardLeaves',
    RoutineAllLeaves   = 'NCN_RoutineAllLeaves',
    RoutineExplain     = 'NCN_RoutineExplain',
    RoutineReport    = 'NCN_RoutineReport',
    BodyEidOf        = 'NCN_BodyEidOf',
    ReadBodyHere     = 'NCN_ReadBodyHere',
    RoutineEnd       = 'NCN_RoutineEnd',
    RoutineGet       = 'NCN_RoutineGet',
    RoutineAll       = 'NCN_RoutineAll',
    RoutineReset     = 'NCN_RoutineReset',
    -- Intimacy: a paired scene's state (native/src/intimacy/). Scene.lua owns the bodies; these
    -- carry the scene ID and nothing else across.
    IntimacyBegins  = 'NCN_IntimacyBegins',
    IntimacyBegin   = 'NCN_IntimacyBegin',
    IntimacyActors  = 'NCN_IntimacyActors',
    ReadCast        = 'NCN_ReadCast',
    ReadCastSetting = 'NCN_ReadCastSetting',
    WritePenisFlag  = 'NCN_WritePenisFlag',
    WriteLeadRole   = 'NCN_WriteLeadRole',
    ReadBedRole     = 'NCN_ReadBedRole',
    IntimacySetPose = 'NCN_IntimacySetPose',
    ReadIntimacyHud = 'NCN_ReadIntimacyHud',    -- the readout's switch; the tick and the card are the DLL's
    WriteIntimacyHud = 'NCN_WriteIntimacyHud',
    IntimacyGet     = 'NCN_IntimacyGet',
    IntimacyEnd     = 'NCN_IntimacyEnd',
    IntimacyNudge   = 'NCN_IntimacyNudge',
    IntimacyStatus  = 'NCN_IntimacyStatus',
    -- Contact is the DLL's own tick (anim/ContactWatch); these are the probe's and the freeze watch's doors.
    WriteContactProbe = 'NCN_WriteContactProbe',
    ReadContactProbe  = 'NCN_ReadContactProbe',
    ReadContactDots   = 'NCN_ReadContactDots',
    WriteContactAuthoredOnly = 'NCN_WriteContactAuthoredOnly',
    WriteContactTune  = 'NCN_WriteContactTune',
    WriteContactWanted = 'NCN_WriteContactWanted',
    DumpContactTune   = 'NCN_DumpContactTune',
    CalibrateContact  = 'NCN_CalibrateContact',
    WriteStallWatch   = 'NCN_WriteStallWatch',
    ReadStallWatch    = 'NCN_ReadStallWatch',
    WriteStallKick    = 'NCN_WriteStallKick',
    ReadStallKick     = 'NCN_ReadStallKick',
    WriteIntimacyPace = 'NCN_WriteIntimacyPace',
    ReadIntimacyPace  = 'NCN_ReadIntimacyPace',

    -- Body sounds. We ship no audio: a pack is pointed at, never bundled.
    SfxLoadPacks    = 'NCN_SfxLoadPacks',
    SfxWarm         = 'NCN_SfxWarm',
    SfxPlay         = 'NCN_SfxPlay',
    SfxSceneAct     = 'NCN_SfxSceneAct',
    SfxGain         = 'NCN_SfxGain',
    SfxStopAll      = 'NCN_SfxStopAll',
    SfxStatus       = 'NCN_SfxStatus',
    -- The sound-effects door: a sound by name on an entity, owned (sound-effects.md).
    PlaySound       = 'NCN_PlaySound',
    SetSound        = 'NCN_SetSound',
    StopSound       = 'NCN_StopSound',
    StopSoundOwner  = 'NCN_StopSoundOwner',
    ReadSounds      = 'NCN_ReadSounds',
    LocatorLocate   = 'NCN_LocatorLocate',
    LocatorObserve  = 'NCN_LocatorObserve',
    LocatorNotePlace = 'NCN_LocatorNotePlace',
    LocatorObserveMany = 'NCN_LocatorObserveMany',
    LocatorNextSlot    = 'NCN_LocatorNextSlot',
    LocatorTravellers  = 'NCN_LocatorTravellers',
    LocatorCommuters   = 'NCN_LocatorCommuters',
    LocatorSetSchedule = 'NCN_LocatorSetSchedule',
    LocatorStartTravel = 'NCN_LocatorStartTravel',
    LocatorSetAboard   = 'NCN_LocatorSetAboard',
    LocatorSetVehicle  = 'NCN_LocatorSetVehicle',
    LocatorSetWith     = 'NCN_LocatorSetWith',
    NpcHasCar          = 'NCN_NpcHasCar',
    LocatorEndTravel   = 'NCN_LocatorEndTravel',
    LocatorJourney     = 'NCN_LocatorJourney',
    TravelSendTo       = 'NCN_TravelSendTo',
    TravelHome         = 'NCN_TravelHome',
    SendToV            = 'NCN_SendToV',
    ProbeDriveToNode   = 'NCN_ProbeDriveToNode',   -- debug: the game's traffic drives a car of ours to a node
    -- A body of ours goes back to a dot (npc-journey-legs.md step 5b): who we want, who holds a body, the release.
    WriteWanted        = 'NCN_WriteWanted',
    ReadWanted         = 'NCN_ReadWanted',
    ReadWantedKeys     = 'NCN_ReadWantedKeys',
    WriteBodyClaim     = 'NCN_WriteBodyClaim',
    WriteRelease       = 'NCN_WriteRelease',
    ReadReleasing      = 'NCN_ReadReleasing',
    ReadBubbleEdge     = 'NCN_ReadBubbleEdge',
    WriteDetached      = 'NCN_WriteDetached',
    WritePresenceReset = 'NCN_WritePresenceReset',
    LocatorAll      = 'NCN_LocatorAll',
    LocatorForget   = 'NCN_LocatorForget',
    LocatorClear    = 'NCN_LocatorClear',
    LocatorStatus   = 'NCN_LocatorStatus',
    -- The sweep around V (rtti/Natives_LocatorSweep.cpp, tick:locator; was Locator.lua).
    WriteLocatorSweep   = 'NCN_WriteLocatorSweep',
    WriteLocatorScan    = 'NCN_WriteLocatorScan',
    ReadSweptKey        = 'NCN_ReadSweptKey',
    WriteForgetSweptIds = 'NCN_WriteForgetSweptIds',
    ReadBodiesFor       = 'NCN_ReadBodiesFor',
    -- A journey ended, stopped or sent home, announced (rtti/Natives_TravelDoors.cpp; was Locator.lua).
    WriteEndTravel      = 'NCN_WriteEndTravel',
    WriteStopTravel     = 'NCN_WriteStopTravel',
    WriteSendHome       = 'NCN_WriteSendHome',
    -- Told to wait, and a body that streamed out (rtti/Natives_LocatorDoors.cpp; was Locator.lua).
    WriteHoldWaiting    = 'NCN_WriteHoldWaiting',
    WriteBodyDetached   = 'NCN_WriteBodyDetached',
    RoutePath       = 'NCN_RoutePath',
    KerbLane        = 'NCN_KerbLane',
    ReadRoadBarrier = 'NCN_ReadRoadBarrier',
    ClassProps      = 'NCN_ClassProps',
    NodeClassesNear = 'NCN_NodeClassesNear',
    NodesOfClassNear = 'NCN_NodesOfClassNear',
    NodesByRef       = 'NCN_NodesByRef',
    NodeCatalogue    = 'NCN_NodeCatalogue',
    ReadNavTrace     = 'NCN_ReadNavTrace',
    CheckNavStreamed = 'NCN_CheckNavStreamed',
    ReadFloorZ       = 'NCN_ReadFloorZ',
    ReadRoadsNear    = 'NCN_ReadRoadsNear',
    ReadBestRoad     = 'NCN_ReadBestRoad',
    ReadRoadAlong    = 'NCN_ReadRoadAlong',
    ShowNavPath      = 'NCN_ShowNavPath',
    ShowNearestRoad  = 'NCN_ShowNearestRoad',
    ShowRoadsNear    = 'NCN_ShowRoadsNear',
    DropNavMarkers   = 'NCN_DropNavMarkers',
    RouteStatus     = 'NCN_RouteStatus',
    PoiNear         = 'NCN_PoiNear',
    -- WHAT IS THIS PLACE CALLED, and where would this crowd NPC live. Every coordinate that comes
    -- back is on the road network, so RoutePath drives to it and WriteShareAddress pins it without further
    -- work. docs/design/npc-home-and-work.md.
    AddressAt       = 'NCN_AddressAt',
    ReadRoadHeight  = 'NCN_ReadRoadHeight',
    StartOrbitCam   = 'NCN_StartOrbitCam',
    StopOrbitCam    = 'NCN_StopOrbitCam',
    ReadOrbitCam    = 'NCN_ReadOrbitCam',
    StartClipPair   = 'NCN_StartClipPair',
    StopClipPair    = 'NCN_StopClipPair',
    ReadClipPair    = 'NCN_ReadClipPair',
    ReadItp         = 'NCN_ReadItp',
    ReadIntegrations = 'NCN_ReadIntegrations',
    WriteIntegration = 'NCN_WriteIntegration',
    ReadInstallCheck = 'NCN_ReadInstallCheck',
    WritePlayerInDevice = 'NCN_WritePlayerInDevice',
    ReadHostTag       = 'NCN_ReadHostTag',
    SpawnHost         = 'NCN_SpawnHost',
    ReadHostReuse     = 'NCN_ReadHostReuse',
    MoveHost          = 'NCN_MoveHost',
    DropHost          = 'NCN_DropHost',
    ReadHost          = 'NCN_ReadHost',
    ReadHosts         = 'NCN_ReadHosts',
    ReadHostReapable  = 'NCN_ReadHostReapable',
    ReapHost          = 'NCN_ReapHost',
    ReserveHostTag    = 'NCN_ReserveHostTag',
    AbandonHostClaim  = 'NCN_AbandonHostClaim',
    PlayHost          = 'NCN_PlayHost',
    PlayHostWorkspot  = 'NCN_PlayHostWorkspot',
    PlayHostTableau   = 'NCN_PlayHostTableau',
    PlayHostSynced    = 'NCN_PlayHostSynced',
    JumpHostClip      = 'NCN_JumpHostClip',
    JumpHostTableau   = 'NCN_JumpHostTableau',
    ExitWorkspotNow   = 'NCN_ExitWorkspotNow',
    StopHost          = 'NCN_StopHost',
    StopHostSynced    = 'NCN_StopHostSynced',
    ReleaseHostSlot   = 'NCN_ReleaseHostSlot',
    ReadHostSlots     = 'NCN_ReadHostSlots',
    AttachProp        = 'NCN_AttachProp',
    DetachProp        = 'NCN_DetachProp',
    WearOutfit        = 'NCN_WearOutfit',        -- V's clothing items in a body's engine slots, each look by name
    ReadWorn          = 'NCN_ReadWorn',          -- is a slot still spawning its item, and what it holds
    ChangeClothes     = 'NCN_ChangeClothes',     -- one item worn in place of what its slot holds, the row rewritten
    ReadClothesSlots  = 'NCN_ReadClothesSlots',  -- a body's clothes slots, EquipmentEx's its record lists, each read
    TakeOffClothes    = 'NCN_TakeOffClothes',    -- one slot's item off a copy into what it carries, the rows filed
    CheckIsV          = 'NCN_CheckIsV',
    LoadPlacements  = 'NCN_LoadPlacements',
    SavePlacements  = 'NCN_SavePlacements',
    ReadSpotKinds   = 'NCN_ReadSpotKinds',
    ReadSpotKind    = 'NCN_ReadSpotKind',
    ReadSpotKey     = 'NCN_ReadSpotKey',
    ReadPlacement   = 'NCN_ReadPlacement',
    WritePlacement  = 'NCN_WritePlacement',
    ReadActionTags  = 'NCN_ReadActionTags',
    WriteActionTag  = 'NCN_WriteActionTag',
    ReadTaggedActions = 'NCN_ReadTaggedActions',
    ReadChain       = 'NCN_ReadChain',
    WriteChainStep  = 'NCN_WriteChainStep',
    WriteChainHold  = 'NCN_WriteChainHold',
    WriteLearnKind  = 'NCN_WriteLearnKind',
    ReadSceneRoute  = 'NCN_ReadSceneRoute',     -- a path between two scenes of the graph (anim/SceneGraph)
    ReadGroundZ     = 'NCN_ReadGroundZ',
    ReadGroundAnyDeck = 'NCN_ReadGroundAnyDeck',
    CheckPlaced     = 'NCN_CheckPlaced',
    PickHome        = 'NCN_PickHome',
    AddressStatus   = 'NCN_AddressStatus',
    -- SPIKE, deletable: can C++ run the witness scan Lua does today? Reports the RTTI shapes it
    -- finds rather than asserting them. docs/design/events-to-native.md §6 step 0.
    NearbyNpcs      = 'NCN_NearbyNpcs',
    -- A PROMOTED NPC'S SITUATION: class, home, workplace -- read and changed. Same core the web
    -- panel uses. docs/design/npc-situation-editing.md.
    SituationGet     = 'NCN_SituationGet',
    SituationChoices = 'NCN_SituationChoices',
    SituationSet     = 'NCN_SituationSet',
    ConfigGeneration = 'NCN_ConfigGeneration',
    ReadConfigReloadGeneration = 'NCN_ReadConfigReloadGeneration',
    ReadConfig       = 'NCN_ReadConfig',
    ConfigApplied    = 'NCN_ConfigApplied',
    ConfigSet        = 'NCN_ConfigSet',
    ForgetPersistedNpc = 'NCN_ForgetPersistedNpc',
    GraphFactAdd    = 'NCN_GraphFactAdd',
    ReachCircle     = 'NCN_ReachCircle',     -- who this NPC holds a `knows` edge to
    MintPerson      = 'NCN_MintPerson',      -- the person they just named, made on the spot
    TradeCandidates = 'NCN_TradeCandidates', -- the trades, as resolver rows, for the pick off the line
    BodyFor         = 'NCN_BodyFor',         -- the body a made person would wear (record + look)
    GetGraphFacts   = 'NCN_GetGraphFacts',
    SetFamiliarity  = 'NCN_SetFamiliarity',
    SweepForgotten  = 'NCN_SweepForgotten',
    AmbientInfo     = 'NCN_AmbientInfo',
    SetAmbientFidelity = 'NCN_SetAmbientFidelity',
    GetFamiliarity  = 'NCN_GetFamiliarity',
    ResolveMention  = 'NCN_ResolveMention',
    SetSentiment    = 'NCN_SetSentiment',
    SetRomance      = 'NCN_SetRomance',
    GetRelationship = 'NCN_GetRelationship',
    Relationship    = 'NCN_Relationship',
    EndConversation = 'NCN_EndConversation',
    EvaluateStory   = 'NCN_EvaluateStory',
    ExplainStory    = 'NCN_ExplainStory',
    StoryFacts      = 'NCN_StoryFacts',
    LogStorySnapshot = 'NCN_LogStorySnapshot',
    ReadQuestFact   = 'NCN_ReadQuestFact',
    ReadSceneFacts  = 'NCN_ReadSceneFacts',
    StartMindDump   = 'NCN_StartMindDump',
    ReadStoryGate   = 'NCN_ReadStoryGate',
    GetTokenStats   = 'NCN_GetTokenStats',
    ReadProfile     = 'NCN_ReadProfile',
    TakeHookFrame   = 'NCN_TakeHookFrame',
    SleepPeek       = 'NCN_SleepPeek',
    SleepSceneBreak = 'NCN_SleepSceneBreak',
    SleepProbe      = 'NCN_SleepProbe',
    SettleDay       = 'NCN_SettleDay',
    WriteTimeSkip   = 'NCN_WriteTimeSkip',   -- our narrative cut (narrative-timeskip.md)
    ReadTimeSkip    = 'NCN_ReadTimeSkip',
    PushLuaPerf     = 'NCN_PushLuaPerf',
    WriteFrameStrip = 'NCN_WriteFrameStrip',
    ReadFrameStrip  = 'NCN_ReadFrameStrip',
    WriteLuaSpan    = 'NCN_WriteLuaSpan',
    ReadMicros      = 'NCN_ReadMicros',
    ReadTargetFacts = 'NCN_ReadTargetFacts',
    HasLineOfSight  = 'NCN_HasLineOfSight',
    ReadLocation    = 'NCN_ReadLocation',
    ReadWhere       = 'NCN_ReadWhere',    -- Place.Where, decided natively (where-native.md)
    ReadSpeakerPlace = 'NCN_ReadSpeakerPlace',   -- where the speaker is beside V (context-build-native.md §12)
    BuildContext         = 'NCN_BuildContext',          -- the in-person context build (context-build-native.md §13)
    BuildPhoneContext    = 'NCN_BuildPhoneContext',     -- ...an SMS or a call's (step 4)
    BuildCarrierContext  = 'NCN_BuildCarrierContext',   -- ...a carrier voice's (step 4)
    StartContextBuild    = 'NCN_StartContextBuild',     -- the in-person build over six frames (§13.8)
    TakeBuiltContext     = 'NCN_TakeBuiltContext',      -- ...and the ctx it built, taken once
    ReadHireFacts        = 'NCN_ReadHireFacts',         -- what V's payment buys: the trade and its rate
    ReadActionWorld      = 'NCN_ReadActionWorld',       -- what the action filter gates on, for the Anim panel
    ReadHome        = 'NCN_ReadHome',     -- is V home, on ReadWhere's latch
    ReadNamedPinAt  = 'NCN_ReadNamedPinAt',   -- the nearest named map pin to any point (place-native.md P2)
    ProbeWhere      = 'NCN_ProbeWhere',       -- every location source graded, a verdict (place-native.md §4)
    WriteMappinNames = 'NCN_WriteMappinNames', -- every named map pin into data/mappin_names.json
    ReadActivity    = 'NCN_ReadActivity',       -- NCN.ActivityOf, decided natively (activity-native.md)
    ReadPlayerLook  = 'NCN_ReadPlayerLook',     -- what an NPC sees of V, the clothes included
    ShowPlayerLook  = 'NCN_ShowPlayerLook',     -- the Probes panel's "read V": the report and the slots behind it
    ReadRegionAt    = 'NCN_ReadRegionAt',       -- what a point is INSIDE: the most specific region box (was world/Regions)
    ReadRegionStatus = 'NCN_ReadRegionStatus',  -- is the region index loaded, and how many boxes
    ReadSpotFree     = 'NCN_ReadSpotFree',      -- is anybody of ours on this spot, or has it been claimed
    WriteSpotClaim   = 'NCN_WriteSpotClaim',    -- a body is about to be created here
    WriteSpotRelease = 'NCN_WriteSpotRelease',  -- give a claimed spot back early
    ReadSpotCensus   = 'NCN_ReadSpotCensus',    -- how many of our bodies the spot census sees, how many claims
    ReadSpotNearest  = 'NCN_ReadSpotNearest',   -- our nearest body to a point, flat
    StartAnimDouble  = 'NCN_StartAnimDouble',   -- V's stand-in for a paired animation (was anim/AnimDouble.lua)
    StopAnimDouble   = 'NCN_StopAnimDouble',    -- show V, release and delete the stand-in
    ReadAnimDouble   = 'NCN_ReadAnimDouble',    -- is the stand-in up in this world
    ReadAvailableActions = 'NCN_ReadAvailableActions',   -- what can be done here (was AnimLibrary.AvailableActions)
    ReadPosePicking      = 'NCN_ReadPosePicking',        -- the mid-scene pose switch (was AnimLibrary's flag)
    WritePosePicking     = 'NCN_WritePosePicking',
    ReadAnimWithheld     = 'NCN_ReadAnimWithheld',       -- why a pose may not play: pack off, adult content off
    CheckAnimModPresent  = 'NCN_CheckAnimModPresent',    -- is the mod a pose requires loaded
    WriteAnimPackOff     = 'NCN_WriteAnimPackOff',       -- a pose pack off / back on, this session
    LoadActionMenu       = 'NCN_LoadActionMenu',         -- re-read the manifest for the menu
    LoadPlacedSpots      = 'NCN_LoadPlacedSpots',        -- re-read data/ncn_spots.json
    ReadPlacedSpots      = 'NCN_ReadPlacedSpots',        -- every placed spot, file order
    ReadPlacedSpotFor    = 'NCN_ReadPlacedSpotFor',      -- the nearest placed spot for an action
    WritePlacedSpot      = 'NCN_WritePlacedSpot',        -- move one placed spot (memory until saved)
    SavePlacedSpots      = 'NCN_SavePlacedSpots',        -- write data/ncn_spots.json
    WritePose       = 'NCN_WritePose',          -- which of our poses a body is in, and what it took on (anim/PoseRegistry)
    ReadPose        = 'NCN_ReadPose',
    DropPose        = 'NCN_DropPose',
    CheckPoseHost   = 'NCN_CheckPoseHost',      -- is a solo pose host still somebody's
    UndoPose        = 'NCN_UndoPose',           -- take a pose down: row, prop, effects, redress, look-at
    SpawnPoseFx     = 'NCN_SpawnPoseFx',        -- a pose's world effects through the FxSystem (anim/PoseFx)
    StopPoseFx      = 'NCN_StopPoseFx',
    StopFx          = 'NCN_StopFx',
    StartPose       = 'NCN_StartPose',          -- one body's pose, from the request to the run (anim/PosePerform)
    StopPose        = 'NCN_StopPose',
    RefacePose      = 'NCN_RefacePose',
    ForgetPoseBody  = 'NCN_ForgetPoseBody',
    WriteServiceBody = 'NCN_WriteServiceBody',
    CheckHostOwned  = 'NCN_CheckHostOwned',
    ReadPlaying     = 'NCN_ReadPlaying',
    WriteTune       = 'NCN_WriteTune',
    ReadTune        = 'NCN_ReadTune',
    ClearTune       = 'NCN_ClearTune',
    ReadLastFurniture = 'NCN_ReadLastFurniture',
    ReadAnimActor   = 'NCN_ReadAnimActor',
    ReadHostTransform = 'NCN_ReadHostTransform',
    ReadAuthoringSpots = 'NCN_ReadAuthoringSpots',
    ReadActionRows  = 'NCN_ReadActionRows',     -- the manifest's rows: the DLL is the one parser
    ReadPoseLabel   = 'NCN_ReadPoseLabel',
    ReadWorkspotMatch = 'NCN_ReadWorkspotMatch',
    CheckBodyFree   = 'NCN_CheckBodyFree',      -- may a scene have this body (intimacy/Consent)
    CheckConsent    = 'NCN_CheckConsent',
    StartScenePlay  = 'NCN_StartScenePlay',     -- a paired scene from the entry to the release (anim/ScenePlay)
    StopScenePlay   = 'NCN_StopScenePlay',
    ReadScenePlay   = 'NCN_ReadScenePlay',
    PlayGlitch      = 'NCN_PlayGlitch',
    CheckSceneBegin = 'NCN_CheckSceneBegin',    -- the paired-scene record (anim/SceneRegistry); anim/Scene.lua is its door
    BeginScene      = 'NCN_BeginScene',
    ReadScene       = 'NCN_ReadScene',
    CheckSceneWithV = 'NCN_CheckSceneWithV',
    ReadSceneById   = 'NCN_ReadSceneById',
    ReadScenes      = 'NCN_ReadScenes',
    ReadSceneCount  = 'NCN_ReadSceneCount',
    WriteScene      = 'NCN_WriteScene',
    ClaimSceneNews  = 'NCN_ClaimSceneNews',
    EndScene        = 'NCN_EndScene',
    ClearScenes     = 'NCN_ClearScenes',
    ReadDeadScenes  = 'NCN_ReadDeadScenes',
    ReadPoseSpot    = 'NCN_ReadPoseSpot',       -- where an action happens: placed, NIF marker, AI spot
    ReadGender      = 'NCN_ReadGender',
    ReadGuard       = 'NCN_ReadGuard',    -- the state gate's guard off a body: downed | combat | ''
    ReadCondition   = 'NCN_ReadCondition',   -- what was done to a body: the five terms and their verdicts
    -- Somebody on the ground (combat/Downed, rtti/Natives_Downed.cpp; was npc/Downed.lua).
    ReadDowned       = 'NCN_ReadDowned',
    CheckRecover     = 'NCN_CheckRecover',
    WriteDown        = 'NCN_WriteDown',
    WriteStandUp     = 'NCN_WriteStandUp',
    WriteLootable    = 'NCN_WriteLootable',
    ReadDownConfig   = 'NCN_ReadDownConfig',
    WriteAutoRecover = 'NCN_WriteAutoRecover',
    -- How close a follower stands (companion/Spacing, rtti/Natives_Spacing.cpp; was npc/Spacing.lua).
    ReadSpacing       = 'NCN_ReadSpacing',
    ReadSpacingTable  = 'NCN_ReadSpacingTable',
    WriteSpacingForce = 'NCN_WriteSpacingForce',
    WriteSpacingConfig = 'NCN_WriteSpacingConfig',
    -- The panel's FEATURES switches without a host rebuild (core/Features, rtti/Natives_Features.cpp).
    WriteFeatures      = 'NCN_WriteFeatures',
    -- A conversation's hold on its followers (conversation/Stance, rtti/Natives_Stance.cpp; was npc/StanceDriver.lua).
    WriteStanceGroup  = 'NCN_WriteStanceGroup',
    DropStanceGroup   = 'NCN_DropStanceGroup',
    ClearStance       = 'NCN_ClearStance',
    CheckStanceHolds  = 'NCN_CheckStanceHolds',
    ReadStance        = 'NCN_ReadStance',
    -- A follower at V's shoulder (companion/MoveBeside, rtti/Natives_MoveBeside.cpp): the readout, the overlay.
    ReadMoveBeside     = 'NCN_ReadMoveBeside',
    WriteMoveBesideHud = 'NCN_WriteMoveBesideHud',
    StartBesideRig     = 'NCN_StartBesideRig',   -- the test rig: a ghost leader in V's place (move-beside.md §11a)
    StopBesideRig      = 'NCN_StopBesideRig',
    -- A body's posture want, made by tick:crouch (companion/Crouch, rtti/Natives_Crouch.cpp): crouch | stand | auto.
    WriteCrouch        = 'NCN_WriteCrouch',
    -- The in-game chat box (phone/InputBox, rtti/Natives_InputBox.cpp over NCNInput.reds; was phone/NCNInput.lua).
    OpenInputBox      = 'NCN_OpenInputBox',
    PollInputBox      = 'NCN_PollInputBox',
    SubmitInputBox    = 'NCN_SubmitInputBox',
    CloseInputBox     = 'NCN_CloseInputBox',
    ResetInputBox     = 'NCN_ResetInputBox',
    UnstickInputBox   = 'NCN_UnstickInputBox',
    ReadInputBox      = 'NCN_ReadInputBox',
    CheckInputBoxOpen = 'NCN_CheckInputBoxOpen',
    WriteInputBoxPos  = 'NCN_WriteInputBoxPos',
    WriteInputBoxSize = 'NCN_WriteInputBoxSize',
    WriteInputBoxPause = 'NCN_WriteInputBoxPause',
    -- The dot over who would answer V (conversation/TargetDot, rtti/Natives_TargetDot.cpp over NCNTargetDot.reds).
    WriteTargetDotHold = 'NCN_WriteTargetDotHold',
    ReadTargetDot      = 'NCN_ReadTargetDot',
    -- The NPC inventory screen (phone/InvScreen, rtti/Natives_InvScreen.cpp over NCNInventoryScreen.reds; was
    -- phone/InventoryScreen.lua). Its rows and clicks are reds -> DLL; only the hub's open and the teardown are here.
    OpenInvScreen     = 'NCN_OpenInvScreen',
    ResetInvScreen    = 'NCN_ResetInvScreen',
    CheckInvScreenEnabled = 'NCN_CheckInvScreenEnabled',
    -- The yes/no card put to V (phone/YesNoCard, rtti/Natives_YesNoCard.cpp; was phone/NCNMoneyPrompt.lua).
    OpenPrompt        = 'NCN_OpenPrompt',
    PollPrompt        = 'NCN_PollPrompt',
    AnswerPrompt      = 'NCN_AnswerPrompt',
    ClosePrompt       = 'NCN_ClosePrompt',
    ResetPrompt       = 'NCN_ResetPrompt',
    CheckPromptOpen   = 'NCN_CheckPromptOpen',
    ReadPrompt        = 'NCN_ReadPrompt',
    WritePromptPos    = 'NCN_WritePromptPos',
    -- The game's HUD progress bar (phone/HudBar, rtti/Natives_HudBar.cpp; was phone/ProgressBar.lua).
    RunBar            = 'NCN_RunBar',
    PollBar           = 'NCN_PollBar',
    CancelBar         = 'NCN_CancelBar',
    AbandonBar        = 'NCN_AbandonBar',
    ReadBar           = 'NCN_ReadBar',
    -- The news desk (news/NewsDesk, rtti/Natives_News.cpp; news-service.md).
    ReadNews          = 'NCN_ReadNews',
    StartNewsBreak    = 'NCN_StartNewsBreak',
    StartJobStory     = 'NCN_StartJobStory',
    WriteNewsOdds     = 'NCN_WriteNewsOdds',
    NotePaused        = 'NCN_NotePaused',
    -- What changed since the last turn (event/Signals, rtti/Natives_Signals.cpp; was turn/Signals.lua).
    CollectSignals    = 'NCN_CollectSignals',
    ResetSignals      = 'NCN_ResetSignals',
    ProbeSignals      = 'NCN_ProbeSignals',
    -- NPC-to-NPC exchanges (conversation/Exchange, rtti/Natives_Exchange.cpp; was turn/Reply.lua + Transport.lua).
    OpenExchange         = 'NCN_OpenExchange',
    OpenExchangeFrom     = 'NCN_OpenExchangeFrom',
    NoteExchangeBeat     = 'NCN_NoteExchangeBeat',
    NoteExchangeDone     = 'NCN_NoteExchangeDone',
    NoteExchangeAction   = 'NCN_NoteExchangeAction',
    NoteExchangeAudio    = 'NCN_NoteExchangeAudio',
    NoteExchangeSpoken   = 'NCN_NoteExchangeSpoken',
    InterruptExchange    = 'NCN_InterruptExchange',
    CloseExchange        = 'NCN_CloseExchange',
    TickExchange         = 'NCN_TickExchange',
    ClearExchanges       = 'NCN_ClearExchanges',
    WriteExchangeCap     = 'NCN_WriteExchangeCap',
    ReadExchange         = 'NCN_ReadExchange',
    CheckInExchange      = 'NCN_CheckInExchange',
    ReadExchangeClosed   = 'NCN_ReadExchangeClosed',
    ReadExchangeScope    = 'NCN_ReadExchangeScope',
    ReadExchangeBody     = 'NCN_ReadExchangeBody',
    ReadExchangePartners = 'NCN_ReadExchangePartners',
    ReadRegister   = 'NCN_ReadRegister',    -- how a body sounds, for the prompt
    ResolveLeaves   = 'NCN_ResolveLeaves',   -- condition leaves about one body, stored nowhere
    ReadEnemy       = 'NCN_ReadEnemy',
    ReadSeats       = 'NCN_ReadSeats',
    ReadOurCars     = 'NCN_ReadOurCars',
    ReadOwnedIds    = 'NCN_ReadOwnedIds',
    ReadOwnedBodies = 'NCN_ReadOwnedBodies',
    ReadOwnedTag    = 'NCN_ReadOwnedTag',
    ReadOwnedPopulated = 'NCN_ReadOwnedPopulated',
    DropOwned       = 'NCN_DropOwned',
    DropOwnedOne    = 'NCN_DropOwnedOne',
    WriteMarker     = 'NCN_WriteMarker',
    MoveMarker      = 'NCN_MoveMarker',
    DropMarker      = 'NCN_DropMarker',
    DropMarkerKind  = 'NCN_DropMarkerKind',
    DropMarkers     = 'NCN_DropMarkers',
    ReadMarkers     = 'NCN_ReadMarkers',
    -- An NPC pins where they are, live or work (world/PinShare, rtti/Natives_PinShare.cpp; was phone/MapPin.lua).
    WriteSharePin     = 'NCN_WriteSharePin',
    WriteShareAddress = 'NCN_WriteShareAddress',
    DropPersonPins    = 'NCN_DropPersonPins',
    ReadPersonPins    = 'NCN_ReadPersonPins',
    SendMove          = 'NCN_SendMove',
    SendTeleport      = 'NCN_SendTeleport',
    SendHold          = 'NCN_SendHold',
    SendHoldAt        = 'NCN_SendHoldAt',
    CancelCommand     = 'NCN_CancelCommand',
    ReadCommand       = 'NCN_ReadCommand',
    ReadLiveCommand   = 'NCN_ReadLiveCommand',
    WritePosture      = 'NCN_WritePosture',
    WriteCalm         = 'NCN_WriteCalm',
    CheckPath         = 'NCN_CheckPath',
    SnapToNavmesh     = 'NCN_SnapToNavmesh',
    ReadPolicy        = 'NCN_ReadPolicy',
    StartBodyTurn     = 'NCN_StartBodyTurn',
    ReadBodyTurn      = 'NCN_ReadBodyTurn',
    WriteBodyTurn     = 'NCN_WriteBodyTurn',
    WriteStepDistance = 'NCN_WriteStepDistance',
    ReadStepDistance  = 'NCN_ReadStepDistance',
    WriteMoveTrace    = 'NCN_WriteMoveTrace',
    ShowHudMessage    = 'NCN_ShowHudMessage',
    ClearHudMessage   = 'NCN_ClearHudMessage',
    ShowOverhead      = 'NCN_ShowOverhead',
    HideOverhead      = 'NCN_HideOverhead',
    ClearOverheads    = 'NCN_ClearOverheads',
    ReadOverheads     = 'NCN_ReadOverheads',
    QueueCaption        = 'NCN_QueueCaption',
    ChangeCaptionScope  = 'NCN_ChangeCaptionScope',
    ClearCaptions       = 'NCN_ClearCaptions',
    DropQueuedCaptions  = 'NCN_DropQueuedCaptions',
    CheckCaptionsActive = 'NCN_CheckCaptionsActive',
    ShowStatus          = 'NCN_ShowStatus',
    HideStatus          = 'NCN_HideStatus',
    CheckStatusUp       = 'NCN_CheckStatusUp',
    ShowPlayerLine      = 'NCN_ShowPlayerLine',
    WritePlayerEcho     = 'NCN_WritePlayerEcho',
    ReadPlayerEcho      = 'NCN_ReadPlayerEcho',
    PickCaptionSink     = 'NCN_PickCaptionSink',
    ReadCaptions        = 'NCN_ReadCaptions',
    ReadMoveTrace     = 'NCN_ReadMoveTrace',
    ReadUnattended  = 'NCN_ReadUnattended',
    NearbyVehicles  = 'NCN_NearbyVehicles',
    ReadVehicleCount = 'NCN_ReadVehicleCount',
    ReadContentLock = 'NCN_ReadContentLock',
    ReadPolice      = 'NCN_ReadPolice',
    WritePoliceTakeover = 'NCN_WritePoliceTakeover',
    ReadMotion      = 'NCN_ReadMotion',
    ReadArchetype   = 'NCN_ReadArchetype',
    ReadNpcId       = 'NCN_ReadNpcId',
    NoteArrival     = 'NCN_NoteArrival',   -- an arrival spawned this body: it may greet (npc-greetings.md §4)
    ReadNameFacts   = 'NCN_ReadNameFacts',
    ReadBodyKind    = 'NCN_ReadBodyKind',
    ReadTrackedQuest = 'NCN_ReadTrackedQuest',
    ReadNearbyObjects = 'NCN_ReadNearbyObjects',
    ReadWorkspotNodes = 'NCN_ReadWorkspotNodes',
    ReadVendorStock   = 'NCN_ReadVendorStock',
    FileFace        = 'NCN_FileFace',
    VectorBuild     = 'NCN_VectorBuild',
    VectorSearch    = 'NCN_VectorSearch',
    GraphFactDelete = 'NCN_GraphFactDelete',
    ClearFacial     = 'NCN_ClearFacial',
    SetWrinklesEnabled = 'NCN_SetWrinklesEnabled',
    SetFacialTrace  = 'NCN_SetFacialTrace',
    ForceWrinkles   = 'NCN_ForceWrinkles',
    ForceWrinkleAt  = 'NCN_ForceWrinkleAt',
    SetWrinkleGain  = 'NCN_SetWrinkleGain',
}

local _nat = {}  -- resolved native callables, keyed by short name

-- Resolve any not-yet-found natives via the Game proxy. Safe to call repeatedly;
-- RTTI may register a moment after onInit, and Game[full] is pcall-guarded so a
-- missing function never throws into the frame.
local function checkNatives()
    for short, full in pairs(NATIVE_NAMES) do
        if _nat[short] == nil then
            local ok, fn = pcall(function() return Game[full] end)
            if ok and fn ~= nil then _nat[short] = fn end
        end
    end
    return _nat.StartTurn ~= nil
end

local NCN = {}

-- IN-GAME seconds since campaign start, for every native that takes a `gameTime`, so no call site has to
-- remember to ask -- and 0 is the agreed "unknown", never the epoch, on both sides of the boundary.
local function gameNow() return NCN.GameSeconds() end

-- Returns false and emits a single warning if the native DLL is absent.
-- The HUD warning is deferred until after onInit, when the HUD is up.
local function guard()
    if _nativesPresent then return true end
    -- The DLL's RTTI may register a moment after onInit; keep retrying so the bridge
    -- self-heals once the natives appear (the debug menu polls GetStatus, driving this).
    if checkNatives() then
        _nativesPresent = true
        print('[NightCityNet] NCN_* natives resolved (via Game proxy).')
        return true
    end
    if not _nativeWarnSent then
        _nativeWarnSent = true
        print('[NightCityNet] WARNING: NCN_* native functions not found. ' ..
              'Is NightCityNet.dll loaded? Calls will be no-ops until reloaded.')
    end
    return false
end

-- Readiness probe for the debug overlay (CET has no _G to test bare globals).
function NCN.Ready() return _nativesPresent end

-- MAY WE WRITE SOMETHING DOWN FOREVER? Ask this -- never Ready() -- before anything that outlives
-- the moment: promotion, persona synthesis, a co-save column. Ready() only says the symbols
-- resolved; the brain behind them can take ~64s more, and a durable write in that window keeps its
-- blanks for the life of the save. Latches: once it answers it cannot stop.
local _brainReady = false
function NCN.BrainReady()
    if _brainReady then return true end
    if not _nativesPresent or _nat.ArchetypeStatus == nil then return false end
    -- The archetype catalog is the proxy: it is the last thing ModHost loads. '' = could not ask.
    local ok, s = pcall(_nat.ArchetypeStatus)
    if not ok or type(s) ~= 'string' or s == '' or s:find('NOT LOADED', 1, true) then return false end
    _brainReady = true
    return true
end

-- Configure: (re)build the brain from the config as the DLL reads it (NCN.ReadConfig's merge) → Bool
function NCN.Configure()
    if not guard() then return false end
    local ok, result = pcall(_nat.Configure)
    if not ok then
        print('[NightCityNet] NCN.Configure error: ' .. tostring(result))
        return false
    end
    return result == true
end

-- StartTurn: contextJson (String), requestId (Uint64), faceBody → Bool
-- `faceBody`: the in-person turn's own body, which starts looking at V. nil for a phone, text or beat
-- turn -- nobody in the room is being spoken to (aim-native.md §2a.1).
function NCN.StartTurn(contextJson, requestId, faceBody)
    if not guard() then return false end

    -- The body is how the brain finds what this person said and overheard before the turn.
    local bodyEid = IsDefined(faceBody) and eidMod().Of(faceBody) or ''
    local ok, result = pcall(_nat.StartTurn, contextJson, requestId, bodyEid)
    if not ok then
        print('[NightCityNet] NCN.StartTurn error: ' .. tostring(result))
        return false
    end
    -- Being talked to turns a bare spawn round: it has no reaction AI of its own (native, world/Attention).
    if result == true and IsDefined(faceBody) then
        local okG, why = NCN.StartGaze(bodyEid)
        require('Log').Trace(('[NCN][gaze] %s glance cycle %s -- %s')
                             :format(bodyEid, okG and 'begins' or 'refused', tostring(why)))
    end
    return result == true
end

-- PushUserText: requestId (Uint64), text (String) → Bool. The DLL keeps V's words per turn for whoever needs them
-- (the selfie's `asked`), so nothing here memos them.
function NCN.PushUserText(requestId, text)
    if not guard() then return false end
    local ok, result = pcall(_nat.PushUserText, requestId, text)
    if not ok then
        print('[NightCityNet] NCN.PushUserText error: ' .. tostring(result))
        return false
    end
    return result == true
end

-- Push-to-talk: requestId (Uint64) → Bool. The transcript arrives as a `transcript` event.
-- (false, 'missing') on an old DLL, so a stale build never reads as "the brain refused". Spelled
-- out three times, not looped: check_native_arity.py only sees `pcall(_nat.X, ...)`.
function NCN.BeginListen(requestId)
    if not guard() then return false end
    if _nat.BeginListen == nil then return false, 'missing' end
    local ok, result = pcall(_nat.BeginListen, requestId)
    if not ok then print('[NightCityNet] NCN.BeginListen error: ' .. tostring(result)) return false end
    return result == true
end

function NCN.EndListen(requestId)
    if not guard() then return false end
    if _nat.EndListen == nil then return false, 'missing' end
    local ok, result = pcall(_nat.EndListen, requestId)
    if not ok then print('[NightCityNet] NCN.EndListen error: ' .. tostring(result)) return false end
    return result == true
end

-- V talking through a vanilla dialogue menu (voice-picks-vanilla-choice.md §5). 'no menu' = none is up: the press is
-- an ordinary turn's. The pick lands as a `choice` event.
--- ReadChoiceMenu() -> {hub, speaker, rows[{row, caption, type, part, opt, pickable}]} | nil, why.
function NCN.ReadChoiceMenu()
    if not guard() then return nil, 'natives not ready' end
    if _nat.ReadChoiceMenu == nil then return nil, 'missing' end
    local ok, raw = pcall(_nat.ReadChoiceMenu)
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, tostring(raw or ''))
    if not okd or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    if t.error ~= nil then return nil, tostring(t.error) end
    return t
end

--- StartChoiceListen(requestId) -> true | false, why: the mic opens over the menu; release it with EndListen.
function NCN.StartChoiceListen(requestId)
    if not guard() then return false, 'natives not ready' end
    if _nat.StartChoiceListen == nil then return false, 'missing' end
    local ok, why = pcall(_nat.StartChoiceListen, requestId)
    if not ok then return false, 'call threw: ' .. tostring(why) end
    if why ~= '' then return false, tostring(why) end
    return true
end

--- StartChoiceText(requestId, text) -> true | false, why: a typed line against the menu shown now.
function NCN.StartChoiceText(requestId, text)
    if not guard() then return false, 'natives not ready' end
    if _nat.StartChoiceText == nil then return false, 'missing' end
    local ok, why = pcall(_nat.StartChoiceText, requestId, tostring(text or ''))
    if not ok then return false, 'call threw: ' .. tostring(why) end
    if why ~= '' then return false, tostring(why) end
    return true
end

function NCN.CancelListen(requestId)
    if not guard() then return false end
    if _nat.CancelListen == nil then return false, 'missing' end
    local ok, result = pcall(_nat.CancelListen, requestId)
    if not ok then print('[NightCityNet] NCN.CancelListen error: ' .. tostring(result)) return false end
    return result == true
end

-- ReadWindowFocus: () -> (focused, known). Unknown on an old DLL or a failed call -- never "unfocused".
function NCN.ReadWindowFocus()
    if not guard() or _nat.ReadWindowFocus == nil then return nil, false end
    local ok, result = pcall(_nat.ReadWindowFocus)
    if not ok then print('[NightCityNet] NCN.ReadWindowFocus error: ' .. tostring(result)) return nil, false end
    return result == true, true
end

-- StopVoice: () → cut the playing voice and drop the queue behind it.
-- NOT the same as CancelTurn, which only reaches a turn still live in the brain's request table --
-- so it cannot stop a line that is still PLAYING from a turn that already finished. Hanging up mid
-- sentence is exactly that case.
function NCN.StopVoice()
    if not guard() then return false end
    local ok, err = pcall(_nat.StopVoice)
    if not ok then
        print('[NightCityNet] NCN.StopVoice error: ' .. tostring(err))
        return false
    end
    return true
end

-- StopVoiceFor: (npcId) → cut ONE speaker and leave every other voice alone.
-- More than one NPC can be sounding at once, so the unscoped form above silences the street:
-- hang up on Panam and the vendor two metres away stops mid-sentence. An empty/nil npcId falls
-- back to the global form rather than doing nothing.
-- TestVoiceOverlap: (npcIds) → play ONE existing clip as several speakers at once.
-- Five voice slots only do anything when two NPCs talk at the same moment, which ordinary play
-- almost never produces on demand. This forces it. Returns a one-line summary.
function NCN.TestVoiceOverlap(npcIds)
    if not guard() then return '' end
    if _nat.TestVoiceOverlap == nil then return 'native missing (old DLL)' end
    local ok, res = pcall(_nat.TestVoiceOverlap, tostring(npcIds or ''))
    return (ok and res) or 'error'
end

-- PlayTestClip: (npcId) → the newest synthesized line, once, as that speaker. Returns the clip name
-- or why nothing played. The spatial-audio orbit test's source (debug/AudioOrbit.lua).
function NCN.PlayTestClip(npcId)
    if not guard() then return 'DLL not loaded' end
    if _nat.PlayTestClip == nil then return 'native missing (old DLL)' end
    local ok, res = pcall(_nat.PlayTestClip, tostring(npcId or ''))
    if not ok then return 'error: ' .. tostring(res) end
    return tostring(res)
end

-- SetSpeakerPlace: where one speaker is, whole -- feet {x,y,z}, head {x,y,z} or nil, dir {x,y,z} or
-- nil (omni). Replaces everything each call. The facial tick does this natively for bodies; this is
-- for a source with none.
function NCN.SetSpeakerPlace(npcId, feet, head, dir)
    if not guard() then return false end
    if _nat.SetSpeakerPlace == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' or type(feet) ~= 'table' then return false end
    local function n(v) return tonumber(v) or 0.0 end
    local ok = pcall(_nat.SetSpeakerPlace, npcId, n(feet.x), n(feet.y), n(feet.z),
                     head ~= nil, n(head and head.x), n(head and head.y), n(head and head.z),
                     dir ~= nil, n(dir and dir.x), n(dir and dir.y), n(dir and dir.z))
    return ok
end

-- SetVoiceCone: (on, innerDeg, outerDeg, outerGain) -- the facing cone, live. on=false is the A/B.
function NCN.SetVoiceCone(on, innerDeg, outerDeg, outerGain)
    if not guard() then return false end
    if _nat.SetVoiceCone == nil then return false end
    local ok = pcall(_nat.SetVoiceCone, on == true, tonumber(innerDeg) or 120.0,
                     tonumber(outerDeg) or 300.0, tonumber(outerGain) or 0.5)
    return ok
end

-- ReadVoiceCone: -> { on, inner, outer, gain }, or nil when the DLL cannot say.
function NCN.ReadVoiceCone()
    if not guard() then return nil end
    if _nat.ReadVoiceCone == nil then return nil end
    local ok, res = pcall(_nat.ReadVoiceCone)
    if not ok or type(res) ~= 'string' or res == '' then return nil end
    local on, inner, outer, gain = res:match('^(%d),([^,]+),([^,]+),([^,]+)$')
    if not on then return nil end
    return { on = on == '1', inner = tonumber(inner), outer = tonumber(outer), gain = tonumber(gain) }
end

-- The proximity scan from C++. Bodies.Nearby is built ON this now -- there is no Lua derivation left
-- to compare it against (scan-facts-to-native.md §6.2a). Returns the raw JSON string; '' is "no
-- answer", which the caller must not read as an empty street.
--
-- EVERY ARGUMENT IS COERCED HERE, and that is not tidiness. A native call carrying a nil does not
-- truncate, it FAILS, and the wrapper layer reports that as "native missing" -- indistinguishable
-- from a stale DLL (AGENTS: the sixth place). Seven declared, seven sent, never six.
function NCN.NearbyNpcs(radius, maxCount, ax, ay, az, excludeEid, los, seeHidden)
    if not guard() then return '' end
    if _nat.NearbyNpcs == nil then return '' end
    local ok, res = pcall(_nat.NearbyNpcs,
                          tonumber(radius) or 25.0, math.floor(tonumber(maxCount) or 8),
                          tonumber(ax) or 0.0, tonumber(ay) or 0.0, tonumber(az) or 0.0,
                          tostring(excludeEid or ''), los ~= false, tostring(seeHidden or ''))
    if not ok then
        -- LATCHED: this is the scan every tick caller makes, so an unlatched line is one per frame
        -- in a crowd -- which buries the rest of the log rather than reporting anything new.
        if not _saidNearbyFail then
            _saidNearbyFail = true
            print('[NightCityNet] NCN.NearbyNpcs error: ' .. tostring(res) .. ' (said once)')
        end
        return ''
    end
    return (type(res) == 'string') and res or ''
end

-- ReadProfile(on, reset) -> the DLL's call tree, or nil. nil is "could not ask" (old DLL), never
-- "the DLL cost nothing". `on` arms the native recorder so one switch covers both halves.
function NCN.ReadProfile(on, reset)
    if not guard() then return nil end
    if _nat.ReadProfile == nil then return nil end
    local ok, raw = pcall(_nat.ReadProfile, on == true, reset == true)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, t = pcall(json.decode, raw)
    return (okd and type(t) == 'table') and t or nil
end

-- SleepPeek() -> { seconds, slept, atReal } | nil, why. The pending time skip (native SleepClock),
-- left in place. nil with why = could not ask (said once: polled every frame, a missing native must not
-- read as "nothing pending" in silence); nil alone = nothing pending. The same skip is one table.
local _peekRaw, _peekSkip, _peekSaid = nil, nil, nil
function NCN.SleepPeek()
    local why
    if not guard() then why = 'natives not ready'
    elseif _nat.SleepPeek == nil then why = 'native missing' end
    local ok, raw
    if not why then
        ok, raw = pcall(_nat.SleepPeek)
        if not ok or type(raw) ~= 'string' then why = 'the native did not answer: ' .. tostring(raw) end
    end
    if why then
        if why ~= _peekSaid and why ~= 'natives not ready' then
            _peekSaid = why
            print('[NCN][sleep] pending skip not asked: ' .. why)
        end
        return nil, why
    end
    if raw == '' then return nil end
    if raw ~= _peekRaw then
        local atReal, slept, seconds = raw:match('^([^|]+)|([01])|([^|]+)$')
        if not atReal then
            print('[NCN][sleep] pending skip unreadable: ' .. raw)
            return nil, 'the reply did not parse'
        end
        _peekRaw  = raw
        _peekSkip = { atReal = tonumber(atReal), slept = slept == '1', seconds = tonumber(seconds) }
    end
    return _peekSkip
end

-- SleepSceneBreak(targetEid, npcActivity, timeOfDay, dayPart, consume) -> line | nil. nil = nothing
-- pending, or the native could not be asked (said once).
local _sleepSaid = false
function NCN.SleepSceneBreak(targetEid, npcActivity, timeOfDay, dayPart, consume)
    if not guard() or _nat.SleepSceneBreak == nil then return nil end
    local ok, line = pcall(_nat.SleepSceneBreak, tostring(targetEid or ''), tostring(npcActivity or ''),
                           tostring(timeOfDay or ''), tostring(dayPart or ''), consume == true)
    if not ok then
        if not _sleepSaid then
            _sleepSaid = true
            print('[NCN][sleep] scene break not asked: ' .. tostring(line))
        end
        return nil
    end
    return (type(line) == 'string' and line ~= '') and line or nil
end

function NCN.SleepProbe()
    if not guard() or _nat.SleepProbe == nil then return 'native missing' end
    local ok, s = pcall(_nat.SleepProbe)
    return ok and tostring(s) or ('threw: ' .. tostring(s))
end

-- SettleDay() -> credits | nil. At a save, before the snapshot: pair time up to now.
function NCN.SettleDay()
    if not guard() or _nat.SettleDay == nil then return nil end
    local ok, n = pcall(_nat.SettleDay)
    if not ok then
        print('[NCN][party] save-time familiarity settle FAILED: ' .. tostring(n))
        return nil
    end
    return tonumber(n) or 0
end

-- A native's JSON answer: the table, or nil + why. The pcall stays in each wrapper, spelled out,
-- because check_native_arity.py only sees a literal `pcall(_nat.X, ...)`.
local function decodeAnswer(ok, raw)
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'the native answered nothing' end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    if t.ok ~= true then return nil, tostring(t.why or 'refused') end
    return t
end

-- TakeHookFrame() -> {totalUs, maxUs, calls, maxName} | nil, why. Drains native hook
-- time at the Lua onUpdate boundary so a hitch row can show both costs from one interval.
function NCN.TakeHookFrame()
    if not guard() then return nil, 'natives not ready' end
    if _nat.TakeHookFrame == nil then return nil, 'native missing' end
    return decodeAnswer(pcall(_nat.TakeHookFrame))
end

-- PushLuaPerf(payload) -> {on, resets, stored} | nil, why. Lua's frame breakdown for the web panel;
-- '' only asks for the DLL recorder's switch and reset count.
function NCN.PushLuaPerf(payload)
    if not guard() then return nil, 'natives not ready' end
    if _nat.PushLuaPerf == nil then return nil, 'native missing' end
    return decodeAnswer(pcall(_nat.PushLuaPerf, tostring(payload or '')))
end

--- WriteFrameStrip(on) -> {wanted, open} | nil, why. The HUD frame strip's switch (frame-trace.md §5); `open`
--- is whether its canvas stands this frame.
function NCN.WriteFrameStrip(on)
    if not guard() then return nil, 'natives not ready' end
    if _nat.WriteFrameStrip == nil then return nil, 'native missing' end
    return decodeAnswer(pcall(_nat.WriteFrameStrip, on == true))
end

--- ReadFrameStrip() -> {wanted, open} | nil, why. The strip's switch and canvas, untouched.
function NCN.ReadFrameStrip()
    if not guard() then return nil, 'natives not ready' end
    if _nat.ReadFrameStrip == nil then return nil, 'native missing' end
    return decodeAnswer(pcall(_nat.ReadFrameStrip))
end

--- WriteLuaSpan(begin) -> true | false, why. onUpdate opening (true) and closing (false): our Lua's share of the
--- frame for the trace and the performance capture (frame-trace.md §11). Called every frame; the caller says a failure once.
function NCN.WriteLuaSpan(begin)
    if not guard() then return false, 'natives not ready' end
    if _nat.WriteLuaSpan == nil then return false, 'native missing' end
    local ok, err = pcall(_nat.WriteLuaSpan, begin == true)
    if not ok then return false, tostring(err) end
    return true
end

--- WriteVoiceFilter(npcId, layer, kind) -> true | false, why. layer 'body' | 'mouth'; kind 'loudspeaker' |
--- 'alt_ai' | 'maelstrom' (body), 'muffled' (mouth), '' clears. The line layer is the turn's own and is refused.
function NCN.WriteVoiceFilter(npcId, layer, kind)
    if not guard() then return false, 'natives not ready' end
    if _nat.WriteVoiceFilter == nil then return false, 'native missing' end
    local ok, why = pcall(_nat.WriteVoiceFilter, tostring(npcId or ''), tostring(layer or ''), tostring(kind or ''))
    if not ok then return false, 'call threw: ' .. tostring(why) end
    if type(why) ~= 'string' then return false, 'the native answered nothing' end
    if why ~= '' then return false, why end
    return true
end

--- WriteVoiceLevel(npcId, level) -> true | false, why. A loudspeaker's level 0..1 (0.5 = as shipped), live.
function NCN.WriteVoiceLevel(npcId, level)
    if not guard() then return false, 'natives not ready' end
    if _nat.WriteVoiceLevel == nil then return false, 'native missing' end
    local ok, why = pcall(_nat.WriteVoiceLevel, tostring(npcId or ''), tonumber(level) or 0.5)
    if not ok then return false, 'call threw: ' .. tostring(why) end
    if type(why) ~= 'string' then return false, 'the native answered nothing' end
    if why ~= '' then return false, why end
    return true
end

--- ReadVoiceFilters(npcId) -> {body, mouth, line, level} | nil, why. '' = that layer is clear; body is resolved (a write,
--- else the profile's voice.filter).
function NCN.ReadVoiceFilters(npcId)
    if not guard() then return nil, 'natives not ready' end
    if _nat.ReadVoiceFilters == nil then return nil, 'native missing' end
    return decodeAnswer(pcall(_nat.ReadVoiceFilters, tostring(npcId or '')))
end

-- ReadTargetFacts(eid) -> table | nil, why. The addressee's basic facts read natively: name, gender,
-- attitude, distanceM, combat, follower, indoors, aggressive, enemy -- each with its own *Known flag.
-- `ok == false` carries the native's `why` (streamed out, stale id, not a puppet).
function NCN.ReadTargetFacts(eid)
    if _nat.ReadTargetFacts == nil then return nil, 'NCN_ReadTargetFacts not registered -- old DLL?' end
    if eid == nil or eid == '' then return nil, 'no eid' end
    return decodeAnswer(pcall(_nat.ReadTargetFacts, tostring(eid)))
end

-- HasLineOfSight(targetEid, viewerEid, eye) -> table | nil, why. {visible, rays, via}: one viewer, one
-- target (world/NearbyBodies LineOfSight). viewerEid '' is V; `eye` is the camera Vector4 or nil.
function NCN.HasLineOfSight(targetEid, viewerEid, eye)
    if _nat.HasLineOfSight == nil then return nil, 'NCN_HasLineOfSight not registered -- old DLL?' end
    if targetEid == nil or targetEid == '' then return nil, 'no eid' end
    local haveEye = eye ~= nil
    return decodeAnswer(pcall(_nat.HasLineOfSight, tostring(targetEid), tostring(viewerEid or ''), haveEye,
                              haveEye and eye.x or 0.0, haveEye and eye.y or 0.0, haveEye and eye.z or 0.0))
end

-- ReadLocation() -> table | nil, why. {line, chain, area, uiEnum, currentEnum, leaf{enumName, name, depth,
-- from}, stackDepth, note, trail, why}: where V is, off the game's district stack (rtti/Natives_Place).
function NCN.ReadLocation()
    if _nat.ReadLocation == nil then return nil, 'NCN_ReadLocation not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.ReadLocation))
end

-- ReadWhere() -> table | nil, why. Place.Where's table, decided natively (world/Where): {source, name, inIt,
-- atNamedM, district, chain, districtId, isLeaf, indoors, indoorsKnown, isHome, homeWhy, region, pos}.
function NCN.ReadWhere()
    if _nat.ReadWhere == nil then return nil, 'NCN_ReadWhere not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.ReadWhere))
end

-- ReadHome() -> {isHome, why} | nil, why. Is V in one of V's apartments, on ReadWhere's own latch.
function NCN.ReadHome()
    if _nat.ReadHome == nil then return nil, 'NCN_ReadHome not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.ReadHome))
end

-- ReadNamedPinAt(x, y, z) -> {name?, district?, distanceM?, x?, y?, z?} | nil, why. The nearest named map pin to a
-- point; a table with no name = nothing named, nil = the pins could not be walked.
function NCN.ReadNamedPinAt(x, y, z)
    if _nat.ReadNamedPinAt == nil then return nil, 'NCN_ReadNamedPinAt not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.ReadNamedPinAt, tonumber(x) or 0.0, tonumber(y) or 0.0, tonumber(z) or 0.0))
end
-- ProbeWhere(aimedEid) -> lines | nil, why. Every location source graded, a verdict; aimedEid '' = nobody aimed.
function NCN.ProbeWhere(aimedEid)
    if _nat.ProbeWhere == nil then return nil, 'NCN_ProbeWhere not registered -- old DLL?' end
    local t, why = decodeAnswer(pcall(_nat.ProbeWhere, tostring(aimedEid or '')))
    if not t then return nil, why end
    return type(t.lines) == 'table' and t.lines or {}
end
-- WriteMappinNames() -> lines | nil, why. Every named map pin of this save into data/mappin_names.json (on a worker).
function NCN.WriteMappinNames()
    if _nat.WriteMappinNames == nil then return nil, 'NCN_WriteMappinNames not registered -- old DLL?' end
    local t, why = decodeAnswer(pcall(_nat.WriteMappinNames))
    if not t then return nil, why end
    return type(t.lines) == 'table' and t.lines or {}
end
-- BuildContext(eid, npcId, method, speech) -> ctxJson, npcId | nil, why. The in-person turn's context, built and its
-- writes made by the DLL; the ctx stays a string, the npcId rides on the answer's first line.
function NCN.BuildContext(eid, npcId, method, speech)
    if _nat.BuildContext == nil then return nil, 'NCN_BuildContext not registered -- old DLL?' end
    local enc = ''
    if type(speech) == 'table' then
        local okE, s = pcall(json.encode, speech)
        if not okE then return nil, 'the speech would not encode: ' .. tostring(s) end
        enc = s
    end
    local ok, r = pcall(_nat.BuildContext, tostring(eid or ''), tostring(npcId or ''), tostring(method or ''), enc)
    if not ok then return nil, 'call failed: ' .. tostring(r) end
    local id, ctx = tostring(r or ''):match('^([^\n]*)\n(.*)$')
    if ctx == nil or ctx == '' then return nil, 'the build failed -- [ctx] in the brain log says why' end
    return ctx, id
end

-- THE SAME BUILD OVER SIX FRAMES (context-build-native.md §13.8). Lua keeps only the caller's callback until ctx.built.
local _ctxBuilds  = {}   -- [cb] = { fn = fn(ctx, npcId, body) | fn(nil, why), epoch, eid }
local _ctxBuildSeq = 0

-- This epoch's body for a build's eid; nil for none ('' = no body asked).
local function builtBody(eid, epoch)
    if eid == '' then return nil end
    return require('identity/Bodies').FromNative(eid, epoch, NCN.SessionEpoch())
end

--- StartContextBuild(body, npcId, method, speech, fn, first): the in-person turn's context, built by the DLL a few
--- frames on. fn(ctx, npcId, body) -- the body found again, never the handle held since the call; a build that threw
--- still hands the minimal ctx -- or fn(nil, why) when the body or the world went. `first`: V's own turn, ahead of
--- the queue. npcId: this body's already-resolved id, '' = derive it. An old DLL builds now, in this frame.
function NCN.StartContextBuild(body, npcId, method, speech, fn, first)
    local eid = IsDefined(body) and (eidMod().Of(body) or '') or ''
    method = method or 'text'
    local enc, whyE = NCN._EncodeOr(speech)
    if enc == nil then print('[NCN][ctx] speech would not encode, built without it -- ' .. tostring(whyE)); enc, speech = '', nil end
    local function buildNow(why)   -- one frame, as the DLL's build before the split
        print('[NCN][ctx] built in one frame -- ' .. why)
        local ctx, idOrWhy = NCN.BuildContext(eid, npcId, method, speech)
        if ctx == nil then print('[NCN][ctx] no turn: ' .. tostring(idOrWhy)); return fn(nil, idOrWhy) end
        return fn(ctx, idOrWhy, body)
    end
    local here = NCN.SessionEpoch()
    if _nat.StartContextBuild == nil or here == nil then
        return buildNow('the six-frame build is not there (old DLL?)')
    end
    -- A load drops the DLL's builds with no event: an older session's callbacks go here.
    for cb, row in pairs(_ctxBuilds) do
        if here == nil or row.epoch ~= here then _ctxBuilds[cb] = nil end
    end
    _ctxBuildSeq = _ctxBuildSeq + 1
    local cb = 'ctx#' .. _ctxBuildSeq
    local ok, r = pcall(_nat.StartContextBuild, eid, tostring(npcId or ''), method, enc, cb, first == true)
    if not ok or r ~= true then
        return buildNow(ok and 'the DLL did not queue the build' or ('the queue call failed: ' .. tostring(r)))
    end
    _ctxBuilds[cb] = { fn = fn, epoch = here, eid = eid }
end

--- ContextBuilt(ev): the `ctx.built` event. A build from a world we left is dropped with its callback.
function NCN.ContextBuilt(ev)
    local row = _ctxBuilds[ev.cb]
    _ctxBuilds[ev.cb] = nil
    if type(row) ~= 'table' then return end
    local here = NCN.SessionEpoch()
    if here ~= nil and ev.epoch ~= nil and here ~= tonumber(ev.epoch) then return end
    local ctx, id, why = nil, nil, ev.why
    -- 'failed' hands the DLL's minimal ctx, so a real turn is not lost; 'gone' hands none.
    if ev.outcome == 'built' or ev.outcome == 'failed' then
        local okT, r = pcall(_nat.TakeBuiltContext, ev.cb)
        if okT then id, ctx = tostring(r or ''):match('^([^\n]*)\n(.*)$') end
        if ctx == '' then ctx = nil end
        if ctx == nil and ev.outcome == 'built' then
            why = okT and 'the built context was not kept' or ('call failed: ' .. tostring(r))
        end
    end
    local body = builtBody(row.eid, row.epoch)
    local ok, err
    if ctx == nil or (row.eid ~= '' and body == nil) then
        why = why or 'the body is gone'
        print('[NCN][ctx] no turn: ' .. tostring(why))
        ok, err = pcall(row.fn, nil, why)
    else
        ok, err = pcall(row.fn, ctx, id, body)
    end
    if not ok then print(('[NCN][ctx] %s: the callback threw: %s'):format(tostring(ev.cb), tostring(err))) end
end
-- A table as JSON, '' for none; nil, why when it will not encode.
function NCN._EncodeOr(t)
    if type(t) ~= 'table' then return '' end
    local okE, s = pcall(json.encode, t)
    if not okE then return nil, tostring(s) end
    return s
end
-- BuildPhoneContext(npcId, name, method, dialledBy, video, speech, body, echoBody) -> ctxJson | nil, why (said here).
-- An SMS or a call's context, built by the DLL (context/ContextPhone): no room, since the far end cannot see it.
-- method 'call' is audible, anything else 'sms'. `dialledBy` ('npc' | 'player') and `video` (true/false/nil) are
-- call-only and absent when unsaid: with nobody saying who dialled, Panam answered her own call "Yeah? Who is this?"
-- (2026-07-27). `body`: the caller's live body when they stand near V, which offers the in-person menu; nil = across
-- town. `echoBody` names it as ctx.body too -- only an NPC-to-NPC beat wants that.
function NCN.BuildPhoneContext(npcId, name, method, dialledBy, video, speech, body, echoBody)
    if type(npcId) ~= 'string' or npcId == '' then return nil, 'no npcId' end
    local ctx, why = NCN._BuildPhoneContext(npcId, name, (method == 'call') and 'call' or 'sms', dialledBy, video,
                                            speech, IsDefined(body) and (eidMod().Of(body) or '') or '', echoBody == true)
    if ctx == nil then print('[NCN][ctx] no phone context for ' .. npcId .. ' -- ' .. tostring(why)) end
    return ctx, why
end
function NCN._BuildPhoneContext(npcId, name, method, dialledBy, video, speech, bodyEid, echoBody)
    if _nat.BuildPhoneContext == nil then return nil, 'NCN_BuildPhoneContext not registered -- old DLL?' end
    local enc, whyE = NCN._EncodeOr(speech)
    -- An unencodable speech loses who spoke, never the turn.
    if enc == nil then print('[NCN][ctx] phone speech would not encode, built without it -- ' .. whyE); enc = '' end
    local vid = (video == true) and 1 or ((video == false) and 0 or -1)
    local ok, r = pcall(_nat.BuildPhoneContext, tostring(npcId or ''), tostring(name or ''), tostring(method or ''),
                        tostring(dialledBy or ''), vid, enc, tostring(bodyEid or ''), echoBody == true)
    if not ok then return nil, 'call failed: ' .. tostring(r) end
    if r == nil or r == '' then return nil, 'the build failed -- [ctx] in the brain log says why' end
    return r
end
-- BuildCarrierContext(aboard, method, speech) -> ctxJson | nil, why (said here). The context for a voice with no body
-- that V rides in -- the AV's AI (speaker-carriers.md §8a); aboard is NCN.ReadAboard's answer, nil when it names nobody.
function NCN.BuildCarrierContext(aboard, method, speech)
    if type(aboard) ~= 'table' or type(aboard.npcId) ~= 'string' or aboard.npcId == '' then return nil, 'nobody aboard' end
    if _nat.BuildCarrierContext == nil then return nil, 'NCN_BuildCarrierContext not registered -- old DLL?' end
    local ab, whyA = NCN._EncodeOr(aboard)
    if ab == nil then return nil, 'the ride would not encode: ' .. whyA end
    local enc, whyE = NCN._EncodeOr(speech)
    if enc == nil then print('[NCN][ctx] carrier speech would not encode, built without it -- ' .. whyE); enc = '' end
    local ok, r = pcall(_nat.BuildCarrierContext, ab, tostring(method or ''), enc)
    local why = not ok and ('call failed: ' .. tostring(r))
                or ((r == nil or r == '') and 'nobody aboard, or the build failed -- [ctx] in the brain log says why')
    if why then
        print('[NCN][ctx] no carrier context for ' .. aboard.npcId .. ' -- ' .. why)
        return nil, why
    end
    return r
end
-- ReadSpeakerPlace(npcId, eid) -> ctx.speakerPlace's row | nil, why. `eid` '' = no body; nil with why 'nobody can
-- answer' is a real answer, not a failure (world/SpeakerPlace).
function NCN.ReadSpeakerPlace(npcId, eid)
    if _nat.ReadSpeakerPlace == nil then return nil, 'NCN_ReadSpeakerPlace not registered -- old DLL?' end
    local ok, raw = pcall(_nat.ReadSpeakerPlace, tostring(npcId or ''), tostring(eid or ''))
    if not ok then return nil, 'NCN_ReadSpeakerPlace threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'nobody can answer' end
    local okd, row = pcall(json.decode, raw)
    if not (okd and type(row) == 'table') then return nil, 'undecodable: ' .. tostring(row) end
    return row
end
-- ReadActivity(eid) -> NCN.ActivityOf's table {summary, attached, dead, ..., inVehicle, isDriver, ...} | nil, why.
function NCN.ReadActivity(eid)
    if _nat.ReadActivity == nil then return nil, 'NCN_ReadActivity not registered -- old DLL?' end
    if eid == nil or eid == '' then return nil, 'no eid' end
    return decodeAnswer(pcall(_nat.ReadActivity, tostring(eid)))
end


-- ReadEnemy(eid) -> table | nil, why. {attitude, aggressive (nil = unread), enemy, enemyKnown}: the
-- game's red-nameplate rule, native (world/TargetFacts EnemyRule).
function NCN.ReadEnemy(eid)
    if _nat.ReadEnemy == nil then return nil, 'NCN_ReadEnemy not registered -- old DLL?' end
    if eid == nil or eid == '' then return nil, 'no eid' end
    return decodeAnswer(pcall(_nat.ReadEnemy, tostring(eid)))
end

-- ReadGuard(eid) -> 'downed' | 'combat' | '', nil, answer -- or nil, why. The state gate's guard off one
-- body, read natively: the five condition terms, downed first, then the high-level combat state.
-- `answer` carries what it read: terms {dead, defeated, unconscious, turnedOff, spawnedDown} (nil = could
-- not ask), combat, and `misses` naming each read that did not answer.
function NCN.ReadGuard(eid)
    if _nat.ReadGuard == nil then return nil, 'NCN_ReadGuard not registered -- old DLL?' end
    if eid == nil or eid == '' then return nil, 'no eid' end
    local t, why = decodeAnswer(pcall(_nat.ReadGuard, tostring(eid)))
    if t == nil then return nil, why end
    return type(t.guard) == 'string' and t.guard or '', nil, t
end

-- ReadCondition(eid) -> table | nil, why. What was done to a body: dead, defeated, unconscious, turnedOff,
-- spawnedDown with <term>Known (an unread term is absent), and the verdicts downed, standing, unresponsive,
-- downTerm ('' = not down). nil when there is no body or no native: could not ask, never "fine".
function NCN.ReadCondition(eid)
    if _nat.ReadCondition == nil then return nil, 'NCN_ReadCondition not registered -- old DLL?' end
    if eid == nil or eid == '' then return nil, 'no eid' end
    return decodeAnswer(pcall(_nat.ReadCondition, tostring(eid)))
end

-- ---- somebody on the ground (combat/Downed; companion-downed.md) ------------------------------------------
local function downEid(body)
    if not IsDefined(body) then return nil end
    return eidMod().Of(body)
end

-- Why a downed native cannot be called, or nil: the natives resolved and this one is there.
local function downMissing(name)
    if not guard() then return 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat[name] == nil then return name .. ' is not a registered native -- old DLL?' end
    return nil
end

--- ReadDowned(body) -> {down, downKnown, recoverable, recoverableKnown, effects, effectsKnown} | nil, why.
function NCN.ReadDowned(body)
    local missing = downMissing('ReadDowned')
    if missing then return nil, missing end
    local eid = downEid(body)
    if not eid then return nil, 'no body' end
    return decodeAnswer(pcall(_nat.ReadDowned, eid))
end

--- CheckRecoverable(body) -> value|nil, known. A down WE can end: a corpse or a switched-off android is downed and
--- not recoverable; unreadable is never a yes.
function NCN.CheckRecoverable(body)
    local t = NCN.ReadDowned(body)
    if not t or t.recoverableKnown ~= true then return nil, false end
    return t.recoverable == true, true
end

--- CheckRecover(body, heldFor, inCombat) -> yes, why. Should the upkeep stand them up; inCombat nil = could not ask.
function NCN.CheckRecover(body, heldFor, inCombat)
    local missing = downMissing('CheckRecover')
    if missing then return false, missing end
    local eid = downEid(body)
    if not eid then return false, 'no body' end
    local fight = inCombat == true and 1 or (inCombat == false and 0 or -1)
    local t, why = decodeAnswer(pcall(_nat.CheckRecover, eid, tonumber(heldFor) or 0, fight))
    if not t then return false, why end
    return t.yes == true, tostring(t.why or '')
end

-- The writes: {ok, why} -> ok, why.
local function downWrite(name, body, ...)
    local missing = downMissing(name)
    if missing then return false, missing end
    local eid = downEid(body)
    if not eid then return false, 'no body' end
    local t, why = decodeAnswer(pcall(_nat[name], eid, ...))
    if not t then return false, why end
    return true, tostring(t.why or '')
end

--- WriteDown(body) -> ok, why. DEBUG: down now with DefeatedWithRecover, the down the engine can end.
function NCN.WriteDown(body) return downWrite('WriteDown', body) end
--- WriteStandUp(body) -> ok, why. Get them up; refused for a body that is not down (a free heal).
function NCN.WriteStandUp(body) return downWrite('WriteStandUp', body) end
--- WriteLootable(body, yes) -> ok, why. Anything but `true` is off.
function NCN.WriteLootable(body, yes) return downWrite('WriteLootable', body, yes == true) end

--- ReadDownConfig() -> {autoRecover, recoverAfter, stopRagdoll} | nil, why. config.json's `down`, as the DLL holds it.
function NCN.ReadDownConfig()
    local missing = downMissing('ReadDownConfig')
    if missing then return nil, missing end
    return decodeAnswer(pcall(_nat.ReadDownConfig))
end

--- WriteAutoRecover(on) -> ok. down.auto_recover for this session, now.
function NCN.WriteAutoRecover(on)
    if downMissing('WriteAutoRecover') then return false end
    local ok, r = pcall(_nat.WriteAutoRecover, on == true)
    return ok and r == true
end

-- ---- a conversation's hold on its followers (conversation/Stance; stance-native.md) ---------------------------

--- WriteStanceGroup(groupId, vPresent, members) -> ok, why. members: { { npcId, eid, fixed } }; the DLL holds the
--- followers among them while the group lives. Refused for a group of another session.
function NCN.WriteStanceGroup(groupId, vPresent, members)
    local missing = downMissing('WriteStanceGroup')
    if missing then return false, missing end
    local epoch = NCN.SessionEpoch()
    if not epoch then return false, 'the session epoch would not read' end
    local okE, enc = pcall(json.encode, { epoch = epoch, vPresent = vPresent == true, members = members or {} })
    if not okE then return false, 'the group would not encode: ' .. tostring(enc) end
    local ok, r = pcall(_nat.WriteStanceGroup, math.floor(tonumber(groupId) or 0), enc)
    if not ok then return false, tostring(r) end
    return r == true, r ~= true and 'refused (the brain log says why)' or nil
end

--- DropStanceGroup(groupId, reason) -> had. The conversation is over: its holds are let go, logged with `reason`.
function NCN.DropStanceGroup(groupId, reason)
    if downMissing('DropStanceGroup') then return false end
    local ok, r = pcall(_nat.DropStanceGroup, math.floor(tonumber(groupId) or 0), tostring(reason or ''))
    return ok and r == true
end

--- ClearStance() -> bool. Teardown: every group and hold forgotten, no command sent.
function NCN.ClearStance()
    if downMissing('ClearStance') then return false end
    local ok, r = pcall(_nat.ClearStance)
    return ok and r == true
end

--- CheckStanceHolds(npcId) -> held, known. known false = the native could not be asked.
function NCN.CheckStanceHolds(npcId)
    if type(npcId) ~= 'string' or npcId == '' or downMissing('CheckStanceHolds') then return false, false end
    local ok, r = pcall(_nat.CheckStanceHolds, npcId)
    if not ok then return false, false end
    return r == true, true
end

--- ReadStance() -> { enabled, groups, holds } | nil, why.
function NCN.ReadStance()
    local missing = downMissing('ReadStance')
    if missing then return nil, missing end
    return decodeAnswer(pcall(_nat.ReadStance))
end

--- WriteCrouch(npcId, want) -> { want, was } | nil, why. 'crouch' | 'stand' | 'auto' (copy V); tick:crouch writes it.
function NCN.WriteCrouch(npcId, want)
    local missing = downMissing('WriteCrouch')
    if missing then return nil, missing end
    if type(npcId) ~= 'string' or npcId == '' then return nil, 'no npcId' end
    return decodeAnswer(pcall(_nat.WriteCrouch, npcId, tostring(want or '')))
end

-- ---- how close a follower stands (companion/Spacing; follow-spacing.md) --------------------------------------
-- A profile as Lua reads it: posture '' is nil, "do not touch".
-- A missing number or movement is a failed read, never a 0 m distance.
local function spacingProfile(p)
    if type(p) ~= 'table' then return nil end
    local d, t, w = tonumber(p.distance), tonumber(p.tolerance), tonumber(p.warpBehind)
    if not (d and t and w and type(p.movement) == 'string') then return nil end
    return { distance = d, tolerance = t, movement = p.movement, warpBehind = w,
             allowWarp = p.allowWarp ~= false, posture = (p.posture ~= '' and p.posture) or nil }
end

--- ReadSpacing(state) -> profile, id, forced | nil, why. The follow profile V's state calls for; state is
--- { isHome, indoors, indoorsKnown, loco, moving, combat, crowd }, loco and combat raw; the room area is the DLL's own,
--- off V's region box (a `roomArea` given here overrides it); forced nil = no pin.
function NCN.ReadSpacing(state)
    local missing = downMissing('ReadSpacing')
    if missing then return nil, missing end
    local okE, enc = pcall(json.encode, type(state) == 'table' and state or {})
    if not okE then return nil, 'the state would not encode' end
    local t, why = decodeAnswer(pcall(_nat.ReadSpacing, enc))
    if not t then return nil, why end
    local p = spacingProfile(t.profile)
    if not p then return nil, 'the reply had no profile' end
    return p, tostring(t.id), (t.forced ~= '' and t.forced) or nil
end

--- ReadSpacingTable() -> { forced, smallRoomM2, crowdDense, settleS, ids, profiles } | nil, why. forced nil = automatic.
function NCN.ReadSpacingTable()
    local missing = downMissing('ReadSpacingTable')
    if missing then return nil, missing end
    local t, why = decodeAnswer(pcall(_nat.ReadSpacingTable))
    if not t then return nil, why end
    local profiles = {}
    for id, p in pairs(type(t.profiles) == 'table' and t.profiles or {}) do profiles[id] = spacingProfile(p) end
    return { forced = (t.forced ~= '' and t.forced) or nil, smallRoomM2 = tonumber(t.smallRoomM2),
             crowdDense = tonumber(t.crowdDense), settleS = tonumber(t.settleS),
             ids = type(t.ids) == 'table' and t.ids or {}, profiles = profiles }
end

-- ---- the in-game chat box (phone/InputBox; chat-popup.md) ----------------------------------------------------
-- The reds system holds the widget; the DLL holds which turn waits on it. A cancel, an empty send and a box the
-- popup manager never took are handled natively; only a typed line comes back here.

local _pollInputSaid = false   -- a throwing poll is said once, not per frame

--- OpenInputBox(requestId) -> opened, why. False when the box could not come up (the DLL warned V on screen).
function NCN.OpenInputBox(requestId)
    local missing = downMissing('OpenInputBox')
    if missing then return false, missing end
    local ok, r = pcall(_nat.OpenInputBox, requestId)
    if not ok then return false, 'call threw: ' .. tostring(r) end
    return r == true, r ~= true and 'the box did not open' or nil
end

--- PollInputBox() -> {id, text} | nil. One frame; a typed line for the turn's targeting, else nil.
function NCN.PollInputBox()
    if downMissing('PollInputBox') then return nil end
    local ok, raw = pcall(_nat.PollInputBox)
    if not ok then
        if not _pollInputSaid then
            _pollInputSaid = true
            print('[NCNInput] the chat box poll threw: ' .. tostring(raw) .. ' (said once)')
        end
        return nil
    end
    if type(raw) ~= 'string' or raw == '{}' or raw == '' then return nil end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' or type(t.text) ~= 'string' then return nil end
    return { id = t.id, text = t.text }
end

--- CheckInputBoxOpen() -> bool. Live from the reds system, never a mirror; false when it cannot say.
function NCN.CheckInputBoxOpen()
    if downMissing('CheckInputBoxOpen') then return false end
    local ok, r = pcall(_nat.CheckInputBoxOpen)
    return ok and r == true
end

--- WriteTargetDotHold(body) -> true | nil, why. The dot stays on the body the chat box or voice key was opened
--- on; nil clears. The DLL drops it itself once neither is up (target-dot.md §3).
function NCN.WriteTargetDotHold(body)
    local missing = downMissing('WriteTargetDotHold')
    if missing then return nil, missing end
    local ok, r = pcall(_nat.WriteTargetDotHold, eidArg(body))
    if not ok then return nil, 'call threw: ' .. tostring(r) end
    return r == true
end

--- ReadTargetDot() -> {on, eid, npcId, why, drawn, held} | nil, why. Who the dot is over, and why.
function NCN.ReadTargetDot()
    local missing = downMissing('ReadTargetDot')
    if missing then return nil, missing end
    local ok, raw = pcall(_nat.ReadTargetDot)
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'unreadable: ' .. tostring(raw) end
    return t
end

-- The NPC inventory screen: the DLL holds the body it is open on and answers its clicks.

--- OpenInvScreen(npcId, body, name) -> opened, why. why: disabled, already open, a dropped request closed, the reds
--- side missing.
function NCN.OpenInvScreen(npcId, body, name)
    local missing = downMissing('OpenInvScreen')
    if missing then return false, missing end
    local ok, r = pcall(_nat.OpenInvScreen, tostring(npcId or ''), eidArg(body), tostring(name or ''))
    if not ok then return false, 'call threw: ' .. tostring(r) end
    if type(r) ~= 'string' then return false, 'the native answered nothing' end
    return r == '', r ~= '' and r or nil
end

--- CheckInvScreenEnabled() -> bool. ui.inventory_screen; false when it cannot say, so the hub's own tree stands in.
function NCN.CheckInvScreenEnabled()
    if downMissing('CheckInvScreenEnabled') then return false end
    local ok, r = pcall(_nat.CheckInvScreenEnabled)
    return ok and r == true
end

--- ResetInvScreen(). The world is going down: the popup told to close, the body forgotten.
function NCN.ResetInvScreen()
    local missing = downMissing('ResetInvScreen')
    if missing then
        print('[NCN][screen] reset skipped -- ' .. missing)
        return
    end
    local ok, err = pcall(_nat.ResetInvScreen)
    if not ok then print('[NCN][screen] reset threw: ' .. tostring(err)) end
end

--- SubmitInputBox(). Send what is typed (the open hotkey again; the dialogue wheel eats Enter).
function NCN.SubmitInputBox()
    if downMissing('SubmitInputBox') then return false end
    return (pcall(_nat.SubmitInputBox))
end

--- CloseInputBox(). Close it and forget the turn it was open for.
function NCN.CloseInputBox()
    if downMissing('CloseInputBox') then return false end
    return (pcall(_nat.CloseInputBox))
end

--- ResetInputBox(). A world teardown: forget the waiting turn without touching the game.
function NCN.ResetInputBox()
    if downMissing('ResetInputBox') then return false end
    return (pcall(_nat.ResetInputBox))
end

--- UnstickInputBox() -> verdict | nil, why. Hand back a modal state stranded on the box; "not ours" when it is not.
function NCN.UnstickInputBox()
    local missing = downMissing('UnstickInputBox')
    if missing then return nil, missing end
    local ok, s = pcall(_nat.UnstickInputBox)
    if not ok then return nil, 'call threw: ' .. tostring(s) end
    return tostring(s or '')
end

--- ReadInputBox() -> {open, shown, shownKnown, diag, waiting, x, y, w, h} | nil, why.
function NCN.ReadInputBox()
    local missing = downMissing('ReadInputBox')
    if missing then return nil, missing end
    local ok, raw = pcall(_nat.ReadInputBox)
    if not ok or type(raw) ~= 'string' then return nil, 'call threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

--- WriteInputBoxPos(x, y) -> clamped. An offset from screen centre (+y down); true = it was off the screen.
function NCN.WriteInputBoxPos(x, y)
    if downMissing('WriteInputBoxPos') then return false end
    local ok, r = pcall(_nat.WriteInputBoxPos, tonumber(x) or 0.0, tonumber(y) or 0.0)
    return ok and r == true
end

--- WriteInputBoxSize(w, h). In px; applies on the next open.
function NCN.WriteInputBoxSize(w, h)
    if downMissing('WriteInputBoxSize') then return false end
    return (pcall(_nat.WriteInputBoxSize, tonumber(w) or 770.0, tonumber(h) or 88.0))
end

--- WriteInputBoxPause(on) -> written. The game paused while the box is open; false = a DLL without it, or it threw.
function NCN.WriteInputBoxPause(on)
    if downMissing('WriteInputBoxPause') then return false end
    return (pcall(_nat.WriteInputBoxPause, on == true))
end

-- ---- the yes/no card put to V (phone/YesNoCard) ----------------------------------------------------------------
-- The DLL holds the question, its ticket and the timeout. What V's answer DOES is the caller's Lua function, which
-- cannot cross into C++ -- so the one pending ticket's function lives here, with the body as a ref (it can wait 30 s).
local _card = nil   -- { ticket, onDecision, body }: ref (a Bodies ref) or a plain value a test passed
local _cardSaid = {}
local function cardSay(why)
    if _cardSaid[why] then return end
    _cardSaid[why] = true
    print('[NCNMoneyPrompt] ' .. why .. ' (said once)')
end

local function cardBody(npc)
    if npc ~= nil and type(npc) ~= 'string' and IsDefined(npc) then
        return { ref = require('identity/Bodies').Ref(npc) }
    end
    return { raw = npc }
end

--- AskYesNo(npc, name, body, yesLabel, onDecision) -> asked, why. onDecision('yes' | 'no', npc) runs once, from
--- PollYesNo; false = the card did not open, and the caller decides the fallback -- never read as a yes.
function NCN.AskYesNo(npc, name, body, yesLabel, onDecision)
    if type(onDecision) ~= 'function' then return false, 'no decision function' end
    if type(body) ~= 'string' or body == '' then return false, 'no question' end
    local missing = downMissing('OpenPrompt')
    if missing then return false, missing end
    local ok, t = pcall(_nat.OpenPrompt, tostring(name or 'Someone'), body, tostring(yesLabel or 'Yes'))
    if not ok then return false, 'call threw: ' .. tostring(t) end
    -- A superseded question never resolves: its function is dropped with it.
    if (tonumber(t) or 0) <= 0 then _card = nil; return false, 'the card did not open' end
    _card = { ticket = tonumber(t), onDecision = onDecision, body = cardBody(npc) }
    return true
end

--- RequestMoney(npc, amount, name, onDecision) -> asked, why. The money question: "Asking you for N eddies", [Y] Pay.
function NCN.RequestMoney(npc, amount, name, onDecision)
    amount = math.floor(tonumber(amount) or 0)
    if amount <= 0 then return false, 'no amount' end
    return NCN.AskYesNo(npc, name, ('Asking you for %d eddies'):format(amount), 'Pay', onDecision)
end

--- PollYesNo(). Once a frame: runs the pending question's function when V answered (or it timed out to a no).
function NCN.PollYesNo()
    if not _card or downMissing('PollPrompt') then return end
    local ok, raw = pcall(_nat.PollPrompt)
    if not ok then cardSay('the poll threw: ' .. tostring(raw)); return end
    if type(raw) ~= 'string' or raw == '{}' or raw == '' then return end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then cardSay('the poll reply did not parse'); return end
    -- Not our ticket, or the DLL dropped it: the question it answers is gone, so is its function.
    if tonumber(t.ticket) ~= _card.ticket or t.dropped then
        print(('[NCNMoneyPrompt] ticket %s %s -- the waiting decision (%s) is forgotten'):format(
              tostring(t.ticket), t.dropped and 'dropped' or 'is not ours', tostring(_card.ticket)))
        _card = nil
        return
    end
    local c = _card
    _card = nil
    local npc = c.body.ref and require('identity/Bodies').Get(c.body.ref) or c.body.raw
    local okF, err = pcall(c.onDecision, t.answer == 'yes' and 'yes' or 'no', npc)
    if not okF then print('[NCNMoneyPrompt] the decision threw: ' .. tostring(err)) end
end

--- AnswerPrompt(yes) -> ok, why. As a Y or N press would; PollYesNo delivers it next frame (MCP prompt_answer).
function NCN.AnswerPrompt(yes)
    local missing = downMissing('AnswerPrompt')
    if missing then return false, missing end
    local t, why = decodeAnswer(pcall(_nat.AnswerPrompt, yes == true))
    if not t then return false, why end
    return true
end

--- ClosePrompt(). Down with no answer: the function is dropped, nothing is decided.
function NCN.ClosePrompt()
    _card = nil
    if downMissing('ClosePrompt') then return false end
    return (pcall(_nat.ClosePrompt))
end

--- ResetPrompt(). A world teardown: forget the question without touching the game.
function NCN.ResetPrompt()
    _card = nil
    if downMissing('ResetPrompt') then return false end
    return (pcall(_nat.ResetPrompt))
end

--- CheckPromptOpen() -> bool. Live from the reds system; false when it cannot say.
function NCN.CheckPromptOpen()
    if downMissing('CheckPromptOpen') then return false end
    local ok, r = pcall(_nat.CheckPromptOpen)
    return ok and r == true
end

--- ReadPrompt() -> {open, pending, x, y} | nil, why.
function NCN.ReadPrompt()
    local missing = downMissing('ReadPrompt')
    if missing then return nil, missing end
    local ok, raw = pcall(_nat.ReadPrompt)
    if not ok or type(raw) ~= 'string' then return nil, 'call threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

--- WritePromptPos(x, y). Px from the RIGHT screen edge, px from centre (+down); applies on the next open.
function NCN.WritePromptPos(x, y)
    if downMissing('WritePromptPos') then return false end
    return (pcall(_nat.WritePromptPos, tonumber(x) or 80.0, tonumber(y) or 0.0))
end

-- ---- the game's HUD progress bar (phone/HudBar) ----------------------------------------------------------------
-- The DLL holds the run, its tick and how it ended; what the ending DOES is the caller's function, kept here by ticket.
local _barDone = {}   -- ticket -> onDone(outcome, ticket)
local _barRun  = nil  -- the ticket running, a plain value the render thread may read

local function barDeliver(ticket, outcome)
    local fn = _barDone[ticket]
    _barDone[ticket] = nil
    if _barRun == ticket then _barRun = nil end
    if type(fn) ~= 'function' then return end
    local ok, err = pcall(fn, outcome, ticket)
    if not ok then print('[NCN][bar] onDone threw for run ' .. tostring(ticket) .. ' (' .. outcome .. '): ' .. tostring(err)) end
end

--- RunBar{header, bottom, completed, failed, kind, duration, onDone} -> ticket | nil, why. The game's own HUD bar for
--- `duration` s; kind 'money' | 'neutral' | 'relic' | 'vehicle' | 'boss'. onDone(outcome, ticket) runs once, from
--- PollBar: 'completed' | 'cancelled' | 'taken' (the game wrote over it) | 'interrupted'. Refused while anybody holds it.
function NCN.RunBar(spec)
    spec = type(spec) == 'table' and spec or {}
    local missing = downMissing('RunBar')
    if missing then return nil, missing end
    local t, why = decodeAnswer(pcall(_nat.RunBar, tostring(spec.header or ''), tostring(spec.bottom or ''),
        tostring(spec.completed or ''), tostring(spec.failed or ''), tostring(spec.kind or ''),
        tonumber(spec.duration) or 0.0))
    if not t then return nil, why end
    local ticket = tonumber(t.ticket)
    if not ticket then return nil, tostring(t.why or 'refused') end
    _barDone[ticket] = spec.onDone
    _barRun = ticket
    return ticket
end

-- `dying`: a teardown -- a completion not yet delivered is answered 'interrupted', so nothing pays into a dying world.
local function pollBar(dying)
    if next(_barDone) == nil and _barRun == nil then return end
    if downMissing('PollBar') then return end
    for _ = 1, 4 do
        local t, why = decodeAnswer(pcall(_nat.PollBar))
        if not t then print('[NCN][bar] the poll failed: ' .. tostring(why)); return end
        if t.ticket == nil then return end
        local outcome = tostring(t.outcome or 'interrupted')
        if dying and outcome == 'completed' then
            print('[NCN][bar] run ' .. tostring(t.ticket) .. ' completed as the world went -- answered interrupted')
            outcome = 'interrupted'
        end
        barDeliver(tonumber(t.ticket), outcome)
    end
end

--- PollBar(). Once a frame: runs the function of every bar that ended.
function NCN.PollBar() pollBar(false) end

--- CancelBar(ticket) -> stopped. The failed outro plays; onDone hears 'cancelled' from the next PollBar. nil = ours.
function NCN.CancelBar(ticket)
    if downMissing('CancelBar') then return false end
    local ok, r = pcall(_nat.CancelBar, math.floor(tonumber(ticket) or 0))
    if ok and r == true then _barRun = nil end
    return ok and r == true
end

--- AbandonBar(). The world is going: every ending already in, then our bar's 'interrupted', answered now.
function NCN.AbandonBar()
    pollBar(true)
    if downMissing('AbandonBar') then return false end
    local t, why = decodeAnswer(pcall(_nat.AbandonBar))
    if not t then print('[NCN][bar] abandon failed: ' .. tostring(why)); return false end
    if t.ticket ~= nil then barDeliver(tonumber(t.ticket), tostring(t.outcome or 'interrupted')) end
    return true
end

--- CurrentBar() -> ticket | nil. A Lua read, safe from the render thread.
function NCN.CurrentBar() return _barRun end

--- ReadBar() -> {run, elapsed, leftActive, busy, known} | nil, why. known=false: could not ask, never "free".
function NCN.ReadBar()
    local missing = downMissing('ReadBar')
    if missing then return nil, missing end
    return decodeAnswer(pcall(_nat.ReadBar))
end

--- ReadNews() -> {enabled, stories, tv, jobs} | nil, why. The news desk's stories, the TV take-over, the gigs decided.
function NCN.ReadNews()
    local missing = downMissing('ReadNews')
    if missing then return nil, missing end
    return decodeAnswer(pcall(_nat.ReadNews))
end

--- StartNewsBreak() -> {ok, storyId} | nil, why. The next story -- breaking first -- cuts into the TVs near V now.
function NCN.StartNewsBreak()
    local missing = downMissing('StartNewsBreak')
    if missing then return nil, missing end
    return decodeAnswer(pcall(_nat.StartNewsBreak))
end

--- StartJobStory(questId) -> {ok, weight, breaking, facts} | nil, why. A finished newsworthy gig filed as if just due.
function NCN.StartJobStory(questId)
    local missing = downMissing('StartJobStory')
    if missing then return nil, missing end
    return decodeAnswer(pcall(_nat.StartJobStory, questId))
end

--- WriteNewsOdds(odds) -> number|nil, why. The chance ours wins a moment, clamped to [0, 1]; not saved.
function NCN.WriteNewsOdds(odds)
    local missing = downMissing('WriteNewsOdds')
    if missing then return nil, missing end
    local ok, now = pcall(_nat.WriteNewsOdds, tonumber(odds) or 0)
    if not ok then return nil, 'WriteNewsOdds threw -- ' .. tostring(now) end
    return now
end

--- WriteSpacingConfig(block) -> ok, why. config.json's `spacing` block, applied now; nil = the shipped defaults.
function NCN.WriteSpacingConfig(block)
    local missing = downMissing('WriteSpacingConfig')
    if missing then return false, missing end
    local okE, enc = pcall(json.encode, type(block) == 'table' and block or {})
    if not okE then return false, 'the block would not encode' end
    local ok, r = pcall(_nat.WriteSpacingConfig, enc)
    if not ok then return false, 'call threw: ' .. tostring(r) end
    return r == true, r ~= true and 'the block did not parse' or nil
end

--- WriteFeatures(raw) -> ok, why. The merged config's FEATURES switches applied now, no host rebuild; raw is its JSON.
function NCN.WriteFeatures(raw)
    local missing = downMissing('WriteFeatures')
    if missing then return false, missing end
    local ok, r = pcall(_nat.WriteFeatures, tostring(raw or ''))
    if not ok then return false, 'call threw: ' .. tostring(r) end
    return r == true, r ~= true and 'the config did not parse' or nil
end

--- WriteSpacingForce(id) -> accepted, why. Pin a profile over V's state; nil unpins. why says a refusal from no DLL.
function NCN.WriteSpacingForce(id)
    local missing = downMissing('WriteSpacingForce')
    if missing then return false, missing end
    local ok, r = pcall(_nat.WriteSpacingForce, id and tostring(id) or '')
    if not ok then return false, 'call threw: ' .. tostring(r) end
    return r == true, r ~= true and 'unknown profile' or nil
end

-- ReadRegister(eid) -> register, impairment | nil, why. The one register the prompt renders ('' = nothing to
-- say) and the impairment rungs as (value, valueKnown), an unread rung absent.
function NCN.ReadRegister(eid)
    if _nat.ReadRegister == nil then return nil, 'NCN_ReadRegister not registered -- old DLL?' end
    if eid == nil or eid == '' then return nil, 'no eid' end
    local t, why = decodeAnswer(pcall(_nat.ReadRegister, tostring(eid)))
    if t == nil then return nil, why end
    return type(t.register) == 'string' and t.register or '', type(t.impairment) == 'table' and t.impairment or {}
end

-- ResolveLeaves(npcId, eid, keys) -> bag | nil, why. The condition leaves the DLL answers about one body (eid nil =
-- by npcId), stored nowhere -- anim and has_spot included; an unanswered key is absent.
function NCN.ResolveLeaves(npcId, eid, keys)
    if _nat.ResolveLeaves == nil then return nil, 'NCN_ResolveLeaves not registered -- old DLL?' end
    if type(keys) ~= 'table' then return nil, 'no keys' end
    local okE, enc = pcall(json.encode, keys)
    if not okE or type(enc) ~= 'string' then return nil, 'the keys would not encode' end
    local t, why = decodeAnswer(pcall(_nat.ResolveLeaves, tostring(npcId or ''), tostring(eid or ''), enc))
    if t == nil then return nil, why end
    return type(t.bag) == 'table' and t.bag or {}
end

-- ReadPlayerLook(addresseeEid, sceneBound, peopleCsv) -> table | nil, why. Every field of world::PlayerLookEmpty:
-- {read, suppressed, weapon, aim, ride, healthPct?, activity, sex, body?, wearing, undressed, coverage, chrome,
-- wearSrc, ...} -- what an NPC sees of V, the clothes included (context-build-native.md §11, reading-v.md §5).
function NCN.ReadPlayerLook(addresseeEid, sceneBound, peopleCsv)
    local missing = downMissing('ReadPlayerLook')
    if missing then return nil, missing end
    local t, why = decodeAnswer(pcall(_nat.ReadPlayerLook, tostring(addresseeEid or ''), sceneBound == true,
                                      tostring(peopleCsv or '')))
    -- A DLL from before the clothes moved answers without them: unread, not "wearing nothing".
    if t and t.wearSrc == nil then return nil, 'NCN_ReadPlayerLook has no clothes -- old DLL?' end
    return t, why
end

-- ShowPlayerLook(addresseeEid) -> {lines, slots?} | nil, why. The Probes panel's "read V": `?` where a read was
-- dark, the slots behind it; `slots` = EquipmentEx's, as ReadLook takes them, absent for the base ones.
function NCN.ShowPlayerLook(addresseeEid)
    local missing = downMissing('ShowPlayerLook')
    if missing then return nil, missing end
    return decodeAnswer(pcall(_nat.ShowPlayerLook, tostring(addresseeEid or '')))
end

-- ReadRegionAt(x, y, z, zPad?) -> {found, name, kind, key, x0..z1} | nil, why. What the point is INSIDE
-- (world/RegionIndex, data/regions.bin). found=false is a real "no box here"; nil is "could not ask". Only `name` may
-- reach a prompt; `key` is machine-derived (region-containment-system.md).
function NCN.ReadRegionAt(x, y, z, zPad)
    local missing = downMissing('ReadRegionAt')
    if missing then return nil, missing end
    if type(x) ~= 'number' or type(y) ~= 'number' or type(z) ~= 'number' then return nil, 'no point' end
    return decodeAnswer(pcall(_nat.ReadRegionAt, x, y, z, tonumber(zPad) or 1.0))
end

-- ReadRegionStatus() -> string | nil, why. One line: is the region index loaded, and how many boxes.
function NCN.ReadRegionStatus()
    local missing = downMissing('ReadRegionStatus')
    if missing then return nil, missing end
    local ok, s = pcall(_nat.ReadRegionStatus)
    if not ok then return nil, 'call threw: ' .. tostring(s) end
    if type(s) ~= 'string' or s == '' then return nil, 'the native answered nothing' end
    return s
end

-- ReadOurCars() -> {eids, epoch} | nil, why. Every car we put down for V, streamed out or not; nil is
-- "could not ask", never "none". Resolve an eid with Bodies.FromNative(eid, epoch, SessionEpoch()).
function NCN.ReadOurCars()
    if _nat.ReadOurCars == nil then return nil, 'NCN_ReadOurCars not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.ReadOurCars))
end

-- ---- what we put in the world, asked by tag (rtti/Natives_Owned.cpp; was world/Owned.lua) --------------
-- nil is ALWAYS "could not ask" and never "none": an unreadable index read as empty is how a load once
-- reported a living car as gone. Ids are decimal eid strings.

--- ReadOwnedIds(tag) -> {eid, ...} | nil, why. Every id under the tag, streamed in or out; nothing touched.
function NCN.ReadOwnedIds(tag)
    if _nat.ReadOwnedIds == nil then return nil, 'NCN_ReadOwnedIds not registered -- old DLL?' end
    local t, why = decodeAnswer(pcall(_nat.ReadOwnedIds, tostring(tag or '')))
    if not t then return nil, why end
    return type(t.ids) == 'table' and t.ids or {}
end

--- ReadOwnedBodies(tag, keys) -> {{eid, x, y, z, key}} | nil, why. The spawned ones; `key` is the first of
--- `keys` whose `<tag>_<key>` the body carries, else ''.
function NCN.ReadOwnedBodies(tag, keys)
    if _nat.ReadOwnedBodies == nil then return nil, 'NCN_ReadOwnedBodies not registered -- old DLL?' end
    local csv = type(keys) == 'table' and table.concat(keys, ',') or ''
    local t, why = decodeAnswer(pcall(_nat.ReadOwnedBodies, tostring(tag or ''), csv))
    if not t then return nil, why end
    return type(t.bodies) == 'table' and t.bodies or {}
end

--- ReadOwnedTag(eid, tag) -> bool | nil, why. Hashes compared, so a tag we invented answers.
function NCN.ReadOwnedTag(eid, tag)
    if _nat.ReadOwnedTag == nil then return nil, 'NCN_ReadOwnedTag not registered -- old DLL?' end
    local t, why = decodeAnswer(pcall(_nat.ReadOwnedTag, tostring(eid or ''), tostring(tag or '')))
    if not t then return nil, why end
    return t.tagged == true
end

--- ReadOwnedPopulated(tag) -> bool | nil, why. A delete on an empty tag is not harmless (world/Origin.h).
function NCN.ReadOwnedPopulated(tag)
    if _nat.ReadOwnedPopulated == nil then return nil, 'NCN_ReadOwnedPopulated not registered -- old DLL?' end
    local t, why = decodeAnswer(pcall(_nat.ReadOwnedPopulated, tostring(tag or '')))
    if not t then return nil, why end
    return t.populated == true
end

--- DropOwned(tag) -> bool. DeleteTagged; false = could not ask. Whose it was, and when, is the caller's.
function NCN.DropOwned(tag)
    if _nat.DropOwned == nil then return false end
    local ok, done = pcall(_nat.DropOwned, tostring(tag or ''))
    return ok and done == true
end

--- DropOwnedOne(eid) -> dropped | nil, why. One entity, the rest of its tag left alone.
function NCN.DropOwnedOne(eid)
    if _nat.DropOwnedOne == nil then return nil, 'NCN_DropOwnedOne not registered -- old DLL?' end
    local t, why = decodeAnswer(pcall(_nat.DropOwnedOne, tostring(eid or '')))
    if not t then return nil, why end
    return t.dropped == true
end

-- ---- what we draw on V's map (rtti/Natives_Markers.cpp; was world/Markers.lua) ---------------------------
-- Kinds: 'npc' (a person's pin) and 'debug'. A debug sweep never takes a person's pin.

local function xyz(pos)
    if type(pos) ~= 'table' and type(pos) ~= 'userdata' then return nil end
    local okp, x, y, z = pcall(function() return tonumber(pos.x), tonumber(pos.y), tonumber(pos.z) end)
    if not okp or not (x and y and z) then return nil end
    return x, y, z
end

-- ---- is anybody of ours on a spot (rtti/Natives_Spots.cpp, world/SpotRegistry; was world/Spots.lua) ----------------
--- ReadSpotFree(pos, ignoreKey) -> free | nil, who. true ONLY for a spot read as empty; nil = could not ask, which
--- is never free. ignoreKey's own claim and body do not block them.
function NCN.ReadSpotFree(pos, ignoreKey)
    local missing = downMissing('ReadSpotFree')
    if missing then return nil, missing end
    local x, y, z = xyz(pos)
    if not x then return nil, 'no point' end
    local t, why = decodeAnswer(pcall(_nat.ReadSpotFree, x, y, z, tostring(ignoreKey or '')))
    if not t then return nil, why end
    if t.known ~= true then return nil, tostring(t.who or 'could not ask') end
    return t.free == true, (t.who ~= '' and t.who) or nil
end

--- WriteSpotClaim(key, pos) -> ok. A body is about to be created here; the claim expires on its own.
function NCN.WriteSpotClaim(key, pos)
    if downMissing('WriteSpotClaim') then return false end
    local x, y, z = xyz(pos)
    if not x or type(key) ~= 'string' or key == '' then return false end
    local ok, r = pcall(_nat.WriteSpotClaim, key, x, y, z)
    return ok and r == true
end

--- WriteSpotRelease(key) -> had. Give a claimed spot back early; never required.
function NCN.WriteSpotRelease(key)
    if downMissing('WriteSpotRelease') or type(key) ~= 'string' then return false end
    local ok, r = pcall(_nat.WriteSpotRelease, key)
    return ok and r == true
end

--- ReadSpotCensus() -> count | nil, claims. How many of our bodies the census sees (nil = could not ask, NOT 0)
--- and how many spots are claimed, for one log line.
function NCN.ReadSpotCensus()
    if downMissing('ReadSpotCensus') then return nil, 0 end
    local t = decodeAnswer(pcall(_nat.ReadSpotCensus))
    if not t then return nil, 0 end
    return (t.known == true) and tonumber(t.count) or nil, tonumber(t.claims) or 0
end

--- ReadSpotNearest(pos) -> metres | nil, who, known. Our nearest body, flat; known false ONLY when the world could
--- not be asked -- nil metres with known true is "we own nobody".
function NCN.ReadSpotNearest(pos)
    if downMissing('ReadSpotNearest') then return nil, nil, false end
    local x, y, z = xyz(pos)
    if not x then return nil, nil, false end
    local t = decodeAnswer(pcall(_nat.ReadSpotNearest, x, y, z))
    if not t then return nil, nil, false end
    return tonumber(t.metres), (t.who ~= '' and t.who) or nil, t.known == true
end

-- ---- V's stand-in for paired animations (rtti/Natives_AnimDouble.cpp, anim/AnimDouble) ------------------------
--- StartAnimDouble() -> {reused, token, eid?, epoch} | nil, why. reused = the stand-in already in this world (eid
--- now); else it arrives as a `double` event carrying `token`. Lua's door is anim/Scene.lua (Scene.Double).
function NCN.StartAnimDouble()
    local missing = downMissing('StartAnimDouble')
    if missing then return nil, missing end
    return decodeAnswer(pcall(_nat.StartAnimDouble))
end

--- StopAnimDouble(force) -> had. Show V first, release the stand-in, delete it; force (a cleanup) deletes the tag
--- and shows V even when nothing was recorded.
function NCN.StopAnimDouble(force)
    if downMissing('StopAnimDouble') then return false end
    local ok, r = pcall(_nat.StopAnimDouble, force == true)
    if not ok then print('[NCN][double] StopAnimDouble threw: ' .. tostring(r)) return false end
    return r == true
end

--- ReadAnimDouble() -> {active, eid, epoch, spawning, hidden} | nil, why.
function NCN.ReadAnimDouble()
    local missing = downMissing('ReadAnimDouble')
    if missing then return nil, missing end
    return decodeAnswer(pcall(_nat.ReadAnimDouble))
end

-- ---- what can be done here, and the placed spots (rtti/Natives_ActionMenu.cpp, anim/ActionMenu) ---------------
--- ReadAvailableActions(npcId, eid, opts) -> {actions, rejected, why?} | nil, why. opts: x, y, z (required),
--- midSequence, posePicking, partner (bool), partnerName, current, all. npcId '' = nobody to gate.
function NCN.ReadAvailableActions(npcId, eid, opts)
    local missing = downMissing('ReadAvailableActions')
    if missing then return nil, missing end
    local okE, enc = pcall(json.encode, opts or {})
    if not okE then return nil, 'the menu options would not encode: ' .. tostring(enc) end
    if enc == '[]' then enc = '{}' end   -- an empty table encodes as an array; the native wants an object
    return decodeAnswer(pcall(_nat.ReadAvailableActions, tostring(npcId or ''), tostring(eid or ''), enc))
end

--- ReadPosePicking() -> bool. May the chat model change pose mid-scene. Off when it cannot be asked: the default.
function NCN.ReadPosePicking()
    local missing = downMissing('ReadPosePicking')
    if missing then return false end
    local ok, on = pcall(_nat.ReadPosePicking)
    if not ok then print('[NCN][anim] ReadPosePicking threw: ' .. tostring(on)); return false end
    return on == true
end

--- WritePosePicking(on) -> the switch now; false and said when it cannot be set.
function NCN.WritePosePicking(on)
    local missing = downMissing('WritePosePicking')
    if missing then print('[NCN][anim] the pose switch was not set -- ' .. missing); return false end
    local ok, now = pcall(_nat.WritePosePicking, on == true)
    if not ok then print('[NCN][anim] WritePosePicking threw: ' .. tostring(now)); return false end
    return now == true
end

--- ReadOfferedVerbs(npcId, eid) -> { 'attack', ... } | nil, why, quiet. The provider verbs this turn offers, as
--- catalog ids (offered-verbs-native.md). eid '' = a phone turn with no body. nil = could not ask, never "none".
--- quiet = { {verb, why} }: withheld for want of anything to pick, first time per (verb, who) -- for Log.Trace.
function NCN.ReadOfferedVerbs(npcId, eid)
    local missing = downMissing('ReadOfferedVerbs')
    if missing then return nil, missing end
    local t, why = decodeAnswer(pcall(_nat.ReadOfferedVerbs, tostring(npcId or ''), tostring(eid or '')))
    if not t then return nil, why end
    return type(t.verbs) == 'table' and t.verbs or {}, nil, type(t.quiet) == 'table' and t.quiet or {}
end

--- ReadCandidates(verb, npcId, eid, hint, opts) -> list | nil, why, decided. One verb's pick list, the provider shape
--- ActionArgs.Begin reads: nil = could not look (passthrough), {} = nothing to pick (decline), decided = the hint named
--- exactly one. opts.callUp: a call is up on V's phone.
function NCN.ReadCandidates(verb, npcId, eid, hint, opts)
    local missing = downMissing('ReadCandidates')
    if missing then return nil, missing end
    local okE, enc = pcall(json.encode, opts or {})
    if not okE then return nil, 'the options would not encode: ' .. tostring(enc) end
    local t, why = decodeAnswer(pcall(_nat.ReadCandidates, tostring(verb or ''), tostring(npcId or ''),
                                      tostring(eid or ''), tostring(hint or ''), enc))
    if not t then return nil, why end
    if type(t.list) ~= 'table' then return nil, t.why end   -- null: the provider could not look
    return t.list, t.why, t.decided == true
end

--- ReadAnimWithheld(id) -> why|nil, known. why = its pack is off, or adult content is off; known false = the native
--- is missing, or its manifest does not hold the id.
function NCN.ReadAnimWithheld(id)
    if downMissing('ReadAnimWithheld') then return nil, false end
    local ok, raw = pcall(_nat.ReadAnimWithheld, tostring(id or ''))
    if not ok or type(raw) ~= 'string' then return nil, false end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' or t.known ~= true then return nil, false end
    return t.why, true
end

--- CheckAnimModPresent(id) -> present|nil, known. True while the depot cannot answer yet.
function NCN.CheckAnimModPresent(id)
    if downMissing('CheckAnimModPresent') then return nil, false end
    local ok, r = pcall(_nat.CheckAnimModPresent, tostring(id or ''))
    if not ok then return nil, false end
    return r == true, true
end

--- WriteAnimPackOff(tag, off) -> true | false. A pose pack (a tag) off or back on, this session.
function NCN.WriteAnimPackOff(tag, off)
    if downMissing('WriteAnimPackOff') then return false end
    local ok, r = pcall(_nat.WriteAnimPackOff, tostring(tag or ''), off == true)
    return ok and r == true
end

--- LoadActionMenu() -> rows held | nil, why. Re-reads data/anim_library.json for the menu.
function NCN.LoadActionMenu()
    local missing = downMissing('LoadActionMenu')
    if missing then return nil, missing end
    local ok, n = pcall(_nat.LoadActionMenu)
    if not ok then return nil, 'LoadActionMenu threw: ' .. tostring(n) end
    return n
end

--- LoadPlacedSpots() -> rows held | nil, why. Re-reads data/ncn_spots.json; no file is 0.
function NCN.LoadPlacedSpots()
    local missing = downMissing('LoadPlacedSpots')
    if missing then return nil, missing end
    local ok, n = pcall(_nat.LoadPlacedSpots)
    if not ok then return nil, 'LoadPlacedSpots threw: ' .. tostring(n) end
    return n
end

--- ReadPlacedSpots() -> { row, ... } in file order | nil, why. A row is the file's own {action, x, y, z, yaw, ...}.
function NCN.ReadPlacedSpots()
    local missing = downMissing('ReadPlacedSpots')
    if missing then return nil, missing end
    local ok, raw = pcall(_nat.ReadPlacedSpots)
    if not ok or type(raw) ~= 'string' then return nil, 'ReadPlacedSpots threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'ReadPlacedSpots answered unreadable JSON' end
    return t
end

--- ReadPlacedSpotFor(action, pos, radius) -> {spot, dist, index}|nil, known. radius nil = 30 m.
function NCN.ReadPlacedSpotFor(action, pos, radius)
    if downMissing('ReadPlacedSpotFor') then return nil, false end
    local x, y, z = xyz(pos)
    if not x then return nil, false end
    local ok, raw = pcall(_nat.ReadPlacedSpotFor, tostring(action or ''), x, y, z, tonumber(radius) or 0)
    if not ok or type(raw) ~= 'string' then return nil, false end
    if raw == '' then return nil, true end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, false end
    return t, true
end

--- WritePlacedSpot(idx, vals) -> row | nil, why. vals any of x/y/z/yaw, absolute, world frame. Memory until saved.
function NCN.WritePlacedSpot(idx, vals)
    local missing = downMissing('WritePlacedSpot')
    if missing then return nil, missing end
    local okE, enc = pcall(json.encode, vals or {})
    if not okE then return nil, 'spot values would not encode: ' .. tostring(enc) end
    if enc == '[]' then enc = '{}' end   -- an empty table encodes as an array; no values is still an object
    local ok, raw = pcall(_nat.WritePlacedSpot, math.floor(tonumber(idx) or 0), enc)
    if not ok or type(raw) ~= 'string' then return nil, 'WritePlacedSpot threw: ' .. tostring(raw) end
    if raw == '' then return nil, 'no placed spot ' .. tostring(idx) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'WritePlacedSpot answered unreadable JSON' end
    return t
end

-- ---- which of our poses a body is in (rtti/Natives_PoseRegistry.cpp, anim/PoseRegistry) ------------------------------
local function poseRow(name, ok, raw)
    if not ok or type(raw) ~= 'string' then return nil, false, name .. ' threw: ' .. tostring(raw) end
    if raw == '' then return nil, true end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, false, name .. ' answered unreadable JSON' end
    -- '' is "none" on the native side and TRUE in Lua: an empty wsPath would pick the workspot branch.
    for k, v in pairs(t) do if v == '' then t[k] = nil end end
    return t, true
end

--- WritePose(eid, fields) -> row | nil, why. fields: action ('' ends the pose), side, prop {item, slot} | false
--- (takes it off the row), redress, wsPath, snap, spotKey. Also tells the activity read and the wardrobe.
function NCN.WritePose(eid, fields)
    local missing = downMissing('WritePose')
    if missing then return nil, missing end
    if eid == nil or eid == '' then return nil, 'no eid' end
    local okE, enc = pcall(json.encode, fields or {})
    if not okE then return nil, 'pose fields would not encode: ' .. tostring(enc) end
    if enc == '[]' then enc = '{}' end
    local row, _, why = poseRow('WritePose', pcall(_nat.WritePose, tostring(eid), enc))
    if not row then return nil, why or 'refused' end
    return row
end

--- ReadPose(eid) -> row|nil, known. nil, true = none of ours on this body.
function NCN.ReadPose(eid)
    if downMissing('ReadPose') then return nil, false end
    if eid == nil or eid == '' then return nil, true end
    local row, known = poseRow('ReadPose', pcall(_nat.ReadPose, tostring(eid)))
    return row, known
end

--- DropPose(eid) -> the row it held | nil. Releases their clothes; the caller undoes the prop and redress.
function NCN.DropPose(eid)
    if downMissing('DropPose') then return nil end
    if eid == nil or eid == '' then return nil end
    local row = poseRow('DropPose', pcall(_nat.DropPose, tostring(eid)))
    return row
end


--- UndoPose(eid, keepUndressed) -> {had, action?, prop?{item, ok, why}, fx, redress?{restored, why}, standIn} | nil, why.
--- The pose this body is in, taken down; keepUndressed = the next pose strips them anyway, so no redress.
function NCN.UndoPose(eid, keepUndressed)
    local missing = downMissing('UndoPose')
    if missing then return nil, missing end
    if eid == nil or eid == '' then return nil, 'no eid' end
    local ok, raw = pcall(_nat.UndoPose, tostring(eid), keepUndressed == true)
    if not ok or type(raw) ~= 'string' then return nil, 'UndoPose threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'UndoPose answered unreadable JSON' end
    return t
end

--- SpawnPoseFx(eid, pos, rot, list) -> ids | nil, why. list [{effect, x_off, y_off, z_off}] at a world point, owned by
--- the body (eid nil = nobody's: stop it with StopFx). rot a Quaternion.
function NCN.SpawnPoseFx(eid, pos, rot, list)
    local missing = downMissing('SpawnPoseFx')
    if missing then return nil, missing end
    local x, y, z = xyz(pos)
    if not x then return nil, 'no position' end
    local okE, enc = pcall(json.encode, list or {})
    if not okE then return nil, 'the effect list would not encode: ' .. tostring(enc) end
    local qi, qj, qk, qr = 0, 0, 0, 1
    if rot then qi, qj, qk, qr = rot.i or 0, rot.j or 0, rot.k or 0, rot.r or 1 end
    local ok, raw = pcall(_nat.SpawnPoseFx, tostring(eid or ''), x, y, z, qi, qj, qk, qr, enc)
    if not ok or type(raw) ~= 'string' then return nil, 'SpawnPoseFx threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'SpawnPoseFx answered unreadable JSON' end
    return t.ids or {}, t.why
end

--- StopPoseFx(eid) -> how many of this body's pose effects were stopped.
function NCN.StopPoseFx(eid)
    if downMissing('StopPoseFx') then return 0 end
    local ok, n = pcall(_nat.StopPoseFx, tostring(eid or ''))
    if not ok then
        print('[NCN] StopPoseFx threw: ' .. tostring(n))
        return 0
    end
    return tonumber(n) or 0
end

--- StopFx(id) -> true | false (not held: stopped already, or from a world we left).
function NCN.StopFx(id)
    if downMissing('StopFx') then return false end
    local ok, r = pcall(_nat.StopFx, math.floor(tonumber(id) or 0))
    if not ok then
        print('[NCN] StopFx threw: ' .. tostring(r))
        return false
    end
    return r == true
end

local _poseRunDone = {}   -- [cb] = { fn = fn(outcome, why, lines, eid), epoch = the session epoch it was started in }
local _poseRunSeq  = 0

--- PoseRunDone(ev): the `pose.run` event. A run from a world we left is dropped with its callback.
function NCN.PoseRunDone(ev)
    local row = _poseRunDone[ev.cb]
    _poseRunDone[ev.cb] = nil
    if type(row) ~= 'table' then return end
    local here = NCN.SessionEpoch()
    if here ~= nil and ev.epoch ~= nil and here ~= tonumber(ev.epoch) then return end
    local ok, err = pcall(row.fn, ev.outcome, ev.why, ev.lines or {}, ev.eid)
    if not ok then print(('[NCN][pose] %s: onDone threw: %s'):format(tostring(ev.cb), tostring(err))) end
end

--- ForgetPoseRuns(): callbacks of an older session's runs. A load empties the DLL's runs with no end to send.
function NCN.ForgetPoseRuns()
    local here = NCN.SessionEpoch()
    for cb, row in pairs(_poseRunDone) do
        if here == nil or row.epoch ~= here then _poseRunDone[cb] = nil end
    end
end

-- A PAIRED SCENE IS THE DLL'S RUN (anim/ScenePlay): asks, entry handoff, arrival, host, mount, a sequence's holds,
-- the release. Lua keeps only the caller's callback, by tag, until a final event spends it.
local _scenePlays  = {}   -- [cb] = { fn = fn(ev), epoch }
local _scenePlaySeq = 0

local function scenePlayAnswer(name, ok, raw)
    if not ok or type(raw) ~= 'string' then return nil, name .. ' threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, name .. ' answered unreadable JSON' end
    return t
end

local function scenePlayCb(onEvent)
    _scenePlaySeq = _scenePlaySeq + 1
    local cb = 'scene#' .. _scenePlaySeq
    if type(onEvent) == 'function' then _scenePlays[cb] = { fn = onEvent, epoch = (NCN.SessionEpoch()) } end
    return cb
end

--- StartScenePlay(lead, follower, spec, onEvent) -> {ok, how, why, lines, sceneId} | nil, why. spec: {id} | {steps,
--- loop, hold}, camera, place, spot, tune {id: {x,y,z,yaw}}, forceVisible. onEvent(ev) on every `scene.play` for it:
--- ev {outcome = mounted | step | refused | cancelled | gone, why, lines, final, sceneId}.
function NCN.StartScenePlay(lead, follower, spec, onEvent)
    local missing = downMissing('StartScenePlay')
    if missing then return nil, missing end
    local okE, enc = pcall(json.encode, spec or {})
    if not okE then return nil, 'the scene spec would not encode: ' .. tostring(enc) end
    local cb = scenePlayCb(onEvent)
    local t, why = scenePlayAnswer('StartScenePlay', pcall(_nat.StartScenePlay, tostring(lead or ''),
                                                          tostring(follower or ''), enc, cb))
    if not t or t.ok ~= true then _scenePlays[cb] = nil end
    return t, why
end

--- StopScenePlay(eid, why, onEvent) -> {ok, how, why, lines, sceneId} | nil, why. Either actor; the release comes as
--- `scene.play` released (standIn, hostTag: V's stand-in goes before its host), or refused after every retry.
function NCN.StopScenePlay(eid, why, onEvent)
    local missing = downMissing('StopScenePlay')
    if missing then return nil, missing end
    local cb = scenePlayCb(onEvent)
    local t, whyT = scenePlayAnswer('StopScenePlay', pcall(_nat.StopScenePlay, tostring(eid or ''), tostring(why or ''), cb))
    -- Only a queued retry holds the stop's callback; every other answer is its last word.
    if not t or t.how ~= 'release retry queued' then _scenePlays[cb] = nil end
    return t, whyT
end

--- ReadScenePlay(eid) -> {stage, sceneId, pose, sequence?{step, next, of, id}} | nil (none), nil, why (could not ask).
function NCN.ReadScenePlay(eid)
    local missing = downMissing('ReadScenePlay')
    if missing then return nil, missing end
    local ok, raw = pcall(_nat.ReadScenePlay, tostring(eid or ''))
    if not ok then return nil, 'ReadScenePlay threw: ' .. tostring(raw) end
    if raw == nil or raw == '' then return nil end
    return scenePlayAnswer('ReadScenePlay', true, raw)
end

--- ScenePlayDone(ev): the `scene.play` event. A final one spends its callback; one from a world we left is dropped.
function NCN.ScenePlayDone(ev)
    local row = _scenePlays[ev.cb]
    if ev.final == true then _scenePlays[ev.cb] = nil end
    if type(row) ~= 'table' then return end
    local here = NCN.SessionEpoch()
    if here ~= nil and ev.epoch ~= nil and here ~= tonumber(ev.epoch) then return end
    local ok, err = pcall(row.fn, ev)
    if not ok then print(('[NCN][scene] %s: onEvent threw: %s'):format(tostring(ev.cb), tostring(err))) end
end

--- ForgetScenePlays(): callbacks of an older session's scenes. A load empties the DLL's runs with nothing sent.
function NCN.ForgetScenePlays()
    local here = NCN.SessionEpoch()
    for cb, row in pairs(_scenePlays) do
        if here == nil or row.epoch ~= here then _scenePlays[cb] = nil end
    end
end

-- The paired-scene record (anim/SceneRegistry). A row is {id, lead, follower, leadKey, followerKey, action, surface,
-- camera, announced, double, host?, anchor?}; actors are eid strings.
local function sceneJson(name, ok, raw)
    if not ok or type(raw) ~= 'string' then return nil, name .. ' threw: ' .. tostring(raw) end
    if raw == '' then return nil, nil end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, name .. ' answered unreadable JSON' end
    return t
end

--- CheckSceneBegin(leadEid, followerEid) -> true | false, why. nil, why = could not ask.
function NCN.CheckSceneBegin(lead, follower)
    local missing = downMissing('CheckSceneBegin')
    if missing then return nil, missing end
    local ok, why = pcall(_nat.CheckSceneBegin, tostring(lead or ''), tostring(follower or ''))
    if not ok or type(why) ~= 'string' then return nil, 'CheckSceneBegin threw: ' .. tostring(why) end
    if why == '' then return true end
    return false, why
end

--- BeginScene(leadEid, followerEid, camera, standIn) -> row | nil, why.
function NCN.BeginScene(lead, follower, camera, standIn)
    local missing = downMissing('BeginScene')
    if missing then return nil, missing end
    local t, why = sceneJson('BeginScene', pcall(_nat.BeginScene, tostring(lead or ''), tostring(follower or ''),
                                                 tostring(camera or ''), standIn == true))
    if not t then return nil, why end
    if t.id == nil then return nil, tostring(t.why or 'refused') end
    return t
end

--- ReadScene(eid) / ReadSceneById(id) -> row | nil. nil, why = could not ask.
function NCN.ReadScene(eid)
    local missing = downMissing('ReadScene')
    if missing then return nil, missing end
    return sceneJson('ReadScene', pcall(_nat.ReadScene, tostring(eid or '')))
end
--- CheckSceneWithV(body) -> withV, known. Is `body` in a paired scene opposite V or V's stand-in (was
--- AnimLibrary.SyncedPartner + ActorKeyOf). known false = could not ask, said once per reason.
local _withVUnasked = nil
function NCN.CheckSceneWithV(body)
    local eid = IsDefined(body) and eidMod().Of(body) or nil
    if not eid then return false, true end
    local missing = downMissing('CheckSceneWithV')
    local ok, r
    if not missing then ok, r = pcall(_nat.CheckSceneWithV, eid) end
    if missing or not ok then
        local why = missing or ('threw: ' .. tostring(r))
        if _withVUnasked ~= why then
            _withVUnasked = why
            print('[NCN][scene] whether a scene is with V was not read -- ' .. why)
        end
        return false, false
    end
    return r == true, true
end
function NCN.ReadSceneById(id)
    local missing = downMissing('ReadSceneById')
    if missing then return nil, missing end
    return sceneJson('ReadSceneById', pcall(_nat.ReadSceneById, math.floor(tonumber(id) or 0)))
end

--- ReadSceneCount() -> how many scenes run | nil, why. The per-frame question, without the rows.
function NCN.ReadSceneCount()
    local missing = downMissing('ReadSceneCount')
    if missing then return nil, missing end
    local ok, n = pcall(_nat.ReadSceneCount)
    if not ok then return nil, 'ReadSceneCount threw: ' .. tostring(n) end
    return tonumber(n) or 0
end

--- ReadScenes() -> {max, rows} | nil, why.
function NCN.ReadScenes()
    local missing = downMissing('ReadScenes')
    if missing then return nil, missing end
    return sceneJson('ReadScenes', pcall(_nat.ReadScenes))
end

--- WriteScene(id, fields) -> row | nil, why. fields: action, surface, anchor | false, host {eid, x, y, z, rot?} | false.
function NCN.WriteScene(id, fields)
    local missing = downMissing('WriteScene')
    if missing then return nil, missing end
    local okE, enc = pcall(json.encode, fields or {})
    if not okE then return nil, 'the scene fields would not encode: ' .. tostring(enc) end
    return sceneJson('WriteScene', pcall(_nat.WriteScene, math.floor(tonumber(id) or 0), enc))
end

--- ClaimSceneNews(id, nature) -> true the first time this scene shows a pose of that nature.
function NCN.ClaimSceneNews(id, nature)
    if downMissing('ClaimSceneNews') then return false end
    local ok, r = pcall(_nat.ClaimSceneNews, math.floor(tonumber(id) or 0), tostring(nature or ''))
    if not ok then
        print('[NCN] ClaimSceneNews threw: ' .. tostring(r))
        return false
    end
    return r == true
end

--- EndScene(id, why) -> the row it ended | nil (none, or nil, why = could not ask).
function NCN.EndScene(id, why)
    local missing = downMissing('EndScene')
    if missing then return nil, missing end
    return sceneJson('EndScene', pcall(_nat.EndScene, math.floor(tonumber(id) or 0), tostring(why or '')))
end

--- ClearScenes() -> the rows it cleared | nil, why. The world sweep, contact and body sound with it.
function NCN.ClearScenes()
    local missing = downMissing('ClearScenes')
    if missing then return nil, missing end
    return sceneJson('ClearScenes', pcall(_nat.ClearScenes))
end

--- ReadDeadScenes() -> ids of scenes with an actor no longer in the world | nil, why.
function NCN.ReadDeadScenes()
    local missing = downMissing('ReadDeadScenes')
    if missing then return nil, missing end
    return sceneJson('ReadDeadScenes', pcall(_nat.ReadDeadScenes))
end

--- PlayGlitch(pos, rot, seconds) -> effects spawned. The small glitch over a pose snap, stopped by the DLL.
function NCN.PlayGlitch(pos, rot, seconds)
    if downMissing('PlayGlitch') then return 0 end
    local x, y, z = xyz(pos)
    if not x then return 0 end
    local qi, qj, qk, qr = 0, 0, 0, 1
    if rot then qi, qj, qk, qr = rot.i or 0, rot.j or 0, rot.k or 0, rot.r or 1 end
    local ok, n = pcall(_nat.PlayGlitch, x, y, z, qi, qj, qk, qr, tonumber(seconds) or 1.2)
    if not ok then
        print('[NCN] PlayGlitch threw: ' .. tostring(n))
        return 0
    end
    return tonumber(n) or 0
end

--- ReadPoseSpot(id, opts) -> {spot?, why?, lines} | nil, why. Where action `id` happens for somebody at opts x/y/z.
function NCN.ReadPoseSpot(id, opts)
    local missing = downMissing('ReadPoseSpot')
    if missing then return nil, missing end
    local okE, enc = pcall(json.encode, opts or {})
    if not okE then return nil, 'the spot options would not encode: ' .. tostring(enc) end
    local ok, raw = pcall(_nat.ReadPoseSpot, tostring(id or ''), enc)
    if not ok or type(raw) ~= 'string' then return nil, 'ReadPoseSpot threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'ReadPoseSpot answered unreadable JSON' end
    return t
end

--- CheckPoseHost(tag) -> 'owned' | 'gone' | 'none' | nil (could not ask).
function NCN.CheckPoseHost(tag)
    if downMissing('CheckPoseHost') then return nil end
    local ok, r = pcall(_nat.CheckPoseHost, tostring(tag or ''))
    if not ok or type(r) ~= 'string' or r == '' then return nil end
    return r
end

--- SavePlacedSpots() -> true, path | false, why.
function NCN.SavePlacedSpots()
    local missing = downMissing('SavePlacedSpots')
    if missing then return false, missing end
    local t, why = decodeAnswer(pcall(_nat.SavePlacedSpots))
    if not t then return false, why end
    return true, tostring(t.path or '')
end

--- WriteMarker(key, kind, who, note, pos) -> true | false, why. A second write on one key moves it.
function NCN.WriteMarker(key, kind, who, note, pos)
    if _nat.WriteMarker == nil then return false, 'NCN_WriteMarker not registered -- old DLL?' end
    local x, y, z = xyz(pos)
    if not x then return false, tostring(key) .. ' has no usable position' end
    local t, why = decodeAnswer(pcall(_nat.WriteMarker, tostring(key or ''), tostring(kind or ''),
                                      tostring(who or ''), tostring(note or ''), x, y, z))
    if not t then return false, why end
    return true
end

--- MoveMarker(key, pos) -> bool. Repositions without re-registering; false when the key is not up.
function NCN.MoveMarker(key, pos)
    if _nat.MoveMarker == nil then return false end
    local x, y, z = xyz(pos)
    if not x then return false end
    local ok, done = pcall(_nat.MoveMarker, tostring(key or ''), x, y, z)
    return ok and done == true
end

--- DropMarker(key) -> bool. False when it was not up, or the map would not let it go.
function NCN.DropMarker(key)
    if _nat.DropMarker == nil then return false end
    local ok, done = pcall(_nat.DropMarker, tostring(key or ''))
    return ok and done == true
end

-- A failed clear must not read as an empty map: it says so, since 0 is also "nothing was up".
local function dropCount(name, ...)
    if _nat[name] == nil then
        print('[NCN][marker] NCN_' .. name .. ' is missing (old DLL) -- markers may still be on the map')
        return 0
    end
    local ok, n = pcall(_nat[name], ...)
    if not ok or type(n) ~= 'number' then
        print('[NCN][marker] NCN_' .. name .. ' failed -- ' .. tostring(n))
        return 0
    end
    return n
end

--- DropMarkerKind(kind) -> how many went.
function NCN.DropMarkerKind(kind) return dropCount('DropMarkerKind', tostring(kind or '')) end

--- DropMarkers() -> how many went, of every kind.
function NCN.DropMarkers() return dropCount('DropMarkers') end

--- ReadMarkers() -> {{key, kind, who, note, x, y, z}} | nil, why.
function NCN.ReadMarkers()
    if _nat.ReadMarkers == nil then return nil, 'NCN_ReadMarkers not registered -- old DLL?' end
    local ok, raw = pcall(_nat.ReadMarkers)
    if not ok or type(raw) ~= 'string' then return nil, 'call threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- ---- an NPC puts a pin on V's map (world/PinShare; npc-location-service.md §6.5) -----------------------------
-- The pins are titled with the name V may see, and sharing discloses it: the native's rule, not the caller's.
local function pinEid(body)
    return (body ~= nil and IsDefined(body)) and (eidMod().Of(body) or '') or ''
end

--- WriteSharePin(npcId, body, note, at) -> who | nil, why. Their body when here, else `at` {x, y, z?} (where they
--- were last seen); `who` is the name the pin is titled with. A second share moves the pin.
function NCN.WriteSharePin(npcId, body, note, at)
    local missing = downMissing('WriteSharePin')
    if missing then return nil, missing end
    local atS = '{}'
    if type(at) == 'table' then
        local okE, enc = pcall(json.encode, { x = at.x, y = at.y, z = at.z })
        if okE then atS = enc end
    end
    local t, why = decodeAnswer(pcall(_nat.WriteSharePin, tostring(npcId or ''), pinEid(body), tostring(note or ''), atS))
    if not t then return nil, why end
    return tostring(t.who or ''), nil
end

--- WriteShareAddress(npcId, body, field, note) -> who, prose | nil, why. field 'home' | 'work', off their own sheet;
--- refused when it holds no coordinate. body nil = they are not here.
function NCN.WriteShareAddress(npcId, body, field, note)
    local missing = downMissing('WriteShareAddress')
    if missing then return nil, missing end
    local t, why = decodeAnswer(pcall(_nat.WriteShareAddress, tostring(npcId or ''), pinEid(body), tostring(field or ''),
                                      tostring(note or '')))
    if not t then return nil, why end
    return tostring(t.who or ''), tostring(t.prose or '')
end

--- DropPersonPins(npcId) -> any | nil, why. Where they are, home and work; false = none was up, nil = could not ask.
function NCN.DropPersonPins(npcId)
    local missing = downMissing('DropPersonPins')
    if missing then return nil, missing end
    local ok, r = pcall(_nat.DropPersonPins, tostring(npcId or ''))
    if not ok then return nil, 'call threw: ' .. tostring(r) end
    return r == true
end

--- ReadPersonPins() -> { {npcId, who, note} } | nil, why. People only; nil = could not ask, {} = nobody pinned.
function NCN.ReadPersonPins()
    local missing = downMissing('ReadPersonPins')
    if missing then return nil, missing end
    local ok, raw = pcall(_nat.ReadPersonPins)
    if not ok or type(raw) ~= 'string' then return nil, 'call threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- ---- one AI command sent to one body now, by id (rtti/Natives_Commands.cpp; was npc/Commands.lua) -------
-- A body or its eid string; the command stays in the DLL and Lua holds its id. A command sent while another
-- runs replaces it -- sequenced orders go through NCN.GiveOrders.

local function cmdEid(body)
    if type(body) == 'string' then return body ~= '' and body or nil end
    if body == nil then return nil end
    local ok, eid = pcall(function() return eidMod().Of(body) end)
    return ok and eid or nil
end

-- A {ok, id} | {why} reply -> id | nil, why.
local function sentId(name, ok, raw)
    if not ok or type(raw) ~= 'string' then return nil, name .. ' threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, name .. ' answered unreadable JSON' end
    if t.ok ~= true then return nil, tostring(t.why or 'refused') end
    -- Sent, but no id to cancel it by: nil, never a 0 a caller would store and never release.
    local id = tonumber(t.id)
    if not id or id <= 0 then return nil, name .. ': sent, but its id would not read' end
    return id
end

local function jsonCall(name, ...)
    if _nat[name] == nil then return nil, 'NCN_' .. name .. ' not registered -- old DLL?' end
    local ok, raw = pcall(_nat[name], ...)
    if not ok or type(raw) ~= 'string' then return nil, name .. ' threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, name .. ' answered unreadable JSON' end
    return t
end

-- ONE BODY'S POSE IS THE DLL'S (anim/PosePerform, rtti/Natives_PosePerform.cpp; was AnimLibrary.lua's Perform).

--- StartPose(eid, id, opts, onDone) -> {ok, msg, lines, yaw?, ends} | nil, why. opts {here, place, clip, wsPath, hostTag,
--- snap, faceAt{x,y,z}, faceYawOffset, prop{item, slot}}. onDone(outcome, why, lines, eid) on the run's `pose.run`
--- event, only when one will come.
function NCN.StartPose(eid, id, opts, onDone)
    local missing = downMissing('StartPose')
    if missing then return nil, missing end
    local okE, enc = pcall(json.encode, opts or {})
    if not okE then return nil, 'the pose options would not encode: ' .. tostring(enc) end
    _poseRunSeq = _poseRunSeq + 1
    local cb = 'pose#' .. _poseRunSeq
    local t, why = jsonCall('StartPose', tostring(eid or ''), tostring(id or ''), enc, cb)
    if t and t.ends == true and type(onDone) == 'function' then
        _poseRunDone[cb] = { fn = onDone, epoch = (NCN.SessionEpoch()) }
    end
    return t, why
end

--- StopPose(eid, why, onEvent) -> {ok, msg, lines, scene?} | nil, why. A pair member stops the pair: its end is a
--- `scene.play` event for onEvent, as StopScenePlay's.
function NCN.StopPose(eid, why, onEvent)
    local missing = downMissing('StopPose')
    if missing then return nil, missing end
    local cb = scenePlayCb(onEvent)
    local t, whyT = jsonCall('StopPose', tostring(eid or ''), tostring(why or ''), cb)
    if not t or t.how ~= 'release retry queued' then _scenePlays[cb] = nil end
    return t, whyT
end

--- RefacePose(eid, aim) -> {ok, msg} | nil, why. Turn somebody mid-pose to face a point by re-hosting them.
function NCN.RefacePose(eid, aim)
    if type(aim) ~= 'table' then return nil, 'no aim' end
    return jsonCall('RefacePose', tostring(eid or ''), tonumber(aim.x) or 0.0, tonumber(aim.y) or 0.0, tonumber(aim.z) or 0.0)
end

--- ForgetPoseBody(eid) -> Bool. A body about to be deleted: its host, pose row and scene, before the delete.
function NCN.ForgetPoseBody(eid)
    if downMissing('ForgetPoseBody') then return false end
    local ok, r = pcall(_nat.ForgetPoseBody, tostring(eid or ''))
    if not ok then print('[NCN] ForgetPoseBody threw: ' .. tostring(r)) end
    return ok and r == true
end

--- WriteServiceBody(eid, on) -> Bool. A body spawned to be filmed: its poses announce to nobody.
function NCN.WriteServiceBody(eid, on)
    if downMissing('WriteServiceBody') then return false end
    local ok, r = pcall(_nat.WriteServiceBody, tostring(eid or ''), on == true)
    if not ok then print('[NCN] WriteServiceBody threw: ' .. tostring(r)) end
    return ok and r == true
end

--- CheckHostOwned(tag) -> Bool. The reaper's question; true when the DLL is unsure, or cannot be asked.
function NCN.CheckHostOwned(tag)
    if downMissing('CheckHostOwned') then return true end
    local ok, r = pcall(_nat.CheckHostOwned, tostring(tag or ''))
    if not ok then
        print('[NCN] CheckHostOwned threw: ' .. tostring(r))
        return true
    end
    return r == true
end

--- ReadPlaying(eid) -> {source, id?, label, tags?, side?, animName?, vehicle?, seat?, isDriver?} | nil (nothing).
function NCN.ReadPlaying(eid)
    if downMissing('ReadPlaying') then return nil end
    local ok, raw = pcall(_nat.ReadPlaying, tostring(eid or ''))
    if not ok then
        print('[NCN] ReadPlaying threw: ' .. tostring(raw))
        return nil
    end
    if type(raw) ~= 'string' or raw == '' then return nil end
    local okd, t = pcall(json.decode, raw)
    return (okd and type(t) == 'table') and t or nil
end

--- WriteTune(id, dx, dy, dz, dyaw) / ReadTune(id) -> {x, y, z, yaw} | nil, why; ClearTune(id). The session nudge.
function NCN.WriteTune(id, dx, dy, dz, dyaw)
    return jsonCall('WriteTune', tostring(id or ''), tonumber(dx) or 0.0, tonumber(dy) or 0.0, tonumber(dz) or 0.0,
                    tonumber(dyaw) or 0.0)
end
function NCN.ReadTune(id) return jsonCall('ReadTune', tostring(id or '')) end
function NCN.ClearTune(id)
    if downMissing('ClearTune') then return false end
    return pcall(_nat.ClearTune, tostring(id or '')) == true
end

--- ReadLastFurniture() -> the last furniture pose performed, or nil.
function NCN.ReadLastFurniture()
    if downMissing('ReadLastFurniture') then return nil end
    local ok, r = pcall(_nat.ReadLastFurniture)
    return (ok and type(r) == 'string' and r ~= '') and r or nil
end

--- ReadAnimActor(eid) -> {isV, isStandIn, isNpc, npcId, name, key} | nil, why. Who a body is to a pose.
function NCN.ReadAnimActor(eid) return jsonCall('ReadAnimActor', tostring(eid or '')) end

--- ReadHostTransform(id, spot) -> {x, y, z, qi, qj, qk, qr} | nil, why. Where `id` would be hosted at `spot`.
function NCN.ReadHostTransform(id, spot)
    local okE, enc = pcall(json.encode, spot or {})
    if not okE then return nil, 'the spot would not encode' end
    local t, why = jsonCall('ReadHostTransform', tostring(id or ''), enc)
    if t and t.x == nil then return nil, 'unknown action ' .. tostring(id) end
    return t, why
end

--- ReadAuthoringSpots(at, radius, aiOnly) -> [spot] | nil, why. The authoring panel's spots, nearest first.
function NCN.ReadAuthoringSpots(at, radius, aiOnly)
    if type(at) ~= 'table' then return nil, 'no position' end
    return jsonCall('ReadAuthoringSpots', tonumber(at.x) or 0.0, tonumber(at.y) or 0.0, tonumber(at.z) or 0.0,
                    tonumber(radius) or 25.0, aiOnly == true)
end

--- ReadActionRows(have) -> {version, rows} | nil (have is current) | nil, why. The manifest's rows, the DLL's parse.
function NCN.ReadActionRows(have)
    local missing = downMissing('ReadActionRows')
    if missing then return nil, missing end
    local ok, raw = pcall(_nat.ReadActionRows, math.floor(tonumber(have) or 0))
    if not ok or type(raw) ~= 'string' then return nil, 'ReadActionRows threw: ' .. tostring(raw) end
    if raw == '' then return nil end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'ReadActionRows answered unreadable JSON' end
    return t
end

--- ReadPoseLabel(id, side) -> what a pose IS, for whoever has to choose one. The id itself when unanswered.
function NCN.ReadPoseLabel(id, side)
    if downMissing('ReadPoseLabel') then return tostring(id or '') end
    local ok, r = pcall(_nat.ReadPoseLabel, tostring(id or ''), tostring(side or ''))
    return (ok and type(r) == 'string') and r or tostring(id or '')
end

--- CheckBodyFree(eid) -> "" free | why not | nil (could not ask). Dead, the busy state, a quest scene.
function NCN.CheckBodyFree(eid)
    if downMissing('CheckBodyFree') then return nil end
    local ok, r = pcall(_nat.CheckBodyFree, tostring(eid or ''))
    if not ok or type(r) ~= 'string' then
        print('[NCN] CheckBodyFree threw: ' .. tostring(r))
        return nil
    end
    return r
end

--- CheckConsent(actorEid, targetEid, opts) -> {ok, why, tier} | nil, why. opts: targetIsPlayer, physicalOnly, actorId,
--- actorName, targetId, targetName.
function NCN.CheckConsent(actor, target, opts)
    local okE, enc = pcall(json.encode, opts or {})
    if not okE then return nil, 'the consent options would not encode' end
    return jsonCall('CheckConsent', tostring(actor or ''), tostring(target or ''), enc)
end

--- ReadWorkspotMatch(strings) -> id, selfPlay | nil, false. Which of our actions a vanilla workspot is.
function NCN.ReadWorkspotMatch(strings)
    if type(strings) ~= 'table' or downMissing('ReadWorkspotMatch') then return nil, false end
    local okE, enc = pcall(json.encode, strings)
    if not okE then return nil, false end
    local ok, raw = pcall(_nat.ReadWorkspotMatch, enc)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil, false end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, false end
    return t.id, t.selfPlay == true
end

--- WriteTimeSkip(minutes, where, summary) -> true | nil, why. Our narrative cut: where 'here' | 'outside', V's party
--- along. The why is a sentence.
function NCN.WriteTimeSkip(minutes, where, summary)
    if _nat.WriteTimeSkip == nil then return nil, 'NCN_WriteTimeSkip not registered -- old DLL?' end
    local ok, why = pcall(_nat.WriteTimeSkip, tonumber(minutes) or 0, tostring(where or 'here'), tostring(summary or ''))
    if not ok or type(why) ~= 'string' then return nil, 'WriteTimeSkip threw: ' .. tostring(why) end
    if why ~= '' then return nil, why end
    return true
end

--- ReadTimeSkip() -> {busy, phase, last?, outside?} | nil, why.
function NCN.ReadTimeSkip() return jsonCall('ReadTimeSkip') end

--- SendMove(body, pos, distance, gait, straight, label) -> id | nil, why. gait 'walk' | 'run' | 'sprint' (default
--- run); straight ignores the navmesh; label names the walker on the move trace.
function NCN.SendMove(body, pos, distance, gait, straight, label)
    if _nat.SendMove == nil then return nil, 'NCN_SendMove not registered -- old DLL?' end
    local eid = cmdEid(body)
    if not eid then return nil, 'no body' end
    local x, y, z = xyz(pos)
    if not x then return nil, 'no usable destination' end
    return sentId('SendMove', pcall(_nat.SendMove, eid, x, y, z, tonumber(distance) or 1.0,
                                    type(gait) == 'string' and gait or 'run', straight == true, tostring(label or '')))
end

--- SendTeleport(body, pos, yaw, reason) -> id | nil, why. Refused without a reason; pos nil = onto their own
--- feet (empties the command slot), yaw nil = the one they have.
function NCN.SendTeleport(body, pos, yaw, reason)
    if _nat.SendTeleport == nil then return nil, 'NCN_SendTeleport not registered -- old DLL?' end
    local eid = cmdEid(body)
    if not eid then return nil, 'no body' end
    local x, y, z = xyz(pos)
    return sentId('SendTeleport', pcall(_nat.SendTeleport, eid, x or 0.0, y or 0.0, z or 0.0, x ~= nil,
                                        tonumber(yaw) or 0.0, type(yaw) == 'number', tostring(reason or '')))
end

--- SendHold(body, seconds) -> id | nil, why.
function NCN.SendHold(body, seconds)
    if _nat.SendHold == nil then return nil, 'NCN_SendHold not registered -- old DLL?' end
    local eid = cmdEid(body)
    if not eid then return nil, 'no body' end
    return sentId('SendHold', pcall(_nat.SendHold, eid, tonumber(seconds) or 1.0))
end

--- SendHoldAt(body, at, facing) -> id | nil, why. Stands there facing `facing` until CancelCommand.
function NCN.SendHoldAt(body, at, facing)
    if _nat.SendHoldAt == nil then return nil, 'NCN_SendHoldAt not registered -- old DLL?' end
    local eid = cmdEid(body)
    local ax, ay, az = xyz(at)
    local fx, fy, fz = xyz(facing)
    if not (eid and ax and fx) then return nil, 'no body, or no point to hold or face' end
    return sentId('SendHoldAt', pcall(_nat.SendHoldAt, eid, ax, ay, az, fx, fy, fz))
end

--- CancelCommand(body, id) -> bool.
function NCN.CancelCommand(body, id)
    local eid = cmdEid(body)
    if _nat.CancelCommand == nil or not eid or type(id) ~= 'number' or id <= 0 then return false end
    local ok, done = pcall(_nat.CancelCommand, eid, id)
    return ok and done == true
end

--- ReadCommand(body, id) -> active | nil. nil = could not ask, which is not "no".
function NCN.ReadCommand(body, id)
    local eid = cmdEid(body)
    if not eid or type(id) ~= 'number' or id <= 0 then return nil end
    local t = jsonCall('ReadCommand', eid, id)
    if not (t and t.known == true) then return nil end
    return t.active == true
end

--- ReadLiveCommand(body, class) -> id | nil, state, known. The command of that class (or a subclass) they carry.
function NCN.ReadLiveCommand(body, class)
    local eid = cmdEid(body)
    if not eid or type(class) ~= 'string' then return nil, nil, false end
    local t = jsonCall('ReadLiveCommand', eid, class)
    if not (t and t.known == true) then return nil, nil, false end
    return tonumber(t.id), t.state, true
end

--- WritePosture(body, state) -> applied, was | why. state 'Relaxed' | 'Combat' | ...; `was` the one it left.
function NCN.WritePosture(body, state)
    local eid = cmdEid(body)
    if not eid then return false, 'no body' end
    local t, why = jsonCall('WritePosture', eid, tostring(state or ''))
    if not t then return false, why end
    if t.ok == true then return true, t.was end
    return false, tostring(t.why or 'refused')
end

--- WriteCalm(body) -> {ok, threats, posture, defense, upperBody} | nil, why. Out of a fight's frame of mind.
function NCN.WriteCalm(body)
    local eid = cmdEid(body)
    if not eid then return nil, 'no body' end
    return jsonCall('WriteCalm', eid)
end

--- CheckPath(body, from, to, snapM) -> {ok, dest, status, snapBy, lengthM, waypointCount}. body nil asks the
--- human mesh. status: reachable | no-path (...) | off-navmesh (...) | no-nav | the call's own failure.
function NCN.CheckPath(body, from, to, snapM)
    local fx, fy, fz = xyz(from)
    local tx, ty, tz = xyz(to)
    if not (fx and tx) then return { ok = false, dest = to, status = 'no-nav' } end
    local t, why = jsonCall('CheckPath', body and cmdEid(body) or '', fx, fy, fz, tx, ty, tz, tonumber(snapM) or 3.0)
    if not t then return { ok = false, dest = to, status = 'could not ask: ' .. tostring(why) } end
    local at = type(t.at) == 'table' and { x = t.at[1], y = t.at[2], z = t.at[3] } or to
    return { ok = t.ok == true, dest = at, status = t.status, snapBy = t.snapBy, lengthM = t.lengthM,
             waypointCount = t.waypoints }
end

--- SnapToNavmesh(pos, radiusM, body) -> {x, y, z} | nil. With a body, its agent; else anyone human-sized.
function NCN.SnapToNavmesh(pos, radiusM, body)
    local x, y, z = xyz(pos)
    if not x then return nil end
    local t = jsonCall('SnapToNavmesh', body and cmdEid(body) or '', x, y, z, tonumber(radiusM) or 3.0)
    if not (t and t.ok == true and type(t.at) == 'table') then return nil end
    return { x = t.at[1], y = t.at[2], z = t.at[3] }
end

--- ReadPolicy(body) -> string. The behaviour tree's and the move policy's account of a body, one line.
function NCN.ReadPolicy(body)
    local eid = cmdEid(body)
    if _nat.ReadPolicy == nil then return '[NCN_ReadPolicy not registered -- old DLL?]' end
    if not eid then return '[no body]' end
    local ok, s = pcall(_nat.ReadPolicy, eid)
    return (ok and type(s) == 'string') and s or ('[ReadPolicy threw: ' .. tostring(s) .. ']')
end

--- StartBodyTurn(body, aim, label) -> turned, why, delta. A body of ours turned to face `aim` (ai/BodyTurn): the
--- gate, the step, the rotate and a follower's follow put back are the DLL's. turned nil = could not ask.
function NCN.StartBodyTurn(body, aim, label)
    local eid = cmdEid(body)
    if not eid then return false, 'no-body' end
    local x, y, z = xyz(aim)
    if not x then return false, 'no-aim' end
    local t, why = jsonCall('StartBodyTurn', eid, x, y, z, tostring(label or ''))
    if not t then return nil, why end
    return t.turned == true, tostring(t.why), tonumber(t.delta)
end

--- ReadBodyTurn() -> {deadband, step, stepM, aimMinM} | nil, why. WriteBodyTurn(deadband, step) -> what it holds.
function NCN.ReadBodyTurn() return jsonCall('ReadBodyTurn') end
function NCN.WriteBodyTurn(deadband, step)
    return jsonCall('WriteBodyTurn', tonumber(deadband) or 0.0, step == true)
end

--- WriteStepDistance(m) -> what it holds | nil. ReadStepDistance() -> m | nil.
function NCN.WriteStepDistance(m)
    if _nat.WriteStepDistance == nil then return nil end
    local ok, v = pcall(_nat.WriteStepDistance, tonumber(m) or 0.0)
    return ok and tonumber(v) or nil
end
function NCN.ReadStepDistance()
    if _nat.ReadStepDistance == nil then return nil end
    local ok, v = pcall(_nat.ReadStepDistance)
    return ok and tonumber(v) or nil
end

--- WriteMoveTrace(on) -> bool | nil. ReadMoveTrace() -> bool | nil (nil = could not ask).
function NCN.WriteMoveTrace(on)
    if _nat.WriteMoveTrace == nil then return nil end
    local ok, v = pcall(_nat.WriteMoveTrace, on == true)
    if not ok then return nil end
    return v == true
end
function NCN.ReadMoveTrace()
    if _nat.ReadMoveTrace == nil then return nil end
    local ok, v = pcall(_nat.ReadMoveTrace)
    if not ok then return nil end
    return v == true
end

-- ---- a line on V's screen (rtti/Natives_Hud.cpp; was phone/GameHUD.lua) -------------------------------------

-- {ok} | {why} -> ok, why; a line that did not land is said once per reason -- captions clear every line.
local _hudSaid = {}
local function hudAnswer(what, t, why)
    if t and t.ok == true then return true end
    why = tostring((t and t.why) or why or 'refused')
    if not _hudSaid[what .. why] then
        _hudSaid[what .. why] = true
        print('[NCN][hud] ' .. what .. ' did not show: ' .. why)
    end
    return false, why
end

--- ShowWarning(text, seconds) -> ok, why. The warning banner. An empty text is refused.
function NCN.ShowWarning(text, seconds)
    if text == nil or text == '' then return false, 'no text' end   -- nothing to say is not a failure
    local t, why = jsonCall('ShowHudMessage', tostring(text or ''), tonumber(seconds) or 0.0, true)
    return hudAnswer('warning', t, why)
end

--- ShowMessage(text, seconds) -> ok, why. The plain on-screen line (the HUD caption's surface).
function NCN.ShowMessage(text, seconds)
    if text == nil or text == '' then return false, 'no text' end
    local t, why = jsonCall('ShowHudMessage', tostring(text or ''), tonumber(seconds) or 0.0, false)
    return hudAnswer('message', t, why)
end

--- ClearMessage() -> ok, why. Takes the on-screen line down before its time runs out.
function NCN.ClearMessage()
    local t, why = jsonCall('ClearHudMessage')
    return hudAnswer('clear', t, why)
end

-- ---- a weapon in hand put on the ground (rtti/Natives_WeaponDrop.cpp) ------------------------------------------

--- DropHeldWeapon() -> ok, why. V's gun on the ground ahead of V; a refusal is already said on screen.
function NCN.DropHeldWeapon()
    local t, why = jsonCall('DropHeldWeapon')
    if not t then return nil, why end
    return t.ok == true, t.why
end

--- DropWeaponOf(body) -> ok, why. An NPC's gun on the ground, their standoff ended, the filed row gone with it.
function NCN.DropWeaponOf(body)
    local eid = IsDefined(body) and eidMod().Of(body) or nil
    if not eid then return nil, 'no body' end
    local t, why = jsonCall('DropWeaponOf', eid)
    if not t then return nil, why end
    return t.ok == true, t.why
end

-- ---- a police stop's officer, once V complies (rtti/Natives_StopActs.cpp; penal-code.md §4b) -----------------

--- SendStopApproach(npcId) -> ok, why. The officer holding the stop walks up to V.
function NCN.SendStopApproach(npcId)
    local t, why = jsonCall('SendStopApproach', tostring(npcId or ''))
    if not t then return nil, why end
    return t.ok == true, t.why
end

--- WriteStopFine(npcId, amount) -> ok, why. A citation on V's card; V's answer reaches the officer's next beat.
function NCN.WriteStopFine(npcId, amount)
    local t, why = jsonCall('WriteStopFine', tostring(npcId or ''), math.floor(tonumber(amount) or 0))
    if not t then return nil, why end
    return t.ok == true, t.why
end

--- WriteStopConfiscate(npcId) -> ok, why. V's gun, in hand or holstered, into the officer's inventory.
function NCN.WriteStopConfiscate(npcId)
    local t, why = jsonCall('WriteStopConfiscate', tostring(npcId or ''))
    if not t then return nil, why end
    return t.ok == true, t.why
end

--- WriteStopWarning(npcId) -> ok, why. The officer lets V go with a verbal warning; the stop is over for V.
function NCN.WriteStopWarning(npcId)
    local t, why = jsonCall('WriteStopWarning', tostring(npcId or ''))
    if not t then return nil, why end
    return t.ok == true, t.why
end

--- WriteStopClear(npcId) -> ok, why. The officer decides V is not the one called in: the call's charges come off.
function NCN.WriteStopClear(npcId)
    local t, why = jsonCall('WriteStopClear', tostring(npcId or ''))
    if not t then return nil, why end
    return t.ok == true, t.why
end

--- WriteStopIdCheck(npcId) -> ok, why. The officer asks V for their ID on the card; V's answer comes later.
function NCN.WriteStopIdCheck(npcId)
    local t, why = jsonCall('WriteStopIdCheck', tostring(npcId or ''))
    if not t then return nil, why end
    return t.ok == true, t.why
end

-- ---- our words in the bubble over a body (rtti/Natives_Overhead.cpp; was turn/Overhead.lua) -----------------

--- ShowOverhead(eid, text, name) -> id | nil, why. Up until HideOverhead: nothing in the game expires it.
function NCN.ShowOverhead(eid, text, name)
    if eid == nil or eid == '' then return nil, 'no body' end
    if text == nil or text == '' then return nil, 'empty text' end
    local t, why = jsonCall('ShowOverhead', tostring(eid), tostring(text), tostring(name or ''))
    if t == nil then return nil, why end
    if t.ok ~= true then return nil, tostring(t.why or 'refused') end
    return t.id
end

--- HideOverhead(id) -> ok, why. An id this world no longer owes is ok, and nothing is written.
function NCN.HideOverhead(id)
    if type(id) ~= 'number' then return false, 'not an id' end
    local t, why = jsonCall('HideOverhead', string.format('%d', id))
    if t == nil then return false, why end
    if t.ok ~= true then return false, tostring(t.why or 'refused') end
    return true
end

--- ClearOverheads() -> n, why. Every bubble of ours still up, taken down; `why` the first refusal.
function NCN.ClearOverheads()
    local t, why = jsonCall('ClearOverheads')
    if t == nil then return 0, why end
    return tonumber(t.n) or 0, t.why
end

--- ReadOverheads() -> [{id, text, eid, ageS}] | nil, why. Our bubbles still up, oldest first.
function NCN.ReadOverheads()
    local t, why = jsonCall('ReadOverheads')
    if t == nil then return nil, why end
    return t.lines or {}
end

-- ---- the paced captions (rtti/Natives_Captions.cpp; was turn/Subtitles.lua) -------------------------------------

-- A list of npcIds as the natives take it; nil when there is none, which is never "everybody".
local function idList(npcIds)
    if type(npcIds) ~= 'table' then return nil end
    local ids = {}
    for _, id in ipairs(npcIds) do
        if type(id) == 'string' and id ~= '' then ids[#ids + 1] = id end
    end
    if #ids == 0 then return nil end
    local ok, enc = pcall(function() return json.encode(ids) end)
    if not ok then return nil end
    return enc
end

-- Said once per native: a stale DLL would otherwise lose every caption without a line.
local _captionSaid = {}
local function captionCall(name, ...)
    local why
    if _nat[name] == nil then
        why = 'native ' .. name .. ' not registered -- old DLL?'
    else
        local ok, r = pcall(_nat[name], ...)
        if ok then return r end
        why = name .. ' threw: ' .. tostring(r)
    end
    if not _captionSaid[name] then
        _captionSaid[name] = true
        print('[NCN][subs] ' .. why)
    end
    return nil, why
end

--- QueueCaption(scope, text, spoken, who) -> ok, why. One line into its speaker's lane: spoken (revealed by its voice
--- cue) or a gesture (the timer's). who = { body, name, npcId, turn, index, lang, original }, all optional; the body
--- (a handle or an eid) is who to hang a bubble over, read now and held as an eid. lang + original (a line said in
--- another language) draw the bubble as vanilla's Kiroshi translation.
function NCN.QueueCaption(scope, text, spoken, who)
    if type(text) ~= 'string' or text == '' then return false, 'no text' end
    who = who or {}
    return captionCall('QueueCaption', tostring(scope or ''), text, tostring(who.npcId or ''), cmdEid(who.body) or '',
                       tostring(who.name or ''), spoken ~= false, tonumber(who.turn) or -1, tonumber(who.index) or -1,
                       tostring(who.lang or ''), tostring(who.original or ''))
end

--- ChangeCaptionScope(newScope, oldScope, npcId) -> moved. The same queued lines under a new name; nothing dropped.
function NCN.ChangeCaptionScope(newScope, oldScope, npcId)
    if newScope == nil then return false end
    return captionCall('ChangeCaptionScope', tostring(newScope),
                       oldScope ~= nil and tostring(oldScope) or '', tostring(npcId or '')) == true
end

--- ClearCaptions(npcIds) -> n, why. These speakers' captions, queued and up; nil = every caption, status and echo.
function NCN.ClearCaptions(npcIds)
    local ids = ''
    if npcIds ~= nil then
        ids = idList(npcIds)
        if ids == nil then return 0 end
    end
    local n, why = captionCall('ClearCaptions', ids)
    return tonumber(n) or 0, why
end

--- DropQueuedCaptions(npcIds) -> n. What they have not said yet; the line in the air keeps its hold.
function NCN.DropQueuedCaptions(npcIds)
    local ids = idList(npcIds)
    if ids == nil then return 0 end
    return tonumber((captionCall('DropQueuedCaptions', ids))) or 0
end

--- CheckCaptionsActive(npcIds) -> active | nil, why. Any of these speakers' captions up or waiting; nil npcIds = anybody.
function NCN.CheckCaptionsActive(npcIds)
    local ids = ''
    if npcIds ~= nil then
        ids = idList(npcIds)
        if ids == nil then return false end
    end
    local r, why = captionCall('CheckCaptionsActive', ids)
    if r == nil then return nil, why end
    return r == true
end

local function statusAnswer(name, ...)
    local t, why = jsonCall(name, ...)
    if t == nil then return false, why end
    if t.ok ~= true then return false, tostring(t.why or 'refused') end
    return true
end

--- ShowStatus(npcId, body, name, text) -> ok, why. A transient line over a person, outside the paced queue.
function NCN.ShowStatus(npcId, body, name, text)
    return statusAnswer('ShowStatus', tostring(npcId or ''), cmdEid(body) or '', tostring(name or ''),
                        tostring(text or ''))
end

--- HideStatus(npcId) -> ok, why. None up is ok; a refused hide keeps it owned.
function NCN.HideStatus(npcId)
    return statusAnswer('HideStatus', tostring(npcId or ''))
end

--- CheckStatusUp(npcId) -> up | nil, why.
function NCN.CheckStatusUp(npcId)
    local r, why = captionCall('CheckStatusUp', tostring(npcId or ''))
    if r == nil then return nil, why end
    return r == true
end

--- ShowPlayerLine(text) -> shown. V's own line on the banner, when the echo is on.
function NCN.ShowPlayerLine(text)
    if type(text) ~= 'string' or text == '' then return false end
    return captionCall('ShowPlayerLine', text) == true
end

--- WritePlayerEcho(on) -> the flag in force | nil, why.
function NCN.WritePlayerEcho(on)
    return captionCall('WritePlayerEcho', on == true)
end

--- ReadPlayerEcho() -> on | nil, why.
function NCN.ReadPlayerEcho()
    return captionCall('ReadPlayerEcho')
end

--- PickCaptionSink(name) -> the surface in force ('overhead' | 'hud') | nil, why.
function NCN.PickCaptionSink(name)
    return captionCall('PickCaptionSink', tostring(name or 'hud'))
end

--- ReadCaptions() -> {sink, pending, active, scope, echo, waitingCues} | nil, why.
function NCN.ReadCaptions()
    return jsonCall('ReadCaptions')
end

-- ReadSeats(eid) -> table | nil, why. {via, driver, seats = {{name, occupied, occupiedKnown, reserved,
-- reservedKnown}}, total, occupiedSeats, free}: the one seat read; driver '' = no wheel.
function NCN.ReadSeats(eid)
    if _nat.ReadSeats == nil then return nil, 'NCN_ReadSeats not registered -- old DLL?' end
    if eid == nil or eid == '' then return nil, 'no eid' end
    return decodeAnswer(pcall(_nat.ReadSeats, tostring(eid)))
end

-- ReadUnattended(eid) -> table | nil, why. {value, known, speed, total, occupiedSeats}: standing
-- still with nobody in or on it.
function NCN.ReadUnattended(eid)
    if _nat.ReadUnattended == nil then return nil, 'NCN_ReadUnattended not registered -- old DLL?' end
    if eid == nil or eid == '' then return nil, 'no eid' end
    return decodeAnswer(pcall(_nat.ReadUnattended, tostring(eid)))
end

-- ReadMotion(eid) -> table | nil, why. {speed, moving}, both nil when unread: is this vehicle going
-- anywhere, by the one threshold (world/VehicleFacts IsMoving).
function NCN.ReadMotion(eid)
    if _nat.ReadMotion == nil then return nil, 'NCN_ReadMotion not registered -- old DLL?' end
    if eid == nil or eid == '' then return nil, 'no eid' end
    return decodeAnswer(pcall(_nat.ReadMotion, tostring(eid)))
end

-- NearbyVehicles(radius, unattendedRange, unattendedMax, mineEids) -> table | nil, why. One query
-- around V: {saw, sight, mounted, mine, vehicles = {{name, distanceM}}, unattended = {{name, kind, distanceM}}}.
-- V's own (sat in, summoned, ours) are the DLL's; `mineEids` "123,456" only adds to them, '' for none.
function NCN.NearbyVehicles(radius, unattendedRange, unattendedMax, mineEids)
    if _nat.NearbyVehicles == nil then return nil, 'NCN_NearbyVehicles not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.NearbyVehicles, tonumber(radius) or 30.0, tonumber(unattendedRange) or 0.0,
                              math.floor(tonumber(unattendedMax) or 0), tostring(mineEids or '')))
end

-- ReadVehicleCount(radius) -> {radius, returned, saturated, vehicles, moving, stopped, speedUnread} | nil, why.
-- A count for measuring traffic, uncapped; `saturated` = the engine query hit its 128, so it is a floor.
function NCN.ReadVehicleCount(radius)
    if _nat.ReadVehicleCount == nil then return nil, 'NCN_ReadVehicleCount not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.ReadVehicleCount, tonumber(radius) or 80.0))
end

-- ReadContentLock() -> {known, locked, owner = unread|none|main|sandbox, unknown, held = {{name, kind}}} | nil, why.
-- Which quest stretch holds the quest content lock (docs/design/quest-content-lock.md).
function NCN.ReadContentLock()
    if _nat.ReadContentLock == nil then return nil, 'NCN_ReadContentLock not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.ReadContentLock))
end

-- ReadPolice() -> {owner = vanilla|ours, why, takeover, lockOwner, offSources, heatStage, crimes} | nil, why.
-- Who owns the police right now (docs/design/police-dispatch.md §5.1).
function NCN.ReadPolice()
    if _nat.ReadPolice == nil then return nil, 'NCN_ReadPolice not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.ReadPolice))
end

-- WritePoliceTakeover(on) -> the state now set, or nil, why. A debug switch, off at load.
function NCN.WritePoliceTakeover(on)
    if _nat.WritePoliceTakeover == nil then return nil, 'NCN_WritePoliceTakeover not registered -- old DLL?' end
    local ok, r = pcall(_nat.WritePoliceTakeover, on == true)
    if not ok then return nil, tostring(r) end
    return r
end

-- ReadMicros() -> microseconds wrapping at 2^31, or nil when the native is missing. os.clock resolves
-- 1 ms here; take differences with NCN.MicrosSince.
function NCN.ReadMicros()
    if _nat.ReadMicros == nil then return nil end
    local ok, us = pcall(_nat.ReadMicros)
    return (ok and type(us) == 'number') and us or nil
end

-- MicrosSince(t0) -> microseconds from a ReadMicros reading to now, across the 2^31 wrap; nil if
-- either reading is missing.
function NCN.MicrosSince(t0)
    local now = NCN.ReadMicros()
    if now == nil or t0 == nil then return nil end
    return (now - t0) % 2147483648
end

function NCN.StopVoiceFor(npcId)
    if not guard() then return false end
    if npcId == nil or npcId == '' then return NCN.StopVoice() end
    local ok, err = pcall(_nat.StopVoiceFor, npcId)
    if not ok then
        print('[NightCityNet] NCN.StopVoiceFor error: ' .. tostring(err))
        return false
    end
    return true
end

-- CancelTurn: requestId (Uint64) → Bool
function NCN.CancelTurn(requestId)
    if not guard() then return false end
    local ok, result = pcall(_nat.CancelTurn, requestId)
    if not ok then
        print('[NightCityNet] NCN.CancelTurn error: ' .. tostring(result))
        return false
    end
    return result == true
end

-- InterruptTurn: requestId (Uint64) → Bool
-- A BARGE-IN, not a cancel: the sentence in flight is allowed to land and only the backlog is
-- dropped. CancelTurn cuts mid-word, which is right for a hang-up and wrong for V typing a reply.
-- Falls back to CancelTurn on an older DLL, so the Lua never has to care which it is talking to.
function NCN.InterruptTurn(requestId)
    if not guard() then return false end
    if not _nat.InterruptTurn then return NCN.CancelTurn(requestId) end
    local ok, result = pcall(_nat.InterruptTurn, requestId)
    if not ok then
        print('[NightCityNet] NCN.InterruptTurn error: ' .. tostring(result))
        return false
    end
    return result == true
end

--- LiveTurnFor: npcId (String) → requestId (number) or nil. IS THIS NPC MID-TURN?
---
--- The turn gate, and it is NATIVE'S ANSWER because native is where the fact already lives: the
--- brain keys its request table by requestId and every entry carries its npcId. Lua used to keep a
--- single `_activeTurnId` global beside it and gate on that -- a second copy of the same fact, and a
--- GLOBAL one, so a turn for anybody refused a turn for everybody. Measured 2026-08-04: an ambient
--- line took the slot and a world event six seconds later was dropped rather than queued.
---
--- nil, NOT 0, for "nobody" -- and never `false`. A caller writing `if NCN.LiveTurnFor(id) then` has
--- to be wrong in the safe direction, and 0 is truthy in Lua.
---
--- ON AN OLDER DLL THIS RETURNS nil, which reads as "free". That is the right failure: the gate is
--- an anti-overlap courtesy and native supersedes a genuine collision on its own, so a missing
--- native costs a doubled line, never a crash.
function NCN.LiveTurnFor(npcId)
    if not guard() then return nil end
    if _nat.LiveTurnFor == nil then return nil end
    if type(npcId) ~= 'string' or npcId == '' then return nil end
    local ok, result = pcall(_nat.LiveTurnFor, npcId)
    if not ok then
        print('[NightCityNet] NCN.LiveTurnFor error: ' .. tostring(result))
        return nil
    end
    -- A STRING ON THE WIRE, which is a habit rather than a guarantee: the same requestId crosses the
    -- OTHER way as a Uint64 in five natives, and this converts straight back to a double anyway. Ids
    -- start at 1 and increment, so nothing here approaches 2^53 in either direction. Kept because it
    -- is what every other durable id in this bridge does, not because it is buying us anything yet.
    local id = tonumber(tostring(result or '0'))
    if id == nil or id == 0 then return nil end
    return id
end

--- ReadFreeToSpeak(npcId, body) -> free, why. May they start a line nobody asked for: not mid-turn, not still
--- sounding, not voicing a game line, no scene talking round them (free-to-speak.md). nil, why = could not
--- ask -- an older DLL included -- which the caller treats as before the gate existed.
function NCN.ReadFreeToSpeak(npcId, body)
    if not guard() then return nil, 'no session' end
    if type(npcId) ~= 'string' or npcId == '' then return nil, 'no npcId' end
    local t, why = jsonCall('ReadFreeToSpeak', npcId, cmdEid(body) or '')
    if not t then return nil, why end
    return t.free == true, tostring(t.why or '')
end

--- THE TURN TABLE, for a caller with no event in hand (turn-registry-native.md §9 step 6).
--- ReadTurnNpcId(requestId) -> npcId, known. nil, false = the DLL could not be asked; nil, true = no such
--- live turn (never filed, or already ended).
function NCN.ReadTurnNpcId(requestId)
    if not guard() or _nat.ReadTurnNpcId == nil or requestId == nil then return nil, false end
    local ok, result = pcall(_nat.ReadTurnNpcId, requestId)
    if not ok then
        print('[NightCityNet] NCN.ReadTurnNpcId error: ' .. tostring(result))
        return nil, false
    end
    local id = tostring(result or '')
    return (id ~= '') and id or nil, true
end

--- ROOM = every live turn except V's own texts and calls, which no scene or departing body reaches.
--- ReadAnyRoomTurn() -> live, known. Is anything of ours in the room generating or about to.
function NCN.ReadAnyRoomTurn()
    if not guard() or _nat.ReadAnyRoomTurn == nil then return false, false end
    local ok, result = pcall(_nat.ReadAnyRoomTurn)
    if not ok then
        print('[NightCityNet] NCN.ReadAnyRoomTurn error: ' .. tostring(result))
        return false, false
    end
    return result == true, true
end

--- CancelRoomTurns() -> how many. Each sends its own turnEnd, which releases its face in the DLL.
function NCN.CancelRoomTurns()
    if not guard() or _nat.CancelRoomTurns == nil then return 0 end
    local ok, result = pcall(_nat.CancelRoomTurns)
    if not ok then
        print('[NightCityNet] NCN.CancelRoomTurns error: ' .. tostring(result))
        return 0
    end
    return tonumber(result) or 0
end

--- CancelRoomTurnsFor(npcId) -> how many of THIS NPC's room turns were cancelled. 0 is ordinary.
function NCN.CancelRoomTurnsFor(npcId)
    if not guard() or _nat.CancelRoomTurnsFor == nil then return 0 end
    if type(npcId) ~= 'string' or npcId == '' then return 0 end
    local ok, result = pcall(_nat.CancelRoomTurnsFor, npcId)
    if not ok then
        print('[NightCityNet] NCN.CancelRoomTurnsFor error: ' .. tostring(result))
        return 0
    end
    return tonumber(result) or 0
end

-- PollEvents: () → String (JSON array)
function NCN.PollEvents()
    if not guard() then return '[]' end
    local ok, result = pcall(_nat.PollEvents)
    if not ok then
        -- Do not print on every frame; the guard already warned once.
        return '[]'
    end
    return result or '[]'
end

-- TakeWebAction() -> the waiting {id, verb, npcId, how?} table, or nil. Same silence rule as
-- PollEvents: this runs every frame, so a failure prints nothing here.
function NCN.TakeWebAction()
    if not guard() then return nil end
    if _nat.TakeWebAction == nil then return nil end
    local ok, raw = pcall(_nat.TakeWebAction)
    if not ok or type(raw) ~= 'string' or raw == '' or raw == 'null' then return nil end
    local okd, cmd = pcall(json.decode, raw)
    return (okd and type(cmd) == 'table') and cmd or nil
end

-- SetActionVerbs(names) -> ok. Which verbs this bridge implements, so /api/actions can serve them
-- and the panel renders buttons from that list rather than hardcoding the strings.
function NCN.SetActionVerbs(names)
    if _nat.SetActionVerbs == nil then return false end
    if type(names) ~= 'table' then return false end
    -- THE CLOSURE, not pcall(json.encode, ...): `json` is an upvalue injected by NCN.Init, and as an
    -- ARGUMENT it is indexed before pcall is entered -- so a call before Init throws past the guard.
    -- This file's own header warns about exactly that shape.
    local okEnc, blob = pcall(function() return json.encode(names) end)
    if not okEnc or type(blob) ~= 'string' then return false end
    return (pcall(_nat.SetActionVerbs, blob)) and true or false
end

-- ClearWebAction() -> ok. The world is going down; a command offered before a load must not fire
-- into the next one, where the same npcId can name somebody else.
function NCN.ClearWebAction()
    if _nat.ClearWebAction == nil then return false end
    return (pcall(_nat.ClearWebAction)) and true or false
end

-- Shutdown: () → Void
function NCN.Shutdown()
    if not _nativesPresent then return end
    local ok, err = pcall(_nat.Shutdown)
    if not ok then
        print('[NightCityNet] NCN.Shutdown error: ' .. tostring(err))
    end
end

-- GetStatus: () → String (JSON health blob). Returns '{}' if unavailable.
function NCN.GetStatus()
    if not guard() then return '{}' end
    if _nat.GetStatus == nil then return '{}' end
    local ok, result = pcall(_nat.GetStatus)
    if not ok then return '{}' end
    return result or '{}'
end

-- ReleaseFaceBody: the speaker's body is handed over by BindSpeaker below, by eid; the DLL's tick plans
-- every frame off the speaker record and gates itself through a load (voice-native.md V5).
function NCN.ReleaseFaceBody(npcId)
    if not guard() then return end
    if _nat.ReleaseFaceBody == nil then return end
    local ok, err = pcall(_nat.ReleaseFaceBody, npcId)
    if not ok then print('[NCN][facial] ReleaseFaceBody failed: ' .. tostring(err)) end
end

-- ReadVoiceBodyLive() -> Bool: does the current turn still speak through a body? false also when the
-- native is missing, which only means the gaze stops holding on the speaker.
function NCN.ReadVoiceBodyLive()
    if not guard() or _nat.ReadVoiceBodyLive == nil then return false end
    local ok, live = pcall(_nat.ReadVoiceBodyLive)
    if not ok then
        if not _saidReadSpeakersFailed then
            _saidReadSpeakersFailed = true
            print('[NCN][facial] ReadVoiceBodyLive failed: ' .. tostring(live))
        end
        return false
    end
    return live == true
end

-- ReadVoicePlace(npcId) -> JSON string or nil, why. "" = the current turn's speaker. Debug only.
function NCN.ReadVoicePlace(npcId)
    if not guard() or _nat.ReadVoicePlace == nil then return nil, 'native missing' end
    local ok, s = pcall(_nat.ReadVoicePlace, npcId or '')
    if not ok then return nil, tostring(s) end
    return s
end

-- SetPanelFace(eid, npcId): the debug panel's silent face. npcId may be '' (the panel aims at anyone);
-- eid '' clears it. A re-aim releases the old face in the DLL. false = not set (the log says why).
function NCN.SetPanelFace(eid, npcId)
    if not guard() or _nat.SetPanelFace == nil then return false end
    local ok, set = pcall(_nat.SetPanelFace, tostring(eid or ''), tostring(npcId or ''))
    if not ok then print('[NCN][facial] SetPanelFace failed: ' .. tostring(set)); return false end
    return set == true
end

-- ReadFacialTick() -> running, known. Is the DLL's facial tick driving faces now (false through a load).
-- known false = the native is missing or threw, which is not the same as "not running".
function NCN.ReadFacialTick()
    if not guard() or _nat.ReadFacialTick == nil then return false, false end
    local ok, running = pcall(_nat.ReadFacialTick)
    if not ok then
        print('[NCN][facial] ReadFacialTick failed: ' .. tostring(running))
        return false, false
    end
    return running == true, true
end

-- StampBridge: CET is ticking below Lifecycle's gate. Once a frame from init.lua; every native tick
-- that gates on BridgeTickLive stands down without it (speaker-drive-record.md §7.2).
function NCN.StampBridge()
    if not guard() then return end
    if _nat.StampBridge == nil then
        if not _saidNoStampBridge then
            _saidNoStampBridge = true
            print('[NCN] NCN_StampBridge missing -- old DLL? Native ticks gated on the bridge will stand down')
        end
        return
    end
    local ok, err = pcall(_nat.StampBridge)
    if not ok and not _saidStampBridgeThrew then
        _saidStampBridgeThrew = true
        print('[NCN] StampBridge failed: ' .. tostring(err))
    end
end

local function saidNoSpeakerRecord()
    if not _saidNoSpeakerRecord then
        _saidNoSpeakerRecord = true
        print('[NCN][facial] NCN_WriteSpeaker missing -- old DLL? No face will be driven')
    end
end

-- The answer's bits -- rtti/Natives_Speakers.cpp kFlag*, the same values: change both together.
local SPEAKER_FLAGS = {
    releaseEmotion = 1, removed = 2, clearVoiceBones = 4, clearedVoice = 8, dropped = 16, stale = 32,
    added = 64,
}
local function speakerFlags(bits)
    local out = {}
    for name, bit in pairs(SPEAKER_FLAGS) do out[name] = math.floor(bits / bit) % 2 == 1 end
    return out
end

-- WriteSpeaker(kind, npcId, {turn=, flag=}) -> answer | nil, why. `kind` is the edge
-- (rtti/Natives_Speakers.cpp lists them). The answer is the flags
-- above as booleans; nil is "could not ask" or a kind the DLL refused.
function NCN.WriteSpeaker(kind, npcId, opts)
    if not guard() then return nil, 'natives not ready' end
    if _nat.WriteSpeaker == nil then saidNoSpeakerRecord(); return nil, 'native missing' end
    opts = opts or {}
    local turn = tonumber(opts.turn)
    local ok, bits = pcall(_nat.WriteSpeaker, tostring(kind), tostring(npcId or ''), turn ~= nil, turn or 0,
                           opts.flag == true)
    if not ok then return nil, 'call threw: ' .. tostring(bits) end
    bits = tonumber(bits)
    if bits == nil or bits < 0 then return nil, 'refused' end
    return speakerFlags(bits)
end

-- BindSpeaker(kind, npcId, eid, {name=, turn=, flag=}) -> answer | nil, why. One bind on a body by eid,
-- each kind in the order the old Lua bind had (rtti/Natives_Speakers.cpp says it per kind). kind: voice,
-- face_only, scene_actor, always (flag=false releases, no eid), add. The answer is WriteSpeaker's.
function NCN.BindSpeaker(kind, npcId, eid, opts)
    if not guard() then return nil, 'natives not ready' end
    if _nat.BindSpeaker == nil then saidNoSpeakerRecord(); return nil, 'native missing' end
    opts = opts or {}
    local turn = tonumber(opts.turn)
    local ok, bits = pcall(_nat.BindSpeaker, tostring(kind), tostring(npcId or ''), tostring(eid or ''),
                           tostring(opts.name or ''), turn ~= nil, turn or 0, opts.flag == true)
    if not ok then return nil, 'call threw: ' .. tostring(bits) end
    bits = tonumber(bits)
    if bits == nil or bits < 0 then return nil, 'refused (the log names why)' end
    return speakerFlags(bits)
end

-- NameFace(npcId, eid) -> named, why. The face's rig off its body: false with why when the body carries
-- no record label (the generic rig serves) or could not be read.
function NCN.NameFace(npcId, eid)
    if not guard() or _nat.NameFace == nil then return false, 'native missing' end
    local ok, r = pcall(_nat.NameFace, tostring(npcId or ''), tostring(eid or ''))
    if not ok then return false, 'call threw: ' .. tostring(r) end
    r = tonumber(r)
    if r == 1 then return true end
    return false, (r == 0) and 'the body carries no record label' or 'no body, or no npcId'
end

-- SpeakerEmotion(npcId, eid, emotion, weight, turn) -> answer | nil, why. The model's expression on one
-- face, held, named and routed in the DLL; `stale` = a turn whose audio already ended, nothing applied.
function NCN.SpeakerEmotion(npcId, eid, emotion, weight, turn)
    if not guard() then return nil, 'natives not ready' end
    if _nat.SpeakerEmotion == nil then saidNoSpeakerRecord(); return nil, 'native missing' end
    local t = tonumber(turn)
    local ok, bits = pcall(_nat.SpeakerEmotion, tostring(npcId or ''), tostring(eid or ''),
                           tostring(emotion or ''), tonumber(weight) or 1.0, t ~= nil, t or 0, gameNow())
    if not ok then return nil, 'call threw: ' .. tostring(bits) end
    bits = tonumber(bits)
    if bits == nil or bits < 0 then return nil, 'refused (the log names why)' end
    return speakerFlags(bits)
end

-- ReadVoiceTargetId() -> npcId | nil. Whose turn is speaking; nil also when the native is missing.
function NCN.ReadVoiceTargetId()
    if not guard() or _nat.ReadVoiceTargetId == nil then return nil end
    local ok, id = pcall(_nat.ReadVoiceTargetId)
    if not ok then
        if not _saidReadSpeakersFailed then
            _saidReadSpeakersFailed = true
            print('[NCN][facial] ReadVoiceTargetId failed: ' .. tostring(id))
        end
        return nil
    end
    if type(id) ~= 'string' or id == '' then return nil end
    return id
end

-- SnapshotSession: (snapId:String) → freeze working memory into data/memory/<snapId>.db
-- for the save being written. Co-save; driven by GameSession's SaveData (see onInit).
function NCN.SnapshotSession(snapId)
    if not guard() then return end
    if _nat.SnapshotSession == nil then return end
    pcall(_nat.SnapshotSession, tostring(snapId))
end

--- One world ended -- native's half of Lifecycle.deactivate. Everything native stamped with the old
--- epoch reads as absent from here on, without this side knowing who holds it.
---
--- No `guard()`: that gate asks whether the mod is configured, and a session boundary is exactly when
--- it may not be -- refusing then leaves native believing in a world Lua has already left.
function NCN.SessionBump(reason)
    if _nat.SessionBump == nil then return end   -- older DLL: the 13 explicit resets still run
    -- The reason is passed, not judged: native filters it, because 'player-gone' is a fast travel and
    -- native state is scoped to the SAVE. One place holds that rule (core/Session.h).
    pcall(_nat.SessionBump, tostring(reason or ''))
end

-- SessionEpoch() -> number | nil, why. The native world counter; an event stamped with another is from
-- a world we left. nil when it could not be asked, which is never "the same world".
function NCN.SessionEpoch()
    if _nat.SessionEpoch == nil then return nil, 'NCN_SessionEpoch not registered -- old DLL?' end
    local ok, e = pcall(_nat.SessionEpoch)
    if not ok or type(e) ~= 'number' then return nil, 'call failed: ' .. tostring(e) end
    return e
end

-- ReadFlatlined() -> flatlined, known, why. Is the death screen up or on its way (Second Heart never sets it);
-- known false = could not ask, never "alive", and `why` names which silence it is.
function NCN.ReadFlatlined()
    if _nat.ReadFlatlined == nil then return false, false, 'NCN_ReadFlatlined not registered -- old DLL?' end
    local ok, s = pcall(_nat.ReadFlatlined)
    if not ok then return false, false, 'call failed: ' .. tostring(s) end
    if type(s) ~= 'number' then return false, false, 'the reply was not a number: ' .. tostring(s) end
    if s < 0 then return false, false, 'unread: no tick, no V, or a load' end
    return s == 1, true
end

-- ReadWeaponWheel() -> open, known, why. Is the weapon wheel up -- the world slowed, not stopped;
-- known false = could not ask, never "closed", and `why` names which silence it is.
function NCN.ReadWeaponWheel()
    if _nat.ReadWeaponWheel == nil then return false, false, 'NCN_ReadWeaponWheel not registered -- old DLL?' end
    local ok, s = pcall(_nat.ReadWeaponWheel)
    if not ok then return false, false, 'call failed: ' .. tostring(s) end
    if type(s) ~= 'number' then return false, false, 'the reply was not a number: ' .. tostring(s) end
    if s < 0 then return false, false, 'not told yet: no HUD this launch, or reds/NCNWeaponWheel.reds not compiled' end
    return s == 1, true
end

-- StartLookProbe(eid) -> true | nil, why. Arms the native look-layer probe on one body; it logs as
-- `[lookprobe]` in the native log.
function NCN.StartLookProbe(eid)
    if _nat.StartLookProbe == nil then return nil, 'NCN_StartLookProbe not registered -- old DLL?' end
    local ok, why = pcall(_nat.StartLookProbe, tostring(eid or ''))
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    if why ~= '' then return nil, tostring(why) end
    return true
end

-- WriteArmManual(eid, preset, deg) -> true | nil, why. deg: + right, - left of the body's facing now.
function NCN.WriteArmManual(eid, preset, deg)
    if _nat.WriteArmManual == nil then return nil, 'NCN_WriteArmManual not registered -- old DLL?' end
    local ok, why = pcall(_nat.WriteArmManual, tostring(eid or ''), tostring(preset or ''), math.floor(tonumber(deg) or 0))
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    if why ~= '' then return nil, tostring(why) end
    return true
end

-- WriteWeaponAim(eid, targetEid) -> true | nil, why. The gun must already be drawn; refused for a
-- weapon kind with no measured limits.
function NCN.WriteWeaponAim(eid, target)
    if _nat.WriteWeaponAim == nil then return nil, 'NCN_WriteWeaponAim not registered -- old DLL?' end
    local ok, why = pcall(_nat.WriteWeaponAim, tostring(eid or ''), tostring(target or ''))
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    if why ~= '' then return nil, tostring(why) end
    return true
end

-- GunpointHold(npcId, eid, spec) -> true | nil, why. spec = {rung, reason, approach_to_m, rules, backstop_s,
-- routine, step}; refused while the debug switch is off.
function NCN.GunpointHold(npcId, eid, spec)
    if _nat.GunpointHold == nil then return nil, 'NCN_GunpointHold not registered -- old DLL?' end
    local okEnc, blob = pcall(function() return json.encode(spec or {}) end)
    if not okEnc then return nil, 'spec would not encode: ' .. tostring(blob) end
    local ok, why = pcall(_nat.GunpointHold, tostring(npcId or ''), tostring(eid or ''), blob)
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    if why ~= '' then return nil, tostring(why) end
    return true
end

-- GunpointAimAtV(npcId, eid) -> true | nil, why. The model's Aim At V: no fight, lowered when V backs off.
function NCN.GunpointAimAtV(npcId, eid)
    if _nat.GunpointAimAtV == nil then return nil, 'NCN_GunpointAimAtV not registered -- old DLL?' end
    local ok, why = pcall(_nat.GunpointAimAtV, tostring(npcId or ''), tostring(eid or ''))
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    if why ~= '' then return nil, tostring(why) end
    return true
end

-- GunpointRelease(npcId, why) -> was | nil, why.
function NCN.GunpointRelease(npcId, why)
    if _nat.GunpointRelease == nil then return nil, 'NCN_GunpointRelease not registered -- old DLL?' end
    local ok, was = pcall(_nat.GunpointRelease, tostring(npcId or ''), tostring(why or ''))
    if not ok then return nil, 'call failed: ' .. tostring(was) end
    return was == true
end

-- SpaceFightNow(body) -> true | nil, why. The fight starts on the native tick, our holds let go first.
function NCN.SpaceFightNow(body)
    if _nat.SpaceFightNow == nil then return nil, 'NCN_SpaceFightNow not registered -- old DLL?' end
    local ok, why = pcall(_nat.SpaceFightNow, body)
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    if why ~= '' then return nil, tostring(why) end
    return true
end

-- SpaceHolds(body) -> is V in their space, held by us | nil, why.
function NCN.SpaceHolds(body)
    if _nat.SpaceHolds == nil then return nil, 'NCN_SpaceHolds not registered -- old DLL?' end
    local ok, holds = pcall(_nat.SpaceHolds, body)
    if not ok then return nil, 'call failed: ' .. tostring(holds) end
    return holds == true
end

-- ReadZoneFor(body) -> V's zone as this NPC meets it: 'public' | 'safe' | 'restricted' | 'dangerous' | nil, why.
-- Restricted only for an NPC on a security system; unread is not public.
function NCN.ReadZoneFor(body)
    if _nat.ReadZoneFor == nil then return nil, 'NCN_ReadZoneFor not registered -- old DLL?' end
    if body == nil then return nil, 'no body' end
    local ok, zone = pcall(_nat.ReadZoneFor, body)
    if not ok then return nil, 'call failed: ' .. tostring(zone) end
    if zone == nil or zone == '' then return nil, 'zone unread' end
    return zone
end

-- GunpointLatch(npcId, key, value) -> ok | nil, why. Read by the rules as `flag:<key>`.
function NCN.GunpointLatch(npcId, key, value)
    if _nat.GunpointLatch == nil then return nil, 'NCN_GunpointLatch not registered -- old DLL?' end
    local ok, r = pcall(_nat.GunpointLatch, tostring(npcId or ''), tostring(key or ''), value == true)
    if not ok then return nil, 'call failed: ' .. tostring(r) end
    return r == true
end

-- GunpointRead() -> {enabled, live = {npcId = {rung, reason, held_s, approaching, drawing, rules}}} | nil, why.
function NCN.GunpointRead()
    if _nat.GunpointRead == nil then return nil, 'NCN_GunpointRead not registered -- old DLL?' end
    local ok, raw = pcall(_nat.GunpointRead)
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'unreadable answer' end
    return t
end

-- GunpointSetEnabled(on) -> the new state | nil, why. Off stands everybody down.
function NCN.GunpointSetEnabled(on)
    if _nat.GunpointSetEnabled == nil then return nil, 'NCN_GunpointSetEnabled not registered -- old DLL?' end
    local ok, r = pcall(_nat.GunpointSetEnabled, on == true)
    if not ok then return nil, 'call failed: ' .. tostring(r) end
    return r == true
end

-- HoldupRead() -> {enabled, live = {npcId = {eid, robber, heldS, openedGapM}}, raising = {victimEid = {robber, s}},
-- freeze = {locked, n}} | nil, why.
function NCN.HoldupRead()
    if _nat.HoldupRead == nil then return nil, 'NCN_HoldupRead not registered -- old DLL?' end
    local ok, raw = pcall(_nat.HoldupRead)
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'unreadable answer' end
    return t
end

-- HoldupSetEnabled(on) -> the new state | nil, why. Off releases everybody held.
function NCN.HoldupSetEnabled(on)
    if _nat.HoldupSetEnabled == nil then return nil, 'NCN_HoldupSetEnabled not registered -- old DLL?' end
    local ok, r = pcall(_nat.HoldupSetEnabled, on == true)
    if not ok then return nil, 'call failed: ' .. tostring(r) end
    return r == true
end

-- HoldupEnd(npcId, how, eddies, item) -> ended | nil, why. how = 'paid' | 'gave_item'.
function NCN.HoldupEnd(npcId, how, eddies, item)
    if _nat.HoldupEnd == nil then return nil, 'NCN_HoldupEnd not registered -- old DLL?' end
    local ok, r = pcall(_nat.HoldupEnd, tostring(npcId or ''), tostring(how or ''),
                        math.floor(tonumber(eddies) or 0), tostring(item or ''))
    if not ok then return nil, 'call failed: ' .. tostring(r) end
    return r == true
end

-- HoldupOpen(victimEid, robberEid) -> true | nil, why. A robber with no aim to read: an NPC robber's gun goes up on
-- the victim first, then the victim's surrender is started and the hold-up opens once it shows. robberEid '' = V.
function NCN.HoldupOpen(victimEid, robberEid)
    if _nat.HoldupOpen == nil then return nil, 'NCN_HoldupOpen not registered -- old DLL?' end
    local ok, why = pcall(_nat.HoldupOpen, tostring(victimEid or ''), tostring(robberEid or ''))
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    if why ~= '' then return nil, tostring(why) end
    return true
end

-- HoldupRun(npcId) -> true | nil, why. Their Run For It: released, then vanilla's own flee.
function NCN.HoldupRun(npcId)
    if _nat.HoldupRun == nil then return nil, 'NCN_HoldupRun not registered -- old DLL?' end
    local ok, why = pcall(_nat.HoldupRun, tostring(npcId or ''))
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    if why ~= '' then return nil, tostring(why) end
    return true
end


-- QueueOrders(eid, json) -> true | nil, why. json = {tag, orders = {{kind, ...}}}.
function NCN.QueueOrders(eid, raw)
    if _nat.QueueOrders == nil then return nil, 'NCN_QueueOrders not registered -- old DLL?' end
    local ok, why = pcall(_nat.QueueOrders, tostring(eid or ''), tostring(raw or ''))
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    if why ~= '' then return nil, tostring(why) end
    return true
end

-- ClearOrders(eid) -> was there a queue | nil, why. eid nil clears every body's.
function NCN.ClearOrders(eid)
    if _nat.ClearOrders == nil then return nil, 'NCN_ClearOrders not registered -- old DLL?' end
    local ok, was = pcall(_nat.ClearOrders, tostring(eid or ''))
    if not ok then return nil, 'call failed: ' .. tostring(was) end
    return was == true
end

-- ReadLookAt(verbose) -> {known, eid = '' | '<eid>', why, [eye, dir, cone, rows]} | nil, why.
-- `known` false = could not ask (no crosshair, no query); eid '' = asked, nobody in the cone and in sight.
function NCN.ReadLookAt(verbose)
    if _nat.ReadLookAt == nil then return nil, 'NCN_ReadLookAt not registered -- old DLL?' end
    local ok, raw = pcall(_nat.ReadLookAt, verbose == true)
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- ResolveTarget(query) -> {ok, why, index} | nil, why. query = {input, candidates = {{name, npcId}},
-- lookAt = nil | {notAPerson}}; the last partner is the brain's. index is 1-based into candidates; 0 for lookat / none.
function NCN.ResolveTarget(query)
    if _nat.ResolveTarget == nil then return nil, 'NCN_ResolveTarget not registered -- old DLL?' end
    local okE, raw = pcall(json.encode, query)
    if not okE then return nil, 'the query would not encode: ' .. tostring(raw) end
    local ok, out = pcall(_nat.ResolveTarget, raw)
    if not ok then return nil, 'call failed: ' .. tostring(out) end
    local okJ, t = pcall(json.decode, out)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    if t.ok ~= true then return nil, tostring(t.err) end
    return t
end

-- ReadAimedAt() -> {eid = '' | '<eid>', epoch} | nil, why. Sticky: the last body V aimed at, any tick.
function NCN.ReadAimedAt()
    if _nat.ReadAimedAt == nil then return nil, 'NCN_ReadAimedAt not registered -- old DLL?' end
    local ok, raw = pcall(_nat.ReadAimedAt)
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- ReadLookAtPoint() -> {ok, at = {x, y, z} | why} | nil, why. Where V's crosshair lands, within 100 m.
function NCN.ReadLookAtPoint()
    if _nat.ReadLookAtPoint == nil then return nil, 'NCN_ReadLookAtPoint not registered -- old DLL?' end
    local ok, raw = pcall(_nat.ReadLookAtPoint)
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- ConvoNote(npcId, name, kind, eid) -> {changed, mode = entered|deferred|lua|refused|none, kind?, why?} | nil, why.
-- A turn started with them: live, clock refreshed, and into the conversation's mode.
function NCN.ConvoNote(npcId, name, kind, eid)
    if _nat.ConvoNote == nil then return nil, 'NCN_ConvoNote not registered -- old DLL?' end
    local ok, r = pcall(_nat.ConvoNote, tostring(npcId or ''), tostring(name or ''), tostring(kind or ''),
                        tostring(eid or ''))
    if not ok then return nil, 'call failed: ' .. tostring(r) end
    local okJ, t = pcall(json.decode, r)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- ConvoEnd(npcId, reason) -> ended | nil, why. False = it was not live.
function NCN.ConvoEnd(npcId, reason)
    if _nat.ConvoEnd == nil then return nil, 'NCN_ConvoEnd not registered -- old DLL?' end
    local ok, r = pcall(_nat.ConvoEnd, tostring(npcId or ''), tostring(reason or ''))
    if not ok then return nil, 'call failed: ' .. tostring(r) end
    return r == true
end

-- ConvoEndKind(kind, reason) -> how many ended | nil, why.
function NCN.ConvoEndKind(kind, reason)
    if _nat.ConvoEndKind == nil then return nil, 'NCN_ConvoEndKind not registered -- old DLL?' end
    local ok, r = pcall(_nat.ConvoEndKind, tostring(kind or ''), tostring(reason or ''))
    if not ok then return nil, 'call failed: ' .. tostring(r) end
    return tonumber(r) or 0
end

-- ConvoRead() -> {knobs, active = {{id, name, kind, eid, idle}}, ticking} | nil, why.
function NCN.ConvoRead()
    if _nat.ConvoRead == nil then return nil, 'NCN_ConvoRead not registered -- old DLL?' end
    local ok, r = pcall(_nat.ConvoRead)
    if not ok then return nil, 'call failed: ' .. tostring(r) end
    local okJ, t = pcall(json.decode, r)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- BarkMute(npcId, eid, name) -> newly muted | nil, why. An event turn's partner; a conversation mutes its own.
function NCN.BarkMute(npcId, eid, name)
    if _nat.BarkMute == nil then return nil, 'NCN_BarkMute not registered -- old DLL?' end
    local ok, r = pcall(_nat.BarkMute, tostring(npcId or ''), tostring(eid or ''), tostring(name or ''))
    if not ok then return nil, 'call failed: ' .. tostring(r) end
    return r == true
end

-- BarkSetTier(which, on) -> known tier | nil, why. conversation | carried | bystanders, live.
function NCN.BarkSetTier(which, on)
    if _nat.BarkSetTier == nil then return nil, 'NCN_BarkSetTier not registered -- old DLL?' end
    local ok, r = pcall(_nat.BarkSetTier, tostring(which or ''), on == true)
    if not ok then return nil, 'call failed: ' .. tostring(r) end
    return r == true
end

-- BarkRead() -> {tiers, census, near, silenced, lookAt, lookAtDropped, rows} | nil, why. GAME THREAD.
function NCN.BarkRead()
    if _nat.BarkRead == nil then return nil, 'NCN_BarkRead not registered -- old DLL?' end
    local ok, r = pcall(_nat.BarkRead)
    if not ok then return nil, 'call failed: ' .. tostring(r) end
    local okJ, t = pcall(json.decode, r)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- StartMove(eid) -> {ok, why | at, offM, lengthM, unchecked} | nil, why. The whole `move` action, native.
function NCN.StartMove(eid)
    if _nat.StartMove == nil then return nil, 'NCN_StartMove not registered -- old DLL?' end
    local ok, raw = pcall(_nat.StartMove, tostring(eid or ''))
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- StartDrive(eid, tail) -> {ok, outcome, place, ... | why} | nil, why. The whole `drive to` action, native.
function NCN.StartDrive(eid, tail)
    if _nat.StartDrive == nil then return nil, 'NCN_StartDrive not registered -- old DLL?' end
    local ok, raw = pcall(_nat.StartDrive, tostring(eid or ''), tostring(tail or ''))
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- StartFlight(tail) -> {ok, outcome, place, ... | why} | nil, why. The whole `fly to` action, native:
-- the AV of ours V rides in flies to the place named (av-autopilot.md §4).
function NCN.StartFlight(tail)
    if _nat.StartFlight == nil then return nil, 'NCN_StartFlight not registered -- old DLL?' end
    local ok, raw = pcall(_nat.StartFlight, tostring(tail or ''))
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- SpawnCar(record, appearance, opts) -> {ok, eid, x, y, z, yaw, laneId, plan | why} | nil, why.
-- opts: {x, y, dx, dy | dist; hidden; maxM; tag}. The car lands on a clear lane facing its traffic.
function NCN.SpawnCar(record, appearance, opts)
    if _nat.SpawnCar == nil then return nil, 'NCN_SpawnCar not registered -- old DLL?' end
    local okE, enc = pcall(json.encode, opts or {})
    if not okE then return nil, 'opts would not encode: ' .. tostring(enc) end
    local ok, raw = pcall(_nat.SpawnCar, tostring(record or ''), tostring(appearance or ''), enc)
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- StartCarFollow(eid, npcId) -> {ok, car, reused | why} | nil, why. The `carFollow` event carries the rest.
function NCN.StartCarFollow(eid, npcId)
    if _nat.StartCarFollow == nil then return nil, 'NCN_StartCarFollow not registered -- old DLL?' end
    local ok, raw = pcall(_nat.StartCarFollow, tostring(eid or ''), tostring(npcId or ''))
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- StopCarFollow(eid) -> was there a follow | nil, why.
function NCN.StopCarFollow(eid)
    if _nat.StopCarFollow == nil then return nil, 'NCN_StopCarFollow not registered -- old DLL?' end
    local ok, was = pcall(_nat.StopCarFollow, tostring(eid or ''))
    if not ok then return nil, 'call failed: ' .. tostring(was) end
    return was == true
end

-- ReadCarFollow() -> {rows, parked} | nil, why.
function NCN.ReadCarFollow()
    if _nat.ReadCarFollow == nil then return nil, 'NCN_ReadCarFollow not registered -- old DLL?' end
    local ok, raw = pcall(_nat.ReadCarFollow)
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- A car-ride call's JSON reply, or nil + why (car-ride-native.md §2).
local function carRide(name, ...)
    if _nat[name] == nil then return nil, 'NCN_' .. name .. ' not registered -- old DLL?' end
    local ok, raw = pcall(_nat[name], ...)
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- EnterCar(eid, carEid, asDriver, seat, instant, ownCar) -> {ok, seat | why} | nil, why. carEid '' = V's car.
function NCN.EnterCar(eid, carEid, asDriver, seat, instant, ownCar)
    return carRide('EnterCar', tostring(eid or ''), tostring(carEid or ''), asDriver == true, tostring(seat or ''),
                   instant == true, ownCar == true)
end

-- ExitCar(eid, instant) -> {ok | why} | nil, why.
function NCN.ExitCar(eid, instant)
    return carRide('ExitCar', tostring(eid or ''), instant == true)
end

-- WriteCarSeat(eid, wants) -> {ok, seat | why} | nil, why. wants: slot names, best first.
function NCN.WriteCarSeat(eid, wants)
    return carRide('WriteCarSeat', tostring(eid or ''), table.concat(wants or {}, ','))
end

-- WriteVSeat(car, seat) -> true | nil, why. V into that seat at once, or out of `car` with seat ''.
function NCN.WriteVSeat(car, seat)
    if _nat.WriteVSeat == nil then return nil, 'NCN_WriteVSeat not registered -- old DLL?' end
    local ok, why = pcall(_nat.WriteVSeat, tostring(car or ''), tostring(seat or ''))
    if not ok then return nil, 'NCN_WriteVSeat threw: ' .. tostring(why) end
    if why ~= '' then return nil, why end
    return true
end

-- WriteCarParty(board) -> {ok, left} | nil, why. true = everyone into V's car, false = everyone out.
function NCN.WriteCarParty(board)
    return carRide('WriteCarParty', board == true)
end

-- ReadMount(eid) -> {mounted, car, seat, isDriver, name?, speed?, moving?} | nil, why. eid '' = V, nil = no body.
-- Mounted with car '' = a car we cannot name; speed and moving absent = unread, not parked (vehicles-native.md).
function NCN.ReadMount(eid)
    if _nat.ReadMount == nil then return nil, 'NCN_ReadMount not registered -- old DLL?' end
    if eid == nil then return nil, 'no body' end
    return decodeAnswer(pcall(_nat.ReadMount, tostring(eid)))
end

-- ReadBoardableCar(rangeM) -> {car} | nil, why. V's car, else the nearest of V's summoned and our parked cars in
-- range (nil = 25 m); car '' = none.
function NCN.ReadBoardableCar(rangeM)
    if _nat.ReadBoardableCar == nil then return nil, 'NCN_ReadBoardableCar not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.ReadBoardableCar, tonumber(rangeM) or 0.0))
end

-- ReadFreeSeat(carEid, wants) -> {seat, isDriver} | nil, why. The first of `wants` (slot names, best first) the car
-- has and nobody sits in or booked; seat '' = none of them.
function NCN.ReadFreeSeat(carEid, wants)
    if _nat.ReadFreeSeat == nil then return nil, 'NCN_ReadFreeSeat not registered -- old DLL?' end
    if carEid == nil or carEid == '' then return nil, 'no car' end
    return decodeAnswer(pcall(_nat.ReadFreeSeat, tostring(carEid), table.concat(wants or {}, ',')))
end

-- ReadGarage(unlockedOnly) -> {cars = {{name, record, unlocked}}} | nil, why. V's garage from VehicleSystem.
function NCN.ReadGarage(unlockedOnly)
    if _nat.ReadGarage == nil then return nil, 'NCN_ReadGarage not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.ReadGarage, unlockedOnly == true))
end

-- ReadCarRide() -> {vCar, out, reseat, fight} | nil, why.
function NCN.ReadCarRide()
    return carRide('ReadCarRide')
end

-- NoteCarMount(childHash, mounting) -> queued. Safe inside an Observe: nothing is read there.
function NCN.NoteCarMount(childHash, mounting)
    if _nat.NoteCarMount == nil then return nil, 'NCN_NoteCarMount not registered -- old DLL?' end
    local ok, r = pcall(_nat.NoteCarMount, tostring(childHash or ''), mounting == true)
    if not ok then return nil, 'call failed: ' .. tostring(r) end
    return r == true
end

-- SpawnAv(record, opts) -> {ok, eid, seats} | nil, why. opts: {x, y, z, yaw | dist, up; riders = {npcId |
-- 'Character.*'}; withV}. A record needs a row in data/av_seats.json (docs/design/av-flight.md §3).
function NCN.SpawnAv(record, opts)
    if _nat.SpawnAv == nil then return nil, 'NCN_SpawnAv not registered -- old DLL?' end
    local okE, enc = pcall(json.encode, opts or {})
    if not okE then return nil, 'opts would not encode: ' .. tostring(enc) end
    return decodeAnswer(pcall(_nat.SpawnAv, tostring(record or ''), enc))
end

-- FlyAv(eid, opts) -> {ok} | nil, why. opts: {x, y, z | ahead; land (default true)}.
function NCN.FlyAv(eid, opts)
    if _nat.FlyAv == nil then return nil, 'NCN_FlyAv not registered -- old DLL?' end
    local okE, enc = pcall(json.encode, opts or {})
    if not okE then return nil, 'opts would not encode: ' .. tostring(enc) end
    return decodeAnswer(pcall(_nat.FlyAv, tostring(eid or ''), enc))
end

-- UnloadAv(eid) -> {ok} | nil, why. Doors open, riders out at their doors, doors closed.
function NCN.UnloadAv(eid)
    if _nat.UnloadAv == nil then return nil, 'NCN_UnloadAv not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.UnloadAv, tostring(eid or '')))
end

-- The reply whole, refusals included: BoardAv / AlightAv callers need `none` (no AV of ours applies: use the car).
local function rawAnswer(ok, raw)
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- BoardAv(eid, who) -> {ok, seat | why, none} | nil, why. who = 'V' or an npcId; eid '' = the AV V sits in, else
-- the nearest parked one of ours.
function NCN.BoardAv(eid, who)
    if _nat.BoardAv == nil then return nil, 'NCN_BoardAv not registered -- old DLL?' end
    return rawAnswer(pcall(_nat.BoardAv, tostring(eid or ''), tostring(who or '')))
end

-- AlightAv(eid, who) -> {ok | why, none} | nil, why. Out at the door; parked only.
function NCN.AlightAv(eid, who)
    if _nat.AlightAv == nil then return nil, 'NCN_AlightAv not registered -- old DLL?' end
    return rawAnswer(pcall(_nat.AlightAv, tostring(eid or ''), tostring(who or '')))
end

-- ReadAvDoor() -> {eid, can = 'board'|'alight'|'', near} | nil, why. What V can do at an AV of ours now.
function NCN.ReadAvDoor()
    if _nat.ReadAvDoor == nil then return nil, 'NCN_ReadAvDoor not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.ReadAvDoor))
end

-- ReadAboard() -> {aboard, npcId, name, eid, stage, phase, flyTo, riders} | nil, why. The voice of the AV of ours
-- V rides in: a talk target with no body (speaker-carriers.md §8a). nil: V's seat would not read.
function NCN.ReadAboard()
    if _nat.ReadAboard == nil then return nil, 'NCN_ReadAboard not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.ReadAboard))
end

-- WriteAvCabin(what) -> {ok} | nil, why. The AI's cabin verbs on the AV V rides in: 'doors_open', 'doors_closed',
-- 'windows_clear' (the see-through glass, once the doors shut), 'windows_tinted'.
function NCN.WriteAvCabin(what)
    if _nat.WriteAvCabin == nil then return nil, 'NCN_WriteAvCabin not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.WriteAvCabin, tostring(what or '')))
end


-- DepartAv(eid) -> {ok} | nil, why. Doors shut, up and away from V, removed once out of sight; never with V or a
-- copy of ours aboard.
function NCN.DepartAv(eid)
    if _nat.DepartAv == nil then return nil, 'NCN_DepartAv not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.DepartAv, tostring(eid or '')))
end

-- DeleteAv(eid) -> {ok, n} | nil, why. Riders out first; '' or nil = every AV of ours. Never with V aboard.
function NCN.DeleteAv(eid)
    if _nat.DeleteAv == nil then return nil, 'NCN_DeleteAv not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.DeleteAv, tostring(eid or '')))
end

-- ReadAv() -> {records, avs = {{eid, record, stage, phase, left, note, why, at, riders}}} | nil, why.
function NCN.ReadAv()
    if _nat.ReadAv == nil then return nil, 'NCN_ReadAv not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.ReadAv))
end

-- ReadCordon(x, y, z, r) -> {ok, blocks, exits, beside, skipped | why} | nil, why. Where the roadblocks would go.
function NCN.ReadCordon(x, y, z, r)
    if _nat.ReadCordon == nil then return nil, 'NCN_ReadCordon not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.ReadCordon, x, y, z, r))
end

-- RaiseCordon(x, y, z, r, report) -> {ok | why} | nil, why. Police cars across every road out of the circle, for crime
-- report `report` (a police report id; nil or 0 = raised by hand).
function NCN.RaiseCordon(x, y, z, r, report)
    if _nat.RaiseCordon == nil then return nil, 'NCN_RaiseCordon not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.RaiseCordon, x, y, z, r, math.floor(tonumber(report) or 0)))
end

-- WriteCordonPreset(preset, gameHold) -> {ok, preset, gameHold, was} | nil, why. Test scaffolding: the next cordon's
-- officers' reaction preset -- '' or 'own' the police record's (the default), 'civil', else a ReactionPresets.* name
-- -- and gameHold true for the game's roadblock hold (the default), false for our move-to.
function NCN.WriteCordonPreset(preset, gameHold)
    if _nat.WriteCordonPreset == nil then return nil, 'NCN_WriteCordonPreset not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.WriteCordonPreset, tostring(preset or ''), gameHold ~= false))
end

-- LiftCordon() -> {ok, n | why} | nil, why.
function NCN.LiftCordon()
    if _nat.LiftCordon == nil then return nil, 'NCN_LiftCordon not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.LiftCordon))
end

-- ReadCordonUp() -> {up, stage, x, y, r, cars, officers, held, drift, carDrift, skipped, blocks} | nil, why.
function NCN.ReadCordonUp()
    if _nat.ReadCordonUp == nil then return nil, 'NCN_ReadCordonUp not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.ReadCordonUp))
end

-- WriteCordonAttack(targetEid) -> {ok, officers, started, failed | why} | nil, why. Every officer on the target
-- (an Eid.Of string; '' = V), sent again every 2 s until the lift or the target is gone.
function NCN.WriteCordonAttack(targetEid)
    if _nat.WriteCordonAttack == nil then return nil, 'NCN_WriteCordonAttack not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.WriteCordonAttack, tostring(targetEid or '')))
end

-- ProbeOverlap(x, y, z, hx, hy, hz, yaw, group) -> {ok, hit | why} | nil, why.
function NCN.ProbeOverlap(x, y, z, hx, hy, hz, yaw, group)
    if _nat.ProbeOverlap == nil then return nil, 'NCN_ProbeOverlap not registered -- old DLL?' end
    local ok, raw = pcall(_nat.ProbeOverlap, x + 0.0, y + 0.0, z + 0.0, hx + 0.0, hy + 0.0, hz + 0.0,
                          yaw + 0.0, tostring(group or ''))
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- ReadInterior({op, ...}) -> the answer table | nil, why. Ops and shapes: rtti/Natives_Interior.cpp.
function NCN.ReadInterior(query)
    local missing = downMissing('ReadInterior')
    if missing then return nil, missing end
    local okE, q = pcall(json.encode, query or {})
    if not okE then return nil, 'the query would not encode: ' .. tostring(q) end
    local ok, raw = pcall(_nat.ReadInterior, q)
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- ---- where someone comes in or goes out: the lift, its spots, its floors, the front door (world/Interior) -------
-- The rules and the shapes are native (rtti/Natives_Interior.cpp); these are the named questions. Was world/Interior.lua.
local function liftQuery(pos, op)
    local q = { op = op }
    if pos then q.x, q.y, q.z = pos.x or 0, pos.y or 0, pos.z or 0 end
    return q
end

--- ReadLiftEntry(pos, pick) -> spots, why, term, considered, allSeen. The standing spots in front of the lift on
--- `pos`'s floor (V's when nil), best first; the winner is the `considered` row with its id. pick 'furthest' is a lever.
function NCN.ReadLiftEntry(pos, pick)
    local q = liftQuery(pos, 'lifts')
    q.pick = pick
    local a, why = NCN.ReadInterior(q)
    if not a then return nil, why end
    if type(a.term) ~= 'table' then return nil, a.why or 'no lift near you' end
    return a.spots or {}, nil, a.term, a.considered or {}, a.allSeen or {}
end

--- ReadLiftTerminal(pos, pick) -> term, why, considered, allSeen. The lift terminal on `pos`'s floor.
function NCN.ReadLiftTerminal(pos, pick)
    if not pos then return nil, 'no position to search from' end
    local _, why, term, considered, allSeen = NCN.ReadLiftEntry(pos, pick)
    if not term then return nil, why end
    return term, nil, considered, allSeen
end

--- ReadLiftSpots(term, pos) -> spots. The same spots, for a lift you already have; {} when it cannot say.
function NCN.ReadLiftSpots(term, pos)
    if not term or not pos then return {} end
    local q = liftQuery(pos, 'spots')
    q.term = term
    local a = NCN.ReadInterior(q)
    return a and a.spots or {}
end

--- ReadFrontDoor(pos, radius) -> door, name, why. The front door near `pos`, snapped onto the floor.
function NCN.ReadFrontDoor(pos, radius)
    if not pos then return nil, nil, 'no position to search from' end
    local q = liftQuery(pos, 'door')
    q.radius = tonumber(radius)
    local a, why = NCN.ReadInterior(q)
    if not a then return nil, nil, why end
    if type(a.door) ~= 'table' then return nil, nil, a.why or 'no apartment door found' end
    return a.door, a.name, nil
end

--- ReadLiftFloorOf(pos, term) -> index, dz, floors, why, truncated. Which stop `pos` is on -- an ORDINAL into the
--- floors, lowest first, never the number on the wall -- and how far off it.
function NCN.ReadLiftFloorOf(pos, term)
    if not term then return nil, nil, nil, 'no lift to ask about' end
    local q = liftQuery(pos or term, 'floors')
    q.term = term
    local a, why = NCN.ReadInterior(q)
    if not a then return nil, nil, nil, why end
    if #(a.floors or {}) == 0 then return nil, nil, nil, a.why or 'no floors found' end
    if not pos then return nil, nil, a.floors, 'no position', a.truncated == true end
    return a.index, a.dz, a.floors, nil, a.truncated == true
end

--- ReadLiftFloors(term) -> floors, why, truncated. Every floor the lift serves, lowest first.
function NCN.ReadLiftFloors(term)
    local _, _, floors, why, truncated = NCN.ReadLiftFloorOf(nil, term)
    if not floors then return nil, why end
    return floors, nil, truncated
end

local function liftNamed(term) return NCN.ReadInterior({ op = 'name', term = term }) end

--- ReadLiftName(term) -> the shaft's prefab, in a few words.
function NCN.ReadLiftName(term)
    if not term then return 'no lift' end
    local a = liftNamed(term)
    return a and a.name or 'unnamed lift'
end

--- DescribeLift(term) -> the name and how far, for a log or a panel.
function NCN.DescribeLift(term)
    if not term then return 'no lift' end
    local a = liftNamed(term)
    return a and a.describe or ('%s, %.0fm away'):format(NCN.ReadLiftName(term), tonumber(term.dist) or 0)
end

--- ReadPrefabSegment(ref) -> the prefab component that names one lift shaft (the needle its floors share) | nil.
function NCN.ReadPrefabSegment(ref)
    local a = liftNamed({ ref = tostring(ref or '') })
    return a and a.segment or nil
end

-- ReadOrders(eid) -> {busy, running, age, still, queued} | nil, why. `still`: a drive's seconds without closing on its goal.
function NCN.ReadOrders(eid)
    if _nat.ReadOrders == nil then return nil, 'NCN_ReadOrders not registered -- old DLL?' end
    local ok, raw = pcall(_nat.ReadOrders, tostring(eid or ''))
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- ---- ORDER LISTS ON A BODY (order-queue-native.md §4; was npc/Orders.lua). The list is the DLL's; only the
-- Lua callback waiting on its `orders.done` lives here. Each reads NCN.QueueOrders / ReadOrders / ClearOrders /
-- SessionEpoch through the table, so a test sets those. ----

local _ordersDone = {}   -- [tag] = { fn = fn(outcome, eid), epoch = the session epoch it was queued in }
local _ordersSeq  = 0

local function ordersEid(npc)
    local ok, eid = pcall(function() return eidMod().Of(npc) end)
    return ok and eid or nil
end

--- GiveOrders(npc, orders, onDone, label) -> ok, why. `orders` = {{kind = 'rotate', at = {x, y, z}}, ...};
--- onDone(outcome, eid) is optional, outcome finished | near | stuck | nothing | cleared | gone.
function NCN.GiveOrders(npc, orders, onDone, label)
    local eid = ordersEid(npc)
    if not eid then return false, 'no eid for this body' end
    _ordersSeq = _ordersSeq + 1
    local tag = ('%s#%d'):format(tostring(label or 'orders'), _ordersSeq)
    local okJ, raw = pcall(require('lib/json').encode, { tag = tag, orders = orders })
    if not okJ then return false, 'the orders would not encode: ' .. tostring(raw) end
    if type(onDone) == 'function' then _ordersDone[tag] = { fn = onDone, epoch = (NCN.SessionEpoch()) } end
    local ok, why = NCN.QueueOrders(eid, raw)
    if not ok then _ordersDone[tag] = nil end
    return ok == true, why
end

--- OrdersBusy(npc) -> bool. Is a list open on this body? Unreadable is false.
function NCN.OrdersBusy(npc)
    local eid = ordersEid(npc)
    if not eid then return false end
    local t = NCN.ReadOrders(eid)
    return type(t) == 'table' and t.busy == true
end

--- CancelOrders(npc) -> was there a list. CancelAllOrders() is every body's (a fast travel).
function NCN.CancelOrders(npc)
    local eid = ordersEid(npc)
    if not eid then return false end
    return NCN.ClearOrders(eid) == true
end
function NCN.CancelAllOrders() return NCN.ClearOrders(nil) == true end

--- OrdersDone(ev): the `orders.done` event. A list from a world we left is dropped with its callback.
function NCN.OrdersDone(ev)
    local row = _ordersDone[ev.tag]
    _ordersDone[ev.tag] = nil
    if type(row) ~= 'table' then return end
    local here = NCN.SessionEpoch()
    if here ~= nil and ev.epoch ~= nil and here ~= tonumber(ev.epoch) then return end
    local ok, err = pcall(row.fn, ev.outcome, ev.eid)
    if not ok then print(('[NCN][orders] %s: onDone threw: %s'):format(tostring(ev.tag), tostring(err))) end
end

--- ForgetOrders(): callbacks of an older session's lists. A fast travel keeps the epoch, so the `cleared`
--- events CancelAllOrders just queued still reach theirs.
function NCN.ForgetOrders()
    local here = NCN.SessionEpoch()
    for tag, row in pairs(_ordersDone) do
        if here == nil or row.epoch ~= here then _ordersDone[tag] = nil end
    end
end

-- WriteLensSpawn(spec) -> true | nil, why. spec = {tag, template, x, y, z, yaw, pitch, fov}. holo-studio.md §6.
function NCN.WriteLensSpawn(spec)
    if _nat.WriteLensSpawn == nil then return nil, 'NCN_WriteLensSpawn not registered -- old DLL?' end
    local okE, raw = pcall(json.encode, spec)
    if not okE then return nil, 'the spec did not encode: ' .. tostring(raw) end
    local ok, why = pcall(_nat.WriteLensSpawn, raw)
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    if why ~= '' then return nil, tostring(why) end
    return true
end

-- ReadLens() -> {state, eid, tag, why, enabled, known} | nil, why. state: none | streaming | up | failed.
function NCN.ReadLens()
    if _nat.ReadLens == nil then return nil, 'NCN_ReadLens not registered -- old DLL?' end
    local ok, raw = pcall(_nat.ReadLens)
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- WriteLensEnabled(on) -> toggled | nil, why. False = no lens up.
function NCN.WriteLensEnabled(on)
    if _nat.WriteLensEnabled == nil then return nil, 'NCN_WriteLensEnabled not registered -- old DLL?' end
    local ok, done = pcall(_nat.WriteLensEnabled, on == true)
    if not ok then return nil, 'call failed: ' .. tostring(done) end
    return done == true
end

-- WriteLensFree(frames, frame) -> true | nil, why. Switches it off, then frees it no sooner than `frames`;
-- `frame` is Lifecycle.Frame() now, so the DLL's free line carries an f= on Lua's clock.
function NCN.WriteLensFree(frames, frame)
    if _nat.WriteLensFree == nil then return nil, 'NCN_WriteLensFree not registered -- old DLL?' end
    local ok, why = pcall(_nat.WriteLensFree, math.floor(tonumber(frames) or 0), math.floor(tonumber(frame) or -1))
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    if why ~= '' then return nil, tostring(why) end
    return true
end

-- WriteFillSpawn(spec) -> true | nil, why. spec = {x, y, z, replace, intensity, radius, r, g, b}: the selfie's
-- fill light, placed per shot. WriteFillLook(look) retunes it, live if lit. npc-selfie.md §3.1.
function NCN.WriteFillSpawn(spec)
    if _nat.WriteFillSpawn == nil then return nil, 'NCN_WriteFillSpawn not registered -- old DLL?' end
    local okE, raw = pcall(json.encode, spec)
    if not okE then return nil, 'the spec did not encode: ' .. tostring(raw) end
    local ok, why = pcall(_nat.WriteFillSpawn, raw)
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    if why ~= '' then return nil, tostring(why) end
    return true
end

function NCN.WriteFillLook(look)
    if _nat.WriteFillLook == nil then return nil, 'NCN_WriteFillLook not registered -- old DLL?' end
    local okE, raw = pcall(json.encode, look)
    if not okE then return nil, 'the look did not encode: ' .. tostring(raw) end
    local ok, why = pcall(_nat.WriteFillLook, raw)
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    if why ~= '' then return nil, tostring(why) end
    return true
end

-- ReadFill() -> {state, eid, why, on, known, intensity, radius, r, g, b} | nil, why.
function NCN.ReadFill()
    if _nat.ReadFill == nil then return nil, 'NCN_ReadFill not registered -- old DLL?' end
    local ok, raw = pcall(_nat.ReadFill)
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- WriteFillFree(frames, frame) -> true | nil, why. As WriteLensFree.
function NCN.WriteFillFree(frames, frame)
    if _nat.WriteFillFree == nil then return nil, 'NCN_WriteFillFree not registered -- old DLL?' end
    local ok, why = pcall(_nat.WriteFillFree, math.floor(tonumber(frames) or 0), math.floor(tonumber(frame) or -1))
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    if why ~= '' then return nil, tostring(why) end
    return true
end

-- The main menu's state and the game's saves (docs/design/save-control.md). Reads return the decoded
-- table; writes return true once the DLL queued or started it, else nil + why.
local function saveRead(short)
    if _nat[short] == nil then return nil, 'NCN_' .. short .. ' not registered -- old DLL?' end
    local ok, raw = pcall(_nat[short])
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

local function saveWrite(short, ...)
    if _nat[short] == nil then return nil, 'NCN_' .. short .. ' not registered -- old DLL?' end
    local ok, why = pcall(_nat[short], ...)
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    if why ~= '' then return nil, tostring(why) end
    return true
end

-- ReadMenuState() -> {state, known, listening, ready, why}: boot-menu | menu-after-game | loading | game | unknown;
-- ready = the engine hid this game's loading screen, i.e. the load is over.
function NCN.ReadMenuState() return saveRead('ReadMenuState') end
-- ReadSaves() -> {root, rows[], skipped[]}: the save folders off disk, newest first.
function NCN.ReadSaves() return saveRead('ReadSaves') end
-- ReadCanSave() -> {can, known, reasons[], why}.
function NCN.ReadCanSave() return saveRead('ReadCanSave') end

-- ReadSaveCount() -> n | nil, why. The engine's count; nil when it could not be asked.
function NCN.ReadSaveCount()
    if _nat.ReadSaveCount == nil then return nil, 'NCN_ReadSaveCount not registered -- old DLL?' end
    local ok, n = pcall(_nat.ReadSaveCount)
    if not ok then return nil, 'call failed: ' .. tostring(n) end
    if type(n) ~= 'number' or n < 0 then return nil, 'the engine would not count' end
    return n
end

-- WriteSaveLoad(name) / WriteSaveDelete(name): by the save's folder name ("ManualSave-12").
function NCN.WriteSaveLoad(name) return saveWrite('WriteSaveLoad', tostring(name or '')) end
function NCN.WriteSaveDelete(name) return saveWrite('WriteSaveDelete', tostring(name or '')) end
-- WriteSave(kind, name): kind quick | manual | quit | main-menu (also load | delete, with name). No override: it would
-- hit another save.
function NCN.WriteSave(kind, name) return saveWrite('WriteSave', tostring(kind or ''), tostring(name or '')) end

-- ClearWeaponAim(eid) -> was one held | nil, why.
function NCN.ClearWeaponAim(eid)
    if _nat.ClearWeaponAim == nil then return nil, 'NCN_ClearWeaponAim not registered -- old DLL?' end
    local ok, was = pcall(_nat.ClearWeaponAim, tostring(eid or ''))
    if not ok then return nil, 'call failed: ' .. tostring(was) end
    return was == true
end

-- WriteUpperBodyAim(eid, on) -> true | nil, why. Off puts back the state the AI holds.
function NCN.WriteUpperBodyAim(eid, on)
    if _nat.WriteUpperBodyAim == nil then return nil, 'NCN_WriteUpperBodyAim not registered -- old DLL?' end
    local ok, why = pcall(_nat.WriteUpperBodyAim, tostring(eid or ''), on == true)
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    if why ~= '' then return nil, tostring(why) end
    return true
end

-- ClearArmManual() -> was one held | nil, why.
function NCN.ClearArmManual()
    if _nat.ClearArmManual == nil then return nil, 'NCN_ClearArmManual not registered -- old DLL?' end
    local ok, was = pcall(_nat.ClearArmManual)
    if not ok then return nil, 'call failed: ' .. tostring(was) end
    return was == true
end

-- StartArmProbe(eid, preset) -> true | nil, why. The same probe, the gun arm under a LookatPreset record.
function NCN.StartArmProbe(eid, preset)
    if _nat.StartArmProbe == nil then return nil, 'NCN_StartArmProbe not registered -- old DLL?' end
    local ok, why = pcall(_nat.StartArmProbe, tostring(eid or ''), tostring(preset or ''))
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    if why ~= '' then return nil, tostring(why) end
    return true
end

-- StopLookProbe() -> was one running | nil, why. Takes off whatever the probe still holds.
function NCN.StopLookProbe()
    if _nat.StopLookProbe == nil then return nil, 'NCN_StopLookProbe not registered -- old DLL?' end
    local ok, was = pcall(_nat.StopLookProbe)
    if not ok then return nil, 'call failed: ' .. tostring(was) end
    return was == true
end

-- WriteLook(want) -> true | nil, why. One look on one layer of one body, sent on the native tick:
-- { eid, layer = 'scene'|'glance'|'talk'|'base', target = eid | at = {x, y, z}, slot, parts }.
-- Ids are STRINGS: a uint64 does not survive a JSON number.
function NCN.WriteLook(want)
    if _nat.WriteLook == nil then return nil, 'NCN_WriteLook not registered -- old DLL?' end
    local okE, blob = pcall(function() return json.encode(want or {}) end)
    if not okE then return nil, 'could not encode: ' .. tostring(blob) end
    local ok, why = pcall(_nat.WriteLook, blob)
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    if why ~= '' then return nil, tostring(why) end
    return true
end

-- ClearLook(eid, layer) -> queued | nil, why. layer nil = every layer of that body.
function NCN.ClearLook(eid, layer)
    if _nat.ClearLook == nil then return nil, 'NCN_ClearLook not registered -- old DLL?' end
    local ok, queued = pcall(_nat.ClearLook, tostring(eid or ''), tostring(layer or ''))
    if not ok then return nil, 'call failed: ' .. tostring(queued) end
    return queued == true
end

-- SetVehicleEventWatch(on) -> true | nil, why. Off by default; nothing is counted until it is on.
function NCN.SetVehicleEventWatch(on)
    if _nat.SetVehicleEventWatch == nil then return nil, 'NCN_SetVehicleEventWatch not registered -- old DLL?' end
    local ok, why = pcall(_nat.SetVehicleEventWatch, on == true)
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    return true
end

-- ReadVehicleEvents() -> JSON string {watching, near, far, bump, stuck, flipped, water, horn, costCalls, costUs} | nil, why.
function NCN.ReadVehicleEvents()
    if _nat.ReadVehicleEvents == nil then return nil, 'NCN_ReadVehicleEvents not registered -- old DLL?' end
    local ok, s = pcall(_nat.ReadVehicleEvents)
    if not ok or type(s) ~= 'string' then return nil, 'call failed: ' .. tostring(s) end
    return s
end

-- ReadJamHead(radius) -> JSON string {ok, saw, unread, returned, filter, saturated, ownedKnown, cars[{eid, x, y, fx,
-- fy, lane, moving, ours, player}], queues[{lane, head, headPlayer, headX, headY, stopped, movingAhead, members,
-- waits[{car, on}], ours}], honk{car, driver, ageS, inRadius, queue, ours} | null} | nil, why. The queues near V
-- (world/JamHead), read now, for the debug side; the cars come from the engine's own vehicle list (no cap). The
-- honk's own read is ReadHonkJam.
function NCN.ReadJamHead(radius)
    if _nat.ReadJamHead == nil then return nil, 'NCN_ReadJamHead not registered -- old DLL?' end
    local ok, s = pcall(_nat.ReadJamHead, tonumber(radius) or 40.0)
    if not ok or type(s) ~= 'string' then return nil, 'call failed: ' .. tostring(s) end
    return s
end

-- ReadHonkJam() -> JSON string: the jam read made at the last honk within 40 m of V, ReadJamHead's shape plus
-- honkAgeS; {ok=false, why='no honk yet'} before the first. A copy: nothing is read from the engine here.
function NCN.ReadHonkJam()
    if _nat.ReadHonkJam == nil then return nil, 'NCN_ReadHonkJam not registered -- old DLL?' end
    local ok, s = pcall(_nat.ReadHonkJam)
    if not ok or type(s) ~= 'string' then return nil, 'call failed: ' .. tostring(s) end
    return s
end

-- ReadLooks() -> JSON string {installed, rows, totals} | nil, why.
function NCN.ReadLooks()
    if _nat.ReadLooks == nil then return nil, 'NCN_ReadLooks not registered -- old DLL?' end
    local ok, s = pcall(_nat.ReadLooks)
    if not ok or type(s) ~= 'string' then return nil, 'call failed: ' .. tostring(s) end
    return s
end

-- The native gaze answers {ok, why}; a missing native or a bad reply is (false, why), never a silent yes.
local function gazeAnswer(name, ...)
    if _nat[name] == nil then return false, 'NCN_' .. name .. ' not registered -- old DLL?' end
    local ok, s = pcall(_nat[name], ...)
    if not ok then return false, 'call failed: ' .. tostring(s) end
    local okD, t = pcall(function() return json.decode(s) end)
    if not okD or type(t) ~= 'table' then return false, 'unreadable answer: ' .. tostring(s) end
    return t.ok == true, tostring(t.why or '')
end

-- StartGaze(eid) -> ok, why. BeginGaze: the look/look-away cycle starts, looking.
function NCN.StartGaze(eid) return gazeAnswer('StartGaze', tostring(eid or '')) end

-- WriteGazeAim(eid, atEid, reason, ours) -> ok, why. Facing.Aim's head half; atEid nil = V.
function NCN.WriteGazeAim(eid, atEid, reason, ours)
    return gazeAnswer('WriteGazeAim', tostring(eid or ''), tostring(atEid or ''), tostring(reason or ''), ours == true)
end

-- EndGaze(eid) -> sent | nil, why.
function NCN.EndGaze(eid)
    if _nat.EndGaze == nil then return nil, 'NCN_EndGaze not registered -- old DLL?' end
    local ok, r = pcall(_nat.EndGaze, tostring(eid or ''))
    if not ok then return nil, 'call failed: ' .. tostring(r) end
    return r == true
end

-- WriteGazePose(eid, animating, unaware) -> sent | nil, why. SetAnimating's head half.
function NCN.WriteGazePose(eid, animating, unaware)
    if _nat.WriteGazePose == nil then return nil, 'NCN_WriteGazePose not registered -- old DLL?' end
    local ok, r = pcall(_nat.WriteGazePose, tostring(eid or ''), animating == true, unaware == true)
    if not ok then return nil, 'call failed: ' .. tostring(r) end
    return r == true
end

-- WriteLookSceneGate(tier) -> true | nil, why. Our looks are held while V's scene tier >= this (§12.6).
function NCN.WriteLookSceneGate(tier)
    if _nat.WriteLookSceneGate == nil then return nil, 'NCN_WriteLookSceneGate not registered -- old DLL?' end
    local ok, r = pcall(_nat.WriteLookSceneGate, math.floor(tonumber(tier) or 3))
    if not ok then return nil, 'call failed: ' .. tostring(r) end
    return r == true
end

-- ReadSceneTier() -> {known, tier, gate, active[, why]} | nil, why. V's scene tier against the look gate.
function NCN.ReadSceneTier()
    if _nat.ReadSceneTier == nil then return nil, 'NCN_ReadSceneTier not registered -- old DLL?' end
    local ok, raw = pcall(_nat.ReadSceneTier)
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- WriteGazeTarget(eid, atEid, paired) -> sent | nil, why. A synced pair's target; atEid nil = V.
function NCN.WriteGazeTarget(eid, atEid, paired)
    if _nat.WriteGazeTarget == nil then return nil, 'NCN_WriteGazeTarget not registered -- old DLL?' end
    local ok, r = pcall(_nat.WriteGazeTarget, tostring(eid or ''), tostring(atEid or ''), paired == true)
    if not ok then return nil, 'call failed: ' .. tostring(r) end
    return r == true
end

-- WriteGazeCamera(want) -> true | nil, why. { eid, target = eid | nil (off), parts, renew }.
function NCN.WriteGazeCamera(want)
    if _nat.WriteGazeCamera == nil then return nil, 'NCN_WriteGazeCamera not registered -- old DLL?' end
    local okE, blob = pcall(function() return json.encode(want or {}) end)
    if not okE then return nil, 'could not encode: ' .. tostring(blob) end
    local ok, why = pcall(_nat.WriteGazeCamera, blob)
    if not ok then return nil, 'call failed: ' .. tostring(why) end
    if why ~= '' then return nil, tostring(why) end
    return true
end

-- ReadGaze(eid) -> row table ({} = no row) | nil, why. {cycling, on, t, target, animating, unaware, paired, camera}
function NCN.ReadGaze(eid)
    if _nat.ReadGaze == nil then return nil, 'NCN_ReadGaze not registered -- old DLL?' end
    local ok, s = pcall(_nat.ReadGaze, tostring(eid or ''))
    if not ok then return nil, 'call failed: ' .. tostring(s) end
    local okD, t = pcall(function() return json.decode(s) end)
    if not okD or type(t) ~= 'table' then return nil, 'unreadable answer: ' .. tostring(s) end
    return t
end

-- WriteShownNearby(speakerEid, rows) -> written | nil, why. rows: { {eid, label, known, name, id, roleWord} }.
function NCN.WriteShownNearby(speakerEid, rows)
    if _nat.WriteShownNearby == nil then return nil, 'NCN_WriteShownNearby not registered -- old DLL?' end
    local okE, blob = pcall(function() return json.encode(rows or {}) end)
    if not okE then return nil, 'could not encode: ' .. tostring(blob) end
    local ok, r = pcall(_nat.WriteShownNearby, tostring(speakerEid or ''), blob)
    if not ok then return nil, 'call failed: ' .. tostring(r) end
    if r ~= true then return nil, 'refused: speaker eid "' .. tostring(speakerEid) .. '" or rows not a list' end
    return true
end

-- The context's two body reads: (eid, npcId) -> the answer | nil, why.
local function readCtxOf(key, eid, npcId)
    if _nat[key] == nil then return nil, 'NCN_' .. key .. ' not registered -- old DLL?' end
    local ok, s = pcall(_nat[key], tostring(eid or ''), tostring(npcId or ''))
    if not ok then return nil, 'call failed: ' .. tostring(s) end
    local okD, t = pcall(function() return json.decode(s) end)
    if not okD or type(t) ~= 'table' then return nil, 'unreadable answer: ' .. tostring(s) end
    if t.ok ~= true then return nil, tostring(t.why or 'refused') end
    return t
end
-- ReadHireFacts(eid, npcId) -> {archetype, class, rateHour, rateNight} | nil, why. rateHour 0 = no rate for the trade.
function NCN.ReadHireFacts(eid, npcId) return readCtxOf('ReadHireFacts', eid, npcId) end
-- ReadActionWorld(eid, npcId) -> {inVehicle, followEnabled, carHere, gate, animMode, downed, adultContent} | nil, why.
function NCN.ReadActionWorld(eid, npcId) return readCtxOf('ReadActionWorld', eid, npcId) end

-- ReadShownNearby(speakerEid) -> rows ({} = never built) | nil, why. alsoLabel is filled natively.
function NCN.ReadShownNearby(speakerEid)
    if _nat.ReadShownNearby == nil then return nil, 'NCN_ReadShownNearby not registered -- old DLL?' end
    local ok, s = pcall(_nat.ReadShownNearby, tostring(speakerEid or ''))
    if not ok then return nil, 'call failed: ' .. tostring(s) end
    local okD, t = pcall(function() return json.decode(s) end)
    if not okD or type(t) ~= 'table' then return nil, 'unreadable answer: ' .. tostring(s) end
    return t
end

-- ReadMentioned(speakerEid, said, many) -> { ok, eid, label, why } | nil, why. many = a [TO:] list.
function NCN.ReadMentioned(speakerEid, said, many)
    if _nat.ReadMentioned == nil then return nil, 'NCN_ReadMentioned not registered -- old DLL?' end
    local ok, s = pcall(_nat.ReadMentioned, tostring(speakerEid or ''), tostring(said or ''), many == true)
    if not ok then return nil, 'call failed: ' .. tostring(s) end
    local okD, t = pcall(function() return json.decode(s) end)
    if not okD or type(t) ~= 'table' then return nil, 'unreadable answer: ' .. tostring(s) end
    return t
end

-- StartPowerProbe(reset) -> was it already on | nil, why. The probe listens from the main menu on and starts on;
-- this turns recording back on, and reset drops what was counted.
function NCN.StartPowerProbe(reset)
    if _nat.StartPowerProbe == nil then return nil, 'NCN_StartPowerProbe not registered -- old DLL?' end
    local ok, was = pcall(_nat.StartPowerProbe, reset == true)
    if not ok then return nil, 'call failed: ' .. tostring(was) end
    return was == true
end

-- StopPowerProbe() -> was it on | nil, why. The handlers stay registered and return at once.
function NCN.StopPowerProbe()
    if _nat.StopPowerProbe == nil then return nil, 'NCN_StopPowerProbe not registered -- old DLL?' end
    local ok, was = pcall(_nat.StopPowerProbe)
    if not ok then return nil, 'call failed: ' .. tostring(was) end
    return was == true
end

-- WriteBlackout(radius, off) -> JSON string | nil, why. off=true blacks out every loaded device and light within
-- radius of V plus the city lights, glow and street fuses; off=false powers back only what that cut.
function NCN.WriteBlackout(radius, off)
    if _nat.WriteBlackout == nil then return nil, 'NCN_WriteBlackout not registered -- old DLL?' end
    local ok, s = pcall(_nat.WriteBlackout, tonumber(radius) or 20.0, off ~= false)
    if not ok or type(s) ~= 'string' then return nil, 'call failed: ' .. tostring(s) end
    return s
end

-- WriteMeshAppearance(meshPath, appearance) -> JSON string | nil, why. Every placed mesh node of meshPath built from
-- now on is drawn in that appearance; "" stops it (power-grid.md §11).
function NCN.WriteMeshAppearance(meshPath, appearance)
    if _nat.WriteMeshAppearance == nil then return nil, 'NCN_WriteMeshAppearance not registered -- old DLL?' end
    local ok, s = pcall(_nat.WriteMeshAppearance, tostring(meshPath), tostring(appearance))
    if not ok or type(s) ~= 'string' then return nil, 'call failed: ' .. tostring(s) end
    return s
end

-- SpawnGeneric(spec) -> the spawn door's {token, eid | why} | nil, why. A new body through the mod's spawn door
-- (near V, or at spec.at stood on the walk mesh; spec.key names it) from V's body, spec.hair (a hair .ent path), and
-- the face, tone and clothes the spec names (generic-npc.md §2, §9). Its arrival is the door's `copy` events.
function NCN.SpawnGeneric(spec)
    return jsonCall('SpawnGeneric', json.encode(spec or {}))
end

-- WriteGenericClothes(eid, slots) -> {ok, done | why} | nil, why. slots = { slot_0 = {mesh=, app=} } puts one on;
-- slot_0 = false takes it off (generic-npc.md §4).
function NCN.WriteGenericClothes(eid, slots)
    return jsonCall('WriteGenericClothes', tostring(eid or ''), json.encode(slots or {}))
end

-- ReadGenericLook(eid, opts) -> {ok, job | why} | nil, why. The NPC with this eid as a look on V's body: their face,
-- tone and hair; opts = slots or clothes = 'own' (her garments as V items), walk ('Posh', ... 'plain'), and spawn =
-- {key, record, at} to spawn it through the door. Queued; the answer is a `generic_look` event {job, ok, spec |
-- spawned | why, worn, walk, feet, ...} (generic-npc.md §8, §9).
function NCN.ReadGenericLook(eid, opts)
    return jsonCall('ReadGenericLook', tostring(eid or ''), json.encode(opts or {}))
end

-- WriteGenericPerson(npcId, opts) -> {ok, job, from} | {ok, off, respawn} | nil, why. A kept or carried person on our
-- body: their look read off their live body (opts.eid, else their copy), kept on their row, worn by every copy of them;
-- a carried copy is rebuilt beside V. opts are ReadGenericLook's; {off = true} clears it. The answer is a
-- `generic_person` event {npcId, job, ok, why?, respawn} (generic-npc.md §9.3).
function NCN.WriteGenericPerson(npcId, opts)
    return jsonCall('WriteGenericPerson', tostring(npcId or ''), json.encode(opts or {}))
end

-- ReadSlotHeights(eid, slots) -> {origin = {x, y, z}, ground, slots = {name = z}} | nil, why. A body's height over
-- the ground and its slots' ("Head", "LeftFoot") -- a copy measured beside a vanilla NPC (generic-npc.md §9.4).
function NCN.ReadSlotHeights(eid, slots)
    return jsonCall('ReadSlotHeights', tostring(eid or ''), json.encode(slots or {}))
end

-- WriteGlowPower(group, level) -> JSON string {group, level, written, why?} | nil, why. The city's glow live through
-- REDGraph: group "windows" "neon" "ads" "holo" or "all"; 1 lit, 0 dark (power-grid.md §11).
function NCN.WriteGlowPower(group, level)
    if _nat.WriteGlowPower == nil then return nil, 'NCN_WriteGlowPower not registered -- old DLL?' end
    local ok, s = pcall(_nat.WriteGlowPower, tostring(group or 'all'), tonumber(level) or 1.0)
    if not ok or type(s) ~= 'string' then return nil, 'call failed: ' .. tostring(s) end
    return s
end

-- WriteGlowVariant(group, variant) -> JSON string {group, variant, switched} | nil, why. Debug look: 1 = the bake's
-- debug version (neon: green paint, to tell shaded paint from reflection), 0 = normal.
function NCN.WriteGlowVariant(group, variant)
    if _nat.WriteGlowVariant == nil then return nil, 'NCN_WriteGlowVariant not registered -- old DLL?' end
    local ok, s = pcall(_nat.WriteGlowVariant, tostring(group or 'all'), math.floor(tonumber(variant) or 0))
    if not ok or type(s) ~= 'string' then return nil, 'call failed: ' .. tostring(s) end
    return s
end

-- ReadGlowPower() -> JSON string {redgraph, api, level{}, groups{}, leases[]} | nil, why. Is REDGraph in the game.
function NCN.ReadGlowPower()
    if _nat.ReadGlowPower == nil then return nil, 'NCN_ReadGlowPower not registered -- old DLL?' end
    local ok, s = pcall(_nat.ReadGlowPower)
    if not ok or type(s) ~= 'string' then return nil, 'call failed: ' .. tostring(s) end
    return s
end

-- WriteStaticLights(lit, radius) -> JSON string {lit, hidden, shown, known, why?} | nil, why. The sector's baked
-- light nodes (neon spill, fittings) within radius of V hidden or shown; radius <= 0 means every built one.
function NCN.WriteStaticLights(lit, radius)
    if _nat.WriteStaticLights == nil then return nil, 'NCN_WriteStaticLights not registered -- old DLL?' end
    local ok, s = pcall(_nat.WriteStaticLights, lit and true or false, tonumber(radius) or 0.0)
    if not ok or type(s) ~= 'string' then return nil, 'call failed: ' .. tostring(s) end
    return s
end

-- ReadPowerProbe(radius) -> JSON string {armed, kinds, thread, handlerUs, near[] ...} | nil, why.
function NCN.ReadPowerProbe(radius)
    if _nat.ReadPowerProbe == nil then return nil, 'NCN_ReadPowerProbe not registered -- old DLL?' end
    local ok, s = pcall(_nat.ReadPowerProbe, tonumber(radius) or 40.0)
    if not ok or type(s) ~= 'string' then return nil, 'call failed: ' .. tostring(s) end
    return s
end

-- ReadLookProbe() -> JSON string {installed, running, step, of, lines} | nil, why.
function NCN.ReadLookProbe()
    if _nat.ReadLookProbe == nil then return nil, 'NCN_ReadLookProbe not registered -- old DLL?' end
    local ok, s = pcall(_nat.ReadLookProbe)
    if not ok or type(s) ~= 'string' then return nil, 'call failed: ' .. tostring(s) end
    return s
end

-- RestoreSession: (snapId:String) → restore working memory from a save's snapshot.
-- Empty string clears memory to fresh (a save with no prior conversation). On load.
function NCN.RestoreSession(snapId)
    if not guard() then return end
    if _nat.RestoreSession == nil then return end
    pcall(_nat.RestoreSession, tostring(snapId or ''))
end

-- DumpType: (typeName:String) → String. Reflects a live game RTTI class (methods + props
-- from the running registry). Diagnostic for "does type X expose method Y?". '' if unavailable.
function NCN.DumpType(typeName)
    if not guard() then return '' end
    if _nat.DumpType == nil then return '' end
    local ok, result = pcall(_nat.DumpType, tostring(typeName or ''))
    if not ok then return '' end
    return result or ''
end

-- RedFS reads the player's own .archive depot. Every argument is a depot PATH or a hash as a
-- DECIMAL STRING -- Lua is doubles and cannot hold a u64, which is why nothing here takes a number.
-- Returns '' when the DLL was built without RedFS; the caller prints that as "not built in".
function NCN.MeshPathFromHash(hashOrPath)
    if not guard() then return '' end
    if _nat.MeshPathFromHash == nil then return '' end
    local ok, result = pcall(_nat.MeshPathFromHash, tostring(hashOrPath or ''))
    return (ok and result) or ''
end

-- MeshPathOf(hash) -> (path, known) -- the strict reading, for a caller that PARSES the answer.
-- MeshPathFromHash reports failure as a diagnostic sentence, which is right for the probe panel that
-- prints it and wrong here: the grammar reads nouns out of any string.
--
-- `known` IS THE HALF A CALLER CACHES ON. Three of that native's failures are transient -- a body scan
-- running, the depot still mounting, the path cache still building (it says "ask again shortly"), plus
-- the window before the natives resolve -- and remembering one of those as "this mesh has no name"
-- poisons the answer for the rest of the session. Only '(' replies WITHOUT that retry hint are the
-- depot's considered "no".
function NCN.MeshPathOf(hash)
    local p = NCN.MeshPathFromHash(hash)
    if p ~= '' and p:sub(1, 1) ~= '(' and p:find('[\\/]') and p:find('%.%a+$') then
        return p, true
    end
    return '', (p:sub(1, 1) == '(' and not p:find('ask again', 1, true))
end

function NCN.ResourceExists(hashOrPath)
    if not guard() then return '' end
    if _nat.ResourceExists == nil then return '' end
    local ok, result = pcall(_nat.ResourceExists, tostring(hashOrPath or ''))
    return (ok and result) or ''
end

-- DepotStatus() -> a multi-line report of where RedFS is, or the reason there is none.
--
-- SAFE TO CALL AT ANY TIME, including before the mount finishes -- that IS the interesting moment.
-- The open starts on a worker when the host is built (main menu), so a panel drawing this every
-- frame is reading atomics, not touching the depot.
--
-- Never nil: an absent DLL, an unregistered native and a thrown call each say which, because a blank
-- status row and a broken one look identical on screen.
function NCN.DepotStatus()
    if not guard() then return 'natives not resolved (DLL missing, or not loaded yet)' end
    if _nat.DepotStatus == nil then
        return 'NCN_DepotStatus not registered -- DLL predates the native, or was built without RedFS'
    end
    local ok, result = pcall(_nat.DepotStatus)
    if not ok then return 'call threw: ' .. tostring(result) end
    if type(result) ~= 'string' or result == '' then return 'native returned nothing' end
    return result
end

-- MeshFind(pattern[, limit]) -> { paths }, total. The only way to DISCOVER a mesh path in-game: a
-- runtime mesh is a hash, so without this the paths have to be generated offline and typed in.
-- `total` is every match; #paths is what the native was willing to hand over (see its cap). A first
-- return value that is a plain list keeps the common case -- iterate the results -- free of parsing.
-- EVERY FAILURE PATH NAMES ITSELF. The first cut of this returned `{}, 0` for an absent DLL, an
-- unresolved native, a thrown call and a one-line error reply alike -- so a native that was never
-- called and a search that matched nothing printed the same "0 of 0", and the first in-game run cost
-- a debugging session that had no evidence in it. Third arg is the reason, nil on success.
function NCN.MeshFind(pattern, limit)
    if not guard() then return {}, 0, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.MeshFind == nil then
        return {}, 0, 'NCN_MeshFind not registered -- DLL predates the native, or was built without RedFS'
    end
    local ok, result = pcall(_nat.MeshFind, tostring(pattern or ''), tostring(limit or ''))
    if not ok then return {}, 0, 'call threw: ' .. tostring(result) end
    if type(result) ~= 'string' then return {}, 0, 'native returned ' .. type(result) end
    if result == '' then return {}, 0, 'native returned an empty string' end

    -- The native leads with "<n> match(es)[, showing <m>]" and then one path per line. An ERROR reply
    -- is a single line with NO trailing newline ("depot unavailable", "no path dictionary loaded"),
    -- so splitting on the first newline fails for exactly the replies worth reading -- which is how
    -- they became a silent zero. Treat a newline-less reply as the whole message.
    local head, rest = result:match('^([^\n]*)\n(.*)$')
    if not head then head, rest = result, '' end
    if not head:match('^%d') then return {}, 0, head end

    local total = tonumber(head:match('^(%d+)')) or 0
    local paths = {}
    for line in rest:gmatch('([^\n]+)') do paths[#paths + 1] = line end
    return paths, total
end

function NCN.MeshInfo(hashOrPath)
    if not guard() then return '' end
    if _nat.MeshInfo == nil then return '' end
    local ok, result = pcall(_nat.MeshInfo, tostring(hashOrPath or ''))
    return (ok and result) or ''
end

-- BodyScan: START a scan for every body mesh under the matching archives, with the .archive that
-- owns each. Returns at once ('started'); the work runs on a worker thread because a heavy load
-- order is 143k files and ~14s, which on the game thread is a 14s freeze. Poll BodyScanResult.
-- Empty filter = archive\pc\mod\, which is NOT a small set: pass a substring to narrow it.
-- NAMES EVERY FAILURE, like DepotStatus above. '' used to mean "no DLL", "native not registered",
-- "the call threw" and "the native said nothing" all at once -- and the native now answers a REFUSAL
-- here (a boot teach holds the dictionary), so a blank is the one thing this must never return.
function NCN.BodyScan(archiveFilter)
    if not guard() then return 'natives not resolved (DLL missing, or not loaded yet)' end
    if _nat.BodyScan == nil then
        return 'NCN_BodyScan not registered -- DLL predates the native, or was built without RedFS'
    end
    local ok, result = pcall(_nat.BodyScan, tostring(archiveFilter or ''))
    if not ok then return 'call threw: ' .. tostring(result) end
    if type(result) ~= 'string' or result == '' then return 'native returned nothing' end
    return result
end

-- '' while the scan is still running; the report exactly once when it finishes.
--
-- SO A FAILURE MUST NOT RETURN ''. The panel polls this on a Cron that only stops on a non-empty
-- answer, so a broken call answering '' is not a wrong value -- it is a poll that never ends.
function NCN.BodyScanResult()
    if not guard() then return 'natives not resolved (DLL missing, or not loaded yet)' end
    if _nat.BodyScanResult == nil then return 'NCN_BodyScanResult not registered' end
    local ok, result = pcall(_nat.BodyScanResult)
    if not ok then return 'call threw: ' .. tostring(result) end
    return type(result) == 'string' and result or ''
end

-- Same rule, same reason: '' here reads as "no progress yet", not as "this is broken".
function NCN.BodyScanProgress()
    if not guard() then return 'natives not resolved' end
    if _nat.BodyScanProgress == nil then return 'NCN_BodyScanProgress not registered' end
    local ok, result = pcall(_nat.BodyScanProgress)
    if not ok then return 'call threw: ' .. tostring(result) end
    return type(result) == 'string' and result or ''
end

-- OutfitRead(entHash[, appearance]) -> 'started' | 'busy' | why not. Poll OutfitResult after.
-- `target` is EITHER a TweakDB record id ("Character.Panam") OR a ResourcePath hash as digits.
--
-- A RECORD IS THE EASY ONE: the native resolves it through TweakDB itself, because Lua cannot --
-- `EntityTemplatePath()` returns a userdata that exposes neither a hash nor a printable path.
--
-- NOT A DEPOT PATH. The native does not hash a string (that is the sibling MeshPathFromHash), so a
-- path would be read as a record id and answer "TweakDB has no flat ...".
function NCN.OutfitRead(target, appearance)
    if not guard() then return 'natives not resolved (DLL missing, or not loaded yet)' end
    if _nat.OutfitRead == nil then return 'NCN_OutfitRead not registered -- DLL predates the native' end
    local ok, result = pcall(_nat.OutfitRead, tostring(target or ''), tostring(appearance or ''))
    if not ok then return 'call threw: ' .. tostring(result) end
    if type(result) ~= 'string' or result == '' then return 'native returned nothing' end
    return result
end

-- OutfitResult() -> table | nil, reason. nil with NO reason means "still working, poll again"; nil
-- WITH one means it will never arrive. The two must not look alike -- that is the whole retry rule.
--
-- ONLY '' IS "STILL WORKING". A non-string reply is a broken native, not a slow one, and the first
-- cut folded the two together -- so a caller polled its full timeout and then reported no cause.
function NCN.OutfitResult()
    if not guard() then return nil, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.OutfitResult == nil then return nil, 'NCN_OutfitResult not registered -- DLL predates the native' end
    local ok, result = pcall(_nat.OutfitResult)
    if not ok then return nil, 'call threw: ' .. tostring(result) end
    if type(result) ~= 'string' then
        return nil, 'the native answered ' .. type(result) .. ', not a string'
    end
    if result == '' then return nil end   -- still working; the ONLY retry case
    local parsed
    local okJ, err = pcall(function() parsed = json.decode(result) end)
    if not okJ or type(parsed) ~= 'table' then
        -- BOTH HALVES. The decoder says WHERE it gave up (line/col) and the payload says WHAT it was
        -- handed; either alone leaves you guessing at the other.
        return nil, ('the reply did not parse: %s -- reply began: %s')
                    :format(tostring(err or ('decoded to a ' .. type(parsed))), result:sub(1, 80))
    end
    return parsed
end

-- ReadRecord(recordId) -> table | nil, why. Every field a Character record HAS, walked off its RTTI
-- class rather than a list we maintain: field -> { type, value }.
-- A NAME OR A NUMBER: a packed TweakDBID works too, which is what ReadRecordSurvey's examples are.
--
-- `value` is a RENDERING, and `type` is what says how to read it -- an equipment group and a display
-- name both arrive as text.
function NCN.ReadRecord(recordId)
    if not guard() then return nil, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.ReadRecord == nil then return nil, 'NCN_ReadRecord not registered -- DLL predates the native' end
    local ok, raw = pcall(_nat.ReadRecord, tostring(recordId or ''))
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'the native answered nothing' end
    local parsed
    local okJ, err = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then
        return nil, 'the reply did not parse: ' .. tostring(err)
    end
    if parsed.ok == false then return nil, tostring(parsed.error or 'the record could not be read') end
    return parsed
end

-- WriteRecordFlats(dst, src, fields) -> copied, why. `fields` is a list or a comma string, and
-- either record may be a name or a packed TweakDBID.
--
-- COPY, NOT SET: TweakDB pools its values, so writing one in place changes it for every record that
-- shares it. Pointing this record's flat at another record's value allocates nothing.
--
-- THE BODY IS NOT REBUILT -- flats are read at spawn, so the live puppet keeps the old ones. That is
-- the caller's decision.
--
-- GAME THREAD. Safe from here (an RTTI call is the game thread); a web caller must queue.
function NCN.WriteRecordFlats(dst, src, fields)
    if not guard() then return 0, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.WriteRecordFlats == nil then
        return 0, 'NCN_WriteRecordFlats not registered -- DLL predates the native'
    end
    local csv = fields
    if type(fields) == 'table' then csv = table.concat(fields, ',') end
    local ok, raw = pcall(_nat.WriteRecordFlats, tostring(dst or ''), tostring(src or ''),
                          tostring(csv or ''))
    if not ok then return 0, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return 0, 'the native answered nothing' end
    local parsed
    local okJ = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then return 0, 'the reply did not parse' end
    -- A PARTIAL COPY IS NOT A FAILURE, and `missing` is how the caller sees which half it got.
    local n = tonumber(parsed.copied) or 0
    -- THE TOTAL FAILURE KEEPS THE LISTS. `ok` is `committed and copied > 0`, so copied == 0 ALWAYS
    -- arrives as ok == false -- the one case with nothing else to go on, and the one where returning
    -- the native's single sentence would drop every field list in the reply.
    local bits = {}
    if parsed.ok == false then bits[#bits + 1] = tostring(parsed.error or 'the copy was refused') end
    -- THREE REFUSALS, NAMED APART: `missing` is a field one record does not have; `mismatched` is one
    -- whose SOURCE TYPE disagrees with the destination; `undeclared` is one we had nothing to check
    -- against. Different causes, different fixes, and folding them sends the reader hunting a typo
    -- that is not there.
    local miss = parsed.missing
    if type(miss) == 'table' and #miss > 0 then
        bits[#bits + 1] = 'absent on one of the two records: ' .. table.concat(miss, ', ')
    end
    local bad = parsed.mismatched
    if type(bad) == 'table' and #bad > 0 then
        bits[#bits + 1] = 'wrong type for the destination: ' .. table.concat(bad, ', ')
    end
    local unk = parsed.undeclared
    if type(unk) == 'table' and #unk > 0 then
        -- NOT ABSENT AND NOT WRONG: on both records, with nothing to type-check against. Says which
        -- of the two reasons it is, because a failed class read is our problem and not the field's.
        bits[#bits + 1] = (parsed.classRead == false
            and 'unchecked -- the destination class would not read: '
            or  'unchecked -- neither the record nor the destination flat declares a type: ')
            .. table.concat(unk, ', ')
    end
    if #bits > 0 then return n, table.concat(bits, '; ') end
    return n, nil
end

-- ReadNpcRecord(npcId) -> table | nil, why. The same shape as ReadRecord, resolved from an npcId:
-- the row and the record are BOTH read inside the DLL, so this needs no body and no world.
function NCN.ReadNpcRecord(npcId)
    if not guard() then return nil, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.ReadNpcRecord == nil then return nil, 'NCN_ReadNpcRecord not registered -- DLL predates the native' end
    local ok, raw = pcall(_nat.ReadNpcRecord, tostring(npcId or ''))
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'the native answered nothing' end
    local parsed
    local okJ = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then return nil, 'the reply did not parse' end
    if parsed.ok == false then return nil, tostring(parsed.error or 'the record could not be read') end
    return parsed
end

-- ReadRecordLoadout(recordId) -> table | nil, why. What ONE record grants: archetype, body class,
-- rarity, `archetypeStats` (the Is*Archetype flags its abilities grant), the items each equipment
-- group hands over, and `default` (the game's own fallback).
-- Cold -- no body, no world. Unlike ReadRecord the ids are followed, not returned raw.
-- `armed` is GRANTED, not held: an idle NPC keeps the weapon stowed until they draw.
function NCN.ReadRecordLoadout(recordId)
    if not guard() then return nil, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.ReadRecordLoadout == nil then return nil, 'NCN_ReadRecordLoadout not registered -- DLL predates the native' end
    local ok, raw = pcall(_nat.ReadRecordLoadout, tostring(recordId or ''))
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'the native answered nothing' end
    local parsed
    local okJ = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then return nil, 'the reply did not parse' end
    if parsed.ok == false then return nil, tostring(parsed.error or 'the read failed') end
    return parsed
end

-- The two loadout writes' pcall result, decoded. -> ok, why, reply
local function loadoutReply(ok, raw)
    if not ok then return false, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return false, 'the native answered nothing' end
    local parsed
    local okJ = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then return false, 'the reply did not parse' end
    if parsed.ok ~= true then return false, tostring(parsed.error or 'refused'), parsed end
    return true, nil, parsed
end

-- WriteRecordLoadout(record, slot, item) -> ok, why, reply. The record's <slot> group names the item:
-- a clone of ours gets a group of its own, a shipped record its entries (npc-weapon-handoff.md §3).
function NCN.WriteRecordLoadout(record, slot, item)
    if not guard() then return false, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.WriteRecordLoadout == nil then return false, 'NCN_WriteRecordLoadout not registered -- DLL predates the native' end
    return loadoutReply(pcall(_nat.WriteRecordLoadout, tostring(record or ''), tostring(slot or ''), tostring(item or '')))
end

-- WriteRecordLoadoutOriginal([record], [slot]) -> ok, why, reply. Undoes WriteRecordLoadout; no record
-- = every shipped flat rewritten this session. `reply.notes` names each flat left alone.
function NCN.WriteRecordLoadoutOriginal(record, slot)
    if not guard() then return false, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.WriteRecordLoadoutOriginal == nil then
        return false, 'NCN_WriteRecordLoadoutOriginal not registered -- DLL predates the native'
    end
    return loadoutReply(pcall(_nat.WriteRecordLoadoutOriginal, tostring(record or ''), tostring(slot or '')))
end

-- ---- a promote's records (companion/RecordMint, identity/Promote; promote-native.md §3.1) ----------

local function promoteJson(name, ok, raw)
    if _nat[name] == nil then return nil, 'NCN_' .. name .. ' not registered -- old DLL?' end
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'the native answered nothing' end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

local function recipeJson(recipe)
    if type(recipe) ~= 'table' then return '{}' end
    local ok, js = pcall(json.encode, recipe)
    return ok and js or '{}'
end

--- MintRecord(npcId, {source | hash, len, civil}) -> {record, made, notes, restaged} | nil, why. A person's own
--- clone; `civil` adds a citizen's reaction preset. nil is a refusal: never spawn anyway.
function NCN.MintRecord(npcId, opts)
    opts = opts or {}
    local t, why = promoteJson('WriteMintedRecord', pcall(_nat.WriteMintedRecord, tostring(npcId or ''),
        tostring(opts.source or ''), tostring(opts.hash or ''), math.floor(tonumber(opts.len) or 0), opts.civil == true))
    if not t then return nil, why end
    if t.ok ~= true then return nil, tostring(t.why or 'refused') end
    return t
end

--- CopySpec(npcId) -> {record, appearance, bodyState} | nil, why. A carried person's recipe, their clone
--- re-minted when a relaunch dropped it. A kept person has none.
function NCN.CopySpec(npcId)
    local t, why = promoteJson('ReadCopySpec', pcall(_nat.ReadCopySpec, tostring(npcId or '')))
    if not t then return nil, why end
    if t.ok ~= true then return nil, tostring(t.why or 'no recipe') end
    return { record = t.record, appearance = t.appearance, bodyState = t.bodyState }
end

--- WriteRecipe(key, name) -> {record, appearance?, bodyState?} | nil, why. What we would spawn this person from
--- (identity/RecipeLadder), minting their own record on the way. nil with no why: nothing builds them.
function NCN.WriteRecipe(key, name)
    if type(key) ~= 'string' or key == '' then return nil end
    if _nat.WriteRecipe == nil then return nil, 'NCN_WriteRecipe not registered -- old DLL?' end
    local ok, raw = pcall(_nat.WriteRecipe, key, type(name) == 'string' and name or '')
    if ok and raw == 'null' then return nil end
    local t, why = promoteJson('WriteRecipe', ok, raw)
    if not t then return nil, why end
    if type(t.record) ~= 'string' or t.record == '' then return nil, 'the recipe named no record' end
    return t
end

--- ReadRecipe(key, name) -> as WriteRecipe, minting nothing: for a gate that only asks whether they can be built.
function NCN.ReadRecipe(key, name)
    if type(key) ~= 'string' or key == '' then return nil end
    if _nat.ReadRecipe == nil then return nil, 'NCN_ReadRecipe not registered -- old DLL?' end
    local ok, raw = pcall(_nat.ReadRecipe, key, type(name) == 'string' and name or '')
    if ok and raw == 'null' then return nil end
    local t, why = promoteJson('ReadRecipe', ok, raw)
    if not t then return nil, why end
    if type(t.record) ~= 'string' or t.record == '' then return nil, 'the recipe named no record' end
    return t
end

--- WeaponPath(npcId, slot, item, recipe) -> the record a slot's gun is minted from; never builds it.
function NCN.WeaponPath(npcId, slot, item, recipe)
    if _nat.ReadWeaponPath == nil then return item end
    local ok, path = pcall(_nat.ReadWeaponPath, tostring(npcId or ''), tostring(slot or ''), tostring(item or ''),
                           recipeJson(recipe))
    return (ok and type(path) == 'string' and path ~= '') and path or item
end

--- WeaponRecord(npcId, slot, item, recipe) -> path, why. Builds the gun-with-parts clone; the gun itself,
--- with `why`, when it could not be built -- the copy is then stock, said, never silent.
function NCN.WeaponRecord(npcId, slot, item, recipe)
    local t, why = promoteJson('WriteWeaponRecord', pcall(_nat.WriteWeaponRecord, tostring(npcId or ''),
        tostring(slot or ''), tostring(item or ''), recipeJson(recipe)))
    if not t then return item, why end
    for _, n in ipairs(t.notes or {}) do print('[NCN][armory] ' .. tostring(n)) end
    return tostring(t.path or item), t.why
end

--- RequestRoom(npcId, body) -> sent | nil, why; held. The talk trigger: sheets for the target and the room
--- their prompt showed. A room with a name on its way is held and retried natively (held = true, sent 0).
function NCN.RequestRoom(npcId, body)
    local eid = IsDefined(body) and eidMod().Of(body) or ''
    local t, why = promoteJson('RequestRoom', pcall(_nat.RequestRoom, tostring(npcId or ''), eid or ''))
    if not t then return nil, why, false end
    if t.ok ~= true then return nil, tostring(t.why), false end
    return tonumber(t.sent) or 0, nil, t.held == true
end

--- ExitWorkspot(body) -> ok, why. Breaks a body out of its workspot: soft exit now, the hard cut at +0.6 s
--- natively if it did not take. ok with nothing to do when they were not mounted.
function NCN.ExitWorkspot(body)
    local eid = IsDefined(body) and eidMod().Of(body) or ''
    local t, why = promoteJson('WriteExitWorkspot', pcall(_nat.WriteExitWorkspot, eid or ''))
    if not t then return false, why end
    return t.ok == true, t.why and tostring(t.why) or nil
end

--- CarryPerson(npcId, body) -> ok, why, verdict, deferred. Our copy in their place for an action that moves them
--- (was Promote.EnsureMobile / TakeAlong): verdict 'ready' = ours already, 'refuse' = the original stays.
function NCN.CarryPerson(npcId, body)
    local eid = IsDefined(body) and eidMod().Of(body) or ''
    local t, why = promoteJson('WriteCarryPerson', pcall(_nat.WriteCarryPerson, tostring(npcId or ''), eid or ''))
    if not t then return false, why, 'refuse', false end
    return t.ok == true, tostring(t.why or ''), tostring(t.verdict or 'refuse'), t.deferred == true
end

--- KeepPerson(npcId, body, {carried, record}) -> ok, message, deferred. Files the person: row, known to the
--- scan, a promoted persona. A keep waits 0.1 s natively for a name being assigned (deferred = true).
function NCN.KeepPerson(npcId, body, opts)
    opts = opts or {}
    local eid = IsDefined(body) and eidMod().Of(body) or ''
    local t, why = promoteJson('WriteKeepPerson', pcall(_nat.WriteKeepPerson, tostring(npcId or ''), eid or '',
        opts.carried == true, tostring(opts.record or '')))
    if not t then return false, why, false end
    return t.ok == true, tostring(t.message or ''), t.deferred == true
end

-- ReadRecordSurvey([minCount]) -> table | nil, why. Which combat archetypes SHIP and what each carries.
-- `armed` against `records` is the number to read: an archetype whose records grant nothing is a
-- fighting style nobody ships a weapon for.
function NCN.ReadRecordSurvey(minCount)
    if not guard() then return nil, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.ReadRecordSurvey == nil then return nil, 'NCN_ReadRecordSurvey not registered -- DLL predates the native' end
    local ok, raw = pcall(_nat.ReadRecordSurvey, tostring(minCount or ''))
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'the native answered nothing' end
    local parsed
    local okJ = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then return nil, 'the reply did not parse' end
    if parsed.ok == false then return nil, tostring(parsed.error or 'the survey failed') end
    return parsed
end

-- The inventory natives' pcall result, decoded. -> reply | nil, why. The reply carries its own verdict.
local function inventoryReply(name, ok, raw)
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, name .. ' answered nothing' end
    local parsed
    local okJ = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then return nil, name .. ': the reply did not parse' end
    return parsed
end

local function inventoryMissing(name)
    if not guard() then return 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat[name] == nil then return 'NCN_' .. name .. ' not registered -- DLL predates the native' end
    return nil
end

local function whole(n)
    return math.floor(tonumber(n) or 1)
end

-- ---- what V handed an NPC: the carried rows (npc-inventory.md §8), through the kit's read and write ----
local function carriedMove(verb, npcId, npc, path, qty)
    local r, why = NCN.WriteKit(npcId, npc, verb, { item = tostring(path or ''), qty = whole(qty) })
    if not r then return false, false, why end
    return r.moved == true, r.filed == true, r.why or (r.filed ~= true and r.fileWhy or nil)
end

--- HandOver(npcId, npc, path, qty) -> moved, filed, why. V -> the body, conserving, then the row.
function NCN.HandOver(npcId, npc, path, qty) return carriedMove('hand', npcId, npc, path, qty) end

--- TakeBack(npcId, npc, path, qty) -> moved, filed, why. The body -> V, capped at what is on file.
function NCN.TakeBack(npcId, npc, path, qty) return carriedMove('take', npcId, npc, path, qty) end

--- CarriedItems(npcId) -> rows { {item, qty, source, recipe} }, why. The slot-'' rows on file.
function NCN.CarriedItems(npcId)
    if type(npcId) ~= 'string' or npcId == '' then return {}, 'no npcId' end
    local k, why = NCN.ReadKit(npcId)
    if not k then return {}, why end
    if k.rowsRead ~= true then return {}, 'the rows would not read' end
    return type(k.goods) == 'table' and k.goods or {}, nil
end

--- ReadKit(npcId, eid) -> table | nil, why. What they carry over rows, record and body: `armed` (the prompt's
--- weapon line), `drawSlot`/`drawKnown`, `filed`, `grants`, `inHand`/`handRead`. eid nil = the body Subject finds.
function NCN.ReadKit(npcId, eid)
    local missing = inventoryMissing('ReadKit')
    if missing then return nil, missing end
    local r, why = inventoryReply('ReadKit', pcall(_nat.ReadKit, tostring(npcId or ''), tostring(eid or '')))
    if not r then return nil, why end
    if r.ok ~= true then return nil, tostring(r.why or 'refused') end
    return r
end

--- WriteKit(npcId, npc, verb, spec) -> {applied, filed, why, draw, stow, slot} | nil, why. verb 'arm' with
--- {item, slot, from, recipe, draw} or 'disarm' with {slot}: on the body Subject finds, its draw or stow queued.
--- 'rank' with {rank, style} -> {applied, filed, why, fileWhy, recordWhy, rank}: how they fight; rank '' clears it.
--- 'look' with {appearance, clearSlots, hide = pick | false} -> {applied, filed, why}: what they wear, present or not.
function NCN.WriteKit(npcId, npc, verb, spec)
    local missing = inventoryMissing('WriteKit')
    if missing then return nil, missing end
    local v
    pcall(function() v = Game.GetPlayer() end)
    local okE, encoded = pcall(json.encode, spec or {})
    if not okE then return nil, 'the spec would not encode: ' .. tostring(encoded) end
    return inventoryReply('WriteKit', pcall(_nat.WriteKit, v, npc, tostring(npcId or ''), tostring(verb or ''), encoded))
end

local function kitWeapon(verb, npcId, spec)
    if type(npcId) ~= 'string' or npcId == '' then return false, false, 'no npcId' end
    local r, why = NCN.WriteKit(npcId, nil, verb, spec)
    if not r then return false, false, why end
    return r.applied == true, r.filed == true, r.why
end

--- ArmNpc(npcId, spec) -> applied, filed, why. spec = {item, slot = primary|secondary, from = mint|transfer, draw,
--- recipe}. applied false + filed true + no why is the cold cell: nothing to do until they have a body.
function NCN.ArmNpc(npcId, spec) return kitWeapon('arm', npcId, type(spec) == 'table' and spec or {}) end

--- DisarmNpc(npcId, slot) -> applied, filed, why. The slot's gun back to V; a transfer row stays until V has it.
function NCN.DisarmNpc(npcId, slot) return kitWeapon('disarm', npcId, { slot = slot or 'primary' }) end

--- ReadArmory(npcId, body) -> {filed = {[slot] = row}, live = {read, inHand}|nil, record|nil, draw = {slot, known},
--- armed, why}. Never nil: a failed read is empty with `why`. body nil = the one Subject finds.
function NCN.ReadArmory(npcId, body)
    if type(npcId) ~= 'string' or npcId == '' then return { filed = {}, draw = { known = false }, why = 'no npcId' } end
    local missing = inventoryMissing('ReadArmory')
    local eid = IsDefined(body) and eidMod().Of(body) or ''
    local r, why
    if missing then why = missing else r, why = inventoryReply('ReadArmory', pcall(_nat.ReadArmory, npcId, eid or '')) end
    if not r then return { filed = {}, draw = { known = false }, why = why } end
    r.filed = type(r.filed) == 'table' and r.filed or {}
    return r
end

--- ReadInHand(body) -> item|nil, read. The right hand now; read false = could not ask, not empty-handed.
function NCN.ReadInHand(body)
    local eid = IsDefined(body) and eidMod().Of(body) or nil
    if not eid or inventoryMissing('ReadInHand') then return nil, false end
    local r = inventoryReply('ReadInHand', pcall(_nat.ReadInHand, eid))
    if not r or r.read ~= true then return nil, false end
    return r.item, true
end

-- The draw and stow: "" = queued, else why.
local function sendSwitch(name, body, ...)
    local eid = IsDefined(body) and eidMod().Of(body) or nil
    if not eid then return false, 'no body' end
    local missing = inventoryMissing(name)
    if missing then return false, missing end
    local ok, why = pcall(_nat[name], eid, ...)
    if not ok then return false, 'call threw: ' .. tostring(why) end
    if why ~= '' then return false, tostring(why) end
    return true
end

--- SendDraw(body, slot) -> queued, why. The AI draws what the record's slot names; ReadInHand a beat later says if
--- a gun came. SendStow(body) -> queued, why: the holster.
function NCN.SendDraw(body, slot) return sendSwitch('SendDraw', body, tostring(slot or 'primary')) end
function NCN.SendStow(body) return sendSwitch('SendStow', body) end

--- WriteCastRecords() -> written, skipped, ranks | nil, why. Every cast member's weapon rows and combat rank back onto
--- their record at session start.
function NCN.WriteCastRecords()
    local missing = inventoryMissing('WriteCastRecords')
    if missing then return nil, missing end
    local r, why = inventoryReply('WriteCastRecords', pcall(_nat.WriteCastRecords))
    if not r then return nil, why end
    if r.ok ~= true then return nil, tostring(r.why or 'refused') end
    return tonumber(r.written) or 0, tonumber(r.skipped) or 0, tonumber(r.ranks) or 0
end

--- CarryingProse(npcId) -> "2 MaxDoc, Jacket" (eight at most); '' when nothing is filed or nothing can be named.
function NCN.CarryingProse(npcId)
    if type(npcId) ~= 'string' or npcId == '' then return '' end
    local k = NCN.ReadKit(npcId)
    return (k and type(k.carrying) == 'string') and k.carrying or ''
end

-- ReadInventory(who) -> {known, rows:[{path, hash, len, qty, weapon, quest, ...}], why} | nil, why
function NCN.ReadInventory(who)
    local missing = inventoryMissing('ReadInventory')
    if missing then return nil, missing end
    return inventoryReply('ReadInventory', pcall(_nat.ReadInventory, who))
end

-- ReadInventoryCount(who, path) -> {known, count, why} | nil, why
function NCN.ReadInventoryCount(who, path)
    local missing = inventoryMissing('ReadInventoryCount')
    if missing then return nil, missing end
    return inventoryReply('ReadInventoryCount', pcall(_nat.ReadInventoryCount, who, tostring(path or '')))
end

-- ReadInventoryEquipped(who, path) -> {known, equipped, why} | nil, why. V's equipment data answers.
function NCN.ReadInventoryEquipped(who, path)
    local missing = inventoryMissing('ReadInventoryEquipped')
    if missing then return nil, missing end
    return inventoryReply('ReadInventoryEquipped', pcall(_nat.ReadInventoryEquipped, who, tostring(path or '')))
end

-- WriteInventoryGive(who, path, qty) -> {ok, why, detail, before, after} | nil, why. Mints; counted.
function NCN.WriteInventoryGive(who, path, qty)
    local missing = inventoryMissing('WriteInventoryGive')
    if missing then return nil, missing end
    return inventoryReply('WriteInventoryGive', pcall(_nat.WriteInventoryGive, who, tostring(path or ''), whole(qty)))
end

-- WriteInventoryTake(who, path, qty) -> {ok, detail, count} | nil, why
function NCN.WriteInventoryTake(who, path, qty)
    local missing = inventoryMissing('WriteInventoryTake')
    if missing then return nil, missing end
    return inventoryReply('WriteInventoryTake', pcall(_nat.WriteInventoryTake, who, tostring(path or ''), whole(qty)))
end

-- WriteInventoryMove(from, to, path, qty) -> {ok, detail, count, shape} | nil, why
function NCN.WriteInventoryMove(from, to, path, qty)
    local missing = inventoryMissing('WriteInventoryMove')
    if missing then return nil, missing end
    return inventoryReply('WriteInventoryMove',
        pcall(_nat.WriteInventoryMove, from, to, tostring(path or ''), whole(qty)))
end

-- ReadInventoryRecipe(who, path) -> {known, why, recipe:{tier, level, parts}} | nil, why
function NCN.ReadInventoryRecipe(who, path)
    local missing = inventoryMissing('ReadInventoryRecipe')
    if missing then return nil, missing end
    return inventoryReply('ReadInventoryRecipe', pcall(_nat.ReadInventoryRecipe, who, tostring(path or '')))
end

-- WriteInventoryRecipe(who, path, recipe) -> {ok, detail, done, failed} | nil, why
function NCN.WriteInventoryRecipe(who, path, recipe)
    local missing = inventoryMissing('WriteInventoryRecipe')
    if missing then return nil, missing end
    local okE, enc = pcall(function() return json.encode(recipe or {}) end)
    if not okE or type(enc) ~= 'string' then return nil, 'the recipe would not encode -- ' .. tostring(enc) end
    return inventoryReply('WriteInventoryRecipe', pcall(_nat.WriteInventoryRecipe, who, tostring(path or ''), enc))
end

-- WriteInventoryRebuild(who, path, recipe) -> {ok, landed|null, detail, done, failed} | nil, why. V only: a fresh gun
-- with tier, level and every part installed (npc-weapon-handoff.md §4).
function NCN.WriteInventoryRebuild(who, path, recipe)
    local missing = inventoryMissing('WriteInventoryRebuild')
    if missing then return nil, missing end
    local okE, enc = pcall(function() return json.encode(recipe or {}) end)
    if not okE or type(enc) ~= 'string' then return nil, 'the recipe would not encode -- ' .. tostring(enc) end
    return inventoryReply('WriteInventoryRebuild', pcall(_nat.WriteInventoryRebuild, who, tostring(path or ''), enc))
end

--- ReadItemName(path) -> string. An item record's display name; '' when it has none or the DLL cannot say.
function NCN.ReadItemName(path)
    if inventoryMissing('ReadItemName') then return '' end
    local ok, s = pcall(_nat.ReadItemName, tostring(path or ''))
    return (ok and type(s) == 'string') and s or ''
end

--- ReadHandableWeapons(who) -> rows, known, why. The guns `who` could hand over, rows as ReadInventory's.
function NCN.ReadHandableWeapons(who)
    local missing = inventoryMissing('ReadHandableWeapons')
    if missing then return {}, false, missing end
    local r, why = inventoryReply('ReadHandableWeapons', pcall(_nat.ReadHandableWeapons, who))
    if not r then return {}, false, why end
    if r.known ~= true then return {}, false, tostring(r.why or 'unreadable') end
    return type(r.rows) == 'table' and r.rows or {}, true
end

--- FindItem(who, text) -> row|nil, why. The carried row somebody named; why '' on a hit, else 'unreadable' |
--- 'no stock' | 'no match' | 'ambiguous' | 'no dll'. Never a TweakDB search.
function NCN.FindItem(who, text)
    if not IsDefined(who) then return nil, 'unreadable' end
    if inventoryMissing('FindItem') then return nil, 'no dll' end
    local r = inventoryReply('FindItem', pcall(_nat.FindItem, who, tostring(text or '')))
    if not r then return nil, 'no dll' end
    if type(r.row) == 'table' then return r.row, '' end
    local why = tostring(r.why or '')
    return nil, why ~= '' and why or 'no match'
end

--- WriteTrade{ seller, buyer, item, qty, unitPrice, npcId, sig, needsPrice } -> ok, outcome, detail. One sale: money
--- first, then the goods, then the money back if they did not follow. The caller authorises; there is no card here.
function NCN.WriteTrade(spec)
    spec = type(spec) == 'table' and spec or {}
    local Eid = eidMod()
    local seller = IsDefined(spec.seller) and Eid.Of(spec.seller) or nil
    local buyer  = IsDefined(spec.buyer) and Eid.Of(spec.buyer) or nil
    if not (seller and buyer) then return false, 'no body', {} end
    if inventoryMissing('WriteTrade') then return false, 'no dll', {} end
    local okE, enc = pcall(json.encode, {
        npcId = tostring(spec.npcId or ''), sig = tostring(spec.sig or ''), item = tostring(spec.item or ''),
        qty = whole(spec.qty), unitPrice = math.floor(tonumber(spec.unitPrice) or 0),
        needsPrice = spec.needsPrice ~= false, nowS = os.clock(),   -- the clock TradePlan's other callers use
    })
    if not okE then return false, 'bad spec', {} end
    local r, why = inventoryReply('WriteTrade', pcall(_nat.WriteTrade, seller, buyer, enc))
    if not r then return false, tostring(why), {} end
    return r.ok == true, tostring(r.outcome or 'goods_failed'), r
end

-- ReadLiveLoadout(who) -> {read, items:[{slot, item, isWeapon}], weapons, inHand, why,
--                         archetypeStats:[names on]|null, archetypeWhy} | nil, why
function NCN.ReadLiveLoadout(who)
    local missing = inventoryMissing('ReadLiveLoadout')
    if missing then return nil, missing end
    return inventoryReply('ReadLiveLoadout', pcall(_nat.ReadLiveLoadout, who))
end

--- WardrobeDumpStart(records, crowd) -> 'started' | why. The game writes data/wardrobe_snapshot.json,
--- the headless tests' fixture (committed as native/tests/data/wardrobe_snapshot.json; nothing in the
--- game reads it back): every template the named Character records use, plus (crowd=true) every crowd
--- template TweakDB names, read through the cold read on the engine's job system, meshes named by RedFS.
--- Minutes in the background; poll WardrobeDumpStatus. docs/design/npc-selfie.md 2.1a.
function NCN.WardrobeDumpStart(records, crowd)
    if _nat.WardrobeDumpStart == nil then return 'NCN_WardrobeDumpStart not registered -- DLL predates the native' end
    local okE, enc = pcall(json.encode, records or {})
    if not okE or type(enc) ~= 'string' then return 'the record list would not encode -- ' .. tostring(enc) end
    local ok, v = pcall(_nat.WardrobeDumpStart, enc, crowd == true)
    if not ok then return 'call threw: ' .. tostring(v) end
    return tostring(v or '')
end

--- WardrobeDumpStatus() -> decoded table, or nil. {running, phase, templates, done, reads, error, written}.
function NCN.WardrobeDumpStatus()
    if _nat.WardrobeDumpStatus == nil then return nil end
    local ok, raw = pcall(_nat.WardrobeDumpStatus)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okJ, t = pcall(json.decode, raw)
    return (okJ and type(t) == 'table') and t or nil
end

-- ReadClock() -> table | nil. {ok, seconds, hour, minute, timeOfDay, dayPart, date, stamp, anchors,
-- weather, weatherRaw}.
-- nil means we could not ask, never a clock -- the getters below turn it into 'unknown'.
function NCN.ReadClock()
    if not guard() then return nil end
    if _nat.ReadClock == nil then return nil end
    local ok, raw = pcall(_nat.ReadClock)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okJ, t = pcall(json.decode, raw)
    return (okJ and type(t) == 'table') and t or nil
end

-- ReadGameSeconds() -> number | nil. GetGameTimeStamp: what every turn, memory and fix is stamped with.
function NCN.ReadGameSeconds()
    if not guard() then return nil end
    if _nat.ReadGameSeconds == nil then return nil end
    local ok, t = pcall(_nat.ReadGameSeconds)
    return (ok and type(t) == 'number') and t or nil
end

-- ---- THE CLOCK (npc-time-awareness.md; was world/Clock.lua). Each reads NCN.ReadClock / ReadGameSeconds
-- through the table, so a test sets those two. Unread is 'unknown' / 0, never a time. ----

--- GameSeconds() -> integer: absolute in-game seconds, floored; 0 is unknown. Memory ages, breadcrumbs and
--- recency run on this, never the wall clock.
function NCN.GameSeconds()
    local t = NCN.ReadGameSeconds()
    return (type(t) == 'number' and t > 0) and math.floor(t) or 0
end

local function clockWord(c, k)
    local v = type(c) == 'table' and c[k] or nil
    return (type(v) == 'string' and v ~= '') and v or 'unknown'
end

--- TimeOfDay() -> "HH:MM" | 'unknown'.
function NCN.TimeOfDay() return clockWord(NCN.ReadClock(), 'timeOfDay') end
--- DayPart() -> dawn | morning | day | evening | night | 'unknown'.
function NCN.DayPart() return clockWord(NCN.ReadClock(), 'dayPart') end
--- WeatherName() -> the engine's weather ("fog heavy") | 'unknown'. The model's is NCN.WeatherAir.
function NCN.WeatherName() return clockWord(NCN.ReadClock(), 'weather') end

--- ClockNow() -> {timeOfDay, dayPart, weather} from ONE read, so the three cannot straddle a day-part edge.
function NCN.ClockNow()
    local c = NCN.ReadClock()
    return { timeOfDay = clockWord(c, 'timeOfDay'), dayPart = clockWord(c, 'dayPart'), weather = clockWord(c, 'weather') }
end

--- CalendarDate() -> {known, day, year, month, dayOfMonth, weekday, weekdayName, long, short, iso} | {known=false, why};
--- nil when the native could not be asked.
function NCN.CalendarDate()
    local c = NCN.ReadClock()
    return (type(c) == 'table' and type(c.date) == 'table') and c.date or nil
end

-- ReadWeather() -> table | nil. {known, why|version, seed, hour, kind, air, outlook; engine}.
-- nil means we could not ask; {known=false} means the service answered that it has no weather.
function NCN.ReadWeather()
    if not guard() then return nil end
    if _nat.ReadWeather == nil then return nil end
    local ok, raw = pcall(_nat.ReadWeather)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okJ, t = pcall(json.decode, raw)
    return (okJ and type(t) == 'table') and t or nil
end

-- ReadWeatherForecast(hours) -> table | nil. {known, fromHour, hours, now, severeNow, days, severe, events}.
function NCN.ReadWeatherForecast(hours)
    if not guard() then return nil end
    if _nat.ReadWeatherForecast == nil then return nil end
    local ok, raw = pcall(_nat.ReadWeatherForecast, math.floor(tonumber(hours) or 168))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okJ, t = pcall(json.decode, raw)
    return (okJ and type(t) == 'table') and t or nil
end

--- WeatherAir() -> {kind, tempC, event, watch} | nil: what a person could say about the model's weather (the
--- DLL's AirOf, ctx.world.air). nil when there is none or it could not be asked. Was world/Weather.lua.
function NCN.WeatherAir()
    local w = NCN.ReadWeather()
    return (type(w) == 'table' and type(w.said) == 'table') and w.said or nil
end

-- WriteWeatherSkyOn(on) -> true | nil. The sky drive's switch; off hands the sky back to the game.
function NCN.WriteWeatherSkyOn(on)
    if not guard() then return nil end
    if _nat.WriteWeatherSkyOn == nil then return nil end
    local ok, r = pcall(_nat.WriteWeatherSkyOn, on == true)
    return (ok and r == true) or nil
end

-- WriteWeatherSkyTest(state, blend) -> bool | nil. Self-test only: force a sky state ('' releases).
function NCN.WriteWeatherSkyTest(state, blend)
    if not guard() then return nil end
    if _nat.WriteWeatherSkyTest == nil then return nil end
    local ok, r = pcall(_nat.WriteWeatherSkyTest, tostring(state or ''), tonumber(blend) or 5.0)
    if not ok then return nil end
    return r == true
end

-- ReadWeatherScreen() -> string | nil. The weather screen's text; the self-test reads it.
function NCN.ReadWeatherScreen()
    if not guard() then return nil end
    if _nat.ReadWeatherScreen == nil then return nil end
    local ok, s = pcall(_nat.ReadWeatherScreen)
    return (ok and type(s) == 'string') and s or nil
end

-- WriteWeatherOn(on) -> true | nil. The off switch; nil = native missing or it threw.
function NCN.WriteWeatherOn(on)
    if not guard() then return nil end
    if _nat.WriteWeatherOn == nil then return nil end
    local ok, r = pcall(_nat.WriteWeatherOn, on == true)
    return (ok and r == true) or nil
end

-- ReseedWeather(seed) -> bool | nil. seed < 0 (or nil) = a random one. false = the clock could not be read.
function NCN.ReseedWeather(seed)
    if not guard() then return nil end
    if _nat.ReseedWeather == nil then return nil end
    local ok, r = pcall(_nat.ReseedWeather, math.floor(tonumber(seed) or -1))
    if not ok then return nil end
    return r == true
end

-- WriteCrowdWant(source, people, carsOff, clearM, placed, quiet, seconds, why) -> '' | why refused | nil. One
-- source's want for the city's crowd: people x the game's density (0..5), cars off, crowd V cannot see within clearM
-- removed (0..150, 0 = none) and placed NPCs too when `placed` (never quest, vendor, story or ours), the street and
-- crowd beds down (0..1, 1 = silent), for `seconds` of game time. nil = could not ask.
function NCN.WriteCrowdWant(source, people, carsOff, clearM, placed, quiet, seconds, why)
    if not guard() then return nil end
    if _nat.WriteCrowdWant == nil then return nil end
    local ok, r = pcall(_nat.WriteCrowdWant, tostring(source or ''), tonumber(people) or 1.0, carsOff == true,
                        tonumber(clearM) or 0, placed == true, tonumber(quiet) or 0, tonumber(seconds) or 0,
                        tostring(why or ''))
    if not ok then print('[NCN][crowd] WriteCrowdWant threw: ' .. tostring(r)); return nil end
    return r
end

-- DropCrowdWant(source) -> bool | nil. false = the source had no want.
function NCN.DropCrowdWant(source)
    if not guard() then return nil end
    if _nat.DropCrowdWant == nil then return nil end
    local ok, r = pcall(_nat.DropCrowdWant, tostring(source or ''))
    if not ok then print('[NCN][crowd] DropCrowdWant threw: ' .. tostring(r)); return nil end
    return r == true
end

-- ReadCrowd() -> table | nil. {on, wants[{source, people, carsOff, leftS, why}], target, applied, error?}.
function NCN.ReadCrowd()
    if not guard() then return nil end
    if _nat.ReadCrowd == nil then return nil end
    local ok, raw = pcall(_nat.ReadCrowd)
    if not ok then print('[NCN][crowd] ReadCrowd threw: ' .. tostring(raw)); return nil end
    if type(raw) ~= 'string' or raw == '' then print('[NCN][crowd] ReadCrowd answered nothing'); return nil end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then print('[NCN][crowd] ReadCrowd JSON did not decode: ' .. tostring(t)); return nil end
    return t
end

-- WriteCrowdOn(on) -> true | nil. The crowd owner's switch; off hands the engine its own crowd.
function NCN.WriteCrowdOn(on)
    if not guard() then return nil end
    if _nat.WriteCrowdOn == nil then return nil end
    local ok, r = pcall(_nat.WriteCrowdOn, on == true)
    if not ok then print('[NCN][crowd] WriteCrowdOn threw: ' .. tostring(r)); return nil end
    return r == true or nil
end

-- WriteWalkOff(eid) -> '' | why not | nil. This body out of its spot and walking away from V, checked by where they
-- got to; once a world per body. NCN.ReadCrowd().walkOff counts how it went.
function NCN.WriteWalkOff(eid)
    if not guard() then return nil end
    if _nat.WriteWalkOff == nil then return nil end
    local ok, r = pcall(_nat.WriteWalkOff, tostring(eid or ''))
    if not ok then print('[NCN][crowd] WriteWalkOff threw: ' .. tostring(r)); return nil end
    return r
end

-- ---------------------------------------------------------------------------------------------
-- THE COMPONENT-NAME GRAMMAR. One implementation, in the DLL; these are the bridge's door to it.
--
-- NIL, NEVER A GUESS. Every one of these answers nil when the native is missing, and a caller turns that
-- into SILENCE -- a body can only ever be UNDER-described, never described wrongly.

-- Archetype(recordId, appearance, community, vendorType, faction[, npcId]) -> table | nil.
--
-- WHAT TRADE THIS BODY READS AS, in ONE call: role, class, roleLine, dress, dressTier, shift, edu,
-- venue, hardened, and `via` naming which rung answered. The catalog and the faction join both live
-- in the DLL now (docs/design/archetype-to-native.md), so the five strings go over and everything
-- downstream comes back resolved.
--
-- `faction` is the raw gamedataAffiliation enum name and is the whole reason this exists: it is the
-- only thing that reads for a named gang member or nomad, whose recordId/appearance/community carry
-- no keyword at all. nil here is an OLD DLL, not "no trade" -- callers must tell those apart, which
-- is what NCN.ArchetypeOf's fallback does.
function NCN.Archetype(recordId, appearance, community, vendorType, faction, npcId)
    if not guard() then return nil end
    if _nat.Archetype == nil then return nil end
    local ok, raw = pcall(_nat.Archetype, tostring(recordId or ''), tostring(appearance or ''),
                          tostring(community or ''), tostring(vendorType or ''),
                          tostring(faction or ''), tostring(npcId or ''))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, t = pcall(json.decode, raw)
    return (okd and type(t) == 'table') and t or nil
end

-- ReadArchetype(eid, npcId) -> table | nil, why. Archetype's answer with the five strings read off
-- the body natively; `reads` names any input that would not answer.
function NCN.ReadArchetype(eid, npcId)
    if _nat.ReadArchetype == nil then return nil, 'NCN_ReadArchetype not registered -- old DLL?' end
    if eid == nil or eid == '' then return nil, 'no eid' end
    return decodeAnswer(pcall(_nat.ReadArchetype, tostring(eid), tostring(npcId or '')))
end

-- NoteArrival(id) -> bool, why. An arrival spawned this body (its EntityID, or an eid), so appearing beside V
-- without walking up still greets. A load restore or a debug spawn never calls it. A refusal of an id is logged.
function NCN.NoteArrival(id)
    if id == nil then return false, 'no id' end
    local why
    if _nat.NoteArrival == nil then why = 'NCN_NoteArrival not registered -- old DLL?' end
    local eid = id
    if not why and type(id) ~= 'string' then
        local okE, e = pcall(function() return eidMod().Norm(id.hash) end)
        eid = okE and e or nil
        if type(eid) ~= 'string' or eid == '' then why = 'its id will not read: ' .. tostring(e) end
    end
    local ok, r
    if not why then
        ok, r = pcall(_nat.NoteArrival, eid)
        why = not ok and ('call threw: ' .. tostring(r)) or (r ~= true and 'not an entity id') or nil
    end
    if why then print('[NCN][greet] arrival not noted, it greets only if it walks up: ' .. why) end
    return why == nil, why
end

-- ReadNpcId(eid) -> table | nil, why. Who this body is: {npcId, via, complete, shadowId?, settled?,
-- isCrowd?, appearance?, displayName?, voiceTag?, recordHash?}. A vacated spot answers stranger_<eid>.
function NCN.ReadNpcId(eid)
    if _nat.ReadNpcId == nil then return nil, 'NCN_ReadNpcId not registered -- old DLL?' end
    if eid == nil or eid == '' then return nil, 'no eid' end
    return decodeAnswer(pcall(_nat.ReadNpcId, tostring(eid)))
end

-- ReadVendorStock(eid, all) -> {known, source, total, items {id, name, itype, ievo, iarea, kind, price?, qty}[, why]}
-- | nil, why. A vendor's catalogue shaped for a prompt and priced for V; `all` lifts the cap. `price` is
-- absent on a line the game would not price.
function NCN.ReadVendorStock(eid, all)
    if _nat.ReadVendorStock == nil then return nil, 'NCN_ReadVendorStock not registered -- old DLL?' end
    if eid == nil or eid == '' then return nil, 'no eid' end
    return decodeAnswer(pcall(_nat.ReadVendorStock, tostring(eid), all == true))
end

-- ReadWorkspotNodes() -> rows {hash, free, t, npc, x, y, z, tags} | nil, why. The world workspot nodes
-- bodies mounted this world, newest last; `hash` is decimal.
function NCN.ReadWorkspotNodes()
    if _nat.ReadWorkspotNodes == nil then return nil, 'NCN_ReadWorkspotNodes not registered -- old DLL?' end
    local ok, raw = pcall(_nat.ReadWorkspotNodes)
    if not ok then return nil, 'call failed: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- ReadNearbyObjects(radius, kind, max, requireSight) -> rows {eid, kind, name, distanceM} | nil, why.
-- Everything around V, nearest-first; kind nil = every kind.
function NCN.ReadNearbyObjects(radius, kind, max, requireSight)
    if _nat.ReadNearbyObjects == nil then return nil, 'NCN_ReadNearbyObjects not registered -- old DLL?' end
    local r, why = decodeAnswer(pcall(_nat.ReadNearbyObjects, tonumber(radius) or 30.0, tostring(kind or ''),
                                      math.floor(tonumber(max) or 12), requireSight == true))
    if not r then return nil, why end
    return r.rows or {}
end

-- ReadTrackedQuest() -> text | nil, why. The tracked objective as the HUD shows it; '' = nothing tracked.
function NCN.ReadTrackedQuest()
    if _nat.ReadTrackedQuest == nil then return nil, 'NCN_ReadTrackedQuest not registered -- old DLL?' end
    local ok, s = pcall(_nat.ReadTrackedQuest)
    if not ok then return nil, 'call failed: ' .. tostring(s) end
    return type(s) == 'string' and s or ''
end

-- ReadBodyKind(eid) -> {voiceKey, rig} | nil, why. The voice key ('' = scenery) and the skeleton
-- ('man_base' | 'woman_base' | 'player' | '' unknown) off one body.
function NCN.ReadBodyKind(eid)
    if _nat.ReadBodyKind == nil then return nil, 'NCN_ReadBodyKind not registered -- old DLL?' end
    if eid == nil or eid == '' then return nil, 'no eid' end
    return decodeAnswer(pcall(_nat.ReadBodyKind, tostring(eid)))
end

-- ReadNameFacts(eid) -> table | nil, why. {appearance, ethnicity, npcType, machine, machineKnown}: what
-- naming a body needs off it. ethnicity '' = the ANY union; machine is only a claim when machineKnown.
function NCN.ReadNameFacts(eid)
    if _nat.ReadNameFacts == nil then return nil, 'NCN_ReadNameFacts not registered -- old DLL?' end
    if eid == nil or eid == '' then return nil, 'no eid' end
    return decodeAnswer(pcall(_nat.ReadNameFacts, tostring(eid)))
end

-- FileFace(npcId, eid) -> table | nil, why. {filed, face?}: an anon_ body's face, kept once.
function NCN.FileFace(npcId, eid)
    if _nat.FileFace == nil then return nil, 'NCN_FileFace not registered -- old DLL?' end
    if eid == nil or eid == '' then return nil, 'no eid' end
    return decodeAnswer(pcall(_nat.FileFace, tostring(npcId or ''), tostring(eid)))
end

-- PersonaProse(t) -> table | nil. {standing, where, when, company} from raw values in ONE call --
-- the tags, the district, the clock and the crowd count Lua read off the body. The sentences are
-- the DLL's (story/Perception.cpp) because PersonaForge is the only thing that reads them.
--
-- `company` COMES BACK ABSENT when the crowd count was unreadable, and that is not the same as
-- "nobody else close": a failed scan and an empty street are different answers, and collapsing them
-- writes a positive claim about the scene into a sheet that outlives the moment.
function NCN.PersonaProse(t)
    if not guard() then return nil end
    if _nat.PersonaProse == nil then return nil end
    if type(t) ~= 'table' then return nil end
    local okE, js = pcall(function() return json.encode(t) end)
    if not okE or type(js) ~= 'string' then return nil end
    local ok, raw = pcall(_nat.PersonaProse, js)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, out = pcall(json.decode, raw)
    return (okd and type(out) == 'table') and out or nil
end

-- A JSON-in, JSON-array-out perception door: nil, why when it could not be asked.
local function perceptionCall(name, t)
    if not guard() then return nil, 'natives not ready' end
    if _nat[name] == nil then return nil, name .. ' is not registered in the DLL -- old DLL?' end
    local okE, js = pcall(function() return json.encode(t) end)
    if not okE then return nil, 'could not encode: ' .. tostring(js) end
    local ok, raw = pcall(_nat[name], js)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil, 'call failed: ' .. tostring(raw) end
    local okd, out = pcall(json.decode, raw)
    if not okd or type(out) ~= 'table' then return nil, 'the reply did not parse' end
    return out
end

--- NearbyKnown(target, rows) -> {{known, why, label, lookalike}} | nil, why. target/rows: archetype tables
--- ({community, class, faction}); a row adds distanceM (nil = unmeasured), named, role, dress, sex, doing.
function NCN.NearbyKnown(target, rows)
    return perceptionCall('ReadNearbyKnown', { target = target or {}, rows = rows or {} })
end

--- Handles(people) -> {handle} | nil, why. people: {known, name, gender, role, garments = {prose}, distanceM}.
function NCN.Handles(people)
    return perceptionCall('ReadHandles', people or {})
end

--- RowsAnswering(rows, asked) -> {index} | nil, why. The rows ({label, alsoLabel, name}) a mention names.
function NCN.RowsAnswering(rows, asked)
    return perceptionCall('ReadRowsAnswering', { rows = rows or {}, asked = tostring(asked or '') })
end

--- SightRange() -> metres | nil. config.json perception.sight_range_m, as the DLL loaded it.
function NCN.SightRange()
    if not guard() or _nat.ReadSightRange == nil then return nil end
    local ok, m = pcall(_nat.ReadSightRange)
    return (ok and type(m) == 'number' and m > 0) and m or nil
end

-- ---------------------------------------------------------------------------
-- TRADE. The rules that say whether a transaction may happen and how it ended.
--
-- A MISSING NATIVE MUST NEVER LOOK LIKE A WRONG ANSWER, and here that cuts one way only: every one
-- of these returns nil when the DLL is absent, and the caller's job is to REFUSE the trade rather
-- than fall back to its own copy of the rules. A fallback would be the second implementation this
-- exists to delete.
-- ---------------------------------------------------------------------------

-- ItemMatch(want, names) -> { index, why } | nil. `index` is 1-based; 0 means no row matched.
-- `why` is '' on a hit, else 'no stock' | 'no match' | 'ambiguous' -- four answers, because "they
-- have none" and "they have some, none of them that" are different sentences.
function NCN.ItemMatch(want, names)
    if not guard() then return nil end
    if _nat.ItemMatch == nil then return nil end
    if type(names) ~= 'table' then return nil end
    local okE, js = pcall(function() return json.encode({ want = tostring(want or ''), names = names }) end)
    if not okE or type(js) ~= 'string' then return nil end
    local ok, raw = pcall(_nat.ItemMatch, js)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, out = pcall(json.decode, raw)
    return (okd and type(out) == 'table') and out or nil
end

-- TradePlan(t) -> { ok, refuse, price, agoS } | nil.
-- t = { npcId, sig, unitPrice, qty, balance, nowS, needsPrice }.
--
-- `nowS` is OURS to supply -- the native holds no clock, so the echo window is measured against the
-- same os.clock() every other timer here uses, and a test can move it without sleeping.
function NCN.TradePlan(t)
    if not guard() then return nil end
    if _nat.TradePlan == nil then return nil end
    if type(t) ~= 'table' then return nil end
    local okE, js = pcall(function() return json.encode(t) end)
    if not okE or type(js) ~= 'string' then return nil end
    local ok, raw = pcall(_nat.TradePlan, js)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, out = pcall(json.decode, raw)
    return (okd and type(out) == 'table') and out or nil
end

-- TradeSettle(t) -> { outcome, refund } | nil.
-- t = { npcId, sig, price, paid, goodsMoved, nowS }.
--
-- `paid` IS WHAT MOVED, never what was asked: NCN.GiveMoneyToNpc returns the amount it could
-- actually take, and passing the asking price instead records a sale that never happened. A clean
-- 'sold' is also what arms the echo guard, so this must be called on the failures too.
function NCN.TradeSettle(t)
    if not guard() then return nil end
    if _nat.TradeSettle == nil then return nil end
    if type(t) ~= 'table' then return nil end
    local okE, js = pcall(function() return json.encode(t) end)
    if not okE or type(js) ~= 'string' then return nil end
    local ok, raw = pcall(_nat.TradeSettle, js)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, out = pcall(json.decode, raw)
    return (okd and type(out) == 'table') and out or nil
end

-- TradeReset() -> boolean. Session boundary: a stale echo window would refuse the first honest
-- trade of the next session.
function NCN.TradeReset()
    if not guard() then return false end
    if _nat.TradeReset == nil then return false end
    return pcall(_nat.TradeReset)
end

-- ArchetypeById(id) -> table | nil. The row behind a STORED id, so a kept NPC reads back the
-- classification V met. nil for an unknown id (the native answers `archetype` empty) or a silent DLL.
function NCN.ArchetypeById(id)
    if not guard() then return nil end
    if _nat.ArchetypeById == nil then return nil end
    local ok, raw = pcall(_nat.ArchetypeById, tostring(id or ''))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' or tostring(t.archetype or '') == '' then return nil end
    return t
end

-- ReadRoleOverride(bucket, key) -> roleId ('' for none), known. data/npc_roles.json as the DLL holds it.
function NCN.ReadRoleOverride(bucket, key)
    if not guard() or _nat.ReadRoleOverride == nil then return '', false end
    local ok, id = pcall(_nat.ReadRoleOverride, tostring(bucket or ''), tostring(key or ''))
    if not ok or type(id) ~= 'string' then return '', false end
    return id, true
end

-- WriteRoleOverride(bucket, key, roleId, why) -> ok, note. Writes data/npc_roles.json and reloads it
-- in the DLL; roleId '' clears the override.
function NCN.WriteRoleOverride(bucket, key, roleId, why)
    if not guard() or _nat.WriteRoleOverride == nil then return false, 'the WriteRoleOverride native is missing' end
    local ok, raw = pcall(_nat.WriteRoleOverride, tostring(bucket or ''), tostring(key or ''),
                          tostring(roleId or ''), tostring(why or ''))
    if not ok or type(raw) ~= 'string' then return false, 'WriteRoleOverride threw -- ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return false, 'WriteRoleOverride answered unreadable JSON' end
    return t.ok == true, tostring(t.note or '')
end

-- RateOf(npcId, { class, dressTier, hireTier }) -> { hourly, night, tier } | nil, seeded on npcId.
-- nil = nothing sold by the hour, no id, or a silent DLL; the caller renders no price for any of them.
function NCN.RateOf(npcId, arch)
    if not guard() or _nat.ReadRate == nil or type(arch) ~= 'table' then return nil end
    local ok, raw = pcall(_nat.ReadRate, tostring(npcId or ''), tostring(arch.class or ''),
                          tostring(arch.dressTier or ''), tostring(arch.hireTier or ''))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' or t.ok ~= true then return nil end
    return { hourly = t.hourly, night = t.night, tier = t.tier }
end

-- RoleIds() -> string[] | nil. Every catalog row id, in file order. The panel's picker is built from
-- this, never from a list typed into the panel -- the two drift, and a typo'd id renders nothing at
-- all, which reads as a broken feature rather than a typo.
function NCN.RoleIds()
    if not guard() then return nil end
    if _nat.RoleIds == nil then return nil end
    local ok, raw = pcall(_nat.RoleIds)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, t = pcall(json.decode, raw)
    return (okd and type(t) == 'table') and t or nil
end

-- ArchetypeStatus() -> string. A catalog that failed to load is silent everywhere else: every body
-- reads as nothing, which looks exactly like a city of blank crowd NPCs.
function NCN.ArchetypeStatus()
    if not guard() then return '' end
    if _nat.ArchetypeStatus == nil then return '' end
    local ok, s = pcall(_nat.ArchetypeStatus)
    return (ok and type(s) == 'string') and s or ''
end

-- ReadLook(eid, {slots=, heavy=}) -> table | nil, why. What a body wears now, read in the DLL: every source
-- apart (appearanceName, slots/itemLabels, components, tags, garmentsWearing, nameWearing) and the reading
-- (wearing, undressed, coverage, chrome, chromeKind, embodiment). npc-kit.md §4.9.
-- `slots` = exactly these slot rows {id, label, filled} -- V's EquipmentEx slots, {} included; absent = the
-- base-game clothing slots. `heavy` adds each component's chunkMask.
function NCN.ReadLook(eid, opts)
    if not guard() or _nat.ReadLook == nil then return nil, 'NCN_ReadLook not registered -- old DLL?' end
    opts = opts or {}
    local sj = ''
    if type(opts.slots) == 'table' then
        local okE, js = pcall(json.encode, opts.slots)
        if not okE or type(js) ~= 'string' then return nil, 'slots would not encode: ' .. tostring(js) end
        sj = js
    end
    local ok, raw = pcall(_nat.ReadLook, tostring(eid or ''), sj, opts.heavy == true)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil, 'ReadLook failed: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'ReadLook answered no JSON' end
    if t.known == false then return nil, tostring(t.why) end
    return t
end

--- ReadTemplateLooks(eid) -> {status = ok|loading|none, current, appearances, byCategory, best = {cat -> name},
--- intents = {intent -> {{category, name}}}, record, template, why} | nil, why. The looks this body's entity
--- template authors and which to wear; 'loading' = asked, ask again (npc-kit.md §4.9).
function NCN.ReadTemplateLooks(eid)
    if not guard() then return nil, 'natives not ready' end
    if _nat.ReadTemplateLooks == nil then return nil, 'NCN_ReadTemplateLooks not registered -- old DLL?' end
    local ok, raw = pcall(_nat.ReadTemplateLooks, tostring(eid or ''))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil, 'ReadTemplateLooks failed: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'ReadTemplateLooks answered no JSON' end
    return t
end

--- ForceHighestLod(eid, on) -> what was done | nil, why. Hold the body at its highest LOD, or release it -- what a
--- scene's forceMaxVisibility applies; at 8.7 km it is what keeps cloth whole and the real meshes on (holo-studio.md).
function NCN.ForceHighestLod(eid, on)
    if not guard() then return nil, 'natives not ready' end
    if _nat.ForceHighestLod == nil then return nil, 'NCN_ForceHighestLod not registered -- old DLL?' end
    local ok, said = pcall(_nat.ForceHighestLod, tostring(eid or ''), on == true)
    if not ok then return nil, 'ForceHighestLod failed: ' .. tostring(said) end
    return said
end

--- HideStandIn(eid) -> what was done | nil, why. The body's AppearanceProxyMesh off while real meshes draw it;
--- the answer says "stand-in off" or why not (holo-studio.md).
function NCN.HideStandIn(eid)
    if not guard() then return nil, 'natives not ready' end
    if _nat.HideStandIn == nil then return nil, 'NCN_HideStandIn not registered -- old DLL?' end
    local ok, said = pcall(_nat.HideStandIn, tostring(eid or ''))
    if not ok then return nil, 'HideStandIn failed: ' .. tostring(said) end
    return said
end

--- QuestLook(name) -> tagged, state | nil, why. A quest tag in the name, and a staged state (wounded, apartment)
--- no free change may undo. nil is "could not ask", which a caller must refuse on.
function NCN.QuestLook(name)
    if not guard() or _nat.ReadQuestLook == nil then return nil, 'NCN_ReadQuestLook not registered -- old DLL?' end
    local ok, raw = pcall(_nat.ReadQuestLook, tostring(name or ''))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil, 'ReadQuestLook failed: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'ReadQuestLook answered no JSON' end
    return t.tagged == true, t.state == true
end

--- ShowingClothingSlots(hidden) -> {{id, label}} | nil, why. The base clothing slots minus those whose area is in
--- `hidden` ({area = true}); an empty list is real (every area hidden).
function NCN.ShowingClothingSlots(hidden)
    if not guard() or _nat.ReadShowingClothingSlots == nil then return nil, 'NCN_ReadShowingClothingSlots not registered -- old DLL?' end
    local areas = {}
    for area, on in pairs(hidden or {}) do if on then areas[#areas + 1] = tostring(area) end end
    local okE, js = pcall(json.encode, areas)
    if not okE then return nil, 'hidden areas would not encode' end
    local ok, raw = pcall(_nat.ReadShowingClothingSlots, #areas > 0 and js or '[]')
    if not ok or type(raw) ~= 'string' or raw == '' then return nil, 'ReadShowingClothingSlots failed: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'ReadShowingClothingSlots answered no JSON' end
    return t
end

--- AdultContent() -> bool. May the mod put sex scenes and undressing on screen (config content.adult_content).
--- A DLL that will not say is off: stream-safe is the state nobody has to ask for.
function NCN.AdultContent()
    if not guard() or _nat.ReadAdultContent == nil then return false end
    local ok, on = pcall(_nat.ReadAdultContent)
    return ok and on == true
end

--- FollowEnabled() -> bool. May the model's Follow / Join verbs be offered and run (config ui.follow_enabled).
--- A DLL that will not say is on, the shipped default -- said once, so an old DLL is not mistaken for the switch.
local _followUnread = false
function NCN.FollowEnabled()
    if not guard() or _nat.ReadFollowEnabled == nil then
        if not _followUnread then
            _followUnread = true
            print('[NCN][follow] NCN_ReadFollowEnabled not registered -- old DLL? follow stays on')
        end
        return true
    end
    local ok, on = pcall(_nat.ReadFollowEnabled)
    if not ok then print('[NCN][follow] ReadFollowEnabled threw: ' .. tostring(on)); return true end
    return on ~= false
end

--- OwnsBody(npc) -> owned, npcId. Is this body ours to animate, move or pose: on V's party, carried, or our copy in
--- the world (rtti/Natives_OwnsBody.cpp). A read that could not be made is not ours, said once per reason.
local _ownsUnread = nil
function NCN.OwnsBody(npc)
    if not IsDefined(npc) then return false, nil end
    local eid = eidMod().Of(npc)
    if not eid then return false, nil end
    local t, why = jsonCall('ReadOwnsBody', eid)
    if t == nil then
        if _ownsUnread ~= why then
            _ownsUnread = why
            print('[NCN][body] whose body this is was not read -- ' .. tostring(why) .. '; not ours')
        end
        return false, NCN.NpcIdOf(npc)
    end
    local id = (type(t.npcId) == 'string' and t.npcId ~= '') and t.npcId or nil
    -- A leg that could not be asked (the carried rows) reads as not ours; say so rather than look like a real no.
    if t.owned ~= true and type(t.why) == 'string' and _ownsUnread ~= t.why then
        _ownsUnread = t.why
        print('[NCN][body] whose body this is was read in part -- ' .. t.why .. '; not ours')
    end
    return t.owned == true, id
end

--- WriteFollowEnabled(on) -> ok. The follow switch, live (a ui edit rebuilds no host).
function NCN.WriteFollowEnabled(on)
    if not guard() or _nat.WriteFollowEnabled == nil then
        print('[NCN][follow] NCN_WriteFollowEnabled not registered -- old DLL? the switch did not change')
        return false
    end
    local ok, r = pcall(_nat.WriteFollowEnabled, on ~= false)
    if not ok then print('[NCN][follow] WriteFollowEnabled threw: ' .. tostring(r)); return false end
    return true
end

--- HoloCastEntry(stem) -> {castKey, name, game, staged, holo?, audio?, variants?} | nil. Who vanilla's holocall
--- can ring V as (holo-studio.md 1.3); holo / audio = {start, end} quest facts.
function NCN.HoloCastEntry(stem)
    if not guard() or _nat.ReadHoloCast == nil then return nil end
    local ok, raw = pcall(_nat.ReadHoloCast, tostring(stem or ''))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, t = pcall(json.decode, raw)
    return (okd and type(t) == 'table') and t or nil
end

--- HoloCastFacts(stem, fam) -> facts | nil, entry | nil. fam 'holo' (staged video, the default) or 'audio'.
function NCN.HoloCastFacts(stem, fam)
    local e = NCN.HoloCastEntry(stem)
    return e and e[fam or 'holo'], e
end

--- FitsBody(meshPath, bodyType) -> bool | nil. Does this garment mesh carry the body's cut; '' fits everything.
function NCN.FitsBody(meshPath, bodyType)
    if not guard() or _nat.ReadFitsBody == nil then return nil end
    local ok, fits = pcall(_nat.ReadFitsBody, tostring(meshPath or ''), tostring(bodyType or ''))
    if not ok then return nil end
    return fits == true
end

-- ---- the wardrobe's apply half (npc-kit.md §4.10): every one answers nil, why when it could not ask ----

-- A pick table as the DLL takes it; nil = no pick (a full undress, or exactly what the record holds).
local function pickJson(pick)
    if pick == nil then return '' end
    local okE, js = pcall(json.encode, pick)
    if not okE or type(js) ~= 'string' then return nil, 'the pick would not encode: ' .. tostring(js) end
    return js
end

local function wardrobeJson(short, ...)
    if not guard() then return nil, 'natives not ready' end
    if _nat[short] == nil then return nil, 'NCN_' .. short .. ' not registered -- old DLL?' end
    local ok, raw = pcall(_nat[short], ...)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil, short .. ' failed: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, short .. ' answered no JSON' end
    return t
end

-- ApplyLook(eid, name, clearSlots) -> bool | nil, why. Swap to an authored appearance; lands a frame later.
function NCN.ApplyLook(eid, name, clearSlots)
    if not guard() then return nil, 'natives not ready' end
    if _nat.ApplyLook == nil then return nil, 'NCN_ApplyLook not registered -- old DLL?' end
    local ok, done = pcall(_nat.ApplyLook, tostring(eid or ''), tostring(name or ''), clearSlots == true)
    if not ok then return nil, 'ApplyLook failed: ' .. tostring(done) end
    return done == true
end

-- HideGarments(eid, pick, who) -> moved | nil, why. pick nil = every body garment; who 'operator' | 'pose'.
function NCN.HideGarments(eid, pick, who)
    if not guard() then return nil, 'natives not ready' end
    if _nat.HideGarments == nil then return nil, 'NCN_HideGarments not registered -- old DLL?' end
    local pj, pwhy = pickJson(pick)
    if not pj then return nil, pwhy end
    local ok, n = pcall(_nat.HideGarments, tostring(eid or ''), pj, tostring(who or 'operator'))
    if not ok then return nil, 'HideGarments failed: ' .. tostring(n) end
    return tonumber(n) or 0
end

-- UnhideGarments(eid, pick, only) -> {moved, asked, skipped} | nil, why. pick nil = what the record holds,
-- `only` 'pose' = just the pose's (skipped = it held none).
function NCN.UnhideGarments(eid, pick, only)
    if not guard() then return nil, 'natives not ready' end
    local pj, pwhy = pickJson(pick)
    if not pj then return nil, pwhy end
    return wardrobeJson('UnhideGarments', tostring(eid or ''), pj, tostring(only or ''))
end

-- ReadHides(eid) -> {stripped, hidden, state, savedLook} | nil, why. `state` nil = no person's hide stands.
function NCN.ReadHides(eid)
    return wardrobeJson('ReadHides', tostring(eid or ''))
end

-- SaveLook(eid) -> bool | nil, why. Remember the look worn now as the one before we changed it (once).
function NCN.SaveLook(eid)
    if not guard() then return nil, 'natives not ready' end
    if _nat.SaveLook == nil then return nil, 'NCN_SaveLook not registered -- old DLL?' end
    local ok, done = pcall(_nat.SaveLook, tostring(eid or ''))
    if not ok then return nil, 'SaveLook failed: ' .. tostring(done) end
    return done == true
end

-- ClearGarments(eid) -> slots emptied | nil, why. The base clothing slots; baked clothes stay.
function NCN.ClearGarments(eid)
    if not guard() then return nil, 'natives not ready' end
    if _nat.ClearGarments == nil then return nil, 'NCN_ClearGarments not registered -- old DLL?' end
    local ok, n = pcall(_nat.ClearGarments, tostring(eid or ''))
    if not ok then return nil, 'ClearGarments failed: ' .. tostring(n) end
    return tonumber(n) or 0
end

-- ---- the look's policy (wardrobe-native.md): when a change may happen, which look, filing it -------------
-- `body` is a handle or an eid; opts {owner, poseTeardown, force, nearM, clearSlots, why}.
local function lookEid(body)
    if type(body) == 'string' or type(body) == 'number' then return tostring(body) end
    return IsDefined(body) and (eidMod().Of(body) or '') or ''
end
local function optsJson(opts)
    local ok, js = pcall(function() return require('lib/json').encode(opts or {}) end)
    if not ok or type(js) ~= 'string' then
        print('[NCN][outfit] options would not encode, sent none -- ' .. tostring(js))
        return '{}'
    end
    return js
end

-- WriteOutfit(body, want, opts) -> name, why. The guarded change: an intent, a category or a listed name. name ''
-- = refused or nothing of that kind, `why` says which; nil, why = the native could not be asked.
function NCN.WriteOutfit(body, want, opts)
    local t, why = wardrobeJson('WriteOutfit', lookEid(body), tostring(want or ''), optsJson(opts))
    if not t then return nil, why end
    return tostring(t.name or ''), tostring(t.why or '')
end

-- ReadMayChangeOutfit(body, opts) -> ok, why | nil, why. May a free change happen now.
function NCN.ReadMayChangeOutfit(body, opts)
    local t, why = wardrobeJson('ReadMayChangeOutfit', lookEid(body), optsJson(opts))
    if not t then return nil, why end
    return t.ok == true, tostring(t.why or '')
end

-- WriteRedress(body, opts) -> restored, why. restored '' with why = refused; '' alone = nothing of ours to undo.
function NCN.WriteRedress(body, opts)
    local t, why = wardrobeJson('WriteRedress', lookEid(body), optsJson(opts))
    if not t then return nil, why end
    local w = tostring(t.why or '')
    return tostring(t.restored or ''), w ~= '' and w or nil
end

-- WriteUndress(body, opts) -> name, why. The console's and the poses' undress; opts.why 'pose' | 'operator'.
function NCN.WriteUndress(body, opts)
    local t, why = wardrobeJson('WriteUndress', lookEid(body), optsJson(opts))
    if not t then return nil, why end
    return tostring(t.name or ''), tostring(t.why or '')
end

-- WriteWearIntent(body, intent, who) -> name | nil, why. '' is four answers (native's /// line).
function NCN.WriteWearIntent(body, intent, who)
    if not guard() then return nil, 'natives not ready' end
    if _nat.WriteWearIntent == nil then return nil, 'NCN_WriteWearIntent not registered -- old DLL?' end
    local ok, nm = pcall(_nat.WriteWearIntent, lookEid(body), tostring(intent or ''), tostring(who or ''))
    if not ok then return nil, 'WriteWearIntent failed: ' .. tostring(nm) end
    return tostring(nm or '')
end

-- WriteChooseLook(body, name, clearSlots) -> bool | nil, why. Swap to a look by name and file it.
function NCN.WriteChooseLook(body, name, clearSlots)
    if not guard() then return nil, 'natives not ready' end
    if _nat.WriteChooseLook == nil then return nil, 'NCN_WriteChooseLook not registered -- old DLL?' end
    local ok, done = pcall(_nat.WriteChooseLook, lookEid(body), tostring(name or ''), clearSlots == true)
    if not ok then return nil, 'WriteChooseLook failed: ' .. tostring(done) end
    return done == true
end

-- WriteCycleLook(body) -> {from, to} | nil, why. The next authored look, filed; both '' when nothing changed.
function NCN.WriteCycleLook(body)
    return wardrobeJson('WriteCycleLook', lookEid(body))
end

-- ReadAccessories(body) -> {{name, kind, word, enabled}} | nil, why. The non-garment meshes, worn or not.
function NCN.ReadAccessories(body)
    return wardrobeJson('ReadAccessories', lookEid(body))
end

-- WriteAccessory(body, kind, on, who) -> owned, moved | nil, why. owned 0 = she has none of that kind.
function NCN.WriteAccessory(body, kind, on, who)
    local t, why = wardrobeJson('WriteAccessory', lookEid(body), tostring(kind or ''), on == true, tostring(who or ''))
    if not t then return nil, why end
    return tonumber(t.owned) or 0, tonumber(t.moved) or 0
end

-- NameFacts(component[, meshAppearance]) -> table | nil. Everything the grammar reads out of ONE name,
-- in one call: word, reading, region, kind, mark, bodyType, cyber, strip, nouns, group. One round trip
-- rather than five, because this is called per component per body.
function NCN.NameFacts(component, meshAppearance)
    if not guard() then return nil end
    if _nat.NameFacts == nil then return nil end
    local ok, raw = pcall(_nat.NameFacts, tostring(component or ''), tostring(meshAppearance or ''))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, t = pcall(json.decode, raw)
    return (okd and type(t) == 'table') and t or nil
end

-- ActiveSpeakers: who still holds a voice slot -- sounding, or with lines queued. Returns a SET
-- (npcId -> true) so a caller can test membership without a scan, and nil if the native is absent
-- so callers can tell "nobody is talking" from "we cannot ask" (an empty table is the former).
--
-- WHY THIS EXISTS RATHER THAN EVENT TRACKING: a cancelled turn emits no audioDone by design (Brain
-- treats cancelled as "never finished"), so a barge-in or a hang-up ends a turn with silence and no
-- event. Anything keyed off events alone leaks an entry on every interruption.
function NCN.ActiveSpeakers()
    if not guard() then return nil end
    if _nat.ActiveSpeakers == nil then return nil end
    local ok, res = pcall(_nat.ActiveSpeakers)
    if not ok then return nil end
    local set = {}
    for id in tostring(res or ''):gmatch('[^,]+') do
        if id ~= '' then set[id] = true end
    end
    return set
end

-- SetFacialCharacter: choose whose facial rig the DLL solves (data/facial/<name>.ncnface, else
-- default.ncnface). Called at turn start; the DLL skips the reload if the character is unchanged.
-- gender only selects the GENERIC emotion set (CDPR authors those per gender, and the male and
-- female poses genuinely differ). Named characters have their own file and ignore it.
function NCN.SetFacialCharacter(name, gender)
    if _nat.SetFacialCharacter == nil or type(name) ~= 'string' then return false end
    local ok, v = pcall(_nat.SetFacialCharacter, name, tostring(gender or 'Female'))
    return ok and v == true
end

-- SexOf(entity) -> 'F' | 'M' | 'unknown'. THE gender read (NCN_ReadGender: resolved gender, then body
-- type). Callers choose their own fallback for 'unknown' -- a facial rig and a body-shape band want
-- opposite guesses, so the reader makes none.
local _sexThrowTold = false   -- per body, per turn: said once
function NCN.SexOf(entity)
    if not guard() or _nat.ReadGender == nil or not IsDefined(entity) then return 'unknown' end
    local eid = eidMod().Of(entity)
    if eid == nil then return 'unknown' end
    local ok, g = pcall(_nat.ReadGender, eid)
    if not ok and not _sexThrowTold then
        _sexThrowTold = true
        print('[NCN][sex] NCN_ReadGender threw: ' .. tostring(g))
    end
    if ok and (g == 'F' or g == 'M') then return g end
    return 'unknown'
end

-- "Female"/"Male" for a facial or body rig, which has to pick one: unknown takes the female rig.
function NCN.GenderOf(npc)
    return NCN.SexOf(npc) == 'M' and 'Male' or 'Female'
end

-- WriteBodyShape(eid, req) -> {ok, note?} | nil, why. One panel verb, QUEUED for the native tick: its
-- outcome is in the next view's note. `ok == false` is a refused queue, with `note` saying why.
function NCN.WriteBodyShape(eid, req)
    if _nat.WriteBodyShape == nil then return nil, 'NCN_WriteBodyShape not registered -- old DLL?' end
    local okE, blob = pcall(function() return json.encode(req or {}) end)
    if not okE then return nil, 'could not encode: ' .. tostring(blob) end
    local ok, raw = pcall(_nat.WriteBodyShape, tostring(eid or ''), blob)
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- ReadBodyShapes(lookAtEid) -> view | nil, why. {tuning, target, entries, recipes, note, autoCrowd}.
function NCN.ReadBodyShapes(lookAtEid)
    if _nat.ReadBodyShapes == nil then return nil, 'NCN_ReadBodyShapes not registered -- old DLL?' end
    local ok, raw = pcall(_nat.ReadBodyShapes, tostring(lookAtEid or ''))
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    return t
end

-- ClearPoseAdditive(eid) -> true | false, why. Boneware's whole-array clear, minus the preserved
-- bones: the body shape writes once, so a raw ClearPoseAdditiveTransformsLS would wipe it for good.
function NCN.ClearPoseAdditive(eid)
    if _nat.ClearPoseAdditive == nil then return false, 'NCN_ClearPoseAdditive not registered -- old DLL?' end
    if eid == nil or eid == '' then return false, 'no body' end
    local ok, r = pcall(_nat.ClearPoseAdditive, tostring(eid))
    if not ok then return false, 'call threw: ' .. tostring(r) end
    if r ~= true then return false, 'no body for that eid, or no additive array on it (the log says which)' end
    return true
end

-- ClearFacial: drop our bone overrides so the NPC's face returns to the game's own animation.
function NCN.ClearFacial(target)
    if _nat.ClearFacial == nil or not IsDefined(target) then return end
    pcall(_nat.ClearFacial, target)
end

-- SetWrinklesEnabled: DEBUG toggle for the skin-crease wrinkle drive (docs/facial/wrinkle-tracks.md).
-- Off by default. When on, ApplyFacial also pushes the stage-17 wrinkle track values (forehead furrow,
-- nasolabial fold, crow's-feet) as track overrides. Global in the DLL (one NPC speaks at a time).
-- LOGS when missing rather than a silent nil-guard, so "toggle does nothing" is never a dead end.
function NCN.SetWrinklesEnabled(on)
    if _nat.SetWrinklesEnabled == nil then
        print('[NightCityNet] NCN_SetWrinklesEnabled native missing — DLL not reloaded? (needs a full restart)')
        return false
    end
    local ok, err = pcall(_nat.SetWrinklesEnabled, on == true)
    if not ok then print('[NightCityNet] NCN.SetWrinklesEnabled error: ' .. tostring(err)); return false end
    return true
end

-- SetFacialTrace: DEBUG — per-frame attribution of WHAT MOVED THE MOUTH, for every loaded face.
--
-- The ordinary [face] log line reports the INPUTS (envelope, frac, emotion name) and is printed only
-- while speaking. Both of those made "why did her jaw move after she stopped talking" unanswerable:
-- the frames in question are the ones with no speech, and knowing the inputs never said which layer
-- moved the mouth. This logs [face.trace] every frame regardless of speech, with the mouth rotation
-- solved once per contributor -- so `emo=67.22 lip=0.00 audible=0` names the emotion layer outright,
-- and `phase=4.30/8.70s` says which second of which clip to go and look at.
--
-- Costs two extra facial solves per frame (~2.3us each) and logs every frame. Turn it on, reproduce,
-- turn it off. Off by default.
function NCN.SetFacialTrace(on)
    if _nat.SetFacialTrace == nil then
        print('[NightCityNet] NCN_SetFacialTrace native missing — DLL not reloaded? (needs a full restart)')
        return false
    end
    local ok, err = pcall(_nat.SetFacialTrace, on == true)
    if not ok then print('[NightCityNet] NCN.SetFacialTrace error: ' .. tostring(err)); return false end
    return true
end

-- ForceWrinkles: DIAGNOSTIC — write every wrinkle track at `value` (default 1.0) straight onto the
-- targeted NPC, independent of speech. value 0 clears. The decisive "is the crease visible at all"
-- test: force 1.0 and look. Holds until cleared (Boneware re-applies the array each frame).
--
-- THE SIGN CHOOSES THE TEXTURE. The head material binds two wrinkle maps and nothing else:
-- Detailmap_Stretch (forehead furrows, mouth) for positive, Detailmap_Squash (crow's feet, brow
-- frown, nose sneer) for negative. So -1.0 is not "off", it is the OTHER HALF of the face — and the
-- half our solver's Clamp01 cannot currently produce. docs/facial/wrinkle-tracks.md.
function NCN.ForceWrinkles(target, value)
    if _nat.ForceWrinkles == nil then
        print('[NightCityNet] NCN_ForceWrinkles native missing — DLL not reloaded? (needs a full restart)')
        return false
    end
    if not IsDefined(target) then print('[NightCityNet] ForceWrinkles: no target'); return false end
    local ok, err = pcall(_nat.ForceWrinkles, target, tonumber(value) or 1.0)
    if not ok then print('[NightCityNet] NCN.ForceWrinkles error: ' .. tostring(err)); return false end
    return true
end

-- ForceWrinkleAt: write ONE wrinkle track by 0-based index and nothing else; returns its track name,
-- or '' when the index is past the end (which is how a sweep knows to stop).
--
-- The isolation is the point. ForceWrinkles writes all 33 at once and so cannot tell a slot that is
-- WIRED BUT SUBTLE from one that reaches nothing — and the creases that fail (brow frown, crow's
-- feet, nose sneer) fail at every value and both signs, which is the shape of a dead slot.
--
-- Returns (name, known): '' with known=true is a real "past the end", nil with known=false is the
-- native being absent. Those must not read the same to the caller (world-predicates rule 2).
function NCN.ForceWrinkleAt(target, index, value)
    if _nat.ForceWrinkleAt == nil then
        print('[NightCityNet] NCN_ForceWrinkleAt native missing — needs a full restart with a new DLL')
        return nil, false
    end
    if not IsDefined(target) then print('[NightCityNet] ForceWrinkleAt: no target'); return nil, false end
    local ok, name = pcall(_nat.ForceWrinkleAt, target, tonumber(index) or 0, tonumber(value) or 1.0)
    if not ok then
        print('[NightCityNet] NCN.ForceWrinkleAt error: ' .. tostring(name))
        return nil, false
    end
    return tostring(name or ''), true
end

-- SetWrinkleGain: multiply the SOLVED wrinkle values by `gain` (clamped to 1 in the DLL) before they
-- are written, so faint speech creases can be dialled up. 1.0 = untouched. Does not affect ForceWrinkles.
function NCN.SetWrinkleGain(gain)
    if _nat.SetWrinkleGain == nil then
        print('[NightCityNet] NCN_SetWrinkleGain native missing — DLL not reloaded? (needs a full restart)')
        return false
    end
    local ok, err = pcall(_nat.SetWrinkleGain, tonumber(gain) or 1.0)
    if not ok then print('[NightCityNet] NCN.SetWrinkleGain error: ' .. tostring(err)); return false end
    return true
end

-- SetEmotion: sustained expression, blended into the SAME solve as the visemes (track space).
-- weight 0 (or an empty name) clears it. Works on an NPC inside a scene, unlike the engine emote.
--
-- These LOG when the native is missing rather than returning silently: a silent nil-guard here is
-- exactly what made "click Apply, nothing happens, no log line" impossible to diagnose. If the DLL
-- has not been reloaded, say so.
function NCN.SetEmotion(name, weight)
    if _nat.SetEmotion == nil then
        print('[NightCityNet] NCN_SetEmotion native missing — did the game reload the DLL? ' ..
              '(a DLL change needs a FULL restart, not a CET mod reload)')
        return false
    end
    local ok, v = pcall(_nat.SetEmotion, tostring(name or ''), tonumber(weight) or 0.0)
    if not ok then print('[NightCityNet] NCN.SetEmotion error: ' .. tostring(v)); return false end
    return v == true
end

-- --- PER-SPEAKER FACE SET ------------------------------------------------------------------
-- The four above address ONE face (the DLL's default runtime). These address a face BY npcId, which
-- is what lets more than one NPC hold an expression at the same time -- the DLL keeps a whole facial
-- runtime per id, so each has its own emotion, weight and clip clock over a shared rig.
--
-- ORDER IS NOT OPTIONAL: SetFacialCharacterFor loads the emotion CLIPS, so SetEmotionFor before it
-- has nothing to play. NCN.SpeakerEmotion does both in the right order, off the body -- prefer it.

-- SetFacialCharacterFor: this speaker's rig + emotion set. The gender is not cosmetic -- every crowd
-- NPC resolves to the same `default` rig, so it is the only thing this call varies for them.
function NCN.SetFacialCharacterFor(npcId, name, gender)
    if _nat.SetFacialCharacterFor == nil then
        print('[NightCityNet] NCN_SetFacialCharacterFor native missing — did the game reload the DLL? ' ..
              '(a DLL change needs a FULL restart, not a CET mod reload)')
        return false
    end
    local ok, v = pcall(_nat.SetFacialCharacterFor, tostring(npcId or ''), tostring(name or ''),
                        tostring(gender or 'Female'))
    if not ok then print('[NightCityNet] NCN.SetFacialCharacterFor error: ' .. tostring(v)); return false end
    return v == true
end

-- EyeDroop(npcId, amount): a HELD partial lid, 0 open .. 1 shut. The native's own note lists what
-- half-lidded covers -- "aroused, sleepy, drunk, drugged, wounded and dying; the caller decides
-- which" -- and the intimacy model is the caller for the first of those. A blink still closes fully
-- over the top of it, so this does not fight the blink schedule.
function NCN.EyeDroop(npcId, amount)
    if _nat.EyeDroop == nil then return false end
    local ok, v = pcall(_nat.EyeDroop, tostring(npcId or ''), tonumber(amount) or 0.0)
    return ok and v == true
end

-- EyeRollUp(npcId, durationSec): eyes rolling up with the lids falling, ONCE. A moment, not a state.
function NCN.EyeRollUp(npcId, durationSec)
    if _nat.EyeRollUp == nil then return false end
    local ok, v = pcall(_nat.EyeRollUp, tostring(npcId or ''), tonumber(durationSec) or 1.2)
    return ok and v == true
end

-- SetEmotionFor: sustained expression on ONE named NPC. weight 0 (or an empty name) clears it.
function NCN.SetEmotionFor(npcId, name, weight)
    if _nat.SetEmotionFor == nil then
        print('[NightCityNet] NCN_SetEmotionFor native missing — did the game reload the DLL? ' ..
              '(a DLL change needs a FULL restart, not a CET mod reload)')
        return false
    end
    local ok, v = pcall(_nat.SetEmotionFor, tostring(npcId or ''), tostring(name or ''),
                        tonumber(weight) or 0.0)
    if not ok then print('[NightCityNet] NCN.SetEmotionFor error: ' .. tostring(v)); return false end
    return v == true
end

-- FeelEmotionFor: THE CONVERSATION'S ROUTE TO A FACE. One call; the DLL decides the tier from the
-- emotion's class -- a reaction/display fires an envelope, a mood only nudges a floor, a condition is
-- ignored (the world sets those, not a sentence). false = nothing was taken, which is correct and not
-- an error for e.g. `tiredness`.
--
-- The GAME clock is read here, not asked of the caller: only the mood tier uses it, and a line of
-- dialogue has no more business knowing that than it does knowing the tier.
function NCN.FeelEmotionFor(npcId, emotion, intensity)
    if _nat.FeelEmotionFor == nil then
        print('[NightCityNet] NCN_FeelEmotionFor native missing — did the game reload the DLL? ' ..
              '(a DLL change needs a FULL restart, not a CET mod reload)')
        return false
    end
    local ok, v = pcall(_nat.FeelEmotionFor, tostring(npcId or ''), tostring(emotion or ''),
                        tonumber(intensity) or 1.0, gameNow())
    if not ok then print('[NightCityNet] NCN.FeelEmotionFor error: ' .. tostring(v)); return false end
    return v == true
end

-- SetEmotionHold: DIAGNOSTIC. Expressions attack as authored and then never decay, and release is a
-- no-op. Turn it on when you cannot tell whether an emotion is reaching the face: a reaction lives
-- ~5s against a ~20s reply, so "I saw nothing" and "it came and went before I looked" produce the
-- same observation. Held, the face either changes and stays changed, or the render is broken.
function NCN.SetEmotionHold(on)
    if _nat.SetEmotionHold == nil then
        print('[NightCityNet] NCN_SetEmotionHold native missing — DLL not reloaded?')
        return false
    end
    return (pcall(_nat.SetEmotionHold, on and true or false))
end

-- ReleaseEmotionFor: the conversation ended. Enters DECAY, does not cut — the reaction fades over its
-- own decay and the mood floor underneath is what they keep wearing.
function NCN.ReleaseEmotionFor(npcId)
    if _nat.ReleaseEmotionFor == nil then return false end
    local ok = pcall(_nat.ReleaseEmotionFor, tostring(npcId or ''))
    return ok
end

-- SetEmotionFloorFor: set the mood outright, bypassing the ladder. For STORY events — being betrayed
-- does not nudge you toward anger over three turns.
function NCN.SetEmotionFloorFor(npcId, emotion, weight)
    if _nat.SetEmotionFloorFor == nil then return false end
    local ok = pcall(_nat.SetEmotionFloorFor, tostring(npcId or ''), tostring(emotion or ''),
                     tonumber(weight) or 0.0)
    return ok
end

-- ListEmotionsFor: what THIS face can play. '' for a face never loaded — it does NOT create one.
-- Cannot tell you which are ALIVE (animated) vs static poses; the merged list looks identical.
function NCN.ListEmotionsFor(npcId)
    if _nat.ListEmotionsFor == nil then
        print('[NightCityNet] NCN_ListEmotionsFor native missing — DLL not reloaded?')
        return ''
    end
    local ok, v = pcall(_nat.ListEmotionsFor, tostring(npcId or ''))
    return (ok and type(v) == 'string') and v or ''
end

-- WriteVFaceDouble: hand native the stand-in that now carries V's face. Returns (took, known).
function NCN.WriteVFaceDouble(body)
    if _nat.WriteVFaceDouble == nil then return false, false end
    local ok, took = pcall(_nat.WriteVFaceDouble, body)
    if not ok then
        print('[NightCityNet] NCN.WriteVFaceDouble error: ' .. tostring(took))
        return false, false
    end
    return took == true, true
end

-- ClearVFaceDouble: V's face and voice back to V, before the stand-in is deleted -- a deleted body's
-- weak handle still resolves for a minute or more. Returns (hadOne, known).
function NCN.ClearVFaceDouble()
    if _nat.ClearVFaceDouble == nil then return false, false end
    local ok, had = pcall(_nat.ClearVFaceDouble)
    if not ok then
        print('[NightCityNet] NCN.ClearVFaceDouble error: ' .. tostring(had))
        return false, false
    end
    return had == true, true
end

-- ListEmotions: comma-separated emotions the LOADED character actually has (they differ).
function NCN.ListEmotions()
    if _nat.ListEmotions == nil then
        print('[NightCityNet] NCN_ListEmotions native missing — DLL not reloaded?')
        return ''
    end
    local ok, v = pcall(_nat.ListEmotions)
    return (ok and type(v) == 'string') and v or ''
end

-- SetLipSolver / ListLipSolvers: swap the lip layer LIVE, so the same line can be replayed
-- through solver A then solver B. Lipsync is judged by eye; a restart between them would destroy
-- the comparison. The active solver is marked with '*' in the list.
function NCN.SetLipSolver(name)
    if _nat.SetLipSolver == nil then
        print('[NightCityNet] NCN_SetLipSolver native missing — DLL not reloaded? (needs a full restart)')
        return false
    end
    local ok, v = pcall(_nat.SetLipSolver, tostring(name or ''))
    if not ok then print('[NightCityNet] NCN.SetLipSolver error: ' .. tostring(v)); return false end
    return v == true
end

function NCN.ListLipSolvers()
    if _nat.ListLipSolvers == nil then return '' end
    local ok, v = pcall(_nat.ListLipSolvers)
    return (ok and type(v) == 'string') and v or ''
end

-- RecordSceneLine(npcId, npcName, speaker, text, location, gameTs, channel, addressee) -> Bool
--
-- One line written into ONE character's memory: the opener of an NPC-to-NPC exchange that went down
-- a wire ('sms' | 'call'), which no turn spoke (turn/Reply.lua, npc/Actions). The game's own scene
-- lines are filed natively (native-subtitles.md). False on a missing native or a refusing door.
function NCN.RecordSceneLine(npcId, npcName, speaker, text, location, gameTs, channel, addressee)
    if _nat.RecordSceneLine == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' then return false end
    if type(text) ~= 'string' or text == '' then return false end
    local ok, res = pcall(_nat.RecordSceneLine, npcId, tostring(npcName or ''),
                          tostring(speaker or ''), text,
                          tostring(location or ''), math.floor(tonumber(gameTs) or 0),
                          tostring(channel or ''), tostring(addressee or ''))
    return ok and res == true
end

-- ---------------------------------------------------------------------------------------------
-- THE GAME MASTER. docs/design/game-master.md.
-- ---------------------------------------------------------------------------------------------

--- GmBump() -- an edge only Lua sees (a conversation with V ended) for native's wake. Said once if missing.
local _gmBumpTold = false
function NCN.GmBump()
    if _nat.GmBump == nil then
        if not _gmBumpTold then
            _gmBumpTold = true
            print('[NCN][gm] NCN_GmBump not registered -- old DLL? a conversation ending will not wake the GM')
        end
        return false
    end
    local ok, err = pcall(_nat.GmBump)
    if not ok then print('[NCN][gm] GmBump threw: ' .. tostring(err)) end
    return ok
end

--- GmSpoken(topic, who, atGame) -> Bool. The commissioned line's first subtitle: native files the topic
--- and the line it caused (gm/GmRoom). False when the native is missing or threw.
function NCN.GmSpoken(topic, who, atGame)
    if _nat.GmSpoken == nil then return false end
    -- A string: a Float loses the seconds the ±1 s claim needs past game day ~194.
    local ok, err = pcall(_nat.GmSpoken, tostring(topic or ''), tostring(who or ''),
                          string.format('%.3f', tonumber(atGame) or 0))
    if not ok then print('[NCN][gm] GmSpoken threw: ' .. tostring(err)) end
    return ok
end

--- GmDigestNative(maxCandidates, sceneLines, sceneMaxAgeSec) -> {digest|nil, refused, refusedCount} | nil, why.
--- The game master's digest as the next ask would see it: the panel's Preview. A size of 0 is config.json's.
function NCN.GmDigestNative(maxCandidates, sceneLines, sceneMaxAgeSec)
    if _nat.GmDigestNative == nil then return nil, 'NCN_GmDigestNative not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.GmDigestNative, math.floor(tonumber(maxCandidates) or 8),
                              math.floor(tonumber(sceneLines) or 6), tonumber(sceneMaxAgeSec) or 900))
end

--- GmRecent() -> decoded table, or nil when it could not be asked.
--- {topics = {{topic, agoSec}}, caused = {{who, atGame}}, lastGmActSec?, withV = {ids}, inExchange = {ids}}
local _gmRecentTold = false
function NCN.GmRecent()
    if _nat.GmRecent == nil then
        if not _gmRecentTold then
            _gmRecentTold = true
            print('[NCN][gm] NCN_GmRecent not registered -- old DLL? the digest has no topics, caused lines or last act')
        end
        return nil
    end
    local ok, raw = pcall(_nat.GmRecent)
    if not ok then print('[NCN][gm] GmRecent threw: ' .. tostring(raw)); return nil end
    if type(raw) ~= 'string' or raw == '' then print('[NCN][gm] GmRecent answered nothing'); return nil end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then
        print('[NCN][gm] GmRecent would not decode: ' .. tostring(t) .. ' -- ' .. raw:sub(1, 120))
        return nil
    end
    return t
end

--- GmAskNow(directive, minCandidates) -> ok, detail. The panel's Ask now: native builds the digest, adds the
--- scenario, checks the roster can satisfy it, and spends past the pacing. `detail` names which way it declined.
function NCN.GmAskNow(directive, minCandidates)
    if _nat.GmAskNow == nil then return false, 'NCN_GmAskNow not registered -- old DLL?' end
    local ok, raw = pcall(_nat.GmAskNow, tostring(directive or ''), math.floor(tonumber(minCandidates) or 0))
    if not ok then return false, 'call threw: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' then return false, 'the reply did not parse' end
    return t.ok == true, tostring(t.detail or '')
end

--- GmTick(digestJson) -> Bool. Spend one decision. Non-blocking: the model call runs on the brain's
--- worker pool and the answer arrives as a `gm` event through PollEvents.
--- false = declined (disabled, in flight, inside the interval, out of budget, or no candidates).
--- `force` is the debug panel's button: it skips the PACING gates (disabled, interval, budget) so
--- "ask right now and show me" is possible without waiting out an interval. It does not skip
--- in-flight or a missing model -- one is a real race, the other cannot work -- and a forced call
--- still counts against the hourly budget, because a debug button that spends invisibly is how a
--- budget stops meaning anything.
function NCN.GmTick(digestJson, force)
    if _nat.GmTick == nil then return false end
    if type(digestJson) ~= 'string' or digestJson == '' then return false end
    local ok, v = pcall(_nat.GmTick, digestJson, force == true)
    return ok and v == true
end

--- GmStatus() -> decoded table, or nil. {enabled, ready, inFlight, callsThisHour, budget,
--- lastAtSec, lastAct, lastReason, whyQuiet}. whyQuiet exists because a silent loop and a broken
--- one are otherwise identical -- the same reason event/Signals grew the field.
---
--- Also the pacing IN FORCE -- {intervalRealSec, globalCooldownRealSec} and the two countdowns
--- {intervalWaitSec, globalQuietSec}. This is the read-back half of GmSetPacing: the panel renders
--- these, never a copy of what it last set.
function NCN.GmStatus()
    if _nat.GmStatus == nil then return nil end
    local ok, raw = pcall(_nat.GmStatus)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okJ, t = pcall(json.decode, raw)
    return (okJ and type(t) == 'table') and t or nil
end

--- GmSetPacing(enabled, intervalRealSec, globalCooldownRealSec) -> Bool. The debug panel's live
--- override of the three numbers that decide how often the loop speaks: on/off, how often it may
--- ASK, and how long the room stays quiet after somebody actually spoke.
---
--- RUNTIME ONLY -- a host rebuild (a config edit in the web panel) takes it back to config.json.
--- Native holds it, so "is the GM on" keeps ONE answer and GmStatus is where it is read back; a
--- caller that renders its own copy will show a setting the rebuild already dropped.
---
--- A number that is not a number is a REFUSED call, never a default: inventing 20 here would
--- silently overwrite whatever config asked for with this file's guess at it.
function NCN.GmSetPacing(enabled, intervalRealSec, globalCooldownRealSec)
    if _nat.GmSetPacing == nil then return false end
    local iv = math.floor(tonumber(intervalRealSec) or -1)
    local gc = math.floor(tonumber(globalCooldownRealSec) or -1)
    if iv < 1 or gc < 0 then return false end
    local ok, v = pcall(_nat.GmSetPacing, enabled == true, iv, gc)
    return ok and v == true
end

--- ResolveAction(packet) -> Bool. Phase two: pick this action's ARGUMENT out of a candidate list.
--- `packet` is a table (encoded here) or a ready JSON string. docs/design/action-arguments.md.
---
--- FALSE IS THE COMMON ANSWER AND IT IS NOT AN ERROR: one candidate, already in flight for this
--- (npcId, verb), in failure backoff, or no model configured. Every one of those means "no call was
--- made", and the caller's job is then to do what it would have done before this existed -- the
--- resolver only ever IMPROVES an argument, it never gates the action.
---
--- The pick does NOT come back here. It arrives on the event queue as {type='resolved', ...} seconds
--- later, because the reply must not wait on it.
--- Turn the typed fast path on or off for this session. Off at every boot; a missing native
--- answers false, which is the same thing the switch being off looks like.
function NCN.SetDecisions(on)
    if _nat.SetDecisions == nil then return false end
    local ok, res = pcall(_nat.SetDecisions, on and true or false)
    if not ok then
        print('[NCN][nat] SetDecisions threw: ' .. tostring(res))
        return false
    end
    return res == true
end

--- The switch as the GAME holds it. A config reload builds a new Brain that starts off, so a panel
--- that only ever wrote kept drawing a box the game had stopped agreeing with.
function NCN.ReadDecisions()
    if _nat.ReadDecisions == nil then return false end
    local ok, res = pcall(_nat.ReadDecisions)
    if not ok then
        print('[NCN][nat] ReadDecisions threw: ' .. tostring(res))
        return false
    end
    return res == true
end

function NCN.ResolveAction(packet)
    if _nat.ResolveAction == nil then return false end
    local js = packet
    if type(js) == 'table' then
        local okE, enc = pcall(json.encode, packet)
        if not okE or type(enc) ~= 'string' then return false end
        js = enc
    end
    if type(js) ~= 'string' or js == '' then return false end
    local ok, v = pcall(_nat.ResolveAction, js)
    return ok and v == true
end

--- CheckSelfieOffer(npcId, method) -> ok, why. May [ACTION: Selfie] be offered on this channel (phone/SelfiePlan).
function NCN.CheckSelfieOffer(npcId, method)
    if _nat.CheckSelfieOffer == nil then return false, 'NCN_CheckSelfieOffer not registered -- old DLL?' end
    local ok, why = pcall(_nat.CheckSelfieOffer, tostring(npcId or ''), tostring(method or ''))
    if not ok then return false, 'call threw: ' .. tostring(why) end
    if why ~= '' then return false, tostring(why) end
    return true, 'ok'
end

--- StartSelfie(npcId, requestId, method, target, said, asked) -> started, why. The DLL decides studio or where they
--- stand, builds the packet and composes; the answer is a `selfie` event. `target` a body or nil; `asked` nil = V's
--- words the turn pushed.
function NCN.StartSelfie(npcId, requestId, method, target, said, asked)
    if _nat.StartSelfie == nil then return false, 'NCN_StartSelfie not registered -- old DLL?' end
    local ok, why = pcall(_nat.StartSelfie, tostring(npcId or ''), tonumber(requestId) or 0, tostring(method or ''),
                          eidArg(target), tostring(said or ''), tostring(asked or ''))
    if not ok then return false, 'call threw: ' .. tostring(why) end
    if why ~= '' then return false, tostring(why) end
    return true, 'composing'
end

--- TakeSelfieShot(ev) -> {req, world, eid?} | nil, why. The `selfie` event as the lens request to shoot, or why it
--- is dropped; the person's pending composition is cleared either way.
function NCN.TakeSelfieShot(ev)
    if _nat.TakeSelfieShot == nil then return nil, 'NCN_TakeSelfieShot not registered -- old DLL?' end
    local okE, js = pcall(json.encode, ev)
    if not okE or type(js) ~= 'string' then return nil, 'the event would not encode: ' .. tostring(js) end
    local ok, raw = pcall(_nat.TakeSelfieShot, js)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil, 'call threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'the reply did not parse' end
    if t.ok ~= true then return nil, tostring(t.why or 'refused') end
    return t
end

--- WriteSelfieIgnoreRel(on) -> Bool / ReadSelfieIgnoreRel() -> on, known. The Phone panel's test toggle.
function NCN.WriteSelfieIgnoreRel(on)
    if _nat.WriteSelfieIgnoreRel == nil then return false end
    local ok, v = pcall(_nat.WriteSelfieIgnoreRel, on == true)
    return ok and v == true
end
function NCN.ReadSelfieIgnoreRel()
    if _nat.ReadSelfieIgnoreRel == nil then return false, false end
    local ok, v = pcall(_nat.ReadSelfieIgnoreRel)
    if not ok then return false, false end
    return v == true, true
end

--- SelfieStatus() -> decoded table, or nil. {enabled, inFlight[], calls, pending, options}.
function NCN.SelfieStatus()
    if _nat.SelfieStatus == nil then return nil end
    local ok, raw = pcall(_nat.SelfieStatus)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okJ, t = pcall(json.decode, raw)
    return (okJ and type(t) == 'table') and t or nil
end

--- ResolveStatus() -> decoded table, or nil. {enabled, inFlight[], backoff[], calls}. `enabled=false`
--- means no model is wired, which is a different state from "nothing in flight" and reads that way.
function NCN.ResolveStatus()
    if _nat.ResolveStatus == nil then return nil end
    local ok, raw = pcall(_nat.ResolveStatus)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okJ, t = pcall(json.decode, raw)
    return (okJ and type(t) == 'table') and t or nil
end

--- ActionOfferLeaves() -> array of bag keys, or nil. Which leaves the action menu's offer conditions
--- read (docs/design/action-offer-conditions.md §5). STATIC -- the union over a compiled table --
--- so a caller asks once and caches.
---
--- nil is "we could not ask", NEVER an empty list: an old DLL answering nil must not read as "this
--- menu needs no leaves", which would have the caller confidently fill nothing.
function NCN.ActionOfferLeaves()
    if _nat.ActionOfferLeaves == nil then return nil end
    local ok, raw = pcall(_nat.ActionOfferLeaves)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okJ, t = pcall(json.decode, raw)
    return (okJ and type(t) == 'table') and t or nil
end

--- ParseActionTail(verb, tail) -> { kind = 'item'|'money'|'outfit'|'seat', ... } | nil.
---
--- What the string after the verb meant (native/src/action/ActionTail.h); the field names are the ones
--- the Lua parsers this replaced returned.
---
--- nil is "we could not ask", NOT `kind='none'` -- reading an old DLL as "the tail meant nothing"
--- would silently drop a sale's item and a payment's amount. Actions.lua refuses on nil and says so.
function NCN.ParseActionTail(verb, tail)
    if not guard() then return nil end
    if _nat.ParseActionTail == nil then return nil end
    local ok, raw = pcall(_nat.ParseActionTail, tostring(verb or ''), tostring(tail or ''))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okJ, t = pcall(json.decode, raw)
    return (okJ and type(t) == 'table' and type(t.kind) == 'string') and t or nil
end

--- ResolveReset(). Session boundary: drop the failure backoff, whose keys are npcIds that mean a
--- different body in the next world. Same moment as PersonaReset.
function NCN.ResolveReset()
    if _nat.ResolveReset == nil then return end
    pcall(_nat.ResolveReset)
end

--- GmResolve(npcId, act, outcome) -> Bool. An act was answered: 'yes' | 'no' | 'expired' |
--- 'overtaken'. A 'no' starts the LONGER cooldown; that is the anti-nag half.
---
--- It does NOT wake anything. A cooldown expiring is never a reason for something to happen, or the
--- refusal timer becomes an alarm clock for re-asking.
function NCN.GmResolve(npcId, act, outcome)
    if _nat.GmResolve == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' then return false end
    local ok, v = pcall(_nat.GmResolve, npcId, tostring(act or ''), tostring(outcome or ''))
    return ok and v == true
end

--- RecentScene(npcIds, maxLines, sinceGameTs) -> array of { kind, who, text, gameTs, channel },
--- oldest FIRST. `channel` is "" in person | msg | holocall | voiceline — how the line reached them.
---
--- The room's last lines, not one person's memory of them: deduped across witnesses, aged off the
--- narrative clock, markup already stripped. All of that happens native-side where the rows are, so
--- there is nothing to post-process here.
---
--- NOT NCN.GetMemory, which looks like it would do this job: that one flattens a row to
--- {role, text} and drops BOTH clocks, so an age cannot be recovered from it.
---@param npcIds table array of npcId strings
function NCN.RecentScene(npcIds, maxLines, sinceGameTs)
    if _nat.RecentScene == nil then return {} end
    if type(npcIds) ~= 'table' or #npcIds == 0 then return {} end
    local ok, raw = pcall(_nat.RecentScene, table.concat(npcIds, ','),
                          math.floor(tonumber(maxLines) or 6),
                          math.floor(tonumber(sinceGameTs) or 0))
    if not ok or type(raw) ~= 'string' or raw == '' then return {} end
    local okJ, t = pcall(json.decode, raw)
    return (okJ and type(t) == 'table') and t or {}
end

-- GetMemory(npcId) -> decoded { npcId, summary, recent[] }. The NPC's actual stored memory: the
-- rolling diary plus the recent turns. This IS the context the LLM is handed, so when an answer is
-- wrong it is usually the memory that is wrong, not the prompt.
function NCN.GetMemory(npcId)
    if _nat.GetMemory == nil then
        print('[NightCityNet] NCN_GetMemory native missing — DLL not reloaded? (needs a full restart)')
        return nil
    end
    if type(npcId) ~= 'string' or npcId == '' then return nil end
    local ok, raw = pcall(_nat.GetMemory, npcId)
    if not ok or type(raw) ~= 'string' or raw == '' then
        print('[NightCityNet] NCN.GetMemory failed: ' .. tostring(raw))
        return nil
    end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or nil
end

-- ---------------------------------------------------------------------------------------------
-- MEMORY WORKBENCH (the debug panel). Write a memory, drop one, and ask WHY recall ranked as it did.
--
-- Memories are otherwise written ONLY by the consolidator, off a batch of real events plus an LLM
-- call -- so testing "how does Panam act when she remembers X" meant PLAYING the scene that makes
-- her remember X, then guessing why she didn't bring it up.
-- ---------------------------------------------------------------------------------------------

-- MemAdd(npcId, text, ...) -> row id, or 0. Tokenised at write time like any other memory, so it is
-- recalled through the same code path -- a hand-written memory is not a special case.
function NCN.MemAdd(npcId, text, kind, emotion, participants, tags, importance)
    if _nat.MemAdd == nil then
        print('[NightCityNet] NCN_MemAdd native missing — DLL not reloaded? (needs a full restart)')
        return 0
    end
    if type(npcId) ~= 'string' or npcId == '' or type(text) ~= 'string' or text == '' then return 0 end
    local ok, id = pcall(_nat.MemAdd, npcId, text, kind or 'experience', emotion or '',
                         participants or '', tags or '', importance or 0.5)
    if not ok then
        print('[NightCityNet] NCN.MemAdd failed: ' .. tostring(id))
        return 0
    end
    return tonumber(id) or 0
end

-- MemDelete(npcId, id) -> bool. Scoped by npcId as well as id, so a stale id in the panel cannot
-- reach across and delete some other NPC's memory.
function NCN.MemDelete(npcId, id)
    if _nat.MemDelete == nil then
        print('[NightCityNet] NCN_MemDelete native missing — DLL not reloaded? (needs a full restart)')
        return false
    end
    if type(npcId) ~= 'string' or npcId == '' then return false end
    local ok, gone = pcall(_nat.MemDelete, npcId, id)
    if not ok then
        print('[NightCityNet] NCN.MemDelete failed: ' .. tostring(gone))
        return false
    end
    return gone == true
end

-- MemScore(npcId, query, nowGameTs) -> decoded { minRelevance, floorScore, limit, scored[] }.
--
-- Scores EVERY memory, including the ones that lose, and says which rule dropped each: the relevance
-- gate, the score floor, or the top-N cap. Recall() returns only the winners, so a memory that missed
-- the gate by 0.01 is simply absent from it and looks identical to one that matched nothing at all.
--
-- READ-ONLY on purpose. A real Recall MARKS what it returns as recalled -- bumping recall_count and
-- resetting the recency clock. If this did that, looking at the panel would warm the very memories it
-- displays and the next real turn would rank differently BECAUSE you opened the panel.
--
-- nowGameTs is ABSOLUTE in-game seconds. Pass 0 and recency decay is skipped, so every memory scores
-- as maximally fresh and the ranking you see is not the ranking the game would produce.
function NCN.MemScore(npcId, query, nowGameTs)
    if _nat.MemScore == nil then
        print('[NightCityNet] NCN_MemScore native missing — DLL not reloaded? (needs a full restart)')
        return nil
    end
    if type(npcId) ~= 'string' or npcId == '' then return nil end
    local ok, raw = pcall(_nat.MemScore, npcId, query or '', nowGameTs or 0)
    if not ok or type(raw) ~= 'string' or raw == '' then
        print('[NightCityNet] NCN.MemScore failed: ' .. tostring(raw))
        return nil
    end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or nil
end

-- ---------------------------------------------------------------------------------------------
-- PROMOTED CROWD NPCs -- the recipe to rebuild a body, co-saved with her memories.
--
-- A community body cannot travel and cannot survive a load (the community owns it and re-rolls its
-- face every time it materialises), so what persists is record + appearance, filed under the id her
-- memories already use. Same file as the memories on purpose: one snapshot copies both, so you can
-- never keep her mind and lose her face. See docs/design/persist-random-npc.md §11.
-- ---------------------------------------------------------------------------------------------

-- PersistNpc{ npcId, record, appearance, displayName, voiceTag, district, x, y, z, gameTs } -> bool.
-- A table, not fourteen positional args: a wide row passed positionally is a swap waiting to happen.
function NCN.PersistNpc(row)
    if _nat.PersistNpc == nil then
        print('[NightCityNet] NCN_PersistNpc native missing — DLL not reloaded? (needs a full restart)')
        return false
    end
    if type(row) ~= 'table' or type(row.npcId) ~= 'string' or row.npcId == '' then return false end

    -- A RECORD IS ONLY NEEDED TO REBUILD A BODY, so only a CARRIED person needs one. A KEPT person's
    -- body belongs to the community and her row is identity alone -- name, face, disclosure, persona.
    --
    -- This was the THIRD copy of that rule, and the last one still wrong. The native JSON wrapper had
    -- it right; UpsertPersistedNpc had it wrong (fixed); this refused every kept-only row before the
    -- native was even reached. Measured in game: a name was generated and re-filed on EVERY turn for
    -- twenty minutes, because the write was rejected here and the next turn found nothing stored --
    -- and the brain log showed no refusal at all, because the refusal happened in Lua.
    --
    -- `carried` absent means CARRIED, matching the native's default: every caller before keeping
    -- existed meant carried.
    local carried = row.carried ~= false
    if carried and (type(row.record) ~= 'string' or row.record == '') then
        print('[NightCityNet] NCN.PersistNpc: a CARRIED person needs a record -- nothing could rebuild '
              .. 'her. Pass carried=false to KEEP her instead (identity only).')
        return false
    end
    local oke, js = pcall(json.encode, row)
    if not oke then return false end
    local ok, saved = pcall(_nat.PersistNpc, js)
    if not ok then
        print('[NightCityNet] NCN.PersistNpc failed: ' .. tostring(saved))
        return false
    end
    return saved == true
end

-- GetPersistedNpc(npcId) -> row|nil, known, why
--
-- ABSENT IS NOT UNREADABLE. This returned a bare nil for a missing native, a throw, unparseable JSON
-- and a person nobody ever kept alike, so the durability read answered "no persisted row -- promote a
-- crowd body first" when the DLL was stale: a build problem told the player to go promote somebody.
-- `known` is false only when we could not ask; `known = true, row = nil` is the honest miss.
function NCN.GetPersistedNpc(npcId)
    if _nat.GetPersistedNpc == nil then return nil, false, 'NCN_GetPersistedNpc not registered -- old DLL?' end
    if type(npcId) ~= 'string' or npcId == '' then return nil, false, 'no npcId' end
    local ok, raw = pcall(_nat.GetPersistedNpc, npcId)
    if not ok then return nil, false, 'call threw: ' .. tostring(raw) end
    if raw == 'null' then return nil, true end                       -- asked; nobody kept them
    if type(raw) ~= 'string' or raw == '' then return nil, false, 'the memory store is not up' end
    local okd, m = pcall(json.decode, raw)
    if not okd or type(m) ~= 'table' then return nil, false, 'the row did not parse' end
    return m, true
end

--- Subject(npcId, what, withBody) -> who a service acts on, never nil (identity-subject.md §6 lists the
--- fields). A silent DLL is known=false with the reason in `why`; `body` is for use NOW, never stored.
function NCN.Subject(npcId, what, withBody)
    -- known=false: the DLL could not be asked, so `authored` and `carried` mean nothing.
    local blank = { known = false, row = nil, carried = false, eid = '', record = nil, kind = nil,
                    authored = false, authoredRecord = nil, ownsRecord = false }
    if type(npcId) ~= 'string' or npcId == '' then blank.why = 'no npcId'; return blank end
    if _nat.ReadSubject == nil then blank.why = 'NCN_ReadSubject not registered -- old DLL?'; return blank end
    local ok, raw = pcall(_nat.ReadSubject, npcId, tostring(what or ''), withBody ~= false)
    if not ok or type(raw) ~= 'string' or raw == '' then
        blank.why = 'cannot tell whether ' .. npcId .. ' is carried -- ReadSubject: ' .. tostring(raw)
        return blank
    end
    local okd, s = pcall(json.decode, raw)
    if not okd or type(s) ~= 'table' then blank.why = 'cannot tell whether ' .. npcId .. ' is carried -- unreadable answer'; return blank end
    if type(s.row) ~= 'table' then s.row = nil end
    for _, k in ipairs({ 'why', 'record', 'recordWhy', 'kind', 'authoredRecord' }) do
        if s[k] == '' then s[k] = nil end
    end
    s.known = true
    s.carried, s.authored, s.ownsRecord = s.carried == true, s.authored == true, s.ownsRecord == true
    s.eid = type(s.eid) == 'string' and s.eid or ''
    if s.eid ~= '' then
        local epoch = NCN.SessionEpoch()
        s.body = require('identity/Bodies').FromNative(s.eid, epoch, epoch)
    end
    return s
end

--- RecordOf(npc) -> { name, hash, len, id }, why. Which record a body was built from; `name` '' when
--- nothing names it, `id` the TweakDBID for a flat lookup (nil if it would not build).
function NCN.RecordOf(npc)
    if not IsDefined(npc) then return nil, 'no body' end
    local eid = eidMod().Of(npc)
    if not eid or _nat.ReadBodyRecord == nil then return nil, 'the puppet would not name its record' end
    local ok, raw = pcall(_nat.ReadBodyRecord, eid)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil, 'the puppet would not name its record' end
    local okd, r = pcall(json.decode, raw)
    if not okd or type(r) ~= 'table' then return nil, 'the record answer did not parse' end
    local out = { name = tostring(r.name or ''), hash = tostring(r.hash or ''), len = tonumber(r.len) or 0 }
    pcall(function()
        if out.name ~= '' then out.id = TweakDBID.new(out.name)
        else out.id = TweakDBID.new(tonumber(out.hash), out.len) end   -- numeric form: Promote.lua:1113
    end)
    return out, nil
end

--- IsCloneRecord(record) -> boolean. A record we minted (Character.ncn_*), not a shipped one.
function NCN.IsCloneRecord(record)
    if type(record) ~= 'string' or record == '' or _nat.ReadIsCloneRecord == nil then return false end
    local ok, yes = pcall(_nat.ReadIsCloneRecord, record)
    return ok and yes == true
end

--- WHO DOES THIS SPELLING NAME? "panam" / "Panam" / "Palmer" -> the same person.
---
--- Returns (eid, display), both possibly ''. AN EMPTY eid MEANS ASK THE ROSTER, never "no such
--- person": a name two people answer to is refused rather than guessed, and a crowd body has no
--- entry at all. A missing native answers ('', '') for the same reason -- it must not look like a
--- wrong answer.
---@return string eid, string display
function NCN.ResolveMention(mention)
    if _nat.ResolveMention == nil then return '', '' end
    if type(mention) ~= 'string' or mention == '' then return '', '' end
    local ok, raw = pcall(_nat.ResolveMention, mention)
    if not ok then
        print('[NCN][natives] ResolveMention THREW for "' .. mention .. '": ' .. tostring(raw))
        return '', ''
    end
    if type(raw) ~= 'string' or raw == '' then return '', '' end
    local okd, m = pcall(json.decode, raw)
    if not okd or type(m) ~= 'table' then return '', '' end
    return type(m.eid) == 'string' and m.eid or '',
           type(m.display) == 'string' and m.display or ''
end

-- Per named body, so the print is latched and the count is what a reader actually looks at.
local _knownWriteFails, _saidKnownFail = 0, false
local function _sayKnownFail(err)
    if _saidKnownFail then return end
    _saidKnownFail = true
    print('[NightCityNet] NCN.KnowNpc threw: ' .. tostring(err) .. ' -- the native scan will call '
          .. 'named people CROWD. Said once; the count is NCN.KnownWriteFails().')
end

--- How many write-throughs threw. Zero is the only healthy number.
function NCN.KnownWriteFails() return _knownWriteFails end

--- HideBody(eid, standsFor) -> bool. The hidden-body store's write (identity/HiddenBodies); an empty
--- `standsFor` marks a hidden person, a name makes it a stand-in that is never re-admitted.
function NCN.HideBody(eid, standsFor)
    if _nat.HideBody == nil then return false end
    local ok, done = pcall(_nat.HideBody, tostring(eid or ''), tostring(standsFor or ''))
    return ok and done == true
end

--- ShowBody(eid) -> bool. Drops the mark.
function NCN.ShowBody(eid)
    if _nat.ShowBody == nil then return false end
    local ok, done = pcall(_nat.ShowBody, tostring(eid or ''))
    return ok and done == true
end

--- ForgetHiddenBodies(). Session boundary -- entity ids repeat across saves, so a leftover mark
--- drops whoever inherits the hash from every scan, silently, for the rest of the session.
function NCN.ForgetHiddenBodies()
    if _nat.ForgetHiddenBodies == nil then return false end
    local ok, done = pcall(_nat.ForgetHiddenBodies)
    return ok and done == true
end

--- ReadHiddenBody(eid) -> {hidden, standIn, standsFor} | nil, why. Is this body a person, from the one store.
function NCN.ReadHiddenBody(eid)
    if _nat.ReadHiddenBody == nil then return nil, 'NCN_ReadHiddenBody not registered -- old DLL?' end
    if eid == nil or eid == '' then return nil, 'no eid' end
    return decodeAnswer(pcall(_nat.ReadHiddenBody, tostring(eid)))
end

--- CountHiddenBodies() -> number, or -1 when it cannot be asked. The native map survives a CET
--- reload that rebuilds Lua's table, so the two sizes are the only place a leftover is visible.
function NCN.CountHiddenBodies()
    if _nat.CountHiddenBodies == nil then return -1 end
    local ok, n = pcall(_nat.CountHiddenBodies)
    return (ok and type(n) == 'number') and n or -1
end

--- KnowNpc(npcId) -> bool. Who V has made somebody this session -- the ONE known set (identity/KnownPeople).
--- Not the store's frozen-name table, which answers "every name ever written".
function NCN.KnowNpc(npcId)
    if _nat.KnowNpc == nil or type(npcId) ~= 'string' or npcId == '' then return false end
    local ok, added = pcall(_nat.KnowNpc, npcId)
    -- SAID, NOT SWALLOWED. `ok == false` and "already present" both return false otherwise, and this
    -- is called per named body -- so the latch, and the count the Dev panel reads.
    if not ok then _knownWriteFails = _knownWriteFails + 1; _sayKnownFail(added) end
    return ok and added == true
end

--- SeedKnownNpcs() -> number of kept people seeded, or -1. Session activate, before anything scans.
--- A FAILURE HERE LOSES THE WHOLE SAVE'S SEED, so it is never silent -- every kept person would
--- read as crowd to the native scan for the rest of the session.
function NCN.SeedKnownNpcs()
    if _nat.SeedKnownNpcs == nil then
        print('[NightCityNet] NCN_SeedKnownNpcs not registered -- old DLL? Kept people read as crowd this session')
        return -1
    end
    local ok, n = pcall(_nat.SeedKnownNpcs)
    if not ok then
        print('[NightCityNet] NCN.SeedKnownNpcs failed: ' .. tostring(n) .. ' -- the native knows NOBODY this session')
        return -1
    end
    return type(n) == 'number' and n or -1
end

--- IsNpcKnown(npcId) -> bool. The native side's copy; Lua reads its own table, this is for tests
--- and for telling the two apart when they disagree.
function NCN.IsNpcKnown(npcId)
    if _nat.IsNpcKnown == nil or type(npcId) ~= 'string' or npcId == '' then return false end
    local ok, known = pcall(_nat.IsNpcKnown, npcId)
    return ok and known == true
end


local _nameOfSaid = {}   -- per npcId: an unanswerable name is said once, not per frame
--- NameOf(npcId, body) -> name, source, pending. What this person is called (identity/NameCache NameOf): the
--- ladder, the body reads, and know / publish / freeze. `body` is a handle or an eid. `pending` is
--- {eid, sex, ethnicity} while the engine's name is on its way. Unanswerable is '', 'label', said once.
function NCN.NameOf(npcId, body)
    local why
    local raw
    if _nat.NameOf == nil then why = 'NCN_NameOf not registered -- old DLL?'
    else
        local ok
        ok, raw = pcall(_nat.NameOf, tostring(npcId or ''), eidArg(body))
        if not ok then why = 'call threw: ' .. tostring(raw)
        elseif type(raw) ~= 'string' or raw == '' then why = 'the native answered nothing' end
    end
    local t
    if not why then
        local okd
        okd, t = pcall(json.decode, raw)
        if not okd or type(t) ~= 'table' or type(t.name) ~= 'string' then why = 'the reply did not parse'
        elseif t.pending then return t.name, t.source, { eid = t.eid, sex = t.sex, ethnicity = t.ethnicity }
        elseif t.name == '' then
            why = (eidArg(body) == '') and 'no name held, and no body to read' or 'the body did not read'
        end
    end
    if why then
        local key = tostring(npcId or '')
        if not _nameOfSaid[key] then
            _nameOfSaid[key] = true
            print('[NCN][names] no name for ' .. key .. ': ' .. why)
        end
        return '', 'label'
    end
    return t.name, t.source
end

--- ExistingName(npcId) -> name | nil, source. What they are already called; never names anybody.
local _existingMissingSaid = false
function NCN.ExistingName(npcId)
    if _nat.ExistingName == nil then
        -- A missing native must not read as "nobody has named them": say it once.
        if not _existingMissingSaid then
            _existingMissingSaid = true
            print('[NightCityNet] NCN_ExistingName not registered -- old DLL? Known names read as unnamed')
        end
        return nil
    end
    if type(npcId) ~= 'string' or npcId == '' then return nil end
    local ok, raw = pcall(_nat.ExistingName, npcId)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' or type(t.name) ~= 'string' or t.name == '' then return nil end
    return t.name, t.source
end

--- ForgetNames(). Session boundary -- the name cache, the known set and the scanner's names: somebody V
--- named in save A is not standing in save B.
function NCN.ForgetNames()
    if _nat.ForgetNames == nil then return false end
    local ok, done = pcall(_nat.ForgetNames)
    return ok and done == true
end

-- Same shape as the known-set latch: Lua answers from its own table first, so a stopped write-through
-- is invisible until something native reads the set.
local _discloseWriteFails, _saidDiscloseFail = 0, false

--- How many disclosure write-throughs threw. Zero is the only healthy number.
function NCN.DiscloseWriteFails() return _discloseWriteFails end

--- DiscloseName(npcId, body) -> bool. V has been told it; a kept person's row freezes the name in the same act.
function NCN.DiscloseName(npcId, body)
    if _nat.DiscloseName == nil then return false end
    local ok, done = pcall(_nat.DiscloseName, tostring(npcId or ''), eidArg(body))
    if not ok then
        _discloseWriteFails = _discloseWriteFails + 1
        if not _saidDiscloseFail then
            _saidDiscloseFail = true
            print('[NightCityNet] NCN.DiscloseName threw: ' .. tostring(done) .. ' -- the native will '
                  .. 'treat everybody as NOT introduced. Said once; the count is NCN.DiscloseWriteFails().')
        end
    end
    return ok and done == true
end

--- IsNameDisclosed(npcId) -> bool, known. Has V been told it: this session, or on the kept row.
function NCN.IsNameDisclosed(npcId)
    if _nat.IsNameDisclosed == nil then return false, false end
    if type(npcId) ~= 'string' or npcId == '' then return false, true end
    local ok, yes = pcall(_nat.IsNameDisclosed, npcId)
    if not ok then return false, false end
    return yes == true, true
end

--- NoteSpokenName(npcId, body, text) -> bool. True when this line was them saying their own name, which
--- discloses it. The match and the disclosure are native (identity/NameCache SaidOwnName).
function NCN.NoteSpokenName(npcId, body, text)
    if _nat.NoteSpokenName == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' or type(text) ~= 'string' or text == '' then return false end
    local ok, yes = pcall(_nat.NoteSpokenName, npcId, eidArg(body), text)
    if not ok then print('[NCN][names] NoteSpokenName threw: ' .. tostring(yes)); return false end
    return yes == true
end

--- PublicName(npcId, body) -> the name V may SEE: theirs once told, else the body's label, else 'someone'.
--- Every V-facing surface reads this; the prompt reads NameOf.
local _publicSaid = false
function NCN.PublicName(npcId, body)
    local name, why = '', nil
    if _nat.ReadPublicName == nil then why = 'NCN_ReadPublicName not registered -- old DLL?'
    else
        local ok, s = pcall(_nat.ReadPublicName, tostring(npcId or ''), eidArg(body))
        if ok and type(s) == 'string' then name = s else why = 'call threw: ' .. tostring(s) end
    end
    if why and not _publicSaid then
        _publicSaid = true
        print('[NCN][names] PublicName unanswerable (' .. why .. ') -- V-facing names read "someone". Said once.')
    end
    return name ~= '' and name or 'someone'
end

--- WitnessedName(body) -> label, npcId, known, strangerLabel. What a witness calls this body
--- (event/PuppetEvents WitnessedName): the name if they would know it, else what the person WAS, else the
--- engine's label. '' label is a real answer: nothing about the body could be read.
function NCN.WitnessedName(body)
    local eid = eidArg(body)
    if eid == '' or _nat.ReadWitnessedName == nil then return '', '', false, '' end
    local ok, raw = pcall(_nat.ReadWitnessedName, eid)
    local okd, t = pcall(json.decode, ok and raw or '')
    if not okd or type(t) ~= 'table' then
        print('[NCN][names] ReadWitnessedName did not answer for ' .. eid .. ': ' .. tostring(raw))
        return '', '', false, ''
    end
    local function s(v) return type(v) == 'string' and v or '' end
    return s(t.label), s(t.id), t.known == true, s(t.strangerLabel)
end

--- OfferAll(bodies) -> bool. Offers every body to the crowd namer in one crossing; true while a verdict is
--- still pending. Does not wait (game-assigned-names.md §3.1).
local _offerSaid = false
function NCN.OfferAll(bodies)
    if type(bodies) ~= 'table' then return false end
    local eids = {}
    for _, b in pairs(bodies) do
        local e = eidArg(b)
        if e ~= '' then eids[#eids + 1] = e end
    end
    if #eids == 0 then return false end
    local why, waiting
    if _nat.OfferScanNames == nil then why = 'NCN_OfferScanNames not registered -- old DLL?'
    else
        local okE, js = pcall(json.encode, eids)
        if not okE then why = 'could not encode the eids: ' .. tostring(js)
        else
            local ok, w = pcall(_nat.OfferScanNames, js)
            if ok then waiting = w == true else why = 'call threw: ' .. tostring(w) end
        end
    end
    if why and not _offerSaid then
        _offerSaid = true
        print('[NCN][names] OfferAll could not offer (' .. why .. ') -- turns do not wait for the namer. Said once.')
    end
    return waiting == true
end

-- How long a turn waits for the engine to name its bodies: the name lands within 0.1s (research §0).
local NAME_WAIT_S = 0.1

--- WhenNamed(bodies, fn) -> fn's results when it ran now; nothing when deferred. Runs `fn` once every body
--- has a name verdict, else after NAME_WAIT_S regardless (game-assigned-names.md §5.2).
function NCN.WhenNamed(bodies, fn)
    if not NCN.OfferAll(bodies) then return fn() end
    -- The deferred fn holds the caller's handles, and Cron runs through a load: a new world drops it.
    local Bodies = require('identity/Bodies')
    local epoch  = Bodies.Epoch()
    require('lib/Cron').After(NAME_WAIT_S, function()
        if Bodies.Epoch() ~= epoch then
            print('[NCN][names] a turn waiting on the namer was dropped -- the world changed under it')
            return
        end
        fn()
    end)
end

--- TurnName(ctx, target, npcId) -> the name a turn starts with: the context's, else NameOf, else 'NPC'.
--- npcId is the one the caller already derived -- never re-derive, it is not idempotent.
function NCN.TurnName(ctx, target, npcId)
    local n = ctx and ctx.target and ctx.target.name
    if type(n) == 'string' and n ~= '' then return n end
    local nm, src = NCN.NameOf(npcId, target)
    if nm ~= '' then
        if src == 'label' then
            print('[NCN][names] turn speaker fell back to the record label: "' .. nm
                  .. '" (npcId=' .. tostring(npcId) .. ') -- it is shared by hundreds of bodies')
        end
        return nm
    end
    return 'NPC'
end

--- CaptionName(body, callName, snapshot, npcId) -> what to caption a turn's speaker as, asked now: they can
--- introduce themself during the very turn being captioned. A caller's contact name wins.
function NCN.CaptionName(body, callName, snapshot, npcId)
    if type(callName) == 'string' and callName ~= '' then return callName end
    if type(snapshot) ~= 'string' then snapshot = '' end
    if IsDefined(body) then
        local pub = NCN.PublicName(npcId, body)
        if pub ~= 'someone' then return pub end
    end
    return snapshot ~= '' and snapshot or 'NPC'
end

--- CountNames() -> number, or -1 when it cannot be asked.
function NCN.CountNames()
    if _nat.CountNames == nil then return -1 end
    local ok, n = pcall(_nat.CountNames)
    return (ok and type(n) == 'number') and n or -1
end

--- CountKnownNpcs() -> number. The native side's size, so the write-through is a number rather than
--- something to take on trust: a mirror that quietly stopped writing looks fine until it is counted.
function NCN.CountKnownNpcs()
    if _nat.CountKnownNpcs == nil then return -1 end
    local ok, n = pcall(_nat.CountKnownNpcs)
    return (ok and type(n) == 'number') and n or -1
end

-- PersistedNpcs() -> array of rows. The rehydrate list: who does THIS save say V is carrying?
function NCN.PersistedNpcs()
    if _nat.PersistedNpcs == nil then return {} end
    local ok, raw = pcall(_nat.PersistedNpcs)
    if not ok or type(raw) ~= 'string' or raw == '' then return {} end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or {}
end

-- ---- the carried rows, held in the DLL (carried-to-native.md §5b C1) ------------------------------
-- Each read returns (value, known). A missing native is said once and answers "not carried".
local _carriedSaid = {}
local function carriedNative(name)
    if _nat[name] ~= nil then return true end
    if not _carriedSaid[name] then
        _carriedSaid[name] = true
        print('[NightCityNet] NCN_' .. name .. ' is MISSING -- old DLL; nobody reads as carried until a full restart. (said once)')
    end
    return false
end

--- ReadCarriedKind(npcId) -> '' | 'kept' | 'promoted', known.
function NCN.ReadCarriedKind(npcId)
    if type(npcId) ~= 'string' or npcId == '' then return '', true end
    if not carriedNative('ReadCarriedKind') then return '', false end
    local ok, kind = pcall(_nat.ReadCarriedKind, npcId)
    if not ok then print('[NCN][carried] ReadCarriedKind threw -- ' .. tostring(kind)); return '', false end
    if kind == '?' then return '', false end   -- the store is not up: could not ask
    return type(kind) == 'string' and kind or '', true
end

--- ReadCarriedRow(npcId) -> row table | nil, known. The row as the store holds it, plus
--- `followingNow` (this session's intent, else the row's) and `seatUsed`.
function NCN.ReadCarriedRow(npcId)
    if type(npcId) ~= 'string' or npcId == '' then return nil, true end
    if not carriedNative('ReadCarriedRow') then return nil, false end
    local ok, raw = pcall(_nat.ReadCarriedRow, npcId)
    if not ok or type(raw) ~= 'string' then print('[NCN][carried] ReadCarriedRow failed -- ' .. tostring(raw)); return nil, false end
    if raw == 'null' then return nil, true end
    if raw == '' then return nil, false end   -- the store is not up: could not ask
    local okd, row = pcall(json.decode, raw)
    if not okd or type(row) ~= 'table' then print('[NCN][carried] a carried row did not parse'); return nil, false end
    return row, true
end

--- ReadCarriedList() -> array of rows, known.
function NCN.ReadCarriedList()
    if not carriedNative('ReadCarriedList') then return {}, false end
    local ok, raw = pcall(_nat.ReadCarriedList)
    if not ok or type(raw) ~= 'string' then print('[NCN][carried] ReadCarriedList failed -- ' .. tostring(raw)); return {}, false end
    if raw == '' then return {}, false end   -- the store is not up: could not ask
    local okd, list = pcall(json.decode, raw)
    if not okd or type(list) ~= 'table' then print('[NCN][carried] the carried list did not parse'); return {}, false end
    return list, true
end

--- WriteCarriedFollow(npcId, follow) -> bool.
function NCN.WriteCarriedFollow(npcId, follow)
    if not carriedNative('WriteCarriedFollow') then return false end
    local ok, done = pcall(_nat.WriteCarriedFollow, npcId, follow == true)
    return ok and done == true
end

--- KeepSummoned(npcId, spec, follow) -> kept, why. A cast summon filed so a save remembers them;
--- refuses a carried row, re-carries a released one. spec = { record, appearance?, displayName? }.
function NCN.KeepSummoned(npcId, spec, follow)
    if type(npcId) ~= 'string' or npcId == '' then return false, 'no npcId' end
    if type(spec) ~= 'table' or type(spec.record) ~= 'string' or spec.record == '' then return false, 'no record' end
    if not carriedNative('KeepSummoned') then return false, 'the KeepSummoned native is missing' end
    local ok, why = pcall(_nat.KeepSummoned, npcId, spec.record, spec.appearance or '', spec.displayName or '',
                          follow ~= false)
    if not ok or type(why) ~= 'string' then return false, 'KeepSummoned threw -- ' .. tostring(why) end
    return why == '', why ~= '' and why or nil
end

--- WriteCarriedSeatUsed(npcId, used) -> bool.
function NCN.WriteCarriedSeatUsed(npcId, used)
    if not carriedNative('WriteCarriedSeatUsed') then return false end
    local ok, done = pcall(_nat.WriteCarriedSeatUsed, npcId, used == true)
    return ok and done == true
end

-- ---- the people V carries, decided in the DLL (carried-to-native.md §5b C5; was identity/Carried.lua) --
-- -> table | nil, known. '' from the DLL is "the store is not up": could not ask.
local function carriedJson(name, ...)
    if not carriedNative(name) then return nil, false end
    local ok, raw = pcall(_nat[name], ...)
    if not ok or type(raw) ~= 'string' then print('[NCN][carried] ' .. name .. ' failed -- ' .. tostring(raw)); return nil, false end
    if raw == '' then return nil, false end
    if raw == 'null' then return nil, true end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then print('[NCN][carried] ' .. name .. ' answered unreadable JSON'); return nil, false end
    return t, true
end

local function lowerId(npcId) return (type(npcId) == 'string' and npcId ~= '') and npcId:lower() or nil end

--- IsCarried / IsKept / IsPromoted(npcId) -> answer, known (absent is not false).
function NCN.IsCarried(npcId)  local k, known = NCN.ReadCarriedKind(lowerId(npcId)); return k ~= '', known end
function NCN.IsKept(npcId)     local k, known = NCN.ReadCarriedKind(lowerId(npcId)); return k == 'kept', known end
function NCN.IsPromoted(npcId) local k, known = NCN.ReadCarriedKind(lowerId(npcId)); return k == 'promoted', known end

--- CarriedPerson(npcId) -> row | nil, known. The row as the body work reads it: `pos` only when placed,
--- `rot` only when not identity, `ride` ({seat}) only with V, `followingNow`, `seatUsed`.
function NCN.CarriedPerson(npcId)
    local id = lowerId(npcId)
    if not id then return nil, true end
    return carriedJson('ReadCarriedPerson', id)
end

--- CarriedPeople() -> rows (sorted by npcId), known.
function NCN.CarriedPeople()
    local t, known = carriedJson('ReadCarriedPeople')
    return t or {}, known
end

--- KeptRecipe(npcId) -> { record, appearance, bodyState } | nil, known. A kept cast member's shipped record.
function NCN.KeptRecipe(npcId)
    local id = lowerId(npcId)
    if not id then return nil, true end
    return carriedJson('ReadKeptRecipe', id)
end

--- PlanCarriedRespawn(npcId, opts) -> plan | nil, why. opts { fromLoad, nearV, byPlayer }. The plan:
--- { ok, why, recipe?, follow, rode, seat, at? {x,y,z,rot?}, distance }.
function NCN.PlanCarriedRespawn(npcId, opts)
    local id = lowerId(npcId)
    if not id then return nil, 'no npcId' end
    local okJ, blob = pcall(json.encode, type(opts) == 'table' and opts or {})
    if not okJ then return nil, 'the options would not encode' end
    local plan, known = carriedJson('PlanCarriedRespawn', id, blob)
    if not plan then return nil, known and 'no plan' or 'the DLL could not be asked' end
    return plan
end

--- BindCopy(npcId, eid, spawned) -> bound, originEid ('' for none). Not carried and not ours: false.
--- nil = the DLL could not be asked, which is not a refusal.
function NCN.BindCopy(npcId, eid, spawned)
    local id = lowerId(npcId)
    if not id then return false, '' end
    if not carriedNative('BindCopy') then return nil, '' end
    local ok, raw = pcall(_nat.BindCopy, id, eidMod().Norm(eid or ''), spawned == true)
    if not ok or type(raw) ~= 'string' then print('[NCN][carried] BindCopy threw -- ' .. tostring(raw)); return nil, '' end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then print('[NCN][carried] BindCopy answered unreadable JSON'); return nil, '' end
    return t.ok == true, type(t.origin) == 'string' and t.origin or ''
end

--- BindOrigin(npcId) -> the vacated spot's eid, or nil.
function NCN.BindOrigin(npcId)
    local id = lowerId(npcId)
    if not id or not carriedNative('BindOrigin') then return nil end
    local ok, eid = pcall(_nat.BindOrigin, id)
    if not ok then print('[NCN][carried] BindOrigin threw -- ' .. tostring(eid)); return nil end
    return (type(eid) == 'string' and eid ~= '') and eid or nil
end

--- RehydrateCarried() -> { origins = {{npcId, eid}}, queued, waits, gaveUp } | nil. A load, decided natively;
--- the rebuilds, holds and give-ups follow as `carried` events.
function NCN.RehydrateCarried()
    local t = carriedJson('RehydrateCarried')
    return t
end

--- ArmRehydrate() -> {ran, why?} | nil. A load's rehydrate: now if V is placed, else once they are (the DLL
--- looks every 0.5 s and gives up loudly after 30 s).
function NCN.ArmRehydrate()
    local t = carriedJson('ArmRehydrate')
    return t
end

--- StopCarrying(npcId, why) -> bool. Not rebuilt after a load; the body keeps its binding.
function NCN.StopCarrying(npcId, why)
    local id = lowerId(npcId)
    if not id or not carriedNative('StopCarrying') then return false end
    local ok, done = pcall(_nat.StopCarrying, id, tostring(why or ''))
    if not ok then print('[NCN][carried] StopCarrying threw -- ' .. tostring(done)); return false end
    return done == true
end

--- ReleaseCarried(npcId, opts) -> acted, known. Stop carrying them (was Rebuild.Release): their copy unsummoned
--- unless opts.bodyGone, the row, the bindings, the journey and the locator's fix let go. known = false: not asked.
function NCN.ReleaseCarried(npcId, opts)
    local id = lowerId(npcId)
    if not id then return false, true end
    if not carriedNative('WriteReleaseCarried') then return false, false end
    local ok, acted = pcall(_nat.WriteReleaseCarried, id, type(opts) == 'table' and opts.bodyGone == true)
    if not ok then print('[NCN][carried] WriteReleaseCarried threw -- ' .. tostring(acted)); return false, false end
    return acted == true, true
end

-- ---- the spawn ledger (core/SpawnLedger, carried-to-native.md §5b C2a) -----------------------------
-- A missing native is said once; a claim then refuses, so nothing is spawned without a ledger.
local _spawnSaid = false
local function spawnNative(name)
    if _nat[name] ~= nil then return true end
    if not _spawnSaid then
        _spawnSaid = true
        print('[NightCityNet] NCN_' .. name .. ' is MISSING -- old DLL; nothing can be claimed or freed until a full restart. (said once)')
    end
    return false
end

local function spawnJson(name, ...)
    if not spawnNative(name) then return nil end
    local ok, raw = pcall(_nat[name], ...)
    if not ok or type(raw) ~= 'string' then print('[NCN][spawned] ' .. name .. ' failed -- ' .. tostring(raw)); return nil end
    local okd, t = pcall(json.decode, raw)
    return (okd and type(t) == 'table') and t or nil
end

-- Owners declare at require time, before the natives exist (measured 2026-10-05: every register missed them),
-- so a declaration is held here and handed to the ledger at SpawnActivate; the ledger keeps it across worlds.
local _spawnDeclared = {}

--- SpawnRegister(tag, sweep) -> true. Declared by the tag's OWNER at load; sweep = reclaim it after a crash.
function NCN.SpawnRegister(tag, sweep)
    if type(tag) ~= 'string' or tag == '' then return false end
    _spawnDeclared[tag] = sweep == true
    return true
end

--- SpawnClaim(tag) -> gen | nil, why.
function NCN.SpawnClaim(tag)
    local r = spawnJson('SpawnClaim', tag)
    if not r then return nil, 'the spawn ledger could not be asked' end
    if type(r.gen) == 'number' then return r.gen end
    return nil, tostring(r.why)
end

function NCN.SpawnStreamed(tag, gen)
    if not spawnNative('SpawnStreamed') then return false end
    local ok, done = pcall(_nat.SpawnStreamed, tag, gen)
    return ok and done == true
end

function NCN.ReadSpawnStreamed(tag)
    if not spawnNative('ReadSpawnStreamed') then return false end
    local ok, yes = pcall(_nat.ReadSpawnStreamed, tag)
    return ok and yes == true
end

--- SpawnRelease(tag, gen, after, frames) -> token | nil, why. Schedules the free; after/frames < 0 = the defaults.
function NCN.SpawnRelease(tag, gen, after, frames)
    local r = spawnJson('SpawnRelease', tag, gen, after or -1, frames or -1)
    if not r then return nil, 'the spawn ledger could not be asked' end
    if type(r.token) == 'number' then return r.token end
    return nil, tostring(r.why)
end

function NCN.SpawnDeactivate()
    if not spawnNative('SpawnDeactivate') then return false end
    local ok, done = pcall(_nat.SpawnDeactivate)
    return ok and done == true
end

--- SpawnActivate() -> how many declared tags were swept. Hands the ledger every declaration first.
function NCN.SpawnActivate()
    if not spawnNative('SpawnActivate') then return 0 end
    if spawnNative('SpawnRegister') then
        for tag, sweep in pairs(_spawnDeclared) do
            local okr, err = pcall(_nat.SpawnRegister, tag, sweep)
            if not okr then print('[NCN][spawned] SpawnRegister ' .. tag .. ' failed -- ' .. tostring(err)) end
        end
    end
    local ok, n = pcall(_nat.SpawnActivate)
    if not ok or type(n) ~= 'number' then
        print('[NCN][spawned] SpawnActivate failed -- ' .. tostring(n))
        return 0
    end
    return n
end

-- ---- the NPC copy's claim and its native release (carried-to-native.md §5b C2b) --------------------

--- CopyClaim(key) -> true | false, why. Claims `ncn_copy_<key>` before a spawn.
function NCN.CopyClaim(key)
    if not spawnNative('CopyClaim') then return false, 'the spawn ledger is missing' end
    local ok, why = pcall(_nat.CopyClaim, key)
    if not ok then return false, 'CopyClaim threw: ' .. tostring(why) end
    if why == '' then return true end
    return false, tostring(why)
end

function NCN.CopyStreamed(key)
    if not spawnNative('CopyStreamed') then return false end
    local ok, done = pcall(_nat.CopyStreamed, key)
    return ok and done == true
end

--- ReadCopyClaim(key) -> 'none' | 'ghost' | 'streamed'. 'none' too when the ledger is missing.
function NCN.ReadCopyClaim(key)
    if not spawnNative('ReadCopyClaim') then return 'none' end
    local ok, s = pcall(_nat.ReadCopyClaim, key)
    return (ok and type(s) == 'string' and s ~= '') and s or 'none'
end

--- CopyForgetClaim(key) -> bool. '' forgets every copy's claim.
function NCN.CopyForgetClaim(key)
    if not spawnNative('CopyForgetClaim') then return false end
    local ok, done = pcall(_nat.CopyForgetClaim, key or '')
    return ok and done == true
end

--- CopyReleaseLater(key, frames) -> token | nil, why. The DLL retires the body and drops the tag.
function NCN.CopyReleaseLater(key, frames)
    local r = spawnJson('CopyReleaseLater', key, (type(frames) == 'number' and frames >= 0) and frames or -1)
    if not r then return nil, 'the spawn ledger could not be asked' end
    if type(r.token) == 'number' then return r.token end
    return nil, tostring(r.why)
end

--- CopyDelete(key) -> { ok, why?, ghost?, eid, bodyKind, held } | nil. The key's body retired and its
--- tag dropped now; a never-streamed copy is forgotten in place. nil = the DLL could not be asked.
function NCN.CopyDelete(key)
    return spawnJson('CopyDelete', key)
end

--- CopySummon(spec) -> { token, eid, x, y, z, key, bound } | nil, why. Our copy of a person near V: the
--- recipe, the spawn, the pin, the want, the alias and the save row (copy-glue-native.md §2); the poll that
--- follows arrives as `copy` events.
function NCN.CopySummon(spec)
    local okJ, blob = pcall(json.encode, spec)
    if not okJ then return nil, 'the spec would not encode: ' .. tostring(blob) end
    local r = spawnJson('CopySummon', blob)
    if not r then return nil, 'the DLL could not be asked to spawn' end
    if type(r.token) == 'number' then return r end
    return nil, tostring(r.why)
end

--- CheckCopyPinned(key) -> bool. Summoned pinned: the duplicate handover leaves it alone. false = no DLL too.
function NCN.CheckCopyPinned(key)
    if type(key) ~= 'string' or key == '' or not spawnNative('CheckCopyPinned') then return false end
    local ok, pinned = pcall(_nat.CheckCopyPinned, key)
    if not ok then print('[NCN][copy] CheckCopyPinned threw -- ' .. tostring(pinned)); return false end
    return pinned == true
end

--- ReadHowKept(voiceKey, npcId) -> 'copy' | 'crowd' | ''. '' = the roster's answer stands -- also what a
--- missing DLL answers, since a guessed 'crowd' is dropped at the next fast travel.
function NCN.ReadHowKept(voiceKey, npcId)
    if not spawnNative('ReadHowKept') then return '' end
    local ok, how = pcall(_nat.ReadHowKept, tostring(voiceKey or ''), tostring(npcId or ''))
    if not ok or type(how) ~= 'string' then print('[NCN][copy] ReadHowKept failed -- ' .. tostring(how)); return '' end
    return how
end

--- CopyRemoveAll() -> unbound | nil. Every copy deleted by tag, every key unbound, pins and claims forgotten.
--- nil = not deleted (no DES at a world boundary, or no DLL): nothing was forgotten.
function NCN.CopyRemoveAll()
    if not spawnNative('CopyRemoveAll') then return nil end
    local ok, n = pcall(_nat.CopyRemoveAll)
    if not ok or type(n) ~= 'number' then print('[NCN][copy] CopyRemoveAll failed -- ' .. tostring(n)); return nil end
    return n >= 0 and n or nil
end

--- ReacquireCopies() -> found | nil. The copy registry against the engine's tag index now (fast-travel-native.md
--- §4): stale entries unbound, live copies re-aliased. nil = the engine could not be asked, never "none".
function NCN.ReacquireCopies()
    if not spawnNative('ReacquireCopies') then return nil end
    local ok, n = pcall(_nat.ReacquireCopies)
    if not ok or type(n) ~= 'number' then print('[NCN][copy] ReacquireCopies failed -- ' .. tostring(n)); return nil end
    return n >= 0 and n or nil
end

--- StartReacquireCopies() -> bool. The same census after a load, retried by the DLL's tick for 10 s.
function NCN.StartReacquireCopies()
    if not spawnNative('StartReacquireCopies') then return false end
    local ok, r = pcall(_nat.StartReacquireCopies)
    if not ok then print('[NCN][copy] StartReacquireCopies threw -- ' .. tostring(r)); return false end
    return r == true
end

local _ftMissingSaid = false
--- NoteFastTravel(started) -> bool. A fast travel's click (true) or a loading screen's end (false), for the DLL's
--- tick (fast-travel-native.md §1). false = no DLL to tell.
function NCN.NoteFastTravel(started)
    if _nat.NoteFastTravel == nil then
        if not _ftMissingSaid then
            _ftMissingSaid = true
            print('[NightCityNet] NCN_NoteFastTravel is MISSING -- old DLL; followers are not brought through a fast travel. (said once)')
        end
        return false
    end
    local ok, err = pcall(_nat.NoteFastTravel, started == true)
    if not ok then print('[NCN][ai] NoteFastTravel threw -- ' .. tostring(err)); return false end
    return true
end

-- ---- the lift ride (companion/LiftRide; lift-ride-native.md) ----------------------------------------------------

local _liftMissingSaid = false
--- NoteLiftArea(liftEid, edge) -> bool. V crossed a cabin's volume: 'enter' | 'exit' | 'detach'; liftEid '' = unread.
function NCN.NoteLiftArea(liftEid, edge)
    local missing = downMissing('NoteLiftArea')
    if missing then
        if not _liftMissingSaid then
            _liftMissingSaid = true
            print('[NightCityNet] ' .. missing .. ' -- followers do not ride the lift with V. (said once)')
        end
        return false
    end
    local ok, err = pcall(_nat.NoteLiftArea, tostring(liftEid or ''), tostring(edge or ''))
    if not ok then print('[NCN][lift] NoteLiftArea threw -- ' .. tostring(err)); return false end
    return true
end

--- ReadLiftRide() -> { enabled, inside, lift (eid string, '' = none), moving, riders = { npcId = phase } } | nil, why.
function NCN.ReadLiftRide()
    local missing = downMissing('ReadLiftRide')
    if missing then return nil, missing end
    return decodeAnswer(pcall(_nat.ReadLiftRide))
end

--- WriteLiftRide(enabled) -> bool|nil, why. The switch: off releases whoever is aboard. Returns the switch as it now is.
function NCN.WriteLiftRide(enabled)
    local missing = downMissing('WriteLiftRide')
    if missing then return nil, missing end
    local ok, on = pcall(_nat.WriteLiftRide, enabled == true)
    if not ok then return nil, 'WriteLiftRide threw -- ' .. tostring(on) end
    return on == true
end

--- WriteLiftRelease(why) -> integer|nil, why. Everyone off now; nobody re-boards until V walks into a cabin again.
function NCN.WriteLiftRelease(why)
    local missing = downMissing('WriteLiftRelease')
    if missing then return nil, missing end
    local ok, n = pcall(_nat.WriteLiftRelease, tostring(why or 'released'))
    if not ok then return nil, 'WriteLiftRelease threw -- ' .. tostring(n) end
    return tonumber(n)
end

--- MakeFollower(eid, movement) -> { ok, already?, why? } | nil, why. The follower role, the gait and
--- the attitudes, set by the DLL (carried-to-native.md §5b C3). movement '' = Sprint.
function NCN.MakeFollower(eid, movement)
    if not _nat.MakeFollower then return nil, 'NCN_MakeFollower not registered -- old DLL?' end
    local ok, raw = pcall(_nat.MakeFollower, tostring(eid), movement or '')
    if not ok or type(raw) ~= 'string' then return nil, 'MakeFollower threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'MakeFollower answered unreadable JSON' end
    return t
end

--- CopySpawnStep(token, ready, stalled) -> bool. The answer to a `copy` arrived event.
function NCN.CopySpawnStep(token, ready, stalled)
    if not spawnNative('CopySpawnStep') then return false end
    local ok, done = pcall(_nat.CopySpawnStep, token, ready == true, stalled or '')
    if not ok then print('[NCN][copy] CopySpawnStep threw -- ' .. tostring(done)); return false end
    return done == true
end

--- ReadScheduledRecord(key) -> record | nil, known. From data/npc_schedule.json, read by the DLL.
function NCN.ReadScheduledRecord(key)
    if type(key) ~= 'string' or key == '' then return nil, true end
    if not carriedNative('ReadScheduledRecord') then return nil, false end
    local ok, rec = pcall(_nat.ReadScheduledRecord, key)
    if not ok then print('[NCN][carried] ReadScheduledRecord threw -- ' .. tostring(rec)); return nil, false end
    return (type(rec) == 'string' and rec ~= '') and rec or nil, true
end

-- PersistNpcAt(npcId, pos, rot, ride) -> bool. WHERE they actually are, written at SAVE time. `ride`
-- is { seat = <slot name>, withV = bool }, or nil for somebody on foot. Whether they were following
-- and a waiter's deadline are read off the native roster, not passed (kept-with-v.md §4.3).
--
-- Narrow on purpose: it touches the placement columns, the follow flag and the seat, and nothing
-- else. The whole-row PersistNpc is the wrong tool here -- it is how a persona got blanked once, and
-- a save-time writer knows a transform and a seat, not a record or an archetype.
--
-- THE RIDE IS ALWAYS SENT, empty included -- no do-not-erase guard. Getting out of a car has to
-- clear it, and a stale seat would put somebody back into a car they left long before saving.
--
-- Returns false when there is no row: a placement is a fact about somebody already kept.
function NCN.PersistNpcAt(npcId, pos, rot, ride)
    if _nat.PersistNpcAt == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' or type(pos) ~= 'table' then return false end
    rot  = rot or {}
    ride = (type(ride) == 'table') and ride or {}
    local ok, done = pcall(_nat.PersistNpcAt, npcId,
                           tonumber(pos.x) or 0.0, tonumber(pos.y) or 0.0, tonumber(pos.z) or 0.0,
                           tonumber(rot.i) or 0.0, tonumber(rot.j) or 0.0,
                           tonumber(rot.k) or 0.0, tonumber(rot.r) or 1.0,
                           (type(ride.seat) == 'string') and ride.seat or '',
                           ride.withV == true)
    return ok and done == true
end

-- SaveCarriedPlacements() -> { filed, riding, missed } | nil. Where every carried person stands,
-- read and filed by the DLL before the save snapshot (carried-to-native.md §5b C4).
function NCN.SaveCarriedPlacements()
    if _nat.SaveCarriedPlacements == nil then return nil end
    local ok, raw = pcall(_nat.SaveCarriedPlacements)
    if not ok or type(raw) ~= 'string' then print('[NCN][carried] SaveCarriedPlacements threw -- ' .. tostring(raw)); return nil end
    local okd, t = pcall(json.decode, raw)
    return (okd and type(t) == 'table') and t or nil
end

-- ReleasePersistedNpc(npcId) -> bool. She stops travelling (dropped from the rehydrate) and keeps
-- face, name, disclosure, voice, persona and memories. The row half of NCN.ReleaseCarried.
function NCN.ReleasePersistedNpc(npcId)
    if _nat.ReleasePersistedNpc == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' then return false end
    local ok, done = pcall(_nat.ReleasePersistedNpc, npcId)
    return ok and done == true
end

-- SetNpcBodyState(npcId, stateJson) -> bool. What we HID or MASKED on top of the filed appearance,
-- as a JSON string ({under, why, comps}); '' clears it. Read it back off the row's `bodyState`.
--
-- FALSE MEANS NOBODY CARRIES THEM. The store updates and never creates, so an unpromoted body has
-- nowhere durable to put this -- the same answer SetNpcAppearance gives for the other half of a
-- look, deliberately, so both halves stick or neither does.
-- SetNpcAppearance(npcId, appearanceName) -> bool. The filed look ALONE.
--
-- NOT PersistNpc. That is a whole-row upsert and every column the caller omits is written from a
-- default -- filing an outfit through it cleared `disclosed` and the stored position, which is the
-- same trap PersistNpcAt's header names. False means nobody carries them.
function NCN.SetNpcAppearance(npcId, appearanceName)
    if _nat.SetNpcAppearance == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' then return false end
    if type(appearanceName) ~= 'string' or appearanceName == '' then return false end
    local ok, done = pcall(_nat.SetNpcAppearance, npcId, appearanceName)
    return ok and done == true
end

function NCN.SetNpcBodyState(npcId, stateJson)
    if _nat.SetNpcBodyState == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' then return false end
    local ok, done = pcall(_nat.SetNpcBodyState, npcId, tostring(stateJson or ''))
    return ok and done == true
end

-- ---------------------------------------------------------------------------------------------
-- WHAT WE HANDED SOMEBODY: npc_items, co-saved (docs/design/npc-inventory.md). A row is
-- { item = <TweakDBID path>, qty, slot = '' | 'primary' | 'secondary' | 'AttachmentSlots.*',
--   source, recipe = table|string, gameTs }. Keyed on a durable npcId, never a body.
--
-- A MISSING NATIVE IS (nil, why), NEVER AN EMPTY LIST: "they carry nothing" is a reason to hand
-- somebody a gun, and a stale DLL must not be able to say it.
-- ---------------------------------------------------------------------------------------------

-- NpcItemsList(npcId) -> rows | nil, why
function NCN.NpcItemsList(npcId)
    if not guard() then return nil, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.NpcItemsList == nil then return nil, 'NCN_NpcItemsList not registered -- DLL predates the native' end
    if type(npcId) ~= 'string' or npcId == '' then return nil, 'no npcId' end
    local ok, raw = pcall(_nat.NpcItemsList, npcId)
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'the native answered nothing' end
    local parsed
    local okJ = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then return nil, 'the reply did not parse' end
    if parsed.ok == false then return nil, tostring(parsed.error or 'the store could not be read') end
    if type(parsed.items) ~= 'table' then return nil, 'the reply did not parse' end
    return parsed.items, nil
end

-- NpcItemSet(npcId, row) -> bool, why. qty <= 0 removes the row.
function NCN.NpcItemSet(npcId, row)
    if not guard() then return false, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.NpcItemSet == nil then return false, 'NCN_NpcItemSet not registered -- DLL predates the native' end
    if type(npcId) ~= 'string' or npcId == '' then return false, 'no npcId' end
    if type(row) ~= 'table' or type(row.item) ~= 'string' or row.item == '' then return false, 'no item' end
    local okE, enc = pcall(json.encode, row)
    if not okE or type(enc) ~= 'string' then return false, 'the row would not encode' end
    local ok, done = pcall(_nat.NpcItemSet, npcId, enc)
    if not ok then return false, 'call threw: ' .. tostring(done) end
    if done ~= true then return false, 'the store refused the row' end
    return true, nil
end

-- NpcItemRemove(npcId, item, slot) -> removed, why. False with '' means there was no such row.
function NCN.NpcItemRemove(npcId, item, slot)
    if not guard() then return false, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.NpcItemRemove == nil then return false, 'NCN_NpcItemRemove not registered -- DLL predates the native' end
    if type(npcId) ~= 'string' or npcId == '' then return false, 'no npcId' end
    if type(item) ~= 'string' or item == '' then return false, 'no item' end
    local ok, done = pcall(_nat.NpcItemRemove, npcId, item, tostring(slot or ''))
    if not ok then return false, 'call threw: ' .. tostring(done) end
    return done == true, ''
end

-- NpcItemsClear(npcId) -> n | nil, why
function NCN.NpcItemsClear(npcId)
    if not guard() then return nil, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.NpcItemsClear == nil then return nil, 'NCN_NpcItemsClear not registered -- DLL predates the native' end
    if type(npcId) ~= 'string' or npcId == '' then return nil, 'no npcId' end
    local ok, n = pcall(_nat.NpcItemsClear, npcId)
    if not ok then return nil, 'call threw: ' .. tostring(n) end
    return tonumber(n) or 0, nil
end

-- ---------------------------------------------------------------------------------------------
-- NPC EDDIES (docs/design/npc-money.md). A balance keyed on npcId, not an item in a body. Routing by
-- subject, V included, is the WALLETS block below. `durable` rides on every answer because a row survives the
-- save and a session balance does not, and the caller must not have to guess which it got.
-- ---------------------------------------------------------------------------------------------

-- NpcMoneyGet(npcId) -> eddies, durable | nil, why. UNREADABLE IS NOT BROKE: a nil first return is
-- the store not answering, which a caller must not print as "they have nothing".
function NCN.NpcMoneyGet(npcId)
    if not guard() then return nil, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.NpcMoneyGet == nil then return nil, 'NCN_NpcMoneyGet not registered -- DLL predates the native' end
    if type(npcId) ~= 'string' or npcId == '' then return nil, 'no npcId' end
    local ok, raw = pcall(_nat.NpcMoneyGet, npcId)
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'the native answered nothing' end
    local parsed
    local okJ = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then return nil, 'the reply did not parse' end
    if parsed.ok == false then return nil, tostring(parsed.error or 'the store could not be read') end
    return tonumber(parsed.eddies) or 0, parsed.durable == true
end

-- NpcMoneySet(npcId, eddies) -> bool, why. A negative is refused by the store.
function NCN.NpcMoneySet(npcId, eddies)
    if not guard() then return false, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.NpcMoneySet == nil then return false, 'NCN_NpcMoneySet not registered -- DLL predates the native' end
    if type(npcId) ~= 'string' or npcId == '' then return false, 'no npcId' end
    local n = math.floor(tonumber(eddies) or -1)
    if n < 0 then return false, 'a balance cannot be negative' end
    local ok, done = pcall(_nat.NpcMoneySet, npcId, n)
    if not ok then return false, 'call threw: ' .. tostring(done) end
    return done == true, nil
end

-- NpcMoneyAdd(npcId, delta) -> applied, balance, durable | nil, why. `applied` is WHAT MOVED: a debit
-- floors at the balance, so asking for 500 against 200 returns -200 and the memory can say so.
function NCN.NpcMoneyAdd(npcId, delta)
    if not guard() then return nil, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.NpcMoneyAdd == nil then return nil, 'NCN_NpcMoneyAdd not registered -- DLL predates the native' end
    if type(npcId) ~= 'string' or npcId == '' then return nil, 'no npcId' end
    local d = math.floor(tonumber(delta) or 0)
    if d == 0 then return 0, nil, nil end
    local ok, raw = pcall(_nat.NpcMoneyAdd, npcId, d)
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'the native answered nothing' end
    local parsed
    local okJ = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then return nil, 'the reply did not parse' end
    if parsed.ok == false then return nil, tostring(parsed.error or 'the store could not be written') end
    return tonumber(parsed.applied) or 0, tonumber(parsed.eddies) or 0, parsed.durable == true
end

-- ---------------------------------------------------------------------------------------------
-- ENGAGEMENTS (docs/design/engagement.md). V bought somebody's time. The term is the native's
-- decision off paid-vs-rate; `nowGts` is the game clock, which the store does not carry.
-- ---------------------------------------------------------------------------------------------

-- The JSON answer, or nil and why. `pcall(_nat.X, ...)` stays LITERAL in each wrapper below: that is
-- the shape tools/check_native_arity.py counts, and a helper taking `...` would hide the count.
local function engagementReply(ok, raw)
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'the native answered nothing' end
    local parsed
    local okJ = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then return nil, 'the reply did not parse' end
    if parsed.ok == false then return nil, tostring(parsed.error or 'the store refused') end
    return parsed, nil
end

-- OpenEngagement(npcId, name, trade, paid, rateHour, rateNight, nowGts) -> row | nil, why.
-- row.outcome: opened | extra | tip | not_hireable. `paid` is WHAT MOVED.
function NCN.OpenEngagement(npcId, name, trade, paid, rateHour, rateNight, nowGts)
    if not guard() then return nil, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.OpenEngagement == nil then return nil, 'NCN_OpenEngagement not registered -- DLL predates the native' end
    if type(npcId) ~= 'string' or npcId == '' then return nil, 'no npcId' end
    local ok, raw = pcall(_nat.OpenEngagement, npcId, tostring(name or ''), tostring(trade or ''),
                          math.floor(tonumber(paid) or 0), math.floor(tonumber(rateHour) or 0),
                          math.floor(tonumber(rateNight) or 0), math.floor(tonumber(nowGts) or 0))
    return engagementReply(ok, raw)
end

-- ReadEngagement(npcId, nowGts, peek) -> row | nil, why. row.live; on the turn the clock runs out,
-- row.expired == true and row.line is the memory to record -- once, unless `peek` (a preview).
function NCN.ReadEngagement(npcId, nowGts, peek)
    if not guard() then return nil, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.ReadEngagement == nil then return nil, 'NCN_ReadEngagement not registered -- DLL predates the native' end
    if type(npcId) ~= 'string' or npcId == '' then return nil, 'no npcId' end
    local ok, raw = pcall(_nat.ReadEngagement, npcId, math.floor(tonumber(nowGts) or 0), peek == true)
    return engagementReply(ok, raw)
end

-- CloseEngagement(npcId, reason, refunded, nowGts) -> row | nil, why. row.closed, row.line.
function NCN.CloseEngagement(npcId, reason, refunded, nowGts)
    if not guard() then return nil, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.CloseEngagement == nil then return nil, 'NCN_CloseEngagement not registered -- DLL predates the native' end
    if type(npcId) ~= 'string' or npcId == '' then return nil, 'no npcId' end
    local ok, raw = pcall(_nat.CloseEngagement, npcId, tostring(reason or ''),
                          math.floor(tonumber(refunded) or 0), math.floor(tonumber(nowGts) or 0))
    return engagementReply(ok, raw)
end

-- SweepEngagements(nowGts) -> closed | nil, why. After a load: every live row on a crowd id ends as
-- `lost`; a kept NPC's row survives. Lifecycle.OnActivate (after the restore) is the one caller.
function NCN.SweepEngagements(nowGts)
    if not guard() then return nil, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.SweepEngagements == nil then return nil, 'NCN_SweepEngagements not registered -- DLL predates the native' end
    local ok, n = pcall(_nat.SweepEngagements, math.floor(tonumber(nowGts) or 0))
    if not ok then return nil, 'call threw: ' .. tostring(n) end
    return tonumber(n) or 0, nil
end

-- NpcMoneyClear(npcId) -> bool, why. Debug and teardown: releasing somebody does NOT call this.
function NCN.NpcMoneyClear(npcId)
    if not guard() then return false, 'natives not resolved (DLL missing or not loaded yet)' end
    if _nat.NpcMoneyClear == nil then return false, 'NCN_NpcMoneyClear not registered -- DLL predates the native' end
    if type(npcId) ~= 'string' or npcId == '' then return false, 'no npcId' end
    local ok, done = pcall(_nat.NpcMoneyClear, npcId)
    if not ok then return false, 'call threw: ' .. tostring(done) end
    return done == true, nil
end

-- ---- WALLETS (npc-money.md §11; was cet/npc/Money.lua). A nil body with no id is V. ------------------------

-- The eid a wallet call names, '' for no body (V). A body whose id will not read is refused, never sent
-- as '' -- that would charge V for somebody we could not name.
local function moneyEid(body, npcId)
    if not IsDefined(body) then return '' end
    local eid = eidMod().Of(body)
    if eid then return eid end
    if type(npcId) == 'string' and npcId ~= '' then return '' end
    return nil, 'the body would not name itself, and no npcId was passed'
end

local function writeMoney(op, fromBody, fromId, toBody, toId, amount)
    local t, why
    local fromEid, fWhy = moneyEid(fromBody, fromId)
    local toEid, tWhy = moneyEid(toBody, toId)
    if not guard() or _nat.WriteMoney == nil then
        why = 'NCN_WriteMoney not registered -- old DLL?'
    elseif not fromEid or not toEid then
        why = fWhy or tWhy
    else
        local ok, raw = pcall(_nat.WriteMoney, op, fromEid, tostring(fromId or ''), toEid, tostring(toId or ''),
                              math.floor(tonumber(amount) or 0))
        local okd
        if ok and type(raw) == 'string' and raw ~= '' then okd, t = pcall(json.decode, raw) end
        if not okd or type(t) ~= 'table' then t, why = nil, 'NCN_WriteMoney failed: ' .. tostring(raw)
        elseif t.ok ~= true then why = t.why end
    end
    if why and why ~= '' then print(('[NCN][money] %s: %s'):format(op, tostring(why))) end
    return t
end

--- GetMoney(body, npcId) -> eddies, known. `known` false is "could not ask", never broke.
function NCN.GetMoney(body, npcId)
    local eid, why = moneyEid(body, npcId)
    if not eid then print('[NCN][money] read: ' .. why); return 0, false end
    if not guard() or _nat.ReadMoney == nil then return 0, false end
    local ok, raw = pcall(_nat.ReadMoney, eid, tostring(npcId or ''))
    if not ok or type(raw) ~= 'string' or raw == '' then print('[NCN][money] read failed: ' .. tostring(raw)); return 0, false end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then print('[NCN][money] read answered unreadable JSON'); return 0, false end
    return tonumber(t.eddies) or 0, t.known == true
end

--- AddMoney(body, amount, npcId) -> ok. Crediting V raises the game's own `+€$` popup.
function NCN.AddMoney(body, amount, npcId)
    local t = writeMoney('add', nil, nil, body, npcId, amount)
    return t ~= nil and t.ok == true
end

--- RemoveMoney(body, amount, npcId) -> moved. Never more than held; V only through V's body.
function NCN.RemoveMoney(body, amount, npcId)
    local t = writeMoney('remove', body, npcId, nil, nil, amount)
    return t and tonumber(t.moved) or 0
end

--- TransferMoney(fromBody, toBody, amount, fromId, toId) -> moved. Conserving; a failed credit is refunded.
function NCN.TransferMoney(fromBody, toBody, amount, fromId, toId)
    local t = writeMoney('transfer', fromBody, fromId, toBody, toId, amount)
    return t and tonumber(t.moved) or 0
end

--- GiveMoneyToPlayer(amount, fromBody, fromId) -> ok. V always gets `amount`; the source pays what it holds.
function NCN.GiveMoneyToPlayer(amount, fromBody, fromId)
    local t = writeMoney('toPlayer', fromBody, fromId, nil, nil, amount)
    return t ~= nil and t.ok == true
end

--- GiveMoneyToNpc(body, amount, mint, npcId) -> moved. V pays, capped by V's wallet; `mint` charges nobody.
--- 0 is truthy in Lua: test `> 0`.
function NCN.GiveMoneyToNpc(body, amount, mint, npcId)
    local t = writeMoney(mint and 'mintToNpc' or 'toNpc', nil, nil, body, npcId, amount)
    return t and tonumber(t.moved) or 0
end

-- ---------------------------------------------------------------------------------------------
-- SYNTHESISED PERSONAS (PersonaForge). The DLL reads the body and generates and stores the sheet.
-- The turn does not come through here: Brain layers the persona onto the loaded profile itself.
-- ---------------------------------------------------------------------------------------------

-- PersonaReset(). Session boundary: drop the forge's per-save cache. Called next to NCN.ForgetNames
-- and the body registry's reset -- without it, loading a save from before V met somebody still resolves their sheet.
function NCN.PersonaReset()
    if _nat.PersonaReset == nil then return false end
    return pcall(_nat.PersonaReset) == true
end

-- ForgetPersistedNpc(npcId) -> bool. The whole row: face, name, voice, persona. Memories are separate
-- and survive, so re-promoting this id pours her history into a stranger. Debug wipe only.
function NCN.ForgetPersistedNpc(npcId)
    if _nat.ForgetPersistedNpc == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' then return false end
    local ok, gone = pcall(_nat.ForgetPersistedNpc, npcId)
    return ok and gone == true
end

-- ---------------------------------------------------------------------------------------------
-- THE PARTY ROSTER (native/src/companion/Party.h). WHO IS WITH V, in one place.
--
-- The store is native because Brain reads it on a WORKER thread and because it has to survive
-- AIControl.Dispose, which runs during a fast-travel loading screen. Everything here is
-- marshalling; the rules live in Party.h. cet/npc/Party.lua is what the rest of the mod calls -- these
-- wrappers exist so nothing outside touches a raw native, same as every other domain above.
--
-- bodyEid crosses as a STRING in both directions: a u64 EntityID does not survive a Lua double.
-- ---------------------------------------------------------------------------------------------

-- PartyAdd(npcId, name, how, bodyEid, gameTime) -> bool. TRUE means this is a NEW member, so the
-- caller can announce a join exactly once -- MakeFollower is re-sent by the upkeep tick and by the
-- fast-travel recovery, and neither is a new arrival.
function NCN.PartyAdd(npcId, name, how, bodyEid, gameTime)
    if _nat.PartyAdd == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' then return false end
    local ok, isNew = pcall(_nat.PartyAdd, npcId, tostring(name or ''), tostring(how or ''),
                            tostring(bodyEid or ''), tonumber(gameTime) or 0.0)
    return ok and isNew == true
end

-- PartyRemove(npcId, why, gameTime) -> bool. V let them go. `why` reaches the log, not the prompt.
function NCN.PartyRemove(npcId, why, gameTime)
    if _nat.PartyRemove == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' then return false end
    local ok, gone = pcall(_nat.PartyRemove, npcId, tostring(why or ''), tonumber(gameTime) or gameNow())
    return ok and gone == true
end

-- PartySetStance(npcId, stance) -> bool. "follow" | "wait" | "vehicle".
function NCN.PartySetStance(npcId, stance)
    if _nat.PartySetStance == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' then return false end
    local ok, done = pcall(_nat.PartySetStance, npcId, tostring(stance or ''))
    return ok and done == true
end

-- PartySetBody(npcId, bodyEid, gameTime) -> bool. bodyEid nil/'' means THERE IS NO BODY RIGHT NOW,
-- which is a stream-out and not a dismissal -- they stay on the roster. That is the state a fast
-- travel leaves every follower in.
function NCN.PartySetBody(npcId, bodyEid, gameTime)
    if _nat.PartySetBody == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' then return false end
    local ok, done = pcall(_nat.PartySetBody, npcId, tostring(bodyEid or ''), tonumber(gameTime) or 0.0)
    return ok and done == true
end

-- PartyIs(npcId) -> bool. Identity, not body: true for a follower who is currently streamed out.
function NCN.PartyIs(npcId)
    if _nat.PartyIs == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' then return false end
    local ok, yes = pcall(_nat.PartyIs, npcId)
    return ok and yes == true
end

-- PartyCount() -> number.
function NCN.PartyCount()
    if _nat.PartyCount == nil then return 0 end
    local ok, n = pcall(_nat.PartyCount)
    return (ok and type(n) == 'number') and n or 0
end

-- PartyList() -> array of {npcId, name, how, stance, bodyEid (string), hasBody, since, lastSeen},
-- oldest member first.
-- KEPT WITH V (docs/design/kept-with-v.md). The decisions are native; these only carry them.

-- PartyFileWithV(npcId, how, record, appearance, displayName) -> said, known. `said` is "filed" or
-- "carried" when they now come back after a load, else "none: why" / "refused: why". known=false: no native.
function NCN.PartyFileWithV(npcId, how, record, appearance, displayName)
    if _nat.PartyFileWithV == nil then return nil, false end
    if type(npcId) ~= 'string' or npcId == '' then return 'refused: no npcId', true end
    local ok, said = pcall(_nat.PartyFileWithV, npcId, tostring(how or ''), tostring(record or ''),
                           tostring(appearance or ''), tostring(displayName or ''))
    if not ok then return 'refused: the native threw -- ' .. tostring(said), true end
    return tostring(said or ''), true
end

-- PartyBeginWait(npcId, tail, pos) -> { ok, until, from, inMinutes, heard, said, why } or nil (no native).
function NCN.PartyBeginWait(npcId, tail, pos)
    if _nat.PartyBeginWait == nil then return nil end
    if type(npcId) ~= 'string' or npcId == '' then return { ok = false, why = 'no npcId' } end
    pos = type(pos) == 'table' and pos or {}
    local ok, raw = pcall(_nat.PartyBeginWait, npcId, tostring(tail or ''),
                          tonumber(pos.x) or 0.0, tonumber(pos.y) or 0.0, tonumber(pos.z) or 0.0)
    if not ok or type(raw) ~= 'string' then return { ok = false, why = 'the native threw: ' .. tostring(raw) } end
    local okd, t = pcall(json.decode, raw)
    return (okd and type(t) == 'table') and t or { ok = false, why = 'unreadable answer: ' .. raw }
end

-- PartyRestoreWait(npcId, until, pos) -> bool. A load putting a filed wait back.
function NCN.PartyRestoreWait(npcId, untilT, pos)
    if _nat.PartyRestoreWait == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' or type(pos) ~= 'table' then return false end
    local ok, done = pcall(_nat.PartyRestoreWait, npcId, tonumber(untilT) or 0.0,
                           tonumber(pos.x) or 0.0, tonumber(pos.y) or 0.0, tonumber(pos.z) or 0.0)
    return ok and done == true
end

function NCN.PartyEndWait(npcId)
    if _nat.PartyEndWait == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' then return false end
    local ok, done = pcall(_nat.PartyEndWait, npcId)
    return ok and done == true
end

-- PartyWaitUntil(npcId) -> untilT, known. 0 = not waiting, < 0 = for ever. known=false: could not ask.
function NCN.PartyWaitUntil(npcId)
    if _nat.PartyWaitUntil == nil then return 0, false end
    if type(npcId) ~= 'string' or npcId == '' then return 0, true end
    local ok, t = pcall(_nat.PartyWaitUntil, npcId)
    if not ok or type(t) ~= 'number' then return 0, false end
    return t, true
end

-- PartyWaitSpot(npcId) -> { x, y, z } where they were told to wait, or nil when not waiting / no native.
function NCN.PartyWaitSpot(npcId)
    if _nat.PartyWaitSpot == nil then return nil end
    if type(npcId) ~= 'string' or npcId == '' then return nil end
    local ok, raw = pcall(_nat.PartyWaitSpot, npcId)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, t = pcall(json.decode, raw)
    return (okd and type(t) == 'table' and type(t.x) == 'number') and t or nil
end

-- PartyExpiredWaits() -> array of { npcId, name, x, y, z, from }. Each is handed out once.
function NCN.PartyExpiredWaits()
    if _nat.PartyExpiredWaits == nil then return {} end
    local ok, raw = pcall(_nat.PartyExpiredWaits)
    if not ok or type(raw) ~= 'string' or raw == '' then return {} end
    local okd, t = pcall(json.decode, raw)
    return (okd and type(t) == 'table') and t or {}
end

-- PromiseAdd(row) -> { ok, eventId, added, why }; nil with no native. docs/design/conversation-events.md §10.
-- row: { npcId, npcName, kind, by, action, time, place, target, dueGts | inSeconds, source }
function NCN.PromiseAdd(row)
    if _nat.PromiseAdd == nil then return nil end
    if type(row) ~= 'table' then return { ok = false, why = 'no row' } end
    local okE, raw = pcall(json.encode, row)
    if not okE then return { ok = false, why = 'could not encode: ' .. tostring(raw) } end
    local ok, out = pcall(_nat.PromiseAdd, raw)
    if not ok then return { ok = false, why = 'the native threw: ' .. tostring(out) } end
    local okd, t = pcall(json.decode, out or '')
    return (okd and type(t) == 'table') and t or { ok = false, why = 'unreadable reply' }
end

-- StartReachFor(npcId) -> true | false, why. The next reach tick asks this person what they want (debug).
function NCN.StartReachFor(npcId)
    if _nat.StartReachFor == nil then return false, 'NCN_StartReachFor not registered (stale DLL)' end
    local ok, why = pcall(_nat.StartReachFor, tostring(npcId or ''))
    if not ok then return false, 'the native threw: ' .. tostring(why) end
    if why ~= nil and why ~= '' then return false, why end
    return true
end

-- ReadPromises(npcId, nowGts) -> array of prompt lines (possibly empty) | nil, why.
function NCN.ReadPromises(npcId, nowGts)
    if _nat.ReadPromises == nil then return nil, 'NCN_ReadPromises not registered' end
    if type(npcId) ~= 'string' or npcId == '' then return nil, 'no npcId' end
    local ok, raw = pcall(_nat.ReadPromises, npcId, math.floor(tonumber(nowGts) or 0))
    if not ok then return nil, 'the native threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw or '')
    if not okd or type(t) ~= 'table' then return nil, 'unreadable reply' end
    if not t.ok then return nil, 'the store could not be read' end
    return type(t.lines) == 'table' and t.lines or {}
end

-- PromisesList() -> every open promise row, soonest first; nil with no native.
function NCN.PromisesList()
    if _nat.PromisesList == nil then return nil end
    local ok, raw = pcall(_nat.PromisesList)
    if not ok or type(raw) ~= 'string' then return nil end
    local okd, t = pcall(json.decode, raw)
    return (okd and type(t) == 'table') and t or nil
end

--- ApplyFollowerGodMode(body, npcId) -> ok, why. Who can die on a copy of a person (kept-with-v.md §6),
--- applied natively; the verdict and its line are the DLL's.
function NCN.ApplyFollowerGodMode(body, npcId)
    if _nat.WriteFollowerGodMode == nil then return false, 'NCN_WriteFollowerGodMode not registered -- old DLL?' end
    local eid = IsDefined(body) and eidMod().Of(body) or nil
    if not eid or type(npcId) ~= 'string' or npcId == '' then return false, 'no body or no npcId' end
    local ok, applied = pcall(_nat.WriteFollowerGodMode, eid, npcId)
    if not ok then return false, 'WriteFollowerGodMode threw: ' .. tostring(applied) end
    return applied == true, applied ~= true and 'not applied (the DLL logged why)' or nil
end

--- RegisterSpawned(body, key) -> ok, why. A body we made outside CopySpawn is real: the registry on its live
--- eid, the alias, the locator's fix (promote-native.md §5 4c).
function NCN.RegisterSpawned(body, key)
    if _nat.WriteRegisterSpawned == nil then return false, 'NCN_WriteRegisterSpawned not registered -- old DLL?' end
    local eid = IsDefined(body) and eidMod().Of(body) or nil
    if not eid or type(key) ~= 'string' or key == '' then return false, 'no body or no key' end
    local ok, done = pcall(_nat.WriteRegisterSpawned, key, eid)
    if not ok then return false, 'WriteRegisterSpawned threw: ' .. tostring(done) end
    return done == true, done ~= true and 'the DLL found no body for it' or nil
end

-- ---- eye glow and hack visuals on a body (npc-eye-vfx.md §11; was cet/npc/EyeFx.lua) ----------------------

local function bodyFxJson(name, ...)
    if _nat[name] == nil then return nil, 'NCN_' .. name .. ' not registered -- old DLL?' end
    local ok, raw = pcall(_nat[name], ...)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil, 'NCN_' .. name .. ' failed: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'NCN_' .. name .. ' answered unreadable JSON' end
    return t
end

local function bodyEid(body) return IsDefined(body) and eidMod().Of(body) or nil end

--- BodyEffect(body, name, seconds) -> ok, why. A palette effect on a body, ended by the DLL after `seconds`
--- (nil or 0: the effect's own default; < 0: a loop held until a BodyEffectStop). A re-play restarts the hold.
function NCN.BodyEffect(body, name, seconds)
    local eid = bodyEid(body)
    if not eid then return false, 'no body' end
    local t, why = bodyFxJson('WriteBodyEffect', eid, tostring(name or ''), tonumber(seconds) or 0)
    if not t then return false, why end
    return t.ok == true, t.why
end

--- BodyEffectColor(body, seconds) -> ok, name, src, why. This body's own glow colour, held `seconds`: the
--- tell an action shows (the colour says who, the length says what).
function NCN.BodyEffectColor(body, seconds)
    local eid = bodyEid(body)
    if not eid then return false, nil, nil, 'no body' end
    local t, why = bodyFxJson('WriteBodyEffectColor', eid, tonumber(seconds) or 0)
    if not t then return false, nil, nil, why end
    return t.ok == true, t.name, t.src, t.why
end

--- BodyEffectStop(body, name) -> count. Ends one effect on a body (`name`), everything on it (`name` nil), or
--- everything the DLL holds (`body` nil). Ending by body, not by name: the colour may have moved since it started.
--- `body` may be an eid string recorded earlier, for a body that may since have gone.
function NCN.BodyEffectStop(body, name)
    local eid = ''
    if type(body) == 'string' then
        -- An eid recorded earlier: the DLL keys holds on it, so a body that has gone needs no handle.
        if body == '' then return 0 end
        eid = body
    elseif body ~= nil then
        eid = bodyEid(body)
        if not eid then return 0 end
    end
    if _nat.WriteBodyEffectStop == nil then return 0 end
    local ok, n = pcall(_nat.WriteBodyEffectStop, eid, tostring(name or ''))
    if not ok then print('[NCN][eyefx] WriteBodyEffectStop threw -- ' .. tostring(n)); return 0 end
    return tonumber(n) or 0
end

--- BodyEffects() -> { effects, johnny = { {name, loop, secs, note, role}, ... }, appear, vanish, running } | nil, why.
--- Both palettes, Johnny's two transitions, and the count held.
function NCN.BodyEffects() return bodyFxJson('ReadBodyEffects') end

--- ReadBodyMeshes(body) -> { ok, comps = { {name, class, on, mesh, app, chunkMask, rig, skinnedTo, boundTo}, ... } } | nil, why.
function NCN.ReadBodyMeshes(body)
    if _nat.ReadBodyMeshes == nil then return nil, 'NCN_ReadBodyMeshes not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.ReadBodyMeshes, eidArg(body)))
end

--- WriteMark(body, spec) -> { ok, slot, bone, pos, rot, why? } | nil, why.
--- spec: { bone, at?, rot?; effect?, label? }.
function NCN.WriteMark(body, spec)
    if _nat.WriteMark == nil then return nil, 'NCN_WriteMark not registered -- old DLL?' end
    local okE, s = pcall(json.encode, spec or {})
    if not okE then return nil, 'WriteMark spec would not encode -- ' .. tostring(s) end
    return decodeAnswer(pcall(_nat.WriteMark, eidArg(body), s))
end

--- DropMark(body, slot) -> count. One mark by the slot WriteMark answered, or every one of ours on the body (slot nil).
function NCN.DropMark(body, slot)
    if _nat.DropMark == nil then return 0 end
    local ok, n = pcall(_nat.DropMark, eidArg(body), slot ~= nil and tostring(slot) or '')
    if not ok then print('[NCN][marks] DropMark threw -- ' .. tostring(n)); return 0 end
    return tonumber(n) or 0
end

--- JohnnyFx(slot) -> name | nil. The effect Johnny's 'appear' or 'vanish' plays (johnny-apparition.md).
function NCN.JohnnyFx(slot)
    if _nat.ReadJohnnyFxSlot == nil then return nil end
    local ok, name = pcall(_nat.ReadJohnnyFxSlot, tostring(slot))
    if not ok then print('[NCN][johnnyfx] ReadJohnnyFxSlot threw -- ' .. tostring(name)); return nil end
    return (type(name) == 'string' and name ~= '') and name or nil
end

--- SetJohnnyFx(slot, name) -> ok. False: not a slot, not one of his effects, or no DLL.
function NCN.SetJohnnyFx(slot, name)
    if _nat.WriteJohnnyFxSlot == nil then return false end
    local ok, done = pcall(_nat.WriteJohnnyFxSlot, tostring(slot), tostring(name or ''))
    if not ok then print('[NCN][johnnyfx] WriteJohnnyFxSlot threw -- ' .. tostring(done)); return false end
    return done == true
end

--- BodyEffectColorOf(body) -> name, src | nil, why. Which glow is this body's, and whether a profile said so.
function NCN.BodyEffectColorOf(body)
    local eid = bodyEid(body)
    if not eid then return nil, 'no body' end
    local t, why = bodyFxJson('ReadBodyEffectColor', eid)
    if not t or not t.name then return nil, why or t.why end
    return t.name, t.src
end

--- BodyEffectColorReset() -> asked. Forget whose colour is whose, so an edited profile is read again.
function NCN.BodyEffectColorReset()
    if _nat.WriteBodyEffectColorReset == nil then return false end
    local ok, done = pcall(_nat.WriteBodyEffectColorReset)
    return ok and done == true
end

--- TransitionGlitch(who, seconds) -> asked. V's transition glitch held by `who` for `seconds`; 0 lets it go.
--- A spawn's own mask is the DLL's (CopySpawn's `glitch`); this is for a delete, a car and the panel's test.
function NCN.TransitionGlitch(who, seconds)
    if _nat.WriteTransitionGlitch == nil then return false end
    local ok, done = pcall(_nat.WriteTransitionGlitch, tostring(who), tonumber(seconds) or 0)
    if not ok then print('[NCN][copy] WriteTransitionGlitch threw -- ' .. tostring(done)); return false end
    return done == true
end

--- UnsummonCopy(key) -> asked. Our copy of `key` leaves behind V's glitch (was AIControl.UnsummonCopy): unwanted,
--- silenced, its body deleted at +0.30 s unless a new spawn of the key comes first.
function NCN.UnsummonCopy(key)
    if type(key) ~= 'string' or key == '' then return false end
    if _nat.WriteUnsummonCopy == nil then
        print('[NCN][copy] ' .. key .. ': NOT unsummoned -- NCN_WriteUnsummonCopy is missing (old DLL?)')
        return false
    end
    local ok, done = pcall(_nat.WriteUnsummonCopy, key)
    if not ok then print('[NCN][copy] WriteUnsummonCopy threw -- ' .. tostring(done)); return false end
    return done == true
end

--- WriteStudioUse(use) -> asked. What the holo studio is busy with ('a holo call'), or '' when it is free.
function NCN.WriteStudioUse(use)
    if _nat.WriteStudioUse == nil then return false end
    local ok, done = pcall(_nat.WriteStudioUse, use or '')
    if not ok then print('[NCN][studio] WriteStudioUse threw -- ' .. tostring(done)); return false end
    return done == true
end

--- ReadStudioUse() -> use, known. `use` is '' when the studio is free; known = false when the DLL could not be asked.
function NCN.ReadStudioUse()
    if _nat.ReadStudioUse == nil then return '', false end
    local ok, use = pcall(_nat.ReadStudioUse)
    if not ok or type(use) ~= 'string' then return '', false end
    return use, true
end

-- THE STUDIO AND THE SHOOT ARE THE DLL'S (vision/Studio, vision/Shoot; studio-native.md §5). Each door takes and
-- answers a table; nil, why when the DLL could not be asked.
-- `tbl` nil = a read that takes no argument.
local function studioCall(short, tbl)
    guard()
    if tbl == nil then return jsonCall(short) end
    local okE, enc = pcall(json.encode, tbl)
    if not okE then return nil, short .. ': the request would not encode: ' .. tostring(enc) end
    return jsonCall(short, enc)
end

local _studioReady = {}   -- [gen] = onReady(ok, why), spent by the `studio` event
local _shootDone = {}     -- [token] = { fn = fn(ok, text, path), epoch }

-- A request's body may be a handle: the DLL takes eids.
local function withEid(t)
    local wire = {}
    for k, v in pairs(t or {}) do wire[k] = v end
    if wire.body ~= nil and type(wire.body) ~= 'string' then wire.body = eidArg(wire.body) end
    return wire
end

--- StartStudio(spec, onReady) -> {ok, gen, why} | nil, why. spec: stems | body (a handle or an eid) | lensAt, shot,
--- orbit, anim, at, yaw, room, lens, use, specs, name, lensAtProp, spacing, light. onReady(ok, why) on the `studio`
--- event for this generation; a failure may be followed by a success, a success is final.
function NCN.StartStudio(spec, onReady)
    local r, why = studioCall('StartStudio', withEid(spec))
    if r and r.ok and type(onReady) == 'function' then _studioReady[r.gen] = onReady end
    if not (r and r.ok) then print('[NCN][studio] start refused: ' .. tostring(r and r.why or why)) end
    return r, why
end
--- StudioDone(ev): the `studio` event. Readiness answers the Start that asked, never an older generation's.
function NCN.StudioDone(ev)
    if ev.kind ~= 'ready' then return end
    local here = NCN.SessionEpoch()
    if here ~= nil and ev.epoch ~= nil and here ~= tonumber(ev.epoch) then return end
    local fn = _studioReady[ev.gen]
    if ev.ok then _studioReady[ev.gen] = nil end
    if fn then
        local ok, err = pcall(fn, ev.ok == true, ev.why ~= '' and ev.why or nil)
        if not ok then print('[NCN][studio] onReady threw: ' .. tostring(err)) end
    end
end
--- ForgetStudioCalls(): a world ending -- every waiting onReady and done belonged to it. The DLL forgets on its own.
function NCN.ForgetStudioCalls()
    _studioReady, _shootDone = {}, {}
end
--- StudioSubject() -> the subject's EntityID (for FindEntityByID) | nil while nobody stands there.
function NCN.StudioSubject()
    local s = NCN.ReadStudio()
    if not s or s.subject == nil or s.subject == '0' then return nil end
    return eidMod().Raw(s.subject)
end
--- StopStudio(part) -> had. part nil = all; 'room' keeps the lens, 'lens' keeps the room.
function NCN.StopStudio(part)
    guard()
    _studioReady = {}
    if _nat.StopStudio == nil then return false end
    local ok, had = pcall(_nat.StopStudio, part or '')
    if not ok then print('[NCN][studio] StopStudio threw -- ' .. tostring(had)); return false end
    return had == true
end
--- ReadStudio() -> the record {up, busy, gen, lead, subject, shot, rig, feet, inUse, face, gazeTarget, ...} | nil, why.
function NCN.ReadStudio() return studioCall('ReadStudio') end
--- WriteStudioPresent(spec) -> {ok, why} | nil, why. spec: npc, look, gaze, emotion, emotionWeight, wear.
function NCN.WriteStudioPresent(spec) return studioCall('WriteStudioPresent', spec) end
--- ReadStudioSettled() -> {ok, why} | nil, why.
function NCN.ReadStudioSettled() return studioCall('ReadStudioSettled') end
--- WriteStudio(dials) -> each dial's answer under its key | nil, why. See NCN_WriteStudio for the dials.
function NCN.WriteStudio(dials) return studioCall('WriteStudio', dials) end
--- ReadStudioShot(spec) -> rig {x,y,z,yaw,pitch,fov,dist} | {why} | nil, why. spec: shot, feet, yaw; or phone, head.
function NCN.ReadStudioShot(spec) return studioCall('ReadStudioShot', spec) end
--- WriteLightRig(spec) -> true | false, why. spec {mode = 'rig' | 'single', ratio}: taken by the next shot's start.
function NCN.WriteLightRig(spec)
    local missing = downMissing('WriteLightRig')
    if missing then return false, missing end
    local okE, enc = pcall(json.encode, type(spec) == 'table' and spec or {})
    if not okE then return false, 'WriteLightRig: the spec would not encode: ' .. tostring(enc) end
    local ok, why = pcall(_nat.WriteLightRig, enc)
    if not ok then return false, 'WriteLightRig threw: ' .. tostring(why) end
    if why ~= '' then return false, tostring(why) end
    return true
end
--- ReadLightRig() -> {mode, ratio, studio, lamps = {{role, state, eid, on, asked, actual}}} | nil, why.
function NCN.ReadLightRig()
    local missing = downMissing('ReadLightRig')
    if missing then return nil, missing end
    return jsonCall('ReadLightRig')
end

--- StartShoot(req, done) -> token | nil, why. req.body may be a handle. done(ok, text, path) on the `shoot` event, only
--- when a token came back.
function NCN.StartShoot(req, done)
    local t, why = studioCall('StartShoot', withEid(req))
    if not t then return nil, why end
    if t.ok ~= true then return nil, tostring(t.why or 'refused') end
    if type(done) == 'function' then _shootDone[t.token] = { fn = done, epoch = NCN.SessionEpoch() } end
    return t.token
end
--- ShootDone(ev): the `shoot` event. One from a world we left is dropped with its callback.
function NCN.ShootDone(ev)
    local row = _shootDone[ev.token]
    _shootDone[ev.token] = nil
    if type(row) ~= 'table' then return end
    local here = NCN.SessionEpoch()
    if here ~= nil and ev.epoch ~= nil and here ~= tonumber(ev.epoch) then return end
    local ok, err = pcall(row.fn, ev.ok == true, ev.text or '', ev.path or '')
    if not ok then print(('[NCN][lens] shoot %s: done threw: %s'):format(tostring(ev.token), tostring(err))) end
end
--- ReadShoot() -> {busy, keepUp, w, h} | nil, why.
function NCN.ReadShoot() return studioCall('ReadShoot') end
--- WriteShoot({keepUp}) -> {keepUp} | nil, why.
function NCN.WriteShoot(t) return studioCall('WriteShoot', t) end
--- VisionRtt(cmd) -> the probe's answer line | nil, why. 'unquiesced' and 'disarm' are safe on a session boundary.
function NCN.VisionRtt(cmd)
    guard()
    if _nat.VisionRtt == nil then return nil, 'NCN_VisionRtt not registered -- old DLL?' end
    local ok, line = pcall(_nat.VisionRtt, cmd, 0, 0, 0)
    if not ok then return nil, 'NCN_VisionRtt threw: ' .. tostring(line) end
    return line
end

-- ---- somebody texts V (docs/design/sms-door.md) -------------------------------------------------

local function decodeOr(raw, fallback)
    if type(raw) ~= 'string' or raw == '' then return fallback end
    local okd, t = pcall(json.decode, raw)
    return (okd and type(t) == 'table') and t or fallback
end

-- PhonePlanText(ask) -> { ok, why, contactId, claimSlot, deliver, file }. A missing native is a refusal
-- that says so, never a plan.
function NCN.PhonePlanText(ask)
    if _nat.PhonePlanText == nil then return { ok = false, why = 'NCN_PhonePlanText missing (stale DLL)' } end
    ask = type(ask) == 'table' and ask or {}
    local ok, raw = pcall(_nat.PhonePlanText, tostring(ask.npcId or ''), tostring(ask.contactId or ''),
                          ask.claim == true, ask.reply == true, ask.photo == true, ask.file ~= false)
    if not ok then return { ok = false, why = 'the native threw: ' .. tostring(raw) } end
    return decodeOr(raw, { ok = false, why = 'unreadable plan: ' .. tostring(raw) })
end

-- PhoneRecordSent(contactId, slot, text, fromPlayer, photo, fileAs, name) -> bool. `fileAs` = whose line
-- to file the text as; '' files nothing.
function NCN.PhoneRecordSent(contactId, slot, text, fromPlayer, photo, fileAs, name)
    if _nat.PhoneRecordSent == nil then return false end
    local ok, done = pcall(_nat.PhoneRecordSent, tostring(contactId or ''), math.floor(tonumber(slot) or -1),
                           tostring(text or ''), fromPlayer == true, tostring(photo or ''),
                           tostring(fileAs or ''), tostring(name or ''))
    return ok and done == true
end

function NCN.PhoneReplyReady(contactId, text)
    if _nat.PhoneReplyReady == nil then return false end
    return (pcall(_nat.PhoneReplyReady, tostring(contactId or ''), tostring(text or '')))
end

function NCN.PhoneAbortWait(contactId)
    if _nat.PhoneAbortWait == nil then return false end
    return (pcall(_nat.PhoneAbortWait, tostring(contactId or '')))
end

-- PhoneTick(dt) -> array of { do = 'show_typing' | 'land' | 'stop_typing', contactId, text }.
function NCN.PhoneTick(dt)
    if _nat.PhoneTick == nil then return {} end
    local ok, raw = pcall(_nat.PhoneTick, tonumber(dt) or 0.0)
    return ok and decodeOr(raw, {}) or {}
end

-- PhoneReadClaims() -> claims, known. The claims whose slot this build still bakes; known=false: the store
-- could not answer (not "nobody").
function NCN.PhoneReadClaims()
    if _nat.PhoneReadClaims == nil then return {}, false end
    local ok, raw = pcall(_nat.PhoneReadClaims)
    local t = ok and decodeOr(raw, nil) or nil
    if not t then return {}, false end
    return t.claims or {}, t.ok == true
end

-- ---- V's threads in the journal (rtti/Natives_Phone.cpp, phone/Messenger; was phone/MessengerProbe.lua) ----------

-- -> string, known. known=false: the native is missing or threw -- "could not ask", never "nobody".
local function phoneStr(name, ...)
    if _nat[name] == nil then return '', false end
    local ok, s = pcall(_nat[name], ...)
    if not ok then print('[NCN][phone] ' .. name .. ' threw: ' .. tostring(s)); return '', false end
    return type(s) == 'string' and s or '', true
end

--- SendText(contactId, text, fromPlayer, fileAs, name) -> slot | nil. One bubble into that NCN thread, co-saved:
--- V's own when fromPlayer, else filed as fileAs's line ('' files nothing).
function NCN.SendText(contactId, text, fromPlayer, fileAs, name)
    if _nat.SendText == nil then return nil end
    local ok, slot = pcall(_nat.SendText, tostring(contactId or ''), tostring(text or ''), fromPlayer == true,
                           tostring(fileAs or ''), tostring(name or ''))
    if not ok then print('[NCN][phone] SendText threw: ' .. tostring(slot)); return nil end
    slot = tonumber(slot)
    return (slot and slot >= 0) and slot or nil
end

--- LandTextReply(contactId, text): the reply the wait released, as their bubble.
function NCN.LandTextReply(contactId, text)
    if _nat.LandTextReply == nil then return false end
    return (pcall(_nat.LandTextReply, tostring(contactId or ''), tostring(text or '')))
end

--- WriteTyping(contactId, on): the typing dots in that thread.
function NCN.WriteTyping(contactId, on)
    if _nat.WriteTyping == nil then return false end
    return (pcall(_nat.WriteTyping, tostring(contactId or ''), on == true))
end

--- TakePhotoLanded() -> contactId, slot, path, text | nil. One parked picture send that landed.
function NCN.TakePhotoLanded()
    local t = decodeOr(phoneStr('TakePhotoLanded'), nil)
    if not t then return nil end
    return t.contactId, tonumber(t.slot), t.path, t.text
end

--- ArmCompose(contactId) -> bool. The "Write a message..." button on that thread.
function NCN.ArmCompose(contactId)
    if _nat.ArmCompose == nil then return false end
    local ok, done = pcall(_nat.ArmCompose, tostring(contactId or ''))
    return ok and done == true
end

--- CheckTextThread(contactId) -> bool. Whether an NCN thread was baked under that contact.
function NCN.CheckTextThread(contactId)
    if _nat.CheckTextThread == nil then return false end
    local ok, done = pcall(_nat.CheckTextThread, tostring(contactId or ''))
    return ok and done == true
end

--- ClaimContact(contactId, npcId, name, avatar, callable) -> bool. A spare contact renamed for this NPC.
function NCN.ClaimContact(contactId, npcId, name, avatar, callable)
    if _nat.ClaimContact == nil then return false end
    local ok, done = pcall(_nat.ClaimContact, tostring(contactId or ''), tostring(npcId or ''), tostring(name or ''),
                           tostring(avatar or ''), callable ~= false)
    return ok and done == true
end

-- A {value, known} read -> string, known. known=false: the native, the reds or the roster could not answer.
local function phoneKnown(name, arg)
    local t = decodeOr((phoneStr(name, tostring(arg or ''))), nil)
    if not t then return '', false end
    return tostring(t.value or ''), t.known == true
end

--- ReadContactName(contactId) -> string, known. The name the phone shows; '' when none.
function NCN.ReadContactName(contactId) return phoneKnown('ReadContactName', contactId) end

--- ReadContactNpcId(contactId) -> string, known. The npcId that contact's texts are filed under; '' when none.
function NCN.ReadContactNpcId(contactId) return phoneKnown('ReadContactNpcId', contactId) end

--- ReadNpcContact(npcId) -> contactId | nil, known. The vanilla journal contact that reaches them.
function NCN.ReadNpcContact(npcId)
    local cid, known = phoneKnown('ReadNpcContact', npcId)
    return cid ~= '' and cid or nil, known
end

--- ReadClaimedContact(npcId) -> contactId | nil, known. The spare contact claimed for them.
function NCN.ReadClaimedContact(npcId)
    local cid, known = phoneKnown('ReadClaimedContact', npcId)
    return cid ~= '' and cid or nil, known
end

--- PushPhoneReach(npcId) -> bool. Tell the game master whether V's phone reaches them now.
function NCN.PushPhoneReach(npcId)
    if _nat.PushPhoneReach == nil or type(npcId) ~= 'string' or npcId == '' then return false end
    local ok, done = pcall(_nat.PushPhoneReach, npcId)
    return ok and done == true
end

--- AsleepNow(npcId) -> { asleep, wakeGts, wakeClock, known, rung }. Is this person in bed right now: the ladder
--- (dead, unreachable, with V, located near V, seen this hour) first, their sleep window last
--- (docs/design/npc-sleep-phone.md §0). Unreadable -- old DLL, no clock -- answers awake with known=false; a
--- missing native must never put somebody to bed.
function NCN.AsleepNow(npcId)
    local awake = { asleep = false, wakeGts = 0, wakeClock = '', known = false, rung = 'unreadable' }
    if _nat.AsleepNow == nil or type(npcId) ~= 'string' or npcId == '' then return awake end
    local t, why = decodeAnswer(pcall(_nat.AsleepNow, npcId))
    if type(t) ~= 'table' then
        awake.rung = 'unreadable: ' .. tostring(why)
        return awake
    end
    return { asleep = t.asleep == true, wakeGts = tonumber(t.wakeGts) or 0, wakeClock = tostring(t.wakeClock or ''),
             known = t.known == true, rung = tostring(t.rung or '') }
end

--- DeferToWake(npcId, contactId, kind, said, wakeGts) -> bool. V's text ('text', said = the words) or ring ('call')
--- reached somebody asleep: filed for their morning; the DLL's tick cues them once they are up (§4).
function NCN.DeferToWake(npcId, contactId, kind, said, wakeGts)
    if _nat.DeferToWake == nil or type(npcId) ~= 'string' or npcId == '' then return false end
    local ok, done = pcall(_nat.DeferToWake, npcId, tostring(contactId or ''), tostring(kind or 'text'),
                           tostring(said or ''), math.floor(tonumber(wakeGts) or 0))
    return ok and done == true
end

--- DeferRing(npcId, contactId, wakeGts) -> { ok, calls, woken, rings, familiarity, type, lover, why }. V rang somebody
--- asleep: filed and counted on their row; `woken` when this ring got through -- the second or third does for somebody
--- close (§3.3), `rings` says which (0 = never). ok=false = not filed (old DLL, no clock, the store refused), and
--- `why` says so: the dial goes through as awake.
function NCN.DeferRing(npcId, contactId, wakeGts)
    local none = { ok = false, calls = 0, woken = false, rings = 0, familiarity = '', type = '', lover = false, why = '' }
    if _nat.DeferRing == nil then none.why = 'NCN_DeferRing not registered -- old DLL?'; return none end
    if type(npcId) ~= 'string' or npcId == '' then none.why = 'no npcId'; return none end
    local t, why = decodeAnswer(pcall(_nat.DeferRing, npcId, tostring(contactId or ''), math.floor(tonumber(wakeGts) or 0)))
    if type(t) ~= 'table' then none.why = tostring(why); return none end
    return { ok = true, calls = tonumber(t.calls) or 0, woken = t.woken == true, rings = tonumber(t.rings) or 0,
             familiarity = tostring(t.familiarity or ''), type = tostring(t.type or ''), lover = t.lover == true, why = '' }
end

--- RestorePhone(snapId): a save loaded -- free what this process wrote, replay that save's phone.
function NCN.RestorePhone(snapId)
    if _nat.RestorePhone == nil then return false, 'NCN_RestorePhone not registered -- old DLL?' end
    local ok, err = pcall(_nat.RestorePhone, tostring(snapId or ''))
    if not ok then return false, 'RestorePhone threw: ' .. tostring(err) end
    return true
end

--- ArmPhone() -> { live, backfill } | nil, why. On activation: the roster, live ingest, the capped backfill.
function NCN.ArmPhone()
    if _nat.ArmPhone == nil then return nil, 'NCN_ArmPhone not registered -- old DLL?' end
    local t = decodeOr(phoneStr('ArmPhone'), nil)
    if not t then return nil, 'ArmPhone answered nothing readable' end
    return t
end

--- TakeComposedText() -> { contactId, text } | nil. A text V just sent that still wants an answer, once.
function NCN.TakeComposedText() return decodeOr(phoneStr('TakeComposedText'), nil) end

--- TracePhone(line, tag): one line on the phone's log, in the brain log. tag 'msg' (a text) | 'call'.
function NCN.TracePhone(line, tag)
    if _nat.TracePhone == nil then print('[NCN][phone] ' .. tostring(line)); return end
    pcall(_nat.TracePhone, tostring(line or ''), tostring(tag or 'msg'))
end

function NCN.PartyList()
    if _nat.PartyList == nil then return {} end
    local ok, raw = pcall(_nat.PartyList)
    if not ok or type(raw) ~= 'string' or raw == '' then return {} end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or {}
end

-- PartyReconcile(verdicts, gameTime) -> array of dropped npcIds. `verdicts` is {npcId = bool} for
-- the bodies Lua could actually SEE. An id left out is left alone: no body means no verdict, and a
-- follower out of scan range must not be forgotten for being out of sight.
function NCN.PartyReconcile(verdicts, gameTime)
    if _nat.PartyReconcile == nil then return {} end
    if type(verdicts) ~= 'table' then return {} end
    -- json.encode turns an EMPTY table into `[]`, which the native reads as "not an object" and
    -- therefore as an empty scan -- which is exactly right, so no special case is needed here.
    local okj, js = pcall(json.encode, verdicts)
    if not okj then return {} end
    local ok, raw = pcall(_nat.PartyReconcile, js, tonumber(gameTime) or 0.0)
    if not ok or type(raw) ~= 'string' or raw == '' then return {} end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or {}
end

-- PartyClear(). A GENUINE session boundary only -- a load or an exit to menu. NOT a teardown: a
-- teardown cannot tell a fast-travel loading screen from a real load, and clearing there is the bug
-- the old ftPending shadow copy existed to work around.
function NCN.PartyClear()
    if _nat.PartyClear == nil then return false end
    return pcall(_nat.PartyClear) == true
end

-- ---------------------------------------------------------------------------------------------
-- VITALS (native/src/combat/Vitals.h). Health, stamina, RAM, armour off any body.
--
-- READ-ONLY from here by design: the query runs on the DLL's own `Running` state and takes its
-- bodies from the party roster and the identity sweep. Lua pushes and schedules nothing.
-- NIL, never 0, when a body cannot be read -- 0 health means dead. NCN.VitalsPct is the prompt's read.
-- ---------------------------------------------------------------------------------------------

local _bodyTold = {}   -- said once per native: a stale DLL fails every write, and one line says it all
local function bodyWrite(name, ok, result)
    local why
    if _nat[name] == nil then why = name .. ' is not registered in the DLL -- old DLL?'
    elseif not ok then why = 'call threw: ' .. tostring(result)
    elseif result ~= true then why = 'native refused ' .. name end
    if not why then return true end
    if not _bodyTold[name] then
        _bodyTold[name] = true
        print('[NCN][body] ' .. name .. ' not written: ' .. why .. ' (said once)')
    end
    return false, why
end

local function eidOf(raw) return eidMod().Norm(raw) end

local function bodyRead(name, ok, raw)
    if _nat[name] == nil then return nil, false, 'NCN_' .. name .. ' not registered -- old DLL?' end
    if not ok then return nil, false, 'call threw: ' .. tostring(raw) end
    if raw == 'null' then return nil, true end
    if type(raw) ~= 'string' or raw == '' then return nil, false, 'native answered nothing' end
    local parsed, value = pcall(json.decode, raw)
    if not parsed or type(value) ~= 'table' then return nil, false, 'invalid registry JSON: ' .. tostring(value) end
    return value, true
end

--- BodyBind(npcId, eid, kind) -> ok, why. Any eid spelling (a hash, "123ULL"); the native lowercases the key.
function NCN.BodyBind(npcId, eid, kind)
    return bodyWrite('BodyBind', pcall(_nat.BodyBind, tostring(npcId or ''), eidOf(eid), tostring(kind or '')))
end
function NCN.BodyRebind(oldEid, newEid, npcId)
    return bodyWrite('BodyRebind', pcall(_nat.BodyRebind, eidOf(oldEid or ''), eidOf(newEid), tostring(npcId or '')))
end
function NCN.BodyRetire(npcId, eid, kind, body)
    if _nat.BodyRetire == nil then return nil, false, 'NCN_BodyRetire not registered -- old DLL?' end
    local ok, status = pcall(_nat.BodyRetire, npcId, eid, kind, body)
    if not ok then return nil, false, 'call threw: ' .. tostring(status) end
    if status ~= 'retiring' and status ~= 'gone' then
        return nil, false, 'native refused BodyRetire'
    end
    return status, true
end
function NCN.BodyForgetRetired(eid)
    return bodyWrite('BodyForgetRetired', pcall(_nat.BodyForgetRetired, eidOf(eid)))
end
--- kind: 'copy' | 'origin' | 'service' | nil (every kind). An unsummon drops one; Release drops all.
function NCN.BodyUnbind(npcId, kind) return bodyWrite('BodyUnbind', pcall(_nat.BodyUnbind, npcId, kind or '')) end
function NCN.BodyReset() return bodyWrite('BodyReset', pcall(_nat.BodyReset)) end
function NCN.BodyOf(npcId) return bodyRead('BodyOf', pcall(_nat.BodyOf, npcId)) end
function NCN.BodyWhose(eid) return bodyRead('BodyWhose', pcall(_nat.BodyWhose, eidOf(eid))) end
function NCN.BodyList() return bodyRead('BodyList', pcall(_nat.BodyList)) end

--- BodyOwner(eid) -> npcId, kind; nil when the body is nobody's or the registry could not be asked.
function NCN.BodyOwner(eid)
    local e = eidOf(eid)
    if e == '' then return nil, nil end
    local entry = NCN.BodyWhose(e)
    if type(entry) ~= 'table' then return nil, nil end
    return entry.npcId, entry.kind
end

-- A read that could not ask is said once: its nil must not pass silently for "nobody".
local function unread(name, known, why)
    if known or _bodyTold[name] then return end
    _bodyTold[name] = true
    print('[NCN][body] ' .. name .. ' unreadable: ' .. tostring(why) .. ' (said once)')
end

--- HeldBody(npcId) -> eid, kind, originEid, known. The body we hold for the key (copy, else service) and the
--- spot they vacated; nil for each that is not there. known false when the registry could not be asked.
function NCN.HeldBody(npcId)
    if type(npcId) ~= 'string' or npcId == '' then return nil, nil, nil, true end
    local t, known, why = bodyRead('ReadHeldBody', pcall(_nat.ReadHeldBody, npcId))
    unread('ReadHeldBody', known, why)
    if type(t) ~= 'table' then return nil, nil, nil, known == true end
    local function s(v) return (type(v) == 'string' and v ~= '') and v or nil end
    return s(t.eid), s(t.kind), s(t.origin), true
end

--- HeldKeys() -> keys, known. Every key we hold a copy or a service body for, sorted; known false when the
--- registry could not be asked, which is not "we hold nobody".
function NCN.HeldKeys()
    local t, known, why = bodyRead('ReadHeldKeys', pcall(_nat.ReadHeldKeys))
    unread('ReadHeldKeys', known, why)
    if type(t) ~= 'table' then return {}, known == true end
    return t, true
end

-- VitalsPct(npcId, pool) -> pct, known. One pool from the cache as a whole percentage. known false =
-- unreadable, no such pool, no maximum, or no DLL -- never 0, which means dead.
function NCN.VitalsPct(npcId, pool)
    if _nat.VitalsPct == nil or type(npcId) ~= 'string' or npcId == '' then return nil, false end
    local ok, raw = pcall(_nat.VitalsPct, npcId, tostring(pool or 'Health'))
    if not ok or type(raw) ~= 'string' then return nil, false end
    local okJ, t = pcall(json.decode, raw)
    if not okJ or type(t) ~= 'table' or t.known ~= true or type(t.pct) ~= 'number' then return nil, false end
    return t.pct, true
end

--- Implants(eid) -> { ok, record, chrome = {...}, rarity, archetypeTier } | nil, why
---
--- What this body is WIRED with -- docs/design/npc-chrome.md.
---
--- THE EID IS THE WHOLE INPUT. The native resolves the body and reads its record itself, because
--- Lua cannot: `GetRecordID():ToString()` is empty on this build and no packed form survives the
--- binding. `record` comes BACK so a caller can say which record answered.
---
--- `ok=false` means nothing answered. An empty `chrome` with ok=true means UNWIRED, and the caller
--- must be able to tell those apart or it will say "no cyberware" about a body it could not read.
function NCN.Implants(eid)
    if _nat.Implants == nil then return nil, 'NCN_Implants not registered -- old DLL?' end
    if type(eid) ~= 'string' or eid == '' then return nil, 'no eid' end
    local ok, raw = pcall(_nat.Implants, eid)
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'the native answered nothing' end
    local parsed
    local okJ = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then return nil, 'the reply did not parse' end
    return parsed
end

-- The crowd namer (docs/design/game-assigned-names.md).
local function scanReply(name, ok, raw)
    if _nat[name] == nil then return nil, 'NCN_' .. name .. ' not registered -- old DLL?' end
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'the native answered nothing' end
    local okJ, parsed = pcall(json.decode, raw)
    if not okJ or type(parsed) ~= 'table' then return nil, 'the reply did not parse' end
    return parsed
end

-- NoteLoadState(loaded, known) -> took. Is a game loaded (core/Session.h LoadState: the subtitle filter,
-- the weather); Lifecycle.Tick calls it on change only. Unknown stops nothing natively.
function NCN.NoteLoadState(loaded, known)
    if _nat.NoteLoadState == nil then return false end
    local state = -1
    if known == true then state = (loaded == true) and 0 or 1 end
    local ok, res = pcall(_nat.NoteLoadState, state)
    return ok and res == true
end

-- NotePaused(paused, known) -> took. Is the game paused (core/Session.h PauseState: the HUD bar's clock);
-- Lifecycle.Tick calls it on change only. Unknown counts as paused natively.
function NCN.NotePaused(paused, known)
    if _nat.NotePaused == nil then return false end
    local state = -1
    if known == true then state = (paused == true) and 1 or 0 end
    local ok, res = pcall(_nat.NotePaused, state)
    return ok and res == true
end

-- ---- what changed since the last turn (event/Signals) ----------------------------------------------------------
local _signalSaid = {}
local function signalSay(why)
    if _signalSaid[why] then return end
    _signalSaid[why] = true
    print('[NCN][signal] ' .. why .. ' (said once)')
end

--- CollectSignals(consume, npcId, isFollower) -> { {name, text, key}, ... }. Every signal with something for THIS
--- listener, spent for them when `consume`; false is a look. {} when the DLL cannot answer (said once). A turn's
--- context only looks: the turn's first NCN.PushUserText spends what the ctx's `spend` names.
function NCN.CollectSignals(consume, npcId, isFollower)
    local missing = downMissing('CollectSignals')
    if missing then signalSay('no signals: ' .. missing); return {} end
    local t, why = decodeAnswer(pcall(_nat.CollectSignals, consume == true, tostring(npcId or ''), isFollower == true))
    if not t then signalSay('collect failed: ' .. tostring(why)); return {} end
    return type(t.lines) == 'table' and t.lines or {}
end

--- ResetSignals(). A load or a fast-travel arrival: what fired is dropped and the refill is not news.
function NCN.ResetSignals()
    -- Loud: a reset that did not land tells the next NPC V "just walked in" to where the load put them.
    local missing = downMissing('ResetSignals')
    if missing then print('[NCN][signal] reset not done: ' .. missing); return false end
    local ok, err = pcall(_nat.ResetSignals)
    if not ok then print('[NCN][signal] reset threw: ' .. tostring(err)) end
    return ok
end

--- ProbeSignals(npcId) -> text. Every signal's age, who was told, its edges, and why it is quiet.
function NCN.ProbeSignals(npcId)
    local missing = downMissing('ProbeSignals')
    if missing then return 'no signal probe: ' .. missing end
    local t, why = decodeAnswer(pcall(_nat.ProbeSignals, tostring(npcId or '')))
    if not t then return 'probe failed: ' .. tostring(why) end
    return tostring(t.text)
end

-- ---- NPC-to-NPC exchanges (conversation/Exchange) --------------------------------------------------------------
-- The engine is the DLL's; turn/Reply.lua runs the beats it hands back. Every door that can start a beat answers an
-- OUTCOME {started, why, key, beat?, file?, closes}; a DLL that cannot answer is "not started", never a beat.
local function exOutcome(name, t, why)
    if not t then
        print('[NightCityNet][reply] ' .. name .. ': ' .. tostring(why))
        return { started = false, why = tostring(why), closes = {} }
    end
    t.closes = type(t.closes) == 'table' and t.closes or {}
    return t
end
local function exId(n) return (n ~= nil) and tostring(n) or '' end
local function exJson(v) return json.encode(v) end

--- OpenExchange(a, b, text) -> outcome. A speaks `text` as a stage direction to B; a/b are rows
--- {npcId, name, transport, eid, epoch, attachOk, attachWhy}.
function NCN.OpenExchange(a, b, text)
    local missing = downMissing('OpenExchange')
    if missing then return exOutcome('OpenExchange', nil, missing) end
    return exOutcome('OpenExchange', decodeAnswer(pcall(_nat.OpenExchange, exJson(a), exJson(b), tostring(text or ''))))
end

--- OpenExchangeFrom(from, to, text, groupId, sourceRequestId, method) -> outcome. `to` is a list of rows.
function NCN.OpenExchangeFrom(from, to, text, groupId, sourceRequestId, method)
    local missing = downMissing('OpenExchangeFrom')
    if missing then return exOutcome('OpenExchangeFrom', nil, missing) end
    return exOutcome('OpenExchangeFrom', decodeAnswer(pcall(_nat.OpenExchangeFrom, exJson(from), exJson(to),
        tostring(text or ''), exId(groupId), exId(sourceRequestId), tostring(method or ''))))
end

--- NoteExchangeBeat(key, serial, ok, requestId, why, stage) -> outcome. What came of the beat Lua was handed.
function NCN.NoteExchangeBeat(key, serial, ok, requestId, why, stage)
    local missing = downMissing('NoteExchangeBeat')
    if missing then return exOutcome('NoteExchangeBeat', nil, missing) end
    return exOutcome('NoteExchangeBeat', decodeAnswer(pcall(_nat.NoteExchangeBeat, tostring(key or ''), exId(serial),
        ok == true, exId(requestId), tostring(why or ''), tostring(stage or ''))))
end

--- NoteExchangeDone(requestId, toNpcId, npcId, fromGroup, fullText, candidates) -> outcome. A turn finished.
function NCN.NoteExchangeDone(requestId, toNpcId, npcId, fromGroup, fullText, candidates)
    local missing = downMissing('NoteExchangeDone')
    if missing then return exOutcome('NoteExchangeDone', nil, missing) end
    return exOutcome('NoteExchangeDone', decodeAnswer(pcall(_nat.NoteExchangeDone, exId(requestId),
        tostring(toNpcId or ''), tostring(npcId or ''), tostring(fromGroup or ''),
        (type(fullText) == 'string') and fullText or '', exJson(candidates or {}))))
end

--- NoteExchangeAction(requestId, action, toNpcId, npcId, fromGroup) -> claimed.
function NCN.NoteExchangeAction(requestId, action, toNpcId, npcId, fromGroup)
    if downMissing('NoteExchangeAction') then return false end
    local ok, r = pcall(_nat.NoteExchangeAction, exId(requestId), tostring(action or ''), tostring(toNpcId or ''),
        tostring(npcId or ''), tostring(fromGroup or ''))
    if not ok then print('[NightCityNet][reply] NoteExchangeAction threw: ' .. tostring(r)) end
    return ok and r == true
end

--- NoteExchangeAudio(npcId, requestId) -> outcome. A voice finished; the beat parked on it may run.
function NCN.NoteExchangeAudio(npcId, requestId)
    local missing = downMissing('NoteExchangeAudio')
    if missing then return exOutcome('NoteExchangeAudio', nil, missing) end
    return exOutcome('NoteExchangeAudio', decodeAnswer(pcall(_nat.NoteExchangeAudio, tostring(npcId or ''),
        exId(requestId))))
end

--- NoteExchangeSpoken(requestId, text, toNpcId). The clean spoken text of a turn aimed at somebody.
function NCN.NoteExchangeSpoken(requestId, text, toNpcId)
    if downMissing('NoteExchangeSpoken') then return false end
    local ok, err = pcall(_nat.NoteExchangeSpoken, exId(requestId), tostring(text or ''), tostring(toNpcId or ''))
    if not ok then print('[NightCityNet][reply] NoteExchangeSpoken threw: ' .. tostring(err)) end
    return ok
end

--- InterruptExchange(reason, groupId) -> outcome; started = one was stopped.
function NCN.InterruptExchange(reason, groupId)
    local missing = downMissing('InterruptExchange')
    if missing then return exOutcome('InterruptExchange', nil, missing) end
    return exOutcome('InterruptExchange', decodeAnswer(pcall(_nat.InterruptExchange, tostring(reason or ''),
        exId(groupId))))
end

--- CloseExchange(key, reason) -> outcome; started = one was open.
function NCN.CloseExchange(key, reason)
    local missing = downMissing('CloseExchange')
    if missing then return exOutcome('CloseExchange', nil, missing) end
    return exOutcome('CloseExchange', decodeAnswer(pcall(_nat.CloseExchange, tostring(key or ''),
        tostring(reason or ''))))
end

--- TickExchange(dt) -> outcome. The watchdog and the reopen guard, on the game's dt.
function NCN.TickExchange(dt)
    local missing = downMissing('TickExchange')
    if missing then return { started = false, why = missing, closes = {} } end
    return exOutcome('TickExchange', decodeAnswer(pcall(_nat.TickExchange, tonumber(dt) or 0.0)))
end

--- ClearExchanges(). A world teardown.
function NCN.ClearExchanges()
    if downMissing('ClearExchanges') then return false end
    local ok, err = pcall(_nat.ClearExchanges)
    if not ok then print('[NightCityNet][reply] ClearExchanges threw: ' .. tostring(err)) end
    return ok
end

--- WriteExchangeCap(maxBeats) -> the cap in force; 0 asks without changing it.
function NCN.WriteExchangeCap(maxBeats)
    if downMissing('WriteExchangeCap') then return nil end
    local ok, n = pcall(_nat.WriteExchangeCap, math.floor(tonumber(maxBeats) or 0))
    return ok and tonumber(n) or nil
end

--- ReadExchange(key) -> {active?, all, lastClose?} | nil. key nil = any.
function NCN.ReadExchange(key)
    if downMissing('ReadExchange') then return nil end
    return (decodeAnswer(pcall(_nat.ReadExchange, tostring(key or ''))))
end

--- CheckInExchange(npcId) -> bool.
function NCN.CheckInExchange(npcId)
    if type(npcId) ~= 'string' or npcId == '' or downMissing('CheckInExchange') then return false end
    local ok, r = pcall(_nat.CheckInExchange, npcId)
    return ok and r == true
end

--- ReadExchangeClosed(a, b) -> {key, reason, age} | nil. The pair closed under the reopen guard.
function NCN.ReadExchangeClosed(a, b)
    if downMissing('ReadExchangeClosed') then return nil end
    local t = decodeAnswer(pcall(_nat.ReadExchangeClosed, tostring(a or ''), tostring(b or '')))
    return t and t.closed or nil
end

--- ReadExchangeScope(requestId, toNpcId, npcId, fromGroup) -> key | ''. A beat's caption scope.
function NCN.ReadExchangeScope(requestId, toNpcId, npcId, fromGroup)
    if downMissing('ReadExchangeScope') then return '' end
    local ok, s = pcall(_nat.ReadExchangeScope, exId(requestId), tostring(toNpcId or ''), tostring(npcId or ''),
        tostring(fromGroup or ''))
    return (ok and type(s) == 'string') and s or ''
end

--- ReadExchangeBody(npcId) -> {eid, epoch} | nil. A body side's body, for Bodies.FromNative.
function NCN.ReadExchangeBody(npcId)
    if downMissing('ReadExchangeBody') then return nil end
    local t = decodeAnswer(pcall(_nat.ReadExchangeBody, tostring(npcId or '')))
    return (t and type(t.eid) == 'string' and t.eid ~= '') and t or nil
end

--- ReadExchangePartners(npcId, maxAgeS) -> { {id, name, method}, ... } newest first; maxAgeS nil = any age.
function NCN.ReadExchangePartners(npcId, maxAgeS)
    if downMissing('ReadExchangePartners') then return {} end
    local t = decodeAnswer(pcall(_nat.ReadExchangePartners, tostring(npcId or ''), tonumber(maxAgeS) or 1e30))
    local out = {}
    for _, p in ipairs(t and t.partners or {}) do
        out[#out + 1] = { id = p.id, name = p.name, method = (p.method ~= '') and p.method or nil }
    end
    return out
end

-- ConfigureSubtitleFilter(dedupWindow, blacklistCsv, maxTurns) -> {window, blacklistTokens, maxTurns}
-- | nil, why. An absent key falls back to the native default: 90 s, no blacklist, 15 lines.
function NCN.ConfigureSubtitleFilter(window, blacklist, maxTurns)
    if _nat.ConfigureSubtitleFilter == nil then return nil, 'native missing' end
    local ok, raw = pcall(_nat.ConfigureSubtitleFilter, (type(window) == 'number') and window or 90.0,
                          (type(blacklist) == 'string') and blacklist or '',
                          (type(maxTurns) == 'number') and math.floor(maxTurns) or 0)
    if not ok or type(raw) ~= 'string' then return nil, 'native threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, 'unreadable reply' end
    return t
end

-- ReadSceneLines() -> {seq, recorded, maxTurns, lines = {{seq, speaker, text, type, eid, done, held}},
-- counts = {kept, dup, blacklist, mutter, loading}} | nil, why. The scene window, for the debug views.
function NCN.ReadSceneLines()
    if _nat.ReadSceneLines == nil then return nil, 'NCN_ReadSceneLines not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.ReadSceneLines))
end

-- ReadScanNamer() -> {installed, queued, marked, scanning, named, declined, dropped, byPlayer,
-- unseenScan, ticks, totalUs, meanUs, maxUs, noController} | nil, why
function NCN.ReadScanNamer()
    return scanReply('ReadScanNamer', pcall(_nat.ReadScanNamer))
end

-- TaskStatus() -> table | nil, why. The AddTask drain: is the tick in, and what ran, dropped, expired,
-- threw or carried over. docs/design/game-thread-tasks.md.
function NCN.TaskStatus()
    if _nat.TaskStatus == nil then return nil, 'NCN_TaskStatus not registered -- old DLL?' end
    local ok, raw = pcall(_nat.TaskStatus)
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'the native answered nothing' end
    local parsed
    local okJ = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then return nil, 'the reply did not parse' end
    return parsed
end

-- McpCode(id) -> string | nil, why. The lua_eval snippet waiting under id; '' = none. mcp-console.md §5.
function NCN.McpCode(id)
    if _nat.McpCode == nil then return nil, 'NCN_McpCode not registered -- old DLL?' end
    local ok, code = pcall(_nat.McpCode, id)
    if not ok then return nil, 'call threw: ' .. tostring(code) end
    return code
end

-- McpReply(id, ok, text) -> bool | nil, why. false = no call is waiting under id any more.
function NCN.McpReply(id, okRun, text)
    if _nat.McpReply == nil then return nil, 'NCN_McpReply not registered -- old DLL?' end
    local ok, taken = pcall(_nat.McpReply, id, okRun, text)
    if not ok then return nil, 'call threw: ' .. tostring(taken) end
    return taken
end

-- McpSetCommands(catalogJson) -> true | nil, why. The catalog /mcp lists as tools. mcp-console.md §5c.
function NCN.McpSetCommands(catalogJson)
    if _nat.McpSetCommands == nil then return nil, 'NCN_McpSetCommands not registered -- old DLL?' end
    local ok, why = pcall(_nat.McpSetCommands, catalogJson)
    if not ok then return nil, 'call threw: ' .. tostring(why) end
    if why ~= '' then return nil, why end
    return true
end

-- TaskProbeScan() -> 'started' | 'busy' | nil, why. A worker times the nearby scan through Submit.
function NCN.TaskProbeScan()
    if _nat.TaskProbeScan == nil then return nil, 'NCN_TaskProbeScan not registered -- old DLL?' end
    local ok, said = pcall(_nat.TaskProbeScan)
    if not ok then return nil, 'call threw: ' .. tostring(said) end
    return said
end

-- TaskProbeResult() -> table | nil, why. nil with no why = no probe has answered yet.
function NCN.TaskProbeResult()
    if _nat.TaskProbeResult == nil then return nil, 'NCN_TaskProbeResult not registered -- old DLL?' end
    local ok, raw = pcall(_nat.TaskProbeResult)
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil end
    local parsed
    local okJ = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then return nil, 'the reply did not parse' end
    return parsed
end

-- TaskProbeSoak(on) -> bool | nil, why. Whether the soak is running after the call.
function NCN.TaskProbeSoak(on)
    if _nat.TaskProbeSoak == nil then return nil, 'NCN_TaskProbeSoak not registered -- old DLL?' end
    local ok, running = pcall(_nat.TaskProbeSoak, on == true)
    if not ok then return nil, 'call threw: ' .. tostring(running) end
    return running == true
end

-- ---------------------------------------------------------------------------------------------
-- WHAT THE CITY COULD KNOW ABOUT V (native/src/story/PlayerRep.h). Fame, the stat sheet, and how V
-- finishes work -- docs/design/street-cred.md and docs/design/knowing-v.md.
--
-- READ-ONLY, and for the same reason as VITALS above: the reads are RTTI, so they run on the DLL's
-- own `Running` state and Lua only asks for the row. Nothing here is pushed.
--
-- TWO RULES CROSS THIS SEAM WITH THE DATA, and both are the native's to keep:
--   * a TIER is what a prompt may see. `cred.credRaw` is the number and belongs to the trace and
--     the panel -- if you find it in a template, that is the bug.
--   * unreadable is NOT zero. `cred.known == false` carries no tier and no number; an unread stat
--     is simply ABSENT from `skills`, never present as 0.
-- ---------------------------------------------------------------------------------------------

-- PlayerRep() -> table | nil, why. The CACHE, not a read: the tick fills it every few seconds.
--   { ok, ageMs, eid?, why?,
--     cred   = { known, tier?, tierName?, credRaw? },
--     skills = { attributes = {..}, proficiencies = {..}, asked, answered, known },
--     style  = { known, axes? = {quiet={set=n, asked=m}, loud=…, sparing=…, lethal=…},
--                asked?, set? } }
-- READ AN AXIS AS set/asked, NEVER set: `asked` there is that axis's CEILING, and the ceilings are
-- wildly unequal (sparing 12, lethal 1), so a raw count compares the fact list rather than V.
-- Every askable axis is present, including ones that fired nothing -- 0/1 and 0/12 are different
-- silences. The top-level `asked` is NOT a sample size: GetFact succeeds returning 0 for a never-set
-- fact, so it is the whole list or nothing. It says the quests system answered.
-- `ok == false` still comes back as a table: "we looked and there is no V right now" is an answer.
function NCN.PlayerRep()
    if _nat.PlayerRep == nil then return nil, 'NCN_PlayerRep not registered -- old DLL?' end
    local ok, raw = pcall(_nat.PlayerRep)
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'the native answered nothing' end
    local parsed
    local okJ = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then return nil, 'the reply did not parse' end
    return parsed
end

-- PlayerRepRead() -> table | nil, why. Read NOW instead of waiting for the tick; same native query,
-- the caller only says when. GAME THREAD ONLY. Costs ~18 stat calls and one GetFact per tallied
-- fact, so this is a debug button and a cold start -- not something a turn calls every time.
function NCN.PlayerRepRead()
    if _nat.PlayerRepRead == nil then return nil, 'NCN_PlayerRepRead not registered -- old DLL?' end
    local ok, raw = pcall(_nat.PlayerRepRead)
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'the native answered nothing' end
    local parsed
    local okJ = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then return nil, 'the reply did not parse' end
    return parsed
end

-- PlayerRepStatus() -> table | nil, why. {tick, sweeps, row, styleFacts, styleVerdicts, why?}.
-- Four silences look identical from an empty row -- no tick, no player, no stats system, no quests
-- system -- and each has a different fix, so the native names which one it hit.
function NCN.PlayerRepStatus()
    if _nat.PlayerRepStatus == nil then return nil, 'NCN_PlayerRepStatus not registered -- old DLL?' end
    local ok, raw = pcall(_nat.PlayerRepStatus)
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'the native answered nothing' end
    local parsed
    local okJ = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then return nil, 'the reply did not parse' end
    return parsed
end

-- ---------------------------------------------------------------------------------------------
-- THE ROOF CHECK (native/src/rtti/Natives_Cover.cpp, docs/design/overhead-cover.md). Native casts it
-- on its own tick; these two are the debug panel's.
-- ---------------------------------------------------------------------------------------------

-- CoverProbe(eid) -> table | nil, why. Casts NOW over V and, when `eid` is given, that body; every ray
-- is in the reply and in the brain log. GAME THREAD ONLY.
function NCN.CoverProbe(eid)
    if _nat.CoverProbe == nil then return nil, 'NCN_CoverProbe not registered -- old DLL?' end
    local ok, raw = pcall(_nat.CoverProbe, tostring(eid or ''))
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'the native answered nothing' end
    local parsed
    local okJ = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then return nil, 'the reply did not parse' end
    return parsed
end

-- CoverStatus() -> table | nil, why. {tick, sweeps, rays, rows = {id = {covered, known, ...}}, why?,
--   cost = {turn|tick|probe = {casts, avgUs, maxUs, lastUs}}}.
function NCN.CoverStatus()
    if _nat.CoverStatus == nil then return nil, 'NCN_CoverStatus not registered -- old DLL?' end
    local ok, raw = pcall(_nat.CoverStatus)
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'the native answered nothing' end
    local parsed
    local okJ = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then return nil, 'the reply did not parse' end
    return parsed
end

-- ---------------------------------------------------------------------------------------------
-- THE COMBAT WATCH (native/src/rtti/Natives_Combat.cpp, combat-accounting.md §7). Driven from the
-- debug attack press; cet/debug/CombatWatch.lua is the face. Eids cross as strings both ways.
-- ---------------------------------------------------------------------------------------------

-- (ok, raw) from a pcall'd combat native -> table | nil, why. Each wrapper keeps its own literal pcall
-- so tools/check_native_arity.py can count its arguments.
local function combatReply(ok, raw)
    if not ok then return nil, 'call threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'the native answered nothing' end
    local parsed
    local okJ = pcall(function() parsed = json.decode(raw) end)
    if not okJ or type(parsed) ~= 'table' then return nil, 'the reply did not parse' end
    return parsed
end

-- PrepareCombatListeners() -> {ready, entries | already | why, skipped} | nil, why. From Lua on
-- purpose: it rebuilds the script runtime, which must not happen inside a running script.
function NCN.PrepareCombatListeners()
    if _nat.PrepareCombatListeners == nil then return nil, 'NCN_PrepareCombatListeners not registered -- old DLL?' end
    return combatReply(pcall(_nat.PrepareCombatListeners))
end

-- WatchCombat(eid) -> {enrol = added|already|full|noId, listening, why} | nil, why.
function NCN.WatchCombat(eid)
    if _nat.WatchCombat == nil then return nil, 'NCN_WatchCombat not registered -- old DLL?' end
    return combatReply(pcall(_nat.WatchCombat, tostring(eid or '')))
end

--- UnwatchCombat(eid) -> {watched, unregistered, stale, failed, npcId, watching} | nil, why.
--- ONE body out. `watched=false` with a `why` is an ordinary answer: they were not in the watch.
function NCN.UnwatchCombat(eid)
    if _nat.UnwatchCombat == nil then return nil, 'NCN_UnwatchCombat not registered -- old DLL?' end
    return combatReply(pcall(_nat.UnwatchCombat, tostring(eid or '')))
end

-- ForgetCombat() -> {forgot, unregistered, stale, failed} | nil, why.
function NCN.ForgetCombat()
    if _nat.ForgetCombat == nil then return nil, 'NCN_ForgetCombat not registered -- old DLL?' end
    return combatReply(pcall(_nat.ForgetCombat))
end

-- ReadCombatLog(sinceSeq) -> {lastSeq, dropped, events, counts, reads, v, ...} | nil, why.
function NCN.ReadCombatLog(sinceSeq)
    if _nat.ReadCombatLog == nil then return nil, 'NCN_ReadCombatLog not registered -- old DLL?' end
    return combatReply(pcall(_nat.ReadCombatLog, tostring(sinceSeq or 0)))
end

--- ReadCombatRows(npcId) -> {rows, one, watching} | nil, why. `npcId` nil/"" gives every row.
--- WHAT A PERSON DID, not what the ring holds: this outlives a fight starting, a body dying and the
--- ring wrapping. An EMPTY `rows` for one npcId means nobody watched them -- never "they did nothing".
function NCN.ReadCombatRows(npcId)
    if _nat.ReadCombatRows == nil then return nil, 'NCN_ReadCombatRows not registered -- old DLL?' end
    return combatReply(pcall(_nat.ReadCombatRows, tostring(npcId or '')))
end

-- WriteCombatTarget(ownerEid, targetEid) -> {set, readBack} | {why} | nil, why. "" clears it.
function NCN.WriteCombatTarget(ownerEid, targetEid)
    if _nat.WriteCombatTarget == nil then return nil, 'NCN_WriteCombatTarget not registered -- old DLL?' end
    return combatReply(pcall(_nat.WriteCombatTarget, tostring(ownerEid or ''), tostring(targetEid or '')))
end

-- THE ATTACK VERB'S FIGHT (npc-attack.md §5, §6), in the same file for the same watch. The DLL ends
-- it by itself; Stop is for the panel and for a Lua caller that must take it back now.

-- StartFight(attackerEid, targetEid) -> {started, steps, watch} | {why} | nil, why. From Lua only.
function NCN.StartFight(attackerEid, targetEid)
    if _nat.StartFight == nil then return nil, 'NCN_StartFight not registered -- old DLL?' end
    return combatReply(pcall(_nat.StartFight, tostring(attackerEid or ''), tostring(targetEid or '')))
end

-- StopFight() -> {reason, took, watch} | {why} | nil, why.
function NCN.StopFight()
    if _nat.StopFight == nil then return nil, 'NCN_StopFight not registered -- old DLL?' end
    return combatReply(pcall(_nat.StopFight))
end

-- ReadFight() -> {on, attacker, target, ageMs, steps, watched, last} | nil, why.
function NCN.ReadFight()
    if _nat.ReadFight == nil then return nil, 'NCN_ReadFight not registered -- old DLL?' end
    return combatReply(pcall(_nat.ReadFight))
end

-- ReadAttackGate(eid) -> {ok, why, asks} | nil, why. May this body be offered Attack here.
function NCN.ReadAttackGate(eid)
    if _nat.ReadAttackGate == nil then return nil, 'NCN_ReadAttackGate not registered -- old DLL?' end
    return combatReply(pcall(_nat.ReadAttackGate, tostring(eid or '')))
end

-- ---------------------------------------------------------------------------------------------
-- THE NPC STATE MACHINE (native/src/core/NpcState.h). What each NPC is doing, and the gate that
-- says what may be done to them. The guard is read off the body's eid and every time stamp is the
-- game clock, both natively; cet/npc/NpcState.lua keeps only the hook runner (`To`).
--
-- Payloads cross as JSON strings. One bridge call per TRANSITION (not per frame) -- SetPhase is the
-- deliberate exception, because it is what a 4Hz poll calls when a mount lands or a walk times out.
-- ---------------------------------------------------------------------------------------------

-- StateCan(npcId, mode, eid) -> ok, verdict | false, reason. The gate as a question, nothing staged.
-- Could not ask answers (true, 'ungated'): a stale DLL must not strip every verb from the prompt.
function NCN.StateCan(npcId, mode, eid)
    if type(npcId) ~= 'string' or npcId == '' then return false, 'no npcId' end
    if _nat.StateCan == nil then return true, 'ungated' end
    local ok, raw = pcall(_nat.StateCan, npcId, tostring(mode), tostring(eid or ''))
    if not ok or type(raw) ~= 'string' or raw == '' then return true, 'ungated' end
    local okd, m = pcall(json.decode, raw)
    if not (okd and type(m) == 'table') then return true, 'ungated' end
    if m.ok then return true, m.verdict end
    return false, m.reason or 'refused'
end

-- StatePrepare(npcId, mode, phase, payload, eid, nest) -> {ok, verdict, reason, exit/entryHooks}.
-- NON-MUTATING: it decides and stages. Commit is what moves the state. `nest` asks for a layer.
function NCN.StatePrepare(npcId, mode, phase, payload, eid, nest)
    if _nat.StatePrepare == nil then return { ok = false, reason = 'natives missing' } end
    local okj, js = pcall(json.encode, payload or {})
    if not okj then js = '{}' end
    local ok, raw = pcall(_nat.StatePrepare, tostring(npcId), tostring(mode),
                          tostring(phase or ''), js, tostring(eid or ''), nest == true)
    if not ok or type(raw) ~= 'string' or raw == '' then
        return { ok = false, reason = 'bridge call failed' }
    end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or { ok = false, reason = 'bad prepare json' }
end

function NCN.StateCommit(npcId, finalPhase)
    if _nat.StateCommit == nil then return false end
    local ok, done = pcall(_nat.StateCommit, tostring(npcId), tostring(finalPhase or ''))
    return ok and done == true
end

-- StateIn(npcId, mode) -> Bool | nil, why. On top of their stack right now.
function NCN.StateIn(npcId, mode)
    if _nat.ReadStateIn == nil then return nil, 'NCN_ReadStateIn not registered -- old DLL?' end
    local ok, r = pcall(_nat.ReadStateIn, tostring(npcId), tostring(mode), false)
    if not ok then return nil, tostring(r) end
    return r == true
end

-- StateStackIn(npcId, mode) -> Bool | nil, why. Anywhere in the stack: a scene stays under a talk.
function NCN.StateStackIn(npcId, mode)
    if _nat.ReadStateIn == nil then return nil, 'NCN_ReadStateIn not registered -- old DLL?' end
    local ok, r = pcall(_nat.ReadStateIn, tostring(npcId), tostring(mode), true)
    if not ok then return nil, tostring(r) end
    return r == true
end

function NCN.StateAbort(npcId, why)
    if _nat.StateAbort == nil then return false end
    local ok, done = pcall(_nat.StateAbort, tostring(npcId), tostring(why or ''))
    return ok and done == true
end

-- StatePop(npcId) -> Bool. Leave a NESTED state for the one underneath (the eat take ended, so
-- they are sitting again). FALSE = nothing underneath, so the caller should go to Idle.
function NCN.StatePop(npcId)
    if _nat.StatePop == nil then return false end
    local ok, done = pcall(_nat.StatePop, tostring(npcId))
    return ok and done == true
end

-- StateSetPhase(npcId, phase) -> Bool. A phase change inside the mode: no gate, the phase clock restarts.
function NCN.StateSetPhase(npcId, phase)
    if _nat.StateSetPhase == nil then return false end
    local ok, done = pcall(_nat.StateSetPhase, tostring(npcId), tostring(phase or ''))
    return ok and done == true
end

function NCN.StatePatch(npcId, fields)
    if _nat.StatePatch == nil then return false end
    local okj, js = pcall(json.encode, fields or {})
    if not okj then return false end
    local ok, done = pcall(_nat.StatePatch, tostring(npcId), js)
    return ok and done == true
end

-- StateGet(npcId) -> table or NIL. Nil means UNTRACKED, which is a different answer from "tracked
-- and doing nothing" -- the native returns "" for it precisely so the two stay distinguishable.
function NCN.StateGet(npcId)
    if _nat.StateGet == nil then return nil end
    local ok, raw = pcall(_nat.StateGet, tostring(npcId))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or nil
end

-- StateSummary(npcId) -> {mode, phase, since, ageS, depth, stack, lockReason?, where?, condition?}.
-- Always a table: an untracked NPC reads as Idle. `ageS` is the phase's age; `where.ageS` the observation's.
function NCN.StateSummary(npcId)
    if _nat.StateSummary == nil then return { mode = 'Idle', phase = '', since = 0 } end
    local ok, raw = pcall(_nat.StateSummary, tostring(npcId))
    if not ok or type(raw) ~= 'string' or raw == '' then
        return { mode = 'Idle', phase = '', since = 0 }
    end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or { mode = 'Idle', phase = '', since = 0 }
end

-- AddressAt(x, y, z) -> table or NIL. WHAT THIS PLACE IS CALLED: {prose, street, crossing, area,
-- district, ...}. `prose` is the ONLY field safe to put in a prompt -- the rung ordering that makes
-- an address readable (crossing > street > area > district) lives in AddressProse, and a caller
-- stitching the parts together is a second copy of a rule whose failure looks like success.
--
-- Registered natively since npc-home-and-work shipped, with no Lua wrapper until now -- so a caller
-- would have reached for Game.NCN_AddressAt directly, which is the raw-proxy call this file exists
-- to stop.
function NCN.AddressAt(x, y, z)
    if _nat.AddressAt == nil then return nil end
    local ok, raw = pcall(_nat.AddressAt, tonumber(x) or 0.0, tonumber(y) or 0.0, tonumber(z) or 0.0)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, t = pcall(json.decode, raw)
    return (okd and type(t) == 'table') and t or nil
end

--- ReadRoadHeight(x, y, refZ) -> z | nil, known, levels, why. How high the ROAD is here, from CDPR's collision
--- spheres (was world/RoadHeight.lua). refZ picks the nearest of stacked decks; known false is common, and
--- `why` is set only when the DLL could not be asked (said once in the log, since 0 data is ordinary).
local roadHeightSaid = false
local function roadHeightFailed(why)
    if not roadHeightSaid then print('[NCN][roadz] ' .. why .. ' -- no road heights this session'); roadHeightSaid = true end
    return nil, false, 0, why
end
function NCN.ReadRoadHeight(x, y, refZ)
    if type(x) ~= 'number' or type(y) ~= 'number' then return nil, false, 0 end
    if _nat.ReadRoadHeight == nil then return roadHeightFailed('NCN_ReadRoadHeight not registered -- old DLL?') end
    local hasRef = type(refZ) == 'number'
    local ok, raw = pcall(_nat.ReadRoadHeight, x, y, hasRef and refZ or 0.0, hasRef)
    if not ok or type(raw) ~= 'string' then return roadHeightFailed('ReadRoadHeight threw: ' .. tostring(raw)) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return roadHeightFailed('ReadRoadHeight answered unreadable JSON') end
    if type(t.why) == 'string' then return roadHeightFailed(t.why) end
    if t.known ~= true or type(t.z) ~= 'number' then return nil, false, 0 end
    return t.z, true, tonumber(t.levels) or 1
end

-- ---- the orbit camera over a pair V animates with (rtti/Natives_OrbitCam.cpp; was anim/AnimCamera.lua) ----------

--- StartOrbitCam(lead, follower, key, opts) -> ok, why. lead/follower: bodies or eids. The same `key` (the PAIR, not
--- the pose) keeps the shot. opts {radius, height, speed, fov, blend, hold}.
function NCN.StartOrbitCam(lead, follower, key, opts)
    local okE, enc = pcall(function() return json.encode(opts or {}) end)
    if not okE then return false, 'opts would not encode' end
    local t, why = jsonCall('StartOrbitCam', cmdEid(lead) or '', cmdEid(follower) or '', tostring(key or ''), enc)
    if t == nil then return false, why end
    return t.ok == true, tostring(t.why or '')
end

--- StopOrbitCam(why) -> stopped | nil, why. View and control back, the camera freed late. `why` reaches the log.
function NCN.StopOrbitCam(why)
    if _nat.StopOrbitCam == nil then return nil, 'NCN_StopOrbitCam not registered -- old DLL?' end
    local ok, r = pcall(_nat.StopOrbitCam, tostring(why or 'no reason given'))
    if not ok then return nil, 'StopOrbitCam threw: ' .. tostring(r) end
    return r == true
end

--- ReadOrbitCam() -> {state = 'none'|'streaming'|'up', key} | nil, why.
function NCN.ReadOrbitCam()
    return jsonCall('ReadOrbitCam')
end

--- StartClipPair(spec) -> ok, why. V's clip and an NPC's on one host at V, on one frame, under the orbit camera;
--- spec {v = {ws, clip}, npc = {eid | npcId, ws, clip}, loop = true, orbit = {radius, height, speed}}. clip-pair.md.
function NCN.StartClipPair(spec)
    local okE, enc = pcall(json.encode, spec or {})
    if not okE then return false, 'the spec would not encode: ' .. tostring(enc) end
    local t, why = jsonCall('StartClipPair', enc)
    if t == nil then return false, why end
    return t.ok == true, tostring(t.why or '')
end

--- StopClipPair() -> stopped | nil, why. Both bodies out, the camera and the host gone.
function NCN.StopClipPair()
    if _nat.StopClipPair == nil then return nil, 'NCN_StopClipPair not registered -- old DLL?' end
    local ok, r = pcall(_nat.StopClipPair)
    if not ok then return nil, 'StopClipPair threw: ' .. tostring(r) end
    return r == true
end

--- ReadClipPair() -> {state = 'idle'|'spawning'|'playing', plays} | nil, why.
function NCN.ReadClipPair()
    return jsonCall('ReadClipPair')
end

--- ReadItp() -> {known, installed, apiLevel, ready, apiAccess, sceneTpp, perspective, override, lease = {op, status,
--- why}} | nil, why. Immersive Third Person as last read (once a second); an unanswered field is absent.
--- rtti/Natives_Itp.cpp, docs/design/itp-camera-lease.md.
function NCN.ReadItp()
    return jsonCall('ReadItp')
end

-- ---- every other mod we integrate with (integration/Registry, rtti/Natives_Integrations.cpp) --------------------

--- ReadIntegrations() -> [{id, name, link, uses, owner, reported, installed?, active?, version, status, detail,
--- ageMs}] | nil, why. Also GET /api/integrations. docs/design/integrations.md.
function NCN.ReadIntegrations()
    return jsonCall('ReadIntegrations')
end

--- ReadInstallCheck() -> {checked, manifest, note, version, dllVersion, files, problems} | nil, why: did the release
--- zip land whole. Also GET /api/install. docs/design/install-check.md.
function NCN.ReadInstallCheck()
    return jsonCall('ReadInstallCheck')
end

--- WriteIntegration(id, row) -> ok. A Lua-side integration: row.name declares it (with link, uses, owner);
--- installed / active / version / status / detail report. installed nil = could not ask, never false.
function NCN.WriteIntegration(id, row)
    if _nat.WriteIntegration == nil then return false end
    local okE, enc = pcall(json.encode, row or {})
    if not okE then return false end
    local ok, r = pcall(_nat.WriteIntegration, tostring(id or ''), enc)
    if not ok then print('[NCN] WriteIntegration threw: ' .. tostring(r)) end
    return ok and r == true
end

--- WritePlayerInDevice(on) -> ok. PlayerStateMachine.IsInteractingWithDevice, set before V is mounted.
function NCN.WritePlayerInDevice(on)
    if _nat.WritePlayerInDevice == nil then return false end
    local ok, r = pcall(_nat.WritePlayerInDevice, on == true)
    if not ok then print('[NCN][cam] WritePlayerInDevice threw: ' .. tostring(r)) end
    return ok and r == true
end

-- ---- the workspot host: spawn, mounts, exits, props (rtti/Natives_AnimHost.cpp; was npc/AnimHost.lua) --------
-- A host is named by its TAG ('' = the shared one); bodies go in as entity ids.

-- A point and an optional rotation as the host natives read them: {x, y, z, rot = {i, j, k, r}}.
local function hostSpec(pos, rot, extra)
    local s = extra or {}
    local okP = pcall(function() s.x, s.y, s.z = pos.x, pos.y, pos.z end)
    if not okP or type(s.x) ~= 'number' then return nil end
    if rot ~= nil then
        local r = {}
        if pcall(function() r.i, r.j, r.k, r.r = rot.i, rot.j, rot.k, rot.r end) then s.rot = r end
    end
    local okE, enc = pcall(function() return json.encode(s) end)
    return okE and enc or nil
end

-- A {ok, why} reply -> ok, why. An absent native is not an answer.
local function hostCall(name, ...)
    local t, why = jsonCall(name, ...)
    if t == nil then return false, why end
    return t.ok == true, tostring(t.why or '')
end

local function eidList(bodies)
    local out = {}
    for i = 1, #(bodies or {}) do out[i] = eidArg(bodies[i]) end
    local ok, enc = pcall(function() return json.encode(out) end)
    return ok and enc or '[]'
end

local function strList(t)
    local ok, enc = pcall(function() return json.encode(t or {}) end)
    return ok and enc or '[]'
end

--- ReadHostTag(body) -> tag | nil. Whose host this is: ncn_anim_host_<eid>.
function NCN.ReadHostTag(body)
    local eid = eidArg(body)
    if eid == '' or _nat.ReadHostTag == nil then return nil end
    local ok, r = pcall(_nat.ReadHostTag, eid)
    return (ok and type(r) == 'string' and r ~= '') and r or nil
end

--- SpawnHost(pos, rot, opts) -> eid | nil, why. opts {tag, world, alwaysSpawned}; no tag is refused unless world.
function NCN.SpawnHost(pos, rot, opts)
    opts = opts or {}
    local spec = hostSpec(pos, rot, { world = opts.world == true, alwaysSpawned = opts.alwaysSpawned ~= false })
    if not spec then return nil, 'no position' end
    local t, why = jsonCall('SpawnHost', tostring(opts.tag or ''), spec)
    if t == nil then return nil, why end
    if t.ok ~= true then return nil, tostring(t.why or 'refused') end
    return tostring(t.eid)
end

--- ReadHostReuse(pos, rot, tag) -> eid | nil. The host standing under `tag` that serves this spot and facing.
function NCN.ReadHostReuse(pos, rot, tag)
    local spec = hostSpec(pos, rot)
    if not spec or _nat.ReadHostReuse == nil then return nil end
    local ok, r = pcall(_nat.ReadHostReuse, tostring(tag or ''), spec)
    return (ok and type(r) == 'string' and r ~= '') and r or nil
end

--- MoveHost(pos, rot, tag) -> ok. The live host moved without a rebuild (the drag preview).
function NCN.MoveHost(pos, rot, tag)
    local spec = hostSpec(pos, rot)
    if not spec or _nat.MoveHost == nil then return false end
    local ok, r = pcall(_nat.MoveHost, tostring(tag or ''), spec)
    return ok and r == true
end

--- DropHost(tag) -> dropped. False = nothing under the tag.
function NCN.DropHost(tag)
    if type(tag) ~= 'string' or tag == '' or _nat.DropHost == nil then return false end
    local ok, r = pcall(_nat.DropHost, tag)
    return ok and r == true
end

--- ReadHost(tag) -> {known, eid, streamed, x, y, z, yaw} | nil, why.
function NCN.ReadHost(tag) return jsonCall('ReadHost', tostring(tag or '')) end

--- ReadHosts() -> { eid, ... } | nil (could not ask).
function NCN.ReadHosts()
    if _nat.ReadHosts == nil then return nil end
    local ok, raw = pcall(_nat.ReadHosts)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, t = pcall(json.decode, raw)
    return (okd and type(t) == 'table') and t or nil
end

--- ReadHostReapable() -> { tag, ... } | nil, why. Claimed host tags, minus the shared and the reserved ones.
function NCN.ReadHostReapable() return jsonCall('ReadHostReapable') end

--- ReapHost(tag) -> dropped.
function NCN.ReapHost(tag)
    if _nat.ReapHost == nil then return false end
    local ok, r = pcall(_nat.ReapHost, tostring(tag or ''))
    return ok and r == true
end

--- ReserveHostTag(tag) -> ok. Never reaped: a module with a host and a teardown of its own.
function NCN.ReserveHostTag(tag)
    if _nat.ReserveHostTag == nil then return false end
    local ok, r = pcall(_nat.ReserveHostTag, tostring(tag or ''))
    return ok and r == true
end

--- AbandonHostClaim(tag) -> had one. A spawn that never arrived, given up without poisoning the tag.
function NCN.AbandonHostClaim(tag)
    if _nat.AbandonHostClaim == nil then return false end
    local ok, r = pcall(_nat.AbandonHostClaim, tostring(tag or ''))
    return ok and r == true
end

--- PlayHost(body, comp, clip, tag, snap) -> ok, why. One body on the host's `comp` workspot.
function NCN.PlayHost(body, comp, clip, tag, snap)
    return hostCall('PlayHost', eidArg(body), tostring(tag or ''), tostring(comp or ''), tostring(clip or ''), snap == true)
end

--- PlayHostWorkspot(body, wsPath, clip, tag, snap) -> ok, why. Any workspot, on a pool component.
function NCN.PlayHostWorkspot(body, wsPath, clip, tag, snap)
    return hostCall('PlayHostWorkspot', eidArg(body), tostring(tag or ''), tostring(wsPath or ''), tostring(clip or ''),
                    snap == true)
end

--- PlayHostTableau(bodies, wsPath, clips, tag) -> ok, why. N actors on one workspot, one clip each.
function NCN.PlayHostTableau(bodies, wsPath, clips, tag)
    return hostCall('PlayHostTableau', eidList(bodies), tostring(tag or ''), tostring(wsPath or ''), strList(clips))
end

--- PlayHostSynced(lead, follower, tag, spec) -> ok, why. spec {slotA, slotB, sync, camera, clipA, clipB}.
function NCN.PlayHostSynced(lead, follower, tag, spec)
    local okE, enc = pcall(function() return json.encode(spec or {}) end)
    if not okE then return false, 'spec would not encode' end
    return hostCall('PlayHostSynced', eidArg(lead), eidArg(follower), tostring(tag or ''), enc)
end

--- JumpHostClip(body, clip, instant) -> ok.
function NCN.JumpHostClip(body, clip, instant)
    if _nat.JumpHostClip == nil or not clip then return false end
    local ok, r = pcall(_nat.JumpHostClip, eidArg(body), tostring(clip), instant == true)
    return ok and r == true
end

--- JumpHostTableau(bodies, clips, instant) -> ok, why.
function NCN.JumpHostTableau(bodies, clips, instant)
    return hostCall('JumpHostTableau', eidList(bodies), strList(clips), instant ~= false)
end

--- ExitWorkspotNow(body) -> out, why, releasedNow.
function NCN.ExitWorkspotNow(body)
    local t, why = jsonCall('ExitWorkspotNow', eidArg(body))
    if t == nil then return false, why, false end
    return t.out == true, tostring(t.why or ''), t.releasedNow == true
end

--- StopHost(body, tag) -> dropped. Release from the host workspot and drop the host (tag nil = the body's own).
function NCN.StopHost(body, tag)
    if _nat.StopHost == nil then return false end
    local ok, r = pcall(_nat.StopHost, eidArg(body), tostring(tag or ''))
    return ok and r == true
end

--- StopHostSynced(lead, follower, tag) -> ok, why. Both out, then the host; not both = held for a retry.
function NCN.StopHostSynced(lead, follower, tag)
    return hostCall('StopHostSynced', eidArg(lead), eidArg(follower), tostring(tag or ''))
end

--- ReleaseHostSlot(body). The dynamic pool component a body holds, given back at its workspot exit.
function NCN.ReleaseHostSlot(body)
    if _nat.ReleaseHostSlot == nil then return end
    local ok, err = pcall(_nat.ReleaseHostSlot, eidArg(body))
    if not ok then print('[NCN][host] ReleaseHostSlot threw: ' .. tostring(err)) end
end

--- ReadHostSlots() -> used, total | nil.
function NCN.ReadHostSlots()
    local t = jsonCall('ReadHostSlots')
    if not t then return nil end
    return tonumber(t.used) or 0, tonumber(t.total) or 0
end

--- AttachProp(body, item, slot) -> ok, diag. GiveItem + AddItemToSlot.
function NCN.AttachProp(body, item, slot)
    return hostCall('AttachProp', eidArg(body), tostring(item or ''), tostring(slot or ''))
end

--- DetachProp(body, item, slot) -> ok, diag. The item in `slot` out, by its own id; ok = the slot no longer holds it.
function NCN.DetachProp(body, item, slot)
    return hostCall('DetachProp', eidArg(body), tostring(item or ''), tostring(slot or ''))
end

--- WearOutfit(body, items) -> ok, job | why. V's clothing items ({'Items.Jacket_01_basic_01', ...}) worn in the
--- body's engine slots, each by the look name its entity authors (generic-npc.md §9.7). Queued; the answer is a
--- `generic_wear` event {job, eid, ok, items [{item, slot, look, held, why?}]}.
function NCN.WearOutfit(body, items)
    local t, why = jsonCall('WearOutfit', eidArg(body), strList(items))
    if t == nil then return false, why end
    if t.ok ~= true then return false, tostring(t.why or '') end
    return true, tostring(t.job or '')
end

--- ReadWorn(body, slot) -> {spawning, held} | nil, why. Is the slot still spawning its item; `held` = the record hash
--- of the item in it, 0 = none.
function NCN.ReadWorn(body, slot)
    return jsonCall('ReadWorn', eidArg(body), tostring(slot or ''))
end

--- ChangeClothes(body, item) -> ok, {job, slot, took, rows} | {same} | why. One of V's clothing items
--- ('Items.Jacket_01_basic_01', or a worn row's number) worn by a copy of ours in place of what its slot holds: the
--- old one off into the inventory, the worn row rewritten, the new one worn by WearOutfit (its `generic_wear` event).
function NCN.ChangeClothes(body, item)
    local t, why = jsonCall('ChangeClothes', eidArg(body), tostring(item or ''))
    if t == nil then return false, why end
    if t.ok ~= true then return false, tostring(t.why or '') end
    return true, t
end

--- ReadClothesSlots(body) -> {copy, slots [{slot, label, group, layer, base, item, name, spawning}]} | nil, why. The
--- base seven, then the EquipmentEx slots the body's record lists, each read; `copy` = it can be dressed by hand.
function NCN.ReadClothesSlots(body)
    local t, why = jsonCall('ReadClothesSlots', eidArg(body))
    if t == nil then return nil, why end
    if t.ok ~= true then return nil, tostring(t.why or '') end
    return t
end

--- TakeOffClothes(body, slot, toV) -> ok, {slot, took, rows} | why. What a copy of ours holds in `slot` off into what
--- it carries, kept across a load; `toV` files nothing, for the caller to move `took` (its record name) to V.
function NCN.TakeOffClothes(body, slot, toV)
    local t, why = jsonCall('TakeOffClothes', eidArg(body), tostring(slot or ''), toV == true)
    if t == nil then return false, why end
    if t.ok ~= true then return false, tostring(t.why or '') end
    return true, t
end

--- CheckIsV(body) -> is V.
function NCN.CheckIsV(body)
    if _nat.CheckIsV == nil then return false end
    local eid = eidArg(body)
    if eid == '' then return false end
    local ok, r = pcall(_nat.CheckIsV, eid)
    return ok and r == true
end

-- ---- authored placements: spot kinds, offsets, tags, chains (rtti/Natives_Placements.cpp; was anim/AnimPlacements.lua)

-- A write: true | nil, why. False from the DLL means it refused the arguments.
local function placementWrite(name, ...)
    if _nat[name] == nil then return nil, 'NCN_' .. name .. ' not registered -- old DLL?' end
    local ok, r = pcall(_nat[name], ...)
    if not ok then return nil, name .. ' threw: ' .. tostring(r) end
    if r ~= true then return nil, name .. ' refused its arguments' end
    return true
end

--- LoadPlacements() -> actions held | nil, why. Re-reads data/anim_placements.json, the seed kinds merged in; a file
--- that will not parse keeps what was held (the brain log says so).
function NCN.LoadPlacements()
    if _nat.LoadPlacements == nil then return nil, 'NCN_LoadPlacements not registered -- old DLL?' end
    local ok, n = pcall(_nat.LoadPlacements)
    if not ok then return nil, 'LoadPlacements threw: ' .. tostring(n) end
    return n
end

--- SavePlacements() -> true, path | false, why.
function NCN.SavePlacements()
    local t, why = jsonCall('SavePlacements')
    if t == nil then return false, why end
    if t.ok ~= true then return false, tostring(t.why or 'not saved') end
    return true, tostring(t.path or '')
end

--- ReadSpotKinds() -> { kind, ... } sorted | nil, why.
function NCN.ReadSpotKinds() return jsonCall('ReadSpotKinds') end

--- ReadSpotKind(ws) -> kind, matched | nil, why. Unmatched is 'ground', matched false.
function NCN.ReadSpotKind(ws)
    local t, why = jsonCall('ReadSpotKind', tostring(ws or ''))
    if t == nil then return nil, why end
    return tostring(t.kind), t.matched == true
end

--- ReadSpotKey(spot) -> key | nil, why. One piece of furniture: node:<id>, else ws#label, else ws.
function NCN.ReadSpotKey(spot)
    if type(spot) ~= 'table' then return nil end
    if _nat.ReadSpotKey == nil then return nil, 'NCN_ReadSpotKey not registered -- old DLL?' end
    local ok, r = pcall(_nat.ReadSpotKey, spot.id and tostring(spot.id) or '', spot.ws and tostring(spot.ws) or '',
                        spot.label and tostring(spot.label) or '')
    if not ok then return nil, 'ReadSpotKey threw: ' .. tostring(r) end
    return (type(r) == 'string' and r ~= '') and r or nil
end

--- ReadPlacement(id, kind, spotKey) -> {x, y, z, yaw} | nil, why. Most specific scope wins; kind/spotKey optional.
function NCN.ReadPlacement(id, kind, spotKey)
    return jsonCall('ReadPlacement', tostring(id or ''), kind and tostring(kind) or '', spotKey and tostring(spotKey) or '')
end

--- WritePlacement(id, kind, spotKey, vals) -> true | nil, why. vals {x, y, z, yaw}, any subset. Memory until saved.
function NCN.WritePlacement(id, kind, spotKey, vals)
    local okE, enc = pcall(function() return json.encode(vals or {}) end)
    if not okE then return nil, 'placement values would not encode' end
    return placementWrite('WritePlacement', tostring(id or ''), kind and tostring(kind) or '',
                          spotKey and tostring(spotKey) or '', enc)
end

--- ReadActionTags(id) -> { kind, ... } | nil, why.
function NCN.ReadActionTags(id) return jsonCall('ReadActionTags', tostring(id or '')) end

--- WriteActionTag(id, kind, on) -> true | nil, why.
function NCN.WriteActionTag(id, kind, on)
    return placementWrite('WriteActionTag', tostring(id or ''), tostring(kind or ''), on == true)
end

--- ReadTaggedActions(kind) -> { id, ... } sorted | nil, why.
function NCN.ReadTaggedActions(kind) return jsonCall('ReadTaggedActions', tostring(kind or '')) end

--- ReadSceneRoute(from, to, cast, maxSteps) -> { {id, hold}, ... } ({} = already there) | nil, why. cast: sexes in
--- position order ('mf'); the steps are StartScenePlay's spec.steps.
function NCN.ReadSceneRoute(from, to, cast, maxSteps)
    local t, why = jsonCall('ReadSceneRoute', tostring(from or ''), tostring(to or ''), tostring(cast or ''),
        math.floor(tonumber(maxSteps) or 0))
    if t == nil then return nil, why end
    if t.ok ~= true then return nil, tostring(t.why) end
    return t.steps
end

--- ReadChain(kind) -> { steps, hold } | false (none authored) | nil, why.
function NCN.ReadChain(kind)
    local t, why = jsonCall('ReadChain', tostring(kind or ''))
    if t == nil then return nil, why end
    if type(t.steps) ~= 'table' or #t.steps == 0 then return false end
    return t
end

--- WriteChainStep(kind, id, on) -> true | nil, why. Added at the end: the order added IS the sequence.
function NCN.WriteChainStep(kind, id, on)
    return placementWrite('WriteChainStep', tostring(kind or ''), tostring(id or ''), on == true)
end

--- WriteChainHold(kind, hold) -> true | nil, why. nil hold = the default 12 s.
function NCN.WriteChainHold(kind, hold)
    return placementWrite('WriteChainHold', tostring(kind or ''), tonumber(hold) or 0.0)
end

--- WriteLearnKind(ws, kind) -> true, leaf | false, why. Teaches a kind this spot's leaf filename.
function NCN.WriteLearnKind(ws, kind)
    local t, why = jsonCall('WriteLearnKind', tostring(ws or ''), tostring(kind or ''))
    if t == nil then return false, why end
    if t.ok ~= true then return false, tostring(t.why) end
    return true, tostring(t.leaf)
end

-- ---- the ground under a point (rtti/Natives_Ground.cpp; was world/RoadSpawn.lua) ------------------------------

--- ReadGroundZ(x, y, refZ) -> z | nil, how, levels, loaded. The walk mesh below the point, else vanilla's ground
--- ray, else the road bake (how: navmesh | cast | road | none). loaded: the world is streamed there (nil = could not ask).
function NCN.ReadGroundZ(x, y, refZ)
    if type(x) ~= 'number' or type(y) ~= 'number' then return nil, 'none', 0, nil end
    local t, why = jsonCall('ReadGroundZ', x, y, type(refZ) == 'number' and refZ or 0.0)
    if t == nil then return nil, 'none: ' .. tostring(why), 0, nil end
    return (t.known == true and type(t.z) == 'number') and t.z or nil, tostring(t.how or 'none'),
           tonumber(t.levels) or 0, t.loaded
end

--- ReadGroundAnyDeck(x, y, refZ, up, down) -> z, dz | nil, 0. The ground on any deck near refZ, one above included.
function NCN.ReadGroundAnyDeck(x, y, refZ, up, down)
    if type(x) ~= 'number' or type(y) ~= 'number' or type(refZ) ~= 'number' then return nil, 0.0 end
    local t = jsonCall('ReadGroundAnyDeck', x, y, refZ, tonumber(up) or 15.0, tonumber(down) or 40.0)
    if t == nil or t.known ~= true or type(t.z) ~= 'number' then return nil, 0.0 end
    return t.z, tonumber(t.dz) or (t.z - refZ)
end

--- CheckPlaced(pos) -> placed, why. Is this a real place or the map origin, where an unset position reads and
--- a spawn never streams (world/Origin.h). A guard defaults to no: an old DLL answers false.
function NCN.CheckPlaced(pos)
    if pos == nil then return false, 'no position given' end
    local okp, x, y = pcall(function() return pos.x, pos.y end)
    if not okp or type(x) ~= 'number' or type(y) ~= 'number' then return false, 'position has no readable x/y' end
    if _nat.CheckPlaced == nil then return false, 'NCN_CheckPlaced not registered -- old DLL?' end
    local ok, why = pcall(_nat.CheckPlaced, x, y)
    if not ok or type(why) ~= 'string' then return false, 'CheckPlaced threw: ' .. tostring(why) end
    if why ~= '' then return false, why end
    return true, nil
end

-- SituationGet(npcId) -> table or NIL. The stored persona sheet as the panel shape: `tier`/`tierSrc`
-- plus `home` and `work`, each {prose, district, src} with an `addr` sub-object carrying x/y/z/hasZ.
--
-- THE `addr` HALF IS NEW. SituationApi::PlaceOut was written for the panel, which renders prose and
-- never needed a point, so it dropped the coordinates the stored sheet actually holds -- and every
-- home/work travel goal failed on it, blaming the address bake for a field the API had removed.
--
-- NIL COVERS MORE THAN "NO SHEET": a missing native, a throw, a decode failure and an unpromoted NPC
-- all arrive as nil. A caller turning that into a specific claim is asserting one of five causes.
function NCN.SituationGet(npcId)
    if _nat.SituationGet == nil then return nil end
    if type(npcId) ~= 'string' or npcId == '' then return nil end
    local ok, raw = pcall(_nat.SituationGet, npcId)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, t = pcall(json.decode, raw)
    return (okd and type(t) == 'table') and t or nil
end

-- NpcStatus(npcId) -> table. Everything durable about one NPC in ONE read: state, where, routine,
-- party, ladders. Nil-safe like the rest of this file -- a missing native returns an empty table
-- rather than nil, so a caller reading `.routine` gets "no routine" and never a nil index.
--
-- MISSING KEYS ARE ANSWERS. No `routine` means none is live; no `where` means nobody has looked;
-- no `ladders` means the store could not be asked. None of them is defaulted, because a defaulted
-- "stranger" is a confident wrong answer about a relationship.
function NCN.NpcStatus(npcId)
    if _nat.NpcStatus == nil then return {} end
    local ok, raw = pcall(_nat.NpcStatus, tostring(npcId))
    if not ok or type(raw) ~= 'string' or raw == '' then return {} end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or {}
end

--- WHERE THEY ARE, written where everything can read it. `indoors` was worked out twice -- once by
--- the context build for the prompt, once for a routine condition -- and the two
--- could disagree about the same word. This is the one place it lives.
---
--- BOTH PAIRS ARE (value, known). `indoors=false, indoorsKnown=false` means nobody could ask; it is
--- NOT "they are outside". An empty `region` WITH regionKnown=true IS a real answer -- outdoors, no
--- box. Passing a value without its known flag is how a failed read becomes a confident lie.
---
--- Stamped with the game clock natively; the reader decides what age it can accept (`where.ageS`).
---@param loc table { indoors, indoorsKnown, region, regionKnown, materialised, materialisedKnown }
function NCN.StateSetLocation(npcId, loc)
    if _nat.StateSetLocation == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' or type(loc) ~= 'table' then return false end
    local ok, r = pcall(_nat.StateSetLocation, npcId,
                        loc.indoors == true, loc.indoorsKnown == true,
                        tostring(loc.region or ''), loc.regionKnown == true,
                        loc.materialised == true, loc.materialisedKnown == true)
    return ok and r == true
end

--- WHAT WAS DONE TO THEM: dead, defeated, unconscious, turnedOff, spawnedDown -- each with its
--- `<name>Known`. A JSON bag, not ten positional bools: a swap between two of those flags is silent.
---
--- AN OMITTED KEY IS "nobody asked", not false. Send only what you actually read.
---@param cond table { dead, deadKnown, defeated, defeatedKnown, ... } -- stamped natively
function NCN.StateSetCondition(npcId, cond)
    if _nat.StateSetCondition == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' or type(cond) ~= 'table' then return false end
    local fields = {}
    for _, k in ipairs({ 'dead', 'defeated', 'unconscious', 'turnedOff', 'spawnedDown' }) do
        -- Only what the observer mentioned. Writing `false` for an unread field would claim it.
        if cond[k] ~= nil then fields[k] = cond[k] == true end
        if cond[k .. 'Known'] ~= nil then fields[k .. 'Known'] = cond[k .. 'Known'] == true end
    end
    local oke, raw = pcall(json.encode, fields)
    if not oke then return false end
    local ok, r = pcall(_nat.StateSetCondition, npcId, raw)
    return ok and r == true
end

function NCN.StateAll()
    if _nat.StateAll == nil then return {} end
    local ok, raw = pcall(_nat.StateAll)
    if not ok or type(raw) ~= 'string' or raw == '' then return {} end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or {}
end

function NCN.StateClear(npcId)
    if _nat.StateClear == nil then return false end
    return pcall(_nat.StateClear, tostring(npcId)) == true
end

function NCN.StateClearAll()
    if _nat.StateClearAll == nil then return false end
    return pcall(_nat.StateClearAll) == true
end

-- ReadHolder(npcId, eid, mover) -> the holder that stops `mover` | '' (it may) | nil, why (could not
-- ask). mover: 'follow' | 'catchUp' | 'stance' | '' for the plain holder.
function NCN.ReadHolder(npcId, eid, mover)
    if _nat.ReadHolder == nil then return nil, 'NCN_ReadHolder not registered -- old DLL?' end
    local ok, s = pcall(_nat.ReadHolder, tostring(npcId or ''), tostring(eid or ''), tostring(mover or ''))
    if not ok or type(s) ~= 'string' then return nil, tostring(s) end
    return s
end

-- WriteHold(eid, hold, on) -> bool. hold: 'warp' | 'orders' | 'stance' | 'wait'.
function NCN.WriteHold(eid, hold, on)
    if _nat.WriteHold == nil or type(eid) ~= 'string' or eid == '' then return false end
    local ok, r = pcall(_nat.WriteHold, eid, tostring(hold), on == true)
    return ok and r == true
end

-- THE FOLLOW CORE IS THE DLL'S (tick:follow, follow-native.md §4). Each takes a body or an eid string.
-- A body argument the eid will not read off is refused, never sent as ''.

-- SendFollow(body) -> ok, why. The follow command now, on the spacing profile V's state calls for.
function NCN.SendFollow(body)
    local eid = cmdEid(body)
    if not eid then return false, 'no eid for this body' end
    local t, why = jsonCall('SendFollow', eid)
    if not t then return false, why end
    return t.ok == true, t.why
end

-- StartNudge(body) -> bool. A follow now and at 1, 2.5 and 4 s, each behind the follow holder.
function NCN.StartNudge(body)
    local eid = cmdEid(body)
    if _nat.StartNudge == nil or not eid then return false end
    local ok, r = pcall(_nat.StartNudge, eid)
    return ok and r == true
end

-- StartUnstick(body) -> bool. Off a community spot: a warp behind V in 1 s at any range, then a nudge.
function NCN.StartUnstick(body)
    local eid = cmdEid(body)
    if _nat.StartUnstick == nil or not eid then return false end
    local ok, r = pcall(_nat.StartUnstick, eid)
    return ok and r == true
end

-- WarpBehindV(body, behind, landing) -> warped, why. behind nil = the profile's; landing nil | 'prefer' | 'require'.
-- why = the landing's refusal; false with no why = the teleport did not go out.
function NCN.WarpBehindV(body, behind, landing)
    local eid = cmdEid(body)
    if not eid then return false end
    local t, why = jsonCall('WarpBehindV', eid, type(behind) == 'number' and behind or -1.0, tostring(landing or ''))
    if not t then return false, why end
    return t.ok == true, t.why
end

-- WriteFollowLookAt(body, target) -> bool. Who they face while they walk; nil target = the one they follow.
function NCN.WriteFollowLookAt(body, target)
    local eid = cmdEid(body)
    if _nat.WriteFollowLookAt == nil or not eid then return false end
    local ok, r = pcall(_nat.WriteFollowLookAt, eid, target ~= nil and (cmdEid(target) or '') or '')
    return ok and r == true
end

-- ReadFollowCmd(body, forget) -> command id | nil. The follow command we last sent them; forget drops it.
function NCN.ReadFollowCmd(body, forget)
    local eid = cmdEid(body)
    if _nat.ReadFollowCmd == nil or not eid then return nil end
    local ok, s = pcall(_nat.ReadFollowCmd, eid, forget == true)
    return (ok and type(s) == 'string' and s ~= '') and tonumber(s) or nil
end

-- ForgetFollow(body). Let go: the command, the look-at, the nudge and the down hold; looting back if we took it.
function NCN.ForgetFollow(body)
    local eid = cmdEid(body)
    if _nat.ForgetFollow == nil or not eid then return end
    local ok, err = pcall(_nat.ForgetFollow, eid)
    if not ok then print('[NCN][follow] ForgetFollow threw: ' .. tostring(err)) end
end

-- ForgetFollowAll(bodiesOnly). bodiesOnly = a fast travel's samples and look-ats; else every row and the edge.
function NCN.ForgetFollowAll(bodiesOnly)
    if _nat.ForgetFollowAll == nil then return end
    local ok, err = pcall(_nat.ForgetFollowAll, bodiesOnly == true)
    if not ok then print('[NCN][follow] ForgetFollowAll threw: ' .. tostring(err)) end
end

-- WriteFollowDuplicates(npcIds) -> bool. Who has a second body near V, by Locator's last sweep.
function NCN.WriteFollowDuplicates(npcIds)
    if _nat.WriteFollowDuplicates == nil then return false end
    local ok, r = pcall(_nat.WriteFollowDuplicates, table.concat(npcIds or {}, ','))
    return ok and r == true
end

-- ReadFollowProfile() -> {loco, spacing, fight, id?, forced?, profile?} | nil, why. The last resolve; never resolves.
-- forced '' = automatic.
function NCN.ReadFollowProfile()
    return jsonCall('ReadFollowProfile')
end

-- CheckVFight() -> true | false | nil. Is V in a fight, the scene's answer; nil = could not ask.
function NCN.CheckVFight()
    if _nat.CheckVFight == nil then return nil end
    local ok, n = pcall(_nat.CheckVFight)
    if not ok or type(n) ~= 'number' or n < 0 then return nil end
    return n == 1
end

function NCN.ClearHolds()
    if _nat.ClearHolds == nil then return false end
    return pcall(_nat.ClearHolds) == true
end

-- ---------------------------------------------------------------------------------------------
-- ROUTINES (native/src/core/Routines.h). Design: docs/design/npc-routines.md.
--
-- The DLL owns the cursor, the step clock and every policy decision; Lua owns the bodies and the
-- engine calls, joined by an npcId -- no handle ever crosses. THE TICK RETURNS ITS EVENTS rather
-- than calling back: a DLL->CET callback mid-frame has crashed us (Arousal.h).
-- ---------------------------------------------------------------------------------------------

--- RoutineWanted() -> {npcId = {bagKey, ...}}, ALWAYS a table.
---
--- What each live routine still needs answered, MINUS whatever the DLL answered in-process (`state`,
--- the relationship ladders) -- so this only asks for leaves that need a live body. Empty when
--- nothing is running, which is the ordinary answer.
function NCN.RoutineWanted()
    if _nat.RoutineWanted == nil then return {} end
    local ok, raw = pcall(_nat.RoutineWanted)
    if not ok or type(raw) ~= 'string' or raw == '' or raw == '{}' then return {} end
    local okJ, t = pcall(json.decode, raw)
    return (okJ and type(t) == 'table') and t or {}
end

--- RoutineGuardLeaves(npcId, routineId) -> {bagKey, ...} the ENTRY GUARD needs, minus whatever the
--- DLL answered on the way through. Called before Fire, and what makes a gated routine startable at
--- all -- leaves are otherwise resolved only for LIVE routines (Routines.h, GuardLeaves).
function NCN.RoutineGuardLeaves(npcId, routineId)
    if _nat.RoutineGuardLeaves == nil then return {} end
    if type(npcId) ~= 'string' or npcId == '' then return {} end
    local ok, raw = pcall(_nat.RoutineGuardLeaves, npcId, tostring(routineId or ''))
    if not ok or type(raw) ~= 'string' or raw == '' or raw == '[]' then return {} end
    local okJ, t = pcall(json.decode, raw)
    return (okJ and type(t) == 'table') and t or {}
end

--- RoutineAllLeaves(npcId, routineId) -> every bagKey this template mentions ANYWHERE that Lua must
--- resolve. For the diagnostic, which wants the whole picture rather than the running subset.
function NCN.RoutineAllLeaves(npcId, routineId)
    if _nat.RoutineAllLeaves == nil then return {} end
    if type(npcId) ~= 'string' or npcId == '' then return {} end
    local ok, raw = pcall(_nat.RoutineAllLeaves, npcId, tostring(routineId or ''))
    if not ok or type(raw) ~= 'string' or raw == '' or raw == '[]' then return {} end
    local okJ, t = pcall(json.decode, raw)
    return (okJ and type(t) == 'table') and t or {}
end

--- RoutineExplain(npcId, routineId) -> decoded table, or nil. The guard, the exit, every step, the
--- bag that decided them, and which leaves nobody answered.
--- `asForced` judges it the way the Fire button would -- the clock waved through. Without it the
--- diagnostic answered a question nobody asked, reporting "wrong time of day" for a guard the button
--- next to it skips.
function NCN.RoutineExplain(npcId, routineId, asForced)
    if _nat.RoutineExplain == nil then return nil end
    if type(npcId) ~= 'string' or npcId == '' then return nil end
    local ok, raw = pcall(_nat.RoutineExplain, npcId, tostring(routineId or ''), asForced == true)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okJ, t = pcall(json.decode, raw)
    return (okJ and type(t) == 'table') and t or nil
end


--- RoutineFire(npcId, routineId, nested, force) -> ok, reason. Every refusal is one a person could
--- act on, so this returns the reason rather than a bare bool. `force` skips the `when` guard and
--- nothing else -- per-step requirements still answer "can this run in this room".
--- `goal` is optional: {key, label, x, y, z} -- where this FIRING is taking them. Encoded here so a
--- caller hands a table, never a JSON string; an unencodable goal is dropped rather than thrown,
--- because a bad destination must not stop somebody leaving -- it just means nobody said where to.
function NCN.RoutineFire(npcId, routineId, nested, force, goal)
    if not guard() then return false, 'natives missing' end
    if _nat.RoutineFire == nil then return false, 'NCN_RoutineFire not registered (old DLL)' end
    if type(npcId) ~= 'string' or npcId == '' then return false, 'no npcId' end
    local goalJson = ''
    if type(goal) == 'table' and next(goal) ~= nil then
        local okE, enc = pcall(json.encode, goal)
        if okE and type(enc) == 'string' then goalJson = enc
        else print('[NCN] routine goal could not be encoded, firing without one: ' .. tostring(enc)) end
    end
    local ok, raw = pcall(_nat.RoutineFire, npcId, tostring(routineId or ''), nested == true,
                          force == true, gameNow(), goalJson)
    if not ok then return false, 'call threw: ' .. tostring(raw) end
    local okJ, t = pcall(json.decode, tostring(raw or ''))
    if not okJ or type(t) ~= 'table' then return false, 'native returned nothing readable' end
    return t.ok == true, t.reason or ''
end

--- BodyEidOf(npcId) -> eid string | nil, why. Which body this npcId is in -- our copy, a minted id, the
--- native index, else one 60 m scan (routine-tick-native.md §6). nil, nil = looked, nobody;
--- nil, why = could not look (no V, the scan would not run, no native).
function NCN.BodyEidOf(npcId)
    if _nat.BodyEidOf == nil then return nil, 'NCN_BodyEidOf not registered -- old DLL?' end
    if type(npcId) ~= 'string' or npcId == '' then return nil end
    local ok, eid = pcall(_nat.BodyEidOf, npcId)
    if not ok then return nil, 'NCN_BodyEidOf threw: ' .. tostring(eid) end
    if eid == '?' then return nil, 'could not look: no player position or the scan would not run' end
    if type(eid) ~= 'string' or eid == '' then return nil end
    return eid
end

--- ReadBodyHere(npcId, radius, skipEid) -> eid | '' (not here) | nil, why (could not look). The nearest
--- body within radius of V that is this person, never skipEid (world::BodyHere).
function NCN.ReadBodyHere(npcId, radius, skipEid)
    if _nat.ReadBodyHere == nil then return nil, 'NCN_ReadBodyHere not registered -- old DLL?' end
    if type(npcId) ~= 'string' or npcId == '' then return '' end
    local ok, eid = pcall(_nat.ReadBodyHere, npcId, tonumber(radius) or 0, tostring(skipEid or ''))
    if not ok then return nil, 'NCN_ReadBodyHere threw: ' .. tostring(eid) end
    if eid == '?' then return nil, 'could not look: no player position or the scan would not run' end
    return type(eid) == 'string' and eid or ''
end

--- RoutineSetLeaves(npcId, bag) -> Bool. Push a world fact in ON ITS EDGE; the tick reads cache.
--- MERGES -- a caller latching one leaf must not blank the twelve it has no opinion about.
--- Keys are exactly what the evaluator reads: `leaf`, `leaf@subject`, or `leaf:arg@subject`.
function NCN.RoutineSetLeaves(npcId, bag)
    if _nat.RoutineSetLeaves == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' or type(bag) ~= 'table' then return false end
    local okE, enc = pcall(json.encode, bag)
    if not okE or type(enc) ~= 'string' then return false end
    return pcall(_nat.RoutineSetLeaves, npcId, enc) == true
end

--- RoutineReport(npcId, stepId, ok, why) -> Bool. What ACTUALLY happened, for a dispatch whose
--- failure lands seconds after it returned true meaning "started".
function NCN.RoutineReport(npcId, stepId, ok, why)
    if _nat.RoutineReport == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' then return false end
    return pcall(_nat.RoutineReport, npcId, tostring(stepId or ''), ok ~= false,
                 tostring(why or ''), gameNow()) == true
end

--- RoutineEnd(npcId, reason) -> Bool. The interrupt, and the peer of Arousal's End.
function NCN.RoutineEnd(npcId, reason)
    if _nat.RoutineEnd == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' then return false end
    local ok, v = pcall(_nat.RoutineEnd, npcId, tostring(reason or ''), gameNow())
    return ok and v == true
end

--- RoutineGet(npcId) -> decoded table, or nil when they are not running one.
--- "" NOT "{}" on the wire: not-running and running-with-nothing-in-it are different answers.
function NCN.RoutineGet(npcId)
    if _nat.RoutineGet == nil then return nil end
    if type(npcId) ~= 'string' or npcId == '' then return nil end
    local ok, raw = pcall(_nat.RoutineGet, npcId)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okJ, t = pcall(json.decode, raw)
    return (okJ and type(t) == 'table') and t or nil
end

function NCN.RoutineAll()
    if _nat.RoutineAll == nil then return {} end
    local ok, raw = pcall(_nat.RoutineAll)
    if not ok or type(raw) ~= 'string' or raw == '' then return {} end
    local okJ, t = pcall(json.decode, raw)
    return (okJ and type(t) == 'table') and t or {}
end

--- RoutineLoad() -> {loaded, ids, errors}. Re-reads data/routines/*.json; only files whose mtime
--- moved are re-parsed. Errors come back as a LIST -- one bad template must not stop the others, and
--- a panel that names the file and the reason beats "routines are broken".
function NCN.RoutineLoad()
    if _nat.RoutineLoad == nil then return nil end
    local ok, raw = pcall(_nat.RoutineLoad)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okJ, t = pcall(json.decode, raw)
    return (okJ and type(t) == 'table') and t or nil
end

--- A GENUINE session boundary -- a load or an exit to menu, never a teardown. Without this in
--- Lifecycle.deactivate's clear list a load leaves cursors keyed to a world that no longer exists.
function NCN.RoutineReset()
    if _nat.RoutineReset == nil then return false end
    return pcall(_nat.RoutineReset) == true
end

-- ---------------------------------------------------------------------------------------------
-- HOW A PAIRED SCENE IS GOING (native/src/intimacy/). Design: docs/design/intimacy-system.md.
--
-- Scene.lua owns the bodies and the host; the DLL owns the arousal, the climax and the stage. The
-- ONLY thing that crosses is Scene's own integer id -- no entity handle reaches the native side,
-- which is what makes it safe for the state to outlive a frame.
--
-- THREE CALLS PER SCENE, ONE PER POSE, ONE PER FRAME. The inputs change on a pose change (~12 s),
-- not per tick, so this is not a hot boundary despite the per-frame Tick.

--- A KEY IS NOT A NAME. npcId is the durable key everything is matched on; the name is what a human
--- is shown, and passing only the key put "anon_10002718" on the HUD card for somebody the mount log
--- two lines above had already called Kayla Khan.
--- DOES THIS POSE START AN INTIMACY SCENE? Asked before Begin. A synced pose is not automatically an
--- intimate one -- `smoke_together` is the counter-example, and `embrace` is the counter-example in
--- the other direction (it IS intimate and carries no `intimate` tag).
--- NIL-SAFE FALSE: no native, no scene. That degrades to today's behaviour rather than to "everything
--- is intimate", which is the failure that would put an arousal bar over a cigarette.
function NCN.IntimacyBegins(poseId)
    if _nat.IntimacyBegins == nil then return false end
    local ok, yes = pcall(_nat.IntimacyBegins, tostring(poseId or ''))
    return ok and yes == true
end

--- WHICH WAY ROUND, WHO WEARS THE PROP, WHICH VOLUMES -- intimacy::CastFor, answered for x and y AS GIVEN.
--- x/y: bodies (or nil, for a stand-in not spawned yet). opts.xKey/yKey: 'V' or an npcId, for the player's settings;
--- opts.xSex/ySex 'F'|'M' override the body's read. -> cast | nil, why; cast = { ok, why, swapped (y leads),
--- propX, propY, shaftX, groinX, shaftY, groinY, settled, propItem, propSlot }.
function NCN.ReadCast(poseId, x, y, opts)
    opts = opts or {}
    local function eid(b) return (b ~= nil and IsDefined(b)) and (eidMod().Of(b) or '') or '' end
    return jsonCall('ReadCast', tostring(poseId or ''), eid(x), tostring(opts.xKey or ''), tostring(opts.xSex or ''),
                    eid(y), tostring(opts.yKey or ''), tostring(opts.ySex or ''))
end

--- ReadCastSetting(key) -> { penis, role, configured, session } | nil, why. key 'V' or an npcId.
function NCN.ReadCastSetting(key) return jsonCall('ReadCastSetting', tostring(key or '')) end

--- WritePenisFlag(key, on) -> true | nil, why. Gives that body a penis for the cast, whatever its own.
function NCN.WritePenisFlag(key, on)
    if _nat.WritePenisFlag == nil then return nil, 'NCN_WritePenisFlag not registered -- old DLL?' end
    local ok, r = pcall(_nat.WritePenisFlag, tostring(key or ''), on == true)
    if not ok then return nil, 'WritePenisFlag threw: ' .. tostring(r) end
    if r ~= true then return nil, 'no key' end
    return true
end

--- WriteLeadRole(key, role) -> true | nil, why. role 'dom' | 'sub' | '' (unset); anything else is refused.
function NCN.WriteLeadRole(key, role)
    if _nat.WriteLeadRole == nil then return nil, 'NCN_WriteLeadRole not registered -- old DLL?' end
    local ok, r = pcall(_nat.WriteLeadRole, tostring(key or ''), tostring(role or ''))
    if not ok then return nil, 'WriteLeadRole threw: ' .. tostring(r) end
    if r ~= true then return nil, 'refused: no key, or not dom/sub/unset' end
    return true
end

--- ReadBedRole(npcId, inSceneWithV) -> 'dom' | 'sub' | '' | nil, why. What the prompt is told about who leads.
function NCN.ReadBedRole(npcId, inSceneWithV)
    if _nat.ReadBedRole == nil then return nil, 'NCN_ReadBedRole not registered -- old DLL?' end
    local ok, r = pcall(_nat.ReadBedRole, tostring(npcId or ''), inSceneWithV == true)
    if not ok then return nil, 'ReadBedRole threw: ' .. tostring(r) end
    return type(r) == 'string' and r or ''
end

-- CONTACT IS THE DLL'S (anim/ContactWatch, rtti/Natives_ContactTick.cpp; was anim/ContactWatch.lua's Tick).

--- One-argument Bool natives: (answer) | (nil, why).
local function boolCall(name, ...)
    if _nat[name] == nil then return nil, 'NCN_' .. name .. ' not registered -- old DLL?' end
    local ok, r = pcall(_nat[name], ...)
    if not ok then return nil, name .. ' threw: ' .. tostring(r) end
    return r == true
end

--- WriteContactProbe(on) -> Bool. Every running scene measured and projected for the overlay, whatever the pose.
function NCN.WriteContactProbe(on) return boolCall('WriteContactProbe', on == true) end
--- ReadContactProbe() -> {forced, authoredOnly, wanted, consumers, pairs, last, tuning} | nil, why.
function NCN.ReadContactProbe() return jsonCall('ReadContactProbe') end
--- ReadContactDots() -> {{x, y, t}} | nil, why: this frame's projected points, NDC y up. GAME THREAD only.
function NCN.ReadContactDots() return jsonCall('ReadContactDots') end
function NCN.WriteContactAuthoredOnly(on) return boolCall('WriteContactAuthoredOnly', on == true) end
--- WriteContactTune(key, value) -> Bool: false for a key that is not one (the DLL logs which).
function NCN.WriteContactTune(key, value)
    return boolCall('WriteContactTune', tostring(key or ''), tonumber(value) or 0)
end
function NCN.WriteContactWanted(on) return boolCall('WriteContactWanted', on == true) end
function NCN.DumpContactTune() return boolCall('DumpContactTune') end
--- CalibrateContact(eid) -> Bool: the capsule axis and the hips' axes, measured on this body, into the brain log.
function NCN.CalibrateContact(eid) return boolCall('CalibrateContact', tostring(eid or '')) end
--- The stall watch: a paired pose stuck still, logged as [stall] and kicked. On from load; the panel's switch.
function NCN.WriteStallWatch(on) return boolCall('WriteStallWatch', on == true) end
function NCN.ReadStallWatch() return boolCall('ReadStallWatch') end
--- Off: a stuck pair is still caught and logged, never kicked.
function NCN.WriteStallKick(on) return boolCall('WriteStallKick', on == true) end
function NCN.ReadStallKick() return boolCall('ReadStallKick') end
--- An intimate pose's pace following its gauge; off puts every scene's clips back at the shipped speed.
function NCN.WriteIntimacyPace(on) return boolCall('WriteIntimacyPace', on == true) end
function NCN.ReadIntimacyPace() return boolCall('ReadIntimacyPace') end

--- Point the bus at one or more pack roots. Returns immediately -- the walk is a worker thread, so
--- poll NCN.SfxStatus().busy. `roots` is a list because a player may keep packs in more than one
--- place, and which root holds which pack is not ours to assume.
function NCN.SfxLoadPacks(roots)
    if _nat.SfxLoadPacks == nil then return false, 'native missing' end
    if type(roots) == 'string' then roots = { roots } end
    if type(roots) ~= 'table' or roots[1] == nil then return false, 'no roots given' end
    local oke, enc = pcall(json.encode, roots)
    if not oke then return false, 'roots would not encode' end
    local ok, raw = pcall(_nat.SfxLoadPacks, enc)
    if not ok or type(raw) ~= 'string' then return false, 'native threw' end
    local okd, m = pcall(json.decode, raw)
    if not okd or type(m) ~= 'table' then return false, 'reply would not decode' end
    return m.ok == true, m.error
end

--- Decode a cue's takes into memory. Off-thread; a cue nobody warmed answers "warming" at Play
--- rather than stalling a frame. Pass nil to warm everything the loaded pack has.
function NCN.SfxWarm(cue)
    if _nat.SfxWarm == nil then return false, 'native missing' end
    local ok, raw = pcall(_nat.SfxWarm, tostring(cue or ''))
    if not ok or type(raw) ~= 'string' then return false, 'native threw' end
    local okd, m = pcall(json.decode, raw)
    if not okd or type(m) ~= 'table' then return false, 'reply would not decode' end
    return m.ok == true, m.error
end

--- Play one take of a cue at a world position. Returns (played, why) -- `why` names WHICH nothing
--- happened, because "no such cue", "still warming" and "no device" are different problems and an
--- audition button that reports none of them is the bug this whole path returns reasons to avoid.
function NCN.SfxPlay(cue, x, y, z, gain, sceneId)
    if _nat.SfxPlay == nil then return false, 'native missing' end
    local ok, why = pcall(_nat.SfxPlay, tostring(cue or ''),
                          tonumber(x) or 0.0, tonumber(y) or 0.0, tonumber(z) or 0.0,
                          tonumber(gain) or 1.0, math.floor(tonumber(sceneId) or 0))
    if not ok then return false, 'native threw' end
    if type(why) ~= 'string' then return false, 'native returned no reason' end
    return why == '', (why ~= '' and why or nil)
end

--- Tell the router what act a scene is running, so its contact events can become sounds. Only Lua
--- knows -- it started the animation. Pass nil to forget one: a scene the router has not been told
--- about plays SILENT rather than guessing, which is why leaving a stale act behind is the worse
--- failure (the next scene on that id would inherit it).
--- Returns true when the act is one data/sfx_acts.json maps; false is a real answer, not an error.
--- `place` is the animation row's own `place` (self | furniture) and picks the surface loop -- a bed
--- creaks, a body does not. Absent is silence, never a guessed default.
--- `pose` is the animation id, and it is what re-arms the rhythm: a swap WITHIN an act (doggy_04 ->
--- doggy_05) is the normal case, and comparing act tags alone treated it as no change at all.
function NCN.SfxSceneAct(sceneId, act, place, pose)
    if _nat.SfxSceneAct == nil then return false end
    local ok, known = pcall(_nat.SfxSceneAct, math.floor(tonumber(sceneId) or 0),
                            tostring(act or ''), tostring(place or ''), tostring(pose or ''))
    return ok and known == true
end

--- The sfx fader -- body sounds and moans -- live and NOT persisted; audio.sfx_volume is what
--- survives a restart. Separate from the voice volume: that one lifts a quiet TTS source, and a
--- recorded pack sharing it would sit well over speech.
function NCN.SfxGain(g)
    if _nat.SfxGain == nil then return false end
    local ok, done = pcall(_nat.SfxGain, tonumber(g) or 1.0)
    return ok and done == true
end

--- Silence everything. Rides world teardown and Lifecycle.OnDeactivate -- a loop still playing over
--- a loading screen is the loudest possible way to get this wrong.
function NCN.SfxStopAll()
    if _nat.SfxStopAll == nil then return false end
    local ok, done = pcall(_nat.SfxStopAll)
    return ok and done == true
end

--- What loaded, what is warm, what is sounding, and what the worker is doing. The panel's whole
--- view, and the only way to see a load finish.
function NCN.SfxStatus()
    if _nat.SfxStatus == nil then return nil, 'native missing' end
    local ok, raw = pcall(_nat.SfxStatus)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil, 'native threw' end
    local okd, m = pcall(json.decode, raw)
    if not okd or type(m) ~= 'table' then return nil, 'reply would not decode' end
    return m
end

--- A sound effect by its name in data/sfx_sounds.json, on an entity (eid string, '' = unplaced), owned by `owner`.
--- Returns the handle (0 = a one-shot, which ends itself), or nil and why.
function NCN.PlaySound(name, eid, owner)
    if _nat.PlaySound == nil then return nil, 'native missing' end
    local ok, raw = pcall(_nat.PlaySound, tostring(name or ''), tostring(eid or ''), tostring(owner or ''))
    if not ok or type(raw) ~= 'string' then return nil, 'native threw' end
    local okd, m = pcall(json.decode, raw)
    if not okd or type(m) ~= 'table' then return nil, 'reply would not decode' end
    if m.ok ~= true then return nil, m.why end
    return m.handle
end

--- A playing sound's input. true, or false and why.
function NCN.SetSound(handle, input, value)
    if _nat.SetSound == nil then return false, 'native missing' end
    local ok, why = pcall(_nat.SetSound, math.floor(tonumber(handle) or 0), tostring(input or ''), tonumber(value) or 0)
    if not ok then return false, 'native threw' end
    return why == '', why
end

--- A playing sound ended by its authored stop, else cut. true, or false and why.
function NCN.StopSound(handle)
    if _nat.StopSound == nil then return false, 'native missing' end
    local ok, why = pcall(_nat.StopSound, math.floor(tonumber(handle) or 0))
    if not ok then return false, 'native threw' end
    return why == '', why
end

--- Every sound one owner started, stopped. How many, or nil when the native is missing.
function NCN.StopSoundOwner(owner)
    if _nat.StopSoundOwner == nil then return nil end
    local ok, n = pcall(_nat.StopSoundOwner, tostring(owner or ''))
    return ok and n or nil
end

--- What the door holds: {sounds, live = {{handle, name, owner, eid, sent}}}, or nil and why.
function NCN.ReadSounds()
    if _nat.ReadSounds == nil then return nil, 'native missing' end
    local ok, raw = pcall(_nat.ReadSounds)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil, 'native threw' end
    local okd, m = pcall(json.decode, raw)
    if not okd or type(m) ~= 'table' then return nil, 'reply would not decode' end
    return m
end

--- Both actors of a live scene, for a caller about to end it and release what it was driving.
function NCN.IntimacyActors(sceneId)
    if _nat.IntimacyActors == nil then return {} end
    local ok, raw = pcall(_nat.IntimacyActors, math.floor(tonumber(sceneId) or 0))
    if not ok or type(raw) ~= 'string' or raw == '' then return {} end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or {}
end

function NCN.IntimacyBegin(sceneId, npcIdA, nameA, npcIdB, nameB)
    if _nat.IntimacyBegin == nil then return false end
    local ok, done = pcall(_nat.IntimacyBegin, math.floor(tonumber(sceneId) or 0),
                           tostring(npcIdA or ''), tostring(nameA or ''),
                           tostring(npcIdB or ''), tostring(nameB or ''))
    return ok and done == true
end

--- The pair mounted a pose. Resolves and caches both sides' rates natively.
--- FALSE means the pose rates nobody -- worth surfacing, because the symptom (a bar that never
--- moves) is indistinguishable from a broken integrator.
--- `leadKey` is whichever body is on slot_a for THIS mount -- passed every time because it can change
--- inside one scene (PerformSynced binds whatever lead it is handed), and a stale mapping caches the
--- rates onto the wrong person.
function NCN.IntimacySetPose(sceneId, poseId, speedMul, leadKey)
    if _nat.IntimacySetPose == nil then return false end
    local ok, done = pcall(_nat.IntimacySetPose, math.floor(tonumber(sceneId) or 0),
                           tostring(poseId or ''), tonumber(speedMul) or 1.0,
                           tostring(leadKey or ''))
    return ok and done == true
end

--- ReadIntimacyHud() -> the readout's switch; WriteIntimacyHud(on) -> it. The card itself is the DLL's tick.
function NCN.ReadIntimacyHud()
    if downMissing('ReadIntimacyHud') then return false end
    local ok, r = pcall(_nat.ReadIntimacyHud)
    return ok and r == true
end
function NCN.WriteIntimacyHud(on)
    if downMissing('WriteIntimacyHud') then return false end
    local ok, r = pcall(_nat.WriteIntimacyHud, on == true)
    return ok and r == true
end

--- The whole state of one scene, for the panel. NIL when there is no such scene -- distinct from a
--- scene that exists and is idle, which is a table.
function NCN.IntimacyGet(sceneId)
    if _nat.IntimacyGet == nil then return nil end
    local ok, raw = pcall(_nat.IntimacyGet, math.floor(tonumber(sceneId) or 0))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or nil
end

--- Safe for an id that was never begun: it rides Scene.End, which runs on stop, actor-deleted,
--- load and crash-sweep alike, and most of those have no intimacy state to release.
function NCN.IntimacyEnd(sceneId, reason)
    if _nat.IntimacyEnd == nil then return false end
    local ok, done = pcall(_nat.IntimacyEnd, math.floor(tonumber(sceneId) or 0), tostring(reason or ''))
    return ok and done == true
end

--- An external push: a compliment, a touch, a drug.
function NCN.IntimacyNudge(npcId, delta, why)
    if _nat.IntimacyNudge == nil then return false end
    local ok, done = pcall(_nat.IntimacyNudge, tostring(npcId or ''), tonumber(delta) or 0.0,
                           tostring(why or ''))
    return ok and done == true
end

--- "intimacy: 38 poses, 4 acts" / "intimacy: NOT LOADED". For the panel header: a resolver that
--- answers nothing looks exactly like a scene that is not intimate.
function NCN.IntimacyStatus()
    if _nat.IntimacyStatus == nil then return 'intimacy: natives missing' end
    local ok, raw = pcall(_nat.IntimacyStatus)
    return (ok and type(raw) == 'string' and raw ~= '') and raw or 'intimacy: unavailable'
end

-- ---------------------------------------------------------------------------------------------
-- WHERE IS IT, AND HOW DO WE KNOW (native/src/world/EntityLocator.h).
--
-- Not NPC-only: the key is any durable string, so a parked car asks the same way. Every answer
-- carries `src` and `ageS`, because a bare xyz cannot tell a live read from a three-day-old
-- sighting -- same numbers, opposite truth value.
-- ---------------------------------------------------------------------------------------------

-- LocatorLocate(key, gameTime) -> {src, x, y, z, qi..qr, asOf, ageS, district} or NIL.
-- NIL means NOBODY CAN ANSWER. Never a zeroed table: (0,0,0) is the map origin, a real place, and
-- returning it would turn "we don't know" into a confident wrong answer.
function NCN.LocatorLocate(key, gameTime)
    if _nat.LocatorLocate == nil then return nil end
    local ok, raw = pcall(_nat.LocatorLocate, tostring(key), tonumber(gameTime) or 0.0)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, m = pcall(json.decode, raw)
    if not (okd and type(m) == 'table') or m.src == 'none' then return nil end
    return m
end

-- LocatorNotePlace(key, place) -> bool. Names the fix already on file -- 'home' | 'work' | '' to
-- clear -- leaving position, rung, age and FACING alone. NOT an Observe, and that is the point: an
-- arrival files its position and names it in the same GAME second, and Observe refuses a second
-- write at equal age and equal rung, so that path stored nothing at all.
--
-- FALSE IS A REAL ANSWER: there is no fix to name, or the only one is a schedule prediction.
function NCN.LocatorNotePlace(key, place)
    if not guard() then return false end
    if _nat.LocatorNotePlace == nil then return false end
    if type(key) ~= 'string' or key == '' then return false end
    local ok, took = pcall(_nat.LocatorNotePlace, key, tostring(place or ''))
    return ok and took == true
end

-- LocatorObserve(key, fix) -> bool. `fix` = {x,y,z, qi,qj,qk,qr, src, asOf, district, place}.
-- FALSE IS A REAL ANSWER, not an error: the store refuses the origin, an undated `live`, and any
-- read worse and older than what it already holds.
function NCN.LocatorObserve(key, fix)
    if _nat.LocatorObserve == nil then return false end
    local okj, js = pcall(json.encode, fix or {})
    -- NOT THE SAME ANSWER AS THE STORE SAYING NO. A row carrying a live entity handle throws here,
    -- and returning a bare false made that read as a refusal -- which is how ObserveOne stayed dead
    -- for a whole session while its caller reported "the locator never took their new position".
    if not okj then
        print(('[NCN][locator] %s: could not encode the fix (%s) -- the store was never asked')
              :format(tostring(key), tostring(js)))
        return false
    end
    local ok, took = pcall(_nat.LocatorObserve, tostring(key), js)
    return ok and took == true
end

-- LocatorObserveMany(rows) -> how many were taken. `rows` = array of {key, x,y,z, ...}.
-- ONE crossing for a whole sweep: the per-body call costs an encode, a parse and a boundary crossing
-- each, which is fine for a button and wrong for anything on a timer.
function NCN.LocatorObserveMany(rows)
    if _nat.LocatorObserveMany == nil or type(rows) ~= 'table' or #rows == 0 then return 0 end
    local okj, js = pcall(json.encode, rows)
    if not okj then return 0 end
    local ok, took = pcall(_nat.LocatorObserveMany, js)
    return (ok and tonumber(took)) or 0
end

-- Every key it can answer for, already located. One bridge call for a whole panel.
function NCN.LocatorAll(gameTime)
    if _nat.LocatorAll == nil then return {} end
    local ok, raw = pcall(_nat.LocatorAll, tonumber(gameTime) or 0.0)
    if not ok or type(raw) ~= 'string' or raw == '' then return {} end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or {}
end

-- LocatorRows(vpos) -> LocatorAll's rows now, nearest V first: `dist` from `vpos` (nil when V did not read) and
-- `body` -- 'engine' for a live read, 'copy' for ours placed, nil when no body answered. The debug panels' list.
function NCN.LocatorRows(vpos)
    local rows = NCN.LocatorAll(NCN.GameSeconds())
    local okP, px, py, pz = pcall(function() return vpos.x, vpos.y, vpos.z end)
    if not okP or type(px) ~= 'number' then px = nil end
    for _, r in ipairs(rows) do
        if px then
            local dx, dy, dz = px - (r.x or 0), py - (r.y or 0), (pz or 0) - (r.z or 0)
            r.dist = math.sqrt(dx * dx + dy * dy + dz * dz)
        end
        r.body = (r.src == 'live' and 'engine') or (r.src == 'placed' and 'copy') or nil
    end
    -- An unknown distance sorts last, and never escapes as a number (a 1e9 once reached the web map as a pin).
    table.sort(rows, function(a, b) return (a.dist or math.huge) < (b.dist or math.huge) end)
    return rows
end

-- LocatorNextSlot(key, gameTime) -> {hour,hourExact,x,y,z,spotRef,prose,inSeconds} or NIL.
-- NIL IS THE ORDINARY ANSWER: a phase with one slot has no "next" -- they stay there, which is every
-- character in the shipped bake but Kerry. Do not log it.
function NCN.LocatorNextSlot(key, gameTime)
    if _nat.LocatorNextSlot == nil then return nil end
    local ok, raw = pcall(_nat.LocatorNextSlot, tostring(key), tonumber(gameTime) or 0.0)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or nil
end

--- LocatorCommuters(gameTime) -> { {key, travelling, here{...}, next{...,inSeconds}}, ... }
--- EVERYONE WHO COULD BE DUE TO LEAVE -- a FILTER over the schedule (more than one place to be),
--- never a roster somebody picked. Pick a group instead and a baked character who gains a second slot
--- silently never moves. docs/design/npc-commute.md 2.2b.
---
--- `{}` IS THE ORDINARY ANSWER and `drive` is deliberately absent from every row: cars come from
--- NpcHasCar, and Commute.Rows does that join.
function NCN.LocatorCommuters(gameTime)
    if _nat.LocatorCommuters == nil then return {} end
    local ok, raw = pcall(_nat.LocatorCommuters, tonumber(gameTime) or 0.0)
    if not ok or type(raw) ~= 'string' or raw == '' then return {} end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or {}
end

--- NpcHasCar(npcId, tier) -> Bool. A hash over the id, so it is stable and cannot fail; `tier` is
--- the wealth band and defaults to the ordinary one.
function NCN.NpcHasCar(npcId, tier)
    if _nat.NpcHasCar == nil then return false end
    local ok, v = pcall(_nat.NpcHasCar, tostring(npcId), tostring(tier or ''))
    return (ok and v) and true or false
end

-- LocatorTravellers() -> { key, ... }. ONLY the ones with a journey in flight, normally none.
-- Use this rather than filtering LocatorAll for src=='virtual': that locates EVERY key first (a
-- phase resolve and the whole rung ladder each), which is a population-sized cost to learn that
-- nobody has gone anywhere.
function NCN.LocatorTravellers()
    if _nat.LocatorTravellers == nil then return {} end
    local ok, raw = pcall(_nat.LocatorTravellers)
    if not ok or type(raw) ~= 'string' or raw == '' then return {} end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or {}
end

-- LocatorSetSchedule(key, {prose=, phases={ ['default']={{hour,hourExact,x,y,z,spotRef,prose},...} }})
-- -> bool. A day WE generated; the native always files it as Synthesised, so this can never overwrite
-- one of the 21 authored entries (that refusal is the point -- see EntityLocator::SetSchedule).
-- False = refused: bad json, no phases, every slot dropped, or an authored entry owns the key.
--
-- THE DAY IS STORED FOR YOU. This goes through rtti::ApplySchedule, which writes the locator AND
-- persisted_npcs.schedule, so Rehydrate puts it back on the next load. Do NOT keep a second copy --
-- an earlier version of this comment said you had to, and a caller that believes it now writes one.
--
-- ⚠ AND IT WILL BE OVERWRITTEN. PersonaForge::Load re-fires the places sink EVERY session, so on the
-- first turn with this NPC HostState rebuilds their two-slot work/home day and it replaces whatever
-- you set here -- in the locator and in the column, permanently. Harmless while the sink is the only
-- other producer (it regenerates the same day from the same sheet by the same hash); fatal for a day
-- you spent a model call on. Whoever needs one to STICK has to settle the clobber rule first: a
-- third ScheduleOrigin below Synthesised, so it reads Baked > Synthesised > Derived. See
-- HostState.h and docs/design/npc-sandbox.md §4 Phase D7.
--
-- A STRING PASSES STRAIGHT THROUGH, and that is the case Rehydrate uses: persisted_npcs.schedule
-- already holds exactly this JSON, so decoding it only to re-encode it is work that can only lose
-- (a coordinate's formatting round-tripping through a Lua number for no gain).
function NCN.LocatorSetSchedule(key, entry)
    if _nat.LocatorSetSchedule == nil then return false end
    local es
    if type(entry) == 'string' then
        es = entry
    else
        local oke
        oke, es = pcall(json.encode, entry or {})
        if not oke then return false end
    end
    local ok, set = pcall(_nat.LocatorSetSchedule, tostring(key), es)
    return ok and set == true
end

-- LocatorStartTravel(key, {path={{x,y,z},...}, departT, eta, goalId}) -> bool.
-- `eta` is the game time OF ARRIVAL, not a duration. False = refused: fewer than two path points, or
-- an eta that is not after the departure -- both are teleports wearing a journey's clothes.
function NCN.LocatorStartTravel(key, journey)
    if _nat.LocatorStartTravel == nil then return false end
    local okj, js = pcall(json.encode, journey or {})
    if not okj then return false end
    local ok, started = pcall(_nat.LocatorStartTravel, tostring(key), js)
    return ok and started == true
end

-- LocatorSetAboard(person, vehicleKey) -> bool | nil, why. Seats somebody of ours in a vehicle of ours ('' gets
-- them out where it is). False: no person, or the vehicle is not ours; nil: the native is missing or threw.
function NCN.LocatorSetAboard(person, vehicleKey)
    if _nat.LocatorSetAboard == nil then return nil, 'NCN_LocatorSetAboard not registered -- old DLL?' end
    local ok, r = pcall(_nat.LocatorSetAboard, tostring(person or ''), tostring(vehicleKey or ''))
    if not ok then return nil, 'NCN_LocatorSetAboard threw: ' .. tostring(r) end
    return r == true
end

-- LocatorSetVehicle(person, record, appearance) -> vehicleKey | nil, why. A car of their own from a vehicle record,
-- driven on their car legs; nil with why when refused (no person, not a "Vehicle." record) or the native is missing.
function NCN.LocatorSetVehicle(person, record, appearance)
    if _nat.LocatorSetVehicle == nil then return nil, 'NCN_LocatorSetVehicle not registered -- old DLL?' end
    local ok, r = pcall(_nat.LocatorSetVehicle, tostring(person or ''), tostring(record or ''), tostring(appearance or ''))
    if not ok then return nil, 'NCN_LocatorSetVehicle threw: ' .. tostring(r) end
    if type(r) ~= 'string' or r == '' then return nil, 'refused: no person, or not a Vehicle. record' end
    return r
end

-- LocatorSetWith(member, groupKey) -> bool | nil, why. Puts somebody of ours in a group on foot ('' leaves it
-- where it is); nil: the native is missing or threw.
function NCN.LocatorSetWith(member, groupKey)
    if _nat.LocatorSetWith == nil then return nil, 'NCN_LocatorSetWith not registered -- old DLL?' end
    local ok, r = pcall(_nat.LocatorSetWith, tostring(member or ''), tostring(groupKey or ''))
    if not ok then return nil, 'NCN_LocatorSetWith threw: ' .. tostring(r) end
    return r == true
end

function NCN.LocatorEndTravel(key)
    if _nat.LocatorEndTravel == nil then return false end
    return pcall(_nat.LocatorEndTravel, tostring(key)) == true
end

-- LocatorJourney(key) -> {path, departT, eta, goalId, mode, legs} or NIL when not travelling.
function NCN.LocatorJourney(key)
    if _nat.LocatorJourney == nil then return nil end
    local ok, raw = pcall(_nat.LocatorJourney, tostring(key))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or nil
end

-- TravelSendTo(key, dest, opts) -> ok, why. Planned in the DLL (world/Travel.h): from where the locator
-- has them, along the streets. opts: speedMps, drive, arriveInS (game seconds), goalId ('player' = chase).
function NCN.TravelSendTo(key, dest, opts)
    if _nat.TravelSendTo == nil then return false, 'NCN_TravelSendTo not registered -- old DLL?' end
    -- A SHAPE, NOT A TYPE: the engine's Vector4 is userdata, and a `type == 'table'` guard refused V's own position.
    local okD, x, y, z = pcall(function() return dest.x, dest.y, dest.z end)
    if not okD or type(x) ~= 'number' or type(y) ~= 'number' then return false, 'no destination' end
    dest = { x = x, y = y, z = tonumber(z) or 0.0 }
    opts = opts or {}
    local ok, raw = pcall(_nat.TravelSendTo, tostring(key), dest.x + 0.0, dest.y + 0.0, (dest.z or 0) + 0.0,
                          (tonumber(opts.speedMps) or 0) + 0.0, opts.drive == true,
                          (tonumber(opts.arriveInS) or 0) + 0.0,
                          (type(opts.goalId) == 'string' and opts.goalId ~= '') and opts.goalId or 'player')
    if not ok then return false, 'TravelSendTo threw: ' .. tostring(raw) end
    local okd, r = pcall(json.decode, raw)
    if not okd or type(r) ~= 'table' then return false, 'TravelSendTo answered no JSON' end
    return r.ok == true, r.why
end

-- TravelHome(key, why) -> reply | nil, why. A trip to where their schedule puts them, the quickest way they
-- can go: {ok, why?, mode?, eta?, note?, tried}. why 'already there' when no trip is needed.
function NCN.TravelHome(key, why)
    if _nat.TravelHome == nil then return nil, 'NCN_TravelHome not registered -- old DLL?' end
    local ok, raw = pcall(_nat.TravelHome, tostring(key), tostring(why or ''))
    if not ok then return nil, 'TravelHome threw: ' .. tostring(raw) end
    local okd, r = pcall(json.decode, raw)
    if not okd or type(r) ~= 'table' then return nil, 'TravelHome answered no JSON' end
    return r
end

-- The journey doors (rtti/Natives_TravelDoors.cpp; was Locator.lua): every ending reaches the journey-end listeners
-- as the `travel`/`ended` event, so none can forget to announce itself.

--- WriteEndTravel(key, why) -> was travelling. Their journey ends, nothing filed; announced either way.
function NCN.WriteEndTravel(key, why)
    if _nat.WriteEndTravel == nil then
        print('[NCN][locator] NCN_WriteEndTravel not registered -- old DLL? the journey ends unannounced')
        return NCN.LocatorEndTravel(key)
    end
    local ok, r = pcall(_nat.WriteEndTravel, tostring(key or ''), tostring(why or ''))
    if not ok then print('[NCN][locator] WriteEndTravel threw: ' .. tostring(r)); return false end
    return r == true
end

--- WriteStopTravel(key, why) -> ok, why. Off the road where the trip had them, filed parked so they do not snap back.
function NCN.WriteStopTravel(key, why)
    local t, err = jsonCall('WriteStopTravel', tostring(key or ''), tostring(why or ''))
    if t == nil then return false, err end
    if t.ok ~= true then return false, tostring(t.why or '') end
    return true, nil
end

--- WriteSendHome(key, at, why) -> ok, mode | why. Home the quickest way, from `at` {x, y, z} when given; refused,
--- their fix is dropped so their schedule answers.
function NCN.WriteSendHome(key, at, why)
    local atJson = ''
    if type(at) == 'table' and type(at.x) == 'number' then
        local okE, s = pcall(json.encode, { x = at.x, y = at.y, z = at.z or 0 })
        if not okE then return false, 'the spot would not encode: ' .. tostring(s) end
        atJson = s
    end
    local t, err = jsonCall('WriteSendHome', tostring(key or ''), tostring(why or ''), atJson)
    if t == nil then return false, err end
    if t.ok ~= true then return false, tostring(t.why or '') end
    return true, tostring(t.mode or '?')
end

--- WriteHoldWaiting(key, pos, untilT) -> held. Told to wait for V at `pos` until game second `untilT` (<= 0 = for ever).
function NCN.WriteHoldWaiting(key, pos, untilT)
    if _nat.WriteHoldWaiting == nil then
        print('[NCN][locator] NCN_WriteHoldWaiting not registered -- old DLL? ' .. tostring(key) .. ' is not held')
        return false
    end
    if type(pos) ~= 'table' or type(pos.x) ~= 'number' or type(pos.y) ~= 'number' then
        print('[NCN][locator] ' .. tostring(key) .. ' is not held -- the wait spot has no x, y')
        return false
    end
    local ok, r = pcall(_nat.WriteHoldWaiting, tostring(key or ''), pos.x + 0.0, pos.y + 0.0,
                        (tonumber(pos.z) or 0) + 0.0, (tonumber(untilT) or 0) + 0.0)
    if not ok then print('[NCN][locator] WriteHoldWaiting threw: ' .. tostring(r)); return false end
    return r == true
end

--- WriteBodyDetached(eid) -> handled, reply. A body streamed out: the DLL files it again if its sweep had filed it off
--- that body. Not handled is the ordinary answer for a crowd body; `reply.why` says when it was not. A door that
--- could not be asked is said once per reason, not once per body streaming out.
local _detachUnasked = nil
function NCN.WriteBodyDetached(eid)
    local t, err = jsonCall('WriteBodyDetached', tostring(eid or ''))
    if t == nil then
        if _detachUnasked ~= err then
            _detachUnasked = err
            print('[NCN][locator] a detach was not filed -- ' .. tostring(err))
        end
        return false, { why = err, unasked = true }
    end
    return t.handled == true, t
end

-- ReadPlaceOf(npcId) -> NCN.ReadSpeakerPlace's row for somebody with no body in hand, or nil when nobody can answer.
-- A refusal other than "nobody can answer" is said once per reason (was Locator.Where).
local _placeUnread = nil
function NCN.ReadPlaceOf(npcId)
    if type(npcId) ~= 'string' or npcId == '' then return nil end
    local row, why = NCN.ReadSpeakerPlace(npcId, '')
    if row == nil and why ~= 'nobody can answer' and _placeUnread ~= why then
        _placeUnread = why
        print('[NCN][locator] where ' .. npcId .. ' is was not read -- ' .. tostring(why))
    end
    return row
end

-- SendToV(key, mode) -> reply | nil, why. A trip to V from wherever the locator has them, the quickest way
-- (mode nil/'') or 'foot' | 'car' | 'metro'; by car it is walk, drive, walk: {ok, why?, mode?, eta?}.
function NCN.SendToV(key, mode)
    if _nat.SendToV == nil then return nil, 'NCN_SendToV not registered -- old DLL?' end
    local ok, raw = pcall(_nat.SendToV, tostring(key), tostring(mode or ''))
    if not ok then return nil, 'SendToV threw: ' .. tostring(raw) end
    local okd, r = pcall(json.decode, raw)
    if not okd or type(r) ~= 'table' then return nil, 'SendToV answered no JSON' end
    return r
end

-- ProbeDriveToNode(vehicleKey, nodeHash, useTraffic, speed) -> {ok, why?} | nil, why. Debug only: AIVehicleToNodeCommand
-- to a placed node by its NodeRef hash (a decimal string), for v-bubble.md §4c's traffic question.
function NCN.ProbeDriveToNode(vehicle, node, useTraffic, speed)
    if _nat.ProbeDriveToNode == nil then return nil, 'NCN_ProbeDriveToNode not registered -- old DLL?' end
    local ok, raw = pcall(_nat.ProbeDriveToNode, tostring(vehicle), tostring(node), useTraffic ~= false, tonumber(speed) or 10.0)
    if not ok then return nil, 'ProbeDriveToNode threw: ' .. tostring(raw) end
    local okd, r = pcall(json.decode, raw)
    if not okd or type(r) ~= 'table' then return nil, 'ProbeDriveToNode answered no JSON' end
    return r
end

-- WriteWanted(key, why, want) -> had. Say we want somebody in the world, or that we no longer do.
-- nil when the native is missing: not wanted and could not ask are different answers.
function NCN.WriteWanted(key, why, want)
    if _nat.WriteWanted == nil then return nil end
    local ok, had = pcall(_nat.WriteWanted, tostring(key), tostring(why or ''), want == true)
    if not ok then return nil end
    return had == true
end

-- ReadWanted(key) -> why | nil.
function NCN.ReadWanted(key)
    if _nat.ReadWanted == nil then return nil end
    local ok, s = pcall(_nat.ReadWanted, tostring(key))
    if not ok or type(s) ~= 'string' or s == '' then return nil end
    return s
end

-- ReadWantedKeys() -> { key, ... } in each caller's spelling, or nil when it could not be asked.
function NCN.ReadWantedKeys()
    if _nat.ReadWantedKeys == nil then return nil end
    local ok, raw = pcall(_nat.ReadWantedKeys)
    if not ok then return nil end
    local okd, t = pcall(json.decode, raw)
    return (okd and type(t) == 'table') and t or nil
end

-- WriteBodyClaim(key, what, on) -> bool. what: 'studio' (not released for distance).
function NCN.WriteBodyClaim(key, what, on)
    if _nat.WriteBodyClaim == nil then return false end
    local ok, r = pcall(_nat.WriteBodyClaim, tostring(key), tostring(what), on == true)
    return ok and r == true
end

-- WriteRelease(key, why) -> {ok, why, changed?, filed?} | nil, why. Released in the DLL: filed, deleted,
-- watched; an 'embody' 'released' event says when the body is gone.
function NCN.WriteRelease(key, why)
    if _nat.WriteRelease == nil then return nil, 'NCN_WriteRelease not registered -- old DLL?' end
    local ok, raw = pcall(_nat.WriteRelease, tostring(key), tostring(why or ''))
    if not ok then return nil, 'WriteRelease threw: ' .. tostring(raw) end
    local okd, r = pcall(json.decode, raw)
    if not okd or type(r) ~= 'table' then return nil, 'WriteRelease answered no JSON' end
    return r
end

-- ReadReleasing(key) -> releasing, known.
function NCN.ReadReleasing(key)
    if _nat.ReadReleasing == nil then return false, false end
    local ok, r = pcall(_nat.ReadReleasing, tostring(key))
    if not ok then return false, false end
    return r == true, true
end

-- ReadBubbleEdge() -> metres | nil. How far from V a body of ours may stand before the bubble takes it away.
function NCN.ReadBubbleEdge()
    if _nat.ReadBubbleEdge == nil then return nil end
    local ok, m = pcall(_nat.ReadBubbleEdge)
    if not ok or type(m) ~= 'number' or m <= 0 then return nil end
    return m
end

-- WriteDetached(key, at) -> {filed, why?} | nil, why. A body of theirs streamed out at `at`: filed by the release's rules.
function NCN.WriteDetached(key, at)
    if _nat.WriteDetached == nil then return nil, 'NCN_WriteDetached not registered -- old DLL?' end
    if type(at) ~= 'table' then return nil, 'no position' end
    local ok, raw = pcall(_nat.WriteDetached, tostring(key), (tonumber(at.x) or 0) + 0.0,
                          (tonumber(at.y) or 0) + 0.0, (tonumber(at.z) or 0) + 0.0)
    if not ok then return nil, 'WriteDetached threw: ' .. tostring(raw) end
    local okd, r = pcall(json.decode, raw)
    if not okd or type(r) ~= 'table' then return nil, 'WriteDetached answered no JSON' end
    return r
end

-- WritePresenceReset() -> bool. The session went.
function NCN.WritePresenceReset()
    if _nat.WritePresenceReset == nil then return false end
    local ok, r = pcall(_nat.WritePresenceReset)
    return ok and r == true
end

function NCN.LocatorForget(key)
    if _nat.LocatorForget == nil then return false end
    return pcall(_nat.LocatorForget, tostring(key)) == true
end

function NCN.LocatorClear()
    if _nat.LocatorClear == nil then return false end
    return pcall(_nat.LocatorClear) == true
end

function NCN.LocatorStatus()
    if _nat.LocatorStatus == nil then return 'locator native missing' end
    local ok, raw = pcall(_nat.LocatorStatus)
    return (ok and type(raw) == 'string' and raw ~= '') and raw or 'locator native missing'
end

--- WriteLocatorSweep() -> {seen, tracked, took, dupes, idMisses, cached, usQuery, msScan, msWrite} | nil, why. One
--- sweep of the DLL's tick:locator, now (rtti/Natives_LocatorSweep.cpp, locator-native.md §3).
function NCN.WriteLocatorSweep()
    local t, why = jsonCall('WriteLocatorSweep')
    if t == nil then return nil, why end
    if t.ok ~= true then return nil, tostring(t.why or '') end
    return t
end

--- WriteLocatorScan(rangeM, seconds) -> ok. How far the sweep looks (0 = every streamed NPC) and how often.
function NCN.WriteLocatorScan(rangeM, seconds)
    if _nat.WriteLocatorScan == nil then return false end
    local ok, r = pcall(_nat.WriteLocatorScan, tonumber(rangeM) or 200.0, tonumber(seconds) or 2.0)
    return ok and r == true
end

--- ReadSweptKey(eid) -> the npcId the sweep knows this body by; '' = never swept, refused, our copy, or no DLL.
function NCN.ReadSweptKey(eid)
    if _nat.ReadSweptKey == nil or eid == nil then return '' end
    local ok, r = pcall(_nat.ReadSweptKey, tostring(eid))
    if not ok then print('[NCN][locator] ReadSweptKey threw: ' .. tostring(r)); return '' end
    return type(r) == 'string' and r or ''
end

--- WriteForgetSweptIds() -> ok. Who every body is gets asked again on the next sweep.
function NCN.WriteForgetSweptIds()
    if _nat.WriteForgetSweptIds == nil then return false end
    local ok, r = pcall(_nat.WriteForgetSweptIds)
    return ok and r == true
end

--- ReadBodiesFor(key) -> {{src = 'ours'|'world', eid, distM?}} | nil, why. Every body of this person around V.
function NCN.ReadBodiesFor(key)
    return jsonCall('ReadBodiesFor', tostring(key or ''))
end

-- RoutePath(ax, ay, bx, by, mode) -> { pts = {{x,y},...}, seconds, metres, streets } or NIL.
--
-- A STREET-FOLLOWING POLYLINE, in game coordinates, from the DLL's road graph (13554 nodes / 22945
-- edges, baked from the same survey as tools/route.py and tested for parity against it). Cost is
-- TIME, not distance, so it prefers a fast road over a shorter crawl -- the same reason a satnav
-- sends you round a ring road.
--
-- mode: 'walk' ignores oneway and footpath rules, 'drive' obeys both. Fixed when the graph loads,
-- so the two are separate graphs on the native side and switching costs nothing per call.
-- 'pavement' routes on the crowd's own walking lanes instead, and adds `crossings`.
--
-- NIL when there is no route, when an endpoint is too far from any road, or when the native is
-- absent. Never a straight line dressed as a route: the caller has to know the difference, because
-- falling back is a decision about whether an NPC walks through buildings.
--
-- 2D ON PURPOSE. The survey carries no elevation; callers keep their own endpoint heights.
function NCN.RoutePath(ax, ay, bx, by, mode)
    if _nat.RoutePath == nil then return nil end
    local ok, raw = pcall(_nat.RoutePath, tonumber(ax) or 0.0, tonumber(ay) or 0.0,
                          tonumber(bx) or 0.0, tonumber(by) or 0.0, tostring(mode or 'walk'))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, r = pcall(json.decode, raw)
    if not (okd and type(r) == 'table') or r.ok ~= true then return nil end
    if type(r.pts) ~= 'table' or #r.pts < 2 then return nil end
    return r
end

-- ClassProps(className) -> { {name, type, on}, ... }  every RTTI property, own and inherited.
--
-- WHAT CAN ACTUALLY BE READ, as opposed to what a generated SDK header says is in the struct. The
-- header describes MEMORY; only reflected properties can be found by name, and only those are
-- reachable. Reading `deviceClassName` off 15 device nodes returned nothing, and "not reflected" and
-- "reflected but empty" are different facts that a null result cannot separate.
function NCN.ClassProps(className)
    if _nat.ClassProps == nil then return nil end
    local ok, raw = pcall(_nat.ClassProps, tostring(className or ''))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, r = pcall(json.decode, raw)
    return (okd and type(r) == 'table') and r or nil
end

-- NodeClassesNear(x, y, z, radius, maxClasses) -> { {cls, n, x, y, z, dist}, ... } commonest first.
--
-- WHAT KINDS OF NODE ARE ACTUALLY HERE. The sector hook walks every node setup in every streamed
-- sector and keeps only worldAISpotNode; this reports what the rest of them are, with the nearest of
-- each so you can walk over and look at it.
--
-- It exists so an interior feature is not built on a guessed class name -- device scanning via
-- GetEntitiesAroundObject is measured dead (0 hits in a room full of them), and a wrong node filter
-- fails silently and reads as "there is nothing here".
function NCN.NodeClassesNear(x, y, z, radius, maxClasses)
    if _nat.NodeClassesNear == nil then return nil end
    local ok, raw = pcall(_nat.NodeClassesNear, tonumber(x) or 0.0, tonumber(y) or 0.0,
                          tonumber(z) or 0.0, tonumber(radius) or 40.0,
                          math.floor(tonumber(maxClasses) or 40))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, r = pcall(json.decode, raw)
    return (okd and type(r) == 'table') and r or nil
end

-- NodesOfClassNear(cls, x, y, z, radius, maxCount) -> { {id, x, y, z, dist}, ... } nearest first.
-- The follow-up once NodeClassesNear has named the thing worth looking for.
function NCN.NodesOfClassNear(cls, x, y, z, radius, maxCount)
    if _nat.NodesOfClassNear == nil then return nil end
    local ok, raw = pcall(_nat.NodesOfClassNear, tostring(cls or ''), tonumber(x) or 0.0,
                          tonumber(y) or 0.0, tonumber(z) or 0.0, tonumber(radius) or 40.0,
                          math.floor(tonumber(maxCount) or 24))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, r = pcall(json.decode, raw)
    return (okd and type(r) == 'table') and r or nil
end

-- NodesByRef(needle, x, y, z, radius, maxCount) -> { scanned, resolved, rows = {...} }, nearest first
--
-- THE WORLD SEARCHED BY AUTHORED NAME -- "lift_terminal", "q001_door_v_flat", "elevator_garage".
-- Every other node query answers with hashes, and a hash names a KIND: the same .ent is shared by
-- every lift terminal in the city. The ref is the only per-INSTANCE text there is.
--
-- THE COUNTS ARE PART OF THE ANSWER, not diagnostics. `resolved == 0` means nothing here has readable
-- text at all (an older DLL, or the address hash moved in a game patch); a large `resolved` with no
-- rows means plenty is named and none of it matches. Both hand back an empty list, and they need
-- opposite fixes -- so callers must not treat `#rows == 0` as "it is not here".
--
-- ONE GAME CALL PER NODE IN RADIUS. Keep the radius tight: this is a lookup, not a sweep.
function NCN.NodesByRef(needle, x, y, z, radius, maxCount)
    if _nat.NodesByRef == nil then return nil end
    local ok, raw = pcall(_nat.NodesByRef, tostring(needle or ''), tonumber(x) or 0.0,
                          tonumber(y) or 0.0, tonumber(z) or 0.0, tonumber(radius) or 40.0,
                          math.floor(tonumber(maxCount) or 24))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, r = pcall(json.decode, raw)
    if not (okd and type(r) == 'table') then return nil end
    r.rows = type(r.rows) == 'table' and r.rows or {}
    return r
end

-- NodeCatalogue(x, y, z, radius, maxKinds) -> { scanned, resolved, rows = {...} }, commonest first
--
-- WHAT IS HERE, WITH NOTHING NAMED IN ADVANCE. Every other node query needs a name first -- a class,
-- a template hash, a ref substring -- and that name has to come from a person looking at an inspector.
-- Which makes those tools for CONFIRMING something already known, not for finding out.
--
-- This one names nothing. It groups everything with a readable ref by KIND (`lift_terminal_2` and
-- `lift_terminal_5` are one row) and hands back the vocabulary the place is authored in. That is what
-- a filter gets written out of -- for lifts, for doors, for furniture, for anything -- and it is the
-- difference between "point at the thing and I will match it" and "tell me what is in this room".
function NCN.NodeCatalogue(x, y, z, radius, maxKinds)
    if _nat.NodeCatalogue == nil then return nil end
    local ok, raw = pcall(_nat.NodeCatalogue, tonumber(x) or 0.0, tonumber(y) or 0.0,
                          tonumber(z) or 0.0, tonumber(radius) or 25.0,
                          math.floor(tonumber(maxKinds) or 40))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, r = pcall(json.decode, raw)
    if not (okd and type(r) == 'table') then return nil end
    r.rows = type(r.rows) == 'table' and r.rows or {}
    -- `matched` is how many rows the filter produced BEFORE maxCount truncated them -- the only one
    -- of the three counters that is about the RESULT. Defaulted to #rows for an older DLL that does
    -- not send it, so a caller can always compare the two.
    r.matched = tonumber(r.matched) or #r.rows
    return r
end

-- ---- a navmesh walk, the road to walk in from, the floor (rtti/Natives_NavPath.cpp; was world/NavPath.lua) ----

-- x, y, z of a position table or Vector4; nil when it has no numeric x/y. A missing z reads 0.
local function navXyz(p)
    local t = type(p)
    if t ~= 'table' and t ~= 'userdata' then return nil end
    local x, y, z = p.x, p.y, p.z
    if type(x) ~= 'number' or type(y) ~= 'number' then return nil end
    return x, y, type(z) == 'number' and z or 0.0
end

local function navAnswer(name, ok, raw)
    if not ok or type(raw) ~= 'string' then return nil, name .. ' threw: ' .. tostring(raw) end
    local okd, t = pcall(json.decode, raw)
    if not okd or type(t) ~= 'table' then return nil, name .. ' answered unreadable JSON' end
    return t
end

-- A drawer's answer, its logged lines printed to the console the panel's user is looking at.
local function shown(name, ok, raw)
    local t, why = navAnswer(name, ok, raw)
    for _, line in ipairs(t and type(t.lines) == 'table' and t.lines or {}) do print('[NCN][navpath] ' .. tostring(line)) end
    return t, why
end

--- ReadNavTrace(a, b) -> {ok, why, lengthM?, aOnMesh, bOnMesh, waypoints}. The human navmesh walk a -> b; a failure
--- to ask comes back as ok false with the reason, so a caller reading ok/why needs nothing else.
function NCN.ReadNavTrace(a, b)
    local ax, ay, az = navXyz(a)
    local bx, by, bz = navXyz(b)
    if not ax or not bx then return { ok = false, why = 'need two positions' } end
    local missing = downMissing('ReadNavTrace')
    if missing then return { ok = false, why = missing } end
    local t, why = navAnswer('ReadNavTrace', pcall(_nat.ReadNavTrace, ax, ay, az, bx, by, bz))
    return t or { ok = false, why = why }
end

--- CheckNavStreamed(pos, tolM) -> streamed, why. False over a road, roof or water as well as an unstreamed sector.
function NCN.CheckNavStreamed(pos, tolM)
    local x, y, z = navXyz(pos)
    if not x then return false, 'no position' end
    local missing = downMissing('CheckNavStreamed')
    if missing then return false, missing end
    local t, why = navAnswer('CheckNavStreamed', pcall(_nat.CheckNavStreamed, x, y, z, tonumber(tolM) or 5.0))
    if not t then return false, why end
    if t.streamed == true then return true end
    return false, tostring(t.why or 'not streamed')
end

--- ReadFloorZ(x, y, seedZ) -> z, known, how, dz, why. The walkable deck searched down from seedZ (world/FloorColumn);
--- why is set only when the native could not be asked, so it never reads like "no floor".
function NCN.ReadFloorZ(x, y, seedZ)
    if type(x) ~= 'number' or type(y) ~= 'number' or type(seedZ) ~= 'number' then
        return nil, false, 'none', 0.0, 'no position'
    end
    local missing = downMissing('ReadFloorZ')
    if missing then return nil, false, 'none', 0.0, missing end
    local t, why = navAnswer('ReadFloorZ', pcall(_nat.ReadFloorZ, x, y, seedZ))
    if not t then return nil, false, 'none', 0.0, why end
    if t.known ~= true or type(t.z) ~= 'number' then return nil, false, 'none', 0.0 end
    return t.z, true, tostring(t.how or 'on'), tonumber(t.dz) or 0.0
end

--- ReadRoadsNear(pos, radiusM) -> { {x, y, z, distM, dzM, bearingDeg, compass}, ... } nearest first | nil, why.
function NCN.ReadRoadsNear(pos, radiusM)
    local x, y, z = navXyz(pos)
    if not x then return nil, 'no position' end
    local missing = downMissing('ReadRoadsNear')
    if missing then return nil, missing end
    local t, why = navAnswer('ReadRoadsNear', pcall(_nat.ReadRoadsNear, x, y, z, tonumber(radiusM) or 60.0))
    if not t or type(t.roads) ~= 'table' then return nil, why or 'ReadRoadsNear answered no roads list' end
    return t.roads
end

--- ReadBestRoad(pos, radiusM, towards) -> road | nil, why, asked. The road with the shortest walk to pos, on the side
--- `towards` ({x, y}, the way they come from) points first. asked false = could not ask, never "no road".
function NCN.ReadBestRoad(pos, radiusM, towards)
    local x, y, z = navXyz(pos)
    if not x then return nil, 'no position', false end
    local missing = downMissing('ReadBestRoad')
    if missing then return nil, missing, false end
    local dx, dy = navXyz(towards)
    local t, why = navAnswer('ReadBestRoad', pcall(_nat.ReadBestRoad, x, y, z, tonumber(radiusM) or 60.0,
                                                   dx or 0.0, dy or 0.0, dx ~= nil))
    if not t then return nil, why, false end
    if type(t.road) ~= 'table' then return nil, tostring(t.why or 'no road'), true end
    return t.road, nil, true
end

--- ReadRoadAlong(from, roadM, capM, walk) -> pick | nil, why, tried. A point roadM metres along the road V is beside,
--- within capM (default 150) straight of V; walk = only one whose pavement V can walk to. tried.start = that road.
function NCN.ReadRoadAlong(from, roadM, capM, walk)
    local x, y, z = navXyz(from)
    if not x then return nil, 'no position', {} end
    local missing = downMissing('ReadRoadAlong')
    if missing then return nil, missing, {} end
    local t, why = navAnswer('ReadRoadAlong', pcall(_nat.ReadRoadAlong, x, y, z, tonumber(roadM) or 60.0,
                                                    tonumber(capM) or 0.0, walk == true))
    if not t then return nil, why, {} end
    local tried = type(t.tried) == 'table' and t.tried or {}
    tried.start = t.start
    if type(t.pick) ~= 'table' then return nil, tostring(t.why or 'no point along the road'), tried end
    return t.pick, nil, tried
end

--- ShowNavPath(a, b) -> {ok, why, lengthM?, markers} | nil, why. The walk a -> b on V's map, one marker per waypoint.
function NCN.ShowNavPath(a, b)
    local ax, ay, az = navXyz(a)
    local bx, by, bz = navXyz(b)
    if not ax or not bx then return nil, 'need two positions' end
    local missing = downMissing('ShowNavPath')
    if missing then return nil, missing end
    return shown('ShowNavPath', pcall(_nat.ShowNavPath, ax, ay, az, bx, by, bz))
end

--- ShowNearestRoad() -> {ok, why, lengthM?, markers} | nil, why. V's walk to the nearest road node, on the map.
function NCN.ShowNearestRoad()
    local missing = downMissing('ShowNearestRoad')
    if missing then return nil, missing end
    return shown('ShowNearestRoad', pcall(_nat.ShowNearestRoad))
end

--- ShowRoadsNear(radiusM) -> {roads, picked} | nil, why. Every road node near V on the map, with its walk's verdict.
function NCN.ShowRoadsNear(radiusM)
    local missing = downMissing('ShowRoadsNear')
    if missing then return nil, missing end
    return shown('ShowRoadsNear', pcall(_nat.ShowRoadsNear, tonumber(radiusM) or 60.0))
end

--- DropNavMarkers() -> count | nil, why. The walk and road markers off V's map, ours only.
function NCN.DropNavMarkers()
    local missing = downMissing('DropNavMarkers')
    if missing then return nil, missing end
    local t, why = navAnswer('DropNavMarkers', pcall(_nat.DropNavMarkers))
    if not t then return nil, why end
    return tonumber(t.dropped) or 0
end

-- KerbLane(x, y, dx, dy, maxM) -> { x, y, width, lanes, spread, dist, group, lane, laneId } or NIL.
-- `lane` is the archive index (-1 on an old bake); `laneId` the engine's lane UID, '' on an old bake.
--
-- THE KERBSIDE LANE of the carriageway running (dx,dy) near (x,y) -- where the edge of the road is,
-- so a car can park at it and a body can stand off it.
--
-- THIS CANNOT BE DONE BY OFFSETTING FROM A ROUTE POINT, which is what it replaces. data/road_map.json
-- is 48% single game lanes and 52% OSM whole-road centrelines, so the distance from a route point to
-- the kerb is half a lane (~2.5m) on one and half a six-lane carriageway (~15m) on the other. The
-- constant that used to do this job was 4.0m, invented, and it parked a car in the middle of the road.
--
-- `width` is CDPR's own -- 5.0m is Night City's standard lane. `lanes` and `spread` are the sanity
-- check worth reading: N lanes of one carriageway spread about (N-1) widths, and anything else means
-- the answer is about a road nobody is driving on.
--
-- NIL when no carriageway runs that way within maxM, or the native/bake is absent. Never a guess:
-- the caller has to know the difference, because the fallback is standing in traffic.
function NCN.KerbLane(x, y, dx, dy, maxM)
    if _nat.KerbLane == nil then return nil end
    local ok, raw = pcall(_nat.KerbLane, tonumber(x) or 0.0, tonumber(y) or 0.0,
                          tonumber(dx) or 0.0, tonumber(dy) or 0.0, tonumber(maxM) or 40.0)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, r = pcall(json.decode, raw)
    if not (okd and type(r) == 'table') or r.ok ~= true then return nil end
    return r
end

-- ReadRoadBarrier(x, y, depthM, maxM) -> { cx, cy, cz, ax, ay, yaw, halfAcross, halfAlong, halfUp,
-- group, lanesThisWay, lanesOtherWay, laneIds } | nil, why. A box across the road nearest (x,y), for
-- a crowd null area: Box local X across, Y along, Z up; feed `yaw` to EulerAngles.new(0, 0, yaw).
function NCN.ReadRoadBarrier(x, y, depthM, maxM)
    if _nat.ReadRoadBarrier == nil then return nil, 'NCN_ReadRoadBarrier not registered -- old DLL?' end
    local ok, raw = pcall(_nat.ReadRoadBarrier, tonumber(x) or 0.0, tonumber(y) or 0.0,
                          tonumber(depthM) or 10.0, tonumber(maxM) or 40.0)
    if not ok then return nil, 'NCN_ReadRoadBarrier threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'no lane bake loaded' end
    local okd, r = pcall(json.decode, raw)
    if not (okd and type(r) == 'table') then return nil, 'unparseable answer' end
    if r.ok ~= true then return nil, tostring(r.error) end
    return r
end

-- NCN.WorldFeedWanted / NCN.WorldFeedPush were here. The map's frame is assembled entirely in the
-- DLL now, off the outfit tick (rtti/Natives_World.cpp PumpWorldFeed), so neither has a caller.

--- HAS THE BROWSER PANEL EDITED THE CONFIG. The DLL bumps a counter on every accepted
--- /api/set; init.lua polls this and reconfigures when it moves, which is the entire mechanism by
--- which a setting changed in the browser reaches a running game.
---
--- THIS WRAPPER WAS MISSING TOO -- the second time, after WorldFeedWanted above, and it failed the
--- same silent way: init.lua's `pcall(function() return NCN.ConfigGeneration() end)` turned the call
--- on a nil field into `ok = false`, the poll block never ran, and a browser edit wrote the file and
--- stopped there. Nothing logged, because "the generation has not moved" is the ordinary answer.
---
--- NIL ON ABSENCE, not 0. Zero is a REAL generation (nothing has been edited yet), so returning it
--- would make a dead bridge indistinguishable from a quiet one -- which is exactly the ambiguity
--- that hid this for as long as it did. The caller reports the nil once and stops polling.
---@return integer|nil
function NCN.ConfigGeneration()
    if _nat.ConfigGeneration == nil then return nil end
    local ok, gen = pcall(_nat.ConfigGeneration)
    if not ok or type(gen) ~= 'number' then return nil end
    return gen
end

--- THE CONFIG AS THE GAME READS IT: config.defaults.json with r6\config\nightcitynet\config.user.json
--- merged over it, as JSON text. Lua cannot open the user file (CET's sandbox stops at the mod
--- folder), so every Lua read of a setting comes through here, never an io.open of the defaults --
--- that file is what ships, not what the player set. nil, why when the native is absent or the
--- defaults did not read; the caller runs on its own defaults and says so.
---@return string|nil, string|nil
function NCN.ReadConfig()
    if _nat.ReadConfig == nil then return nil, 'NCN_ReadConfig missing (stale DLL)' end
    local ok, raw = pcall(_nat.ReadConfig)
    if not ok then return nil, 'NCN_ReadConfig threw: ' .. tostring(raw) end
    if type(raw) ~= 'string' or raw == '' then return nil, 'config.defaults.json could not be read' end
    return raw
end

--- The newest generation whose edit needs the host rebuilt (0 = none). NIL on absence, for the same
--- reason as ConfigGeneration: the caller must rebuild when it cannot ask, never skip.
---@return integer|nil
function NCN.ReadConfigReloadGeneration()
    if _nat.ReadConfigReloadGeneration == nil then return nil end
    local ok, gen = pcall(_nat.ReadConfigReloadGeneration)
    if not ok then
        print('[NCN][config] ReadConfigReloadGeneration threw, rebuilding: ' .. tostring(gen))
        return nil
    end
    if type(gen) ~= 'number' then return nil end
    return gen
end

--- EDIT ONE SETTING, through the same ConfigApi::SetValue the browser panel's /api/set uses.
---
--- The ImGui panels used to rewrite data/config.json in Lua. cet/lib/json.lua encodes objects with
--- pairs(), so every write reshuffled the file -- and the browser panel's schema is a WALK of that
--- file, so its field order IS the file order, and `_comment_<section>` only reads as a section's
--- help while it sits beside what it documents. Nothing validated the key or the type either, and
--- Config.cpp reads with typed .value(), so a number that became a string fell back to its default
--- and the knob silently stopped working.
---
--- `valueJson` is JSON TEXT, not a typed parameter, because a setting may be a bool, a number, a
--- string or an object and a RED4ext param is typed one way: 'true', '3.5', '"run"'.
---
--- Returns the DLL's own result table so a refusal keeps its reason. `nil` means the native is
--- absent -- a rebuilt DLL and a full restart, not a config problem.
---@param dottedId string
---@param valueJson string
---@return table|nil  { ok, error?, value?, applies?, generation? }
function NCN.ConfigSet(dottedId, valueJson)
    if _nat.ConfigSet == nil then return nil end
    local ok, raw = pcall(_nat.ConfigSet, tostring(dottedId), tostring(valueJson))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okD, r = pcall(function() return require('lib/json').decode(raw) end)
    if not okD or type(r) ~= 'table' then return nil end
    return r
end

--- ...and the other direction: tell the DLL which generation we have actually applied, once BOTH
--- halves are reconfigured. The panel shows the gap between this and the generation above as
--- "applying", so a game paused on a load screen stops claiming your edit is live.
---@param generation integer
---@return boolean
function NCN.ConfigApplied(generation)
    if _nat.ConfigApplied == nil then return false end
    local ok = pcall(_nat.ConfigApplied, math.floor(tonumber(generation) or 0))
    return ok
end

-- PoiNear(x, y, z, radius, maxCount, kindsCsv, namedOnly) -> { {kind,label,tag,x,y,z,dist}, ... } or NIL.
--
-- `namedOnly` KEEPS ONLY THE PREMISES -- the map-pin rows, the ones with a real name. Without it the
-- cap lands entirely on set dressing: within 1200m of V's flat there are 1,166 `bar` rows and the
-- first named one ranks 49th, so asking for 24 returns 24 barstools whatever you do with the result.
--
-- BAKED, NOT STREAMED, and that is the whole reason this is worth a wrapper. The grid is a file the
-- DLL loads once (115k records off the offline sector dump), so it answers for a point the game has
-- not loaded -- where a raycast has no collision to hit and there are no bodies to look at. It is the
-- only height source that works at the edge of the streaming bubble.
--
-- `radius` IS 3D (PoiGrid.cpp sums dz into the score), so a query seeded with a wrong z silently
-- excludes the right answers: from a balcony 100m up, street-level POIs are 100m away in z alone.
-- Ask for a radius that covers the height you might be wrong by, then rank the results yourself in
-- plan view -- each record carries its own x/y/z.
function NCN.PoiNear(x, y, z, radius, maxCount, kindsCsv, namedOnly)
    if _nat.PoiNear == nil then return nil end
    local ok, raw = pcall(_nat.PoiNear, tonumber(x) or 0.0, tonumber(y) or 0.0, tonumber(z) or 0.0,
                          tonumber(radius) or 60.0, math.floor(tonumber(maxCount) or 24),
                          tostring(kindsCsv or ''), namedOnly and true or false)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, r = pcall(json.decode, raw)
    if not (okd and type(r) == 'table') then return nil end
    return r
end

function NCN.RouteStatus()
    if _nat.RouteStatus == nil then return 'route native missing' end
    local ok, raw = pcall(_nat.RouteStatus)
    return (ok and type(raw) == 'string' and raw ~= '') and raw or 'route native missing'
end

-- ---------------------------------------------------------------------------------------------
-- GRAPH FACT STORE CRUD (the debug panel). The LadybugDB graph mirror keeps set-valued facts as
-- edges, so unlike npc_facts (one row per subject+key) two siblings both survive. These author the
-- in-memory graph directly (created on first write) and it co-saves with the snapshot.
-- ---------------------------------------------------------------------------------------------

-- GetGraphFacts(npcId) -> decoded { npcId, facts[] }.
function NCN.GetGraphFacts(npcId)
    if _nat.GetGraphFacts == nil then
        print('[NightCityNet] NCN_GetGraphFacts native missing — DLL not reloaded? (needs a full restart)')
        return nil
    end
    if type(npcId) ~= 'string' or npcId == '' then return nil end
    local ok, raw = pcall(_nat.GetGraphFacts, npcId)
    if not ok or type(raw) ~= 'string' or raw == '' then
        print('[NightCityNet] NCN.GetGraphFacts failed: ' .. tostring(raw))
        return nil
    end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or nil
end

-- GetTokenStats(npcId) -> decoded { valid, system, history, user, replyCap, promptTotal,
-- conversationLimit, modelWindow }. The LAST turn's estimated prompt sizes (chars/4, ~10% high).
function NCN.GetTokenStats(npcId)
    if _nat.GetTokenStats == nil then
        print('[NightCityNet] NCN_GetTokenStats native missing - DLL not reloaded? (needs a full restart)')
        return nil
    end
    if type(npcId) ~= 'string' or npcId == '' then return nil end
    local ok, raw = pcall(_nat.GetTokenStats, npcId)
    if not ok or type(raw) ~= 'string' or raw == '' then
        print('[NightCityNet] NCN.GetTokenStats failed: ' .. tostring(raw))
        return nil
    end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or nil
end

-- ---------------------------------------------------------------------------------------------
-- VECTOR SEARCH (debug harness). One usearch index, exact search, two scopes:
--   1 = the selected NPC's memories, 2 = the world-name corpus (named regions + humanized keys).
-- The embedder is a PLACEHOLDER (hashed bag-of-words, not semantic) until a model is chosen -- the
-- responses carry placeholder=true and the panel says so. See docs/research/usearch-vector-search.md.
-- ---------------------------------------------------------------------------------------------

-- VectorBuild(npcId) -> decoded { ok, rows, memories, places, dims, buildMs, megabytes, embedder }.
function NCN.VectorBuild(npcId)
    if _nat.VectorBuild == nil then
        print('[NightCityNet] NCN_VectorBuild native missing - DLL not reloaded? (needs a full restart)')
        return nil
    end
    local ok, raw = pcall(_nat.VectorBuild, npcId or '')
    if not ok or type(raw) ~= 'string' or raw == '' then
        print('[NightCityNet] NCN.VectorBuild failed: ' .. tostring(raw))
        return nil
    end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or nil
end

-- VectorSearch(scope, query, k) -> decoded { hits[{id,similarity,text,key}], lexical[], searchMs }.
-- `lexical` is the SAME query through the shipping lexical scorer (scope 1 only), so the two
-- rankings can be read side by side -- the plan is to FUSE them, not to swap one for the other.
function NCN.VectorSearch(scope, query, k)
    if _nat.VectorSearch == nil then
        print('[NightCityNet] NCN_VectorSearch native missing - DLL not reloaded? (needs a full restart)')
        return nil
    end
    if type(query) ~= 'string' or query == '' then return nil end
    local ok, raw = pcall(_nat.VectorSearch, scope or 1, query, k or 8)
    if not ok or type(raw) ~= 'string' or raw == '' then
        print('[NightCityNet] NCN.VectorSearch failed: ' .. tostring(raw))
        return nil
    end
    local okd, m = pcall(json.decode, raw)
    return (okd and type(m) == 'table') and m or nil
end

-- GraphFactAdd(npcId, subject, type, key, value, certainty) -> bool.
-- type routes the shape: relationship/preference are set-valued (edges accrue), else scalar (upsert).
function NCN.GraphFactAdd(npcId, subject, ftype, key, value, certainty)
    if _nat.GraphFactAdd == nil then
        print('[NightCityNet] NCN_GraphFactAdd native missing — DLL not reloaded? (needs a full restart)')
        return false
    end
    if type(npcId) ~= 'string' or npcId == '' then return false end
    local ok, r = pcall(_nat.GraphFactAdd, npcId, subject or '', ftype or 'situation',
                        key or '', value or '', certainty or 'explicit', 0)
    if not ok then
        print('[NightCityNet] NCN.GraphFactAdd failed: ' .. tostring(r))
        return false
    end
    return r == true
end

-- GraphFactDelete(npcId, subject, key, value) -> rows removed. Empty value removes every fact with
-- that (subject,key); a set value removes just that one.
function NCN.GraphFactDelete(npcId, subject, key, value)
    if _nat.GraphFactDelete == nil then
        print('[NightCityNet] NCN_GraphFactDelete native missing — DLL not reloaded? (needs a full restart)')
        return 0
    end
    if type(npcId) ~= 'string' or npcId == '' then return 0 end
    local ok, n = pcall(_nat.GraphFactDelete, npcId, subject or '', key or '', value or '')
    if not ok then
        print('[NightCityNet] NCN.GraphFactDelete failed: ' .. tostring(n))
        return 0
    end
    return tonumber(n) or 0
end

-- ProfileRoster() -> alphabetically sorted {npcId,name} rows from the resolver's own profile index.
function NCN.ProfileRoster()
    if _nat.ProfileRoster == nil then
        print('[NightCityNet] NCN_ProfileRoster native missing — DLL not rebuilt? (needs a full restart)')
        return nil
    end
    local ok, raw = pcall(_nat.ProfileRoster)
    if not ok or type(raw) ~= 'string' or raw == '' then
        print('[NightCityNet] NCN.ProfileRoster failed: ' .. tostring(raw))
        return nil
    end
    local okd, rows = pcall(json.decode, raw)
    if not okd or type(rows) ~= 'table' then
        print('[NightCityNet] NCN.ProfileRoster: bad JSON from the native')
        return nil
    end
    return rows
end

-- ReachCircle(npcId) -> { {id, name}, ... } | nil, why. Who this NPC holds a `knows` edge to, with
-- an id of their own -- the reach-out verb's list. nil is "could not ask", never an empty circle.
function NCN.ReachCircle(npcId)
    if _nat.ReachCircle == nil then return nil, 'NCN_ReachCircle native missing (DLL not rebuilt?)' end
    if type(npcId) ~= 'string' or npcId == '' then return nil, 'no npcId' end
    local ok, raw = pcall(_nat.ReachCircle, npcId)
    if not ok or type(raw) ~= 'string' then return nil, 'ReachCircle threw: ' .. tostring(raw) end
    local okd, rows = pcall(json.decode, raw)
    if not okd or type(rows) ~= 'table' then return nil, 'ReachCircle returned no list' end
    return rows
end

-- MintPerson(voucherId, voucherName, name, hint, trade, relation, sex)
--   -> { ok, existed, npcId, name, why } | nil, why.
-- The person an NPC just named, made on the spot: deterministic on (voucher, name). `trade` is the
-- archetype id the line named or ''; `relation` what they are to the voucher (colleague | friend |
-- relative | neighbour | acquaintance | ex | lover), '' = acquaintance; `sex` female | male when
-- the conversation said it, '' = read off `hint`, else drawn.
function NCN.MintPerson(voucherId, voucherName, name, hint, trade, relation, sex)
    if _nat.MintPerson == nil then return nil, 'NCN_MintPerson native missing (DLL not rebuilt?)' end
    if type(voucherId) ~= 'string' or voucherId == '' then return nil, 'no voucher' end
    if type(name) ~= 'string' or name == '' then return nil, 'no name' end
    local ok, raw = pcall(_nat.MintPerson, voucherId, tostring(voucherName or ''), name,
                          tostring(hint or ''), tostring(trade or ''), tostring(relation or ''),
                          tostring(sex or ''))
    if not ok or type(raw) ~= 'string' then return nil, 'MintPerson threw: ' .. tostring(raw) end
    local okd, r = pcall(json.decode, raw)
    if not okd or type(r) ~= 'table' then return nil, 'MintPerson returned no result' end
    return r
end

-- BodyFor(npcId, archetype, sex) -> { record, appearance, via } | nil, why. The body a made person
-- would wear; `record` '' when nothing fits. Deterministic on the npcId.
function NCN.BodyFor(npcId, archetype, sex)
    if _nat.BodyFor == nil then return nil, 'NCN_BodyFor native missing (DLL not rebuilt?)' end
    if type(npcId) ~= 'string' or npcId == '' then return nil, 'no npcId' end
    local ok, raw = pcall(_nat.BodyFor, npcId, tostring(archetype or ''), tostring(sex or ''))
    if not ok or type(raw) ~= 'string' then return nil, 'BodyFor threw: ' .. tostring(raw) end
    local okd, r = pcall(json.decode, raw)
    if not okd or type(r) ~= 'table' then return nil, 'BodyFor returned no result' end
    return r
end

-- TradeCandidates() -> { {id, label, hint}, ... } | nil, why. The trades as resolver rows.
function NCN.TradeCandidates()
    if _nat.TradeCandidates == nil then return nil, 'NCN_TradeCandidates native missing (DLL not rebuilt?)' end
    local ok, raw = pcall(_nat.TradeCandidates)
    if not ok or type(raw) ~= 'string' then return nil, 'TradeCandidates threw: ' .. tostring(raw) end
    local okd, rows = pcall(json.decode, raw)
    if not okd or type(rows) ~= 'table' then return nil, 'TradeCandidates returned no list' end
    return rows
end

-- ---- who a body is (context-build-native.md §7; was cet/identity/Identity.lua) --------------------
local _identitySaid = false

--- NpcIdOf(body) -> npcId, name. The key memory, facts, voice and mood are filed under; '' with no body.
--- A body the read refuses is anon_<eid>, keyed on the body: never a guessed character.
function NCN.NpcIdOf(body)
    if not IsDefined(body) then return '', '' end
    local eid = eidMod().Of(body)
    if not eid then return 'unknown_npc', '' end
    if _nat.ReadNpcIdentity == nil then
        if not _identitySaid then
            _identitySaid = true
            print('[NCN][id] NCN_ReadNpcIdentity unavailable -- rebuild the DLL. Keying every body on itself.')
        end
        return 'anon_' .. eid, ''
    end
    local ok, raw = pcall(_nat.ReadNpcIdentity, eid)
    local okd, t = pcall(function() return json.decode(ok and raw or '') end)
    if not okd or type(t) ~= 'table' or type(t.npcId) ~= 'string' or t.npcId == '' then return 'anon_' .. eid, '' end
    return t.npcId, type(t.name) == 'string' and t.name or ''
end

--- BodyName(body) -> the game's name for it, '' when it never said.
function NCN.BodyName(body)
    if not IsDefined(body) or _nat.ReadBodyName == nil then return '' end
    local eid = eidMod().Of(body)
    if not eid then return '' end
    local ok, s = pcall(_nat.ReadBodyName, eid)
    return (ok and type(s) == 'string') and s or ''
end

--- IsIdProvisional(npcId) -> provisional, known. Did the last derivation of this id rest on a signal that was
--- unreadable, so the body may key differently once it streams in?
function NCN.IsIdProvisional(npcId)
    if type(npcId) ~= 'string' or _nat.ReadIdProvisional == nil then return false, false end
    local ok, v = pcall(_nat.ReadIdProvisional, npcId)
    if not ok or (v ~= '1' and v ~= '0') then return false, false end
    return v == '1', true
end

--- IsDefaultSheet(path) -> the fallback sheet every unauthored body lands on, by its stem (the loader's IsDefaultProfile).
function NCN.IsDefaultSheet(path)
    return ((path:match('[^/\\]+$') or path):lower():match('^default%.[^.]+$')) ~= nil
end

--- HasProfile(npcId, name) -> has, known. Did somebody WRITE this character a file? The default sheet is nobody's;
--- `known` false when the loader could not be asked, which a caller must not read as "no".
function NCN.HasProfile(npcId, name)
    local p = NCN.GetProfile(npcId or '', name or '')
    if type(p) ~= 'table' or type(p.path) ~= 'string' then return false, false end
    if p.path == '' then return false, true end
    return not NCN.IsDefaultSheet(p.path), true
end

--- AuthoredProfile(body) -> the authored profile table for this body, or nil when nobody wrote one.
function NCN.AuthoredProfile(body)
    local id, name = NCN.NpcIdOf(body)
    if id == '' then return nil end
    local p = NCN.GetProfile(id, name)
    if type(p) ~= 'table' or type(p.path) ~= 'string' or p.path == '' then return nil end
    if NCN.IsDefaultSheet(p.path) then return nil end   -- a generated sheet is not a file
    return type(p.profile) == 'table' and p.profile or nil
end

-- CanonicalNpcId(anyKey) -> the authored profile's one durable id, or nil when nobody answers.
function NCN.CanonicalNpcId(anyKey)
    if type(anyKey) ~= 'string' or anyKey == '' then return nil end
    if _nat.CanonicalNpcId == nil then
        print('[NightCityNet] NCN_CanonicalNpcId native missing — DLL not rebuilt? (needs a full restart)')
        return nil
    end
    local ok, id = pcall(_nat.CanonicalNpcId, anyKey)
    if not ok or type(id) ~= 'string' then
        print('[NightCityNet] NCN.CanonicalNpcId failed: ' .. tostring(id))
        return nil
    end
    return id ~= '' and id or nil
end

-- GetProfile(npcId, name) -> decoded { npcId, name, path, isFallback, profile }.
-- The persona file the DLL ACTUALLY loads for this NPC. Do NOT re-derive the filename here: the
-- loader tries <npcId>, THEN <sanitizedDisplayName>, THEN the default sheet, and a Lua copy
-- that dropped the middle step is precisely why the mind panel used to cry "FALLBACK" over an NPC
-- whose persona was loading perfectly. Ask the loader; don't imitate it.
function NCN.GetProfile(npcId, name)
    if _nat.GetProfile == nil then
        print('[NightCityNet] NCN_GetProfile native missing — DLL not reloaded? (needs a full restart)')
        return nil
    end
    if type(npcId) ~= 'string' then npcId = '' end
    if type(name)  ~= 'string' then name  = '' end
    if npcId == '' and name == '' then return nil end
    local ok, raw = pcall(_nat.GetProfile, npcId, name)
    if not ok or type(raw) ~= 'string' or raw == '' then
        print('[NightCityNet] NCN.GetProfile failed: ' .. tostring(raw))
        return nil
    end
    local okd, p = pcall(json.decode, raw)
    if not okd or type(p) ~= 'table' then
        print('[NightCityNet] NCN.GetProfile: bad JSON from the native')
        return nil
    end
    return p
end

-- NCN.RecordEvent IS GONE (2026-08-26), and so is the native behind it.
--
-- It wrote one durable row for one NPC, and `Events.Emit` called it once per witness. The door
-- (NCN.Event, above) does that now -- one call per EVENT, with the registry deciding the audience
-- and rendering each row for its reader. Nothing had called this since the wiring commit.
--
-- REMOVED RATHER THAN LEFT UNUSED, which is the whole point. A registered native is reachable from
-- the CET console and from any new module, so leaving it standing meant there were still two ways
-- into the durable channel -- one of them bypassing the audience rule, the debounce and the
-- per-reader render entirely. That is the shape docs/design/event-bus.md exists to end, and an
-- unused second door is exactly how it comes back.
--
-- Writing an event row from Lua goes through NCN.Event. There is no other way, on purpose.

-- ---------------------------------------------------------------------------------------------
-- PanelEvent(tbl) — put a world event on the browser's live feed (/api/events).
--
-- DIAGNOSTIC ONLY, and deliberately one generic door rather than a call per event type. The panel
-- builds its filter chips from the types it has actually SEEN (web/views/status.js renderChips), so
-- a type added to data/event_types.json tomorrow appears there on its own the first time it fires --
-- no native change, no JS change, no registration anywhere. That is the whole reason this takes an
-- opaque table instead of named parameters.
--
-- `type` is what the panel groups on. Everything else renders as the line: a payload that reduces to
-- ONE string field renders as that string, so keep the summary in one field rather than spreading it
-- over three and getting a JSON dump in the feed.
--
-- Never load-bearing: an event's memory and ring have already landed by the time this is called, and
-- a failure here costs a line in a browser nobody may have open.
-- ---------------------------------------------------------------------------------------------
-- ---------------------------------------------------------------------------------------------
-- Event(spec) — THE ONE DOOR. Registry, debounce, ring, durable rows and the panel line, in that
-- order, behind a single crossing. See docs/design/event-bus.md.
--
--   spec = { type = 'money.transfer', payload = {...}, perceivers = { npcId, ... }, location = '' }
--
-- Returns a table: { ok, ring, rows, suppressed, audience }. `audience` comes BACK because the
-- reaction channel ends in Lua, which drives the reactor's body, and recomputing it there would be a
-- second audience rule.
--
-- nil when the native is missing, which a caller must tell from `ok = false`: one is "this build has
-- no door", the other is "the door refused this event".
-- ---------------------------------------------------------------------------------------------
local _noDoorSaid = false
function NCN.Event(spec)
    -- A BUILD WITH NO DOOR SWALLOWS EVERY WORLD EVENT, so it says so -- ONCE, because the alternative
    -- is a line per emit forever. This is not hypothetical: `deploy.ps1 -LuaOnly` ships this file and
    -- data/event_types.json into a RUNNING game whose DLL is still the old one, and natives only
    -- appear on a full restart (hazard 2). Silently, that means no death, trade, pose or payment
    -- reaches memory or the ring, and checkNatives() stays happy because StartTurn still resolves.
    if _nat.Event == nil then
        if not _noDoorSaid then
            _noDoorSaid = true
            print('[NightCityNet] NCN_Event is MISSING -- this DLL predates the event door. '
                  .. 'No world event will be recorded until a full restart. (said once)')
        end
        return nil
    end
    if type(spec) ~= 'table' or type(spec.type) ~= 'string' or spec.type == '' then
        print('[NightCityNet] NCN.Event: needs a table with a non-empty `type` -- nothing emitted')
        return nil
    end
    local okJ, blob = pcall(function() return require('lib/json').encode(spec) end)
    if not okJ or type(blob) ~= 'string' then
        print('[NightCityNet] NCN.Event: payload would not encode -- nothing emitted')
        return nil
    end
    local okC, raw = pcall(_nat.Event, blob)
    if not okC or type(raw) ~= 'string' or raw == '' then
        print('[NightCityNet] NCN.Event failed for "' .. spec.type .. '"')
        return nil
    end
    -- A REPLY WE CANNOT READ IS NOT AN EMPTY ANSWER. Bound and reported: this used to swallow, so a
    -- door that answered garbage looked exactly like a door that refused the event.
    local okD, res = pcall(function() return require('lib/json').decode(raw) end)
    if not okD or type(res) ~= 'table' then
        print('[NightCityNet] NCN.Event: unreadable reply for "' .. spec.type .. '": '
              .. tostring(raw):sub(1, 80))
        return nil
    end
    return res
end

--- Emit(name, payload) -> rows. A producer's event: a type and a payload of figures, with the routing
--- ids (`actorEid`, `atEid`, `<participant>Eid`) beside them. Who perceives it, the prose and the log
--- line are the DLL's (events-to-native.md §8). GAME THREAD; inside an engine callback use EmitLater.
---@return integer rows  durable rows written; 0 = nobody perceived it, or it was refused
function NCN.Emit(name, payload)
    if type(payload) ~= 'table' then
        print('[NCN][event] Emit("' .. tostring(name) .. '", ...) needs a TYPE and a PAYLOAD TABLE')
        return 0
    end
    local res = NCN.Event({ type = name, payload = payload })
    return (type(res) == 'table' and res.ok ~= false and not res.suppressed) and (tonumber(res.rows) or 0) or 0
end

--- EmitLater(name, payload) -> queued. Emit, dispatched on the DLL's next live tick: for a producer
--- inside an engine callback, where the witness scan may not run. A session end drops the queue.
local _noLaterSaid = false
function NCN.EmitLater(name, payload)
    if _nat.EventLater == nil then
        if not _noLaterSaid then
            _noLaterSaid = true
            print('[NightCityNet] NCN_EventLater is MISSING -- old DLL; queued events are lost until a full restart. (said once)')
        end
        return false
    end
    if type(name) ~= 'string' or name == '' or type(payload) ~= 'table' then
        print('[NCN][event] EmitLater: needs a non-empty type and a payload table -- nothing queued')
        return false
    end
    local okJ, blob = pcall(function() return require('lib/json').encode({ type = name, payload = payload }) end)
    if not okJ or type(blob) ~= 'string' then
        print('[NCN][event] EmitLater("' .. name .. '"): payload would not encode -- nothing queued')
        return false
    end
    local ok, queued = pcall(_nat.EventLater, blob)
    if not ok then print('[NCN][event] EmitLater("' .. name .. '") threw: ' .. tostring(queued)) end
    return ok and queued == true
end

--- ReactionRequeue(ev) -> ok, why. The `reaction` event as it arrived, handed back to be answered after
--- another window (event-reactions.md §3.5). A missing native is said, never read as "requeued".
function NCN.ReactionRequeue(ev)
    if _nat.ReactionRequeue == nil then return false, 'NCN_ReactionRequeue not registered -- old DLL?' end
    local okJ, blob = pcall(function() return require('lib/json').encode(ev) end)
    if not okJ or type(blob) ~= 'string' then return false, 'the group did not encode' end
    local ok, res = pcall(_nat.ReactionRequeue, blob)
    if not ok then return false, 'call threw: ' .. tostring(res) end
    return res == true, res == true and nil or 'the DLL refused it'
end


function NCN.PanelEvent(tbl)
    if _nat.PanelEvent == nil then return false end
    if type(tbl) ~= 'table' or type(tbl.type) ~= 'string' or tbl.type == '' then return false end
    local okJ, blob = pcall(function() return require('lib/json').encode(tbl) end)
    if not okJ or type(blob) ~= 'string' then return false end
    return (pcall(_nat.PanelEvent, blob)) and true or false
end

-- ---------------------------------------------------------------------------------------------
-- FAMILIARITY — how well `subject` knows `object` (directional, e.g. an npc knowing "V"). Co-saved.
-- Ladder: stranger -> aware -> acquaintance -> familiar -> friend -> close -> confidant.
-- Two drivers: story FORCE (pin a level) and,
-- later, accumulated interactions. This is where a scene tells the brain "these two have now met".
-- ---------------------------------------------------------------------------------------------

-- SweepForgotten(gameTs) -> { dropped, events, consolidated }.
--
-- The horizons are in game DAYS, so passing the real clock inside one play session sweeps nothing --
-- nothing is old enough yet. Pass a clock in the FUTURE (now + 3 days) to see what decay will do,
-- which is the only way to verify it without sleeping through two in-game days.
--
-- Runs the same sweep the turn path runs: consolidated rows only, so nothing can be lost that no
-- memory was written from.
--
-- The COUNTS come back with it because "0 dropped" has two unrelated causes -- nothing old enough, or
-- nothing consolidated -- and a bare number cannot tell them apart. Measured: a real sweep reported 0
-- and answering "why" meant reading the database. They are sampled inside the same lock as the delete.
function NCN.SweepForgotten(gameTs)
    local out = { dropped = 0, events = 0, consolidated = 0 }
    if _nat.SweepForgotten == nil then return out end
    local ok, raw = pcall(_nat.SweepForgotten, math.floor(tonumber(gameTs) or 0))
    if not ok or type(raw) ~= 'string' or raw == '' then return out end
    local okD, t = pcall(json.decode, raw)
    if okD and type(t) == 'table' then
        out.dropped      = tonumber(t.dropped)      or 0
        out.events       = tonumber(t.events)       or 0
        out.consolidated = tonumber(t.consolidated) or 0
    end
    return out
end

--- AmbientInfo() -> { fidelity = 'low'|'high', witnesses = { {npcId,name,events,pending,memories} },
---                    hidden = { [npcId] = { observer, ... } } }.
---
--- `pending` is what the consolidation quota counts -- the number to tune against (§3.3a).
--- `hidden` is who nobody may perceive, each with whoever is excepted for them (§3a.7).
--- An empty list is an ordinary answer (nobody is ambient), and so is a missing native.
function NCN.AmbientInfo()
    local out = { fidelity = 'low', witnesses = {}, hidden = {} }
    if _nat.AmbientInfo == nil then return out end
    local ok, raw = pcall(_nat.AmbientInfo)
    if not ok or type(raw) ~= 'string' or raw == '' then return out end
    local okD, t = pcall(json.decode, raw)
    if not (okD and type(t) == 'table') then return out end
    if type(t.fidelity) == 'string' and t.fidelity ~= '' then out.fidelity = t.fidelity end
    for _, w in ipairs(type(t.witnesses) == 'table' and t.witnesses or {}) do
        out.witnesses[#out.witnesses + 1] = {
            npcId    = tostring(w.npcId or ''),
            name     = tostring(w.name or ''),
            events   = tonumber(w.events)   or 0,
            pending  = tonumber(w.pending)  or 0,
            memories = tonumber(w.memories) or 0,
        }
    end
    for id, who in pairs(type(t.hidden) == 'table' and t.hidden or {}) do
        local list = {}
        for _, o in ipairs(type(who) == 'table' and who or {}) do list[#list + 1] = tostring(o) end
        out.hidden[tostring(id)] = list
    end
    return out
end

--- SetAmbientFidelity('low'|'high') -> bool. THIS SESSION ONLY: config-apply re-reads
--- data/unwitnessed.json and takes it back. For A/B-ing the two inside one session.
function NCN.SetAmbientFidelity(fidelity)
    if _nat.SetAmbientFidelity == nil then return false end
    local ok, r = pcall(_nat.SetAmbientFidelity, tostring(fidelity or 'low'))
    if not ok then
        print('[NightCityNet] NCN.SetAmbientFidelity failed: ' .. tostring(r))
        return false
    end
    return r == true
end

-- SetFamiliarity(subject, object, forceTo) -> bool.
--   forceTo omitted/'' -> record ONE interaction between the pair (bumps the count).
--   forceTo a level     -> PIN it (story): 'aware' | 'acquaintance' | 'familiar' | 'stranger'.
function NCN.SetFamiliarity(subject, object, forceTo)
    if _nat.SetFamiliarity == nil then
        print('[NightCityNet] NCN_SetFamiliarity native missing — DLL not reloaded? (needs a full restart)')
        return false
    end
    if type(subject) ~= 'string' or subject == '' then return false end
    if type(object)  ~= 'string' or object  == '' then return false end
    local ok, r = pcall(_nat.SetFamiliarity, subject, object, tostring(forceTo or ''))
    if not ok then print('[NightCityNet] NCN.SetFamiliarity failed: ' .. tostring(r)); return false end
    return r == true
end

-- GetFamiliarity(subject, object) -> level string ('stranger' if the pair is unknown or on error).
function NCN.GetFamiliarity(subject, object)
    if _nat.GetFamiliarity == nil then return 'stranger' end
    if type(subject) ~= 'string' or subject == '' then return 'stranger' end
    if type(object)  ~= 'string' or object  == '' then return 'stranger' end
    local ok, level = pcall(_nat.GetFamiliarity, subject, object)
    return (ok and type(level) == 'string' and level ~= '') and level or 'stranger'
end

-- SetSentiment(subject, object, sentiment) -> bool. Pins the FEELING ladder:
-- 'hated' | 'disliked' | 'neutral' | 'warm' | 'loyal'. '' is a no-op.
function NCN.SetSentiment(subject, object, sentiment)
    if _nat.SetSentiment == nil then
        print('[NightCityNet] NCN_SetSentiment native missing — DLL not reloaded? (needs a full restart)')
        return false
    end
    if type(subject) ~= 'string' or subject == '' then return false end
    if type(object)  ~= 'string' or object  == '' then return false end
    local ok, r = pcall(_nat.SetSentiment, subject, object, tostring(sentiment or ''))
    if not ok then print('[NightCityNet] NCN.SetSentiment failed: ' .. tostring(r)); return false end
    return r == true
end

-- SetRomance(subject, object, on) -> bool. Toggles the lover flag (loyal sentiment + this = lover).
function NCN.SetRomance(subject, object, on)
    if _nat.SetRomance == nil then
        print('[NightCityNet] NCN_SetRomance native missing — DLL not reloaded? (needs a full restart)')
        return false
    end
    if type(subject) ~= 'string' or subject == '' then return false end
    if type(object)  ~= 'string' or object  == '' then return false end
    local ok, r = pcall(_nat.SetRomance, subject, object, on == true)
    if not ok then print('[NightCityNet] NCN.SetRomance failed: ' .. tostring(r)); return false end
    return r == true
end

-- GetRelationship(subject, object) -> rel, known. `rel` is the decoded
-- { familiarity, sentiment, lover, interactions } -- the whole pair row in one read.
--
-- TWO RETURNS, because the fallback is INDISTINGUISHABLE from a real answer. A pair the store has
-- never heard of genuinely IS { stranger, neutral, false, 0 } -- and so is a missing DLL, a pcall
-- that threw, and a blob that would not decode. A caller that only RENDERS the row does not care.
-- A caller that GATES on it does: GameMaster now withholds `Speak` from a stranger, so collapsing
-- "we could not ask" into "V has never met them" would go quiet for the whole session the first
-- time the native was absent. `known` is false whenever this returns the fallback.
--
-- Callers that want the row and nothing else keep working unchanged: Lua drops extra returns.
function NCN.GetRelationship(subject, object)
    local fallback = { familiarity = 'stranger', sentiment = 'neutral', lover = false, interactions = 0 }
    if _nat.GetRelationship == nil then return fallback, false end
    if type(subject) ~= 'string' or subject == '' then return fallback, false end
    if type(object)  ~= 'string' or object  == '' then return fallback, false end
    local ok, raw = pcall(_nat.GetRelationship, subject, object)
    if not ok or type(raw) ~= 'string' or raw == '' then return fallback, false end
    local okd, r = pcall(json.decode, raw)
    if okd and type(r) == 'table' then return r, true end
    return fallback, false
end

-- Relationship(a, b) -> rel, known.
--
-- THE ONE RELATIONSHIP QUERY, and the reason GetRelationship above is not enough: that reads ONE
-- source (the affect store) and answers only the ladder. This asks every rung -- the authored story
-- ladder, data/story/rel_types.json, this believer's grown graph edge, then the derived and drawn
-- tiers -- and answers BOTH axes. docs/design/relationship-api.md.
--
-- `a` and `b` are { id = , name = }. `id` is the memory key and 'V' is legal on either side, so one
-- call covers V<->NPC and NPC<->NPC. `name` must be the DISPLAY name as the profile spells it: the
-- authored pair file keys on relgraph node ids, where two cast names lose an accented letter.
--
-- The quest facts the authored LADDER tier needs are read natively (story/FactSnapshot.h). With no
-- reader the tier is skipped -- the pair rungs and the store still answer: degraded, never wrong.
--
-- Returns { aToB = {...}, bToA = {...} }, each carrying type/note/typeVia and
-- familiarity/sentiment/lover/ladderVia plus `why` when there was nothing to say.
--
-- TWO RETURNS, for the same reason GetRelationship has them: an empty answer is what a pair nobody
-- has written about genuinely looks like, and it is ALSO what a missing DLL looks like. Only a
-- `known` answer may gate anything.
function NCN.Relationship(a, b)
    if _nat.Relationship == nil then return nil, false end
    if type(a) ~= 'table' or type(b) ~= 'table' then return nil, false end
    local aId, bId = tostring(a.id or ''), tostring(b.id or '')
    if aId == '' or bId == '' then return nil, false end
    local ok, raw = pcall(_nat.Relationship, aId, tostring(a.name or aId),
                          bId, tostring(b.name or bId))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil, false end
    local okd, r = pcall(json.decode, raw)
    if okd and type(r) == 'table' then return r, true end
    return nil, false
end

-- EndConversation(npcId, npcName, reason) -> bool. The conversation with this NPC has ENDED (thread
-- pane closed, call hung up, NPC walked off, follower fell silent, V slept). Records the interaction
-- (familiarity count) AND runs the background tasks (consolidate memories + facts, roll up the
-- diary). Fire-and-forget; the DLL dispatches the LLM work to a background thread.
--
-- `reason` is for the BRAIN LOG, and it is the whole point of the log line: "panam ended" tells you
-- nothing, while "panam — follower idle" vs "panam — npc left" is the difference between a rule
-- working and a rule firing when it should not have. The DLL prints it with the resulting interaction
-- count, so what the familiarity adjuster will read is visible at the moment it is written.
--- `kind` is the CHANNEL -- 'npc' | 'follower' | 'sms' | 'call'. ConversationEnd has tracked it per
--- conversation all along and only `reason` ever crossed the boundary. An ambient witness overhears a
--- ROOM, and a phone call is not one, so the summary path needs to tell them apart.
function NCN.EndConversation(npcId, npcName, reason, kind)
    if _nat.EndConversation == nil then return false end
    if type(npcId) ~= 'string' or npcId == '' then return false end
    local ok, r = pcall(_nat.EndConversation, npcId, tostring(npcName or ''), tostring(reason or ''),
                        tostring(kind or ''))
    if not ok then print('[NightCityNet] NCN.EndConversation failed: ' .. tostring(r)); return false end
    return r == true
end

-- StoryFacts() -> array of every fact name world_state.json references, or nil if the native is absent.
function NCN.StoryFacts()
    if _nat.StoryFacts == nil then return nil end
    local ok, raw = pcall(_nat.StoryFacts)
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, r = pcall(json.decode, raw)
    return (okd and type(r) == 'table') and r or nil
end

-- LogStorySnapshot() -> {set, n, unreadable} | nil, why. The set facts and V's worldState, logged natively.
function NCN.LogStorySnapshot()
    if _nat.LogStorySnapshot == nil then return nil, 'NCN_LogStorySnapshot not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.LogStorySnapshot))
end

-- ReadQuestFact(name) -> {value, known} | nil, why. Any fact by name; known false = could not ask, not 0.
function NCN.ReadQuestFact(name)
    if _nat.ReadQuestFact == nil then return nil, 'NCN_ReadQuestFact not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.ReadQuestFact, tostring(name or '')))
end

-- ReadSceneFacts() -> {facts = {{quest, text, value}}, live, capped} | nil, why. What just happened in live quests.
function NCN.ReadSceneFacts()
    if _nat.ReadSceneFacts == nil then return nil, 'NCN_ReadSceneFacts not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.ReadSceneFacts))
end

-- StartMindDump(npcId, name, eid, toFile) -> {ok, id} | nil, why. The DLL dumps one NPC's mind a few frames on;
-- toFile appends it to data/minddump.log. docs/design/mind-dump.md.
function NCN.StartMindDump(npcId, name, eid, toFile)
    if _nat.StartMindDump == nil then return nil, 'NCN_StartMindDump not registered -- old DLL?' end
    return decodeAnswer(pcall(_nat.StartMindDump, tostring(npcId or ''), tostring(name or ''), tostring(eid or ''),
                              toFile == true))
end

-- ReadStoryGate(npcId, name) -> {dead, away, why, known}. Killed off, or alive and out of reach. Could not
-- ask is alive and reachable with known=false, said once: refusing a living NPC is the worse failure.
local _storyGateTold = false
function NCN.ReadStoryGate(npcId, name)
    local t, why
    if _nat.ReadStoryGate == nil then
        why = 'NCN_ReadStoryGate not registered -- old DLL?'
    else
        t, why = decodeAnswer(pcall(_nat.ReadStoryGate, tostring(npcId or ''), tostring(name or '')))
    end
    if type(t) == 'table' then
        return { dead = t.dead == true, away = t.away == true, why = tostring(t.why or ''), known = true }
    end
    if not _storyGateTold then
        _storyGateTold = true
        print('[NCN][facts] the story gate could not be read -- everyone reads alive and reachable: ' .. tostring(why))
    end
    return { dead = false, away = false, why = '', known = false }
end

-- EvaluateStory(npcId, name) -> {worldState, relationship}; both {} when it cannot answer -- no story
-- context, never an error. `name` is the display name; the native sanitises it.
function NCN.EvaluateStory(npcId, name)
    local empty = { worldState = {}, relationship = {} }
    if _nat.EvaluateStory == nil then return empty end
    local ok, raw = pcall(_nat.EvaluateStory, tostring(npcId or ''), tostring(name or ''))
    if not ok or type(raw) ~= 'string' or raw == '' then return empty end
    local okd, r = pcall(json.decode, raw)
    if not (okd and type(r) == 'table') then return empty end
    if type(r.worldState) ~= 'table' then r.worldState = {} end
    if type(r.relationship) ~= 'table' then r.relationship = {} end
    return r
end

-- ExplainStory(npcId, name) -> array of trace lines, or nil if the native is absent.
-- The mind dump's story section, produced by the SAME resolver and facts that run the live turn.
function NCN.ExplainStory(npcId, name)
    if _nat.ExplainStory == nil then return nil end
    local ok, raw = pcall(_nat.ExplainStory, tostring(npcId or ''), tostring(name or ''))
    if not ok or type(raw) ~= 'string' or raw == '' then return nil end
    local okd, r = pcall(json.decode, raw)
    if not (okd and type(r) == 'table' and #r > 0) then return nil end
    return r
end

-- SetAudioVolume: live master gain for the spatial voice (CET config slider). 1.0 = unity.
function NCN.SetAudioVolume(v)
    if not guard() then return end
    if _nat.SetAudioVolume == nil then return end
    pcall(_nat.SetAudioVolume, v)
end

-- ==========================================================================
-- Wiring (owned here; init.lua drives the calls).
-- ==========================================================================

-- Inject the sibling modules the wrappers reach into. Called once from init.lua,
-- right after the requires.
function NCN.Init(d)
    d = d or {}
    json            = d.json
end

-- Resolve the natives and cache presence. init.lua calls this in onInit for the
-- detected/not-detected print; guard() self-heals on later calls regardless.
function NCN.CheckNatives()
    _nativesPresent = checkNatives()
    return _nativesPresent
end


-- The "DLL not detected" HUD warning, once, from the first gameplay: the main menu has no HUD to show it on.
function NCN.WarnIfNativesMissing()
    if _nativesPresent or checkNatives() then _nativesPresent = true; return end
    if _hudWarnSent then return end
    _hudWarnSent = true
    print('[NightCityNet] NightCityNet.dll did not load -- run NightCityNet\\NightCityNet-CheckInstall.bat')
    warnWithoutDll('NightCityNet could not load its DLL -- run NightCityNet\\NightCityNet-CheckInstall.bat '
                   .. 'in the mod folder', 15)
end

-- ---- WHAT A BODY IS (targeting-native.md §4a): each asks one native by the body's eid, said once per refusal. ----
do
    local _eid, _perf   -- held after first use: a CET require costs ~0.3 ms
    local function Eid() _eid = _eid or eidMod(); return _eid end
    local function eidOf(body) return IsDefined(body) and Eid().Of(body) or nil end
    local function sayOnce(seen, key, line, trace)
        key = tostring(key)
        if seen[key] then return end
        seen[key] = true
        if trace then require('Log').Trace(line) else print(line) end
    end

    local _lookSaid = {}
    --- CrosshairPoint() -> Vector4 | nil: where V's crosshair lands, within 100 m.
    function NCN.CrosshairPoint()
        local r, why = NCN.ReadLookAtPoint()
        if type(r) ~= 'table' or not r.ok or type(r.at) ~= 'table' then
            local w = tostring(r and r.why or why)
            sayOnce(_lookSaid, w, '[NCN][lookat] no crosshair point -- ' .. w)
            return nil
        end
        return Vector4.new(r.at[1], r.at[2], r.at[3], 1.0)
    end

    --- LastAimed() -> {eid, epoch} | nil: who V last aimed at, the ring tick's sticky hit (aim-native.md §5).
    function NCN.LastAimed()
        local r, why = NCN.ReadAimedAt()
        if type(r) ~= 'table' then
            sayOnce(_lookSaid, why, '[NCN][lookat] the aim sample could not be read -- ' .. tostring(why))
            return nil
        end
        if type(r.eid) ~= 'string' or r.eid == '' then return nil end
        return { eid = r.eid, epoch = r.epoch }
    end

    --- IsActive(body) -> bool: attached and on its feet (NCN_ReadActivity's `active`). Unread is not active.
    function NCN.IsActive(body)
        local eid = eidOf(body)
        if not eid then return false end
        local a = NCN.ReadActivity(eid)
        return type(a) == 'table' and a.active == true
    end

    local _activityUnread = {}   -- eid -> the last reason said
    --- ActivityOf(body) -> {summary, attached, dead, condition, downed, inCombat, inWorkspot, ...}; {summary =
    --- 'unknown'} when it could not ask (world/Activity, activity-native.md).
    function NCN.ActivityOf(body)
        local eid = eidOf(body)
        if not eid then return { summary = 'unknown' } end
        local info, why = NCN.ReadActivity(eid)
        if info then
            _activityUnread[eid] = nil
            info.ok = nil
            return info
        end
        if _activityUnread[eid] ~= why then
            _activityUnread[eid] = why
            print('[NCN][activity] ' .. eid .. ' not read -- ' .. tostring(why))
        end
        return { summary = 'unknown' }
    end

    --- WorkspotDetail(body) -> {tags, animName, idleAnim, label} | nil (world/WorkspotActivity).
    function NCN.WorkspotDetail(body)
        local eid = eidOf(body)
        if not eid then return nil end
        local a = NCN.ReadActivity(eid)
        if type(a) ~= 'table' then return nil end
        local d = { tags = a.workspotTags, animName = a.workspotAnim, idleAnim = a.workspotIdle, label = a.activityLabel }
        if d.tags or d.animName or d.idleAnim or d.label then return d end
        return nil
    end

    local _nodesSaid = {}
    --- WorkspotNodeCaptures() -> rows: the world workspot nodes bodies mounted this world, newest last; `hashRaw`
    --- is the node's uint64.
    function NCN.WorkspotNodeCaptures()
        local rows, why = NCN.ReadWorkspotNodes()
        if not rows then
            sayOnce(_nodesSaid, 'x', '[NCN][nodes] the workspot node ring could not be read -- ' .. tostring(why) .. ' (said once)')
            return {}
        end
        for _, r in ipairs(rows) do r.hashRaw = Eid().U64(tostring(r.hash)) end
        return rows
    end

    local _losSaid = {}
    --- LineOfSight(body, eye, from) -> visible, rays. The rule is world/NearbyBodies; `from` defaults to V.
    --- Unasked is not a wall: it fails open, said once per reason.
    function NCN.LineOfSight(body, eye, from)
        if not IsDefined(body) then return true, 0 end
        local viewer, r, why = '', nil, nil
        if IsDefined(from) then viewer = Eid().Of(from) end
        if viewer == nil then
            why = "the viewer's entity id did not read"   -- never V's view by accident
        else
            r, why = NCN.HasLineOfSight(eidOf(body), viewer, eye)
        end
        if r == nil then
            sayOnce(_losSaid, why, '[NCN][nearby] line of sight not asked (' .. tostring(why) .. ') -- counted as seen')
            return true, 0
        end
        return r.visible ~= false, tonumber(r.rays) or 0
    end

    local _idRefused = {}   -- eid -> true
    --- DurableIdOf(body, knownEid) -> id, isCrowd, name, voiceTag. '' with no readable eid; anon_<eid> when the
    --- read is refused, keyed on the body so it can never merge two people (context-build-native.md §7).
    function NCN.DurableIdOf(body, known)
        local eid = known
        if eid == nil then eid = Eid().Of(body) end
        if not eid or eid == '' then return '' end
        _perf = _perf or require('debug/Perf')
        _perf.Begin('id:native')
        local a, why = NCN.ReadNpcId(eid)
        _perf.End('id:native')
        if type(a) ~= 'table' or type(a.durable) ~= 'string' then
            sayOnce(_idRefused, eid, '[NCN][id] ' .. eid .. ': identity read refused (' .. tostring(why) .. ') -- anon_<eid>', true)
            return 'anon_' .. eid
        end
        return a.durable, a.isCrowd, a.displayName, a.voiceTag
    end

    -- How many bodies the scan's naming set holds (world::kNameCap, pinned by test_nearby_person).
    NCN.NAME_CAP = 24

    local _hideFails, _hideSaid = 0, false
    --- IgnoreBody(body, on, standsFor) -> landed, why: mark a body as not a person for the scan
    --- (identity/HiddenBodies). `standsFor` names who a stand-in stands in for. Bind the answer: an unmarked
    --- stand-in is a full person to every consumer.
    function NCN.IgnoreBody(body, on, standsFor)
        if not IsDefined(body) then return false, 'no body' end
        local eid = Eid().Of(body)
        if not eid or eid == '' then return false, 'no entity id' end
        local landed
        if on then landed = NCN.HideBody(eid, type(standsFor) == 'string' and standsFor or '')
        else landed = NCN.ShowBody(eid) end
        if not landed then
            _hideFails = _hideFails + 1
            if not _hideSaid then
                _hideSaid = true
                print('[NCN][nearby] the hidden-body mark did not reach the native -- a stand-in or a '
                      .. 'hidden person will be VISIBLE to the scan. Said once; count in the Dev panel.')
            end
            return false, 'the native did not take the mark'
        end
        return true
    end
    --- HideFails() -> how many marks never reached the native. Zero is the only healthy number.
    function NCN.HideFails() return _hideFails end

    --- ForgetHiddenMarks(): every not-a-person mark dropped, at the session boundary (entity ids repeat).
    function NCN.ForgetHiddenMarks()
        if not NCN.ForgetHiddenBodies() then
            print('[NCN][nearby] the native still holds its hidden-body marks -- entity ids repeat '
                  .. 'across saves, so somebody else may now be invisible to the scan')
        end
    end

    local _kindSaid = {}
    local function bodyKind(body)
        local eid = eidOf(body)
        if not eid then return nil end
        local r, why = NCN.ReadBodyKind(eid)
        if r then return r end
        sayOnce(_kindSaid, why, '[NCN][kind] a body\'s voice key and rig could not be read -- ' .. tostring(why) .. ' (said once)')
        return nil
    end
    --- RigOf(body) -> 'man_base' | 'woman_base' | 'player' | nil (unknown -- never a yes).
    function NCN.RigOf(body)
        local r = bodyKind(body)
        return (r and r.rig ~= '') and r.rig or nil
    end
    --- VoiceKeyOf(body) -> "panam" | nil: the record's voiceTag, else the appearance prefix (RingVoiceTagOf).
    function NCN.VoiceKeyOf(body)
        local r = bodyKind(body)
        return (r and r.voiceKey ~= '') and r.voiceKey or nil
    end

    local _hiddenSaid = {}
    local function hiddenMark(body)
        local eid = eidOf(body)
        if not eid then return nil end
        local r, why = NCN.ReadHiddenBody(eid)
        if r then return r end
        sayOnce(_hiddenSaid, why, '[NCN][nearby] a hidden-body mark could not be read -- ' .. tostring(why) .. ' (said once)')
        return nil
    end
    --- StandsFor(body) -> who this stand-in stands in for, or nil. Ask before naming anything.
    function NCN.StandsFor(body)
        local r = hiddenMark(body)
        return (r and r.standIn == true and r.standsFor ~= '') and r.standsFor or nil
    end
    --- IsIgnoredBody(body) -> ignored, known (false, false when the mark could not be read).
    function NCN.IsIgnoredBody(body)
        local r = hiddenMark(body)
        if not r then return false, false end
        return r.hidden == true, true
    end

    -- The scripted-scene tier (PlayerStateMachine.SceneTier) and the gate, ui.scene_suppress_tier; both native.
    local _sceneSaid = {}
    local function sceneRead()
        local r, why = NCN.ReadSceneTier()
        if type(r) == 'table' and r.known == true then return r end
        why = tostring(type(r) == 'table' and r.why or why)
        sayOnce(_sceneSaid, why, '[NCN][scene] scene tier unread -- ' .. why .. ' (said once)', true)
        return r
    end
    --- SceneTier() -> the tier int, or nil when it could not be read.
    function NCN.SceneTier()
        local r = sceneRead()
        return (type(r) == 'table' and r.known == true) and tonumber(r.tier) or nil
    end
    local _gateSaid = false
    --- SetSceneThreshold(n): the look's scene hold and the talk gate are one number, pushed to the DLL.
    function NCN.SetSceneThreshold(n)
        if type(n) ~= 'number' or n < 1 then return end
        local ok, why = NCN.WriteLookSceneGate(math.floor(n))
        if not ok and not _gateSaid then
            _gateSaid = true
            print('[NCN][scene] look scene gate not delivered -- ' .. tostring(why) .. ' (said once)')
        end
    end
    --- SceneThreshold() -> the gate the DLL holds, or nil.
    function NCN.SceneThreshold()
        local r = NCN.ReadSceneTier()
        return type(r) == 'table' and tonumber(r.gate) or nil
    end
    --- IsSceneActive(threshold) -> bool: a locked scene. Unreadable is not a scene: it never blocks a talk.
    function NCN.IsSceneActive(threshold)
        local r = sceneRead()
        if type(r) ~= 'table' or r.known ~= true then return false end
        if threshold then return tonumber(r.tier) >= threshold end
        return r.active == true
    end

    local _questSaid = false
    --- CurrentQuest() -> text, known. ('', true) is nothing tracked; ('', false) a journal that would not read.
    function NCN.CurrentQuest()
        local q, why = NCN.ReadTrackedQuest()
        if q == nil then
            if not _questSaid then
                _questSaid = true
                print('[NCN][quest] the tracked quest could not be read -- ' .. tostring(why) .. ' (said once)')
            end
            return '', false
        end
        return q, true
    end

    local _vendorSaid = {}
    --- VendorStockOf(body, opts) -> items | nil, known, source, total, why. `known` false is not a vendor or
    --- could not ask; {all = true} lifts the prompt cap (world/VendorStock).
    function NCN.VendorStockOf(body, opts)
        local eid = eidOf(body)
        if not eid then return nil, false, '', 0, 'no readable body' end
        local r, why = NCN.ReadVendorStock(eid, type(opts) == 'table' and opts.all == true)
        if not r then
            sayOnce(_vendorSaid, why, '[NCN][sells] vendor stock could not be read -- ' .. tostring(why) .. ' (said once)')
            return nil, false, '', 0, tostring(why)
        end
        if r.known ~= true then return nil, false, '', 0, tostring(r.why or 'not a vendor') end
        return r.items or {}, true, tostring(r.source or ''), tonumber(r.total) or 0
    end

    -- No body to read: the npcId override alone; every field blank with no DLL answer.
    local function archByIdAlone(npcId)
        local a = NCN.Archetype('', '', '', '', '', npcId)
        if type(a) == 'table' then return a end
        return { role = '', class = '', archetype = '', roleLine = '', hardened = false, dress = '', dressTier = '',
                 recordId = '', appearance = '', community = '', vendorType = '', faction = '', via = '', overrodeBy = '' }
    end
    local _archWarned, _archTold = false, false
    --- ArchetypeOf(body, npcId) -> what trade this body reads as (archetype-to-native.md). `npcId` only looks up an
    --- authored override; with no body, the override alone.
    function NCN.ArchetypeOf(body, npcId)
        if not IsDefined(body) then return archByIdAlone(npcId) end
        local a, why = NCN.ReadArchetype(Eid().Of(body), npcId)
        if a then
            if not _archTold then
                _archTold = true
                print('[NCN][arch] native answering -- ' .. NCN.ArchetypeStatus())
            end
            return a
        end
        local missing = tostring(why):find('not registered', 1, true) ~= nil
        if missing and not _archWarned and NCN.Ready and NCN.Ready() then
            _archWarned = true
            print('[NCN][arch] NCN_ReadArchetype missing from a RESOLVED DLL -- rebuild it '
                  .. '(deploy.ps1 -Build). Every body reads as having no trade until you do.')
        elseif not missing then
            require('Log').Trace('[NCN][arch] body read refused (' .. tostring(why) .. ') -- answering on npcId alone')
        end
        return archByIdAlone(npcId)
    end

    local _factsSaid = {}
    local function nameFacts(body)
        local eid = eidOf(body)
        if not eid then return nil end
        local r, why = NCN.ReadNameFacts(eid)
        if r then return r end
        sayOnce(_factsSaid, why, '[NCN][kind] a body\'s record facts could not be read -- ' .. tostring(why) .. ' (said once)', true)
        return nil
    end
    --- FactionOf(body) -> the raw gamedataAffiliation name ("TheMox"), '' when unreadable (npc-faction.md).
    function NCN.FactionOf(body)
        local r = nameFacts(body)
        return (r and type(r.faction) == 'string') and r.faction or ''
    end
    --- NpcTypeOf(body) -> the record's gamedataNPCType name ('Human', 'Drone', ...), '' when unreadable.
    function NCN.NpcTypeOf(body)
        local r = nameFacts(body)
        return (r and type(r.npcType) == 'string') and r.npcType or ''
    end
    --- MachineOf(body) -> nonHuman, known, npcType (story/Perception's NonHuman rule; unread is never a machine).
    function NCN.MachineOf(body)
        local r = nameFacts(body)
        if not r then return false, false, '' end
        return r.machine == true, r.machineKnown == true, type(r.npcType) == 'string' and r.npcType or ''
    end
end

return NCN
