// NCNInventoryBody.reds — the inventory screen's slots laid out around a body, as the ripperdoc does it
// (docs/design/npc-equipment-panel.md §8). One board per tab: EQUIPMENT (clothes slots) and CYBERWARE (implants).
// The figure is the ripperdoc's own body loop; a card goes into the region of the body it belongs to, left or right
// of the figure, head at the top and feet at the bottom. A region's cards are one stack, the outermost on top and the
// rest peeking out to its right; hovering the region fans it out, hovering the board's empty space folds it back.
//
// NEVER NAME AN EquipmentEx TYPE HERE (see NCNInventoryClothes.reds): its slots arrive as plain record names.

public class NCNBodyBoard extends IScriptable {
    private let m_popup: wref<NCNInvScreenPopup>;
    private let m_root: wref<inkCanvas>;
    private let m_body: wref<inkVideo>;
    private let m_female: Bool;
    private let m_kind: String;               // "clothes" | "chrome"
    private let m_regions: array<String>;
    private let m_more: array<wref<inkText>>;      // the region's count, when it stacks more than one
    private let m_cards: wref<inkCanvas>;
    private let m_catch: wref<inkCanvas>;          // the empty space under the stacks: hovering it folds them
    private let m_stacks: array<wref<inkCanvas>>;  // one per region, holding its cards
    private let m_frames: array<wref<inkCanvas>>;
    private let m_frameRegion: array<Int32>;
    private let m_frameKey: array<Int32>;          // layer * 1000 + placement order: the lowest is on top
    private let m_open: Int32;                     // the fanned region, -1 = none

    private static func Scale() -> Float = 0.55;
    private static func CardStep() -> Float = 127.0;    // 216 * Scale + gap
    private static func CardRow() -> Float = 145.0;     // 250 * Scale + gap
    private static func PerRow() -> Int32 = 4;
    private static func Peek() -> Float = 16.0;         // how much of each card under the top one shows
    private static func MaxPeek() -> Int32 = 3;
    private static func RowStep() -> Float = 172.0;     // label 24 + card 250 * Scale + gap
    private static func RightX() -> Float = 1060.0;
    private static func Width() -> Float = 1570.0;
    private static func Height() -> Float = 940.0;
    public static func Top() -> Float = 60.0;           // the band above the figure: the tab's title and buttons

    public static func Make(popup: ref<NCNInvScreenPopup>, parent: wref<inkCompoundWidget>, kind: String, x: Float, y: Float) -> ref<NCNBodyBoard> {
        let b = new NCNBodyBoard();
        b.m_popup = popup;
        b.m_kind = kind;
        let root = new inkCanvas();
        root.SetName(StringToName("board:" + kind));
        root.SetAnchor(inkEAnchor.TopLeft);
        root.SetMargin(inkMargin(x, y, 0.0, 0.0));
        root.SetSize(Vector2(NCNBodyBoard.Width(), NCNBodyBoard.Height()));
        root.SetInteractive(true);
        root.Reparent(parent);
        b.m_root = root;

        let body = new inkVideo();
        body.SetName(n"Body");
        body.SetAnchor(inkEAnchor.TopLeft);
        body.SetMargin(inkMargin(530.0, NCNBodyBoard.Top(), 0.0, 0.0));
        body.SetSize(Vector2(510.0, NCNBodyBoard.Height() - NCNBodyBoard.Top()));
        body.SetInteractive(false);
        body.Reparent(root);
        b.m_body = body;   // played by Refresh's SetFemale: a Play before the page is on a layer faults (run 2026-10-22)

        let labels: array<String> = Equals(kind, "chrome") ? NCNBodyBoard.ChromeLabels() : NCNBodyBoard.ClothesLabels();
        b.m_regions = Equals(kind, "chrome") ? NCNBodyBoard.ChromeRegions() : NCNBodyBoard.ClothesRegions();
        let i: Int32 = 0;
        while i < ArraySize(b.m_regions) {
            let at: Vector2 = b.RegionAt(i);
            popup.AddText(root, StringToName("label:" + b.m_regions[i]), 24, new HDRColor(0.64, 0.70, 0.76, 1.0), at.X, at.Y - 4.0)
                .SetText(labels[i]);
            let more = popup.AddText(root, StringToName("more:" + b.m_regions[i]), 22, new HDRColor(0.35, 0.90, 1.0, 1.0), at.X + 400.0, at.Y - 2.0);
            ArrayPush(b.m_more, more);
            i += 1;
        }

        let cards = new inkCanvas();
        cards.SetName(n"Cards");
        cards.SetAnchor(inkEAnchor.TopLeft);
        cards.SetSize(Vector2(NCNBodyBoard.Width(), NCNBodyBoard.Height()));
        cards.SetInteractive(true);
        cards.Reparent(root);
        b.m_cards = cards;

        let catch = new inkCanvas();
        catch.SetName(n"Catch");
        catch.SetAnchor(inkEAnchor.TopLeft);
        catch.SetSize(Vector2(NCNBodyBoard.Width(), NCNBodyBoard.Height()));
        catch.SetInteractive(true);
        catch.Reparent(cards);
        catch.RegisterToCallback(n"OnHoverOver", b, n"OnCatchHover");
        b.m_catch = catch;

        i = 0;
        while i < ArraySize(b.m_regions) {
            let stack = new inkCanvas();
            stack.SetName(StringToName("stack:" + ToString(i)));
            stack.SetAnchor(inkEAnchor.TopLeft);
            stack.SetInteractive(true);
            stack.Reparent(cards);
            stack.RegisterToCallback(n"OnHoverOver", b, n"OnStackHover");
            ArrayPush(b.m_stacks, stack);
            i += 1;
        }
        b.m_open = -1;
        b.LayoutAll();
        return b;
    }

