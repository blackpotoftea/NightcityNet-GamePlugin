// NCNFrameHud.reds — the frame-time strip: one bar per frame, our events ticked under them, a legend for both.
//
// Design: docs/design/frame-trace.md §5. The RING is native (native/src/core/FrameTrace); this is the only
// place it is drawn in game, and the DLL drives it from its tick through NCN_FrameHudPush, one call a frame.
// The layout copies NCNIntimacyHud: a light HUD-layer canvas, non-interactive, parented into the HUD root
// and removed on close. BUILT ONCE, UPDATED IN PLACE -- Push writes one bar and moves the cursor, so the
// strip sweeps like an oscilloscope: the newest bar is at the cursor, the oldest just right of it. Moving
// 120 widgets a frame to keep newest-at-right would cost more than the thing being measured.
// The framing follows Community Shaders' overlay: a labelled stats row, the ms/fps on the graph, a targets
// row naming 30 and 60 fps -- plus what theirs lacks: the mark legend and labelled reference lines.
//
// If launch shows a redscript compile error: delete r6\scripts\nightcitynet\NCNFrameHud.reds and check
// r6\logs\redscript_rCURRENT.log. The DLL degrades to no strip when this is absent -- it says so once.

public class NCNFrameHudSystem extends ScriptableSystem {
    private let m_root: ref<inkCanvas>;
    private let m_parent: wref<inkCompoundWidget>;
    private let m_open: Bool;

    private let m_stats: ref<inkText>;
    private let m_axisTop: ref<inkText>;
    private let m_ref60: ref<inkImage>;
    private let m_ref30: ref<inkImage>;
    private let m_lab60: ref<inkText>;
    private let m_lab30: ref<inkText>;
    private let m_bars: array<ref<inkImage>>;
    private let m_ours: array<ref<inkImage>>;   // our share, drawn over the foot of each bar
    private let m_ticks: array<ref<inkImage>>;
    private let m_cursor: ref<inkImage>;
    private let m_now: ref<inkText>;
    private let m_head: Int32;
    private let m_scaleMax: Float;   // ms at the top of the plot

    private let N: Int32;
    private let BAR_W: Float;
    private let BAR_H: Float;
    private let TOP: Float;      // the plot's top edge
    private let LEFT: Float;
    private let GUTTER: Float;   // the label column right of the plot
    private let m_offX: Float;
    private let m_offY: Float;

