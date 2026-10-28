// NCNIntimacyHud.reds — the live per-actor readout for a paired scene.
//
// Design: docs/design/intimacy-system.md §10. The MODEL is native C++ (native/src/intimacy/); this
// is the only place it is drawn.
//
// Driven from CET Lua exactly like NCNMoneyPrompt, whose card layout this copies: a light HUD-layer
// card anchored to the SIDE, non-interactive, parented into the HUD root and removed on close. The
// world stays live and the player is never frozen -- which matters more here than for the money card,
// because this is read WHILE something is playing.
//
// BUILT ONCE, UPDATED IN PLACE. Set() only writes text and resizes the fill; it never rebuilds the
// tree. Rebuilding a card at 10 Hz means reparenting eight widgets a second into the live HUD, and
// the flicker would be the least of it.
//
// THE CAP TICK IS THE POINT. Each bar carries a bright marker at its cap, and what you are watching
// for is the fill STOPPING there -- `embrace` must park at 0.15 and go no further. If it walks past
// the tick, the rates in data/anim_library.json are wrong and nothing built on top of them is worth
// having. That single observation is what the whole readout exists for; everything else on the card
// is context for it.
//
// NUMBERS ARE FORMATTED IN LUA and arrive as strings. Redscript's s"\(f)" renders a Float with a long
// tail, and the alternative is a rounding helper here that duplicates one Lua format call.
//
// If launch shows a redscript compile error: delete r6\scripts\nightcitynet\NCNIntimacyHud.reds and
// check r6\logs\redscript_rCURRENT.log. The Lua side degrades to no readout when these are absent --
// a missing HUD must never stop a scene from playing.

public class NCNIntimacyHudSystem extends ScriptableSystem {
    private let m_root: ref<inkCanvas>;
    private let m_parent: wref<inkCompoundWidget>;
    private let m_open: Bool;

    // Live widgets, kept so Set() can write them without rebuilding.
    private let m_header: ref<inkText>;
    private let m_nameA: ref<inkText>;
    private let m_subA: ref<inkText>;
    private let m_fillA: ref<inkImage>;
    private let m_tickA: ref<inkImage>;
    private let m_nameB: ref<inkText>;
    private let m_subB: ref<inkText>;
    private let m_fillB: ref<inkImage>;
    private let m_tickB: ref<inkImage>;

    private let m_offX: Float;   // px gap from the RIGHT screen edge
    private let m_offY: Float;   // px vertical offset from centre (+down)

    // Layout constants. One place, because every margin below is derived from them.
    private let BAR_X: Float;
    private let BAR_W: Float;
    private let BAR_H: Float;

    private func OnAttach() -> Void {
        this.m_open = false;
        this.m_offX = 80.0;
        this.m_offY = -180.0;   // above centre: the money card owns centre-right
        this.BAR_X = 26.0;
        this.BAR_W = 300.0;
        this.BAR_H = 14.0;
    }

    public func SetPos(x: Float, y: Float) -> Void {
        this.m_offX = x;
        this.m_offY = y;
        if IsDefined(this.m_root) {
            this.m_root.SetMargin(inkMargin(0.0, this.m_offY, this.m_offX, 0.0));
        };
    }

    public func Open() -> Bool {
        if this.m_open { return true; };

        let inkSystem = GameInstance.GetInkSystem();
        if !IsDefined(inkSystem) { return false; };
        let layer = inkSystem.GetLayer(n"inkHUDLayer");
        if !IsDefined(layer) { return false; };
        let controller = layer.GetGameController() as inkGameController;
        if !IsDefined(controller) { return false; };
        let hudRoot = controller.GetRootCompoundWidget();
        if !IsDefined(hudRoot) { return false; };

        this.Build(hudRoot);
        this.m_open = true;
        return true;
    }

