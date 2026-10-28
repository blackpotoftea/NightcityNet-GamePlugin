// NCNComposeGate.reds — "Write a message..." is up only while its own thread is on screen, and a load leaves
// each thread of ours holding only the slots the co-save can fill.
//
// The compose button is a journal REPLY, and vanilla's phone hint counts every conversation with a non-quest
// reply as unread whether or not it was read (dpadHintItem.CountMessages). Armed for good, it was +1 per
// thread forever (measured 2026-10-22: 3 -> 4 on a text, 4 after reading, 3 with the reply off).
// docs/research/phone-messages.md, "The compose button".

public class NCNComposeGate extends ScriptableSystem {
    private let m_open: String;   // the contact whose thread pane is up; "" = none

    public static func Get() -> ref<NCNComposeGate> {
        return GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNComposeGate") as NCNComposeGate;
    }

    public func Shows(contactId: String) -> Bool {
        return NotEquals(contactId, "") && Equals(this.m_open, contactId);
    }

    // A pane is reused across threads, so opening one puts the last one's button down first.
    public func Open(contactId: String) -> Void {
        if NotEquals(this.m_open, "") && NotEquals(this.m_open, contactId) { NcnDisarmReply(this.m_open); };
        this.m_open = contactId;
        if NotEquals(contactId, "") { NCN_MsgArmCompose(contactId, "Write a message..."); };
    }

    public func Close() -> Void {
        if NotEquals(this.m_open, "") { NcnDisarmReply(this.m_open); };
        this.m_open = "";
    }
}

// The quick phone's preview does not arm (NcnOpenGate), so opening the previewed thread does. After vanilla, which
// marks the thread pane visible: an Active reply while it is not makes the phone rebuild the list.
@wrapMethod(NewHudPhoneGameController)
protected cb func OnSmsMessageGotFocus(evt: ref<FocusSmsMessagerEvent>) -> Bool {
    let r = wrappedMethod(evt);
    let g = NCNComposeGate.Get();
    if IsDefined(g) && IsDefined(this.m_contactListLogicController) {
        let cd = this.m_contactListLogicController.GetSelectedContactData();
        if IsDefined(cd) && NotEquals(cd.type, MessengerContactType.Fake_ShowAll) { g.Open(cd.contactId); };
    };
    return r;
}

public static func NcnComposeShows(contactId: String) -> Bool {
    let g = NCNComposeGate.Get();
    return IsDefined(g) && g.Shows(contactId);
}

public static func NcnReplyPath(contactId: String) -> String {
    return "contacts/" + contactId + "/ncn_conv/ncn_replies/ncn_rep_000";
}

public static func NcnDisarmReply(contactId: String) -> Void {
    let jm = GameInstance.GetJournalManager(GetGameInstance());
    if !IsDefined(jm) { return; };
    let e = jm.GetEntryByString(NcnReplyPath(contactId), "gameJournalPhoneChoiceEntry");
    if IsDefined(e) && Equals(jm.GetEntryState(e), gameJournalEntryState.Active) {
        jm.ChangeEntryStateByHash(Cast<Uint32>(jm.GetEntryHash(e)), gameJournalEntryState.Inactive,
                                  JournalNotifyOption.DoNotNotify);
    };
}

// The contact an entry belongs to: itself, or the first JournalContact above it.
public static func NcnContactIdOf(jm: wref<JournalManager>, entry: wref<JournalEntry>) -> String {
    let e: wref<JournalEntry> = entry;
    let guard = 0;
    while IsDefined(e) && guard < 4 {
        let c = e as JournalContact;
        if IsDefined(c) { return c.GetId(); };
        e = jm.GetParentEntry(e);
        guard += 1;
    };
    return "";
}

// After a load's replay: every Active message slot of ours not named in `keep` ("0,2,5") goes off -- its words
// were in a co-save this load does not have -- and the compose button goes down, since no pane is open at a
// load. "*" keeps every slot. A thread left with none goes down whole (HideEmptyThread). -> slots dropped; -1 = no
// thread of ours under this contact.
public static func NCN_MsgSettleThread(contactId: String, keep: String) -> Int32 {
    let jm = GameInstance.GetJournalManager(GetGameInstance());
    if !IsDefined(jm) { return -1; };
    let conv = jm.GetEntryByString("contacts/" + contactId + "/ncn_conv", "gameJournalPhoneConversation");
    if !IsDefined(conv) { return -1; };
    NcnDisarmReply(contactId);
    if Equals(keep, "*") { return 0; };
    // An Inactive conversation shows nothing, and the walk below would only cost a load.
    if NotEquals(jm.GetEntryState(conv), gameJournalEntryState.Active) { return 0; };
    let kept = StrSplit(keep, ",");
    let n = 0;
    let i = 0;
    while i < 1000 {
        let m = jm.GetEntryByString(NcnSlotPath(contactId, i), "gameJournalPhoneMessage") as JournalPhoneMessage;
        if !IsDefined(m) { break; };   // past the baked pool
        if Equals(jm.GetEntryState(m), gameJournalEntryState.Active) && !ArrayContains(kept, IntToString(i)) {
            m.text = CreateLocalizationString("");
            jm.ChangeEntryStateByHash(Cast<Uint32>(jm.GetEntryHash(m)), gameJournalEntryState.Inactive,
                                      JournalNotifyOption.DoNotNotify);
            n += 1;
        };
        i += 1;
    };
    if n > 0 { NCN_MsgHideEmptyThread(contactId); };   // refuses while any slot is still on
    return n;
}
