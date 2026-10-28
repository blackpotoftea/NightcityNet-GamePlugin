// NCNCall.reds — spike 1 of the phone-call channel: can we ring V, hold the call open, and hang up
// from script alone, with no baked .phone resource and no .scene?
//
//   Ring  -> questTriggerCallRequest{IncomingCall}  -> the HUD rings, 8s failsafe armed
//   (V answers -> PhoneSystem sets fact phonecall_<contact>_with_player = 2/Talking)
//   Start -> questTriggerCallRequest{StartCall}     -> Audiocall, failsafe CANCELLED
//   End   -> questTriggerCallRequest{EndCall}       -> disconnect
//
// THE ONE TIMING RULE (docs/design/npc-phone-calls.md §4.1): the 8s failsafe is armed at the RING and
// pickup does NOT cancel it -- OnPickupPhone only writes the fact, leaving callPhase == IncomingCall,
// so OnPhoneTimeoutRequest will hang up an ALREADY-ANSWERED call at t+8s. Only a new
// PhoneCallInformation write cancels it. Hence autoStart: a fact listener queues StartCall the
// instant V answers, with no Lua round-trip and no waiting on the LLM or TTS.
//
// REFUSES an unknown contact id on purpose. NewHudPhoneGameController.SetPhoneFunction reads
// GetAvatarID/GetLocalizedName off the resolved JournalContact before its switch, guarded only on the
// logic controller -- a contact that does not resolve is a null-deref, i.e. a CTD, not a log line.
// The guard mirrors GetIncomingContact exactly: GetContacts(active+inactive) and an exact,
// case-sensitive GetId() compare.
//
// WATCH FOR, when testing a named contact: the fact we drive is the same one vanilla's baked call
// scenes listen on. Those are quest-phase-gated, so at an arbitrary time nothing should answer -- but
// if ringing Panam summons vanilla VO, that is the finding, and the fix is to spike on a contact with
// no call content.
//
// Same bridge shape as NCNMessenger.reds: a ScriptableSystem + NCN_Call* global wrappers that CET Lua
// calls as Game.NCN_Call*(...). Isolated on purpose -- delete r6\scripts\nightcitynet\NCNCall.reds to
// recover, and check r6\logs\redscript_rCURRENT.log. No native dep: this file is pure vanilla API.

public class NCNCallBridge extends ScriptableSystem {

    private let m_contact: CName;     // the OTHER end of the line, whichever way it was placed
    private let m_armed: Bool;        // is m_contact meaningful
    private let m_playerCalling: Bool; // V dialled them (Dial) rather than them ringing V (Ring)
    private let m_factName: String;   // phonecall_<contact>_with_player
    private let m_factId: Uint32;     // fact-listener handle
    private let m_listening: Bool;    // is m_factId live (a Bool, not a 0-check: Uint32 compares are a
                                      // compile risk for no gain)
    private let m_answered: Bool;     // did the Talking fact ever arrive (probe only)
    private let m_answeredLatch: Bool; // V picked up and Lua has not been told yet (drained ONCE)

    // THE ON-SCREEN HANG-UP. A light HUD card (same shape as NCNMoneyPrompt: parented into the HUD
    // layer, never owns input, so the world stays live) naming who is on the line and how to drop it.
    //
    // The key is the GAME'S OWN PHONE ACTION, not a key of ours: PhoneInteract is what already
    // answers a ringing call (T on a default bind), so ending a call with the same thing that
    // started it is the binding the player already knows -- and it follows them if they rebind it.
    // Vanilla does nothing with a tap during an ACTIVE call (newHudPhoneGameController.OnAction only
    // handles it while ringing), so this takes over an action that is otherwise dead.
    private let m_card: ref<inkCanvas>;
    private let m_cardParent: wref<inkCompoundWidget>;
    private let m_cardOpen: Bool;
    private let m_cardArmed: Bool;      // false while the text box has the keyboard (see CardArm)
    private let m_inputHooked: Bool;
    private let m_hangUpLatch: Bool;    // player pressed it; Lua drains and tears the call down

    private func Ps() -> ref<PhoneSystem> {
        return GameInstance.GetScriptableSystemsContainer(this.GetGameInstance()).Get(n"PhoneSystem") as PhoneSystem;
    }