    // A font size inside a placed card that reads as `size` once the card is scaled down.
    public static func Font(size: Int32) -> Int32 { return Cast<Int32>(Cast<Float>(size) / NCNBodyBoard.Scale()); }

    // A name cut to what fits under a card at Font(19): longer runs into the next card, since a canvas does not clip.
    public static func Short(s: String) -> String { return StrLen(s) > 12 ? StrLeft(s, 11) + "…" : s; }

    public func SetShown(on: Bool) -> Void { this.m_root.SetVisible(on); }
    public func SetFigure(on: Bool) -> Void { this.m_body.SetVisible(on); }
    // A live try (NCN_TryInvPreview): the board's full-size canvases let the mouse through to the 3D preview under them.
    public func SetPassThrough(on: Bool) -> Void {
        this.m_root.SetInteractive(!on);
        this.m_cards.SetInteractive(!on);
        this.m_catch.SetInteractive(!on);
        for s in this.m_stacks { s.SetInteractive(!on); }
    }
    public func Root() -> wref<inkCanvas> { return this.m_root; }

    // The ripperdoc's loop for her body or his; a no-op when it already shows that one.
    public func SetFemale(female: Bool) -> Void {
        if IsDefined(this.m_body) && this.m_body.IsPlayingVideo() && Equals(female, this.m_female) { return; };
        this.m_female = female;
        this.m_body.SetVideoPath(female ? r"base\\movies\\misc\\paperdoll\\woman\\female_body_loop.bk2"
                                        : r"base\\movies\\misc\\paperdoll\\man\\male_body_loop.bk2");
        this.m_body.SetLoop(true);
        this.m_body.Play();
    }

    public func Reset() -> Void {
        for stack in this.m_stacks { stack.RemoveAllChildren(); }
        ArrayClear(this.m_frames);
        ArrayClear(this.m_frameRegion);
        ArrayClear(this.m_frameKey);
        this.m_open = -1;
        this.LayoutAll();
    }

    // A card frame (216x250) put on its region's stack, scaled; `layer` 0 is the outermost, drawn on top.
    public func Place(frame: ref<inkCanvas>, region: String, opt layer: Int32) -> Void {
        let i: Int32 = this.IndexOf(region);
        if i < 0 { i = ArraySize(this.m_regions) - 1; };   // the last region is "other" on both boards
        frame.SetAnchor(inkEAnchor.TopLeft);
        frame.SetRenderTransformPivot(0.0, 0.0);
        frame.SetScale(Vector2(NCNBodyBoard.Scale(), NCNBodyBoard.Scale()));
        frame.Reparent(this.m_stacks[i]);
        ArrayPush(this.m_frames, frame);
        ArrayPush(this.m_frameRegion, i);
        ArrayPush(this.m_frameKey, layer * 1000 + ArraySize(this.m_frames));
        this.Layout(i);
    }

