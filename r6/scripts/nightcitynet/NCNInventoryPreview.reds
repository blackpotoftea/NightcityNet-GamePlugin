// NCNInventoryPreview.reds — the NPC themself, in 3D, in the middle of the inventory screen's two tabs
// (docs/design/npc-inventory-preview.md §2). A preview puppet of their record in the menu's preview world, in the
// appearance their body wears now and in the screen's "cl:" rows as preview items: nothing reaches the body, V or
// the DLL's rows. The host and the panel are baked by tools/make_inv_preview.py; the hooks are NCNInventoryPage.reds.

import Codeware.UI.*

public class NCNInvPreview extends IScriptable {
    private let m_page: wref<NCNInvScreenPopup>;
    private let m_slot: wref<inkCanvas>;
    private let m_host: wref<inkWidget>;
    private let m_puppet: wref<gamePuppet>;
    private let m_npc: wref<ScriptedPuppet>;
    private let m_record: TweakDBID;
    private let m_female: Bool;
    private let m_look: CName;
    private let m_slots: array<TweakDBID>;   // what Dress put on or took off, so the next Dress starts clean
    private let m_on: Bool;
    private let m_ctrl: wref<inkPuppetPreviewGameController>;
    private let m_top: Float;    // the slot's corner and size on a 3840x2160 screen, for which body part the wheel is over
    private let m_left: Float;
    private let m_size: Float;
    private let m_zoom: Int32;   // 0 the whole body .. 2
    private let m_part: Int32;   // 0 head, 1 chest, 2 legs, 3 feet
    private let m_parent: wref<inkCompoundWidget>;
    private let m_heard: array<String>;   // which input reached the panel or the slot, each said once
    private let m_drag: Bool;             // the left button went down over the NPC: mouse x turns them until it is up

    public static func Layout() -> ResRef = r"nightcitynet\\gui\\ncn_inv_preview.inkwidget"

    // Off 2026-10-22 until a stale figure in V's own Inventory after it is understood: the body loop draws instead.
    public static func Enabled() -> Bool = false

    // `left`, `top`: where `parent` itself starts on a 3840x2160 screen.
    public static func Make(page: ref<NCNInvScreenPopup>, parent: wref<inkCompoundWidget>, left: Float, top: Float, x: Float, y: Float, size: Float) -> ref<NCNInvPreview> {
        let p = new NCNInvPreview();
        p.m_page = page;
        let slot = new inkCanvas();
        slot.SetName(n"PreviewSlot");
        slot.SetAnchor(inkEAnchor.TopLeft);
        slot.SetMargin(inkMargin(x, y, 0.0, 0.0));
        slot.SetSize(Vector2(size, size));
        slot.SetInteractive(true);
        slot.Reparent(parent);
        p.m_slot = slot;
        p.m_parent = parent;
        p.m_top = top + y;
        p.m_left = left + x;
        p.m_size = size;
        return p;
    }

    public func Record() -> TweakDBID { return this.m_record; }
    public func Female() -> Bool { return this.m_female; }
    public func Puppet() -> wref<gamePuppet> { return this.m_puppet; }
    public func Owns(puppet: wref<gamePuppet>) -> Bool { return this.m_on && IsDefined(puppet) && puppet == this.m_puppet; }

    // The host's controller makes the scene as it spawns (NCNInventoryPage.reds), so everything it reads is set first.
    public func Start(npc: wref<ScriptedPuppet>) -> Void {
        this.Stop();
        if !NCNInvPreview.Enabled() { return; };
        let reg = NCNInvPage.Reg();
        if !IsDefined(npc) { this.Say("preview: no body"); return; };
        if !IsDefined(reg) || !reg.HasScene() { this.Say("preview: the menu's inventory scene was not seen"); return; };
        this.m_npc = npc;
        this.m_record = npc.GetRecordID();
        this.m_female = Equals(npc.GetResolvedGenderName(), n"Female");
        this.m_look = npc.GetCurrentAppearanceName();
        this.m_on = true;
        reg.SetPreview(this);
        let w = this.m_page.GetGameController().SpawnFromExternal(this.m_slot, NCNInvPreview.Layout(), n"previewHost");
        if !IsDefined(w) { this.Say("preview: host did not spawn"); this.Stop(); return; };
        w.SetName(n"NCNPreviewHost");
        w.SetAnchor(inkEAnchor.Fill);
        this.m_host = w;
    }