    private func Qs() -> ref<QuestsSystem> {
        return GameInstance.GetQuestsSystem(this.GetGameInstance());
    }

    // Exactly what GetIncomingContact does, so "we say it resolves" and "the HUD resolves it" cannot
    // disagree. Both state filters, because that resolver takes inactive contacts too.
    private func ContactExists(id: String) -> Bool {
        let jm: wref<JournalManager> = GameInstance.GetJournalManager(this.GetGameInstance());
        if !IsDefined(jm) { return false; };
        let context: JournalRequestContext;
        context.stateFilter.active = true;
        context.stateFilter.inactive = true;
        let entries: array<wref<JournalEntry>>;
        jm.GetContacts(context, entries);
        let i: Int32 = 0;
        while i < ArraySize(entries) {
            let c: wref<JournalContact> = entries[i] as JournalContact;
            if IsDefined(c) && Equals(c.GetId(), id) { return true; };
            i += 1;
        };
        return false;
    }

    private func Req(phase: questPhoneCallPhase) -> ref<questTriggerCallRequest> {
        let r: ref<questTriggerCallRequest> = new questTriggerCallRequest();
        // THE WHOLE DIRECTION IS THESE TWO FIELDS. PhoneSystem derives isPlayerCalling from
        // caller == Player, and every later phase must agree with the one that opened the call --
        // a StartCall that swaps them mid-call is a different call as far as the HUD is concerned.
        if this.m_playerCalling {
            r.caller = n"Player";
            r.addressee = this.m_contact;
        } else {
            r.caller = this.m_contact;
            r.addressee = n"player";
        };
        r.callPhase = phase;
        r.callMode = questPhoneCallMode.Audio;
        r.visuals = questPhoneCallVisuals.Default;   // Somi early-returns out of the HUD driver
        r.isRejectable = true;
        // showAvatar left false = the stock waveform look. isPlayerTriggered left false = we do not
        // touch ApplyPhoneCallRestriction; setting it asymmetrically leaves the restriction stuck on.
        return r;
    }

    private func Disarm() -> Void {
        if this.m_listening {
            this.Qs().UnregisterListener(StringToName(this.m_factName), this.m_factId);
            this.m_listening = false;
        };
        this.m_armed = false;
        // A latch from the last call is not this call's answer. The hang-up key is the same action
        // that answers a ring, and vanilla writes Talking again on that press; Lua had stopped
        // draining, so the next Ring opened the same second it started ringing (measured 2026-09-18).
        this.m_answeredLatch = false;
        this.m_hangUpLatch = false;
    }

    public func Ring(contactId: String, autoStart: Bool) -> String {
        let ps: ref<PhoneSystem> = this.Ps();
        if !IsDefined(ps) { return "no PhoneSystem"; };
        if StrLen(contactId) == 0 { return "empty contactId"; };
        if !this.ContactExists(contactId) {
            return "REFUSED: no JournalContact with id '" + contactId
                 + "' -- ringing it would null-deref in SetPhoneFunction (CTD). Run Msg: enumerate contacts for ids.";
        };

        this.Disarm();
        this.m_contact       = StringToName(contactId);
        this.m_armed         = true;
        this.m_answered      = false;
        this.m_playerCalling = false;
        this.m_factName = ps.GetPhoneCallFactName(this.m_contact, n"player");

        // Only reset a STALE Talking. Every fact write here is one a vanilla scene could be listening
        // on, so we make as few as possible and let PhoneSystem drive the rest.
        let qs: ref<QuestsSystem> = this.Qs();
        let was: Int32 = qs.GetFactStr(this.m_factName);
        if was == EnumInt(questPhoneTalkingState.Talking) {
            qs.SetFactStr(this.m_factName, EnumInt(questPhoneTalkingState.Ended));
        };

        if autoStart {
            this.m_factId = qs.RegisterListener(StringToName(this.m_factName), this, n"OnCallFact");
            this.m_listening = true;
        };

        ps.QueueRequest(this.Req(questPhoneCallPhase.IncomingCall));

        let mode: String = "manual StartCall -- you have ~8s from NOW, not from pickup";
        if autoStart { mode = "auto-StartCall armed on the Talking fact"; };
        return "ringing " + contactId + "  fact=" + this.m_factName
             + " (was " + IntToString(was) + ")  [" + mode + "]";
    }

