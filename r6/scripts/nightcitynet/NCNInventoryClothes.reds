// NCNInventoryClothes.reds — a copy's clothes on the inventory screen (docs/design/copy-clothes-screen.md §2).
//
// Slot cards on the EQUIPMENT board, each in its body region (NCNInventoryBody.reds): the base seven, and any
// EquipmentEx slot the copy fills. Click a slot,
// then one of V's items: "wear:<path>" -- V's item crosses and is worn. On a selected, filled slot: "[ Take off ]"
// sends "strip:<slot>" (into what they carry), "[ Give to V ]" sends "strip:<slot>:v". The rows are "cl:<slot>"
// from the DLL's phone/InvScreen; nothing here decides what fits beyond filtering V's grid by the item's record.
// A refill redraws only the cards whose item or state changed (docs/design/inventory-screen-native.md §3).
//
// Its own class, held by the popup: an @addMethod onto a class of ours kills scc (constant pool error).
// NEVER NAME AN EquipmentEx TYPE HERE. Without the mod that is a compile error, and one of those drops this file AND
// the screen with it. Its slots arrive as plain record names in the rows.

public class NCNClothesPane extends IScriptable {
    private let m_popup: wref<NCNInvScreenPopup>;
    private let m_board: ref<NCNBodyBoard>;
    private let m_note: wref<inkText>;
    private let m_strip: wref<inkText>;
    private let m_give: wref<inkText>;
    private let m_slot: String;     // the selected slot's record name, "" = none
    private let m_filled: Bool;
    // the cards drawn, kept so a selection restyles them rather than rebuilding them (each rebuild reloads every icon)
    private let m_frames: array<wref<inkCanvas>>;
    private let m_frameSlots: array<String>;
    private let m_frameFilled: array<Bool>;
    private let m_frameSigs: array<String>;   // what each card shows, so a refill skips the unchanged ones

    // The title and buttons sit in the board's top band, so they show and hide with its tab.
    public static func Make(popup: ref<NCNInvScreenPopup>, board: ref<NCNBodyBoard>) -> ref<NCNClothesPane> {
        let p = new NCNClothesPane();
        p.m_popup = popup;
        p.m_board = board;
        let parent: wref<inkCompoundWidget> = board.Root();
        popup.AddText(parent, n"ClothesLabel", 22, new HDRColor(0.64, 0.70, 0.76, 1.0), 0.0, 0.0).SetText("CLOTHES -- click a slot, then clothes on the right");
        p.m_strip = p.Button(parent, n"strip", "[ Take off ]", 720.0, 0.0);
        p.m_give = p.Button(parent, n"stripv", "[ Give to V ]", 940.0, 0.0);
        p.m_note = popup.AddText(parent, n"ClothesNote", 22, new HDRColor(0.45, 0.50, 0.55, 1.0), 0.0, 30.0);
        return p;
    }

    public func Slot() -> String { return this.m_slot; }
    public func Clear() -> Void { this.m_slot = ""; }
    public func CanDress() -> Bool { return ArraySize(this.m_frames) > 0; }

    private func Button(parent: wref<inkCompoundWidget>, name: CName, label: String, x: Float, y: Float) -> ref<inkText> {
        let b = this.m_popup.AddText(parent, name, 26, new HDRColor(0.35, 0.90, 1.0, 1.0), x, y);
        b.SetText(label);
        b.SetInteractive(true);
        b.RegisterToCallback(n"OnRelease", this, n"OnButtonRelease");
        b.SetVisible(false);
        return b;
    }

