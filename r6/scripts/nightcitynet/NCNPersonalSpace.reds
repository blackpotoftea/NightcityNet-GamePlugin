// NCNPersonalSpace.reds — an aggressive NPC's ways into a fight with V for standing close, held while the
// DLL says the case is ours (docs/design/personal-space.md §2). No wrap on the stim send: wrapping
// SendDrirectStimuliToTarget crashed the game whatever it decided (run 21).

public native func NCN_NotePersonalSpace(npc: ref<GameObject>, edge: CName) -> Void;
public native func NCN_NoteSecurity(line: String) -> Void;
public native func NCN_TakeReprimandFuse(npc: ref<GameObject>) -> Bool;
public native func NCN_TakeCombatStart(npc: ref<GameObject>, stim: CName) -> Bool;
public native func NCN_TakeReprimandStart(npc: ref<GameObject>, what: CName) -> Bool;
public native func NCN_TakeSecurityCombat(npc: ref<GameObject>, type: CName) -> Bool;
public native func NCN_TakeHostile(npc: ref<GameObject>, via: CName) -> Bool;
// Crash hunt (personal-space.md run 17): false = this wrap passes straight through. All on by default.
public native func NCN_SpaceHookOn(hook: CName) -> Bool;

// The security system's own way into a fight (securitySystemController.swift:1272-1335): a warning that
// escalated, or V spotted too many times, turns the whole area on V. Run 5 measured it: our hold caught
// the guard's task and this still went to COMBAT. Kept ALERTED when the only cause is V being there --
// never for a hostile V, a COMBAT/ILLEGAL_ACTION/ALARM input, a combat blacklist or a DANGEROUS area.
@wrapMethod(SecuritySystemControllerPS)
public final const func DetermineSecuritySystemState(evt: ref<SecuritySystemInput>, opt isSimulation: Bool) -> ESecuritySystemState {
  let state: ESecuritySystemState = wrappedMethod(evt, isSimulation);
  if NotEquals(state, ESecuritySystemState.COMBAT) || isSimulation || !NCN_SpaceHookOn(n"state") {
    return state;
  };
  let who: ref<GameObject> = evt.GetWhoBreached();
  if !IsDefined(who) || !who.IsPlayer() {
    return state;
  };
  let type: ESecurityNotificationType = evt.GetNotificationType();
  if NotEquals(type, ESecurityNotificationType.DEFAULT) && NotEquals(type, ESecurityNotificationType.REPRIMAND_ESCALATE) {
    return state;
  };
  if Equals(this.GetAttitudeTowards(who), EAIAttitude.AIA_Hostile)
    || this.IsEntityBlacklistedForAtLeast(who.GetEntityID(), BlacklistReason.COMBAT)
    || Equals(this.DetermineSecurityAreaTypeForEntityID(who.GetEntityID()), ESecurityAreaType.DANGEROUS) {
    return state;
  };
  let notifier: wref<SharedGameplayPS> = evt.GetNotifierHandle();
  let reporter: ref<GameObject>;
  if IsDefined(notifier) {
    reporter = notifier.GetOwnerEntityWeak() as GameObject;
  };
  if NCN_TakeSecurityCombat(reporter, EnumValueToName(n"ESecurityNotificationType", Cast<Int64>(EnumInt(type)))) {
    return ESecuritySystemState.ALERTED;
  };
  return state;
}

// Where a stim reaction becomes a fight: the behaviour task that turns the NPC hostile and hands it the
// threat (aiStimReactionTask.swift:214). Run 3 showed the reprimand reaching combat without the fuse
// wrap below ever being called, so the DLL is asked here, with the reaction's stim.
@wrapMethod(TriggerCombatAgainstStimTarget)
protected func Activate(context: ScriptExecutionContext) -> Void {
  if !NCN_SpaceHookOn(n"combat-task") { wrappedMethod(context); return; };
  let puppet: ref<ScriptedPuppet> = AIBehaviorScriptBase.GetPuppet(context);
  let target: wref<GameObject> = ScriptExecutionContext.GetArgumentObject(context, n"StimTarget");
  if IsDefined(puppet) && IsDefined(target) && target.IsPlayer() {
    let stim: CName = n"None";
    let data: ref<AIReactionData> = puppet.GetStimReactionComponent().GetActiveOrDesiredReactionData();
    if IsDefined(data) {
      stim = EnumValueToName(n"gamedataStimType", Cast<Int64>(EnumInt(data.stimType)));
    };
    if NCN_TakeCombatStart(puppet, stim) {
      return;
    };
  };
  wrappedMethod(context);
}