    // The scene's puppet is back: only one of the record we asked for, put in their look, then the panel that draws it.
    public func Ready(host: ref<gameuiInGameMenuGameController>, puppet: ref<gamePuppet>) -> Void {
        if !this.m_on { return; };
        if !IsDefined(puppet) || NotEquals(puppet.GetRecordID(), this.m_record) {
            this.Say("preview: refused a puppet of " + TDBID.ToStringDEBUG(IsDefined(puppet) ? puppet.GetRecordID() : TDBID.None()));
            return;
        };
        this.m_puppet = puppet;
        if IsNameValid(this.m_look) && NotEquals(puppet.GetCurrentAppearanceName(), this.m_look) {
            puppet.PrefetchAppearanceChange(this.m_look);
            puppet.ScheduleAppearanceChange(this.m_look);
        };
        let panel = host.SpawnFromExternal(host.GetRootCompoundWidget(), NCNInvPreview.Layout(), n"previewPanel");
        if !IsDefined(panel) { this.Say("preview: panel did not spawn"); return; };
        panel.SetAnchor(inkEAnchor.Fill);
        panel.RegisterToCallback(n"OnRelative", this, n"OnWheel");
        // zoom and rotate did not answer (run 2026-10-22): which of these reach the panel, and which only our slot
        panel.RegisterToCallback(n"OnHoverOver", this, n"OnPanelHover");
        panel.RegisterToCallback(n"OnPress", this, n"OnPanelPress");
        this.m_slot.RegisterToCallback(n"OnHoverOver", this, n"OnSlotHover");
        this.m_slot.RegisterToCallback(n"OnRelative", this, n"OnSlotWheel");
        // the hub takes the wheel and the press before any widget hears them: the global stream, as the game's own rotate listens
        let gc = this.m_page.GetGameController();
        gc.RegisterToGlobalInputCallback(n"OnPostOnRelative", this, n"OnGlobalWheel");
        gc.RegisterToGlobalInputCallback(n"OnPostOnPress", this, n"OnGlobalPress");
        gc.RegisterToGlobalInputCallback(n"OnPreOnRelease", this, n"OnGlobalRelease");
        this.m_drag = false;
        ArrayClear(this.m_heard);
        this.m_zoom = 0;
        this.Disarm(puppet, "ready");
        this.QueueDisarm(0.5, "0.5s");
        this.QueueDisarm(2.0, "2s");
        let worn = this.Dress();
        this.Show(true);
        this.m_page.PreviewShown(true);
        this.Say("preview: " + NameToString(this.m_look) + ", " + IntToString(worn) + " pieces");
    }

    // The panel's camera bound to our puppet: dress again, the panel may have come up after the first Dress.
    public func Bound(ctrl: wref<inkPuppetPreviewGameController>) -> Void {
        this.m_ctrl = ctrl;
        this.Zoom();
        this.Disarm(this.m_puppet, "bound");
        this.Dress();
        this.Show(true);
    }

    // The wheel over the NPC: in toward the part under the cursor, out back to the whole body (as NCA Wardrobe+ does).
    protected cb func OnPanelHover(e: ref<inkPointerEvent>) -> Bool { this.Heard("panel hover"); return false; }
    protected cb func OnPanelPress(e: ref<inkPointerEvent>) -> Bool { this.Heard("panel press"); return false; }
    protected cb func OnSlotHover(e: ref<inkPointerEvent>) -> Bool { this.Heard("slot hover"); return false; }
    protected cb func OnSlotWheel(e: ref<inkPointerEvent>) -> Bool { this.Heard("slot wheel"); return false; }

    private func Heard(what: String) -> Void {
        if ArrayContains(this.m_heard, what) { return; };
        ArrayPush(this.m_heard, what);
        let reg = NCNInvPage.Reg();
        if IsDefined(reg) { reg.AddNote("heard " + what); };
    }

    // Live tries from CET, no restart: 1 the preview's slot drawn above the boards, 0 back under them.
    public func Front(on: Bool) -> Void {
        if !IsDefined(this.m_parent) || !IsDefined(this.m_slot) { return; };
        if on { this.m_slot.Reparent(this.m_parent); } else { this.m_slot.Reparent(this.m_parent, 1); };
    }

    protected cb func OnWheel(e: ref<inkPointerEvent>) -> Bool {
        this.Heard("panel wheel");
        return this.Wheel(e);
    }

