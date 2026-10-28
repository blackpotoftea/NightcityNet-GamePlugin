// NCNPhotoMessage.reds — a real photograph inside an SMS bubble.
//
// WHAT THE GAME ALREADY DOES. A message bubble owns an inkImage (`m_image`,
// messengerRenderers.swift:89) and fills it from `message.GetImageID()` — a TweakDBID resolving to
// a BAKED asset. That is the whole vanilla path, and it cannot show a picture that did not exist
// when the game was cooked.
//
// READ THIS FIRST: THE SCREENSHOT STORE IS THE FEATURE. A photograph of an NPC, taken seconds
// earlier, reaches a bubble through `RequestGameScreenshotByHash` -- the same call vanilla paints
// V's apartment picture frames with. No bake, no restart, no archive: the PNG on disk IS the
// picture. Confirmed in-game 2026-08-15.
//
// THE HEADER HERE USED TO SAY THE OPPOSITE -- "the screenshot store REFUSES a file we wrote
// (accepted, then loaded nothing -- our folder, its folder, its own naming)". That was wrong, and
// it is worth knowing why, because it cost a week: the store serves files it has ENUMERATED, it
// enumerates only the GAME's screenshot folder, and the failing request named a file in the MOD's
// folder. It refuses UNKNOWN files, not foreign ones. errorCode -1 is what an unknown hash looks
// like -- and also what an empty path looks like, and what a file outside the folder looks like.
// One symptom, several causes, and we picked the most interesting. docs/design/npc-selfie.md 0.1.
//
// The BAKED route also lives here (`imageId` -> gamedataJournalIcon_Record -> atlas -> xbm, via
// NCN_MsgSetImageId at the bottom of this file). It is the right shape for a picture SHIPPED with
// the mod, which the player never took; it is the wrong shape for a selfie.
//
// WHAT THIS ADDS. The same widget, painted instead by
// `inkISystemRequestsHandler::RequestGameScreenshotByHash` — the call the apartment picture frames
// and the photo gallery use to draw REAL screenshots (frame.swift:136, frameSwitcher.swift:173).
// Its argument is `GetPathHash(path)` over a file in the player's photo folder, so a picture our
// own camera took becomes showable by being written there (native: vision/PhotoStore.cpp).
//
// WHERE THE HANDLER COMES FROM, after an evening of getting it wrong. `GetPathHash` and
// `RequestGameScreenshotByHash` live on `inkISystemRequestsHandler`, and the game declares
// `GetSystemRequestsHandler()` on **inkIGameController** (widgetController.swift:85) -- which this
// renderer is not. That sent me hooking four different game controllers to cache one, and all four
// fired ZERO times.
//
// CODEWARE ALREADY SOLVES IT: `GameInstance.GetSystemRequestsHandler()`
// (Codeware.Global.reds:42575) returns `new inkMenuScenario().GetSystemRequestsHandler()`, and the
// native reads a global rather than `this` -- so it works from anywhere, including here. Codeware
// is already a hard dependency of this file (the writable `imageId` is theirs).
//
// TWO SCREENS, ONE RENDERER. The quick phone and the fullscreen messenger both build their bubble
// lists from `MessangerItemRenderer` -- measured, not assumed: the renderer reported into this
// store from the small phone, with the fullscreen screen never opened. This mod's threads live on
// the small one.
//
// (`hudPhoneMessageController` is a different thing: the one-line preview toast, which sets text
// and owns no image. A photo in the PREVIEW is not possible; a photo in the small phone's opened
// THREAD is the same renderer as the fullscreen one, and is.)
//
// If launch shows a redscript compile error: check r6\logs\redscript_rCURRENT.log. This file can
// NO LONGER simply be deleted -- NCNMessenger.reds calls NcnSlotPath (defined here) from
// NCN_MsgResetSlots, so removing it breaks the messenger's compile too.

// The binding: journal entry -> the photo on disk. Keyed by `JournalManager.GetEntryHash`, which is
// what NCNMessenger.Send already uses to activate the message -- so the sender and the renderer
// name the same thing without inventing an id.
//
// NOT CO-SAVED HERE. Lua owns persistence (MessengerProbe's sidecar already co-saves the text per
// contact+slot); this is the runtime index, rebuilt by the same replay that puts the text back.
public class NCNPhotoStore extends ScriptableSystem {
    private let m_entries: array<Int32>;
    private let m_paths: array<String>;

    // (No cached handler. Codeware's GameInstance.GetSystemRequestsHandler() is reachable from
    // anywhere, so the renderer asks for one when it needs one -- see the paint below.)

    // WHAT HAPPENED LAST, in words, because nothing in this file logs. Every other reds file here
    // reports by returning a value to Lua and letting Lua write the line -- and the one question
    // this whole route exists to answer ("will the store paint a PNG we dropped?") is answered in
    // a renderer callback that no caller is waiting on. So it is recorded here and read back
    // through NCN_MsgPhotoStatus.
    private let m_note: String;

    // A RING, NOT A FIELD. One journal write re-renders the whole list, so a single send writes a
    // dozen notes over each other and the survivor is whichever bubble rendered last -- measured
    // 08-17: 15 sends, 13 paints, ZERO failure branches logged. 48 is about six sends' worth.
    private let m_notes: array<String>;

    public func Note(s: String) -> Void {
        this.m_note = s;
        ArrayPush(this.m_notes, s);
        while ArraySize(this.m_notes) > 48 { ArrayErase(this.m_notes, 0); };
    }
    public func LastNote() -> String { return this.m_note; }

    /// Everything since the last clear, oldest first. The `\n` is what the Lua side splits on.
    public func NotesAll() -> String {
        let out = "";
        let i = 0;
        while i < ArraySize(this.m_notes) {
            out += (i > 0 ? "\n" : "") + this.m_notes[i];
            i += 1;
        };
        return out;
    }

    public func ClearNotes() -> Void { ArrayClear(this.m_notes); }

    // WHICH HOOKS ACTUALLY FIRE. Four attempts at caching the handler have now failed, each
    // because I reasoned about which controller CAN fetch it instead of measuring which code RUNS
    // when a thread is looked at. This records the answer instead of arguing about it.
    private let m_hooks: String;

    public func Hook(name: String) -> Void {
        // First time only per name -- a per-frame hook would otherwise bury the rest.
        if !StrContains(this.m_hooks, name) {
            this.m_hooks += (Equals(this.m_hooks, "") ? "" : ",") + name;
        };
    }

    public func Hooks() -> String {
        return Equals(this.m_hooks, "") ? "none" : this.m_hooks;
    }

