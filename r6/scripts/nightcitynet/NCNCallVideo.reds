// NCNCallVideo.reds — the CALL video surface: our card over a vanilla holocall.
//
// This is PRODUCTION UI, split out of NCNHoloView.reds (which stays the capture/debug probe).
// During a holo call (phone/Call.lua rides vanilla's holocall; holo-studio.md 1) the vanilla
// phone widgets are hidden and this card carries the live video instead: vanilla's own camera
// atlas, vanilla's own visual language -- every colour and part below was read from
// incoming_call.inkwidget (the accent red HDR(1.176, 0.381, 0.348) of Code_TL / the in-call
// name, the dark cell plate (0.055, 0.055, 0.09), the caller name at the TOP like NAME_Contact,
// the corner glyph holder_code from hud_widget_holder.inkatlas).
//
// WHY OURS AND NOT VANILLA'S BUST: the typing box pushes the ModalPopup context and the vanilla
// call widgets hide themselves on it; this card is a dumb inkImage tree with no context
// listeners, so the video survives typing.
//
// Deploy note: redscript recompiles on a FULL game restart only. The Lua side degrades to a log
// line when these funcs are absent.

public class NCNCallVideoSystem extends ScriptableSystem {
    private let m_root: ref<inkCanvas>;
    private let m_parent: wref<inkCompoundWidget>;
    private let m_open: Bool;

    // The vanilla phone/call widgets hidden while our card carries the call video. Weak refs,
    // restored on unhide; a session end drops the widgets and this list together.
    private let m_hiddenPhone: array<wref<inkWidget>>;

    private func OnAttach() -> Void {
        this.m_open = false;
    }