    // V DIALS THEM. Not a mirror of Ring, because the two directions are not symmetric in the HUD:
    //
    //   * No ring banner. OnPhoneCall gates it on !isPlayerCalling, so this goes straight to the
    //     "Connecting" holo -- there is no incoming call to accept and no pickup to wait for.
    //   * NOBODY ANSWERS ON THEIR OWN. In vanilla a scene decides whether the callee picks up; with
    //     no scene, nothing ever queues StartCall and the 8s failsafe hangs up on its own. That is
    //     exactly what a vanilla dialer call to a non-story contact does. So Lua times the pickup
    //     and calls Start() -- the whole 8s is the budget, and the "connecting" beat is the only
    //     cover we get for it.
    //   * No fact listener. There is no Talking flip to wait for; we ARE the other end.
    //
    // The fact name flips too (player_with_<contact>), which is what a story scene would listen on.
    public func Dial(contactId: String) -> String {
        let ps: ref<PhoneSystem> = this.Ps();
        if !IsDefined(ps) { return "no PhoneSystem"; };
        if StrLen(contactId) == 0 { return "empty contactId"; };
        if !this.ContactExists(contactId) {
            return "REFUSED: no JournalContact with id '" + contactId
                 + "' -- dialling it would null-deref in SetPhoneFunction (CTD).";
        };

        this.Disarm();
        this.m_contact       = StringToName(contactId);
        this.m_armed         = true;
        this.m_answered      = false;
        this.m_playerCalling = true;
        this.m_factName = ps.GetPhoneCallFactName(n"player", this.m_contact);

        ps.QueueRequest(this.Req(questPhoneCallPhase.IncomingCall));
        return "dialling " + contactId + "  fact=" + this.m_factName
             + "  [connecting -- Lua must Start() within 8s or the failsafe hangs up]";
    }

    public func Start() -> Bool {
        let ps: ref<PhoneSystem> = this.Ps();
        if !IsDefined(ps) || !this.m_armed { return false; };
        ps.QueueRequest(this.Req(questPhoneCallPhase.StartCall));
        return true;
    }

    public func End() -> Bool {
        let ps: ref<PhoneSystem> = this.Ps();
        if !IsDefined(ps) || !this.m_armed { return false; };
        ps.QueueRequest(this.Req(questPhoneCallPhase.EndCall));
        this.Disarm();
        return true;
    }

    // Let go WITHOUT hanging up: a scene answered our Dial, so the line is the game's. Left armed,
    // Peek would read mine=1 for this contact and the next vanilla dial to them would never be adopted.
    public func Release() -> Bool {
        let was: Bool = this.m_armed;
        this.Disarm();
        return was;
    }

    // The answer arrives here as a fact, not a callback on the request: PhoneSystem.OnPickupPhone
    // writes Talking and nothing else. Queue StartCall immediately -- audio can catch up, the failsafe
    // will not wait.
    protected cb func OnCallFact(value: Int32) -> Bool {
        if value == EnumInt(questPhoneTalkingState.Talking) {
            this.m_answered = true;
            this.m_answeredLatch = true;   // Lua drains this and fires the opening turn
            this.Start();
            return true;
        };
        // Declined. The phase is still IncomingCall, so without this the HUD hangs until the failsafe
        // expires. Queue the request directly and do NOT Disarm: unregistering a fact listener from
        // inside its own callback is a native-reentrancy bet we have no reason to take. The next
        // Ring/End tears it down from outside.
        if value == EnumInt(questPhoneTalkingState.Rejected) {
            let ps: ref<PhoneSystem> = this.Ps();
            if IsDefined(ps) && this.m_armed { ps.QueueRequest(this.Req(questPhoneCallPhase.EndCall)); };
        };
        return true;
    }

    // V PICKED UP -- once. A latch, not a query: Lua polls this to fire the opening turn, and the
    // question "has the caller been asked to speak yet" must be answered exactly once per pickup no matter
    // how often the poll runs. Same shape as NCN_MsgTakeThreadClosed.
    public func TakeAnswered() -> Bool {
        let v = this.m_answeredLatch;
        this.m_answeredLatch = false;
        return v;
    }