    // Only over the NPC: the global stream carries every wheel on the screen, V's grid scrolling included.
    protected cb func OnGlobalWheel(e: ref<inkPointerEvent>) -> Bool {
        if this.m_drag && e.IsAction(n"mouse_x") { return this.Turn(e); };
        if !e.IsAction(n"mouse_wheel") { return false; };
        this.Heard("global wheel");
        if !this.Over(e) { return false; };
        this.Heard("global wheel over the NPC");
        return this.Wheel(e);
    }

    // A drag over the NPC turns them: the panel's own collider never heard the press under the boards (run 2026-10-22).
    protected cb func OnGlobalPress(e: ref<inkPointerEvent>) -> Bool {
        if !e.IsAction(n"mouse_left") || !IsDefined(this.m_ctrl) || !this.Over(e) { return false; };
        this.Heard("global press over the NPC");
        this.m_drag = true;
        this.Cursor(false);
        return false;
    }

    protected cb func OnGlobalRelease(e: ref<inkPointerEvent>) -> Bool {
        if !this.m_drag || !e.IsAction(n"mouse_left") { return false; };
        e.Consume();
        this.EndDrag();
        return false;
    }

    // Vanilla's numbers: the offset over 40 px, clamped to half or full speed, times 250.
    private func Turn(e: ref<inkPointerEvent>) -> Bool {
        if !IsDefined(this.m_ctrl) { return false; };
        let d = e.GetAxisData();
        let ratio = d > 0.0 ? ClampF(d / 40.0, 0.5, 1.0) : ClampF(d / 40.0, -1.0, -0.5);
        this.m_ctrl.Rotate(ratio * 250.0);
        return false;
    }

    private func EndDrag() -> Void {
        if !this.m_drag { return; };
        this.m_drag = false;
        this.Cursor(true);
    }

    private func Cursor(on: Bool) -> Void {
        if !IsDefined(this.m_ctrl) { return; };
        let evt = new inkMenuLayer_SetCursorVisibility();
        if on { evt.Init(true, new Vector2(0.50, 0.50)); } else { evt.Init(false); };
        this.m_ctrl.QueueEvent(evt);
    }

    private func Over(e: ref<inkPointerEvent>) -> Bool {
        let screen = ScreenHelper.GetScreenSize(GetGameInstance());
        if screen.X <= 0.0 || screen.Y <= 0.0 { return false; };
        let p = e.GetScreenSpacePosition();
        let x = p.X / screen.X * 3840.0 - this.m_left;
        let y = p.Y / screen.Y * 2160.0 - this.m_top;
        return x >= 0.0 && y >= 0.0 && x <= this.m_size && y <= this.m_size;
    }

    private func Wheel(e: ref<inkPointerEvent>) -> Bool {
        if !e.IsAction(n"mouse_wheel") { return false; };
        let d = e.GetAxisData();
        if d == 0.0 { return false; };
        let screen = ScreenHelper.GetScreenSize(GetGameInstance());
        if screen.Y <= 0.0 || this.m_size <= 0.0 { return false; };
        let at = (e.GetScreenSpacePosition().Y / screen.Y * 2160.0 - this.m_top) / this.m_size;
        let zoom = Max(0, Min(2, this.m_zoom + (d > 0.0 ? 1 : -1)));
        let part = this.m_part;
        if d > 0.0 { part = at < 0.28 ? 0 : at < 0.52 ? 1 : at < 0.74 ? 2 : 3; };
        if zoom == this.m_zoom && part == this.m_part { return true; };
        this.m_zoom = zoom;
        this.m_part = part;
        this.Zoom();
        return true;
    }

    private func Zoom() -> Void {
        if !IsDefined(this.m_ctrl) { return; };
        let area = InventoryPaperdollZoomArea.Default;
        if this.m_zoom > 0 {
            if this.m_part == 0 { area = this.m_zoom >= 2 ? InventoryPaperdollZoomArea.Face : InventoryPaperdollZoomArea.Head; };
            if this.m_part == 1 { area = this.m_zoom >= 2 ? InventoryPaperdollZoomArea.InnerChest : InventoryPaperdollZoomArea.OuterChest; };
            if this.m_part == 2 { area = InventoryPaperdollZoomArea.Legs; };
            if this.m_part == 3 { area = InventoryPaperdollZoomArea.Feet; };
        };
        let ev = new gameuiPuppetPreview_SetCameraSetupEvent();
        ev.setupIndex = Cast<Uint32>(EnumInt(area));
        this.m_ctrl.QueueEvent(ev);
    }