    // The call card. Position and size are PARAMETERS so placement is tuned from Lua -- a number
    // change, never another redscript restart. Returns a diagnostic string; the caller logs it.
    // `ourFeed` picks OUR camera atlas (the 1024 studio target -- the dial-video tier, track B)
    // over vanilla's call camera (the incoming ride, track A).
    public func OpenCall(feedPx: Float, x: Float, y: Float, callerName: String, ourFeed: Bool) -> String {
        if this.m_open { this.Teardown(); };

        let inkSystem = GameInstance.GetInkSystem();
        if !IsDefined(inkSystem) { return "no inkSystem"; };
        let layer = inkSystem.GetLayer(n"inkHUDLayer");
        if !IsDefined(layer) { return "no inkHUDLayer"; };
        let controller = layer.GetGameController() as inkGameController;
        if !IsDefined(controller) { return "no HUD game controller"; };
        let hudRoot = controller.GetRootCompoundWidget();
        if !IsDefined(hudRoot) { return "no HUD root widget"; };

        let font = "base\\gameplay\\gui\\fonts\\raj\\raj.inkfontfamily";
        let nameRow = 44.0;

        let card = new inkCanvas();
        card.SetName(n"ncnCallVideo");
        card.SetAnchor(inkEAnchor.TopLeft);
        card.SetSize(Vector2(feedPx + 8.0, feedPx + nameRow + 12.0));
        card.SetMargin(inkMargin(x, y, 0.0, 0.0));
        card.SetInteractive(false);
        card.Reparent(hudRoot);
        this.m_root = card;
        this.m_parent = hudRoot;

        // The name plate, vanilla's cell: dark bg + red frame, full card width, at the TOP.
        let nameBg = new inkImage();
        nameBg.SetName(n"nameBg");
        nameBg.SetAnchor(inkEAnchor.TopLeft);
        nameBg.SetSize(Vector2(feedPx + 8.0, nameRow));
        nameBg.SetAtlasResource(r"base\\gameplay\\gui\\common\\shapes\\atlas_shapes_sync.inkatlas");
        nameBg.SetTexturePart(n"cell_bg");
        nameBg.SetNineSliceScale(true);
        nameBg.SetTintColor(new HDRColor(0.055, 0.055, 0.09, 1.0));
        nameBg.SetOpacity(0.95);
        nameBg.Reparent(card);

        let nameFg = new inkImage();
        nameFg.SetName(n"nameFg");
        nameFg.SetAnchor(inkEAnchor.TopLeft);
        nameFg.SetSize(Vector2(feedPx + 8.0, nameRow));
        nameFg.SetAtlasResource(r"base\\gameplay\\gui\\common\\shapes\\atlas_shapes_sync.inkatlas");
        nameFg.SetTexturePart(n"cell_fg");
        nameFg.SetNineSliceScale(true);
        nameFg.SetTintColor(new HDRColor(1.176, 0.381, 0.348, 1.0));
        nameFg.Reparent(card);

        // The red corner glyph (Code_TL).
        let corner = new inkImage();
        corner.SetName(n"corner");
        corner.SetAnchor(inkEAnchor.TopLeft);
        corner.SetSize(Vector2(32.0, 32.0));
        corner.SetMargin(inkMargin(4.0, 6.0, 0.0, 0.0));
        corner.SetAtlasResource(r"base\\gameplay\\gui\\common\\hud_widget_holder.inkatlas");
        corner.SetTexturePart(n"holder_code");
        corner.SetTintColor(new HDRColor(1.176, 0.381, 0.348, 1.0));
        corner.Reparent(card);

        // The caller, at the top like NAME_Contact: raj, red, uppercase.
        let who = new inkText();
        who.SetName(n"who");
        who.SetFontFamily(font, n"Medium");
        who.SetFontSize(38);
        who.SetLetterCase(textLetterCase.UpperCase);
        who.SetTintColor(new HDRColor(1.37, 0.444, 0.405, 1.0));
        who.SetText(callerName);
        who.SetAnchor(inkEAnchor.TopLeft);
        who.SetMargin(inkMargin(44.0, 6.0, 0.0, 0.0));
        who.Reparent(card);

        // Black backing under the video, so transparent frames read as dark video.
        let bg = new inkImage();
        bg.SetName(n"bg");
        bg.SetAnchor(inkEAnchor.TopLeft);
        bg.SetSize(Vector2(feedPx + 8.0, feedPx + 8.0));
        bg.SetMargin(inkMargin(0.0, nameRow, 0.0, 0.0));
        bg.SetAtlasResource(r"base\\gameplay\\gui\\common\\shapes\\atlas_shapes_sync.inkatlas");
        bg.SetTexturePart(n"rect_shape_bg");
        bg.SetNineSliceScale(true);
        bg.SetTintColor(new HDRColor(0.0, 0.02, 0.03, 1.0));
        bg.SetOpacity(0.9);
        bg.Reparent(card);

        // The live feed -- one video, whichever camera owns this call's picture.
        let feed = new inkImage();
        feed.SetName(n"feed");
        feed.SetAnchor(inkEAnchor.TopLeft);
        feed.SetSize(Vector2(feedPx, feedPx));
        feed.SetMargin(inkMargin(4.0, nameRow + 4.0, 0.0, 0.0));
        if ourFeed {
            feed.SetAtlasResource(r"ncn\\holo\\ncn_holo_atlas.inkatlas");
        } else {
            feed.SetAtlasResource(r"base\\gameplay\\gui\\widgets\\phone\\holocall_camera_texture_atlas.inkatlas");
        };
        let partOk = feed.SetTexturePart(n"whole");
        feed.Reparent(card);

        // The frame around the video, in the accent red.
        let fg = new inkImage();
        fg.SetName(n"fg");
        fg.SetAnchor(inkEAnchor.TopLeft);
        fg.SetSize(Vector2(feedPx + 8.0, feedPx + 8.0));
        fg.SetMargin(inkMargin(0.0, nameRow, 0.0, 0.0));
        fg.SetAtlasResource(r"base\\gameplay\\gui\\common\\shapes\\atlas_shapes_sync.inkatlas");
        fg.SetTexturePart(n"rect_shape_fg");
        fg.SetNineSliceScale(true);
        fg.SetTintColor(new HDRColor(1.176, 0.381, 0.348, 1.0));
        fg.SetOpacity(0.85);
        fg.Reparent(card);

        this.m_open = true;
        return s"call card built  \(feedPx)px at \(x),\(y)  SetTexturePart(whole)=\(partOk)";
    }

