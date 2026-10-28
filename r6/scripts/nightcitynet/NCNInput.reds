// NCNInput.reds — native in-game text box for NightCityNet, driven from CET Lua.
//
// CET Lua cannot reach HubTextInput.Create() (a redscript static), so this helper
// does the native-UI part and exposes plain global funcs the Lua bridge calls as
//   Game.NCN_OpenInput() / Game.NCN_PollInput() / Game.NCN_CloseInput().
//
// The field lives inside a REAL input-owning modal popup (NCNInputPopup, a Codeware
// InGamePopup registered through the game's PopupsManager) -- NOT a bare HUD-layer
// widget. Being a blocking popup makes the game route input to us, so Enter no longer
// leaks to the dialogue wheel the way it did with the old HUD overlay (see
// docs/modules/native-input-box.md). We push only the ModalPopup context (not the
// fullscreen modal visual state) so the world stays live and visible while you type.
//
// Position (X/Y offset from screen centre) and bar size are CET-tunable via the debug
// menu -> NCN_OpenInput(x,y) + NCN_SetInputSize(w,h).
//
// HubTextInput / TextInput / InGamePopup come from Codeware (Codeware.UI) — hence the
// import.
//
// If the game shows a redscript compile error at launch: DELETE this file
// (r6\scripts\nightcitynet\NCNInput.reds) and check r6\logs\redscript_rCURRENT.log.
// The Lua side degrades gracefully when these funcs are absent.

import Codeware.UI.*

// A slim, input-owning modal that hosts the text field. InGamePopup gives us the real
// popup registration (input ownership) + ModalPopup context for free; we drop the alert
// vignette, blur and time dilation because this is a talk box, not a menu.
public class NCNInputPopup extends InGamePopup {
    private let m_input: ref<HubTextInput>;
    private let m_posX: Float;   // X offset from screen centre (px, CET-tunable)
    private let m_posY: Float;   // Y offset from screen centre (px, +down)
    private let m_barW: Float;
    private let m_barH: Float;
    private let m_closeWanted: Bool;   // closed before Codeware attached it; see Dismiss

    // Set before Open(). x/y are a pixel offset from screen centre; w/h are the bar size.
    public func Configure(x: Float, y: Float, w: Float, h: Float) -> Void {
        this.m_posX = x;
        this.m_posY = y;
        this.m_barW = w;
        this.m_barH = h;
    }

    protected cb func OnCreate() {
        super.OnCreate();

        // The red alert vignette is for warnings; a chat box does not want it.
        if IsDefined(this.m_vignette) { this.m_vignette.SetVisible(false); };

        let barW = this.m_barW > 1.0 ? this.m_barW : 770.0;
        let barH = this.m_barH > 1.0 ? this.m_barH : 88.0;

        // Stay centre-anchored (renders reliably regardless of the popup's nesting) and
        // move via translation -- an offset from centre, so CET X/Y are easy to reason
        // about and (0,0) = dead centre.
        this.m_container.SetSize(Vector2(barW, barH));
        this.m_container.SetMargin(inkMargin(0.0, 0.0, 0.0, 0.0));
        this.m_container.SetTranslation(Vector2(this.m_posX, this.m_posY));

        // Real game input-field look: the shared shape atlas + settings "Button" style,
        // the same dark rounded fill + frame vanilla dropdowns/fields use.
        let bg = new inkImage();
        bg.SetName(n"Background");
        bg.SetAnchor(inkEAnchor.Fill);
        bg.SetAtlasResource(r"base\\gameplay\\gui\\common\\shapes\\atlas_shapes_sync.inkatlas");
        bg.SetTexturePart(n"rect_shape_bg");
        bg.SetNineSliceScale(true);
        bg.SetStyle(r"base\\gameplay\\gui\\fullscreen\\settings\\settings.inkstyle");
        bg.BindProperty(n"tintColor", n"Button.bgColor");
        bg.BindProperty(n"opacity", n"Button.bgOpacity");
        bg.Reparent(this.m_container);

        let fg = new inkImage();
        fg.SetName(n"Foreground");
        fg.SetAnchor(inkEAnchor.Fill);
        fg.SetAtlasResource(r"base\\gameplay\\gui\\common\\shapes\\atlas_shapes_sync.inkatlas");
        fg.SetTexturePart(n"rect_shape_fg");
        fg.SetNineSliceScale(true);
        fg.SetStyle(r"base\\gameplay\\gui\\fullscreen\\settings\\settings.inkstyle");
        fg.BindProperty(n"tintColor", n"Button.frameColor");
        fg.BindProperty(n"opacity", n"Button.frameOpacity");
        fg.Reparent(this.m_container);

        // Codeware's TextFlow is top-aligned inside the field, so a stretched field pushes
        // the letters into the top border. Keep the natural 64px height, vertically centred;
        // width tracks the bar (32px inset each side).
        let input = HubTextInput.Create();
        input.SetText("");
        let w = input.GetRootWidget();
        w.SetAnchor(inkEAnchor.CenterLeft);
        w.SetAnchorPoint(Vector2(0.0, 0.5));
        w.SetSize(Vector2(barW - 64.0, 64.0));
        w.SetMargin(inkMargin(32.0, 0.0, 0.0, 0.0));
        input.Reparent(this);   // into m_container (GetContainerWidget)
        this.m_input = input;
    }