    // Which paint route the renderer takes. Defaults to the atlas, because it is the one measured
    // to be reachable; the screenshot route needs a handler no hook of ours has managed to catch.
    // OFF. The atlas route paints the LIVE lens target, which after a load holds nothing -- and it
    // runs INSTEAD of what vanilla just painted, so leaving it armed lets a disproved route
    // override the working one. The pool needs none of this; it is kept only because the route
    // itself is worth being able to switch back on while the fmt-28 question is open.
    private let m_useAtlas: Bool = false;

    public func UseAtlas() -> Bool { return this.m_useAtlas; }
    public func SetUseAtlas(on: Bool) -> Void { this.m_useAtlas = on; }

    // THE BUBBLE PAINTS HOT. Measured 08-15 against the PNG on disk: the same file comes out of
    // the widget at ~4x the LINEAR value and 7% of it clipped to pure white, while the disk file
    // clips nothing. srgb_encode(4 * srgb_decode(px)) predicts the bubble to within a few levels
    // at every percentile, so it is a gain of two stops, not a gamma or a tonemap fault.
    //
    // AND THE CORRECTION IS NOT MADE HERE ANY MORE. It belongs to the one pipeline that turns a
    // captured frame into an image -- exposure, curve, and a per-destination trim in stops
    // (native/src/vision/Look.h, the `photo EV` field in the Vision panel). A brightness tint on
    // the widget was a SECOND grade in a third file, and the first thing it produced was a
    // photograph nobody could explain the darkness of.
    //
    // 1.0 = paint the picture as it was written. The knob stays because it is the only lever on
    // this side of the boundary if the surface itself ever changes -- and because it is what
    // proves which side a brightness problem is on: dim the tint, and if nothing changes, the
    // capture is what is wrong.
    private let m_tint: Float = 1.00;

    public func Tint() -> Float { return this.m_tint; }
    public func SetTint(v: Float) -> Void { this.m_tint = v; }

    // DID WE EVER ACTUALLY TINT A WIDGET. The restore on a recycled bubble is only owed if we took
    // its colour in the first place, and at the shipping 1.0 we never do -- so without this the
    // "restore" writes white over every vanilla message bubble in the game to undo something that
    // never happened. Latches on, deliberately: once a photo bubble has been dimmed this session,
    // every later recycle of any bubble may be carrying that dim.
    private let m_tinted: Bool = false;

    public func Tinted() -> Bool { return this.m_tinted; }
    public func MarkTinted() -> Void { this.m_tinted = true; }

    // The path of the outstanding screenshot request, so a callback arriving on a recycled bubble
    // can tell "mine" from "somebody else's list item, rebound since".
    private let m_requested: String;

    public func Requested(p: String) -> Void { this.m_requested = p; }
    public func LastRequested() -> String { return this.m_requested; }

    // Once per session: RequestGameScreenshotsForLoad is a disk scan, not a getter.
    private let m_enumerated: Bool;

    public func Enumerated() -> Bool { return this.m_enumerated; }
    public func SetEnumerated(on: Bool) -> Void { this.m_enumerated = on; }

    // -----------------------------------------------------------------------------------------
    // THE LIST ITSELF. Every conclusion this file has drawn about the screenshot store was drawn
    // WITHOUT EVER READING WHAT THE STORE HOLDS -- so "our file was refused", "our hash was wrong"
    // and "it never re-scanned" were indistinguishable, and the one we picked ("refused") became a
    // documented impossibility that shaped everything downstream.
    //
    // TWO FAULTS IN THE MEASUREMENT BEHIND THAT, both readable in the game's own scripts:
    //
    //  1. WE INVENTED THE HASH. GetPathHash appears EXACTLY ONCE in the whole decompile
    //     (frameSwitcher.swift:171) and its argument is `data.Path` -- a string the STORE produced
    //     during enumeration. GameScreenshotInfo carries `pathHash` directly (orphans.swift:45391)
    //     and every other call site passes that. Hashing a path we composed yields a number the
    //     store may never have heard of if its own string differs in case, separator, or
    //     absolute-vs-relative. RequestGameScreenshotByHash returning true only means "queued";
    //     errorCode -1 afterwards is exactly what an unknown hash looks like.
    //  2. WE DID NOT WAIT. The scan is ASYNC -- vanilla issues it from inside a prior completion
    //     callback and waits for OnScreenshotsForLoadReady (gallery.swift:445,466) before asking
    //     for anything. Our retest called RequestGameScreenshotsForLoad() and GetPathHash three
    //     lines later, same frame, so "asking it to re-scan changed nothing" measured nothing.
    //
    // This listener is the denominator. Registered lazily -- the handler is reachable from
    // anywhere via Codeware, so there is no init order to get wrong.
    // THE STRINGS, NOT THE STRUCTS. Storing array<GameScreenshotInfo> read back correctly for a few
    // seconds and then handed out EMPTY paths -- the dump printed four real filenames at 18:19:43
    // and a bind thirty seconds later got "". A native struct's String does not stay ours once the
    // callback's array goes away, so the bind requested an empty path and the store answered
    // errorCode -1: the same symptom that got read as "the store refuses our files", produced this
    // time by our own dangling copy. Copy the fields out while they are still valid.
    private let m_shotPaths: array<String>;
    private let m_shotHashes: array<Int32>;
    private let m_shotsReady: Bool;
    private let m_listening: Bool;

    public func StartListening() -> Void {
        if this.m_listening { return; };
        let h = GameInstance.GetSystemRequestsHandler();
        if !IsDefined(h) { return; };
        h.RegisterToCallback(n"OnScreenshotsForLoadReady", this, n"OnNcnShotsReady");
        this.m_listening = true;
    }

    // ...AND LET GO ON THE WAY OUT. RegisterToCallback takes a STRONG ref on a process-global
    // handler, so nothing about ending a session removes it and every world load leaves another
    // store alive on the callback list. THE COST IS NOT MEMORY: a leaked store still answers the
    // next enumeration and binds against the NEW save's journal, and ForgetAll below can only reach
    // the live one. Vanilla pairs its own the same way (gallery.swift:91 / :126).
    private func OnDetach() -> Void {
        if !this.m_listening { return; };
        let h = GameInstance.GetSystemRequestsHandler();
        if IsDefined(h) {
            h.UnregisterFromCallback(n"OnScreenshotsForLoadReady", this, n"OnNcnShotsReady");
        };
        this.m_listening = false;
        this.m_bindWaiting = false;   // nothing parked survives the world it was parked in
    }

