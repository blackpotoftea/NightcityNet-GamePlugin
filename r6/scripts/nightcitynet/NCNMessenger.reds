// NCNMessenger.reds — the phone bridge: SMS into the real vanilla messenger, plus the probes that
// keep it honest.
//
//   RUNTIME   Send/Replay -> fill a baked slot in contacts/<id>/ncn_conv and light it up.
//             Sweep       -> the game's own story SMS -> the ingest queue (NCN_MsgIngestQueue).
//   PROBES    Enum / Conversations / Read / ActiveSlots -> journal truth, as a String.
//
// Same bridge shape as NCNInput.reds: a ScriptableSystem + `NCN_Msg*` global wrappers that CET Lua
// calls as Game.NCN_Msg*(...). The journal's out-array APIs are CET-hostile, so ALL the journal work
// is here and every function returns a plain String; MessengerProbe.lua logs it to data/msgprobe.log.
//
// No imports: Codeware's CreateLocalizationString + the JournalPhoneMessage.text @addField are global,
// and everything else is vanilla. If launch shows a redscript compile error: delete
// r6\scripts\nightcitynet\NCNMessenger.reds and check r6\logs\redscript_rCURRENT.log.

// Registered by OUR DLL (native/src/rtti/Plugin.cpp -> PostRegisterTypes), so redscript calls it with
// no Lua in the data path. This file therefore hard-depends on NightCityNet.dll: without it, this
// file does not compile and the phone goes with it. Same dependency it already has on Codeware.
//
// QUEUE ONLY: it pushes and returns -- no judge, no DB, no LLM. It is called from the game thread,
// once per message, across a whole roster. The DLL's ingest worker drains the queue on its own thread.
public native func NCN_MsgIngestQueue(npcId: String, npcName: String, text: String, fromPlayer: Bool,
                                      gameTs: Int64, entryHash: Int64) -> Bool;

// ONE message that just arrived -> the NPC's event log, synchronously: a store write, no queue, no
// judge. True only when a row was written (docs/design/sms-incoming.md).
public native func NCN_MsgIngestLive(npcId: String, npcName: String, text: String, fromPlayer: Bool,
                                     gameTs: Int64, entryHash: Int64) -> Bool;

public class NCNMessengerProbe extends ScriptableSystem {

    private func Jm() -> wref<JournalManager> {
        return GameInstance.GetJournalManager(this.GetGameInstance());
    }

    // Contact entry for `hash` (its ContactData.hash), or the first contact WITH messages if hash == 0.
    private func PickContact(hash: Int32) -> wref<JournalEntry> {
        let jm = this.Jm();
        if !IsDefined(jm) { return null; };
        if NotEquals(hash, 0) { return jm.GetEntry(Cast<Uint32>(hash)); };
        let contacts = jm.GetContactDataArray(true, true);
        let i = 0;
        while i < ArraySize(contacts) {
            let cd = contacts[i] as ContactData;
            if IsDefined(cd) && cd.messagesCount > 0 {
                return jm.GetEntry(Cast<Uint32>(cd.hash));
            };
            i += 1;
        };
        return null;
    }

    // List every contact: name | avatar | id | hash | msgs | unread. Proves GetContactDataArray works
    // and gives the caller a hash to target.
    //
    // name + avatar are printed because they are the ArchiveXL merge's blast radius: our .journal bakes
    // each named contact's REAL vanilla name/avatar precisely so a field-copying MergeEntry is a no-op
    // (CR2W materialises defaults, so "omit the field" is not an option). If the merge misbehaves it
    // shows up HERE -- panam must stay LocKey#10881 / PhoneAvatars.Avatar_Panam.
    // THE LINE FORMAT IS AN API, not just a log: cet/MessengerProbe.PushRoster regex-parses `id=` and
    // the name out of it to build the ingest roster. Reformat this and the roster silently comes back
    // empty -- ingest then does nothing at all. Change both sides together.
    public func Enum() -> String {
        let jm = this.Jm();
        if !IsDefined(jm) { return "no JournalManager"; };
        let contacts = jm.GetContactDataArray(true, true);
        let out = "contacts=" + IntToString(ArraySize(contacts)) + "\n";
        let i = 0;
        while i < ArraySize(contacts) {
            let cd = contacts[i] as ContactData;
            if IsDefined(cd) {
                out += "  [" + IntToString(i) + "] " + cd.localizedName
                     + " | avatar=" + TDBID.ToStringDEBUG(cd.avatarID)
                     + " | id=" + cd.id
                     + " | hash=" + IntToString(cd.hash)
                     + " | msgs=" + IntToString(cd.messagesCount)
                     + " | unread=" + IntToString(cd.unreadMessegeCount) + "\n";
            };
            i += 1;
        };
        return out;
    }

    // List the CONVERSATION threads under a contact, and — the point of this probe — report which of the
    // messenger's two display modes the contact is in. `messengerUtils.GetSimpleContactDataArray` picks it
    // purely on GetConversations(contact) count:
    //   >1  -> MessengerContactType.MultiThread  -> the contact list shows ONE ROW PER CONVERSATION; tapping
    //          a row calls ShowThread(conv) -> singleThreadMode=true -> GetMessagesAndChoices(conv).
    //   <=1 -> MessengerContactType.SingleThread -> ONE row; tapping calls ShowDialog(contact) ->
    //          singleThreadMode=false -> GetFlattenedMessagesAndChoices(contact) = ALL her conversations
    //          FLATTENED into one view.
    // So adding our carrier conversation to a contact who currently has 1 flips them to MultiThread and
    // SPLITS their contact row. Active count is save-state dependent: ask per contact, per playthrough.
    //
    // NOTE: GetFlattenedMessagesAndChoices takes a CONTACT. Passing a conversation to it returns 0 (that is
    // what made every thread here look empty). A single conversation needs GetMessagesAndChoices.
    public func Conversations(contactHash: Int32) -> String {
        let jm = this.Jm();
        if !IsDefined(jm) { return "no JournalManager"; };
        let contact = this.PickContact(contactHash);
        if !IsDefined(contact) { return "no contact (hash=" + IntToString(contactHash) + ")"; };

        // Exactly what the messenger counts to choose the mode.
        let convs: array<wref<JournalEntry>>;
        jm.GetConversations(contact, convs);

        let filter: JournalRequestStateFilter;
        filter.active = true;
        filter.inactive = true;
        filter.succeeded = true;
        filter.failed = true;
        let kids: array<wref<JournalEntry>>;
        jm.GetChildren(contact, filter, kids);

        // Contact-level flatten = what a SingleThread contact actually renders.
        let cmsgs: array<wref<JournalEntry>>;
        let cchoices: array<wref<JournalEntry>>;
        jm.GetFlattenedMessagesAndChoices(contact, cmsgs, cchoices);

        let mode = ArraySize(convs) > 1 ? "MultiThread (one ROW PER conversation)"
                                        : "SingleThread (one row, FLATTENED across all conversations)";
        let out = "contactHash=" + IntToString(jm.GetEntryHash(contact))
                + "\n  GetConversations   = " + IntToString(ArraySize(convs)) + "  -> messenger mode = " + mode
                + "\n  GetChildren(all)   = " + IntToString(ArraySize(kids))
                + "\n  contact flatten    = " + IntToString(ArraySize(cmsgs)) + " msgs / "
                + IntToString(ArraySize(cchoices)) + " choices   (what the phone shows if SingleThread)\n";

        // title + lastMsg are what the CONTACT LIST row prints. messengerContacts.swift:48 branches:
        //   IsStringValid(conv.GetTitle()) ? SetText(preview, title) : SetText(preview, lastMsg.GetText())
        // so a row showing a raw LocKey means one of these two came back as a LocKey string, and this
        // is the only way to see which. (inkText resolves a "LocKey#nnn" string on SetText, which is why
        // vanilla rows look fine while printing LocKey#... here.)
        let i = 0;
        while i < ArraySize(convs) {
            let conv = convs[i] as JournalPhoneConversation;
            if IsDefined(conv) {
                let msgs: array<wref<JournalEntry>>;
                let choices: array<wref<JournalEntry>>;
                jm.GetMessagesAndChoices(conv, msgs, choices);
                let title = conv.GetTitle();
                let last = "";
                if ArraySize(msgs) > 0 {
                    let lm = msgs[ArraySize(msgs) - 1] as JournalPhoneMessage;
                    if IsDefined(lm) { last = lm.GetText(); };
                };
                out += "  GetConversations[" + IntToString(i) + "] id=" + conv.GetId()
                     + " hash=" + IntToString(jm.GetEntryHash(conv))
                     + " state=" + s"\(jm.GetEntryState(conv))"
                     + " msgs=" + IntToString(ArraySize(msgs))
                     + " choices=" + IntToString(ArraySize(choices))
                     + "\n      title='" + title + "' valid=" + s"\(IsStringValid(title))"
                     + "  -> row shows " + (IsStringValid(title) ? "title" : "lastMsg")
                     + "\n      lastMsg='" + last + "'\n";
            };
            i += 1;
        };

        // Every child thread that actually holds something. Empty ones are skipped: a named contact has
        // dozens of baked-but-inactive threads and 51 rows of zeros drown the signal.
        let j = 0;
        let nonEmpty = 0;
        while j < ArraySize(kids) {
            let k = kids[j] as JournalPhoneConversation;
            if IsDefined(k) {
                let msgs: array<wref<JournalEntry>>;
                let choices: array<wref<JournalEntry>>;
                jm.GetMessagesAndChoices(k, msgs, choices);
                if ArraySize(msgs) > 0 || ArraySize(choices) > 0 {
                    nonEmpty += 1;
                    out += "  child[" + IntToString(j) + "] id=" + k.GetId()
                         + " hash=" + IntToString(jm.GetEntryHash(k))
                         + " state=" + s"\(jm.GetEntryState(k))"
                         + " msgs=" + IntToString(ArraySize(msgs))
                         + " choices=" + IntToString(ArraySize(choices)) + "\n";
                };
            };
            j += 1;
        };
        out += "  non-empty child threads = " + IntToString(nonEmpty)
             + " of " + IntToString(ArraySize(kids)) + "\n";
        return out;
    }

