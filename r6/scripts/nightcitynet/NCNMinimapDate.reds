// NCNMinimapDate.reds — our clock and the story date in the minimap's clock row.
//
// Design: docs/design/npc-time-awareness.md §4f. The text is native (NCN_ReadClock().minimap, shaped
// by config.json `calendar`); Lua pushes it here only when it changes.
//
// OUR OWN inkText, appended to the minimap's `location/timeAndSMS` row. A child is hidden with its
// parent, so a minimap hidden by the game or by another mod (LHUD fades its opacity, Immersive
// Cyberware hides it until the Radar lens) hides ours too. The game's `timeText` is never written; it
// is HIDDEN while ours has text, since the engine rewrites it every minute and cannot be reformatted,
// and shown again only if we were the ones who hid it.
//
// THE `location` CANVAS BOUNDS WHAT IS SHOWN. The row is anchored on its right edge, so the label grows
// it leftward; without room it pushes things out (the first build), and a label placed below the
// canvas is not drawn at all (the second). So the canvas is widened by what the text needs -- the
// geometry TimeIsRunningOut ships (`labelContainer:SetSize(width, 50)`) -- and restored when blank.
//
// If the minimap has been replaced and the row is not there, nothing is attached and
// NCN_MinimapDateAttached answers false; the Lua side logs that once.

public class NCNMinimapDateSystem extends ScriptableSystem {
    private let m_label: wref<inkText>;
    private let m_location: wref<inkWidget>;
    private let m_clock: wref<inkText>;
    private let m_hidClock: Bool;
    private let m_baseSize: Vector2;
    private let m_text: String;

    private func CharWidth() -> Float { return 14.0; }
    private func Gap() -> Float { return 14.0; }

    public func Attach(controller: ref<MinimapContainerController>) -> Void {
        let root = controller.GetRootCompoundWidget();
        if !IsDefined(root) { return; };
        let location = root.GetWidgetByPathName(n"location");
        let row = root.GetWidgetByPathName(n"location/timeAndSMS") as inkCompoundWidget;
        if !IsDefined(location) || !IsDefined(row) { return; };

        let label = new inkText();
        label.SetName(n"ncn_minimap_date");
        label.SetFontFamily("base\\gameplay\\gui\\fonts\\raj\\raj.inkfontfamily", n"Medium");
        // Styled after the game's clock beside it. Its OPACITY is never copied: the minimap fades in
        // from 0 at init, and a copy would hold at 0.
        let clock = row.GetWidget(n"timeText") as inkText;
        if IsDefined(clock) {
            label.SetFontSize(clock.GetFontSize());
            label.SetTintColor(clock.GetTintColor());
        } else {
            label.SetFontSize(32);
        };
        label.SetMargin(inkMargin(this.Gap(), 0.0, 0.0, 0.0));
        label.SetVerticalAlignment(textVerticalAlignment.Center);
        label.SetFitToContent(true);
        label.Reparent(row);

        this.m_label    = label;
        this.m_location = location;
        this.m_clock    = clock;
        this.m_hidClock = false;   // a new minimap: its clock is as the game made it
        this.m_baseSize = location.GetSize();
        this.Apply();
    }

    // Hide only a clock that is showing, and show only one we hid: another mod's hide stands.
    private func ApplyClock(ours: Bool) -> Void {
        if !IsDefined(this.m_clock) { return; };
        if ours && !this.m_hidClock && this.m_clock.IsVisible() {
            this.m_clock.SetVisible(false);
            this.m_hidClock = true;
        } else if !ours && this.m_hidClock {
            this.m_clock.SetVisible(true);
            this.m_hidClock = false;
        };
    }

    private func Apply() -> Void {
        if !IsDefined(this.m_label) { return; };
        this.m_label.SetText(this.m_text);
        this.ApplyClock(StrLen(this.m_text) > 0);
        if !IsDefined(this.m_location) { return; };
        if StrLen(this.m_text) == 0 {
            this.m_location.SetSize(this.m_baseSize);
            return;
        };
        let need = this.Gap() + this.CharWidth() * Cast<Float>(StrLen(this.m_text));
        let width = MaxF(this.m_baseSize.X, need);
        let height = MaxF(this.m_baseSize.Y, 50.0);
        this.m_location.SetSize(Vector2(width, height));
    }

    public func Set(text: String) -> Bool {
        this.m_text = text;
        if !IsDefined(this.m_label) { return false; };
        this.Apply();
        return true;
    }

    public func Attached() -> Bool {
        return IsDefined(this.m_label);
    }
}

@wrapMethod(MinimapContainerController)
protected cb func OnInitialize() -> Bool {
    let result = wrappedMethod();
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMinimapDateSystem") as NCNMinimapDateSystem;
    if IsDefined(sys) { sys.Attach(this); };
    return result;
}

// --- Global wrappers, callable from CET Lua as Game.NCN_MinimapDateSet(text) ---

public static func NCN_MinimapDateSet(text: String) -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMinimapDateSystem") as NCNMinimapDateSystem;
    if IsDefined(sys) { return sys.Set(text); };
    return false;
}

public static func NCN_MinimapDateAttached() -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMinimapDateSystem") as NCNMinimapDateSystem;
    if IsDefined(sys) { return sys.Attached(); };
    return false;
}