    protected cb func OnNcnShotsReady(screenshotinfos: array<GameScreenshotInfo>) -> Bool {
        // AN EMPTY DELIVERY DOES NOT ERASE A GOOD LIST. Four independent things can now start a
        // scan -- the renderer's own gate, the dump button, BindPhotoScanned, and the vanilla
        // gallery -- and one arriving empty (issued while a PNG was still being written, say)
        // would otherwise clear a list that was right. That is also a live rival explanation for
        // the empty paths that cost a test cycle: the diagnosis was "the struct's String did not
        // survive", but "a second enumeration overwrote it" fits the same evidence and copying the
        // strings out does not fix it. This does, and says so when it fires.
        if ArraySize(screenshotinfos) == 0 && ArraySize(this.m_shotPaths) > 0 {
            this.Note("empty enumeration ignored -- kept "
                      + IntToString(ArraySize(this.m_shotPaths)) + " from the previous scan");
            return true;
        };
        ArrayClear(this.m_shotPaths);
        ArrayClear(this.m_shotHashes);
        let i = 0;
        while i < ArraySize(screenshotinfos) {
            ArrayPush(this.m_shotPaths, screenshotinfos[i].path);
            ArrayPush(this.m_shotHashes, Cast<Int32>(screenshotinfos[i].pathHash));
            i += 1;
        };
        this.m_shotsReady = true;
        this.Note("enumeration ready: " + IntToString(ArraySize(this.m_shotPaths)) + " screenshot(s)");

        // THE PARKED BIND, now that the index includes whatever was just written. Reported either
        // way: "the scan finished and our file still is not in it" is the answer that would send us
        // back to the dtex route, and it must not look like silence.
        if this.m_bindWaiting {
            this.m_bindWaiting = false;
            let seen = false;
            let i = 0;
            while i < ArraySize(this.m_shotPaths) {
                if Equals(this.m_shotPaths[i], this.m_bindPath) { seen = true; };
                i += 1;
            };
            // THE SEND ITSELF WAS PARKED. Nothing is in the journal yet, so the photo can be bound
            // while the entry is still Inactive -- which is the whole fix (NCNMessenger
            // .SendWithPhoto). Nothing below this branch is needed in that case: there is no
            // already-rendered bubble to repaint.
            if NotEquals(this.m_bindText, "") {
                let msgr = GameInstance.GetScriptableSystemsContainer(GetGameInstance())
                               .Get(n"NCNMessengerProbe") as NCNMessengerProbe;
                let sent = -1;
                if IsDefined(msgr) {
                    sent = msgr.SendWithPhoto(this.m_bindContact, this.m_bindText, false, "",
                                              this.m_bindPath);
                };
                // The slot exists only now; Lua co-saves the row from this (sms-door.md §4).
                if sent >= 0 {
                    ArrayPush(this.m_landed, this.m_bindContact + "\t" + IntToString(sent) + "\t"
                              + this.m_bindPath + "\t" + this.m_bindText);
                };
                this.m_bindText = "";
                this.Note(sent >= 0
                    ? ("sent slot " + IntToString(sent) + " with the photo bound BEFORE activation"
                       + (seen ? " (in the index)" : " (NOT in the index -- the store did not pick "
                       + "up a file written this session)"))
                    : "the parked send FAILED -- no free slot, or no messenger");
                return true;
            };
            if NCN_MsgBindPhoto(this.m_bindContact, this.m_bindSlot, this.m_bindPath) {
                // AND RE-NOTIFY, or a thread that is ALREADY OPEN never shows the picture.
                //
                // Send ends in ChangeEntryStateByHash(Active, Notify) (NCNMessenger.reds:524), so
                // the bubble renders AT SEND TIME -- when nothing is bound yet, which takes the
                // renderNoBind branch and leaves vanilla's hidden widget hidden. The bind lands
                // ~100ms later and changes no state, so nothing asks the renderer to run again.
                // Closed thread: opening it renders fresh and the photo is there. Open thread: the
                // text arrives and the picture never does, for that bubble, permanently.
                //
                // HERE AND NOT IN NCN_MsgBindPhoto. The load replay calls that one once per
                // message, and a notify per message per load is the thing MessengerProbe's replay
                // comment refuses on purpose. This fires once, for a message just sent, which is
                // already Active -- so the state write is a no-op and only the re-render matters.
                let jm = GameInstance.GetJournalManager(GetGameInstance());
                if IsDefined(jm) {
                    let m = jm.GetEntryByString(NcnSlotPath(this.m_bindContact, this.m_bindSlot),
                                                "gameJournalPhoneMessage") as JournalPhoneMessage;
                    if IsDefined(m) {
                        jm.ChangeEntryStateByHash(Cast<Uint32>(jm.GetEntryHash(m)),
                                                  gameJournalEntryState.Active,
                                                  JournalNotifyOption.Notify);
                    };
                };
                this.Note("bound after scan" + (seen ? " (in the index)" : " (NOT in the index -- "
                          + "the store did not pick up a file written this session)"));
            } else {
                this.Note("bind after scan FAILED for " + this.m_bindPath);
            };
        };
    }

    // A BIND WAITING FOR THE SCAN. A photo taken a moment ago is not in the store's index yet, and
    // its hash resolves to nothing until the folder is re-enumerated -- so the bind cannot happen
    // when Lua asks for it. It is parked here, the scan is kicked off, and the callback below
    // finishes the job. One slot deep on purpose: a second selfie before the first has landed
    // replaces it, which is the right answer for the only caller (a person pressing a button).
    private let m_bindContact: String;
    private let m_bindPath: String;
    private let m_bindSlot: Int32;
    private let m_bindWaiting: Bool;
    /// Non-empty = the message has not been sent yet and this is its text. See SendWhenScanned.
    private let m_bindText: String;
    /// Parked sends that landed: "contactId\tslot\tpath\ttext", oldest first. Text last, so a tab in it is harmless.
    private let m_landed: array<String>;

    public func TakeLanded() -> String {
        if ArraySize(this.m_landed) == 0 { return ""; };
        let row = this.m_landed[0];
        ArrayErase(this.m_landed, 0);
        return row;
    }

    public func BindWhenScanned(contactId: String, slot: Int32, path: String) -> Void {
        this.m_bindContact = contactId;
        this.m_bindSlot = slot;
        this.m_bindPath = path;
        this.m_bindText = "";          // an existing message: bind only, do not send one
        this.m_bindWaiting = true;
    }

    /// PARK THE WHOLE SEND, not just the bind -- the fix for a picture that never arrives on an
    /// open thread. Nothing is written to the journal until the scan says the file is indexed;
    /// then the message is sent with the photograph bound BEFORE it goes Active, so the first
    /// render already has it (NCNMessenger.SendWithPhoto documents why that order is the fix).
    public func SendWhenScanned(contactId: String, text: String, path: String) -> Void {
        this.m_bindContact = contactId;
        this.m_bindSlot = -1;
        this.m_bindPath = path;
        this.m_bindText = text;
        this.m_bindWaiting = true;
    }

