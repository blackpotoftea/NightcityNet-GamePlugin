// NCNMoneyPrompt.reds — native "an NPC is asking you for eddies" yes/no card.
//
// Driven from CET Lua exactly like NCNInput: this file builds the native ink card and
// exposes plain globals the Lua bridge calls as Game.NCN_MoneyPromptOpen() etc. UNLIKE
// NCNInput this is NOT an input-owning modal popup -- it is a light HUD-layer card
// anchored to the SIDE, so the world stays live and the player is never frozen while
// deciding. We read the answer through the low-level Input/Key hook (the same hook CET
// hotkeys ride, so it fires during normal gameplay): Y = pay, N / Esc = refuse.
//
// The card is parented into the HUD layer's root compound widget and REMOVED on answer
// (Teardown), so nothing lingers. Y/N have no destructive default binds on foot, so
// reading them off the shared hook without owning input is safe.
//
// If launch shows a redscript compile error: delete
// r6\scripts\nightcitynet\NCNMoneyPrompt.reds and check r6\logs\redscript_rCURRENT.log.
// The Lua side degrades gracefully when these funcs are absent (it falls back to the
// previous behaviour: pay the request).

public class NCNMoneyPromptSystem extends ScriptableSystem {
    private let m_root: ref<inkCanvas>;
    private let m_parent: wref<inkCompoundWidget>;   // HUD root we parented into (for removal)
    private let m_state: Int32;          // 0 idle, 1 open, 2 yes, 3 no
    private let m_offX: Float;           // px gap from the RIGHT screen edge (tunable)
    private let m_offY: Float;           // px vertical offset from centre (+down, tunable)

    private func OnAttach() -> Void {
        this.m_state = 0;
        this.m_offX = 80.0;
        this.m_offY = 0.0;
        // Registered for the session and NEVER unregistered from OnKey: dropping the last Input/Key
        // listener mid-dispatch CTDs (native-input-box.md).
        GameInstance.GetCallbackSystem().RegisterCallback(n"Input/Key", this, n"OnKey");
    }

    // Card position. x = gap from the right edge; y = vertical offset from centre (+down).
    public func SetPos(x: Float, y: Float) -> Void {
        this.m_offX = x;
        this.m_offY = y;
    }

    // name = who is asking; body = the one line that matters. False if the HUD layer is not up
    // (Lua then falls back to whatever the caller did before the card existed).
    //
    // THE BODY IS A STRING, not an amount: the same card asks "500 eddies" and "wants to take this
    // further". One widget, one key hook, one teardown -- a second card would be a second copy of all
    // three, and the money one is already proven in play.
    public func Open(name: String, body: String, yesLabel: String) -> Bool {
        if Equals(this.m_state, 1) { this.Teardown(); };

        let inkSystem = GameInstance.GetInkSystem();
        if !IsDefined(inkSystem) { return false; };
        let layer = inkSystem.GetLayer(n"inkHUDLayer");
        if !IsDefined(layer) { return false; };
        let controller = layer.GetGameController() as inkGameController;
        if !IsDefined(controller) { return false; };
        let hudRoot = controller.GetRootCompoundWidget();
        if !IsDefined(hudRoot) { return false; };

        this.Build(hudRoot, name, body, yesLabel);
        this.m_state = 1;
        return true;
    }

    // Compose + lay out the card. All colours/sizes inline -- this is the only place they live.
    private func Build(parent: ref<inkCompoundWidget>, name: String, body: String,
                       yesLabel: String) -> Void {
        let font = "base\\gameplay\\gui\\fonts\\raj\\raj.inkfontfamily";

        let card = new inkCanvas();
        card.SetName(n"ncnMoneyPrompt");
        card.SetAnchor(inkEAnchor.CenterRight);
        card.SetAnchorPoint(Vector2(1.0, 0.5));
        card.SetSize(Vector2(460.0, 160.0));
        // CenterRight anchor: the RIGHT margin pushes the card left off the screen edge; the
        // TOP margin nudges it down from centre. (0,0) = hugging the right edge, mid-height.
        card.SetMargin(inkMargin(0.0, this.m_offY, this.m_offX, 0.0));
        card.SetInteractive(false);
        card.Reparent(parent);
        this.m_root = card;
        this.m_parent = parent;

        // Dark rounded fill -- the shared shapes atlas vanilla fields use (proven in NCNInput).
        let bg = new inkImage();
        bg.SetName(n"bg");
        bg.SetAnchor(inkEAnchor.Fill);
        bg.SetAtlasResource(r"base\\gameplay\\gui\\common\\shapes\\atlas_shapes_sync.inkatlas");
        bg.SetTexturePart(n"rect_shape_bg");
        bg.SetNineSliceScale(true);
        bg.SetTintColor(new HDRColor(0.02, 0.03, 0.05, 1.0));
        bg.SetOpacity(0.92);
        bg.Reparent(card);

        // Amber frame around it.
        let fg = new inkImage();
        fg.SetName(n"fg");
        fg.SetAnchor(inkEAnchor.Fill);
        fg.SetAtlasResource(r"base\\gameplay\\gui\\common\\shapes\\atlas_shapes_sync.inkatlas");
        fg.SetTexturePart(n"rect_shape_fg");
        fg.SetNineSliceScale(true);
        fg.SetTintColor(new HDRColor(0.98, 0.70, 0.15, 1.0));
        fg.SetOpacity(0.85);
        fg.Reparent(card);

        // Title: who is asking (amber, upper-case).
        let title = new inkText();
        title.SetName(n"title");
        title.SetFontFamily(font, n"Medium");
        title.SetFontSize(26);
        title.SetLetterCase(textLetterCase.UpperCase);
        title.SetTintColor(new HDRColor(1.0, 0.78, 0.22, 1.0));
        title.SetText(name);
        title.SetAnchor(inkEAnchor.TopLeft);
        title.SetMargin(inkMargin(26.0, 20.0, 0.0, 0.0));
        title.Reparent(card);

        // Body: the line that matters, so it is the biggest.
        let bodyText = new inkText();
        bodyText.SetName(n"body");
        bodyText.SetFontFamily(font, n"Semi_Bold");
        bodyText.SetFontSize(36);
        bodyText.SetTintColor(new HDRColor(0.92, 0.95, 0.98, 1.0));
        bodyText.SetText(body);
        bodyText.SetAnchor(inkEAnchor.TopLeft);
        bodyText.SetMargin(inkMargin(26.0, 58.0, 0.0, 0.0));
        bodyText.Reparent(card);

        // Hint row: the choice keys (dim).
        let hint = new inkText();
        hint.SetName(n"hint");
        hint.SetFontFamily(font, n"Medium");
        hint.SetFontSize(26);
        hint.SetTintColor(new HDRColor(0.64, 0.70, 0.76, 1.0));
        hint.SetText(s"[Y]  \(yesLabel)            [N] / Esc  Refuse");
        hint.SetAnchor(inkEAnchor.TopLeft);
        hint.SetMargin(inkMargin(26.0, 110.0, 0.0, 0.0));
        hint.Reparent(card);
    }

