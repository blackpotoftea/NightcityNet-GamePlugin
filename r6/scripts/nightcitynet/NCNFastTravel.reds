// NCNFastTravel.reds — a fast travel's map click, handed to the DLL (docs/design/fast-travel-native.md §1). The wrap
// notes and then runs the game's own code; the DLL's tick does the work. The loading screen's end comes from CET's
// Observe in cet/init.lua: the engine's blackboard listener calls OnLoadingScreenFinished past a reds wrap.

public native func NCN_NoteFastTravel(started: Bool) -> Void;

// Only a real fast travel raises this; a save load does not (fastTravelSystem.swift:582).
@wrapMethod(FastTravelSystem)
private final func OnPerformFastTravelRequest(request: ref<PerformFastTravelRequest>) -> Void {
  NCN_NoteFastTravel(true);
  wrappedMethod(request);
}
