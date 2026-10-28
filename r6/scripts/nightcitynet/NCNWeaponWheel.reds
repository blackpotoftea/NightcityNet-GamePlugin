// NCNWeaponWheel.reds — the weapon wheel's open and shut, handed to the DLL (rtti/Natives_Wheel.cpp). Each wrap runs
// the game's own code, then tells isActive: only the WeaponsWheel hold sets it (radialWheel.swift:707-721).

public native func NCN_NoteWeaponWheel(open: Bool) -> Void;

// A new HUD: the wheel is shut, and from here the DLL knows it.
@wrapMethod(RadialWheelController)
protected cb func OnInitialize() -> Bool {
  let r: Bool = wrappedMethod();
  NCN_NoteWeaponWheel(false);
  return r;
}

// Every hold lands here; isActive turns true only for the weapon wheel. The game's event returns nothing (Void).
@wrapMethod(RadialWheelController)
protected cb func OnOpenWheelRequest(evt: ref<QuickSlotButtonHoldStartEvent>) -> Bool {
  wrappedMethod(evt);
  NCN_NoteWeaponWheel(this.isActive);
  return false;
}

// Every close -- a release, a forced shutdown, the controller's own teardown -- ends here.
@wrapMethod(RadialWheelController)
private final func Shutdown() -> Void {
  wrappedMethod();
  NCN_NoteWeaponWheel(false);
}