    public func Fill(sys: ref<NCNInvScreenSystem>) -> Void {
        let mine: array<NCNInvRow>;
        let slots: array<String>;
        for row in sys.GetRows() {
            if StrBeginsWith(row.slot, "cl:") {
                ArrayPush(mine, row);
                ArrayPush(slots, StrRight(row.slot, StrLen(row.slot) - 3));
            };
        }
        if this.SameSlots(slots) {
            let i: Int32 = 0;
            while i < ArraySize(mine) {
                let sig: String = NCNClothesPane.Sig(mine[i]);
                if NotEquals(sig, this.m_frameSigs[i]) && IsDefined(this.m_frames[i]) {
                    this.m_frames[i].RemoveAllChildren();
                    this.DrawSlot(this.m_frames[i], mine[i], slots[i]);
                    this.m_frameSigs[i] = sig;
                    let filled: Bool = NotEquals(mine[i].item, "");
                    if NotEquals(filled, this.m_frameFilled[i]) {
                        this.m_board.Relayer(this.m_frames[i], NCNBodyBoard.ClothesLayer(slots[i], filled));
                    };
                    this.m_frameFilled[i] = filled;
                };
                i += 1;
            }
            this.Restyle();
            return;
        };
        this.m_board.Reset();
        ArrayClear(this.m_frames);
        ArrayClear(this.m_frameSlots);
        ArrayClear(this.m_frameFilled);
        ArrayClear(this.m_frameSigs);
        let n: Int32 = 0;
        while n < ArraySize(mine) {
            ArrayPush(this.m_frames, this.SpawnSlot(mine[n], slots[n]));
            ArrayPush(this.m_frameSlots, slots[n]);
            ArrayPush(this.m_frameFilled, NotEquals(mine[n].item, ""));
            ArrayPush(this.m_frameSigs, NCNClothesPane.Sig(mine[n]));
            n += 1;
        }
        // No rows: not a copy of ours, or its slots would not read -- said, never an empty row of cards.
        this.m_note.SetText(n == 0 ? "-- not one we can dress here --" : "");
        this.Restyle();
    }

    private static func Sig(row: NCNInvRow) -> String { return row.item + "|" + row.state; }

    private func SameSlots(slots: array<String>) -> Bool {
        if ArraySize(slots) == 0 || ArraySize(slots) != ArraySize(this.m_frameSlots) { return false; };
        let i: Int32 = 0;
        while i < ArraySize(slots) {
            if NotEquals(slots[i], this.m_frameSlots[i]) { return false; };
            i += 1;
        }
        return true;
    }

    // The selection drawn on the cards already there: tint, dimming, the two buttons.
    public func Restyle() -> Void {
        let stillThere: Bool = false;
        this.m_filled = false;
        let i: Int32 = 0;
        while i < ArraySize(this.m_frames) {
            let selected: Bool = Equals(this.m_frameSlots[i], this.m_slot);
            if selected {
                stillThere = true;
                this.m_filled = this.m_frameFilled[i];
            };
            if IsDefined(this.m_frames[i]) {
                let bg: wref<inkWidget> = this.m_frames[i].GetWidgetByPathName(n"Background");
                if IsDefined(bg) {
                    bg.SetTintColor(selected ? new HDRColor(0.10, 0.35, 0.45, 1.0) : new HDRColor(0.06, 0.08, 0.10, 1.0));
                };
                this.m_frames[i].SetOpacity(NotEquals(this.m_slot, "") && !selected ? 0.5 : 1.0);
            };
            i += 1;
        }
        if !stillThere { this.m_slot = ""; };
        let act: Bool = NotEquals(this.m_slot, "") && this.m_filled;
        this.m_strip.SetVisible(act);
        this.m_give.SetVisible(act);
    }

    // Onto its body region's stack, at its layer.
    private func SpawnSlot(row: NCNInvRow, slot: String) -> ref<inkCanvas> {
        let frame = new inkCanvas();
        frame.SetName(StringToName("cl:" + slot));
        frame.SetSize(Vector2(216.0, 250.0));
        frame.SetInteractive(true);
        frame.RegisterToCallback(n"OnRelease", this, n"OnSlotRelease");
        this.m_board.Place(frame, NCNBodyBoard.ClothesRegion(slot, row.tier), NCNBodyBoard.ClothesLayer(slot, NotEquals(row.item, "")));
        this.DrawSlot(frame, row, slot);
        return frame;
    }