    // A placed card whose layer changed (a slot filled or emptied), restacked without a rebuild.
    public func Relayer(frame: wref<inkCanvas>, layer: Int32) -> Void {
        let k: Int32 = 0;
        while k < ArraySize(this.m_frames) {
            if this.m_frames[k] == frame {
                this.m_frameKey[k] = layer * 1000 + (this.m_frameKey[k] % 1000);
                this.Layout(this.m_frameRegion[k]);
                return;
            };
            k += 1;
        }
    }

    // Region i's frames, top of the stack first.
    private func Ordered(i: Int32) -> array<Int32> {
        let out: array<Int32>;
        let k: Int32 = 0;
        while k < ArraySize(this.m_frames) {
            if this.m_frameRegion[k] == i {
                let at: Int32 = 0;
                while at < ArraySize(out) && this.m_frameKey[out[at]] < this.m_frameKey[k] { at += 1; }
                ArrayInsert(out, at, k);
            };
            k += 1;
        }
        return out;
    }

    private func LayoutAll() -> Void {
        let i: Int32 = 0;
        while i < ArraySize(this.m_stacks) {
            this.Layout(i);
            i += 1;
        }
    }

    // Folded: the top card first, the rest peeking out right, the top drawn last. Fanned: rows of four from the
    // top card's spot, so the card under the pointer stays put; upward when it would run off the board.
    private func Layout(i: Int32) -> Void {
        let order: array<Int32> = this.Ordered(i);
        let n: Int32 = ArraySize(order);
        let at: Vector2 = this.RegionAt(i);
        let top: Float = at.Y + 26.0;
        let stack: wref<inkCanvas> = this.m_stacks[i];
        this.m_more[i].SetText(n > 1 && this.m_open != i ? ToString(n) + " ITEMS" : "");
        if this.m_open == i {
            let rows: Int32 = (n + NCNBodyBoard.PerRow() - 1) / NCNBodyBoard.PerRow();
            let up: Bool = top + Cast<Float>(rows) * NCNBodyBoard.CardRow() > NCNBodyBoard.Height();
            let shift: Float = up ? Cast<Float>(rows - 1) * NCNBodyBoard.CardRow() : 0.0;
            stack.SetMargin(inkMargin(at.X, top - shift, 0.0, 0.0));
            stack.SetSize(Vector2(510.0, Cast<Float>(rows) * NCNBodyBoard.CardRow()));
            let k: Int32 = 0;
            while k < n {
                let row: Int32 = k / NCNBodyBoard.PerRow();
                let col: Int32 = k % NCNBodyBoard.PerRow();
                let y: Float = Cast<Float>(up ? rows - 1 - row : row) * NCNBodyBoard.CardRow();
                this.m_frames[order[k]].SetMargin(inkMargin(Cast<Float>(col) * NCNBodyBoard.CardStep(), y, 0.0, 0.0));
                k += 1;
            }
            this.m_cards.ReorderChild(stack, this.m_cards.GetNumChildren() - 1);
            return;
        };
        stack.SetMargin(inkMargin(at.X, top, 0.0, 0.0));
        stack.SetSize(Vector2(510.0, NCNBodyBoard.CardRow()));
        let k: Int32 = 0;
        while k < n {
            let peek: Int32 = Min(k, NCNBodyBoard.MaxPeek());
            this.m_frames[order[k]].SetMargin(inkMargin(Cast<Float>(peek) * NCNBodyBoard.Peek(), 0.0, 0.0, 0.0));
            stack.ReorderChild(this.m_frames[order[k]], n - 1 - k);
            k += 1;
        }
    }

    private func Open(i: Int32) -> Void {
        if this.m_open == i { return; };
        let was: Int32 = this.m_open;
        this.m_open = i;
        if was >= 0 { this.Layout(was); };
        if i >= 0 { this.Layout(i); };
    }

    protected cb func OnStackHover(evt: ref<inkPointerEvent>) -> Bool {
        let name: String = NameToString(evt.GetCurrentTarget().GetName());
        let left: String;
        let idx: String;
        if StrSplitFirst(name, ":", left, idx) { this.Open(StringToInt(idx)); };
        return false;
    }

    protected cb func OnCatchHover(evt: ref<inkPointerEvent>) -> Bool {
        this.Open(-1);
        return false;
    }

    private func IndexOf(region: String) -> Int32 {
        let i: Int32 = 0;
        while i < ArraySize(this.m_regions) {
            if Equals(this.m_regions[i], region) { return i; };
            i += 1;
        }
        return -1;
    }

