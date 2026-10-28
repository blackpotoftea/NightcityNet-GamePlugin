// NCNPhoneContact.reds — a "Write a message" action at the CONTACT level of the quick phone.
//
// FLOW (confirmed with the user, 2026-07-21):
//   1. Press T -> the quick phone opens (Unread + Contacts tabs).
//   2. Contacts tab -> scroll to a contact (e.g. Judy) -> she shows a [Z] key glyph + envelope icon.
//   3. Press Z (or click the envelope) -> the quick phone's OWN messenger opens her NCN thread INLINE
//      on the phone HUD -- the same view you already write in ("CONTACTS > NAME", [V] CALL). NOT the
//      fullscreen pause-menu Journal (StartHubMenuEvent n"phone" opens THAT -- a different UI, a Journal
//      submenu per menuDataBuilder), and NOT a floating text box.
//   4. In that thread, "Write a message..." is armed -> tap it -> type via keyboard -> reply.
//
// HOW THE OPEN WORKS. A phone message notification opens a thread by writing its hash to the
// MessageToOpenHash blackboard and letting the phone auto-focus it -- but that PhoneSystem path only
// fires while the phone is CLOSED (phoneSystem.swift guards on !m_ContactsOpen), and here the phone is
// already open. So NcnOpenThread does the same two steps by hand on the live controller: point
// m_messageToOpenHash at our ncn_conv, then SetScreenType(Unread). The list selects our row
// (ContactDataHelper.IndexOfOrZero matches this hash on the row's conversationHash) and drills in.
// The vanilla auto-focus only fires on a FRESH panel spawn, though; when the phone was already open on
// another screen the panel exists and selection merely refreshes the preview -- so OnContactSelectionChanged
// (below) forces the drill by hand in that case. Works whether the contact is Single- or Multi-thread.
//
// If launch shows a redscript compile error: delete r6\scripts\nightcitynet\NCNPhoneContact.reds and
// check r6\logs\redscript_rCURRENT.log. Nothing else depends on this file -- deleting it recovers the
// whole phone.

// ---- open the contact's NCN thread inline on the phone HUD ------------------------------------

// Set the moment Z/envelope opens our thread; matched in OnContactSelectionChanged (below) to force the
// drill-in even when the SMS panel is already spawned.
@addField(NewHudPhoneGameController)
let m_ncnDrillHash: Int32;

// Arms the thread (activate ncn_conv + "Write a message..." compose), then opens it inline. Returns
// false if the contact is not writable (no baked pool), so the caller falls through to vanilla.
@addMethod(NewHudPhoneGameController)
public func NcnOpenThread(contactId: String) -> Bool {
    let convHash = NCN_MsgOpenComposeFor(contactId);   // arm ncn_conv + reply slot, return ConvHash
    if convHash == 0 { return false; };                // not writable / pool not baked
    this.m_ncnDrillHash      = convHash;               // force the drill when our row selects (below)
    this.m_messageToOpenHash = convHash;               // fresh-spawn path: auto-focus via IndexOfOrZero
    this.SetScreenType(PhoneScreenType.Unread);        // switch to messages + select our row
    return true;
}

// The vanilla auto-focus (OnSmsMessangerInitalized -> FocusSmsMessenger) only fires when the SMS panel
// spawns FRESH -- the message-notification case. If the panel already exists (the phone was open on
// another screen, which is exactly our case), selecting our row only REFRESHES the preview: it lands on
// the list without drilling in. So when our row's selection lands and the panel is already up, drill in
// by hand -- FocusSmsMessenger is the phone's OWN drill, so it does not wedge. m_ncnDrillHash gates this
// to our Z/envelope open; the fresh-spawn case still auto-focuses via m_messageToOpenHash and this is a
// no-op (panel not yet spawned at selection time).
@wrapMethod(NewHudPhoneGameController)
protected cb func OnContactSelectionChanged(evt: ref<ContactSelectionChangedEvent>) -> Bool {
    let r = wrappedMethod(evt);
    if this.m_ncnDrillHash != 0 && IsDefined(evt.ContactData)
       && (evt.ContactData.conversationHash == this.m_ncnDrillHash
           || evt.ContactData.hash == this.m_ncnDrillHash) {
        this.m_ncnDrillHash = 0;
        if this.m_messagesPanelSpawned { this.FocusSmsMessenger(); };
    };
    return r;
}

// The envelope click lives on the ROW controller, which cannot reach the phone controller directly, so
// it broadcasts this and the phone handles it -- a QueueBroadcastEvent from a row propagates up to the
// owning NewHudPhoneGameController.
public class NcnOpenThreadEvent extends Event {
    public let contactId: String;
}

@addMethod(NewHudPhoneGameController)
protected cb func OnNcnOpenThread(evt: ref<NcnOpenThreadEvent>) -> Bool {
    this.NcnOpenThread(evt.contactId);
    return true;
}