    // Every "cl:" row onto the preview: a filled slot gets its item, an empty one is emptied, as on the body.
    public func Dress() -> Int32 {
        let prev = this.m_puppet;
        let sys = NCNInvScreen.Sys(GetGameInstance());
        if !IsDefined(prev) || !IsDefined(sys) { return 0; };
        let ts = GameInstance.GetTransactionSystem(GetGameInstance());
        for s in this.m_slots { ts.RemoveItemFromSlot(prev, s, true); }
        ArrayClear(this.m_slots);
        let n: Int32 = 0;
        for row in sys.GetRows() {
            if StrBeginsWith(row.slot, "cl:") {
                let slot = TDBID.Create(StrRight(row.slot, StrLen(row.slot) - 3));
                ts.RemoveItemFromSlot(prev, slot, true);
                ArrayPush(this.m_slots, slot);
                if NotEquals(row.item, "") {
                    let item = this.ItemOf(row.item);
                    ts.GivePreviewItemByItemID(prev, item);
                    let pid = ts.CreatePreviewItemID(item);
                    if ts.AddItemToSlot(prev, slot, pid) || ts.AddItemToSlot(prev, slot, pid, true) { n += 1; };
                };
            };
        }
        return n;
    }

    // The record's gun comes with the puppet and hangs in the air with no hand pose to hold it: off every slot it may
    // take. What each pass saw goes to NCN_ReadInvPreview, since the gun survived the first try (run 2026-10-22).
    private func Disarm(prev: wref<gamePuppet>, pass: String) -> Void {
        if !IsDefined(prev) { return; };
        let ts = GameInstance.GetTransactionSystem(GetGameInstance());
        let note = pass + ": WR=" + NCNInvPreview.InSlot(ts, prev, t"AttachmentSlots.WeaponRight")
            + " WL=" + NCNInvPreview.InSlot(ts, prev, t"AttachmentSlots.WeaponLeft") + " items=";
        let items: array<wref<gameItemData>>;
        ts.GetItemList(prev, items);
        for d in items {
            let rec = TweakDBInterface.GetItemRecord(ItemID.GetTDBID(d.GetID()));
            let weapon = IsDefined(rec) && IsDefined(rec.ItemCategory()) && Equals(rec.ItemCategory().Type(), gamedataItemCategory.Weapon);
            note += TDBID.ToStringDEBUG(ItemID.GetTDBID(d.GetID())) + (weapon ? "(W) " : " ");
            if weapon {
                let slots: array<wref<AttachmentSlot_Record>>;
                rec.PlacementSlots(slots);
                for s in slots { if IsDefined(s) { ts.RemoveItemFromSlot(prev, s.GetID(), true); }; }
            };
        }
        note += "cleared=" + NCNInvPreview.ClearGuns(ts, prev);
        let reg = NCNInvPage.Reg();
        if IsDefined(reg) {
            reg.AddNote(note);
        };
    }

    private static func InSlot(ts: ref<TransactionSystem>, prev: wref<gamePuppet>, slot: TweakDBID) -> String {
        let obj = ts.GetItemInSlot(prev, slot);
        if !IsDefined(obj) { return "-"; };
        return TDBID.ToStringDEBUG(ItemID.GetTDBID(obj.GetItemID()));
    }

    // A later pass for a gun the loadout attaches after the puppet is handed over; not dilated, the menu pauses time.
    public func DisarmLater(pass: String) -> Void {
        if !this.m_on || !IsDefined(this.m_puppet) { return; };
        this.Disarm(this.m_puppet, pass);
    }

    private func QueueDisarm(delay: Float, pass: String) -> Void {
        let cb = new NCNInvPreviewDisarm();
        cb.preview = this;
        cb.pass = pass;
        GameInstance.GetDelaySystem(GetGameInstance()).DelayCallback(cb, delay, false);
    }

    // Their own instance when the body holds it, so the preview wears the same variant; else the record's.
    private func ItemOf(path: String) -> ItemID {
        let data = this.m_page.InstanceOnNpc(path);
        if IsDefined(data) { return data.GetID(); };
        return ItemID.FromTDBID(TDBID.Create(path));
    }

    // V's own inventory figure stands on the same spot: its parts off while theirs shows (NCNInvPageSystem.HideV).
    public func Show(on: Bool) -> Void {
        let reg = NCNInvPage.Reg();
        if !IsDefined(reg) { return; };
        if on { reg.HideV(); } else { reg.ShowV(); };
    }