    // READ SPIKE: flatten a contact's thread and dump sender + body per message, in order.
    public func Read(hash: Int32) -> String {
        let jm = this.Jm();
        if !IsDefined(jm) { return "no JournalManager"; };
        let contact = this.PickContact(hash);
        if !IsDefined(contact) { return "no contact (hash=" + IntToString(hash) + ")"; };

        let msgs: array<wref<JournalEntry>>;
        let choices: array<wref<JournalEntry>>;
        jm.GetFlattenedMessagesAndChoices(contact, msgs, choices);

        let out = "contactHash=" + IntToString(jm.GetEntryHash(contact))
                + " messages=" + IntToString(ArraySize(msgs))
                + " choices=" + IntToString(ArraySize(choices)) + "\n";
        // ts: the game stamps an entry when it activates, and the contact list SORTS on it
        // (messengerController.swift:14, GameTimeDesc on the last message). Unlike text, a timestamp is
        // entry STATE, not resource data -- so it should survive a restart on its own. Printed here to
        // prove that rather than assume it, and to answer whether we need to stamp anything ourselves.
        let i = 0;
        while i < ArraySize(msgs) {
            let m = msgs[i] as JournalPhoneMessage;
            if IsDefined(m) {
                let who = Equals(m.GetSender(), gameMessageSender.Player) ? "Player" : "NPC";
                let ts = jm.GetEntryTimestamp(m);
                out += "  msg[" + IntToString(i) + "] " + who
                     + " | t=" + GameTime.ToString(ts) + " (" + IntToString(GameTime.GetSeconds(ts)) + "s)"
                     + " | " + m.GetText() + "\n";
            } else {
                out += "  msg[" + IntToString(i) + "] (not a JournalPhoneMessage)\n";
            };
            i += 1;
        };
        let j = 0;
        while j < ArraySize(choices) {
            let c = choices[j] as JournalPhoneChoiceEntry;
            if IsDefined(c) { out += "  reply[" + IntToString(j) + "] Player | " + c.GetText() + "\n"; };
            j += 1;
        };
        return out;
    }

    // ---------------------------------------------------------------------------------------------
    // RUNTIME -- send an LLM message into our own baked conversation.
    //
    // The carrier pool (tools/make_phone_journal.py) bakes `contacts/<id>/ncn_conv/ncn_msg_###` blank and
    // INACTIVE for every roster contact. Sending = fill a slot's text and flip it Active.
    //
    // Slot bookkeeping has no state of its own on purpose: entry STATE persists in the save, so
    // "slot is used" == "slot is Active" is always true after a reload, while a cursor field would not
    // be. The cursor below is a per-session cache over that truth, seeded by scanning once.
    // The TEXT does not persist (it is an in-memory resource mutation) -- Lua replays it from the
    // co-save via Replay(); see docs/research/phone-messages.md section 8.
    // ---------------------------------------------------------------------------------------------

    // Per-contact next-free-slot cache. NOT persistent on purpose: the journal is the truth, and
    // ScanFree re-derives this on a fresh system. A stale cursor after a mid-session load only skips
    // slots (500 per contact), it never overwrites one.
    private let m_ids: array<String>;      // parallel to m_next
    private let m_next: array<Int32>;

    private func Pad3(n: Int32) -> String {
        if n < 10 { return "00" + IntToString(n); };
        if n < 100 { return "0" + IntToString(n); };
        return IntToString(n);
    }

    private func ConvPath(contactId: String) -> String {
        return "contacts/" + contactId + "/ncn_conv";
    }

    private func SlotPath(contactId: String, slot: Int32) -> String {
        return this.ConvPath(contactId) + "/ncn_msg_" + this.Pad3(slot);
    }

    private func Slot(contactId: String, slot: Int32) -> wref<JournalPhoneMessage> {
        let jm = this.Jm();
        if !IsDefined(jm) { return null; };
        return jm.GetEntryByString(this.SlotPath(contactId, slot), "gameJournalPhoneMessage")
               as JournalPhoneMessage;
    }

    // Name the thread. MUST be a RUNTIME write, and must happen even when the title is "".
    //
    // A BAKED LocalizationString is not raw text: the loader hashes `value` as a KEY NAME and ignores
    // our primaryKey=0, so GetTitle() returns "LocKey#<hash of value>" -- which resolves to nothing
    // and renders as that literal. That is true of a baked "" too: it yields
    // "LocKey#14695981039346656037", which IsStringValid() calls VALID, so
    // messengerContacts.swift:48 prints the literal instead of falling back to the last message.
    // Only CreateLocalizationString at runtime survives as raw (which is why message text works).
    // So "no title" is itself a write; skipping it is what leaves a LocKey on screen.
    //
    // The caller owns the string -- see MessengerProbe.threadTitle for the default and why.
    private func Brand(contactId: String, title: String) -> Void {
        let jm = this.Jm();
        if !IsDefined(jm) { return; };
        let conv = jm.GetEntryByString(this.ConvPath(contactId), "gameJournalPhoneConversation")
                   as JournalPhoneConversation;
        if IsDefined(conv) { conv.title = CreateLocalizationString(title); };   // Codeware writable field
    }

