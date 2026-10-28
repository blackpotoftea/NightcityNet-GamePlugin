// NCNBump.reds -- V walking into one of ours. The DLL answers for ours (rtti/Natives_Bump.cpp, world/BumpWatch) and
// vanilla never runs on them: a copy's preset can be Follower or aggressive, and vanilla would bark and provoke.
// docs/design/npc-bump.md. Its own file: a compile error here takes nothing else down.

public native func NCN_NoteBump(npc: ref<GameObject>, squaredDistance: Float, reach: Float, speed: Float, mounted: Bool) -> Bool;
public native func NCN_CheckOurBody(npc: ref<GameObject>) -> Bool;

@wrapMethod(ReactionManagerComponent)
protected cb func OnBumpEvent(evt: ref<BumpEvent>) -> Bool {
  // Vanilla's reach (:5062-5086): theirs, the NPC's radius, and the crouch buffer.
  let crouch: Float = 0.0;
  let player: ref<GameObject> = GameInstance.GetPlayerSystem(this.GetOwner().GetGame()).GetLocalPlayerMainGameObject();
  if !evt.isMounted && IsDefined(player) {
    let bb: ref<IBlackboard> = GameInstance.GetBlackboardSystem(player.GetGame()).GetLocalInstanced(player.GetEntityID(), GetAllBlackboardDefs().PlayerStateMachine);
    if IsDefined(bb) && bb.GetInt(GetAllBlackboardDefs().PlayerStateMachine.Locomotion) == 1 {
      crouch = this.m_bumpTriggerDistanceBufferCrouched;
    };
  };
  if NCN_NoteBump(this.GetOwner(), evt.sourceSquaredDistance, evt.sourceRadius + this.m_NPCRadius + crouch, evt.sourceSpeed, evt.isMounted) {
    return false;
  };
  return wrappedMethod(evt);
}

// Vanilla switches the bump off for a follower (:4879) and back on only at a stance change or leaving combat; ours
// get it back at once, except where vanilla keeps it off (:4813-4817, npcStateComponent.swift:422-565).
@wrapMethod(ReactionManagerComponent)
protected cb func OnNPCRoleChangeEvent(evt: ref<NPCRoleChangeEvent>) -> Bool {
  let r: Bool = wrappedMethod(evt);
  let puppet: ref<ScriptedPuppet> = this.GetOwnerPuppet();
  if !IsDefined(puppet) || puppet.IsDead() || Equals(this.m_highLevelState, gamedataNPCHighLevelState.Combat) {
    return r;
  };
  if Equals(this.m_stanceState, gamedataNPCStanceState.Vehicle) || Equals(this.m_stanceState, gamedataNPCStanceState.VehicleWindow) || Equals(this.m_stanceState, gamedataNPCStanceState.Swim) {
    return r;
  };
  if NCN_CheckOurBody(puppet) {
    BumpComponent.ToggleComponentOn(puppet);
  };
  return r;
}
