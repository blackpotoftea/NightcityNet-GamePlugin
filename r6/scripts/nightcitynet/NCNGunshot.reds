// NCNGunshot.reds — every gunshot the game broadcasts, V's and every NPC's, handed to the DLL so our own
// NPCs look toward it the way the game's reaction look would (docs/design/npc-attention.md §11.4).
//
// The game turns a shot into a Gunshot stim through this one script function (weaponTransitions.swift
// for V, weapon.swift for an NPC). Our cast has ReactionPresets.NoReaction, so the stim reaches them and
// does nothing; the DLL answers it instead. The radius is the shooter's (0 = the stim record's own).

// The shooter goes over as a handle: EntityID.GetHash is 32 bits, the DLL reads the full id.
public native func NCN_NoteGunshot(shooter: ref<GameObject>, at: Vector4, radius: Float, silenced: Bool) -> Void;

@wrapMethod(StimBroadcasterComponent)
public final func TriggerSingleBroadcast(contextOwner: wref<GameObject>, gdStimType: gamedataStimType, opt radius: Float, opt investigateData: stimInvestigateData, opt propagationChange: Bool) -> Void {
  wrappedMethod(contextOwner, gdStimType, radius, investigateData, propagationChange);
  let silenced: Bool = Equals(gdStimType, gamedataStimType.SilencedGunshot);
  if !silenced && NotEquals(gdStimType, gamedataStimType.Gunshot) {
    return;
  };
  let shooter: ref<GameObject> = this.GetOwner();
  if IsDefined(shooter) {
    NCN_NoteGunshot(shooter, shooter.GetWorldPosition(), radius, silenced);
  };
}