    // Re-title a baked thread WITHOUT touching entry state -- the half of EnsureThread a contact we
    // have never messaged still needs. Brand only ran from Send/Replay/ClaimContact, so a named
    // contact with a baked ncn_conv and no claim kept the bake's own title: "LocKey#14695981039346656037",
    // the hash of "" (see Brand). 0 = nothing baked for them, 1 = re-titled, 2 = and its button relabelled.
    public func BrandThread(contactId: String, title: String) -> Int32 {
        let jm = this.Jm();
        if !IsDefined(jm) { return 0; };
        let conv = jm.GetEntryByString(this.ConvPath(contactId), "gameJournalPhoneConversation")
                   as JournalPhoneConversation;
        if !IsDefined(conv) { return 0; };
        conv.title = CreateLocalizationString(title);
        // The compose button's label dies with the reload too, while its Active state rides the save:
        // unrelabelled, an armed thread shows the bake's "LocKey#..." until V sends something there.
        let e = this.ReplySlot(contactId, 0);
        if IsDefined(e) && Equals(jm.GetEntryState(e), gameJournalEntryState.Active) {
            e.text = CreateLocalizationString("Write a message...");
            return 2;
        };
        return 1;
    }

    // Give a DYNAMIC pool slot (ncn_dyn_#####) a real identity. Brand one level up: the CONTACT's own
    // name/avatar rather than the conversation's title. Both are Codeware writable fields
    // (Codeware.Global.reds:1931-1934 -- name: LocalizationString, avatarID: TweakDBID).
    //
    // LIKE Brand, THIS DOES NOT SURVIVE A RELOAD. Only entry STATE rides the save; name/title/text are
    // in-memory resource mutations. And the pool bakes each name as loc(cid), a BAKED
    // LocalizationString = a KEY NAME, so an un-renamed slot renders "LocKey#<hash of ncn_dyn_00042>"
    // rather than blank. Re-applying on load is therefore mandatory, not cosmetic --
    // MessengerProbe.LoadData does it from the co-saved claim table.
    //
    // avatar: a "PhoneAvatars.*" TweakDBID as a string; "" keeps the baked Avatar_Unknown.
    public func Rename(contactId: String, name: String, avatar: String) -> Bool {
        let jm = this.Jm();
        if !IsDefined(jm) { return false; };
        let c = jm.GetEntryByString("contacts/" + contactId, "gameJournalContact") as JournalContact;
        if !IsDefined(c) { return false; };
        if IsStringValid(name) { c.name = CreateLocalizationString(name); };
        // THE AVATAR IS ALWAYS WRITTEN, and an empty one means the POOL DEFAULT rather than "leave
        // it". Skipping it looked harmless because a fresh slot has the default already -- but a
        // slot is reused across saves, and the previous claimant's face is still on it. Every live
        // caller passes "" (Actions.lua's Share Contact, ClaimSlot's default), so this branch was
        // the common path: the row read as the new person with the old person's photograph.
        c.avatarID = IsStringValid(avatar) ? TDBID.Create(avatar)
                                           : TDBID.Create("PhoneAvatars.Avatar_Unknown");
        return true;
    }

    // Put a dynamic contact in the phone's CONTACTS (dialer) tab as well as Messages. That list is
    // CALLABLE-ONLY -- GetContactDataArray(includeUnknown: false, includeNonCallable: false),
    // phoneDialerController.swift:168 -- and the pool bakes Texter/isCallableDefault=0, which is why a
    // claimed slot otherwise appears only under Messages. Both fields are Codeware-writable
    // (Codeware.Global.reds:1936-1940). The other gate, IsKnown, needs nothing: only 2 of 145 vanilla
    // contacts carry a "reveal" ContactModifierEntry, so known is the default.
    //
    // CONSEQUENCE: the dialer offers to CALL. We have no call implementation
    // (docs/design/npc-phone-calls.md is design-only), so a call placed from there does nothing.
    public func SetCallable(contactId: String, on: Bool) -> Bool {
        let jm = this.Jm();
        if !IsDefined(jm) { return false; };
        let c = jm.GetEntryByString("contacts/" + contactId, "gameJournalContact") as JournalContact;
        if !IsDefined(c) { return false; };
        c.type             = on ? gameContactType.Caller : gameContactType.Texter;
        c.isCallableDefault = on;
        return true;
    }

    // The promotion act: name the slot AND light it up, so the contact actually appears in the phone.
    // Rename alone leaves it Inactive = not a row at all (journal reads are state-filtered).
    public func ClaimContact(contactId: String, name: String, avatar: String, title: String) -> Bool {
        if !this.Rename(contactId, name, avatar) { return false; };
        return this.EnsureThread(contactId, title);
    }

    // Our conversation (and, for a dynamic contact, the contact itself) must be Active or it is not a
    // row at all -- the journal reads are state-filtered. Contact first, then conversation: the Nitrous
    // order. DoNotNotify: activating the thread is not itself news, the message is.
    public func EnsureThread(contactId: String, title: String) -> Bool {
        let jm = this.Jm();
        if !IsDefined(jm) { return false; };
        jm.ChangeEntryState("contacts/" + contactId, "gameJournalContact",
                            gameJournalEntryState.Active, JournalNotifyOption.DoNotNotify);
        let ok = jm.ChangeEntryState(this.ConvPath(contactId), "gameJournalPhoneConversation",
                                     gameJournalEntryState.Active, JournalNotifyOption.DoNotNotify);
        this.Brand(contactId, title);   // the title does not survive a reload either -- rebrand every time
        return ok;
    }

    // First Inactive slot, scanning from 0. Stops at the first id that does not resolve = end of pool.
    // The 1000 is a loop bound, NOT the pool size: the bake is 500 slots/contact
    // (make_phone_journal.py --messages). Raise it if that ever exceeds 1000, or a deeper pool will
    // report exhausted here.
    private func ScanFree(contactId: String) -> Int32 {
        let jm = this.Jm();
        let i = 0;
        while i < 1000 {
            let m = this.Slot(contactId, i);
            if !IsDefined(m) { return -1; };                                  // past the baked pool
            if Equals(jm.GetEntryState(m), gameJournalEntryState.Inactive) { return i; };
            i += 1;
        };
        return -1;
    }

    private func NextFree(contactId: String) -> Int32 {
        let i = 0;
        while i < ArraySize(this.m_ids) {
            if Equals(this.m_ids[i], contactId) { return this.m_next[i]; };
            i += 1;
        };
        let found = this.ScanFree(contactId);
        ArrayPush(this.m_ids, contactId);
        ArrayPush(this.m_next, found);
        return found;
    }

    private func BumpCursor(contactId: String, used: Int32) -> Void {
        let i = 0;
        while i < ArraySize(this.m_ids) {
            if Equals(this.m_ids[i], contactId) { this.m_next[i] = used + 1; return; };
            i += 1;
        };
    }

    // Rewind the per-session cursor to 0. Called after ClearThread frees every slot, so NextFree hands
    // the reclaimed pool back out from the top.
    private func ResetCursor(contactId: String) -> Void {
        let i = 0;
        while i < ArraySize(this.m_ids) {
            if Equals(this.m_ids[i], contactId) { this.m_next[i] = 0; return; };
            i += 1;
        };
    }

    // ---- compose affordance --------------------------------------------------------------------
    //
    // The "New message" button is not a widget we draw: it is one of the baked REPLY slots, re-texted
    // at runtime. Vanilla already renders a conversation's choice group as tappable reply buttons at
    // the bottom of the open thread, so arming a slot gets correct styling, mouse AND gamepad
    // navigation for free. Codeware makes JournalPhoneChoiceEntry.text writable, exactly as it does
    // for messages (Codeware.Global.reds @addField).
    //
    // Slot 0 is reserved for it; real canned replies, if we ever add them, start at 1.
    private func ReplyPath(contactId: String, slot: Int32) -> String {
        return this.ConvPath(contactId) + "/ncn_replies/ncn_rep_" + this.Pad3(slot);
    }

    private func ReplySlot(contactId: String, slot: Int32) -> wref<JournalPhoneChoiceEntry> {
        let jm = this.Jm();
        if !IsDefined(jm) { return null; };
        return jm.GetEntryByString(this.ReplyPath(contactId, slot), "gameJournalPhoneChoiceEntry")
               as JournalPhoneChoiceEntry;
    }