    // Every slot a gun or its parts may hang in on a body: hands, holsters, the gun's own parts.
    public static func GunSlots() -> array<TweakDBID> {
        return [t"AttachmentSlots.WeaponRight", t"AttachmentSlots.WeaponLeft", t"AttachmentSlots.ItemSlotGenericMelee",
            t"AttachmentSlots.ItemSlotGenericRanged", t"AttachmentSlots.ItemSlotHammer", t"AttachmentSlots.ItemSlotHandgunLeft",
            t"AttachmentSlots.ItemSlotHandgunRight", t"AttachmentSlots.ItemSlotHandgunLeftJackie", t"AttachmentSlots.ItemSlotHandgunRightJackie",
            t"AttachmentSlots.ItemSlotKatana", t"AttachmentSlots.ItemSlotKnifeLeft", t"AttachmentSlots.ItemSlotKnifeRight",
            t"AttachmentSlots.ItemSlotSMG", t"AttachmentSlots.ItemSlotSniperRifle", t"AttachmentSlots.ItemSlotTechRifle",
            t"AttachmentSlots.Scope", t"AttachmentSlots.ScopeRail", t"AttachmentSlots.Magazine", t"AttachmentSlots.PowerModule",
            t"AttachmentSlots.Inspect", t"AttachmentSlots.Consumable", t"AttachmentSlots.RightArm"];
    }

    // What hangs in the gun slots, named, then taken off: the remnant survived the hand slots alone (run 2026-10-22).
    public static func ClearGuns(ts: ref<TransactionSystem>, puppet: wref<gamePuppet>) -> String {
        let out = "";
        for slot in NCNInvPreview.GunSlots() {
            let obj = ts.GetItemInSlot(puppet, slot);
            if IsDefined(obj) {
                out += TDBID.ToStringDEBUG(slot) + "=" + TDBID.ToStringDEBUG(ItemID.GetTDBID(obj.GetItemID()))
                    + (ts.RemoveItemFromSlot(puppet, slot, true) ? " " : "(kept) ");
            };
        }
        return out;
    }

    public func Stop() -> Void {
        if this.m_on {
            this.Show(false);
            let reg = NCNInvPage.Reg();
            if IsDefined(reg) { reg.NpcOff(this.m_puppet, this.m_slots); };
            if IsDefined(this.m_puppet) {
                this.EndDrag();
                let gc = this.m_page.GetGameController();
                gc.UnregisterFromGlobalInputCallback(n"OnPostOnRelative", this, n"OnGlobalWheel");
                gc.UnregisterFromGlobalInputCallback(n"OnPostOnPress", this, n"OnGlobalPress");
                gc.UnregisterFromGlobalInputCallback(n"OnPreOnRelease", this, n"OnGlobalRelease");
            };
        };
        this.m_on = false;
        this.m_puppet = null;
        ArrayClear(this.m_slots);
        if IsDefined(this.m_host) { this.m_slot.RemoveChild(this.m_host); };
        this.m_host = null;
        let reg = NCNInvPage.Reg();
        if IsDefined(reg) && reg.Preview() == this { reg.SetPreview(null); };
        if IsDefined(this.m_page) { this.m_page.PreviewShown(false); };
    }

    private func Say(line: String) -> Void {
        if IsDefined(this.m_page) { this.m_page.SetStatus(line); };
    }
}

public class NCNInvPreviewDisarm extends DelayCallback {
    public let preview: wref<NCNInvPreview>;
    public let pass: String;
    public func Call() -> Void {
        if IsDefined(this.preview) { this.preview.DisarmLater(this.pass); };
    }
}

// A live input try on the open page, for CET (Game.NCN_TryInvPreview(mode)); the scaffolding's off switch is mode 0.
public static func NCN_TryInvPreview(mode: Int32) -> String {
    let sys = NCNInvScreen.Sys(GetGameInstance());
    if !IsDefined(sys) || !IsDefined(sys.Page()) { return "no page"; };
    sys.Page().TryInput(mode);
    return "mode " + IntToString(mode);
}

// What the preview's disarm passes saw, for CET (Game.NCN_ReadInvPreview()).
public static func NCN_ReadInvPreview() -> String {
    let reg = NCNInvPage.Reg();
    return IsDefined(reg) ? reg.Note() : "no registry";
}