    private func OnAttach() -> Void {
        this.m_open = false;
        this.N = 120;
        this.BAR_W = 8.0;
        this.BAR_H = 160.0;
        this.TOP = 76.0;
        this.LEFT = 16.0;
        this.GUTTER = 230.0;
        this.m_offX = 40.0;
        this.m_offY = 140.0;
        this.m_head = 0;
        this.m_scaleMax = 40.0;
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

    private func PlotW() -> Float { return Cast<Float>(this.N) * this.BAR_W; }

    // A filled rect from the shapes atlas vanilla fields use -- the same one NCNIntimacyHud draws with.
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

    private func Text(parent: ref<inkCompoundWidget>, name: CName, x: Float, y: Float,
                      size: Int32, str: String, col: HDRColor) -> ref<inkText> {
        let t = new inkText();
        t.SetName(name);
        t.SetFontFamily("base\\gameplay\\gui\\fonts\\raj\\raj.inkfontfamily", n"Medium");
        t.SetFontSize(size);
        t.SetTintColor(col);
        t.SetAnchor(inkEAnchor.TopLeft);
        t.SetAnchorPoint(Vector2(0.0, 0.0));
        t.SetMargin(inkMargin(x, y, 0.0, 0.0));
        t.SetText(str);
        t.Reparent(parent);
        return t;
    }

    // One legend entry on a fixed grid: column `c` of width `colW`, a swatch and its words. A grid, not a running
    // x from the label's length -- ink text has no measured width, and a guessed one put every entry somewhere else.
    private func Swatch(parent: ref<inkCompoundWidget>, name: CName, c: Int32, colW: Float, y: Float,
                        col: HDRColor, label: String, dim: HDRColor) -> Void {
        let x = this.LEFT + 70.0 + Cast<Float>(c) * colW;
        this.Rect(parent, name, x, y + 5.0, 14.0, 14.0, col, 1.0);
        this.Text(parent, StringToName(NameToString(name) + "_t"), x + 22.0, y, 18, label, dim);
    }

    private func Build(parent: ref<inkCompoundWidget>) -> Void {
        let legendY = this.TOP + this.BAR_H + 26.0;
        let w = this.LEFT + this.PlotW() + 8.0 + this.GUTTER + this.LEFT;
        let h = legendY + 30.0 + 30.0 + 12.0;
        let card = new inkCanvas();
        card.SetName(n"ncnFrameHud");
        card.SetAnchor(inkEAnchor.TopLeft);
        card.SetAnchorPoint(Vector2(0.0, 0.0));
        card.SetSize(Vector2(w, h));
        card.SetMargin(inkMargin(this.m_offX, this.m_offY, 0.0, 0.0));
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
        bg.SetOpacity(0.8);
        bg.Reparent(card);

        let white = new HDRColor(0.92, 0.95, 0.98, 1.0);
        let dim = new HDRColor(0.55, 0.6, 0.66, 1.0);
        let line = new HDRColor(0.5, 0.55, 0.6, 1.0);
        this.Text(card, n"title", this.LEFT, 8.0, 24, "NightCityNet frame trace  --  one bar per frame, newest at the cursor", white);
        this.m_stats = this.Text(card, n"stats", this.LEFT, 40.0, 22, "", white);

        // The plot's frame: a faint floor, the two reference lines and their labels, the axis top.
        this.Rect(card, n"floor", this.LEFT, this.TOP + this.BAR_H, this.PlotW(), 1.0, line, 0.6);
        this.m_ref60 = this.Rect(card, n"ref60", this.LEFT, this.TOP, this.PlotW(), 1.0, line, 0.5);
        this.m_ref30 = this.Rect(card, n"ref30", this.LEFT, this.TOP, this.PlotW(), 1.0, line, 0.5);
        let labX = this.LEFT + this.PlotW() + 10.0;
        this.m_axisTop = this.Text(card, n"axisTop", labX, this.TOP - 12.0, 18, "40 ms", dim);
        this.m_lab60 = this.Text(card, n"lab60", labX, this.TOP, 18, "60 fps  16.7 ms", dim);
        this.m_lab30 = this.Text(card, n"lab30", labX, this.TOP, 18, "30 fps  33.3 ms", dim);
        this.Text(card, n"axisZero", labX, this.TOP + this.BAR_H - 12.0, 18, "0", dim);

        let green = new HDRColor(0.3, 0.9, 0.4, 1.0);
        let i = 0;
        while i < this.N {
            let x = this.LEFT + Cast<Float>(i) * this.BAR_W;
            let bar = this.Rect(card, StringToName("b" + ToString(i)), x, this.TOP + this.BAR_H - 1.0,
                                this.BAR_W - 1.0, 1.0, green, 1.0);
            ArrayPush(this.m_bars, bar);
            let ours = this.Rect(card, StringToName("o" + ToString(i)), x, this.TOP + this.BAR_H - 1.0,
                                 this.BAR_W - 1.0, 1.0, this.OursColor(), 0.0);
            ArrayPush(this.m_ours, ours);
            let tick = this.Rect(card, StringToName("t" + ToString(i)), x, this.TOP + this.BAR_H + 6.0,
                                 this.BAR_W - 1.0, 10.0, dim, 0.0);
            ArrayPush(this.m_ticks, tick);
            i += 1;
        };
        this.m_cursor = this.Rect(card, n"cursor", this.LEFT, this.TOP, 2.0, this.BAR_H, white, 0.9);
        this.m_now = this.Text(card, n"now", this.LEFT, this.TOP - 22.0, 16, "now", white);

        // Two legend rows on one grid, each led by what it describes: a bar's colour, then a tick's. Both rows
        // end at the same x (4 x 270 = 6 x 180), so the block reads as one table.
        this.Text(card, n"lgBarsHead", this.LEFT, legendY, 18, "BARS", white);
        this.Swatch(card, n"lgBars", 0, 270.0, legendY, new HDRColor(0.3, 0.9, 0.4, 1.0), "under 16.7 ms (60 fps)", dim);
        this.Swatch(card, n"lgAmber", 1, 270.0, legendY, new HDRColor(0.98, 0.70, 0.15, 1.0), "under 33.3 ms (30 fps)", dim);
        this.Swatch(card, n"lgRed", 2, 270.0, legendY, new HDRColor(1.0, 0.3, 0.3, 1.0), "hitch, over 33.3 ms", dim);
        this.Swatch(card, n"lgOurs", 3, 270.0, legendY, this.OursColor(), "NightCityNet's part (foot)", dim);
        let y2 = legendY + 30.0;
        this.Text(card, n"lgTicksHead", this.LEFT, y2, 18, "TICKS", white);
        this.Swatch(card, n"lgTurn", 0, 180.0, y2, this.KindColor(1), "V spoke", dim);
        this.Swatch(card, n"lgEvent", 1, 180.0, y2, this.KindColor(2), "event to CET", dim);
        this.Swatch(card, n"lgSession", 2, 180.0, y2, this.KindColor(3), "session change", dim);
        this.Swatch(card, n"lgVoice", 3, 180.0, y2, this.KindColor(4), "voice line", dim);
        this.Swatch(card, n"lgSpawn", 4, 180.0, y2, this.KindColor(5), "body streamed", dim);
        this.Swatch(card, n"lgHooks", 5, 180.0, y2, this.KindColor(6), "hook over 2 ms", dim);
        this.PlaceRefs();
    }

    private func PlaceRefs() -> Void {
        if !IsDefined(this.m_root) { return; };
        let show30 = this.m_scaleMax > 33.3;
        if IsDefined(this.m_ref60) { this.m_ref60.SetMargin(inkMargin(this.LEFT, this.YOf(16.7), 0.0, 0.0)); };
        if IsDefined(this.m_lab60) { this.m_lab60.SetMargin(inkMargin(this.LEFT + this.PlotW() + 10.0, this.YOf(16.7) - 12.0, 0.0, 0.0)); };
        if IsDefined(this.m_ref30) {
            this.m_ref30.SetMargin(inkMargin(this.LEFT, this.YOf(33.3), 0.0, 0.0));
            this.m_ref30.SetOpacity(show30 ? 0.5 : 0.0);
        };
        if IsDefined(this.m_lab30) {
            this.m_lab30.SetMargin(inkMargin(this.LEFT + this.PlotW() + 10.0, this.YOf(33.3) - 12.0, 0.0, 0.0));
            this.m_lab30.SetOpacity(show30 ? 1.0 : 0.0);
        };
        if IsDefined(this.m_axisTop) { this.m_axisTop.SetText(FloatToStringPrec(this.m_scaleMax, 0) + " ms"); };
    }

    private func YOf(ms: Float) -> Float {
        let f = ms / this.m_scaleMax;
        if f > 1.0 { f = 1.0; };
        if f < 0.0 { f = 0.0; };
        return this.TOP + this.BAR_H * (1.0 - f);
    }

    private func OursColor() -> HDRColor { return new HDRColor(1.0, 0.35, 0.85, 1.0); }   // magenta: NightCityNet's share; cyan read as the event blue

    private func KindColor(kind: Int32) -> HDRColor {
        if kind == 1 { return new HDRColor(0.98, 0.70, 0.15, 1.0); };   // turn: amber
        if kind == 2 { return new HDRColor(0.35, 0.6, 1.0, 1.0); };     // event: blue
        if kind == 3 { return new HDRColor(1.0, 1.0, 1.0, 1.0); };      // session: white
        if kind == 4 { return new HDRColor(0.3, 0.9, 0.4, 1.0); };      // voice: green
        if kind == 5 { return new HDRColor(0.75, 0.4, 1.0, 1.0); };     // spawn: purple
        return new HDRColor(1.0, 0.3, 0.3, 1.0);                         // hooks: red
    }

    // One closed frame: its bar at the cursor with our share at its foot, the cursor on. `kind` is 0 for no
    // mark, else MarkKind.
    public func Push(ms: Float, oursMs: Float, kind: Int32) -> Bool {
        if !this.m_open { return false; };
        if ArraySize(this.m_bars) < this.N || ArraySize(this.m_ours) < this.N { return false; };
        let i = this.m_head;
        let f = ms / this.m_scaleMax;
        if f > 1.0 { f = 1.0; };
        if f < 0.0 { f = 0.0; };
        let h = this.BAR_H * f;
        if h < 1.0 { h = 1.0; };
        let x = this.LEFT + Cast<Float>(i) * this.BAR_W;
        let bar = this.m_bars[i];
        bar.SetSize(Vector2(this.BAR_W - 1.0, h));
        bar.SetMargin(inkMargin(x, this.TOP + this.BAR_H - h, 0.0, 0.0));
        if ms >= 33.3 {
            bar.SetTintColor(new HDRColor(1.0, 0.3, 0.3, 1.0));
        } else if ms >= 16.7 {
            bar.SetTintColor(new HDRColor(0.98, 0.70, 0.15, 1.0));
        } else {
            bar.SetTintColor(new HDRColor(0.3, 0.9, 0.4, 1.0));
        };
        // Our share: the same scale, never taller than the bar, hidden when under a pixel.
        let fo = oursMs / this.m_scaleMax;
        if fo > f { fo = f; };
        if fo < 0.0 { fo = 0.0; };
        let ho = this.BAR_H * fo;
        let ours = this.m_ours[i];
        if ho >= 1.0 {
            ours.SetSize(Vector2(this.BAR_W - 1.0, ho));
            ours.SetMargin(inkMargin(x, this.TOP + this.BAR_H - ho, 0.0, 0.0));
            ours.SetOpacity(1.0);
        } else {
            ours.SetOpacity(0.0);
        };
        let tick = this.m_ticks[i];
        if kind > 0 {
            tick.SetTintColor(this.KindColor(kind));
            tick.SetOpacity(1.0);
        } else {
            tick.SetOpacity(0.0);
        };
        this.m_head = (i + 1) % this.N;
        let cx = this.LEFT + Cast<Float>(this.m_head) * this.BAR_W;
        this.m_cursor.SetMargin(inkMargin(cx, this.TOP, 0.0, 0.0));
        this.m_now.SetMargin(inkMargin(cx - 14.0, this.TOP - 22.0, 0.0, 0.0));
        return true;
    }

    // The axis top. Bars already drawn keep their height: the axis moves slowly (native smooths it).
    public func Scale(maxMs: Float) -> Bool {
        if !this.m_open { return false; };
        if maxMs < 2.0 { maxMs = 2.0; };
        this.m_scaleMax = maxMs;
        this.PlaceRefs();
        return true;
    }

    public func SetText(line: String) -> Bool {
        if !this.m_open || !IsDefined(this.m_stats) { return false; };
        this.m_stats.SetText(line);
        return true;
    }

    public func CloseNow() -> Void {
        if IsDefined(this.m_root) {
            if IsDefined(this.m_parent) { this.m_parent.RemoveChild(this.m_root); };
            this.m_root = null;
            this.m_parent = null;
        };
        this.m_stats = null;
        this.m_axisTop = null;
        this.m_ref60 = null;
        this.m_ref30 = null;
        this.m_lab60 = null;
        this.m_lab30 = null;
        this.m_cursor = null;
        this.m_now = null;
        ArrayClear(this.m_bars);
        ArrayClear(this.m_ours);
        ArrayClear(this.m_ticks);
        this.m_head = 0;
        this.m_open = false;
    }

    public func IsOpen() -> Bool {
        return this.m_open;
    }
}

// --- Global wrappers, called from the DLL (rtti/Natives_FrameTrace.cpp) through RedsCall. ---

public static func NCN_FrameHudOpen() -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNFrameHudSystem") as NCNFrameHudSystem;
    if IsDefined(sys) { return sys.Open(); };
    return false;
}

public static func NCN_FrameHudPush(ms: Float, oursMs: Float, kind: Int32) -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNFrameHudSystem") as NCNFrameHudSystem;
    if IsDefined(sys) { return sys.Push(ms, oursMs, kind); };
    return false;
}

public static func NCN_FrameHudScale(maxMs: Float) -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNFrameHudSystem") as NCNFrameHudSystem;
    if IsDefined(sys) { return sys.Scale(maxMs); };
    return false;
}

public static func NCN_FrameHudText(line: String) -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNFrameHudSystem") as NCNFrameHudSystem;
    if IsDefined(sys) { return sys.SetText(line); };
    return false;
}

public static func NCN_FrameHudClose() -> Void {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNFrameHudSystem") as NCNFrameHudSystem;
    if IsDefined(sys) { sys.CloseNow(); };
}

public static func NCN_FrameHudIsOpen() -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNFrameHudSystem") as NCNFrameHudSystem;
    if IsDefined(sys) { return sys.IsOpen(); };
    return false;
}
