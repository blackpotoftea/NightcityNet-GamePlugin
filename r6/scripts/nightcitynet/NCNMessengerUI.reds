// NCNMessengerUI.reds — the compose affordance in the fullscreen messenger.
//
// Hooks a vanilla controller rather than building a screen. The "New message" button is not a widget
// we draw: it is one of the baked REPLY slots re-texted at runtime (NCNMessenger.ArmCompose), so
// vanilla renders it, styles it, and gives it mouse AND gamepad navigation for free. All that is
// left is to notice when it is picked, and to put a text field where the reply list was.
//
// If launch shows a redscript compile error: delete r6\scripts\nightcitynet\NCNMessengerUI.reds and
// check r6\logs\redscript_rCURRENT.log. Nothing else depends on this file.

import Codeware.UI.*

// The compose field, parented INTO the messenger rather than floating on the HUD layer. Held on the
// controller so it dies with the pane.
@addField(MessengerDialogViewController)
let m_ncnInput: ref<HubTextInput>;

@addField(MessengerDialogViewController)
let m_ncnCid: String;

@addField(MessengerDialogViewController)
let m_ncnCtx: Bool;      // ModalPopup pushed?

@addField(MessengerDialogViewController)
let m_ncnKeyHook: Bool;  // Input/Key registered for this pane?

// ActivateReply, NOT the OnPlayerReplyActivated callback. Two reasons:
//   - It is the choke point: the mouse path (OnPlayerReplyActivated) and the keyboard/gamepad path
//     (ActivateSelectedReplyOption) both call it, so one hook covers both.
//   - The callback is bound by NAME via RegisterToCallback at OnInitialize. Wrapping the callback
//     did NOT intercept in-game (the reply was still consumed), which is consistent with the
//     registration holding the original. A direct call like this one dispatches normally.
@wrapMethod(MessengerDialogViewController)
private final func ActivateReply(target: ref<ListItemController>) -> Void {
    let data = target.GetData() as JournalEntryListItemData;
    let id = (IsDefined(data) && IsDefined(data.m_entry)) ? data.m_entry.GetId() : "";

    if Equals(id, "ncn_rep_000") {
        let cid = "panam";
        let contact = this.m_journalManager.GetEntry(Cast<Uint32>(this.m_contactHash)) as JournalContact;
        if IsDefined(contact) { cid = contact.GetId(); };
        this.NcnOpenCompose(cid);
        return;   // never call through: vanilla would mark ours Succeeded and kill its siblings
    };
    wrappedMethod(target);
}

// A THREAD SWITCH CLOSES AN OPEN FIELD. The pane is reused across threads (ShowDialog / ShowThread only
// swap the contact), so a field opened in Judy's thread and typed into in Panam's sent to Judy
// (2026-10-03). Closed and Judy's button re-armed; Panam's thread opens its own.
@wrapMethod(MessengerDialogViewController)
public final func ShowDialog(contact: wref<JournalEntry>, setVisited: Bool) -> Void {
    if IsDefined(this.m_ncnInput) { this.NcnCloseCompose(setVisited); };
    // Armed before the pane builds, so its first draw already has the button.
    NcnOpenGate(this.m_journalManager, contact, setVisited);
    wrappedMethod(contact, setVisited);
}

@wrapMethod(MessengerDialogViewController)
public final func ShowThread(thread: wref<JournalEntry>, setVisited: Bool) -> Void {
    if IsDefined(this.m_ncnInput) { this.NcnCloseCompose(setVisited); };
    NcnOpenGate(this.m_journalManager, thread, setVisited);
    wrappedMethod(thread, setVisited);
}

// setVisited false = the quick phone's preview of a list row: an armed reply there makes the phone rebuild the
// list back to row 0. That case arms on focus instead (NCNComposeGate.reds, OnSmsMessageGotFocus).
public static func NcnOpenGate(jm: wref<JournalManager>, entry: wref<JournalEntry>, setVisited: Bool) -> Void {
    let g = NCNComposeGate.Get();
    if !IsDefined(g) || !IsDefined(jm) { return; };
    if setVisited { g.Open(NcnContactIdOf(jm, entry)); } else { g.Close(); };
}