// ---- the per-row affordance -------------------------------------------------------------------
//
// OnDataChanged runs once per contact ROW, with that row's own m_contactData -- so we know exactly
// which contact each row is and whether it is writable, with no label-matching. Rows are RECYCLED by
// the virtual list, so the widgets are built ONCE per row (guarded by m_ncnBuilt) and only toggled
// visible thereafter.
@addField(PhoneContactItemVirtualController)
let m_ncnIcon: wref<inkImage>;
@addField(PhoneContactItemVirtualController)
let m_ncnKey: wref<inkImage>;
@addField(PhoneContactItemVirtualController)
let m_ncnBuilt: Bool;

@wrapMethod(PhoneContactItemVirtualController)
protected cb func OnDataChanged(value: Variant) -> Bool {
    let r = wrappedMethod(value);

    // A baked thread AND a living owner: a dead contact keeps their thread and loses the button.
    let writable = IsDefined(this.m_contactData) && NCN_MsgCanCompose(this.m_contactData.contactId);

    if !this.m_ncnBuilt {
        this.m_ncnBuilt = true;
        // Add beside the existing call/chat hints -- their parent is the row's hint row. Accessed
        // through a wref<inkWidget>, parentWidget comes back typed inkWidget, and AddChild is only on
        // inkCompoundWidget. Cast it, same as the reference mod does. The parent holds multiple hint
        // widgets, so it is a compound at runtime and the cast succeeds.
        let chat = inkWidgetRef.Get(this.m_chatInputHint);
        if IsDefined(chat) {
            let host = chat.parentWidget as inkCompoundWidget;
            if IsDefined(host) {
                // The key glyph -- tells the player WHICH key: [Z]. From the keyboard-glyph atlas,
                // same source the reference mod pulls kb_t / kb_u from. Decoration only, not clickable.
                let key = host.AddChild(n"inkImage") as inkImage;
                if IsDefined(key) {
                    key.SetName(n"ncn_key");
                    key.SetAtlasResource(r"base\\gameplay\\gui\\common\\input\\icons_keyboard.inkatlas");
                    key.SetTexturePart(n"kb_z");
                    key.SetSize(new Vector2(48.0, 48.0));
                    key.SetVAlign(inkEVerticalAlign.Center);
                    this.m_ncnKey = key;
                };
                // The envelope -- the clickable affordance. A click opens the SMS chat window on this
                // contact's thread (OnNcnIconClick), same as pressing Z.
                let icon = host.AddChild(n"inkImage") as inkImage;
                if IsDefined(icon) {
                    icon.SetName(n"ncn_write");
                    icon.SetAtlasResource(r"base\\gameplay\\gui\\common\\icons\\atlas_common.inkatlas");
                    icon.SetTexturePart(n"ico_envelelope_reply1");
                    icon.SetSize(new Vector2(48.0, 48.0));
                    icon.SetVAlign(inkEVerticalAlign.Center);
                    icon.SetInteractive(true);
                    icon.RegisterToCallback(n"OnRelease", this, n"OnNcnIconClick");
                    this.m_ncnIcon = icon;
                };
            };
        };
    };

    if IsDefined(this.m_ncnKey)  { this.m_ncnKey.SetVisible(writable); };
    if IsDefined(this.m_ncnIcon) { this.m_ncnIcon.SetVisible(writable); };
    return r;
}

// The envelope was clicked -> open this contact's NCN thread inline on the phone. The row can't reach
// the phone controller, so it broadcasts; OnNcnOpenThread (above) does the open.
@addMethod(PhoneContactItemVirtualController)
protected cb func OnNcnIconClick(event: ref<inkPointerEvent>) -> Void {
    if event.IsAction(n"click") && IsDefined(this.m_contactData) {
        let evt = new NcnOpenThreadEvent();
        evt.contactId = this.m_contactData.contactId;
        this.QueueBroadcastEvent(evt);
    };
}

// ---- the action (keyboard) --------------------------------------------------------------------
//
// "showAll" (Z / Triangle) on the Contacts tab is a vanilla no-op; intercept it for a writable contact
// as the keyboard equivalent of clicking the envelope. Same behaviour: open the contact's NCN thread
// inline on the phone.
@wrapMethod(NewHudPhoneGameController)
protected cb func OnContactListAction(action: ListenerAction, consumer: ListenerActionConsumer) -> Bool {
    if Equals(ListenerAction.GetName(action), n"showAll")
       && Equals(ListenerAction.GetType(action), gameinputActionType.BUTTON_PRESSED)
       && IsDefined(this.m_contactListLogicController)
       && Equals(this.m_contactListLogicController.m_currentTab, PhoneDialerTabs.Contacts) {

        let cd = this.m_contactListLogicController.GetSelectedContactData();
        if IsDefined(cd) && this.NcnOpenThread(cd.contactId) {
            ListenerActionConsumer.Consume(consumer);   // eat it: do not fall to the vanilla no-op
            return true;
        };
    };
    return wrappedMethod(action, consumer);
}
