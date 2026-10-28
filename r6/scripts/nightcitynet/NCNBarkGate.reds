// NCNBarkGate.reds -- the greeting loop's own caller, dropped for a body native has muted. The ~7.5 s
// greeting a crowd NPC aims at V comes through here; native decides (rtti/Natives_Bark.cpp, subtitle/BarkWatch).
// docs/research/crowd-bark-suppression.md §6j. Its own file: a compile error here takes nothing else down.

public native func NCN_BarkLookAt(owner: ref<GameObject>) -> Bool;

@wrapMethod(ReactionManagerComponent)
private final func TriggerFacialLookAtReaction(opt forceFear: Bool, opt playVO: Bool) -> Void {
    if NCN_BarkLookAt(this.GetOwner()) {
        return;   // not calling the original IS the drop: no greeting VO, no reaction lookat
    }
    wrappedMethod(forceFear, playVO);
}
