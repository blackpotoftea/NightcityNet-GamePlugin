// NCNVehicleEvents.reds -- the game's car events (bump, stuck, flipped over, water, horn), handed to the DLL
// to count near V. docs/design/car-autodrive-info.md §1.
//
// The DLL counts them only while the watch is on (NCN_SetVehicleEventWatch). Each wrap reads V's and the car's
// position before the call, on every event, watch or not. The handlers are the game's own; every wrap calls
// wrappedMethod first.

public native func NCN_NoteVehicleEvent(car: ref<GameObject>, at: Vector4, near: Vector4, kind: Int32, impact: Float, inTraffic: Bool) -> Void;
// The car that honked and whoever is driving it (null when the seat is empty).
public native func NCN_NoteHonk(car: ref<GameObject>, driver: ref<GameObject>) -> Void;

// kind: 0 bump, 1 stuck, 2 flipped over, 3 water, 4 horn (matches world/VehicleEvents.h).
func NCNNoteCarEvent(car: ref<GameObject>, kind: Int32, impact: Float, inTraffic: Bool) -> Void {
  let player = GetPlayer(car.GetGame());
  if !IsDefined(player) { return; };
  NCN_NoteVehicleEvent(car, car.GetWorldPosition(), player.GetWorldPosition(), kind, impact, inTraffic);
}

@wrapMethod(VehicleObject)
protected cb func OnVehicleBumpEvent(evt: ref<VehicleBumpEvent>) -> Bool {
  let result: Bool = wrappedMethod(evt);
  NCNNoteCarEvent(this, 0, evt.impactVelocityChange, evt.isInTraffic);
  return result;
}

@wrapMethod(VehicleObject)
protected cb func OnStuckEvent(evt: ref<VehicleStuckEvent>) -> Bool {
  let result: Bool = wrappedMethod(evt);
  NCNNoteCarEvent(this, 1, 0.0, false);
  return result;
}

@wrapMethod(VehicleObject)
protected cb func OnVehicleFlippedOverEvent(evt: ref<VehicleFlippedOverEvent>) -> Bool {
  let result: Bool = wrappedMethod(evt);
  if evt.isFlippedOver {
    NCNNoteCarEvent(this, 2, 0.0, false);
  };
  return result;
}

@wrapMethod(VehicleObject)
protected cb func OnTrafficAudioEvent(evt: ref<TrafficAudioEvent>) -> Bool {
  let result: Bool = wrappedMethod(evt);
  if Equals(evt.audioAction, audioTrafficVehicleAudioAction.Horn) {
    NCNNoteCarEvent(this, 4, 0.0, false);
    let driver: ref<GameObject> = VehicleComponent.GetDriverMounted(this.GetGame(), this.GetEntityID());
    NCN_NoteHonk(this, driver);
  };
  return result;
}

@wrapMethod(VehicleComponent)
protected cb func OnVehicleWaterEvent(evt: ref<VehicleWaterEvent>) -> Bool {
  let result: Bool = wrappedMethod(evt);
  let car = this.GetVehicle();
  if evt.isInWater && IsDefined(car) {
    NCNNoteCarEvent(car, 3, 0.0, false);
  };
  return result;
}
