// NCNPhaseFacts.reds — the quest facts profile phases name, listened to by a script object (profile-phases.md §3).
// The quests system refuses a C++ object as a fact listener (id 0, never called -- run 2026-10-16), and takes this one.
// The DLL says what to listen on (rtti/Natives_Phase.cpp); OnFact only tells it something moved, and it reads the facts.

public native func NCN_NotePhaseFact() -> Void;

public class NCNPhaseFactsSystem extends ScriptableSystem {
    public func Listen(fact: String) -> Uint32 {
        return GameInstance.GetQuestsSystem(this.GetGameInstance()).RegisterListener(StringToName(fact), this, n"OnFact");
    }

    public func Drop(fact: String, id: Uint32) -> Void {
        GameInstance.GetQuestsSystem(this.GetGameInstance()).UnregisterListener(StringToName(fact), id);
    }

    protected cb func OnFact(value: Int32) -> Bool {
        NCN_NotePhaseFact();
        return true;
    }
}
