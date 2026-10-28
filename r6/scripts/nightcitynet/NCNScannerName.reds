// NCNScannerName.reds -- show OUR name for a crowd NPC in V's scanner.
//
// Most crowd bodies have no name until something makes the game invent one, so the scanner reads
// "NC Resident" while we already know her as Kayla Khan. This puts our name where the scanner looks.
//
// WHY THE SCANNER IS ALLOWED TO KNOW. The rest of the mod holds a generated name back until the NPC
// actually gives it (Names.lua: "generated is not disclosed") -- the HUD must not know her name before
// she has spoken. A Kiroshi scanner is the exception, and not as a convenience: reading a stranger's
// identity off their chip is precisely what the implant does in this world, and the vanilla scanner
// already shows real names that way. So a scan legitimately tells V who she is; conversation surfaces
// still wait to be told.
//
// HOW. The scanner displays whatever sits in the UI_ScannerModules.ScannerName chunk, which
// GameObject.CompileScannerChunks fills from GetDisplayName(). We wrap that method, let vanilla run,
// then overwrite the chunk. Same hook and same blackboard Kiroshi Crowd Scanner uses for its backstory
// chunk, which is the proof the shape works on this game version.
//
// BRIDGE: the same one every other .reds here uses -- a ScriptableSystem plus NCN_* globals that CET
// Lua calls as Game.NCN_*(...). Lua owns the naming (it has the npcId, the sex and the appearance);
// this side only remembers what it was told and hands it to the HUD. Nothing here decides a name.

public class NCNScannerNameSystem extends ScriptableSystem {

    // Parallel arrays, not a map: reds has no dictionary, and the live set is the handful of bodies
    // near V that Lua has resolved this session. A linear scan over that is nothing next to the
    // localisation lookup CompileScannerChunks already does on the same frame.
    private let m_ids: array<String>;
    private let m_names: array<String>;

    // Decimal EntityID -> name. Empty name REMOVES the entry, so Lua can retract a name (a body that
    // stopped resolving) without a second entry point.
    public final func Set(id: String, name: String) -> Void {
        if !IsStringValid(id) {
            return;
        }
        let i: Int32 = 0;
        while i < ArraySize(this.m_ids) {
            if Equals(this.m_ids[i], id) {
                if IsStringValid(name) {
                    this.m_names[i] = name;
                } else {
                    ArrayErase(this.m_ids, i);
                    ArrayErase(this.m_names, i);
                };
                return;
            };
            i += 1;
        };
        if IsStringValid(name) {
            ArrayPush(this.m_ids, id);
            ArrayPush(this.m_names, name);
        };
    }

    public final const func Get(id: String) -> String {
        let i: Int32 = 0;
        while i < ArraySize(this.m_ids) {
            if Equals(this.m_ids[i], id) {
                return this.m_names[i];
            };
            i += 1;
        };
        return "";
    }

    // A load is a different world: these keys are EntityIDs, and Lua re-publishes as it re-resolves.
    public final func Clear() -> Void {
        ArrayClear(this.m_ids);
        ArrayClear(this.m_names);
    }
}

// --- The hook -------------------------------------------------------------------------------------
//
// wrappedMethod() FIRST, then overwrite. Vanilla builds the chunk (and decides whether there is one at
// all), so running after it means we replace a name rather than fight whatever else it sets on the same
// blackboard. `true` on SetVariant marks it dirty so the HUD picks the change up.
@wrapMethod(NPCPuppet)
public const func CompileScannerChunks() -> Bool {
    let result: Bool = wrappedMethod();

    let sys = GameInstance.GetScriptableSystemsContainer(this.GetGame()).Get(n"NCNScannerNameSystem") as NCNScannerNameSystem;
    if !IsDefined(sys) {
        return result;
    }

    let ours: String = sys.Get(EntityID.ToDebugStringDecimal(this.GetEntityID()));
    if !IsStringValid(ours) {
        return result;   // not one of ours: the scanner keeps saying whatever it said before
    }

    let bb: wref<IBlackboard> = GameInstance.GetBlackboardSystem(this.GetGame()).Get(GetAllBlackboardDefs().UI_ScannerModules);
    if !IsDefined(bb) {
        return result;
    }

    // KEEP THE ARCHETYPE TITLE. Replacing the name must not cost the second line of the panel.
    //
    // Vanilla has two shapes for this chunk (NPCPuppet.CompileScannerChunks). Without an archetype it
    // calls Set(name) and the UI does a plain SetText. WITH one it never calls Set at all: displayName
    // stays its default LocKey#42211 -- a format string -- and the real text arrives as inkTextParams
    // TEXT_PRIMARY/TEXT_SECONDARY, which the UI resolves via SetLocalizedTextScript
    // (scanner_chunks.swift OnNameChanged).
    //
    // So a bare Set(ours) silently dropped the archetype for every crowd body -- which is most of
    // them, and they are exactly the ones we rename. Mirror both shapes instead: our name as PRIMARY,
    // the archetype recomputed the way vanilla computes it as SECONDARY.
    let characterRecord: ref<Character_Record> = TweakDBInterface.GetCharacterRecord(this.GetRecordID());
    let chunk: ref<ScannerName> = new ScannerName();

    let archetypeName: CName = n"None";
    if IsDefined(characterRecord) && IsDefined(characterRecord.ArchetypeData()) {
        archetypeName = characterRecord.ArchetypeData().Type().LocalizedName();
    }

    if NotEquals(archetypeName, n"None") && IsDefined(characterRecord) && !characterRecord.SkipDisplayArchetype() {
        chunk.SetArchetype(true);
        let params: ref<inkTextParams> = new inkTextParams();
        params.AddLocalizedString("TEXT_PRIMARY", ours);
        params.AddLocalizedString("TEXT_SECONDARY", ToString(archetypeName));
        chunk.SetTextParams(params);
        // Deliberately NO Set(): displayName must stay LocKey#42211 or the params have no format
        // string to substitute into and the line renders empty.
    } else {
        chunk.Set(ours);
    }

    bb.SetVariant(GetAllBlackboardDefs().UI_ScannerModules.ScannerName, ToVariant(chunk), true);
    return result;
}

// --- Globals, called from CET Lua as Game.NCN_SetScannerName(...) ---------------------------------

public static func NCN_SetScannerName(id: String, name: String) -> Void {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNScannerNameSystem") as NCNScannerNameSystem;
    if IsDefined(sys) {
        sys.Set(id, name);
    }
}

public static func NCN_ClearScannerNames() -> Void {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNScannerNameSystem") as NCNScannerNameSystem;
    if IsDefined(sys) {
        sys.Clear();
    }
}

// Did the wrap land? One call from the debug panel beats guessing whether the reds even compiled.
public static func NCN_ScannerNameProbe(id: String) -> String {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNScannerNameSystem") as NCNScannerNameSystem;
    if !IsDefined(sys) {
        return "(NCNScannerNameSystem missing -- reds did not load)";
    }
    let n: String = sys.Get(id);
    return IsStringValid(n) ? n : "(no name published for " + id + ")";
}