    protected cb func OnInitialize() {
        super.OnInitialize();
        // We own Enter/Esc through NCNInputSystem's Input/Key hook; stop the base popup
        // from also closing itself on the cancel action (would double-close / desync).
        this.m_closeAction = n"";
        if IsDefined(this.m_input) {
            this.GetGameController().RequestSetFocus(this.m_input.GetRootWidget());
        };
    }

    // Codeware attaches a frame or more after Open, and Close before that is a silent no-op (Detach
    // skips an uninitialised popup) -- the box then appears unowned, holding the game_popup slot for
    // the process. So a close is remembered and carried out here once it is attached.
    public func Dismiss() -> Void {
        this.m_closeWanted = true;
        this.Close();
    }

    protected cb func OnAttach() {
        super.OnAttach();
        if this.m_closeWanted { this.Close(); };
    }

    // Keep the world live and unblurred -- a talk box, not a menu.
    protected func SetTimeDilation() {}
    protected func ResetTimeDilation() {}
    protected func SetBackgroundBlur() {}
    protected func ResetBackgroundBlur() {}

    // Push ONLY the ModalPopup input context, NOT the fullscreen visual state
    // (RequestNewVisualState(inkModalPopupState)) -- that state hides the live world and,
    // with blur off, renders black. Input ownership comes from the blocking popup + context.
    //
    // The push is COUNTED on the system, not just here. A context outlives the object that pushed
    // it: if the popup is stranded (session change, a teardown that never completes) the game sits
    // in a modal state with no cursor and nothing left to close it. The count is what lets
    // NCN_UnstickInput give back exactly what we took -- never more, so another mod's stack is safe.
    protected func SetUIContext() {
        let uiSystem = GameInstance.GetUISystem(this.GetGame());
        uiSystem.PushGameContext(UIGameContext.ModalPopup);
        let sys = GameInstance.GetScriptableSystemsContainer(this.GetGame()).Get(n"NCNInputSystem") as NCNInputSystem;
        if IsDefined(sys) { sys.NoteContextPushed(); };
    }
    protected func ResetUIContext() {
        let uiSystem = GameInstance.GetUISystem(this.GetGame());
        uiSystem.PopGameContext(UIGameContext.ModalPopup);
        let sys = GameInstance.GetScriptableSystemsContainer(this.GetGame()).Get(n"NCNInputSystem") as NCNInputSystem;
        if IsDefined(sys) { sys.NoteContextPopped(); };
    }

    public func GetText() -> String {
        if !IsDefined(this.m_input) { return ""; };
        return this.m_input.GetText();
    }

    // DID THE MANAGER ACTUALLY TAKE IT. Creating the popup and showing it are different events, and
    // only the first is ours: CustomPopupManager.ShowPopup drops the request WITHOUT A WORD when the
    // popup's queue is already occupied --
    //
    //     if ArrayContains(this.m_notificationQueues, popupController.GetQueueName()) { return; }
    //
    // We then set state=1 and reported success, so keys were captured by a box that was never put up.
    //
    // TRUE HERE DOES NOT MEAN YOU CAN SEE IT. This says the manager attached the widget, not that the
    // widget is anywhere on screen -- an attached box reads true while sitting past the edge of the
    // viewport, which is what "I can write but cannot see it" actually turned out to be (a stale
    // config position; NCNInput.lua SetPos). Do not let a caller read this as "visible".
    //
    // m_notificationData is set in CustomPopup.Attach, i.e. only once the manager really put it up,
    // and it is protected -- readable here because this IS a CustomPopup. Attach is asynchronous, so
    // a caller must give it a beat before believing a false.
    public func IsShown() -> Bool {
        return IsDefined(this.m_notificationData);
    }
}

public class NCNInputSystem extends ScriptableSystem {
    private let m_popup: ref<NCNInputPopup>;
    private let m_state: Int32;     // 0 idle, 1 open, 2 submitted, 3 cancelled
    private let m_text: String;
    private let m_barW: Float;      // bar size (CET-tunable via NCN_SetInputSize)
    private let m_barH: Float;
    private let m_ctxDepth: Int32;  // ModalPopup pushes we owe the UISystem (see NCNInputPopup.SetUIContext)

