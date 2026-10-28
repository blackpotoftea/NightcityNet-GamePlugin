// NCNModEvents.reds — what NightCityNet does, told to other mods on Codeware's CallbackSystem. Design:
// docs/design/mod-events.md.
//
// A listener: GameInstance.GetCallbackSystem().RegisterCallback(n"NightCityNet/Intimacy/Climax", this, n"OnClimax")
// with `cb func OnClimax(evt: ref<NCNModEvent>)`. The DLL fires every event through NCN_ModEventFire.

public class NCNModEvent extends CallbackSystemEvent {
    public let kind: String;          // "intimacy.climax": the name without its prefix, dotted
    public let sceneId: Int32;        // 0 = not a scene's
    public let npcId: String;         // who it is about, our stable id ("V" for V); "" = the scene
    public let partnerNpcId: String;  // the other one's, when there is one
    public let entityId: EntityID;    // their body now: FindEntityByID it, never keep the handle
    public let partnerId: EntityID;   // the other body, when there is one
    public let value: Float;          // the one number the event is about
    public let data: String;          // everything else, JSON
}

// Registers the name on first use (a second RegisterEvent is a no-op) and dispatches. False = no CallbackSystem.
public static func NCN_ModEventFire(name: String, kind: String, sceneId: Int32, npcId: String, partnerNpcId: String,
                                    eid: String, partner: String, value: Float, data: String) -> Bool {
    let cbs = GameInstance.GetCallbackSystem();
    if !IsDefined(cbs) {
        return false;
    }
    let event = StringToName(name);
    cbs.RegisterEvent(event, n"NCNModEvent");
    let evt = new NCNModEvent();
    evt.kind = kind;
    evt.sceneId = sceneId;
    evt.npcId = npcId;
    evt.partnerNpcId = partnerNpcId;
    evt.entityId = EntityID.FromHash(StringToUint64(eid));
    evt.partnerId = EntityID.FromHash(StringToUint64(partner));
    evt.value = value;
    evt.data = data;
    cbs.DispatchEventAs(event, evt);
    return true;
}