// Every turn to hostile toward V funnels here. Run 6 measured one past the held task above, one second later;
// the wraps below label who is asking, and the DLL holds the ones that need no act of V's.
@addField(ScriptedPuppet)
public let ncnHostileVia: CName;

@wrapMethod(AIActionHelper)
public final static func TryChangingAttitudeToHostile(owner: ref<ScriptedPuppet>, target: ref<GameObject>) -> Bool {
  if !NCN_SpaceHookOn(n"hostile") { return wrappedMethod(owner, target); };
  if IsDefined(owner) && IsDefined(target) && target.IsPlayer() && NCN_TakeHostile(owner, owner.ncnHostileVia) {
    return false;
  };
  return wrappedMethod(owner, target);
}

@wrapMethod(ReactionManagerComponent)
protected cb func OnSenseVisibilityEvent(evt: ref<SenseVisibilityEvent>) -> Bool {
  let p: ref<ScriptedPuppet> = this.GetOwnerPuppet();
  if !IsDefined(p) || !NCN_SpaceHookOn(n"sight") { return wrappedMethod(evt); };
  let was: CName = p.ncnHostileVia;
  p.ncnHostileVia = n"sight";
  let r: Bool = wrappedMethod(evt);
  p.ncnHostileVia = was;
  return r;
}

@wrapMethod(ReactionManagerComponent)
private final func ReactToSecurityOutput(evt: ref<SecuritySystemOutput>) -> Void {
  let p: ref<ScriptedPuppet> = this.GetOwnerPuppet();
  if !IsDefined(p) || !NCN_SpaceHookOn(n"security-output") { wrappedMethod(evt); return; };
  let was: CName = p.ncnHostileVia;
  p.ncnHostileVia = n"security";
  wrappedMethod(evt);
  p.ncnHostileVia = was;
}

// Joining a squadmate is held only while the squadmate is not fighting V: a real fight is still joined.
@wrapMethod(ReactionManagerComponent)
private final func HelpAlly(ally: wref<GameObject>, targetOfAlly: wref<GameObject>, onlyAlertNoThreat: Bool, opt dontTrySquad: Bool) -> Void {
  let p: ref<ScriptedPuppet> = this.GetOwnerPuppet();
  if !IsDefined(p) || !NCN_SpaceHookOn(n"ally") || !IsDefined(ally) || !IsDefined(targetOfAlly) || !targetOfAlly.IsPlayer()
    || Equals(GameObject.GetAttitudeBetween(ally, targetOfAlly), EAIAttitude.AIA_Hostile) {
    wrappedMethod(ally, targetOfAlly, onlyAlertNoThreat, dontTrySquad);
    return;
  };
  let was: CName = p.ncnHostileVia;
  p.ncnHostileVia = n"ally";
  wrappedMethod(ally, targetOfAlly, onlyAlertNoThreat, dontTrySquad);
  p.ncnHostileVia = was;
}

@wrapMethod(ReactionManagerComponent)
protected cb func OnSuspiciousObjectEvent(evt: ref<SuspiciousObjectEvent>) -> Bool {
  let p: ref<ScriptedPuppet> = this.GetOwnerPuppet();
  if !IsDefined(p) || !NCN_SpaceHookOn(n"suspicious") { return wrappedMethod(evt); };
  let was: CName = p.ncnHostileVia;
  p.ncnHostileVia = n"suspicious";
  let r: Bool = wrappedMethod(evt);
  p.ncnHostileVia = was;
  return r;
}

@wrapMethod(ReactionManagerComponent)
private final func TriggerAggressiveCrowdBehavior(owner: ref<GameObject>, target: ref<GameObject>) -> Void {
  let p: ref<ScriptedPuppet> = owner as ScriptedPuppet;
  if !IsDefined(p) || !NCN_SpaceHookOn(n"crowd") { wrappedMethod(owner, target); return; };
  let was: CName = p.ncnHostileVia;
  p.ncnHostileVia = n"crowd";
  wrappedMethod(owner, target);
  p.ncnHostileVia = was;
}