    public func ShotsReady() -> Bool { return this.m_shotsReady; }
    public func ShotCount() -> Int32 { return ArraySize(this.m_shotPaths); }
    public func ShotPath(i: Int32) -> String { return this.m_shotPaths[i]; }
    public func ShotHash(i: Int32) -> Int32 { return this.m_shotHashes[i]; }

    public final static func Get(gi: GameInstance) -> ref<NCNPhotoStore> {
        return GameInstance.GetScriptableSystemsContainer(gi).Get(n"NCNPhotoStore") as NCNPhotoStore;
    }

    // REPLACE, never append twice: a slot is reused when a thread wraps, and two paths for one
    // entry would paint whichever the search happened to reach first.
    public func Bind(entryHash: Int32, path: String) -> Void {
        let i = 0;
        while i < ArraySize(this.m_entries) {
            if this.m_entries[i] == entryHash {
                this.m_paths[i] = path;
                return;
            }
            i += 1;
        }
        ArrayPush(this.m_entries, entryHash);
        ArrayPush(this.m_paths, path);
    }

    public func PathFor(entryHash: Int32) -> String {
        let i = 0;
        while i < ArraySize(this.m_entries) {
            if this.m_entries[i] == entryHash { return this.m_paths[i]; };
            i += 1;
        }
        return "";
    }

    // EVERY binding, dropped. This table is a pure runtime index keyed on a slot's entry hash --
    // and an entry hash comes from the slot's PATH, so it is the same number in every save. Load a
    // second save and a binding the first one made still points its photo at that slot, painting a
    // picture on a message that never had one. Lua clears the lot at load and re-binds from the
    // co-save, which is the same shape as the journal reset one floor up (phone-messages.md 15).
    public func ForgetAll() -> Void {
        ArrayClear(this.m_entries);
        ArrayClear(this.m_paths);
        // AND THE PARKED BIND. Without this: press the button, load a different save before the
        // scan lands, and the callback binds save A's contact + slot + photograph onto save B --
        // straight past the drop that just ran, because it was queued before it.
        this.m_bindWaiting = false;
    }

    public func Forget(entryHash: Int32) -> Void {
        let i = 0;
        while i < ArraySize(this.m_entries) {
            if this.m_entries[i] == entryHash {
                ArrayErase(this.m_entries, i);
                ArrayErase(this.m_paths, i);
                return;
            }
            i += 1;
        }
    }

    public func Clear() -> Void {
        ArrayClear(this.m_entries);
        ArrayClear(this.m_paths);
    }

    public func Count() -> Int32 { return ArraySize(this.m_entries); }
}

// The paint. AFTER vanilla, deliberately: its own branch has already hidden the image (:118) or
// filled it from a baked imageId, and ours is the case it has no way to express.
// PER-BUBBLE STATE, because the async load has no other way to know whose it is. A list item is
// RECYCLED on every journal write, so "this renderer" and "the message it showed when it asked for
// a picture" are two facts, and the gap between them is where a photo lands on a stranger's bubble.
// 0 = nothing outstanding; a hash that collides with 0 costs one dropped paint, which the trace names.
@addField(MessangerItemRenderer)
public let m_ncnShowing: Int32;      // the entry this bubble is displaying right now

@addField(MessangerItemRenderer)
public let m_ncnAwaiting: Int32;     // the entry we asked the store for, if any

@wrapMethod(MessangerItemRenderer)
protected func OnJournalEntryUpdated(entry: wref<JournalEntry>, extraData: ref<IScriptable>) -> Void {
    wrappedMethod(entry, extraData);

    let message = entry as JournalPhoneMessage;
    if !IsDefined(message) { return; };

    let gi = GetGameInstance();
    let store = NCNPhotoStore.Get(gi);
    if !IsDefined(store) { return; };

    let jm = GameInstance.GetJournalManager(gi);
    if !IsDefined(jm) { return; };

    store.Hook("render");
    // THE ONLY BUBBLE IDENTITY THERE IS, so every line below carries it -- a whole-list re-render
    // is otherwise a dozen indistinguishable lines.
    let eh = jm.GetEntryHash(message);
    // Recorded on every rebind, bound or NOT: it is what lets the async load below tell "still
    // mine" from "I was handed another message while the disk was busy" (OnNcnPhotoLoaded).
    this.m_ncnShowing = eh;
    let who = "#" + IntToString(eh);
    let path = store.PathFor(eh);
    if Equals(path, "") {
        // Not ours, or the binding is gone. Distinguished from "no photo bound anywhere", because
        // a renderer that runs and finds nothing is a different fault from one that never runs.
        store.Hook("renderNoBind");
        store.Note("render " + who + " -> NO BIND");
        // AND GIVE THE WIDGET ITS COLOUR BACK -- but only if we ever took it. List items are
        // recycled, so an item we dimmed for a photo is one vanilla later fills with a baked icon,
        // which would then paint dark. ONLY IF WE EVER TINTED ONE, though: unconditional, this
        // stamps white onto every message bubble in every thread of every save, including ones
        // that have never seen a photo -- writing a value nobody has measured over whatever the
        // .inkwidget authored, for no benefit at all in the shipping configuration.
        if store.Tinted() {
            inkWidgetRef.SetTintColor(this.m_image, new HDRColor(1.00, 1.00, 1.00, 1.00));
        };
        return;
    };
    store.Hook("renderBound");
    store.Note("render " + who + " -> bound " + path);

    // inkWidgetRef.Get + cast, NOT inkImageRef.Get -- the latter appears nowhere in the game's own
    // scripts. An inkImageRef IS an inkWidgetRef (vanilla passes m_image straight to
    // inkWidgetRef.SetVisible two lines above this in the original), so this is its accessor too.
    let img = inkWidgetRef.Get(this.m_image) as inkImage;
    if !IsDefined(img) { return; };

    // GetPathHash is a pure string hash, so it answers for any path -- including one the store has
    // never indexed. RequestGameScreenshotByHash returning FALSE is the honest signal that the file
    // is not one it will load, and it is the single fact this whole route rests on.
    // THE ATLAS PAINT, which needs NO handler and no store at all -- the same two calls this mod
    // already uses to put the lens on screen for a holo call (NCNHoloView.reds:152-158), on the
    // same kind of widget. The camera renders into ncn_vision_rt.dtex, ncn_vision_atlas wraps it,
    // and an inkImage pointed at that atlas shows what the lens last held.
    //
    // WHY THIS IS FIRST NOW. Four attempts at caching inkISystemRequestsHandler from four
    // different controllers all failed to fire, measured through the hook trail -- while this
    // renderer hook fired every time. A route that depends on nothing but the widget in front of
    // us is worth more than a better theory about which controller to hook.
    //
    // ITS LIMIT, stated plainly: ONE render target. Every photo message paints whatever the lens
    // holds NOW, so a thread with two pictures shows the newer one twice, and after a reload it
    // holds nothing until a camera runs again. That is a real constraint on the feature, not a bug
    // to be found later -- the per-message version needs the screenshot store below.
    if store.UseAtlas() {
        img.SetAtlasResource(ResRef.FromString("ncn\\vision\\ncn_vision_atlas.inkatlas"));
        if img.SetTexturePart(n"whole") {
            inkWidgetRef.SetVisible(this.m_image, true);
            store.Note("PAINTED from the live lens atlas");
        } else {
            inkWidgetRef.SetVisible(this.m_image, false);
            store.Note("atlas part 'whole' missing -- is ncn_vision.archive mounted?");
        };
        return;
    };

    // NO HOOK, NO CACHE. Codeware adds a static accessor
    // (Codeware.Global.reds:42575 -> `new inkMenuScenario().GetSystemRequestsHandler()`), and the
    // native reads a global rather than `this` -- so the handler is reachable from anywhere,
    // including a logic controller like this one.
    //
    // This replaced FOUR @wrapMethod hooks that between them fired zero times in game. Every one
    // was chosen by reading which controller COULD fetch the handler; none by checking which code
    // runs when a thread is opened. Codeware was already a hard dependency of this file (the
    // writable `imageId` below is theirs), so the accessor cost nothing but the asking.
    let handler = GameInstance.GetSystemRequestsHandler();
    if !IsDefined(handler) {
        store.Note("Codeware's GetSystemRequestsHandler returned nothing");
        return;
    };
    // ASK IT TO LOOK AT THE DISK FIRST. Measured 08-15: a request for a file we wrote is ACCEPTED
    // and then loads nothing (errorCode -1) -- the store answers from a set it ENUMERATED, and
    // vanilla always enumerates before it hashes (gallery.swift:91,445 -> frameSwitcher.swift:171).
    // Whether this re-scans at runtime is the open question; it is one call to find out.
    if !store.Enumerated() {
        handler.RequestGameScreenshotsForLoad();
        store.SetEnumerated(true);
    };
    let hash = handler.GetPathHash(path);
    if handler.RequestGameScreenshotByHash(hash, img, this, n"OnNcnPhotoLoaded") {
        inkWidgetRef.SetVisible(this.m_image, true);
        store.Requested(path);
        this.m_ncnAwaiting = eh;   // the bubble this load belongs to; checked when it lands
        store.Note("  " + who + " requested, waiting on the load");
    } else {
        store.Requested("");
        store.Note("  " + who + " REFUSED at request -- the store will not load " + path);
    };
}