    // The BLACKBOARD's answer to "is a call up", which is the only stable one. The talking fact is
    // not: TriggerCall rewrites it to Initializing on every non-EndCall phase, so our own StartCall
    // resets it to 1 a moment after the pickup set it to 2. PhoneCallInformation.callPhase does not
    // churn -- it is what the HUD itself renders from.
    //
    // Lua polls this to notice a hang-up it did not perform: the PLAYER pressing PhoneReject, the
    // 8s failsafe expiring, a scene tearing the phone down. None of those tell us anything; the
    // phase simply stops being live.
    private func Phase() -> questPhoneCallPhase {
        let bb: ref<IBlackboard> = GameInstance.GetBlackboardSystem(this.GetGameInstance()).Get(GetAllBlackboardDefs().UI_ComDevice);
        if !IsDefined(bb) { return questPhoneCallPhase.Undefined; };
        let v: Variant = bb.GetVariant(GetAllBlackboardDefs().UI_ComDevice.PhoneCallInformation);
        if !IsDefined(v) { return questPhoneCallPhase.Undefined; };
        let info: PhoneCallInformation = FromVariant<PhoneCallInformation>(v);
        return info.callPhase;
    }

    public func IsLive() -> Bool {
        let p: questPhoneCallPhase = this.Phase();
        return Equals(p, questPhoneCallPhase.IncomingCall) || Equals(p, questPhoneCallPhase.StartCall);
    }

    // LOAD-TIME REPAIR. PhoneCallInformation rides the save, and
    // NewHudPhoneGameController.OnInitialize re-queues a questTriggerCallRequest from it whenever the
    // stored phase was IncomingCall or StartCall -- so loading a save made mid-call resurrects the
    // call UI with no audio, no turn and nobody driving it. Nothing else clears that; this does.
    //
    // The contact comes from the BLACKBOARD, not from m_contact: this runs in a fresh session where
    // our own state is empty, and the stale call belongs to whoever was on the line when the player
    // saved.
    public func ClearStale() -> String {
        let ps: ref<PhoneSystem> = this.Ps();
        if !IsDefined(ps) { return "no PhoneSystem"; };
        let p: questPhoneCallPhase = this.Phase();
        if NotEquals(p, questPhoneCallPhase.IncomingCall) && NotEquals(p, questPhoneCallPhase.StartCall) {
            return "clean (phase=" + IntToString(EnumInt(p)) + ")";
        };
        let bb: ref<IBlackboard> = GameInstance.GetBlackboardSystem(this.GetGameInstance()).Get(GetAllBlackboardDefs().UI_ComDevice);
        let info: PhoneCallInformation = FromVariant<PhoneCallInformation>(bb.GetVariant(GetAllBlackboardDefs().UI_ComDevice.PhoneCallInformation));
        if !IsNameValid(info.contactName) { return "stale phase but no contact -- left alone"; };

        this.Disarm();
        this.m_contact = info.contactName;
        this.m_armed   = true;
        ps.QueueRequest(this.Req(questPhoneCallPhase.EndCall));
        this.Disarm();
        return "ENDED a stale call with " + NameToString(info.contactName)
             + " (phase was " + IntToString(EnumInt(p)) + ") -- it rode the save";
    }

    // ---- the on-screen hang-up card -----------------------------------------------------------