    // Hide (or restore) the vanilla phone/call HUD widgets. Match is by NAME SUBSTRING on the
    // shallow HUD tree ("phone"/"call", never our own "ncn"-prefixed widgets); the return string
    // reports what was hidden and every top-level name seen, so a wrong guess is correctable
    // from the log. Measured hid-list: TopLeftPhone, incomming_call_*, holoaudio_call_*,
    // phone_notifications_*, phone_icon_*, songbird_phone.
    public func PhoneHide(hide: Bool) -> String {
        if !hide {
            let i = 0;
            while i < ArraySize(this.m_hiddenPhone) {
                if IsDefined(this.m_hiddenPhone[i]) { this.m_hiddenPhone[i].SetVisible(true); };
                i += 1;
            };
            ArrayClear(this.m_hiddenPhone);
            return "restored";
        };
        let inkSystem = GameInstance.GetInkSystem();
        if !IsDefined(inkSystem) { return "no inkSystem"; };
        let layer = inkSystem.GetLayer(n"inkHUDLayer");
        if !IsDefined(layer) { return "no inkHUDLayer"; };
        let controller = layer.GetGameController() as inkGameController;
        if !IsDefined(controller) { return "no HUD game controller"; };
        let hudRoot = controller.GetRootCompoundWidget();
        if !IsDefined(hudRoot) { return "no HUD root widget"; };
        let seen: String = "";
        let hid: String = "";
        this.HideWalk(hudRoot, 0, seen, hid);
        return s"hid:[\(hid)] seen:[\(seen)]";
    }

    private func HideWalk(parent: ref<inkCompoundWidget>, depth: Int32, out seen: String, out hid: String) -> Void {
        let n = parent.GetNumChildren();
        let i = 0;
        while i < n {
            let w = parent.GetWidgetByIndex(i);
            if IsDefined(w) {
                let name = NameToString(w.GetName());
                let lower = StrLower(name);
                if depth == 0 { seen += name + ","; };
                if !StrContains(lower, "ncn") && (StrContains(lower, "phone") || StrContains(lower, "call")) {
                    // Shallowest match wins: hide the container, do not descend into it.
                    w.SetVisible(false);
                    ArrayPush(this.m_hiddenPhone, w);
                    hid += name + ",";
                } else {
                    if depth < 2 {
                        let c = w as inkCompoundWidget;
                        if IsDefined(c) { this.HideWalk(c, depth + 1, seen, hid); };
                    };
                };
            };
            i += 1;
        };
    }

    private func Teardown() -> Void {
        if IsDefined(this.m_root) {
            if IsDefined(this.m_parent) { this.m_parent.RemoveChild(this.m_root); };
            this.m_root = null;
            this.m_parent = null;
        };
        this.m_open = false;
    }

    public func CloseNow() -> Void {
        this.Teardown();
    }
}

// --- Global wrappers, callable from CET Lua. Names kept from the pre-split build so the Lua
// --- side needed no changes beyond the close call.

// The full form: `ourFeed` = true shows OUR studio camera (dial video), false shows vanilla's.
public static func NCN_CallVideoOpen(sizePx: Float, x: Float, y: Float, callerName: String, ourFeed: Bool) -> String {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNCallVideoSystem") as NCNCallVideoSystem;
    if IsDefined(sys) { return sys.OpenCall(sizePx, x, y, callerName, ourFeed); };
    return "NCNCallVideoSystem not found";
}

// The pre-split arity, kept so a Lua deployed against older reds still opens the ride's card.
public static func NCN_HoloCallViewOpen(sizePx: Float, x: Float, y: Float, callerName: String) -> String {
    return NCN_CallVideoOpen(sizePx, x, y, callerName, false);
}

public static func NCN_CallVideoClose() -> Void {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNCallVideoSystem") as NCNCallVideoSystem;
    if IsDefined(sys) { sys.CloseNow(); };
}

public static func NCN_HoloPhoneHide(hide: Bool) -> String {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNCallVideoSystem") as NCNCallVideoSystem;
    if IsDefined(sys) { return sys.PhoneHide(hide); };
    return "NCNCallVideoSystem not found";
}