@wrapMethod(CheckThreat)
protected func Check(context: ScriptExecutionContext) -> AIbehaviorConditionOutcomes {
  let p: ref<ScriptedPuppet> = AIBehaviorScriptBase.GetPuppet(context);
  if !IsDefined(p) || !NCN_SpaceHookOn(n"threat-check") { return wrappedMethod(context); };
  let was: CName = p.ncnHostileVia;
  p.ncnHostileVia = n"threat-check";
  let r: AIbehaviorConditionOutcomes = wrappedMethod(context);
  p.ncnHostileVia = was;
  return r;
}

@wrapMethod(AISubActionChangeAttitude_Record_Implementation)
public final static func ChangeAttitude(context: ScriptExecutionContext, record: wref<AISubActionChangeAttitude_Record>) -> Void {
  let p: ref<ScriptedPuppet> = ScriptExecutionContext.GetOwner(context) as ScriptedPuppet;
  if !IsDefined(p) || !NCN_SpaceHookOn(n"attitude-action") { wrappedMethod(context, record); return; };
  let was: CName = p.ncnHostileVia;
  p.ncnHostileVia = n"attitude-action";
  wrappedMethod(context, record);
  p.ncnHostileVia = was;
}

@wrapMethod(TargetTrackingExtension)
protected cb func OnEnemyThreatDetected(th: ref<EnemyThreatDetected>) -> Bool {
  let p: ref<ScriptedPuppet> = th.owner as ScriptedPuppet;
  if !IsDefined(p) || !NCN_SpaceHookOn(n"threat-detected") { return wrappedMethod(th); };
  let was: CName = p.ncnHostileVia;
  p.ncnHostileVia = n"threat-detected";
  let r: Bool = wrappedMethod(th);
  p.ncnHostileVia = was;
  return r;
}

@wrapMethod(ReactionManagerComponent)
protected cb func OnReprimandEscalationEvent(evt: ref<ReprimandEscalationEvent>) -> Bool {
  if !NCN_SpaceHookOn(n"pool-note") { return wrappedMethod(evt); };
  NCN_NoteSecurity("reprimand-pool by=\"" + this.GetOwner().GetDisplayName() + "\" start=" + BoolToString(evt.startReprimand)
    + " deescalate=" + BoolToString(evt.startDeescalate));
  return wrappedMethod(evt);
}
public native func NCN_NoteReprimandEnd(npc: ref<GameObject>, how: CName) -> Void;

// The reprimand's fuse: this turns on the ReprimandEscalation pool's regeneration, and the pool filling
// is what tips the guard into combat (reactionComponent.swift:696). Held, the warning runs and waits for
// the guard's own turn to decide (personal-space.md §2.5).
@wrapMethod(ReactionManagerComponent)
private final func ReprimandEscalation() -> Void {
  if NCN_SpaceHookOn(n"fuse") && NCN_TakeReprimandFuse(this.GetOwner()) {
    return;
  };
  wrappedMethod();
}

// The security system's warning on V (walk up, draw, point): held while V is in the NPC's space, so the
// gun comes out only on the NPC's own turn (personal-space.md §2.5).
@wrapMethod(ReactionManagerComponent)
protected cb func OnReprimandUpdate(evt: ref<ReprimandUpdate>) -> Bool {
  let start: Bool = Equals(evt.reprimandInstructions, EReprimandInstructions.INITIATE_FIRST)
    || Equals(evt.reprimandInstructions, EReprimandInstructions.INITIATE_SUCCESSIVE)
    || Equals(evt.reprimandInstructions, EReprimandInstructions.TAKEOVER);
  let player: ref<GameObject> = GetPlayer(this.GetOwner().GetGame());
  if start && IsDefined(player) && evt.target == player.GetEntityID() && NCN_SpaceHookOn(n"reprimand-start")
     && NCN_TakeReprimandStart(this.GetOwner(), EnumValueToName(n"EReprimandInstructions", Cast<Int64>(EnumInt(evt.reprimandInstructions)))) {
    return false;
  };
  let r: Bool = wrappedMethod(evt);
  if NCN_SpaceHookOn(n"reprimand-update") && (Equals(evt.reprimandInstructions, EReprimandInstructions.CONCLUDE_SUCCESSFUL) || Equals(evt.reprimandInstructions, EReprimandInstructions.CONCLUDE_FAILED)) {
    NCN_NoteReprimandEnd(this.GetOwner(), EnumValueToName(n"EReprimandInstructions", Cast<Int64>(EnumInt(evt.reprimandInstructions))));
  };
  return r;
}