    public func CardOpen(who: String) -> Bool {
        if this.m_cardOpen { this.CardClose(); };

        let inkSystem = GameInstance.GetInkSystem();
        if !IsDefined(inkSystem) { return false; };
        let layer = inkSystem.GetLayer(n"inkHUDLayer");
        if !IsDefined(layer) { return false; };
        let controller = layer.GetGameController() as inkGameController;
        if !IsDefined(controller) { return false; };
        let hudRoot = controller.GetRootCompoundWidget();
        if !IsDefined(hudRoot) { return false; };

        let font = "base\\gameplay\\gui\\fonts\\raj\\raj.inkfontfamily";

        let card = new inkCanvas();
        card.SetName(n"ncnCallCard");
        card.SetAnchor(inkEAnchor.TopRight);
        card.SetAnchorPoint(new Vector2(1.0, 0.0));
        card.SetSize(new Vector2(420.0, 96.0));
        // TOP right, well clear of the money card's CenterRight: both can be up at once (a caller can ask
        // V for eddies mid-call) and two cards in one place is two cards nobody can read.
        card.SetMargin(new inkMargin(0.0, 220.0, 60.0, 0.0));
        card.SetInteractive(false);
        card.Reparent(hudRoot);
        this.m_card = card;
        this.m_cardParent = hudRoot;

        let bg = new inkImage();
        bg.SetName(n"bg");
        bg.SetAnchor(inkEAnchor.Fill);
        bg.SetAtlasResource(r"base\\gameplay\\gui\\common\\shapes\\atlas_shapes_sync.inkatlas");
        bg.SetTexturePart(n"rect_shape_bg");
        bg.SetNineSliceScale(true);
        bg.SetTintColor(new HDRColor(0.02, 0.03, 0.05, 1.0));
        bg.SetOpacity(0.88);
        bg.Reparent(card);

        let fg = new inkImage();
        fg.SetName(n"fg");
        fg.SetAnchor(inkEAnchor.Fill);
        fg.SetAtlasResource(r"base\\gameplay\\gui\\common\\shapes\\atlas_shapes_sync.inkatlas");
        fg.SetTexturePart(n"rect_shape_fg");
        fg.SetNineSliceScale(true);
        fg.SetTintColor(new HDRColor(0.30, 0.85, 0.95, 1.0));
        fg.SetOpacity(0.80);
        fg.Reparent(card);

        let title = new inkText();
        title.SetName(n"title");
        title.SetFontFamily(font, n"Medium");
        title.SetFontSize(24);
        title.SetLetterCase(textLetterCase.UpperCase);
        title.SetTintColor(new HDRColor(0.40, 0.90, 1.0, 1.0));
        title.SetText(s"On call — \(who)");
        title.SetAnchor(inkEAnchor.TopLeft);
        title.SetMargin(new inkMargin(24.0, 16.0, 0.0, 0.0));
        title.Reparent(card);

        let hint = new inkText();
        hint.SetName(n"hint");
        hint.SetFontFamily(font, n"Medium");
        hint.SetFontSize(24);
        hint.SetTintColor(new HDRColor(0.64, 0.70, 0.76, 1.0));
        hint.SetText("Press  [T]  to hang up");
        hint.SetAnchor(inkEAnchor.TopLeft);
        hint.SetMargin(new inkMargin(24.0, 52.0, 0.0, 0.0));
        hint.Reparent(card);

        if !this.m_inputHooked {
            let player = GameInstance.GetPlayerSystem(this.GetGameInstance()).GetLocalPlayerMainGameObject();
            if IsDefined(player) {
                player.RegisterInputListener(this, n"PhoneInteract");
                player.RegisterInputListener(this, n"PhoneReject");
                this.m_inputHooked = true;
            };
        };
        this.m_cardOpen  = true;
        this.m_cardArmed = true;
        return true;
    }

    public func CardClose() -> Void {
        if this.m_inputHooked {
            let player = GameInstance.GetPlayerSystem(this.GetGameInstance()).GetLocalPlayerMainGameObject();
            if IsDefined(player) { player.UnregisterInputListener(this); };
            this.m_inputHooked = false;
        };
        if IsDefined(this.m_card) {
            if IsDefined(this.m_cardParent) { this.m_cardParent.RemoveChild(this.m_card); };
            this.m_card = null;
            this.m_cardParent = null;
        };
        this.m_cardOpen  = false;
        this.m_cardArmed = false;
    }

    // DISARM WHILE V IS TYPING. The text box pushes a modal UI context, which should stop gameplay
    // actions reaching us at all -- but "should" is not a guarantee worth betting a dropped call on,
    // and the cost of being sure is one bool. Lua drives it off the box's real state.
    public func CardArm(on: Bool) -> Void {
        if this.m_cardOpen { this.m_cardArmed = on; };
    }