    private func ArmSlot(contactId: String, slot: Int32, label: String) -> Bool {
        let jm = this.Jm();
        if !IsDefined(jm) { return false; };
        let e = this.ReplySlot(contactId, slot);
        if !IsDefined(e) { return false; };          // pool not baked for this contact
        e.text = CreateLocalizationString(label);    // Codeware writable field
        jm.ChangeEntryStateByHash(Cast<Uint32>(jm.GetEntryHash(e)),
                                  gameJournalEntryState.Active, JournalNotifyOption.DoNotNotify);
        return true;
    }

    // Slot 0 is the compose button. Idempotent -- re-arming is how it comes back after a tap. Every
    // arming path funnels through here, so the dead are refused in one place.
    public func ArmCompose(contactId: String, label: String) -> Bool {
        if ArrayContains(this.m_noCompose, contactId) { return false; };
        if !NcnComposeShows(contactId) { return false; };   // up only on screen: NCNComposeGate.reds
        return this.ArmSlot(contactId, 0, label);
    }

    // Compose was clicked, for this contact. Held until Lua takes it -- the UI hook runs on the game
    // thread and must not do the work itself.
    private let m_composeFor: String;

    public func SetComposePending(contactId: String) -> Void {
        this.m_composeFor = contactId;
    }

    // The live quick-phone controller, captured when it opens (EnableContactsInput). While the compose
    // text box is up we DisableContactsInput on it, or the phone still hears Enter and tries to CALL
    // the contact the instant you finish typing. Re-enabled when the box closes.
    private let m_phoneCtrl: wref<NewHudPhoneGameController>;

    public func SetPhoneCtrl(c: wref<NewHudPhoneGameController>) -> Void {
        this.m_phoneCtrl = c;
    }

    public func PhoneInput(enable: Bool) -> Void {
        if !IsDefined(this.m_phoneCtrl) { return; };
        if enable { this.m_phoneCtrl.EnableContactsInput(); }
        else      { this.m_phoneCtrl.DisableContactsInput(); };
    }

    // Returns the pending contact id and clears it. "" = nothing pending.
    public func TakeComposePending() -> String {
        let c = this.m_composeFor;
        this.m_composeFor = "";
        return c;
    }

    // A finished compose from the in-UI field, as "contactId|text". One string because the Lua
    // bridge reads scalars, and a text may contain anything except our separator -- '|' is stripped
    // on the way in rather than trusted.
    private let m_composed: String;

    public func SetComposed(contactId: String, text: String) -> Void {
        this.m_composed = contactId + "|" + StrReplaceAll(text, "|", "/");
    }

    public func TakeComposed() -> String {
        let c = this.m_composed;
        this.m_composed = "";
        return c;
    }

    // True while the in-UI field is open. Lua must NOT re-arm the compose button then: arming flips
    // a journal entry Active, which fires OnJournalUpdate -> UpdateData -> PushEntries, and that
    // rebuilds the very reply list the field is parented into -- putting the button back underneath
    // it mid-sentence.
    private let m_composing: Bool;

    public func SetComposing(on: Bool) -> Void { this.m_composing = on; }
    public func IsComposing() -> Bool { return this.m_composing; }

    // The thread pane closed. A LATCH, not a live flag: the pane is gone by the time Lua next ticks,
    // so there is nothing left to ask -- the event has to wait here until it is collected. Taking it
    // clears it, so one close ends one conversation no matter how often Lua polls.
    private let m_threadClosed: Bool;

    public func NoteThreadClosed() -> Void { this.m_threadClosed = true; }
    public func TakeThreadClosed() -> Bool {
        let v = this.m_threadClosed;
        this.m_threadClosed = false;
        return v;
    }

    // The open thread pane, held only so a turn that produces NO message can stop the typing dots.
    // A wref: the pane outlives nothing here, and a stale one is simply not IsDefined.
    private let m_dialogView: wref<MessengerDialogViewController>;

    public func HoldDialogView(v: wref<MessengerDialogViewController>) -> Void {
        this.m_dialogView = v;
    }

    // One wait per contact, one pane on screen: the dots go up only in THAT contact's thread.
    private func ViewShows(contactId: String) -> Bool {
        if !IsDefined(this.m_dialogView) { return false; };
        return Equals(contactId, "") || Equals(this.m_dialogView.NcnContactId(), contactId);
    }

    public func StartTyping(contactId: String) -> Void {
        if this.ViewShows(contactId) { this.m_dialogView.NcnShowTyping(); };
    }

    public func StopTyping(contactId: String) -> Void {
        if this.ViewShows(contactId) { this.m_dialogView.NcnHideTyping(); };
    }

    // Fill the next free slot and light it up. Returns the slot index, or -1.
    // Text BEFORE state, in case the UI snapshots on the transition.
    public func Send(contactId: String, text: String, fromPlayer: Bool, title: String) -> Int32 {
        return this.SendWithPhoto(contactId, text, fromPlayer, title, "");
    }

    /// Send, optionally binding a photograph to the slot BEFORE it goes Active.
    ///
    /// THE ORDER IS THE WHOLE POINT: activation is the only notification the journal gives, so a
    /// bind after it has already missed the render, and setting an already-Active entry to Active
    /// emits no notify -- the "re-notify to force a repaint" it replaces could never work. Traced
    /// 2026-08-17: `render #<hash> -> NO BIND`, the bind lands, that hash never appears again.
    /// The symptom was a picture that vanished on an OPEN thread and worked on a closed one, which
    /// only ever worked by accident: opening it rendered fresh, after the bind.
    ///
    /// The caller owns getting the file INDEXED first (the store serves what it enumerated) --
    /// NCN_MsgSendPhotoWhenScanned does that waiting.
    public func SendWithPhoto(contactId: String, text: String, fromPlayer: Bool, title: String,
                              photoPath: String) -> Int32 {
        let jm = this.Jm();
        if !IsDefined(jm) { return -1; };
        if !this.EnsureThread(contactId, title) { return -1; };

        let slot = this.NextFree(contactId);
        if slot < 0 { return -1; };                       // pool exhausted -- bake deeper, we do not wrap
        let m = this.Slot(contactId, slot);
        if !IsDefined(m) { return -1; };

        m.text = CreateLocalizationString(text);          // Codeware writable field
        m.sender = fromPlayer ? gameMessageSender.Player : gameMessageSender.NPC;
        // ...AND THE PICTURE, while the entry is still Inactive and no renderer has seen it.
        if NotEquals(photoPath, "") {
            let store = NCNPhotoStore.Get(GetGameInstance());
            if IsDefined(store) { store.Bind(jm.GetEntryHash(m), photoPath); };
        };
        jm.ChangeEntryStateByHash(Cast<Uint32>(jm.GetEntryHash(m)),
                                  gameJournalEntryState.Active, JournalNotifyOption.Notify);
        this.BumpCursor(contactId, slot);
        return slot;
    }

    // Wipe a contact's ncn_conv: deactivate every Active message slot so the thread renders EMPTY and
    // the slots return to the free pool (ScanFree hands out Inactive ones). The compose reply is re-armed
    // so "Write a message..." stays; the cursor rewinds so the reclaimed pool is reused from the top.
    // Entry state persists, so the thread stays empty across a reload -- BUT the caller MUST also drop the
    // co-save text (Lua MessengerProbe.ClearThread), or a load replays it back into the freed slots.
    // Non-destructive: the conversation is already in the NPC's memory (the turn that produced each line
    // recorded it), so this only drops the visible bubbles. Returns how many slots were freed.
    public func ClearThread(contactId: String) -> Int32 {
        let jm = this.Jm();
        if !IsDefined(jm) { return 0; };
        let n = 0;
        let i = 0;
        while i < 1000 {
            let m = this.Slot(contactId, i);
            if !IsDefined(m) { break; };              // past the baked pool
            if Equals(jm.GetEntryState(m), gameJournalEntryState.Active) {
                m.text = CreateLocalizationString("");
                jm.ChangeEntryStateByHash(Cast<Uint32>(jm.GetEntryHash(m)),
                                          gameJournalEntryState.Inactive, JournalNotifyOption.DoNotNotify);
                n += 1;
            };
            i += 1;
        };
        this.ResetCursor(contactId);
        this.ArmCompose(contactId, "Write a message...");
        return n;
    }

