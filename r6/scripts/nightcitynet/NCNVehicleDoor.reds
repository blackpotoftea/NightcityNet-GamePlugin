// NCNVehicleDoor.reds -- one of OUR NPCs at the wheel: the driver's door offers V both "get in" and
// "throw out". docs/design/npc-vehicle-mount.md, "The driver's door".
//
// Vanilla builds a door's choices from the car record's object actions: VehicleMount ("get in") only
// while that seat is free, VehicleHijack ("throw out") only while V regards the occupant as Neutral
// (prereqs.swift CanPlayerHijackMountedNpcPrereq). So with our companion at the wheel V got the hijack
// alone, or nothing once she was Friendly. This adds whichever of the two is missing, reusing the
// car's own records: the mount is the free passenger seat's, so V gets in beside the driver.

public class NCNVehicleDoor {
    public static func CopyTag() -> CName { return n"ncn_copy"; }   // cet/npc/AIControl.lua COPY_TAG

    // Is the body in this seat one of our spawned copies?
    public static func OursIn(game: GameInstance, vehicleID: EntityID, seat: CName) -> Bool {
        let slot: MountingSlotId;
        slot.id = seat;
        let anyChild: EntityID;   // (child, parent, slot): asking by parent and slot
        let info: MountingInfo = GameInstance.GetMountingFacility(game).GetMountingInfoSingleWithIds(anyChild, vehicleID, slot);
        if !EntityID.IsDefined(info.childId) { return false; };
        let des = GameInstance.GetDynamicEntitySystem();
        return IsDefined(des) && des.IsTagged(info.childId, NCNVehicleDoor.CopyTag());
    }

    // The first passenger seat nobody is in, or n"None".
    public static func FreePassengerSeat(game: GameInstance, vehicleID: EntityID) -> CName {
        let seats: array<CName> = [n"seat_front_right", n"seat_back_left", n"seat_back_right"];
        for seat in seats {
            if !VehicleComponent.IsSlotOccupied(game, vehicleID, seat) { return seat; };
        };
        return n"None";
    }
}

@wrapMethod(VehicleComponentPS)
public final func GetValidChoices(const objectActionRecords: script_ref<array<wref<ObjectAction_Record>>>, const context: script_ref<GetActionsContext>, objectActionsCallbackController: wref<gameObjectActionsCallbackController>, choices: script_ref<array<InteractionChoice>>, isAutoRefresh: Bool) -> Void {
    wrappedMethod(objectActionRecords, context, objectActionsCallbackController, choices, isAutoRefresh);

    let layer: CName = Deref(context).interactionLayerTag;
    if NotEquals(layer, n"seat_front_left") { return; };
    let game: GameInstance = this.GetGameInstance();
    let vehicleID: EntityID = this.GetOwnerEntity().GetEntityID();
    if !NCNVehicleDoor.OursIn(game, vehicleID, n"seat_front_left") { return; };

    // What vanilla already offered on this door.
    let hasMount: Bool = false;
    let hasHijack: Bool = false;
    for choice in Deref(choices) {
        if ArraySize(choice.data) > 0 {   // no `continue` in redscript
            let action = FromVariant<ref<ScriptableDeviceAction>>(choice.data[0]);
            if IsDefined(action as VehicleDoorInteraction) { hasMount = true; };
            if IsDefined(action as ActionDemolition) { hasHijack = true; };
        };
    };

    let instigator: wref<GameObject> = Deref(context).processInitiatorObject;
    let free: CName = NCNVehicleDoor.FreePassengerSeat(game, vehicleID);
    for record in Deref(objectActionRecords) {
        let name: CName = record.ActionName();
        let recordLayer: CName = record.InteractionLayer();
        let added: ref<ScriptableDeviceAction>;
        if !hasMount && Equals(name, n"VehicleMount") && NotEquals(free, n"None") && Equals(recordLayer, free) {
            added = this.ActionVehicleDoorInteraction(NameToString(free), true);
            hasMount = true;
        } else {
            if !hasHijack && Equals(name, n"VehicleHijack") && Equals(recordLayer, layer) {
                added = this.ActionDemolition(context);
                added.SetIllegal(true);
                hasHijack = true;
            };
        };
        if IsDefined(added) {
            added.SetObjectActionID(record.GetID());
            added.SetExecutor(instigator);
            let choice: InteractionChoice = added.GetInteractionChoice();
            added.prop.name = layer;
            ArrayPush(choice.data, ToVariant(added));
            ArrayPush(Deref(choices), choice);
        };
    };
}