    // THE SAME KEY THAT ANSWERED IT, ENDING IT.
    //
    // The one thing this must never do is fire while the call is RINGING: PhoneInteract is what
    // picks up, so acting on it before the call is live would hang up on the very press that
    // answered. Hence the phase guard -- only during StartCall, the phase vanilla leaves this action
    // doing nothing in.
    protected cb func OnAction(action: ListenerAction, consumer: ListenerActionConsumer) -> Bool {
        if !this.m_cardOpen || !this.m_cardArmed { return false; };
        if NotEquals(this.Phase(), questPhoneCallPhase.StartCall) { return false; };
        let name: CName = ListenerAction.GetName(action);
        if NotEquals(name, n"PhoneInteract") && NotEquals(name, n"PhoneReject") { return false; };
        // PRESSED, not released or hold-complete: one press, one hang-up. Hold on this bind is
        // vanilla's "open the contacts list", which we leave alone.
        if NotEquals(ListenerAction.GetType(action), gameinputActionType.BUTTON_PRESSED) {
            return false;
        };
        this.m_hangUpLatch = true;
        this.CardClose();
        return true;
    }

    public func TakeHangUp() -> Bool {
        let v = this.m_hangUpLatch;
        this.m_hangUpLatch = false;
        return v;
    }

    // ---- seeing calls WE did not place --------------------------------------------------------
    //
    // The vanilla phone places calls too -- V opens the contacts list and rings Mama Welles -- and
    // those never touch our code. This is the whole of what reds contributes to noticing them: a
    // compact read of the live call, polled by Lua, which owns the policy. No blackboard listener
    // and no @wrapMethod on PhoneSystem: PhoneCallInformation is what the vanilla HUD itself renders
    // from, so reading it is the same truth with none of the patching.
    //
    //   mine=1   we placed it (Ring/Dial/Adopt) -- Lua already knows what to do
    //   phase    0 Undefined 1 IncomingCall 2 StartCall 3 EndCall
    //   player=1 V dialled them; 0 they rang V
    public func Peek() -> String {
        let bb: ref<IBlackboard> = GameInstance.GetBlackboardSystem(this.GetGameInstance()).Get(GetAllBlackboardDefs().UI_ComDevice);
        if !IsDefined(bb) { return "mine=0;phase=0;player=0;contact="; };
        let v: Variant = bb.GetVariant(GetAllBlackboardDefs().UI_ComDevice.PhoneCallInformation);
        if !IsDefined(v) { return "mine=0;phase=0;player=0;contact="; };
        let info: PhoneCallInformation = FromVariant<PhoneCallInformation>(v);
        let mine: Bool = this.m_armed && Equals(info.contactName, this.m_contact);
        let out: String = "mine=";
        if mine { out += "1"; } else { out += "0"; };
        out += ";phase=" + IntToString(EnumInt(info.callPhase)) + ";player=";
        if info.isPlayerCalling { out += "1"; } else { out += "0"; };
        out += ";audio=";
        if info.isAudioCall { out += "1"; } else { out += "0"; };
        return out + ";contact=" + NameToString(info.contactName);
    }

    // TAKE OVER A CALL THE GAME PLACED. After this the bridge owns it exactly as if we had rung:
    // Start/End build the right request, the direction matches, and Peek reports mine=1 -- so every
    // path downstream is the one already proven, and Lua's foreign branch stops firing.
    //
    // Direction is read off the blackboard rather than assumed: a vanilla call can go either way,
    // and a fact name built for the wrong one is a fact nothing is listening to.
    public func Adopt() -> String {
        let ps: ref<PhoneSystem> = this.Ps();
        if !IsDefined(ps) { return ""; };
        let bb: ref<IBlackboard> = GameInstance.GetBlackboardSystem(this.GetGameInstance()).Get(GetAllBlackboardDefs().UI_ComDevice);
        if !IsDefined(bb) { return ""; };
        let v: Variant = bb.GetVariant(GetAllBlackboardDefs().UI_ComDevice.PhoneCallInformation);
        if !IsDefined(v) { return ""; };
        let info: PhoneCallInformation = FromVariant<PhoneCallInformation>(v);
        if !IsNameValid(info.contactName) { return ""; };

        this.Disarm();
        this.m_contact       = info.contactName;
        this.m_armed         = true;
        this.m_answered      = false;
        this.m_playerCalling = info.isPlayerCalling;
        if info.isPlayerCalling {
            this.m_factName = ps.GetPhoneCallFactName(n"player", this.m_contact);
        } else {
            this.m_factName = ps.GetPhoneCallFactName(this.m_contact, n"player");
        };
        return NameToString(this.m_contact);
    }