    // Remove a legacy compose-only row without touching a real conversation. The old Lua heartbeat
    // armed Panam on every save; that reply state persisted after the heartbeat was removed.
    public func HideEmptyThread(contactId: String) -> Bool {
        let jm = this.Jm();
        if !IsDefined(jm) { return false; };
        let i = 0;
        while i < 1000 {
            let m = this.Slot(contactId, i);
            if !IsDefined(m) { break; };
            if Equals(jm.GetEntryState(m), gameJournalEntryState.Active) { return false; };
            i += 1;
        };
        let reply = this.ReplySlot(contactId, 0);
        if IsDefined(reply) {
            jm.ChangeEntryStateByHash(Cast<Uint32>(jm.GetEntryHash(reply)),
                                      gameJournalEntryState.Inactive, JournalNotifyOption.DoNotNotify);
        };
        return jm.ChangeEntryState(this.ConvPath(contactId), "gameJournalPhoneConversation",
                                   gameJournalEntryState.Inactive, JournalNotifyOption.DoNotNotify);
    }

    // Restore text into an ALREADY-Active slot after a reload. No state change, no toast -- the bubble
    // is already there, only its words were lost with the resource reload.
    public func Replay(contactId: String, slot: Int32, text: String, fromPlayer: Bool, title: String) -> Bool {
        let m = this.Slot(contactId, slot);
        if !IsDefined(m) { return false; };
        m.text = CreateLocalizationString(text);
        m.sender = fromPlayer ? gameMessageSender.Player : gameMessageSender.NPC;
        this.Brand(contactId, title);   // the title is a runtime override too, so it dies with the reload
        return true;
    }

    // ---------------------------------------------------------------------------------------------
    // INGEST -- the game's own story SMS, into NPC memory.
    //
    // Panam texted V an entire relationship (the invite, the ask, the promise to meet) and she
    // remembered none of it. A message is a thing that was SAID AT A TIME = an event, so it goes in as
    // one and needs no special handling downstream. Same argument as RecordSceneLine.
    //
    // NO STATE HERE ON PURPOSE. This sweep is dumb and repeatable: it queues every message it sees and
    // the STORE decides what is new (IngestBatch, keyed on the journal's own entry hash). That is why
    // there is no backfill button and no "since" marker to get wrong -- the first run after a load
    // ingests the history, every run after is a no-op.
    //
    // Facts this is built on, all measured off Panam's real thread (docs/research/phone-messages.md):
    //   - GetMessagesAndChoices is STATE-FILTERED -> only ACTIVE = only actually-sent. Unsent carriers
    //     never appear.
    //   - the array is NOT homogeneous: 5 of her 37 entries are JournalPhoneChoiceEntry inline in the
    //     history -> cast, never assume.
    //   - one real vanilla message has EMPTY text (an attachment) -> skip, or she remembers a silence.
    //   - every vanilla text is a LocKey -> GetLocalizedText, or memory stores "LocKey#18874".
    //   - GetEntryTimestamp is ABSOLUTE in-game seconds (Days included; measured 2.33M..3.07M), which
    //     is exactly MemoryEvent.gameTs -- so a text sent 9 days ago lands 9 days ago, not "now".
    // ---------------------------------------------------------------------------------------------

    private let m_rcontact: array<String>;   // parallel to m_rnpc: journal contact id
    private let m_rnpc: array<String>;       // the MEMORY key (voiceTag) for that contact
    private let m_armed: Bool;
    private let m_live: Bool;                // the journal listener is registered (SetLive)
    private let m_cap: Int32;                // Sweep: newest N per conversation; 0 = all
    private let m_liveWritten: Int32;        // texts the listener wrote this session
    private let m_liveDropped: Int32;        // texts from a contact not on the roster
    private let m_noCompose: array<String>;  // contacts whose owner the story has killed (SetNoCompose)

    public func LiveStatus() -> String {
        return "live=" + (this.m_live ? "on" : "off") + " written=" + IntToString(this.m_liveWritten)
             + " dropped=" + IntToString(this.m_liveDropped) + " roster=" + IntToString(ArraySize(this.m_rcontact));
    }

    // LIVE -- a text going Active is one journal callback, written straight to the store; registered
    // only while on, so a session with it off never enters this. docs/design/sms-incoming.md §3.2.

    public func SetLive(on: Bool) -> Bool {
        let jm = this.Jm();
        if !IsDefined(jm) { return false; };
        if on && !this.m_live {
            jm.RegisterScriptCallback(this, n"OnJournalUpdate", gameJournalListenerType.State);
            this.m_live = true;
        } else if !on && this.m_live {
            jm.UnregisterScriptCallback(this, n"OnJournalUpdate");
            this.m_live = false;
        };
        return this.m_live;
    }

    public func IsLive() -> Bool { return this.m_live; }

    // The system outlives a player; the journal manager does not. Drop the registration with it.
    private final func OnPlayerDetach(request: ref<PlayerDetachRequest>) -> Void {
        if this.m_live {
            let jm = this.Jm();
            if IsDefined(jm) { jm.UnregisterScriptCallback(this, n"OnJournalUpdate"); };
            this.m_live = false;
        };
    }

    protected cb func OnJournalUpdate(hash: Uint32, className: CName, notifyOption: JournalNotifyOption, changeType: JournalChangeType) -> Bool {
        if !this.m_live || NotEquals(className, n"gameJournalPhoneMessage") { return true; };
        let jm = this.Jm();
        if !IsDefined(jm) { return true; };
        let entry = jm.GetEntry(hash);
        let m = entry as JournalPhoneMessage;
        if !IsDefined(m) { return true; };
        if NotEquals(jm.GetEntryState(m), gameJournalEntryState.Active) { return true; };

        // message -> conversation -> contact. Ours (`ncn_conv`) is already the turn's own history.
        let conv = jm.GetParentEntry(m) as JournalPhoneConversation;
        if !IsDefined(conv) || Equals(conv.GetId(), "ncn_conv") { return true; };
        let contact = jm.GetParentEntry(conv) as JournalContact;
        if !IsDefined(contact) { return true; };
        let cid = contact.GetId();

        // Not on the roster: no profile, no store, nothing to write into. Said once per text in the
        // log rather than silently, because a roster pushed before a dynamic contact was claimed
        // looks exactly like this.
        let npcId = "";
        let i = 0;
        while i < ArraySize(this.m_rcontact) {
            if Equals(this.m_rcontact[i], cid) { npcId = this.m_rnpc[i]; };
            i += 1;
        };
        if !IsStringValid(npcId) {
            this.m_liveDropped += 1;   // counted, and reported by LiveStatus -- reds has no log of ours
            return true;
        };

        let raw = m.GetText();
        if !IsStringValid(raw) { return true; };
        let txt = GetLocalizedText(raw);
        if !IsStringValid(txt) { txt = raw; };
        let actor = contact.GetLocalizedName(jm);
        if IsStringValid(actor) {
            let loc = GetLocalizedText(actor);
            if IsStringValid(loc) { actor = loc; };
        };
        let fromPlayer = Equals(m.GetSender(), gameMessageSender.Player);
        if NCN_MsgIngestLive(npcId, actor, txt, fromPlayer,
                             Cast<Int64>(GameTime.GetSeconds(jm.GetEntryTimestamp(m))),
                             Cast<Int64>(jm.GetEntryHash(m))) {
            this.m_liveWritten += 1;
        };
        return true;
    }

    // Sweep cap: newest N messages per conversation, 0 = every message (the panel's backfill).
    public func SetCap(n: Int32) -> Void { this.m_cap = n; }