// THE ONE CONTROLLER THAT CAN FETCH THE HANDLER, hooked at a method that actually intercepts.
//
// NOT OnInitialize. That is a `cb func` -- an engine callback bound by name -- and wrapping one
// does not intercept: NCNMessengerUI.reds records the same finding against
// OnPlayerReplyActivated, and this file rediscovered it the expensive way. Measured 08-14: the
// bubble renderer ran and reported "no handler cached", because the wrap on OnInitialize never
// fired at all.
//
// PopulateData is a plain `private final func` -- the same shape as ActivateReply, which this mod
// already wraps successfully -- and it runs when the messenger fills its list, which is before any
// bubble in that list can render. Re-cached on every open, so a stale handler cannot outlive its
// screen.
// FOUR HANDLER-CACHING HOOKS USED TO LIVE HERE, and their epitaph is the useful part: between them
// they fired ZERO times in game, and the hook trail is what proved it rather than another round of
// reading. Two were simply off the path (the fullscreen messenger is never opened; RefreshSmsMessager
// is gated behind `m_messagesPanelSpawned` at newHudPhoneGameController.swift:1211, so a first open
// takes the GotoSmsMessenger branch instead). Codeware's static accessor made all of them moot.
//
// The lesson, since it cost a whole evening: I kept asking which controller COULD reach the handler
// and never which code RUNS when a thread is opened. The instrument answered in one line.

