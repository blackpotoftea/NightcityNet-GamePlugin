// NCNSignals.reds — the edges of the turn's signals, handed to the DLL (rtti/Natives_Signals.cpp). Each wrap only
// bumps, then runs the game's own code; nothing is read here. Was the CET Observe in cet/turn/Signals.lua.

public native func NCN_BumpSignal(name: String) -> Void;

// The district stack moved -- every push and pop ends here (districtManager.swift:114-121): the `area` signal.
@wrapMethod(DistrictManager)
private final func NotifySystem() -> Void {
  NCN_BumpSignal("area");
  wrappedMethod();
}