    // "panam=panam,river_ward=river" -- pushed from Lua, which owns identity (it can read the profile
    // JSON and the TweakDB voiceTag flat; redscript can do neither). The two ids are NOT the same
    // string: the journal says `river_ward`, memory is keyed `river`. Filing SMS under the contact id
    // would put them where nothing ever reads them.
    public func SetRoster(csv: String) -> Int32 {
        ArrayClear(this.m_rcontact);
        ArrayClear(this.m_rnpc);
        let pairs = StrSplit(csv, ",");
        let i = 0;
        while i < ArraySize(pairs) {
            let kv = StrSplit(pairs[i], "=");
            if ArraySize(kv) == 2 && IsStringValid(kv[0]) && IsStringValid(kv[1]) {
                ArrayPush(this.m_rcontact, kv[0]);
                ArrayPush(this.m_rnpc, kv[1]);
            };
            i += 1;
        };
        return ArraySize(this.m_rcontact);
    }

    // Contacts that get NO compose button: the dead and the story-removed, as QuestFacts answers it --
    // the same two answers the call path gives, so a contact you cannot ring is one you cannot text.
    // Pushed by Lua's PushRoster. A slot 0 armed while they lived is put back down: reply state rides
    // the game save.
    public func SetNoCompose(csv: String) -> Int32 {
        ArrayClear(this.m_noCompose);
        let ids = StrSplit(csv, ",");
        let i = 0;
        while i < ArraySize(ids) {
            if IsStringValid(ids[i]) {
                ArrayPush(this.m_noCompose, ids[i]);
                this.DisarmCompose(ids[i]);
            };
            i += 1;
        };
        return ArraySize(this.m_noCompose);
    }

    // Writable AND alive. IsWritable stays the bake question on its own, because `send message`
    // names "no thread baked" as a distinct refusal.
    public func CanCompose(contactId: String) -> Bool {
        return !ArrayContains(this.m_noCompose, contactId) && this.IsWritable(contactId);
    }

    // A thread with no message of ours goes down whole (HideEmptyThread), or the conversation the
    // button once opened stays Active and empty -- one more row under their name, re-titled every
    // load. Only a thread holding real messages keeps its row and loses the button alone.
    private func DisarmCompose(contactId: String) -> Void {
        let jm = this.Jm();
        if !IsDefined(jm) { return; };
        // Nothing is up unless the conversation is: an Inactive one is not a row, and the slot walk
        // below runs per gone contact on every push.
        let conv = jm.GetEntryByString(this.ConvPath(contactId), "gameJournalPhoneConversation");
        if !IsDefined(conv) || NotEquals(jm.GetEntryState(conv), gameJournalEntryState.Active) { return; };
        if this.HideEmptyThread(contactId) { return; };
        let e = this.ReplySlot(contactId, 0);
        if !IsDefined(e) || NotEquals(jm.GetEntryState(e), gameJournalEntryState.Active) { return; };
        jm.ChangeEntryStateByHash(Cast<Uint32>(jm.GetEntryHash(e)),
                                  gameJournalEntryState.Inactive, JournalNotifyOption.DoNotNotify);
    }

    // A contact's DISPLAY name ("Panam Palmer"), which is a third string again -- distinct from both
    // the journal id (`panam`) and the memory key (`panam`). The story lookups key on it.
    public func ContactName(contactId: String) -> String {
        let jm = this.Jm();
        if !IsDefined(jm) { return ""; };
        let c = jm.GetEntryByString("contacts/" + contactId, "gameJournalContact") as JournalContact;
        if !IsDefined(c) { return ""; };
        let n = c.GetLocalizedName(jm);
        if IsStringValid(n) {
            let loc = GetLocalizedText(n);      // vanilla names are LocKeys
            if IsStringValid(loc) { return loc; };
        };
        return n;
    }

    public func NpcIdFor(contactId: String) -> String {
        let i = 0;
        while i < ArraySize(this.m_rcontact) {
            if Equals(this.m_rcontact[i], contactId) { return this.m_rnpc[i]; };
            i += 1;
        };
        return "";
    }

    // Can V write to this contact? True iff a carrier-pool thread was BAKED for it -- a synchronous
    // journal lookup (the ncn_conv entries ship in the .archive and exist from launch, Inactive), so
    // it is correct immediately and needs no roster to have loaded. Whether a REPLY comes back is a
    // separate question (needs a character profile) and is decided later, on the turn side: a contact
    // with a thread but no profile can still be written to, the message just goes unanswered.
    public func IsWritable(contactId: String) -> Bool {
        return this.ConvHash(contactId) != 0;
    }

    // The ncn_conv thread's entry hash, for the messenger-open navigation payload. 0 = not baked.
    public func ConvHash(contactId: String) -> Int32 {
        let jm = this.Jm();
        if !IsDefined(jm) { return 0; };
        let conv = jm.GetEntryByString(this.ConvPath(contactId), "gameJournalPhoneConversation")
                   as JournalPhoneConversation;
        if !IsDefined(conv) { return 0; };
        return jm.GetEntryHash(conv);
    }

    // One conversation -> the ingest QUEUE. Returns how many were QUEUED, which is not how many are
    // new: only the store knows that, and it decides later, off this thread.
    //
    // QUEUES, never judges. This runs on the GAME THREAD -- it must, because reading the journal
    // touches game objects -- so it may only do cheap work. Judging is an LLM call per batch, seconds
    // each; the DLL's ingest worker drains the queue on its own thread afterwards.
    private func IngestConv(npcId: String, actor: String, conv: wref<JournalPhoneConversation>) -> Int32 {
        let jm = this.Jm();
        let msgs: array<wref<JournalEntry>>;
        let choices: array<wref<JournalEntry>>;
        jm.GetMessagesAndChoices(conv, msgs, choices);

        // The cap keeps the NEWEST: the list is in thread order, so skip the head. 0 = all.
        let n = 0;
        let i = 0;
        if this.m_cap > 0 && ArraySize(msgs) > this.m_cap { i = ArraySize(msgs) - this.m_cap; };
        while i < ArraySize(msgs) {
            let m = msgs[i] as JournalPhoneMessage;      // NOT every entry is one -- choices interleave
            if IsDefined(m) {
                let raw = m.GetText();
                if IsStringValid(raw) {                  // a real vanilla message can have empty text
                    let txt = GetLocalizedText(raw);     // vanilla is a LocKey; ours is already text
                    if !IsStringValid(txt) { txt = raw; };
                    let fromPlayer = Equals(m.GetSender(), gameMessageSender.Player);
                    if NCN_MsgIngestQueue(npcId, actor, txt, fromPlayer,
                                          Cast<Int64>(GameTime.GetSeconds(jm.GetEntryTimestamp(m))),
                                          Cast<Int64>(jm.GetEntryHash(m))) {
                        n += 1;
                    };
                };
            };
            i += 1;
        };
        return n;
    }

    // Every rostered contact's story threads -> the ingest queue. Skips ncn_conv: our own messages are
    // recorded by the turn that produced them, and ingesting them here would duplicate them -- with
    // the copy arriving stripped of the turn's context.
    public func Sweep() -> String {
        let jm = this.Jm();
        if !IsDefined(jm) { return "no JournalManager"; };
        if ArraySize(this.m_rcontact) == 0 { return "no roster -- call NCN_MsgSetRoster first"; };

        let total = 0;
        let out = "";
        let i = 0;
        while i < ArraySize(this.m_rcontact) {
            let cid   = this.m_rcontact[i];
            let npcId = this.m_rnpc[i];
            let contact = jm.GetEntryByString("contacts/" + cid, "gameJournalContact");
            if IsDefined(contact) {
                let actor = (contact as JournalContact).GetLocalizedName(jm);
                if IsStringValid(actor) {
                    let loc = GetLocalizedText(actor);
                    if IsStringValid(loc) { actor = loc; };
                };
                let convs: array<wref<JournalEntry>>;
                jm.GetConversations(contact, convs);
                let n = 0;
                let j = 0;
                while j < ArraySize(convs) {
                    let conv = convs[j] as JournalPhoneConversation;
                    if IsDefined(conv) && NotEquals(conv.GetId(), "ncn_conv") {
                        n += this.IngestConv(npcId, actor, conv);
                    };
                    j += 1;
                };
                if n > 0 {
                    out += "  " + cid + " -> " + npcId + ": " + IntToString(n) + " queued\n";
                    total += n;
                };
            };
            i += 1;
        };
        // QUEUED, not "new" -- this thread cannot know what is new. The store decides that when the
        // worker judges each batch, and the DLL logs its progress.
        return "swept " + IntToString(ArraySize(this.m_rcontact)) + " contacts, "
             + IntToString(total) + " message(s) queued\n" + out;
    }