    // A filled rect from the shapes atlas vanilla fields use -- the same one NCNMoneyPrompt and
    // NCNCallVideo draw with, so nothing here is a new API surface.
    private func Rect(parent: ref<inkCompoundWidget>, name: CName, x: Float, y: Float,
                      w: Float, h: Float, col: HDRColor, alpha: Float) -> ref<inkImage> {
        let r = new inkImage();
        r.SetName(name);
        r.SetAtlasResource(r"base\\gameplay\\gui\\common\\shapes\\atlas_shapes_sync.inkatlas");
        r.SetTexturePart(n"rect_shape_bg");
        r.SetNineSliceScale(true);
        r.SetAnchor(inkEAnchor.TopLeft);
        r.SetAnchorPoint(Vector2(0.0, 0.0));
        r.SetSize(Vector2(w, h));
        r.SetMargin(inkMargin(x, y, 0.0, 0.0));
        r.SetTintColor(col);
        r.SetOpacity(alpha);
        r.Reparent(parent);
        return r;
    }

    private func Label(parent: ref<inkCompoundWidget>, name: CName, x: Float, y: Float,
                       size: Int32, col: HDRColor) -> ref<inkText> {
        let font = "base\\gameplay\\gui\\fonts\\raj\\raj.inkfontfamily";
        let t = new inkText();
        t.SetName(name);
        t.SetFontFamily(font, n"Medium");
        t.SetFontSize(size);
        t.SetTintColor(col);
        t.SetAnchor(inkEAnchor.TopLeft);
        t.SetMargin(inkMargin(x, y, 0.0, 0.0));
        t.SetText("");
        t.Reparent(parent);
        return t;
    }

    // One actor's row: name, track, fill, cap tick, value. `y` is the row's top.
    private func Row(card: ref<inkCanvas>, tag: String, y: Float) -> Void {
        let dim   = new HDRColor(0.64, 0.70, 0.76, 1.0);
        let bright = new HDRColor(0.92, 0.95, 0.98, 1.0);
        let amber = new HDRColor(0.98, 0.70, 0.15, 1.0);
        let track = new HDRColor(0.10, 0.12, 0.16, 1.0);

        let nameT = this.Label(card, StringToName(tag + "_name"), this.BAR_X, y, 24, bright);
        let subT  = this.Label(card, StringToName(tag + "_sub"), this.BAR_X + this.BAR_W + 14.0,
                               y + 28.0, 20, dim);

        this.Rect(card, StringToName(tag + "_track"), this.BAR_X, y + 30.0,
                  this.BAR_W, this.BAR_H, track, 0.95);
        let fill = this.Rect(card, StringToName(tag + "_fill"), this.BAR_X, y + 30.0,
                             1.0, this.BAR_H, amber, 1.0);
        // TALLER THAN THE BAR AND WHITE, so it reads as a limit rather than as part of the fill.
        // This is the mark the whole card exists to let you watch.
        let tick = this.Rect(card, StringToName(tag + "_tick"), this.BAR_X, y + 25.0,
                             3.0, this.BAR_H + 10.0, new HDRColor(1.0, 1.0, 1.0, 1.0), 1.0);

        if Equals(tag, "a") {
            this.m_nameA = nameT; this.m_subA = subT; this.m_fillA = fill; this.m_tickA = tick;
        } else {
            this.m_nameB = nameT; this.m_subB = subT; this.m_fillB = fill; this.m_tickB = tick;
        };
    }

    private func Build(parent: ref<inkCompoundWidget>) -> Void {
        let card = new inkCanvas();
        card.SetName(n"ncnIntimacyHud");
        card.SetAnchor(inkEAnchor.CenterRight);
        card.SetAnchorPoint(Vector2(1.0, 0.5));
        card.SetSize(Vector2(460.0, 190.0));
        card.SetMargin(inkMargin(0.0, this.m_offY, this.m_offX, 0.0));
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
        bg.SetOpacity(0.92);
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

        this.m_header = this.Label(card, n"header", this.BAR_X, 16.0, 24,
                                   new HDRColor(1.0, 0.78, 0.22, 1.0));
        this.m_header.SetLetterCase(textLetterCase.UpperCase);

        this.Row(card, "a", 56.0);
        this.Row(card, "b", 122.0);
    }

