// NCNHoldup.reds — the few people near V when V draws freeze with their hands up instead of running, and a
// person held up stays held (docs/design/holdup-robbery.md §2, crowd-holdup.md §5 [A]). The DLL decides who;
// this only caps their crowd fear at a surrender. Shots and blasts are never capped.

public native func NCN_HoldupCapsFear(npc: ref<GameObject>, stim: CName) -> Bool;

@wrapMethod(ReactionManagerComponent)
private final func GetFearReactionPhase(stimEvent: ref<StimuliEvent>) -> Int32 {
  let phase: Int32 = wrappedMethod(stimEvent);
  if phase <= 2 || !IsDefined(stimEvent) {
    return phase;
  };
  let stim: CName = EnumValueToName(n"gamedataStimType", Cast<Int64>(EnumInt(stimEvent.GetStimType())));
  if NCN_HoldupCapsFear(this.GetOwner(), stim) {
    return 2;
  };
  return phase;
}