// Step 0b (personal-space.md §2.5): why a security system went to combat on V instead of a reprimand.
// Every input about V, with what the system read before it decided and the state it settled on.
@wrapMethod(SecuritySystemControllerPS)
private final func ResolveNotificationImmediately(evt: ref<SecuritySystemInput>) -> Void {
  let who: ref<GameObject> = evt.GetWhoBreached();
  if !IsDefined(who) || !who.IsPlayer() || !NCN_SpaceHookOn(n"resolve-note") {
    wrappedMethod(evt);
    return;
  };
  let warnings: Int32 = -1;
  let i: Int32 = 0;
  while i < ArraySize(this.m_blacklist) {
    if this.m_blacklist[i].GetEntityID() == who.GetEntityID() {
      warnings = this.m_blacklist[i].GetWarningsCount();
    };
    i += 1;
  };
  let notifier: wref<SharedGameplayPS> = evt.GetNotifierHandle();
  let tooMany: Bool = IsDefined(notifier) && this.HasEntityBeenSpottedTooManyTimes(notifier.GetID(), who, evt.GetNotificationType());
  let before: String = "type=" + EnumValueToString("ESecurityNotificationType", Cast<Int64>(EnumInt(evt.GetNotificationType())))
    + " by=\"" + evt.GetPuppetDisplayName() + "\""
    + " area=" + EnumValueToString("ESecurityAreaType", Cast<Int64>(EnumInt(this.DetermineSecurityAreaTypeForEntityID(who.GetEntityID()))))
    + " attitude=" + EnumValueToString("EAIAttitude", Cast<Int64>(EnumInt(this.GetAttitudeTowards(who))))
    + " blacklist(trespass/reprimand/combat)=" + BoolToString(this.IsEntityBlacklistedForAtLeast(who.GetEntityID(), BlacklistReason.TRESPASSING))
    + "/" + BoolToString(this.IsEntityBlacklistedForAtLeast(who.GetEntityID(), BlacklistReason.REPRIMAND))
    + "/" + BoolToString(this.IsEntityBlacklistedForAtLeast(who.GetEntityID(), BlacklistReason.COMBAT))
    + " warnings=" + IntToString(warnings) + "/" + IntToString(this.m_maxGlobalWarningsCount)
    + " tooMany=" + BoolToString(tooMany) + " canReprimand=" + BoolToString(evt.CanPerformReprimand())
    + " reprimandOngoing=" + BoolToString(this.IsReprimandOngoing())
    + " state=" + EnumValueToString("ESecuritySystemState", Cast<Int64>(EnumInt(this.GetSecurityState())))
    + " wants=" + EnumValueToString("ESecuritySystemState", Cast<Int64>(EnumInt(this.DetermineSecuritySystemState(evt, true))));
  wrappedMethod(evt);
  NCN_NoteSecurity(before + " -> state=" + EnumValueToString("ESecuritySystemState", Cast<Int64>(EnumInt(this.GetSecurityState())))
    + " reprimandOngoing=" + BoolToString(this.IsReprimandOngoing()));
}

@wrapMethod(ReactionManagerComponent)
protected cb func OnAreaEnter(trigger: ref<AreaEnteredEvent>) -> Bool {
  if !NCN_SpaceHookOn(n"area") { return wrappedMethod(trigger); };
  NCN_NotePersonalSpace(this.GetOwner(), n"entered");
  return wrappedMethod(trigger);
}

@wrapMethod(ReactionManagerComponent)
protected cb func OnAreaExit(trigger: ref<AreaExitedEvent>) -> Bool {
  if !NCN_SpaceHookOn(n"area") { return wrappedMethod(trigger); };
  NCN_NotePersonalSpace(this.GetOwner(), n"left");
  return wrappedMethod(trigger);
}
