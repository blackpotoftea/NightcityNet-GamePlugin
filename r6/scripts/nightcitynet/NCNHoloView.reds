// NCNHoloView.reds — show the holocall camera's render target on the HUD, so a human can SEE
// whether a render-to-texture camera we enabled ourselves is actually drawing.
//
// SCOPE (2026-08-11): this file is the CAPTURE/DEBUG side only — the Camera panel's feed probe,
// and later the photo work. The production call card and the vanilla phone-widget hide moved to
// NCNCallVideo.reds; the two surfaces share nothing but the atlas they display.
//
// This is the last open question in docs/research/secondary-camera-rtt.md. Everything up to here
// was measured: the component is registered, `holocall_camera.ent` spawns, `Toggle(true)` reads
// back true. What no Lua can answer is whether pixels reach
// `base\cinematics\cameras\holocall_camera_render_texture.dtex` — nothing in script can read a
// dynamic texture. So we put it on screen and look.
//
// THE DISPLAY PATH IS NOT SPECIAL. That .dtex is exposed as an ordinary inkatlas —
// `holocall_camera_texture_atlas.inkatlas`, one part named "whole", full 0..1 UV — so any inkImage
// can show it with the same two calls this repo already makes for vanilla shape atlases. There is
// no engine-side binding to arrange and no new asset to author.
//
// WHY THERE IS A MAGENTA BACKDROP BEHIND THE FEED. "I saw nothing" has three very different
// causes: the card never built, the image drew nothing, or the camera rendered an empty frame. A
// bare panel cannot tell them apart, and that ambiguity is the whole reason this probe exists. So
// the card is framed and titled (it built), a magenta plate sits behind the feed image (the image
// is transparent / not drawing), and anything else you see is the render itself. Black means it IS
// drawing and the frame is empty — which is a real result, not a failure to observe.
//
// `SetTexturePart` returns Bool. That return is the atlas-load answer and it is reported back to
// Lua rather than dropped, because a false there means the part name or the atlas path is wrong
// and no amount of staring at the card would say so.
//
// Deploy note: redscript only recompiles on a FULL game restart, not "reload all mods". If launch
// shows a compile error, delete r6\scripts\nightcitynet\NCNHoloView.reds and read
// r6\logs\redscript_rCURRENT.log. The Lua side degrades to a log line when these funcs are absent.

public class NCNHoloViewSystem extends ScriptableSystem {
    private let m_root: ref<inkCanvas>;
    private let m_parent: wref<inkCompoundWidget>;
    private let m_open: Bool;
    // Set by OpenAtlas for one Open call; "" means the `baked` flag decides, as before.
    private let m_atlas: String;

    private func OnAttach() -> Void {
        this.m_open = false;
    }

    // Returns a diagnostic string, never a bare Bool — the caller logs it. Every early return
    // names WHICH link of the chain was missing.
    //
    // feedPx is the DISPLAY size, which is not the render size. The .dtex is authored 256x256, so
    // asking for 512 here shows an upscale, not more detail. That is deliberate: a soft 512 card is
    // the baseline against which "did raising resolutionWidth actually do anything" can be SEEN.
    // Judging that in a 256px box is not possible, and a test you cannot read is not a test.
    //
    // `baked` picks OUR atlas (a 1024 target, tools/bake_holo_rt.py) over vanilla's 256 one. Both
    // stay reachable on purpose: when the picture changes, being able to flip straight back to the
    // known-good path is what makes the change attributable to the bake and not to anything else.
    // Show ONE named atlas -- the vision camera's, for checking that lens actually renders.
    public func OpenAtlas(feedPx: Float, atlas: String) -> String {
        this.m_atlas = atlas;
        let r = this.Open(feedPx, true);
        this.m_atlas = "";   // one call only; the next Open goes back to the `baked` choice
        return r;
    }

    public func Open(feedPx: Float, baked: Bool) -> String {
        if this.m_open { this.Teardown(); };

        let inkSystem = GameInstance.GetInkSystem();
        if !IsDefined(inkSystem) { return "no inkSystem"; };
        let layer = inkSystem.GetLayer(n"inkHUDLayer");
        if !IsDefined(layer) { return "no inkHUDLayer"; };
        let controller = layer.GetGameController() as inkGameController;
        if !IsDefined(controller) { return "no HUD game controller"; };
        let hudRoot = controller.GetRootCompoundWidget();
        if !IsDefined(hudRoot) { return "no HUD root widget"; };

        let diag = this.Build(hudRoot, feedPx, baked);
        this.m_open = true;
        return diag;
    }

