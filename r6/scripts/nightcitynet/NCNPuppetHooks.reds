// NCNPuppetHooks.reds — a death, a body going down or getting up, and V's scan, handed to the DLL as plain
// values (docs/design/native-first.md §6.1). Each wrap notes first and then runs the game's own code, as
// the CET Observe it replaces did (Observe is ObserveBefore). The reads C++ cannot make -- script statics,
// attitude, the innocence list -- are made here; what they mean is decided in the DLL.

public native func NCN_NoteDeath(victim: ref<GameObject>, killer: ref<GameObject>, npc: Bool, killerIsV: Bool, hostile: Bool, hostileKnown: Bool, finished: Bool, innocent: Bool) -> Void;
public native func NCN_NoteCondition(body: ref<GameObject>, applied: Bool, effect: String, npc: Bool, isNew: Bool, onSpawn: Bool, by: ref<GameObject>, byV: Bool) -> Void;
public native func NCN_NoteScanBody(body: ref<GameObject>, phase: String) -> Void;
public native func NCN_NoteWorkspotNode(body: ref<GameObject>, node: GlobalNodeID, tags: String, freed: Bool) -> Void;

// A workspot's tags as "a,b,c" for the node ring.
public func NCNTagsCsv(tags: array<CName>) -> String {
  let out: String = "";
  let i: Int32 = 0;
  while i < ArraySize(tags) {
    if i > 0 {
      out += ",";
    };
    out += NameToString(tags[i]);
    i += 1;
  };
  return out;
}

// The effects that change whether a body is on its feet (scriptedPuppet.swift:2071); "" for any other,
// so a burn tick never leaves script.
public func NCNConditionEffect(evt: ref<StatusEffectEvent>) -> String {
  if !IsDefined(evt) || !IsDefined(evt.staticData) {
    return "";
  };
  let kind: wref<StatusEffectType_Record> = evt.staticData.StatusEffectType();
  if !IsDefined(kind) {
    return "";
  };
  switch kind.Type() {
    case gamedataStatusEffectType.Defeated:
      return "Defeated";
    case gamedataStatusEffectType.DefeatedWithRecover:
      return "DefeatedWithRecover";
    case gamedataStatusEffectType.Unconscious:
      return "Unconscious";
    case gamedataStatusEffectType.AndroidTurnOff:
      return "AndroidTurnOff";
    case gamedataStatusEffectType.AndroidTurnOn:
      return "AndroidTurnOn";
  };
  return "";
}

@wrapMethod(ScriptedPuppet)
protected cb func OnDeath(evt: ref<gameDeathEvent>) -> Bool {
  let killer: ref<GameObject> = evt.instigator;
  let player: ref<GameObject> = GetPlayer(this.GetGame());
  // GetAttitudeTowards answers Neutral for a missing agent (gameObject.swift:465), so read the agents.
  let mine: ref<AttitudeAgent> = this.GetAttitudeAgent();
  let theirs: ref<AttitudeAgent>;
  if IsDefined(player) {
    theirs = player.GetAttitudeAgent();
  };
  let hostileKnown: Bool = IsDefined(mine) && IsDefined(theirs);
  let hostile: Bool = hostileKnown && Equals(mine.GetAttitudeTowards(theirs), EAIAttitude.AIA_Hostile);
  // The game's own crime list (preventionSystem.swift:3008), static facts about the body.
  let innocent: Bool = this.IsCrowd() || this.IsVendor() || this.IsCharacterCivilian() || this.IsPrevention();
  NCN_NoteDeath(this, killer, this.IsNPC(), IsDefined(killer) && killer.IsPlayer(), hostile, hostileKnown,
                ScriptedPuppet.IsDefeated(this), innocent);
  return wrappedMethod(evt);
}

@wrapMethod(ScriptedPuppet)
protected cb func OnStatusEffectApplied(evt: ref<ApplyStatusEffectEvent>) -> Bool {
  let effect: String = NCNConditionEffect(evt);
  if NotEquals(effect, "") {
    // instigatorEntityID is empty on an ordinary defeat; GetMyKiller is set before the effect lands
    // (NPCPuppet.swift:3070).
    let by: ref<GameObject>;
    let byV: Bool = false;
    let player: ref<GameObject> = GetPlayer(this.GetGame());
    if EntityID.IsDefined(evt.instigatorEntityID) {
      byV = IsDefined(player) && Equals(evt.instigatorEntityID, player.GetEntityID());
      if !byV {
        by = GameInstance.FindEntityByID(this.GetGame(), evt.instigatorEntityID) as GameObject;
      };
    } else {
      let npc: ref<NPCPuppet> = this as NPCPuppet;
      if IsDefined(npc) {
        by = npc.GetMyKiller();
        byV = IsDefined(by) && by.IsPlayer();
      };
    };
    NCN_NoteCondition(this, true, effect, this.IsNPC(), evt.isNewApplication, evt.isAppliedOnSpawn, by, byV);
  };
  return wrappedMethod(evt);
}

@wrapMethod(ScriptedPuppet)
protected cb func OnStatusEffectRemoved(evt: ref<RemoveStatusEffect>) -> Bool {
  let effect: String = NCNConditionEffect(evt);
  if NotEquals(effect, "") {
    NCN_NoteCondition(this, false, effect, this.IsNPC(), false, false, null, false);
  };
  return wrappedMethod(evt);
}

@wrapMethod(ScriptedPuppet)
protected cb func OnScanningEvent(evt: ref<ScanningEvent>) -> Bool {
  if IsDefined(this as NPCPuppet) {
    let phase: String = "";
    if Equals(evt.state, gameScanningState.Started) {
      phase = "started";
    } else {
      if Equals(evt.state, gameScanningState.Complete) || Equals(evt.state, gameScanningState.ShallowComplete) {
        phase = "complete";
      } else {
        if Equals(evt.state, gameScanningState.Stopped) {
          phase = "stopped";
        };
      };
    };
    if NotEquals(phase, "") {
      NCN_NoteScanBody(this, phase);
    };
  };
  return wrappedMethod(evt);
}

// The world workspot node a body mounts and leaves: the only runtime handle to a placed node.
@wrapMethod(ScriptedPuppet)
protected cb func OnWorkspotStartedEvent(evt: ref<WorkspotStartedEvent>) -> Bool {
  NCN_NoteWorkspotNode(this, evt.nodeId, NCNTagsCsv(evt.tags), false);
  return wrappedMethod(evt);
}

@wrapMethod(ScriptedPuppet)
protected cb func OnWorkspotFinishedEvent(evt: ref<WorkspotFinishedEvent>) -> Bool {
  NCN_NoteWorkspotNode(this, evt.nodeId, NCNTagsCsv(evt.tags), true);
  return wrappedMethod(evt);
}
