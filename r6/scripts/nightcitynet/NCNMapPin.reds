// NCNMapPin.reds -- what the world map's tooltip says about a marker of ours. The markers themselves are
// the DLL's (rtti/Natives_Markers.cpp, world/MapMarkers): it registers, moves and unregisters them, and
// hangs an NCNMarkerData off each as its scriptData.
//
// FILENAME IS LOAD-BEARING: deploy copies reds/*.reds file by file and prunes nothing, so a rename leaves a
// second NCNMarkerData deployed and fails redscript compilation for the whole game.
//
// Extends GameplayRoleMappinData because that cast earns the minimap's `Always` spawn profile
// (minimap.swift:378). scriptData, not debugCaption: vanilla renders debugCaption as text and as a texture
// part (questMappins.swift:75, mappinsContainers.swift:36).

// The title V sees, why it is there, and the kind that decides which sweep takes it.
public class NCNMarkerData extends GameplayRoleMappinData {
    public let who: String;
    public let note: String;
    public let kind: String;
}

@wrapMethod(WorldMapTooltipController)
public func SetData(const data: script_ref<WorldMapTooltipData>, menu: ref<WorldMapMenuGameController>) -> Void {
    wrappedMethod(data, menu);

    let mappin: wref<IMappin> = Deref(data).mappin;
    if !IsDefined(mappin) {
        return;
    }
    let ours: ref<NCNMarkerData> = mappin.GetScriptData() as NCNMarkerData;
    if !IsDefined(ours) {
        return;   // not one of ours: the tooltip keeps saying whatever vanilla said
    }

    inkTextRef.SetText(this.m_titleText, ours.who);

    if IsStringValid(ours.note) {
        inkWidgetRef.SetVisible(this.m_descText, true);
        inkTextRef.SetText(this.m_descText, ours.note);
    }
}