    // Everything the game thinks about the current call, as one line. This is how the 8s failsafe is
    // observed rather than assumed: ring, do not answer, and watch phase go 1 -> 3 on its own.
    public func State() -> String {
        let out: String = "armed=" + BoolToString(this.m_armed)
                        + " contact=" + NameToString(this.m_contact)
                        + " answered=" + BoolToString(this.m_answered);
        if StrLen(this.m_factName) > 0 {
            out += "  " + this.m_factName + "=" + IntToString(this.Qs().GetFactStr(this.m_factName))
                 + " (0=Ended 1=Init 2=Talking 3=Rejected)";
        };
        let bb: ref<IBlackboard> = GameInstance.GetBlackboardSystem(this.GetGameInstance()).Get(GetAllBlackboardDefs().UI_ComDevice);
        if IsDefined(bb) {
            let v: Variant = bb.GetVariant(GetAllBlackboardDefs().UI_ComDevice.PhoneCallInformation);
            if IsDefined(v) {
                let info: PhoneCallInformation = FromVariant<PhoneCallInformation>(v);
                out += "  bb: phase=" + IntToString(EnumInt(info.callPhase))
                     + " (0=Undef 1=Incoming 2=Start 3=End)"
                     + " contact=" + NameToString(info.contactName)
                     + " isPlayerCalling=" + BoolToString(info.isPlayerCalling)
                     + " isAudio=" + BoolToString(info.isAudioCall)
                     + " showAvatar=" + BoolToString(info.showAvatar);
            };
        };
        return out;
    }
}

// --- Global wrappers, callable from CET Lua as Game.NCN_Call*(...) ---

public static func NCN_CallRing(contactId: String, autoStart: Bool) -> String {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNCallBridge") as NCNCallBridge;
    if IsDefined(s) { return s.Ring(contactId, autoStart); };
    return "NCNCallBridge not found";
}

public static func NCN_CallDial(contactId: String) -> String {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNCallBridge") as NCNCallBridge;
    if IsDefined(s) { return s.Dial(contactId); };
    return "NCNCallBridge not found";
}

public static func NCN_CallStart() -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNCallBridge") as NCNCallBridge;
    if IsDefined(s) { return s.Start(); };
    return false;
}

public static func NCN_CallEnd() -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNCallBridge") as NCNCallBridge;
    if IsDefined(s) { return s.End(); };
    return false;
}

public static func NCN_CallRelease() -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNCallBridge") as NCNCallBridge;
    if IsDefined(s) { return s.Release(); };
    return false;
}

public static func NCN_CallTakeAnswered() -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNCallBridge") as NCNCallBridge;
    if IsDefined(s) { return s.TakeAnswered(); };
    return false;
}

public static func NCN_CallIsLive() -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNCallBridge") as NCNCallBridge;
    if IsDefined(s) { return s.IsLive(); };
    return false;
}

public static func NCN_CallClearStale() -> String {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNCallBridge") as NCNCallBridge;
    if IsDefined(s) { return s.ClearStale(); };
    return "NCNCallBridge not found";
}

public static func NCN_CallCardOpen(who: String) -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNCallBridge") as NCNCallBridge;
    if IsDefined(s) { return s.CardOpen(who); };
    return false;
}

public static func NCN_CallCardClose() -> Void {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNCallBridge") as NCNCallBridge;
    if IsDefined(s) { s.CardClose(); };
}

public static func NCN_CallCardArm(on: Bool) -> Void {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNCallBridge") as NCNCallBridge;
    if IsDefined(s) { s.CardArm(on); };
}

public static func NCN_CallTakeHangUp() -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNCallBridge") as NCNCallBridge;
    if IsDefined(s) { return s.TakeHangUp(); };
    return false;
}

public static func NCN_CallPeek() -> String {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNCallBridge") as NCNCallBridge;
    if IsDefined(s) { return s.Peek(); };
    return "mine=0;phase=0;player=0;contact=";
}

public static func NCN_CallAdopt() -> String {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNCallBridge") as NCNCallBridge;
    if IsDefined(s) { return s.Adopt(); };
    return "";
}

public static func NCN_CallState() -> String {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNCallBridge") as NCNCallBridge;
    if IsDefined(s) { return s.State(); };
    return "NCNCallBridge not found";
}