// Open the field INSIDE the thread pane.
//
// ModalPopup is not decoration: it is what stops the menu's own navigation from eating the keys, the
// same way it stops movement on the HUD. Without it, arrows would still drive the reply list and
// Enter would still activate a reply while you type.
//
// Falls back to the HUD-layer box if anything here is unavailable, so a failure degrades to the
// previous behaviour instead of leaving no way to type at all.
@addMethod(MessengerDialogViewController)
public func NcnOpenCompose(cid: String) -> Void {
    if IsDefined(this.m_ncnInput) { return; };          // already composing

    // Parent into the REPLY LIST, not the pane root. The reply list is already positioned inside the
    // thread flow -- it is where "Write a message..." was standing a moment ago -- so the field lands
    // in the conversation instead of floating over the bottom of the screen. Anchoring it to the pane
    // root by hand did exactly that: correct input, wrong place.
    let host = inkWidgetRef.Get(this.m_choicesList) as inkCompoundWidget;
    let inkSystem = GameInstance.GetInkSystem();
    if !IsDefined(host) || !IsDefined(inkSystem) {
        NCN_MsgComposeClicked(cid);                     // fall back to the overlay path
        return;
    };

    // The tapped option is still drawn underneath; clear the list so the field replaces it rather
    // than sitting on top of it.
    if IsDefined(this.m_choicesListController) { this.m_choicesListController.Clear(); };

    let input = HubTextInput.Create();
    input.SetText("");
    input.Reparent(host);
    this.m_ncnInput = input;
    this.m_ncnCid   = cid;

    // No anchor or margin: the list container owns the layout, which is the point of parenting here.
    inkSystem.SetFocus(input.GetRootWidget());

    // Hold off the auto-arm: re-arming rebuilds this very list. See NCNMessengerProbe.m_composing.
    NCN_MsgSetComposing(true);

    let ui = GameInstance.GetUISystem(GetGameInstance());
    if IsDefined(ui) {
        ui.PushGameContext(UIGameContext.ModalPopup);
        this.m_ncnCtx = true;
    };

    // Once per pane, dropped in OnUninitialize -- never from OnNcnComposeKey: dropping the last
    // Input/Key listener mid-dispatch CTDs (native-input-box.md).
    if !this.m_ncnKeyHook {
        GameInstance.GetCallbackSystem().RegisterCallback(n"Input/Key", this, n"OnNcnComposeKey");
        this.m_ncnKeyHook = true;
    };
}

// The "…" bubble, while the reply is being generated. Vanilla drives this off a message's `delay`
// field on scripted threads; ours has no delay to read, so we start it by hand when the turn starts.
//
// We only ever START it. UpdateData calls StopDotsAnimation on every journal update, and delivering
// the reply IS a journal update -- so the dots stop themselves the moment the bubble lands, with no
// second call to keep in sync. NcnHideTyping exists only for the path where no bubble ever arrives.
@addMethod(MessengerDialogViewController)
public func NcnShowTyping() -> Void {
    if !IsDefined(this.m_typingIndicatorController) { return; };
    // Idempotent: Lua re-asserts this every second (a journal write keeps calling StopDotsAnimation),
    // but PlayDotsAnimation leaks a fresh anim proxy AND replays the typing SOUND on every call. So
    // only (re)start when the dots are actually down -- which is exactly when vanilla just stopped
    // them, or the first call. The fluff widget's visibility is vanilla's own up/down signal.
    let fluff = inkWidgetRef.Get(this.m_typingFluff);
    if IsDefined(fluff) && fluff.IsVisible() { return; };

    let contact = this.m_journalManager.GetEntry(Cast<Uint32>(this.m_contactHash)) as JournalContact;
    this.m_typingIndicatorController.SetPlayerTypingStyle(false, true);
    if IsDefined(contact) {
        this.m_typingIndicatorController.SetName(contact.GetLocalizedName(this.m_journalManager));
    };
    this.PlayDotsAnimation();
}

// Whose thread this pane shows, so a reply's dots go up only in its own conversation.
@addMethod(MessengerDialogViewController)
public func NcnContactId() -> String {
    let contact = this.m_journalManager.GetEntry(Cast<Uint32>(this.m_contactHash)) as JournalContact;
    return IsDefined(contact) ? contact.GetId() : "";
}