// The request is asynchronous, and TRUE only means it was accepted -- the load can still fail.
// The signature is the game's own (frame.swift:180, frameSwitcher.swift:537): a zero size is how
// vanilla itself detects a screenshot that did not load, which is exactly the case we are unsure
// about here -- a PNG we dropped into the folder rather than one photo mode wrote.
// AND IT CAN LAND ON THE WRONG BUBBLE. A list item is RECYCLED -- MessengerDialogViewController
// rebuilds the whole list on every journal write (messengerDialogView.swift:139-140) -- so by the
// time an async load returns, `this` may have been rebound to a plain text message. Vanilla passes
// its game CONTROLLER as the listener for exactly this reason; a renderer is the shakier choice we
// are stuck with, so it re-checks that it still owns a photo before touching its image.
@addMethod(MessangerItemRenderer)
protected cb func OnNcnPhotoLoaded(screenshotSize: Vector2, errorCode: Int32) -> Bool {
    let store = NCNPhotoStore.Get(GetGameInstance());
    if !IsDefined(store) { return true; };
    // OWNERSHIP, PER BUBBLE -- and the store-wide version this replaces was DEAD CODE: it read
    // `LastRequested() != ""`, which is only ever cleared on a REFUSED request, so after the first
    // accepted one it passed for every callback on every list item forever.
    //
    // The callback carries no entry (it is the game's own, frame.swift:180), so the only identity
    // available is: what did THIS renderer ask for, against what is it showing NOW. A list rebuild
    // moves m_ncnShowing; if the load lands after that, the picture belongs to a message this widget
    // no longer displays -- and painting it would put a photograph on a stranger's text bubble.
    if this.m_ncnAwaiting == 0 || this.m_ncnAwaiting != this.m_ncnShowing {
        store.Note("  a load arrived for #" + IntToString(this.m_ncnAwaiting)
                   + " but this bubble now shows #" + IntToString(this.m_ncnShowing)
                   + " -- DROPPED (recycled)");
        return true;
    };
    if screenshotSize.X == 0.00 || screenshotSize.Y == 0.00 {
        inkWidgetRef.SetVisible(this.m_image, false);
        store.Note("  ACCEPTED then loaded NOTHING (errorCode " + IntToString(errorCode)
                   + ") -- a foreign PNG is not a photo the store will paint");
        return true;
    };
    inkWidgetRef.SetVisible(this.m_image, true);

    // THE WIDGET'S BRIGHTNESS, AND IT CORRECTS NOTHING BY DEFAULT. This surface does paint a
    // photograph about two stops hot, but that is taken off where the picture is MADE -- one
    // pipeline, exposure -> curve -> encode plus a destination trim (native/src/vision/Look.h,
    // `photo EV`). A second correction here would grade the same frame twice, which is what the
    // field comment on m_tint is about.
    //
    // AT 1.0 NOTHING IS WRITTEN AT ALL. inkWidgetRef.SetTintColor on a vanilla-authored widget is
    // a change to a property nobody has measured, and in the shipping configuration there is no
    // reason to make it. The knob still works: dial it, and this starts writing -- and the store
    // remembers that it did, so the restore below has something to restore.
    let tint = store.Tint();
    // Two comparisons rather than AbsF: it is a native this codebase has never called, and a
    // redscript compile error takes every file in the mod down with it, not just this one.
    if tint < 0.999 || tint > 1.001 {
        inkWidgetRef.SetTintColor(this.m_image, new HDRColor(tint, tint, tint, 1.00));
        store.MarkTinted();
    };

    // AND NOW THE ASPECT, which is the half vanilla does and we did not. A loaded screenshot is a
    // DYNAMIC texture with no atlas part to give it a shape, so the widget stretches it to whatever
    // box it has -- our 1017x573 photo came out square. Vanilla's own frame does exactly this two
    // lines after its load lands (frameSwitcher.swift:553-554): derive the UV from the widget size
    // and the size the store reports, then push it.
    //
    // GetFilledUV is public static (frameSwitcher.swift:561) so it is ours to call -- no copy of
    // the arithmetic, and it stays right if CDPR changes it. It FILLS: the picture covers the box
    // and the overflowing axis is cropped evenly, rather than letterboxed. That is what the frames
    // in V's apartment do with the same photographs.
    // A ZERO WIDGET SIZE PRODUCES NaN, NOT A WRONG CROP. GetSize returns the AUTHORED size, which
    // need not be the laid-out box, and vanilla passes its canvas rather than the image itself
    // (frameSwitcher.swift:553). At (0,0) GetFilledUV divides 0/0, takes the else branch with
    // scale 0, and every edge comes out NaN -- the picture vanishes or renders as garbage, which
    // looks like a broken route rather than a missing number. Skip the UV instead: a stretched
    // photo is wrong but legible, and the log says which happened.
    let box = inkWidgetRef.GetSize(this.m_image);
    let shaped = box.X > 0.00 && box.Y > 0.00;
    let uv: RectF;
    if shaped {
        uv = GetFilledUV(box, screenshotSize);
        inkImageRef.SetDynamicTextureUV(this.m_image, uv);
    };

    if IsDefined(store) {
        // THE WIDGET BOX IS IN THE LINE, because a wrong-shaped picture has two possible causes
        // and they need different fixes: a UV we computed badly, or a widget whose authored size
        // is not the box it is drawn in. Printing both settles it without another round trip.
        store.Note("PAINTED " + FloatToString(screenshotSize.X) + "x"
                   + FloatToString(screenshotSize.Y)
                   + "  tint=" + FloatToString(tint)
                   + "  box=" + FloatToString(box.X) + "x" + FloatToString(box.Y)
                   + (shaped
                      ? ("  uv=" + FloatToString(uv.Left) + "," + FloatToString(uv.Top)
                         + " -> " + FloatToString(uv.Right) + "," + FloatToString(uv.Bottom))
                      : "  NO UV -- widget size is zero, the picture will be stretched"));
    };
    return true;
}

// ---------------------------------------------------------------------------------------------
// The Lua surface. Bind AFTER the message is sent -- NCN_MsgSend returns the slot, and the entry
// hash is taken from that slot's own journal entry, so the two cannot drift.
// ---------------------------------------------------------------------------------------------

// The slot path, REPLICATED rather than borrowed: NCNMessenger's own SlotPath/ConvPath/Pad3 are
// private to that class. Copying three lines is the smaller evil against reaching into another
// file's internals -- but it IS a copy, so if the pool layout ever changes, both move together.
// (`contacts/<id>/ncn_conv/ncn_msg_000`, NCNMessenger.reds.)
// `public static func`, like every other global in this codebase and in the game's own scripts --
// a bare top-level `func` appears nowhere in either, and this file has already paid twice for
// writing redscript that looked reasonable and was not.
public static func NcnSlotPath(contactId: String, slot: Int32) -> String {
    let pad: String;
    if slot < 10 {
        pad = "00" + IntToString(slot);
    } else {
        if slot < 100 { pad = "0" + IntToString(slot); } else { pad = IntToString(slot); };
    };
    return "contacts/" + contactId + "/ncn_conv/ncn_msg_" + pad;
}

public static func NCN_MsgBindPhoto(contactId: String, slot: Int32, path: String) -> Bool {
    let gi = GetGameInstance();
    let jm = GameInstance.GetJournalManager(gi);
    if !IsDefined(jm) { return false; };
    let m = jm.GetEntryByString(NcnSlotPath(contactId, slot), "gameJournalPhoneMessage")
            as JournalPhoneMessage;
    if !IsDefined(m) { return false; };
    let store = NCNPhotoStore.Get(gi);
    if !IsDefined(store) { return false; };
    store.Bind(jm.GetEntryHash(m), path);
    // STAMP THE NOTE AT BIND TIME. It is the last thing the renderer said, and it OUTLIVES the
    // shot -- so a watcher started for a new photo would read the previous one's "PAINTED ..." and
    // report a success that has not happened yet. Overwriting here makes the note this photo's.
    store.Note("bound, waiting for the thread to open");
    return true;
}

// THE ANSWER, in one string. The paint happens in a renderer callback nobody is waiting on, so
// this is how the outcome gets back to a person: press the button, open the thread, read this.
public static func NCN_MsgPhotoStatus() -> String {
    let store = NCNPhotoStore.Get(GetGameInstance());
    if !IsDefined(store) { return "no photo store"; };
    let n = store.LastNote();
    // The hook trail rides along: "which of my hooks ran" and "what happened at the paint" are the
    // two halves of every failure this has had, and reading them apart cost four rounds.
    return (Equals(n, "") ? "nothing painted yet" : n) + "   [hooks: " + store.Hooks() + "]";
}

/// EVERY line since the last clear, one per bubble per render, oldest first, `\n` separated --
/// NCN_MsgPhotoStatus reads one field and a re-render overwrites it a dozen times (see Note).
public static func NCN_MsgPhotoTrace() -> String {
    let store = NCNPhotoStore.Get(GetGameInstance());
    if !IsDefined(store) { return "no photo store"; };
    let all = store.NotesAll();
    return Equals(all, "") ? "nothing yet" : all;
}

