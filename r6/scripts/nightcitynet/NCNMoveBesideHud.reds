// NCNMoveBesideHud.reds — the move-beside overlay: movement vectors for V and every follower, V's heading and lead,
// and each beside follower's spot and last order. Design: docs/design/move-beside.md §10.
//
// WHAT is the DLL's (rtti/Natives_MoveBeside.cpp), pushed from tick:beside as world-space segments, one call per
// line; the projection to the screen is done here, on the frame of the push. A fixed pool built once, on a
// full-screen non-interactive canvas on the HUD layer, removed on close. A line is a 2 px rect pivoted at one end.
//
// If launch shows a redscript compile error: delete r6\scripts\nightcitynet\NCNMoveBesideHud.reds and check
// r6\logs\redscript_rCURRENT.log. The DLL degrades to no overlay when this is absent -- it says so once.

public class NCNMoveBesideHudSystem extends ScriptableSystem {
    private let m_root: ref<inkCanvas>;
    private let m_parent: wref<inkCompoundWidget>;
    private let m_open: Bool;
    private let m_lines: array<ref<inkImage>>;
    private let N: Int32;

    private func OnAttach() -> Void {
        this.m_open = false;
        this.N = 32;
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

    private func Build(parent: ref<inkCompoundWidget>) -> Void {
        let card = new inkCanvas();
        card.SetName(n"ncnMoveBesideHud");
        card.SetAnchor(inkEAnchor.Fill);
        card.SetInteractive(false);
        card.Reparent(parent);
        this.m_root = card;
        this.m_parent = parent;
        let i = 0;
        while i < this.N {
            let r = new inkImage();
            r.SetName(StringToName("l" + ToString(i)));
            r.SetAtlasResource(r"base\\gameplay\\gui\\common\\shapes\\atlas_shapes_sync.inkatlas");
            r.SetTexturePart(n"rect_shape_bg");
            r.SetNineSliceScale(true);
            r.SetAnchor(inkEAnchor.TopLeft);
            r.SetAnchorPoint(Vector2(0.0, 0.5));
            r.SetRenderTransformPivot(Vector2(0.0, 0.5));
            r.SetSize(Vector2(1.0, 3.0));
            r.SetOpacity(0.0);
            r.Reparent(card);
            ArrayPush(this.m_lines, r);
            i += 1;
        };
    }

    // The canvas in its own units; the HUD's reference size until the layout has run.
    private func Size() -> Vector2 {
        let s = IsDefined(this.m_root) ? this.m_root.GetSize() : Vector2(0.0, 0.0);
        if s.X < 1.0 || s.Y < 1.0 { return Vector2(3840.0, 2160.0); };
        return s;
    }

    // NDC (-1..1, y up) to canvas units -- the convention is UNMEASURED (Probe reads it). False far off the screen.
    private func ToCanvas(p: Vector4, out at: Vector2) -> Bool {
        let cam = GameInstance.GetCameraSystem(GetGameInstance());
        if !IsDefined(cam) { return false; };
        let q = cam.ProjectPoint(p);
        if q.X < -1.5 || q.X > 1.5 || q.Y < -1.5 || q.Y > 1.5 { return false; };
        let s = this.Size();
        at = Vector2((q.X * 0.5 + 0.5) * s.X, (0.5 - q.Y * 0.5) * s.Y);
        return true;
    }

    private func KindColor(kind: Int32) -> HDRColor {
        if kind == 1 { return new HDRColor(0.2, 0.9, 1.0, 1.0); };     // V's movement: cyan
        if kind == 2 { return new HDRColor(1.0, 0.85, 0.2, 1.0); };    // a follower's movement: yellow
        if kind == 3 { return new HDRColor(1.0, 1.0, 1.0, 1.0); };     // V's heading and lead: white
        if kind == 4 { return new HDRColor(0.3, 0.95, 0.4, 1.0); };    // body to its spot: green
        if kind == 5 { return new HDRColor(1.0, 0.35, 0.85, 1.0); };   // the order sent: magenta
        return new HDRColor(1.0, 0.3, 0.3, 1.0);                        // the spot itself: red
    }

    // One segment a to b, world space. `kind` 6 and up draw a short cross bar at a. False = not open or off screen.
    public func Line(slot: Int32, ax: Float, ay: Float, az: Float, bx: Float, by: Float, bz: Float, kind: Int32) -> Bool {
        if !this.m_open || slot < 0 || slot >= ArraySize(this.m_lines) { return false; };
        let w = this.m_lines[slot];
        let a: Vector2;
        let b: Vector2;
        if !this.ToCanvas(Vector4(ax, ay, az, 1.0), a) || !this.ToCanvas(Vector4(bx, by, bz, 1.0), b) {
            w.SetOpacity(0.0);
            return false;
        };
        let dx = b.X - a.X;
        let dy = b.Y - a.Y;
        let len = SqrtF(dx * dx + dy * dy);
        // AcosF, not AtanF: the scripts' only AtanF callers leave its argument order unreadable.
        let ang = 0.0;
        if len > 0.001 { ang = Rad2Deg(AcosF(ClampF(dx / len, -1.0, 1.0))); };
        if dy < 0.0 { ang = -ang; };
        let thick = 3.0;
        if kind >= 5 { thick = 8.0; };
        if len < thick { len = thick; };
        w.SetSize(Vector2(len, thick));
        w.SetMargin(inkMargin(a.X, a.Y, 0.0, 0.0));
        w.SetRotation(ang);
        w.SetTintColor(this.KindColor(kind));
        w.SetOpacity(0.9);
        return true;
    }

    // Every slot from `from` on hidden: what this frame did not draw.
    public func HideFrom(from: Int32) -> Bool {
        if !this.m_open { return false; };
        let i = from;
        if i < 0 { i = 0; };
        while i < ArraySize(this.m_lines) {
            this.m_lines[i].SetOpacity(0.0);
            i += 1;
        };
        return true;
    }

    // The measurement the overlay rests on: one point's raw projection and the canvas size.
    public func Probe(x: Float, y: Float, z: Float) -> String {
        let cam = GameInstance.GetCameraSystem(GetGameInstance());
        if !IsDefined(cam) { return "no camera"; };
        let q = cam.ProjectPoint(Vector4(x, y, z, 1.0));
        let s = IsDefined(this.m_root) ? this.m_root.GetSize() : Vector2(0.0, 0.0);
        return "proj=(" + FloatToStringPrec(q.X, 4) + ", " + FloatToStringPrec(q.Y, 4) + ", " + FloatToStringPrec(q.Z, 4)
            + ", " + FloatToStringPrec(q.W, 4) + ") canvas=" + FloatToStringPrec(s.X, 0) + "x" + FloatToStringPrec(s.Y, 0);
    }

    public func CloseNow() -> Void {
        if IsDefined(this.m_root) {
            if IsDefined(this.m_parent) { this.m_parent.RemoveChild(this.m_root); };
            this.m_root = null;
            this.m_parent = null;
        };
        ArrayClear(this.m_lines);
        this.m_open = false;
    }

    public func IsOpen() -> Bool {
        return this.m_open;
    }
}

// --- Global wrappers, called from the DLL (rtti/Natives_MoveBeside.cpp) through RedsCall. ---

public static func NCN_BesideHudOpen() -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMoveBesideHudSystem") as NCNMoveBesideHudSystem;
    if IsDefined(sys) { return sys.Open(); };
    return false;
}

public static func NCN_BesideHudLine(slot: Int32, ax: Float, ay: Float, az: Float, bx: Float, by: Float, bz: Float, kind: Int32) -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMoveBesideHudSystem") as NCNMoveBesideHudSystem;
    if IsDefined(sys) { return sys.Line(slot, ax, ay, az, bx, by, bz, kind); };
    return false;
}

public static func NCN_BesideHudHideFrom(from: Int32) -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMoveBesideHudSystem") as NCNMoveBesideHudSystem;
    if IsDefined(sys) { return sys.HideFrom(from); };
    return false;
}

public static func NCN_BesideHudProbe(x: Float, y: Float, z: Float) -> String {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMoveBesideHudSystem") as NCNMoveBesideHudSystem;
    if IsDefined(sys) { return sys.Probe(x, y, z); };
    return "no system";
}

public static func NCN_BesideHudClose() -> Void {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMoveBesideHudSystem") as NCNMoveBesideHudSystem;
    if IsDefined(sys) { sys.CloseNow(); };
}

public static func NCN_BesideHudIsOpen() -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMoveBesideHudSystem") as NCNMoveBesideHudSystem;
    if IsDefined(sys) { return sys.IsOpen(); };
    return false;
}