    private func OnAttach() -> Void {
        this.m_state = 0;
        this.m_barW = 770.0;
        this.m_barH = 88.0;
        this.m_ctxDepth = 0;
        // Enter/Esc arrive here even under the modal. Registered for the session and NEVER unregistered
        // from OnKey: dropping the last Input/Key listener mid-dispatch CTDs (native-input-box.md).
        GameInstance.GetCallbackSystem().RegisterCallback(n"Input/Key", this, n"OnKey");
    }

    public func NoteContextPushed() -> Void { this.m_ctxDepth += 1; }
    public func NoteContextPopped() -> Void { if this.m_ctxDepth > 0 { this.m_ctxDepth -= 1; }; }

    // Bar size in px. 0/negative leaves the current value (and the popup falls back to
    // its own 770x88 default if never set), so this is safe to call at any time.
    public func SetSize(w: Float, h: Float) -> Void {
        if w > 1.0 { this.m_barW = w; };
        if h > 1.0 { this.m_barH = h; };
    }

    // x, y are a pixel offset from screen centre (CET debug-menu X/Y); +y = down.
    public func Open(x: Float, y: Float) -> Bool {
        if Equals(this.m_state, 1) { this.Teardown(); };

        let inkSystem = GameInstance.GetInkSystem();
        if !IsDefined(inkSystem) { return false; };
        let layer = inkSystem.GetLayer(n"inkHUDLayer");
        if !IsDefined(layer) { return false; };
        let controller = layer.GetGameController() as inkGameController;
        if !IsDefined(controller) { return false; };

        // THE POPUP ONLY APPEARS IF CODEWARE'S MANAGER HAS BOUND TO THIS SESSION'S PopupsManager
        // (it binds in PopupsManager.OnPlayerAttach), and it silently drops the request if the
        // "game_popup" queue is still occupied. Without this check Open() reported success anyway:
        // Lua logged "native input open", started a turn, and left the player waiting on a box that
        // never came -- while the turn, the ModalPopup context and the key state all thought it had.
        let mgr = CustomPopupManager.GetInstance();
        if !IsDefined(mgr) || !mgr.IsInitialized() { return false; };

        // Real input-owning modal: the popup registers through PopupsManager and pushes
        // ModalPopup itself, so we no longer push context or set focus by hand.
        let popup = new NCNInputPopup();
        popup.Configure(x, y, this.m_barW, this.m_barH);
        popup.Open(controller);
        this.m_popup = popup;

        this.m_state = 1;
        this.m_text = "";
        return true;
    }

    private cb func OnKey(event: ref<KeyInputEvent>) -> Void {
        if NotEquals(this.m_state, 1) { return; };
        if !Equals(s"\(event.GetAction())", "IACT_Press") { return; };
        let key = s"\(event.GetKey())";
        if Equals(key, "IK_Enter") || Equals(key, "IK_NumpadEnter") {
            this.m_text = this.ReadText();
            this.m_state = 2;
            this.Teardown();
        } else {
            if Equals(key, "IK_Escape") {
                this.m_state = 3;
                this.Teardown();
            };
        };
    }

    private func ReadText() -> String {
        if !IsDefined(this.m_popup) { return ""; };
        return this.m_popup.GetText();
    }

    private func Teardown() -> Void {
        if IsDefined(this.m_popup) {
            // Close() queues the hide: InGamePopup pops the ModalPopup context and
            // PopupsManager removes the widget -- no lingering field, no context leak.
            this.m_popup.Dismiss();
            this.m_popup = null;
        };
    }

    // "" = still open / idle; "submit:<text>"; "cancel".
    public func Poll() -> String {
        if Equals(this.m_state, 2) { this.m_state = 0; return "submit:" + this.m_text; };
        if Equals(this.m_state, 3) { this.m_state = 0; return "cancel"; };
        return "";
    }

    public func CloseNow() -> Void {
        if Equals(this.m_state, 1) { this.m_state = 3; this.Teardown(); };
    }

    // True while the text box is open (state 1).
    public func IsOpen() -> Bool {
        return Equals(this.m_state, 1);
    }

    // OPEN AND ATTACHED ARE DIFFERENT QUESTIONS. IsOpen is what we believe; this is whether the popup
    // manager took the widget. They disagree when ShowPopup silently dropped the request -- queue
    // busy. Neither of them answers "is it on screen"; see NCNInputPopup.IsShown.
    public func IsShown() -> Bool {
        return IsDefined(this.m_popup) && this.m_popup.IsShown();
    }