    // Even indices down the left of the figure, odd down the right; "other" (the last) under the figure.
    private func RegionAt(i: Int32) -> Vector2 {
        if i == ArraySize(this.m_regions) - 1 && ArraySize(this.m_regions) % 2 == 1 {
            return Vector2(530.0, NCNBodyBoard.Height() - NCNBodyBoard.RowStep());
        };
        let row: Float = NCNBodyBoard.Top() + Cast<Float>(i / 2) * NCNBodyBoard.RowStep();
        return Vector2(i % 2 == 0 ? 0.0 : NCNBodyBoard.RightX(), row);
    }

// ============================================== Clothes ==============================================================

    private static func ClothesRegions() -> array<String> {
        return ["head", "face", "outer", "neck", "arms", "inner", "legs", "waist", "outfit", "feet", "other"];
    }

    private static func ClothesLabels() -> array<String> {
        return ["HEAD", "FACE", "OUTER", "NECK", "ARMS AND HANDS", "INNER", "LEGS", "WAIST", "OUTFIT", "FEET", "OTHER"];
    }

    // `slot` is the record name, `group` EquipmentEx's group ("Torso", "Face", ...; "" for a base slot).
    public static func ClothesRegion(slot: String, group: String) -> String {
        let slots: array<String> = ["AttachmentSlots.Head", "AttachmentSlots.Eyes", "AttachmentSlots.Torso", "AttachmentSlots.Chest",
            "AttachmentSlots.Legs", "AttachmentSlots.Feet", "AttachmentSlots.Outfit",
            "OutfitSlots.TorsoUnder", "OutfitSlots.TorsoInner", "OutfitSlots.BodyUnder", "OutfitSlots.BodyInner"];
        let bySlot: array<String> = ["head", "face", "outer", "inner", "legs", "feet", "outfit", "inner", "inner", "inner", "inner"];
        let i: Int32 = ArrayFindFirst(slots, slot);
        if i >= 0 { return bySlot[i]; };
        let groups: array<String> = ["Head", "Ears", "Face", "Neck", "Torso", "Back", "Body", "Arms", "Hands", "Fingers",
            "Waist", "Legs", "Feet", "Toes"];
        let byGroup: array<String> = ["head", "head", "face", "neck", "outer", "outer", "outer", "arms", "arms", "arms",
            "waist", "legs", "feet", "feet"];
        i = ArrayFindFirst(groups, group);
        return i >= 0 ? byGroup[i] : "other";
    }

    // Where a slot sits in its region's stack: what is worn over the rest on top, an empty slot at the bottom.
    public static func ClothesLayer(slot: String, filled: Bool) -> Int32 {
        let layer: Int32 = 1;
        if StrContains(slot, "Outer") || Equals(slot, "AttachmentSlots.Torso") { layer = 0; };
        if StrContains(slot, "Inner") || Equals(slot, "AttachmentSlots.Chest") { layer = 2; };
        if StrContains(slot, "Under") { layer = 3; };
        return filled ? layer : layer + 10;
    }

// ============================================== Cyberware ============================================================

    // The ripperdoc's own sides (ripperdoc.swift, the RipperdocCategory list): system, eyes, hands, cardio and legs
    // on the left; cortex, arms, skeleton, nervous and skin on the right.
    private static func ChromeRegions() -> array<String> {
        return ["SystemReplacementCW", "FrontalCortexCW", "EyesCW", "ArmsCW", "HandsCW", "MusculoskeletalSystemCW",
                "CardiovascularSystemCW", "NervousSystemCW", "LegsCW", "IntegumentarySystemCW", "other"];
    }

    private static func ChromeLabels() -> array<String> {
        return ["OPERATING SYSTEM", "FRONTAL CORTEX", "OCULAR SYSTEM", "ARMS", "HANDS", "SKELETON",
                "CIRCULATORY SYSTEM", "NERVOUS SYSTEM", "LEGS", "INTEGUMENTARY SYSTEM", "OTHER"];
    }

    // The region an implant's record equips into; "other" with no record (a piece nobody sells) or an area we lack.
    public static func ChromeRegion(item: String) -> String {
        if Equals(item, "") { return "other"; };
        let rec: wref<Item_Record> = TweakDBInterface.GetItemRecord(TDBID.Create(item));
        if !IsDefined(rec) || !IsDefined(rec.EquipArea()) { return "other"; };
        let area: TweakDBID = rec.EquipArea().GetID();
        for key in NCNBodyBoard.ChromeRegions() {
            if area == TDBID.Create("EquipmentArea." + key) { return key; };
        }
        return "other";
    }
}