    // Which slots are Active, as "0,1,2". Lets Lua reconcile the co-save against journal truth.
    public func ActiveSlots(contactId: String) -> String {
        let jm = this.Jm();
        if !IsDefined(jm) { return ""; };
        let out = "";
        let i = 0;
        while i < 1000 {
            let m = this.Slot(contactId, i);
            if !IsDefined(m) { return out; };
            if Equals(jm.GetEntryState(m), gameJournalEntryState.Active) {
                if NotEquals(out, "") { out += ","; };
                out += IntToString(i);
            };
            i += 1;
        };
        return out;
    }

    // The bodies of NCN_MsgResetSlots / NCN_MsgResetContact / NCN_MsgSetImageId. Here, not @addMethod: scc dies
    // on @addMethod to a class of our own ("constant pool error: definition not found", 2026-10-14).
    public func ResetSlots(contactId: String, slots: String) -> Int32 {
        let jm = this.Jm();
        if !IsDefined(jm) { return -1; };
        let n = 0;
        let parts = StrSplit(slots, ",");
        let i = 0;
        while i < ArraySize(parts) {
            let slot = StringToInt(parts[i], -1);
            if slot >= 0 {
                let m = jm.GetEntryByString(NcnSlotPath(contactId, slot), "gameJournalPhoneMessage")
                        as JournalPhoneMessage;
                if IsDefined(m) {
                    m.text = CreateLocalizationString("");
                    m.imageId = TDBID.None();
                    // Send/Replay write `sender` too, so the reset owes it back. The bake says NPC
                    // (tools/make_phone_journal.py); a Player sender left behind is a blank bubble on V's side.
                    m.sender = gameMessageSender.NPC;
                    n += 1;
                };
            };
            i += 1;
        };
        return n;
    }

    public func ResetContact(contactId: String) -> Bool {
        let jm = this.Jm();
        if !IsDefined(jm) { return false; };
        let c = jm.GetEntryByString("contacts/" + contactId, "gameJournalContact") as JournalContact;
        if !IsDefined(c) { return false; };
        c.name = CreateLocalizationString("");
        // The pool's own default (tools/make_phone_journal.py DYNAMIC_AVATAR): blanking it would leave the previous face.
        c.avatarID = TDBID.Create("PhoneAvatars.Avatar_Unknown");
        // BOTH dialer fields, as SetCallable writes both; the bake is Texter/isCallableDefault=0.
        c.isCallableDefault = false;
        c.type = gameContactType.Texter;
        return true;
    }

    public func SetImageId(contactId: String, slot: Int32, tdbid: String) -> Bool {
        let jm = this.Jm();
        if !IsDefined(jm) { return false; };
        let m = jm.GetEntryByString(NcnSlotPath(contactId, slot), "gameJournalPhoneMessage")
                as JournalPhoneMessage;
        if !IsDefined(m) { return false; };
        // An EMPTY id clears the picture: None is the value the renderer's TDBID.IsValid gate rejects
        // (messengerRenderers.swift:129), and a reused slot must not carry the last photo into its next message.
        m.imageId = Equals(tdbid, "") ? TDBID.None() : TDBID.Create(tdbid);
        // The bubble is rebuilt from the entry, so it has to be re-notified to re-render.
        jm.ChangeEntryStateByHash(Cast<Uint32>(jm.GetEntryHash(m)), gameJournalEntryState.Active,
                                  JournalNotifyOption.Notify);
        return true;
    }
}

// --- Global wrappers, callable from CET Lua as Game.NCN_Msg*(...) ---

public static func NCN_MsgEnum() -> String {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.Enum(); };
    return "NCNMessengerProbe not found";
}

public static func NCN_MsgRead(hash: Int32) -> String {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.Read(hash); };
    return "NCNMessengerProbe not found";
}

public static func NCN_MsgConversations(contactHash: Int32) -> String {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.Conversations(contactHash); };
    return "NCNMessengerProbe not found";
}

// --- runtime ---

// Send an LLM line into <contactId>'s NCN thread. Returns the slot used, or -1.
// Lua must record (contactId, slot, text, fromPlayer) in the co-save: the state survives a reload,
// the text does not.
public static func NCN_MsgSend(contactId: String, text: String, fromPlayer: Bool, title: String) -> Int32 {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.Send(contactId, text, fromPlayer, title); };
    return -1;
}

// Put the words back into an already-Active slot on load. No toast.
public static func NCN_MsgReplay(contactId: String, slot: Int32, text: String, fromPlayer: Bool, title: String) -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.Replay(contactId, slot, text, fromPlayer, title); };
    return false;
}

// Wipe a contact's NCN thread to empty and reclaim its slots. Returns how many were freed. Lua must
// also drop the co-save (MessengerProbe.ClearThread) so a reload does not replay the cleared text.
// ---------------------------------------------------------------------------------------------
// FREEING A SLOT, for the cross-save reset (MessengerProbe's `_touched`).
//
// Everything this mod writes into the journal -- a contact's name and avatar, a message's text and
// imageId -- is a RESOURCE mutation: global to the process, no part of any save. Only entry STATE
// rides a save. So a second save loaded in the same session inherits the first one's people and
// sentences, and these two calls are what hand them back.
//
// NEITHER TOUCHES STATE. State belongs to the save being loaded; forcing a bubble Inactive here
// would delete one that save legitimately owns.
// ---------------------------------------------------------------------------------------------

// `slots` is a comma-separated list -- one call per contact rather than one per message, because
// the touched set is nearly always a prefix and the crossings are the expensive part.
// A METHOD, not the global's own body: the DLL calls a global with no `this`, and a TDBID native called from a
// frame with no `this` is a null deref (crashed 2026-10-14 21:15/21:37/22:16/22:42). Every global that writes a TDBID delegates.
public static func NCN_MsgResetSlots(contactId: String, slots: String) -> Int32 {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.ResetSlots(contactId, slots); };
    return -1;   // could not run: the slots stay on the books for the next load
}

// The contact's identity back to what the pool baked. The NAME cannot be restored to its original
// LocKey -- CreateLocalizationString makes raw text and there is no way back to a key name -- so
// it goes blank. That is correct for every reader: a save that re-claims this slot renames it
// anyway, and an orphaned row reading blank beats one reading a stranger's name.
public static func NCN_MsgResetContact(contactId: String) -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.ResetContact(contactId); };
    return false;
}

public static func NCN_MsgClearThread(contactId: String) -> Int32 {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.ClearThread(contactId); };
    return 0;
}

// Remove an empty compose-only thread left Active by the retired Panam heartbeat.
public static func NCN_MsgHideEmptyThread(contactId: String) -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.HideEmptyThread(contactId); };
    return false;
}

// --- dynamic contacts (promoted NPCs claim a baked ncn_dyn_##### slot) ---

// Re-apply a dynamic slot's identity WITHOUT touching its state. This is the load-time repair: the
// bubbles' state rode the save but the contact's NAME did not, so without this a reloaded save shows
// "LocKey#..." where the person's name should be. Lua drives it from the co-saved claim table.
public static func NCN_MsgRename(contactId: String, name: String, avatar: String) -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.Rename(contactId, name, avatar); };
    return false;
}