// Only for a turn that produced nothing (LLM error, cancel). Without it the dots spin forever,
// because the thing that normally stops them is the arrival of the message.
@addMethod(MessengerDialogViewController)
public func NcnHideTyping() -> Void {
    if IsDefined(this.m_typingAnimProxy) { this.m_typingAnimProxy.Stop(); };
    inkWidgetRef.SetVisible(this.m_typingFluff, false);
}

@addMethod(MessengerDialogViewController)
private cb func OnNcnComposeKey(event: ref<KeyInputEvent>) -> Void {
    if !IsDefined(this.m_ncnInput) { return; };
    if !Equals(s"\(event.GetAction())", "IACT_Press") { return; };
    let key = s"\(event.GetKey())";

    if Equals(key, "IK_Enter") || Equals(key, "IK_NumpadEnter") {
        let text = this.m_ncnInput.GetText();
        let cid  = this.m_ncnCid;
        this.NcnCloseCompose(Equals(text, ""));
        if NotEquals(text, "") {
            // Hand the pane over, but do NOT start the dots here. Lua sends V's own bubble first,
            // and that is a journal update -- UpdateData would call StopDotsAnimation and kill them
            // a frame later. Lua starts them once V's message is on screen.
            NCN_MsgHoldTypingView(this);
            NCN_MsgComposed(cid, text);
        };
        return;
    };
    if Equals(key, "IK_Escape") { this.NcnCloseCompose(true); };
}

// The pane is being torn down (left the thread, closed the phone, quest interrupt) while the field
// is still open. Without this, NcnCloseCompose is only reachable via Enter/Escape -- so any other
// exit LEAKS the pushed ModalPopup context, which blocks movement and menu navigation for the rest
// of the session, plus the Input/Key callback and a non-null m_ncnInput that wedges compose shut.
@wrapMethod(MessengerDialogViewController)
protected cb func OnUninitialize() -> Bool {
    if IsDefined(this.m_ncnInput) { this.NcnCloseCompose(false); };
    if this.m_ncnKeyHook {
        GameInstance.GetCallbackSystem().UnregisterCallback(n"Input/Key", this, n"OnNcnComposeKey");
        this.m_ncnKeyHook = false;
    };
    // ...and the conversation itself is over. This fires for EVERY way out of a thread, which is why
    // it is the right signal: a text chat has no other observable end, and unlike a face-to-face there
    // is no distance to watch and no silence worth timing (V may just be reading).
    NCN_MsgNoteThreadClosed();
    let g = NCNComposeGate.Get();
    if IsDefined(g) { g.Close(); };   // the button counts as unread on the HUD while it is up
    return wrappedMethod();
}

@addMethod(MessengerDialogViewController)
public func NcnCloseCompose(rearm: Bool) -> Void {
    let cid = this.m_ncnCid;
    NCN_MsgSetComposing(false);

    if IsDefined(this.m_ncnInput) {
        // Actually REMOVE it from the reply list, not just hide it -- otherwise every message sent
        // leaves a hidden field behind, and they pile up for the life of the open thread. We have
        // the parent here (m_choicesList), which the old HUD-layer version did not.
        let w = this.m_ncnInput.GetRootWidget();
        let host = inkWidgetRef.Get(this.m_choicesList) as inkCompoundWidget;
        if IsDefined(w) {
            if IsDefined(host) { host.RemoveChild(w); } else { w.SetVisible(false); };
        };
        this.m_ncnInput = null;
    };
    this.m_ncnCid = "";

    let inkSystem = GameInstance.GetInkSystem();
    if IsDefined(inkSystem) { inkSystem.SetFocus(null); };

    if this.m_ncnCtx {
        let ui = GameInstance.GetUISystem(GetGameInstance());
        if IsDefined(ui) { ui.PopGameContext(UIGameContext.ModalPopup); };
        this.m_ncnCtx = false;
    };

    // Escape produced no journal update, so restore the choice that opening the editor removed.
    if rearm && NotEquals(cid, "") { NCN_MsgArmCompose(cid, "Write a message..."); };
}