/// Wipe the ring, so the next send's trace starts on a blank page.
public static func NCN_MsgPhotoTraceClear() -> Bool {
    let store = NCNPhotoStore.Get(GetGameInstance());
    if !IsDefined(store) { return false; };
    store.ClearNotes();
    return true;
}

// THE WIDGET'S BRIGHTNESS, BY HAND -- and it is a DIAGNOSTIC, not the correction. The bubble does
// paint ~2 stops hot, and that is taken off in the capture pipeline's `photo EV`
// (native/src/vision/Look.h); this knob exists to say which SIDE a brightness problem is on. Dim
// it: if the picture does not change, the capture is what is wrong.
//
// 1.0 (the shipping value) writes nothing at all. It lands on the NEXT paint -- reopen the thread
// after setting it. Returns what is now in force, or -1 if there is no store to set it on.
public static func NCN_MsgPhotoTint(v: Float) -> Float {
    let store = NCNPhotoStore.Get(GetGameInstance());
    if !IsDefined(store) { return -1.00; };
    // CLAMPED. A negative or absurd tint is a black or an even more blown bubble, and the value
    // arrives from a debug field.
    let t = v;
    if !(t > 0.00) { t = 0.01; };
    if t > 4.00 { t = 4.00; };
    store.SetTint(t);
    return t;
}

// FORGET ONE SLOT'S PHOTO. A cleared thread frees its slots back to the pool, and a slot's journal
// entry hash is derived from its unique PATH -- so it is the same hash after reuse. That stability
// is exactly what makes the load-time re-bind work, and exactly why a binding must be dropped when
// its message is: otherwise the next plain text message to land in that slot paints the old photo.
public static func NCN_MsgForgetPhoto(contactId: String, slot: Int32) -> Bool {
    let gi = GetGameInstance();
    let jm = GameInstance.GetJournalManager(gi);
    if !IsDefined(jm) { return false; };
    let m = jm.GetEntryByString(NcnSlotPath(contactId, slot), "gameJournalPhoneMessage")
            as JournalPhoneMessage;
    if !IsDefined(m) { return false; };
    let store = NCNPhotoStore.Get(gi);
    if !IsDefined(store) { return false; };
    store.Forget(jm.GetEntryHash(m));
    return true;
}

// ---------------------------------------------------------------------------------------------
// THE CONTROL EXPERIMENT: a BAKED image, through vanilla's own path.
//
// A blank bubble has two possible causes and they need separating -- our plumbing (handler, hash,
// binding, renderer wrap), or the photo store refusing a PNG we wrote. `imageId` needs none of
// ours: the renderer reads it straight off the message (messengerRenderers.swift:125-131). If a
// baked image appears, everything except the store is proven; if it does not, the dynamic route
// was never going to work and the fault is upstream of all of it.
// ---------------------------------------------------------------------------------------------

// Which vanilla messages carry an image, and what its id is. A KNOWN-GOOD id read off the game's
// own data -- guessing a TweakDBID is worthless here, because a wrong id and a broken bubble look
// exactly the same.
// GetContactDataArray / GetConversations / GetMessagesAndChoices -- the same three NCNMessenger
// already uses in-game. Not GetContacts/GetMessages, which I wrote from memory and which do not
// have those shapes (journalManager.swift:8,12).
public static func NCN_MsgFindImages(limit: Int32) -> String {
    let jm = GameInstance.GetJournalManager(GetGameInstance());
    if !IsDefined(jm) { return "no JournalManager"; };

    let out = "";
    let found = 0;
    let contacts = jm.GetContactDataArray(true, true);
    let i = 0;
    while i < ArraySize(contacts) && found < limit {
        let cd = contacts[i] as ContactData;
        if IsDefined(cd) && cd.messagesCount > 0 {
            let contact = jm.GetEntry(Cast<Uint32>(cd.hash));
            let convs: array<wref<JournalEntry>>;
            jm.GetConversations(contact, convs);
            let c = 0;
            while c < ArraySize(convs) && found < limit {
                let msgs: array<wref<JournalEntry>>;
                let choices: array<wref<JournalEntry>>;
                jm.GetMessagesAndChoices(convs[c], msgs, choices);
                let m = 0;
                while m < ArraySize(msgs) && found < limit {
                    let pm = msgs[m] as JournalPhoneMessage;
                    if IsDefined(pm) && TDBID.IsValid(pm.GetImageID()) {
                        out += cd.localizedName + ": " + TDBID.ToStringDEBUG(pm.GetImageID()) + "\n";
                        found += 1;
                    };
                    m += 1;
                };
                c += 1;
            };
        };
        i += 1;
    };
    return Equals(out, "") ? "no vanilla message in this save carries an image" : out;
}

// The first one, bare -- no contact name, no newline, nothing to parse. The caller wants a value
// to put straight into a field, and a pretty list is not that.
public static func NCN_MsgFirstImageId() -> String {
    let jm = GameInstance.GetJournalManager(GetGameInstance());
    if !IsDefined(jm) { return ""; };
    let contacts = jm.GetContactDataArray(true, true);
    let i = 0;
    while i < ArraySize(contacts) {
        let cd = contacts[i] as ContactData;
        if IsDefined(cd) && cd.messagesCount > 0 {
            let convs: array<wref<JournalEntry>>;
            jm.GetConversations(jm.GetEntry(Cast<Uint32>(cd.hash)), convs);
            let c = 0;
            while c < ArraySize(convs) {
                let msgs: array<wref<JournalEntry>>;
                let choices: array<wref<JournalEntry>>;
                jm.GetMessagesAndChoices(convs[c], msgs, choices);
                let m = 0;
                while m < ArraySize(msgs) {
                    let pm = msgs[m] as JournalPhoneMessage;
                    if IsDefined(pm) && TDBID.IsValid(pm.GetImageID()) {
                        return TDBID.ToStringDEBUG(pm.GetImageID());
                    };
                    m += 1;
                };
                c += 1;
            };
        };
        i += 1;
    };
    return "";
}

// Put a baked image on one of OUR slots -- the control. `tdbid` is a name like "UIIcon.SomeThing".
// Delegates to a method so the TDBID calls run with a `this` (NCN_MsgResetSlots says why).
public static func NCN_MsgSetImageId(contactId: String, slot: Int32, tdbid: String) -> Bool {
    let s = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNMessengerProbe") as NCNMessengerProbe;
    if IsDefined(s) { return s.SetImageId(contactId, slot, tdbid); };
    return false;
}