    private func Build(parent: ref<inkCompoundWidget>, feedPx: Float, baked: Bool) -> String {
        let font = "base\\gameplay\\gui\\fonts\\raj\\raj.inkfontfamily";
        // Atlas paths are written INLINE at every call, never bound to a local first: that is how
        // every other .reds here passes a ResRef literal, and it is the shape known to compile.

        let card = new inkCanvas();
        card.SetName(n"ncnHoloView");
        card.SetAnchor(inkEAnchor.TopLeft);
        card.SetSize(Vector2(feedPx + 44.0, feedPx + 96.0));
        card.SetMargin(inkMargin(80.0, 140.0, 0.0, 0.0));
        card.SetInteractive(false);
        card.Reparent(parent);
        this.m_root = card;
        this.m_parent = parent;

        let bg = new inkImage();
        bg.SetName(n"bg");
        bg.SetAnchor(inkEAnchor.Fill);
        bg.SetAtlasResource(r"base\\gameplay\\gui\\common\\shapes\\atlas_shapes_sync.inkatlas");
        bg.SetTexturePart(n"rect_shape_bg");
        bg.SetNineSliceScale(true);
        bg.SetTintColor(new HDRColor(0.02, 0.03, 0.05, 1.0));
        bg.SetOpacity(0.94);
        bg.Reparent(card);

        let fg = new inkImage();
        fg.SetName(n"fg");
        fg.SetAnchor(inkEAnchor.Fill);
        fg.SetAtlasResource(r"base\\gameplay\\gui\\common\\shapes\\atlas_shapes_sync.inkatlas");
        fg.SetTexturePart(n"rect_shape_fg");
        fg.SetNineSliceScale(true);
        fg.SetTintColor(new HDRColor(0.98, 0.70, 0.15, 1.0));
        fg.SetOpacity(0.85);
        fg.Reparent(card);

        let title = new inkText();
        title.SetName(n"title");
        title.SetFontFamily(font, n"Medium");
        title.SetFontSize(24);
        title.SetLetterCase(textLetterCase.UpperCase);
        title.SetTintColor(new HDRColor(1.0, 0.78, 0.22, 1.0));
        title.SetText("Holo feed");
        title.SetAnchor(inkEAnchor.TopLeft);
        title.SetMargin(inkMargin(22.0, 16.0, 0.0, 0.0));
        title.Reparent(card);

        // The "you are looking at nothing" plate. If you can read magenta, the feed image drew
        // nothing at all; that is a different bug from a black render.
        let plate = new inkImage();
        plate.SetName(n"plate");
        plate.SetAnchor(inkEAnchor.TopLeft);
        plate.SetSize(Vector2(feedPx, feedPx));
        plate.SetMargin(inkMargin(22.0, 56.0, 0.0, 0.0));
        plate.SetAtlasResource(r"base\\gameplay\\gui\\common\\shapes\\atlas_shapes_sync.inkatlas");
        plate.SetTexturePart(n"rect_shape_bg");
        plate.SetNineSliceScale(true);
        plate.SetTintColor(new HDRColor(0.85, 0.05, 0.75, 1.0));
        plate.Reparent(card);

        // The feed itself, over the plate. Same two calls as every other atlas in this repo.
        let feed = new inkImage();
        feed.SetName(n"feed");
        feed.SetAnchor(inkEAnchor.TopLeft);
        feed.SetSize(Vector2(feedPx, feedPx));
        feed.SetMargin(inkMargin(22.0, 56.0, 0.0, 0.0));
        // THREE atlases now, and the third is why this parameter exists. `m_atlas` names one
        // explicitly (the VISION camera renders into its own target, ncn_vision_atlas, so the call
        // feed's atlas would show a picture from the wrong camera). Empty keeps the old two-way
        // `baked` choice byte for byte, so every existing caller is unaffected.
        let partOk: Bool;
        if NotEquals(this.m_atlas, "") {
            feed.SetAtlasResource(ResRef.FromString(this.m_atlas));
        } else if baked {
            feed.SetAtlasResource(r"ncn\\holo\\ncn_holo_atlas.inkatlas");
        } else {
            feed.SetAtlasResource(r"base\\gameplay\\gui\\widgets\\phone\\holocall_camera_texture_atlas.inkatlas");
        };
        partOk = feed.SetTexturePart(n"whole");
        feed.Reparent(card);

        let hint = new inkText();
        hint.SetName(n"hint");
        hint.SetFontFamily(font, n"Medium");
        hint.SetFontSize(18);
        hint.SetTintColor(new HDRColor(0.64, 0.70, 0.76, 1.0));
        hint.SetText("magenta = image drew nothing");
        hint.SetAnchor(inkEAnchor.TopLeft);
        hint.SetMargin(inkMargin(22.0, feedPx + 60.0, 0.0, 0.0));
        hint.Reparent(card);

        return s"built  display=\(feedPx)px  baked=\(baked)  SetTexturePart(whole)=\(partOk)";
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

    public func IsOpen() -> Bool {
        return this.m_open;
    }
}

// --- Global wrappers, callable from CET Lua as Game.NCN_HoloViewOpen() etc. ---

public static func NCN_HoloViewOpen(sizePx: Float, baked: Bool) -> String {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNHoloViewSystem") as NCNHoloViewSystem;
    if IsDefined(sys) { return sys.Open(sizePx, baked); };
    return "NCNHoloViewSystem not found";
}

// Show one named atlas. Used to check the VISION lens renders at all: pass
// "ncn\\vision\\ncn_vision_atlas.inkatlas" and a picture there means that camera is drawing.
public static func NCN_HoloViewOpenAtlas(sizePx: Float, atlas: String) -> String {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNHoloViewSystem") as NCNHoloViewSystem;
    if IsDefined(sys) { return sys.OpenAtlas(sizePx, atlas); };
    return "NCNHoloViewSystem not found";
}

public static func NCN_HoloViewClose() -> Void {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNHoloViewSystem") as NCNHoloViewSystem;
    if IsDefined(sys) { sys.CloseNow(); };
}

public static func NCN_HoloViewIsOpen() -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNHoloViewSystem") as NCNHoloViewSystem;
    if IsDefined(sys) { return sys.IsOpen(); };
    return false;
}