    // One row's live values. `frac` and `cap` are 0..1; `sub` is preformatted ("0.38  cap 0.55").
    private func Apply(nameT: ref<inkText>, subT: ref<inkText>, fill: ref<inkImage>,
                       tick: ref<inkImage>, y: Float,
                       who: String, frac: Float, cap: Float, sub: String) -> Void {
        if !IsDefined(nameT) { return; };
        nameT.SetText(who);
        subT.SetText(sub);

        let f = frac;
        if f < 0.0 { f = 0.0; };
        if f > 1.0 { f = 1.0; };
        let c = cap;
        if c < 0.0 { c = 0.0; };
        if c > 1.0 { c = 1.0; };

        // A zero-width widget is not reliably invisible, so an empty bar keeps one pixel.
        let w = this.BAR_W * f;
        if w < 1.0 { w = 1.0; };
        fill.SetSize(Vector2(w, this.BAR_H));

        tick.SetMargin(inkMargin(this.BAR_X + this.BAR_W * c, y + 25.0, 0.0, 0.0));
    }

    public func Set(header: String,
                    nameA: String, fracA: Float, capA: Float, subA: String,
                    nameB: String, fracB: Float, capB: Float, subB: String) -> Bool {
        if !this.m_open { return false; };
        if !IsDefined(this.m_header) { return false; };
        this.m_header.SetText(header);
        this.Apply(this.m_nameA, this.m_subA, this.m_fillA, this.m_tickA, 56.0,
                   nameA, fracA, capA, subA);
        this.Apply(this.m_nameB, this.m_subB, this.m_fillB, this.m_tickB, 122.0,
                   nameB, fracB, capB, subB);
        return true;
    }

    public func CloseNow() -> Void {
        if IsDefined(this.m_root) {
            if IsDefined(this.m_parent) { this.m_parent.RemoveChild(this.m_root); };
            this.m_root = null;
            this.m_parent = null;
        };
        this.m_header = null;
        this.m_nameA = null; this.m_subA = null; this.m_fillA = null; this.m_tickA = null;
        this.m_nameB = null; this.m_subB = null; this.m_fillB = null; this.m_tickB = null;
        this.m_open = false;
    }

    public func IsOpen() -> Bool {
        return this.m_open;
    }
}

// --- Global wrappers, callable from CET Lua as Game.NCN_IntimacyHudOpen() etc. ---

public static func NCN_IntimacyHudOpen() -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNIntimacyHudSystem") as NCNIntimacyHudSystem;
    if IsDefined(sys) { return sys.Open(); };
    return false;
}

public static func NCN_IntimacyHudSet(header: String,
                                      nameA: String, fracA: Float, capA: Float, subA: String,
                                      nameB: String, fracB: Float, capB: Float, subB: String) -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNIntimacyHudSystem") as NCNIntimacyHudSystem;
    if IsDefined(sys) { return sys.Set(header, nameA, fracA, capA, subA, nameB, fracB, capB, subB); };
    return false;
}

public static func NCN_IntimacyHudSetPos(x: Float, y: Float) -> Void {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNIntimacyHudSystem") as NCNIntimacyHudSystem;
    if IsDefined(sys) { sys.SetPos(x, y); };
}

public static func NCN_IntimacyHudClose() -> Void {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNIntimacyHudSystem") as NCNIntimacyHudSystem;
    if IsDefined(sys) { sys.CloseNow(); };
}

public static func NCN_IntimacyHudIsOpen() -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNIntimacyHudSystem") as NCNIntimacyHudSystem;
    if IsDefined(sys) { return sys.IsOpen(); };
    return false;
}
