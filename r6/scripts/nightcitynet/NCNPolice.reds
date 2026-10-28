// NCNPolice.reds — the one door every crime-driven heat change goes through, asked first who owns it.
//
// HeatPipeline's five callers are all crimes (preventionSystem.swift:2121); quest heat calls ChangeHeatStage
// directly and never comes here, so this cannot touch a quest's authored police. With the takeover off
// (the default) the DLL always answers false and vanilla runs as authored. docs/design/police-dispatch.md §5.1.

public native func NCN_PoliceTakesCrime(reason: String) -> Bool;
public native func NCN_NoteCrimeCall(caller: ref<GameObject>) -> Void;
public native func NCN_NoteHeatChange(stage: Int32, reason: String) -> Void;
public native func NCN_PoliceCombatIsOurs(who: EntityID) -> Bool;

// An NPC making V its combat target (aiCoreTasks.swift:350) becomes HeatPipeline("EnterCombat"). One of our officers
// doing it is an attack we ordered, not V's crime: that charge is skipped, the rest (where V is) runs as authored.
@addField(PreventionSystem)
private let m_ncnOurCombat: Bool;

@wrapMethod(PreventionSystem)
protected final func OnCombatStartedRequest(request: ref<PreventionCombatStartedRequest>) -> Void {
    this.m_ncnOurCombat = IsDefined(request.requester) && NCN_PoliceCombatIsOurs(request.requester.GetEntityID());
    wrappedMethod(request);
    this.m_ncnOurCombat = false;
}

// Every star change that landed, and its reason: the original may refuse or clamp, so the stage is read after.
@wrapMethod(PreventionSystem)
private final func ChangeHeatStage(newHeatStage: EPreventionHeatStage, heatChangeReason: String) -> Void {
    let before: EPreventionHeatStage = this.m_heatStage;
    wrappedMethod(newHeatStage, heatChangeReason);
    if NotEquals(before, this.m_heatStage) {
        NCN_NoteHeatChange(EnumInt(this.m_heatStage), heatChangeReason);
    }
}

// A witness phoning the police (aiStimReactionTask.swift:794): the task's owner is the caller. The DLL files a
// report when the police are ours; the call then goes on as before, usually to HeatPipeline. police-dispatch.md §5.2.
@wrapMethod(CallPolice)
protected func Activate(context: ScriptExecutionContext) -> Void {
    NCN_NoteCrimeCall(ScriptExecutionContext.GetOwner(context));
    wrappedMethod(context);
}

@wrapMethod(PreventionSystem)
private final func HeatPipeline(heatChangeReason: String) -> Void {
    if this.m_ncnOurCombat && Equals(heatChangeReason, "EnterCombat") {
        return;
    }
    if NCN_PoliceTakesCrime(heatChangeReason) {
        return;
    }
    wrappedMethod(heatChangeReason);
}