// Re-title a baked thread and relabel an armed compose button, no state change. Runs on every load: both
// are runtime overrides that die with the resource reload. 0 = not baked, 1 = titled, 2 = button too.
public static func NCN_MsgBrandThread(contactId: String, title: String) -> Int32 {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.BrandThread(contactId, title); };
    return 0;
}

// Claim a free slot for a promoted NPC: name it, avatar it, and activate it so it shows in the phone.
// Lua picks WHICH slot (it owns the claim book) -- this only does the journal half.
public static func NCN_MsgClaimContact(contactId: String, name: String, avatar: String, title: String) -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.ClaimContact(contactId, name, avatar, title); };
    return false;
}

// Show a dynamic contact in the CONTACTS (dialer) tab too, not just Messages. See SetCallable: that
// tab is callable-only, and calling is not implemented, so this is presentation without a call.
public static func NCN_MsgSetCallable(contactId: String, on: Bool) -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.SetCallable(contactId, on); };
    return false;
}

// --- ingest (story SMS -> memory) ---

// "panam=panam,river_ward=river". Lua owns this: the journal contact id and the memory key are
// different strings, and only Lua can resolve the second (profile JSON -> TweakDB voiceTag flat).
public static func NCN_MsgSetRoster(csv: String) -> Int32 {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.SetRoster(csv); };
    return 0;
}

// Contacts whose compose button is withheld (the dead). Returns how many were stored.
public static func NCN_MsgSetNoCompose(csv: String) -> Int32 {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.SetNoCompose(csv); };
    return 0;
}

// Can V start a written SMS to this contact? A baked thread AND a living owner. Gates the
// contact-level "Write a message" affordance and the quick-phone open.
public static func NCN_MsgCanCompose(contactId: String) -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.CanCompose(contactId); };
    return false;
}

// Sweep every rostered contact's story threads into memory. Safe to call as often as you like -- the
// STORE decides what is new, so this is idempotent by construction and needs no "since" marker.
public static func NCN_MsgSweep() -> String {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.Sweep(); };
    return "NCNMessengerProbe not found";
}

// The sweep's per-conversation cap (newest N; 0 = all). Set before a bounded activation sweep,
// reset to 0 after, so the panel's button keeps the full backfill. Returns true so Lua can tell
// "set" from "this reds has no such native" -- an unanswered cap must refuse the sweep.
public static func NCN_MsgSetCap(n: Int32) -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { s.SetCap(n); return true; };
    return false;
}

// Hear texts as they arrive (docs/design/sms-incoming.md). Returns the listener's state after the
// call; false with `on` means the journal manager was not there to register on.
public static func NCN_MsgSetLive(on: Bool) -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.SetLive(on); };
    return false;
}

public static func NCN_MsgLiveStatus() -> String {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.LiveStatus(); };
    return "NCNMessengerProbe not found";
}

// Show the compose button ("New message") on a contact's thread. Re-arm after every send.
public static func NCN_MsgArmCompose(contactId: String, label: String) -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.ArmCompose(contactId, label); };
    return false;
}

// Called BY THE UI HOOK (NCNMessengerUI.reds) when the player taps the compose button and the in-UI
// field could NOT be opened. Lua then falls back to the HUD-layer box.
public static func NCN_MsgComposeClicked(contactId: String) -> Void {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { s.SetComposePending(contactId); };
}

// Capture the live quick-phone controller (called from its EnableContactsInput wrap).
public static func NCN_MsgSetPhoneCtrl(c: wref<NewHudPhoneGameController>) -> Void {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { s.SetPhoneCtrl(c); };
}

// Disable/enable the quick-phone's input. Disable while the compose box is open so Enter does not
// also trigger the phone's Call/proceed; re-enable when it closes.
public static func NCN_MsgPhoneInput(enable: Bool) -> Void {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { s.PhoneInput(enable); };
}

// The in-UI field was submitted: the text is already complete, so Lua has nothing to poll for. It
// only has to send the bubble and run the turn.
public static func NCN_MsgComposed(contactId: String, text: String) -> Void {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { s.SetComposed(contactId, text); };
}

// The MEMORY KEY for a journal contact id, from the roster Lua pushed. "" if not rostered.
//
// The two are different strings -- the journal says `river_ward`, memory is keyed `river` -- and only
// the roster knows the mapping, because building it needs the profile JSON and the TweakDB voiceTag
// flat. Deriving it again from the contact id would guess, and a guessed key files an NPC's memories
// where nothing reads them.
public static func NCN_MsgNpcIdFor(contactId: String) -> String {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.NpcIdFor(contactId); };
    return "";
}

// A contact's display name, for the story/relationship lookups.
public static func NCN_MsgContactName(contactId: String) -> String {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.ContactName(contactId); };
    return "";
}

// Was a thread BAKED for this contact? The bake question alone -- NCN_MsgCanCompose adds "alive".
public static func NCN_MsgIsWritable(contactId: String) -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.IsWritable(contactId); };
    return false;
}

// Activate a contact's NCN thread from cold and arm its compose button, then return the ncn_conv
// hash for the messenger-open navigation. 0 = could not (not baked, or the owner is dead). One call
// so the quick-phone hook does the whole "make it ready to open" step atomically.
public static func NCN_MsgOpenComposeFor(contactId: String) -> Int32 {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if !IsDefined(s) { return 0; };
    if !s.CanCompose(contactId) { return 0; };
    s.EnsureThread(contactId, "");        // activate contact + ncn_conv from cold
    // Through the gate: ArmCompose alone refuses a contact not on screen, and a read thread with no armed reply has
    // no Unread row for the open to select.
    let g = NCNComposeGate.Get();
    if IsDefined(g) { g.Open(contactId); };
    return s.ConvHash(contactId);
}

// True while the in-UI compose field is open. Lua polls it to hold off the auto-arm.
public static func NCN_MsgIsComposing() -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.IsComposing(); };
    return false;
}

public static func NCN_MsgSetComposing(on: Bool) -> Void {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { s.SetComposing(on); };
}

// The SMS thread pane was torn down -- backed out, phone closed, quest interrupt. That is the end of
// the text conversation, which is what Lua's ConversationEnd is waiting to hear.
public static func NCN_MsgNoteThreadClosed() -> Void {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { s.NoteThreadClosed(); };
}

// Consume the latch: true EXACTLY ONCE per close.
public static func NCN_MsgTakeThreadClosed() -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.TakeThreadClosed(); };
    return false;
}

// The thread pane that started a turn, so the dots can be stopped if no message ever arrives.
public static func NCN_MsgHoldTypingView(v: wref<MessengerDialogViewController>) -> Void {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { s.HoldDialogView(v); };
}

// Start the "..." bubble. Called AFTER V's own message is on screen: sending it is a journal update,
// and UpdateData stops the dots, so starting them any earlier gets them cancelled a frame later.
public static func NCN_MsgStartTyping(contactId: String) -> Void {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { s.StartTyping(contactId); };
}

// Called from Lua when a turn ends WITHOUT a reply. On the happy path nothing calls this: delivering
// the message is a journal update, and UpdateData stops the dots itself.
public static func NCN_MsgStopTyping(contactId: String) -> Void {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { s.StopTyping(contactId); };
}

public static func NCN_MsgTakeComposed() -> String {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.TakeComposed(); };
    return "";
}

// Lua polls this. "" = nothing pending; otherwise the contact whose thread wants a new message.
public static func NCN_MsgTakeCompose() -> String {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.TakeComposePending(); };
    return "";
}

// "0,1,2" -- the journal's own truth about which slots are used.
public static func NCN_MsgActiveSlots(contactId: String) -> String {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.ActiveSlots(contactId); };
    return "";
}