// Which paint route the renderer takes. The atlas shows the LIVE lens (and nothing when no camera
// is drawing); the screenshot route shows a FILE. Switching between them is how the two are told
// apart -- a blank bubble looks the same either way.
// WHAT THE STORE ACTUALLY HOLDS, and what hash it uses for each entry. Two presses:
//   1st -- registers the listener and issues the scan. The scan is async; nothing is ready yet.
//   2nd -- (a moment later) prints the list.
// `probe` is a path to compare: we print the store's own pathHash for a matching entry NEXT TO the
// GetPathHash we would have computed for that string. If those two differ, every "the store
// refuses our file" result this project recorded was a lookup miss and nothing more.
public static func NCN_MsgDumpScreenshots(probe: String) -> String {
    let store = NCNPhotoStore.Get(GetGameInstance());
    if !IsDefined(store) { return "no photo store"; };
    let h = GameInstance.GetSystemRequestsHandler();
    if !IsDefined(h) { return "no system requests handler"; };

    store.StartListening();
    if !store.ShotsReady() {
        h.RequestGameScreenshotsForLoad();
        return "scan requested (async) -- press again in a second to read the list";
    };

    let n = store.ShotCount();
    let out = "store holds " + IntToString(n) + " screenshot(s)";
    let i = 0;
    while i < n {
        let p = store.ShotPath(i);
        // BOTH HASHES, PER ENTRY, on the store's OWN path string. Comparing like with like: if
        // these disagree even for the game's own files then GetPathHash is simply not the function
        // that produced the lookup key, and no path we could have passed would ever have matched.
        // If they agree here but our file is absent from the list, the store never saw it -- a
        // different failure with a different fix.
        let mine = Cast<Int32>(h.GetPathHash(p));
        let theirs = store.ShotHash(i);
        let mark = (mine == theirs) ? "" : "   <== HASHES DISAGREE";
        if Equals(p, "") { mark += "   <== EMPTY PATH (the copy did not survive)"; };
        if !Equals(probe, "") && StrContains(p, probe) { mark += "   <== OURS"; };
        out += "\n[" + IntToString(i) + "] store=" + IntToString(theirs)
             + " GetPathHash=" + IntToString(mine) + "  " + p + mark;
        i += 1;
    };
    return out;
}

// Bind a bubble to entry `index` of the store's OWN list -- the decisive paint test.
//
// Every previous attempt asked the store for a path WE composed, and one of them was in the mod's
// own data folder, which the store does not enumerate at all. That is the whole of the "it refuses
// our files" finding: it refuses UNKNOWN files. Binding straight off the enumeration removes the
// last place a typo or a folder assumption can hide -- if this does not paint, the route is dead
// for a reason that has nothing to do with addressing.
public static func NCN_MsgBindShot(contactId: String, slot: Int32, index: Int32) -> String {
    let store = NCNPhotoStore.Get(GetGameInstance());
    if !IsDefined(store) { return "no photo store"; };
    if !store.ShotsReady() { return "no list yet -- press dump twice first"; };
    if index < 0 || index >= store.ShotCount() {
        return "index out of range (0.." + IntToString(store.ShotCount() - 1) + ")";
    };
    let p = store.ShotPath(index);
    // REFUSE AN EMPTY PATH rather than binding one. The first run of this test bound "" and the
    // store answered errorCode -1 -- indistinguishable from a rejected file unless the log happens
    // to show the trailing space. A probe that cannot tell those apart is worse than no probe.
    if Equals(p, "") { return "entry " + IntToString(index) + " has an EMPTY path -- nothing bound"; };
    if NCN_MsgBindPhoto(contactId, slot, p) { return "bound " + p; };
    return "bind FAILED for " + p;
}

// Drop every photo binding. Called at the top of a co-load, before anything is replayed.
public static func NCN_MsgForgetAllPhotos() -> Int32 {
    let store = NCNPhotoStore.Get(GetGameInstance());
    if !IsDefined(store) { return 0; };
    let n = store.Count();
    store.ForgetAll();
    return n;
}

// Bind a photo that was written MOMENTS AGO: re-enumerate first, bind when the scan lands.
//
// NCN_MsgBindPhoto alone is right for a file the store already knows (a reload replaying a save).
// It is wrong for a selfie just taken, because the hash of a path the index has never seen resolves
// to nothing -- the same miss that produced errorCode -1 for a year of this feature's life. The
// scan is async, so this returns immediately and the store's own ready callback does the binding.
public static func NCN_MsgBindPhotoScanned(contactId: String, slot: Int32, path: String) -> Bool {
    let store = NCNPhotoStore.Get(GetGameInstance());
    if !IsDefined(store) { return false; };
    let h = GameInstance.GetSystemRequestsHandler();
    if !IsDefined(h) { return false; };
    if Equals(path, "") { return false; };
    store.StartListening();
    store.BindWhenScanned(contactId, slot, path);
    store.Note("re-scanning for " + path);
    h.RequestGameScreenshotsForLoad();
    return true;
}

/// SEND A MESSAGE WITH A PHOTOGRAPH, correctly: nothing reaches the journal until the store has
/// indexed the file, and the picture is bound before the entry goes Active (SendWithPhoto says why).
///
/// Returns true if the send was PARKED. The slot is not known yet and the message appears ~1 s
/// later, when the enumeration lands -- read NCN_MsgPhotoTrace for the outcome.
public static func NCN_MsgSendPhotoWhenScanned(contactId: String, text: String,
                                               path: String) -> Bool {
    let store = NCNPhotoStore.Get(GetGameInstance());
    if !IsDefined(store) { return false; };
    let h = GameInstance.GetSystemRequestsHandler();
    if !IsDefined(h) { return false; };
    if Equals(path, "") { return false; };
    store.StartListening();
    store.SendWhenScanned(contactId, text, path);
    store.Note("parked a send for " + path + " -- waiting on the enumeration");
    h.RequestGameScreenshotsForLoad();
    return true;
}

// One landed parked send, "contactId\tslot\tpath\ttext", or "" when none is waiting.
public static func NCN_MsgTakePhotoLanded() -> String {
    let store = NCNPhotoStore.Get(GetGameInstance());
    if !IsDefined(store) { return ""; };
    return store.TakeLanded();
}

public static func NCN_MsgPhotoUseAtlas(on: Bool) -> Bool {
    let store = NCNPhotoStore.Get(GetGameInstance());
    if !IsDefined(store) { return false; };
    store.SetUseAtlas(on);
    store.Note(on ? "route: live lens atlas" : "route: screenshot store (a file on disk)");
    return true;
}

public static func NCN_MsgPhotoCount() -> Int32 {
    let store = NCNPhotoStore.Get(GetGameInstance());
    if !IsDefined(store) { return -1; };
    return store.Count();
}