    // What the widget side ACTUALLY looks like, for the log. m_state is what we believe; the rest is
    // what the game says. It reports no geometry, so it cannot tell you the box is off-screen -- the
    // one failure that looked identical from the player's side.
    public func Diag() -> String {
        let mgr = CustomPopupManager.GetInstance();
        let ready = IsDefined(mgr) && mgr.IsInitialized();
        let bb = GameInstance.GetBlackboardSystem(GetGameInstance()).Get(GetAllBlackboardDefs().UI_System);
        let inMenu = IsDefined(bb) && bb.GetBool(GetAllBlackboardDefs().UI_System.IsInMenu);
        // shown= is the one that matters when nothing came up: popup= only says the object exists,
        // which it does even when the manager dropped the request.
        return s"state=\(this.m_state) popup=\(IsDefined(this.m_popup)) shown=\(this.IsShown()) ctxDepth=\(this.m_ctxDepth) popupMgrReady=\(ready) isInMenu=\(inMenu)";
    }

    // LAST RESORT: the game is in a modal/menu state with no cursor and no way out, and we are the
    // suspect. If a popup object is still alive, closing it is enough -- it pops its own context on
    // hide. Only when nothing is left to close do we hand back the contexts ourselves, and only as
    // many as we pushed: popping one we do not own would corrupt the stack for every other UI.
    public func Unstick() -> String {
        let hadPopup = IsDefined(this.m_popup);
        this.m_state = 0;
        this.Teardown();
        // A popup we still hold gets closed the normal way -- forcing the context here too would pop
        // twice once its OnHide lands. If the hide never lands, m_popup is null by now, so calling
        // again escalates to the force-pop below. Two presses, never a corrupted stack.
        if hadPopup {
            return s"closed a live popup; it pops its own context (depth=\(this.m_ctxDepth)). Still stuck? press again.";
        };
        if this.m_ctxDepth <= 0 { return "nothing of ours was open -- this menu is not ours"; };
        let uiSystem = GameInstance.GetUISystem(GetGameInstance());
        let popped = this.m_ctxDepth;
        while this.m_ctxDepth > 0 {
            uiSystem.PopGameContext(UIGameContext.ModalPopup);
            this.m_ctxDepth -= 1;
        };
        return s"no popup left; popped \(popped) stranded ModalPopup context(s)";
    }

    // Submit the current text programmatically. Kept for the "press the open hotkey
    // again to send" path; with a real modal Enter is now safe too, so this is a
    // belt-and-suspenders convenience rather than the only safe way to send.
    public func SubmitNow() -> Void {
        if Equals(this.m_state, 1) {
            this.m_text = this.ReadText();
            this.m_state = 2;
            this.Teardown();
        };
    }
}

// --- Global wrappers, callable from CET Lua as Game.NCN_OpenInput() etc. ---

public static func NCN_OpenInput(x: Float, y: Float) -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNInputSystem") as NCNInputSystem;
    if IsDefined(sys) { return sys.Open(x, y); };
    return false;
}

public static func NCN_SetInputSize(w: Float, h: Float) -> Void {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNInputSystem") as NCNInputSystem;
    if IsDefined(sys) { sys.SetSize(w, h); };
}

public static func NCN_PollInput() -> String {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNInputSystem") as NCNInputSystem;
    if IsDefined(sys) { return sys.Poll(); };
    return "";
}

public static func NCN_CloseInput() -> Void {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNInputSystem") as NCNInputSystem;
    if IsDefined(sys) { sys.CloseNow(); };
}

public static func NCN_SubmitInput() -> Void {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNInputSystem") as NCNInputSystem;
    if IsDefined(sys) { sys.SubmitNow(); };
}

public static func NCN_InputDiag() -> String {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNInputSystem") as NCNInputSystem;
    if IsDefined(sys) { return sys.Diag(); };
    return "(NCNInputSystem missing)";
}

public static func NCN_UnstickInput() -> String {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNInputSystem") as NCNInputSystem;
    if IsDefined(sys) { return sys.Unstick(); };
    return "(NCNInputSystem missing)";
}

// Single source of truth for "is the box open" — the Lua side must NOT mirror
// this (a stale mirror once wedged the TalkType hotkey into its Send branch).
// Open AND attached -- NOT "on screen". Lua polls this to catch the dropped-request case: state says
// open, the manager never took it, and every keystroke goes into something that was never put up.
public static func NCN_IsInputShown() -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNInputSystem") as NCNInputSystem;
    if IsDefined(sys) { return sys.IsShown(); };
    return false;
}

public static func NCN_IsInputOpen() -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNInputSystem") as NCNInputSystem;
    if IsDefined(sys) { return sys.IsOpen(); };
    return false;
}