    // `row.source` carries the slot's label, `row.tier` its group, `row.state` "spawning" while a wear is in flight.
    private func DrawSlot(frame: ref<inkCanvas>, row: NCNInvRow, slot: String) -> Void {
        this.m_popup.AddBackground(frame, new HDRColor(0.06, 0.08, 0.10, 1.0), 1.0);   // Restyle tints the selection
        let label: String = row.source;   // the group is the board region's own label
        if Equals(row.item, "") {
            let empty: String = Equals(row.state, "spawning") ? "-- putting on --" : "-- empty --";
            this.m_popup.AddText(frame, n"Empty", NCNBodyBoard.Font(18), new HDRColor(0.45, 0.50, 0.55, 1.0), 12.0, 80.0).SetText(empty);
        } else {
            let data: wref<gameItemData> = this.m_popup.InstanceOnNpc(row.item);
            let display: ref<InventoryItemDisplayController>;
            if IsDefined(data) { display = this.m_popup.SpawnCard(frame, data, this.m_popup.Npc(), -1, false); };
            if IsDefined(display) {
                display.RegisterToCallback(n"OnRelease", this, n"OnCardRelease");
            } else {
                this.m_popup.AddText(frame, n"Name", NCNBodyBoard.Font(18), new HDRColor(0.92, 0.95, 0.98, 1.0), 12.0, 80.0).SetText(NCNBodyBoard.Short(row.name));
            };
        };
        this.m_popup.AddText(frame, n"Slot", NCNBodyBoard.Font(16), new HDRColor(0.64, 0.70, 0.76, 1.0), 4.0, 192.0).SetText(label);
        if NotEquals(row.item, "") {
            this.m_popup.AddText(frame, n"Item", NCNBodyBoard.Font(17), new HDRColor(0.92, 0.95, 0.98, 1.0), 4.0, 228.0).SetText(NCNBodyBoard.Short(row.name));
        };
    }

    private func Select(name: String) -> Void {
        let left: String;
        let slot: String;
        if !StrSplitFirst(name, ":", left, slot) { return; };
        // Clicking the selected slot again deselects it, as the weapon slots do.
        this.m_slot = Equals(slot, this.m_slot) ? "" : slot;
        this.m_popup.PickClothes(NotEquals(this.m_slot, ""));
    }

    // V's grid while a slot is picked: only what the item's record lets hang there (placementSlots, the list
    // EquipmentEx itself appends to).
    public func Fits(d: wref<gameItemData>) -> Bool {
        if Equals(this.m_slot, "") { return true; };
        let rec: wref<Item_Record> = TweakDBInterface.GetItemRecord(ItemID.GetTDBID(d.GetID()));
        if !IsDefined(rec) { return false; };
        let slots: array<wref<AttachmentSlot_Record>>;
        rec.PlacementSlots(slots);
        let want: TweakDBID = TDBID.Create(this.m_slot);
        let i: Int32 = 0;
        while i < ArraySize(slots) {
            if IsDefined(slots[i]) && slots[i].GetID() == want { return true; };
            i += 1;
        }
        return false;
    }

    protected cb func OnSlotRelease(evt: ref<inkPointerEvent>) -> Bool {
        if !evt.IsAction(n"click") { return false; };
        // Only a hit on the frame itself: the card inside has its own handler.
        let target: wref<inkWidget> = evt.GetTarget();
        if !IsDefined(target) || NotEquals(target.GetName(), evt.GetCurrentTarget().GetName()) { return false; };
        this.Select(NameToString(evt.GetCurrentTarget().GetName()));
        return true;
    }

    protected cb func OnCardRelease(evt: ref<inkPointerEvent>) -> Bool {
        if !evt.IsAction(n"click") { return false; };
        let parent: wref<inkWidget> = evt.GetCurrentTarget().GetParentWidget();
        if IsDefined(parent) { this.Select(NameToString(parent.GetName())); };
        evt.Handle();
        return true;
    }

    protected cb func OnButtonRelease(evt: ref<inkPointerEvent>) -> Bool {
        if !evt.IsAction(n"click") { return false; };
        if Equals(this.m_slot, "") || !this.m_filled { return true; };
        let name: String = NameToString(evt.GetCurrentTarget().GetName());
        let slot: String = this.m_slot;
        this.m_slot = "";
        this.Restyle();   // a refused take-off changes no row, so no refill would undo the selection
        if Equals(name, "strip") { this.m_popup.Act("strip:" + slot); };
        if Equals(name, "stripv") { this.m_popup.Act("strip:" + slot + ":v"); };
        return true;
    }
}