    private cb func OnKey(event: ref<KeyInputEvent>) -> Void {
        if NotEquals(this.m_state, 1) { return; };
        if !Equals(s"\(event.GetAction())", "IACT_Press") { return; };
        let key = s"\(event.GetKey())";
        if Equals(key, "IK_Y") {
            this.m_state = 2;
            this.Teardown();
        } else {
            if Equals(key, "IK_N") || Equals(key, "IK_Escape") {
                this.m_state = 3;
                this.Teardown();
            };
        };
    }

    private func Teardown() -> Void {
        if IsDefined(this.m_root) {
            if IsDefined(this.m_parent) { this.m_parent.RemoveChild(this.m_root); };
            this.m_root = null;
            this.m_parent = null;
        };
    }

    // An answer from outside the keyboard (the MCP's prompt_answer): the states a Y or N press sets.
    public func Answer(yes: Bool) -> Bool {
        if NotEquals(this.m_state, 1) { return false; };
        this.m_state = yes ? 2 : 3;
        this.Teardown();
        return true;
    }

    // "" = still open / idle; "yes"; "no".
    public func Poll() -> String {
        if Equals(this.m_state, 2) { this.m_state = 0; return "yes"; };
        if Equals(this.m_state, 3) { this.m_state = 0; return "no"; };
        return "";
    }

    // Dismiss WITHOUT producing a yes/no (lifecycle teardown / a superseding request).
    public func CloseNow() -> Void {
        if Equals(this.m_state, 1) { this.Teardown(); };
        this.m_state = 0;
    }

    public func IsOpen() -> Bool {
        return Equals(this.m_state, 1);
    }
}

// --- Global wrappers, callable from CET Lua as Game.NCN_MoneyPromptOpen() etc. ---

public static func NCN_MoneyPromptOpen(name: String, amount: Int32) -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMoneyPromptSystem") as NCNMoneyPromptSystem;
    if IsDefined(sys) { return sys.Open(name, s"Asking you for \(amount) eddies", "Pay"); };
    return false;
}

// THE SAME CARD, ANY QUESTION. One widget, one key hook, one teardown -- everything else that needs a
// yes/no from V comes through here rather than building a second card beside a proven one. Poll,
// Close, IsOpen and SetPos are shared as they stand.
public static func NCN_PromptOpen(name: String, body: String, yesLabel: String) -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMoneyPromptSystem") as NCNMoneyPromptSystem;
    if IsDefined(sys) { return sys.Open(name, body, yesLabel); };
    return false;
}

public static func NCN_MoneyPromptSetPos(x: Float, y: Float) -> Void {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMoneyPromptSystem") as NCNMoneyPromptSystem;
    if IsDefined(sys) { sys.SetPos(x, y); };
}

public static func NCN_MoneyPromptPoll() -> String {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMoneyPromptSystem") as NCNMoneyPromptSystem;
    if IsDefined(sys) { return sys.Poll(); };
    return "";
}

public static func NCN_MoneyPromptClose() -> Void {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMoneyPromptSystem") as NCNMoneyPromptSystem;
    if IsDefined(sys) { sys.CloseNow(); };
}

public static func NCN_MoneyPromptAnswer(yes: Bool) -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMoneyPromptSystem") as NCNMoneyPromptSystem;
    if IsDefined(sys) { return sys.Answer(yes); };
    return false;
}

public static func NCN_MoneyPromptIsOpen() -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMoneyPromptSystem") as NCNMoneyPromptSystem;
    if IsDefined(sys) { return sys.IsOpen(); };
    return false;
}
