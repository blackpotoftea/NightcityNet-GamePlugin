// NCNInventoryScreen.reds — the NPC inventory screen (docs/design/npc-equipment-panel.md §1-§3).
//
// ONE PAGE, THREE PANES. Left: the companion -- a card per weapon slot, then what they carry because
// V handed it over. Right: everything V holds, the backpack's own tabs, a page at a time. The cards,
// the tooltip and the quantity picker are the game's own; only the frame is ours, built in code as a page
// of the hub menu (NCNInventoryPage.reds), so the NPC's 3D preview can stand in it (npc-inventory-preview.md).
//
// THE SCREEN OWNS NO FACT. Rows come from the DLL a pane at a time, packed "slot|item|qty|name|tier|source;..."
// (NCN_ReadInvScreenRows), and every click ("arm:<slot>:<path>", "disarm:<slot>", "hand:<path>:<qty>",
// "take:<path>:<qty>", "wear:<path>", "strip:<slot>[:v]") is answered by the DLL on the click's own frame
// (NCN_ClickInvScreen); then only the panes it changed are redrawn (docs/design/inventory-screen-native.md §3).
// The screen never decides what may cross.
//
// If launch shows a redscript compile error: delete r6\scripts\nightcitynet\NCNInventoryScreen.reds
// and check r6\logs\redscript_rCURRENT.log. The DLL reports "not compiled" and the choice hub
// keeps offering the old tree.

import Codeware.UI.*

public native func NCN_ReadInvScreenRows(pane: String) -> String;
public native func NCN_ClickInvScreen(cmd: String) -> String;
public native func NCN_CloseInvScreen() -> Void;

public struct NCNInvRow {
    let slot: String;
    let item: String;
    let qty: Int32;
    let name: String;
    let tier: String;
    let source: String;   // transfer | mint | own | record (npc-weapon-handoff.md §4c)
    let state: String;    // "spawning" on a clothes slot whose item is still building
}

// What one pane's cards need kept alive: the cards hold wrefs, and a dry item data has no other owner.
public class NCNCardRefs extends IScriptable {
    public let items: array<ref<UIInventoryItem>>;
    public let dry: array<ref<gameItemData>>;
}

// A page of the game's hub menu, drawn by MenuHubGameController (NCNInventoryPage.reds), so the NPC's 3D preview can
// sit in it: the preview scene exists only in the menu (docs/design/npc-inventory-preview.md §2).
public class NCNInvScreenPopup extends inkCustomController {
    private let m_container: wref<inkCompoundWidget>;
    private let m_shown: Bool;
    private let m_preview: ref<NCNInvPreview>;   // NCNInventoryPreview.reds
    private let m_title: wref<inkText>;
    private let m_subtitle: wref<inkText>;
    private let m_tabWidgets: array<wref<inkText>>;
    private let m_slotsRow: wref<inkHorizontalPanel>;

    private let m_clothesBoard: ref<NCNBodyBoard>;   // NCNInventoryBody.reds: the EQUIPMENT tab
    private let m_chromeBoard: ref<NCNBodyBoard>;    // the CYBERWARE tab
    private let m_chromeNote: wref<inkText>;
    private let m_bodyTabs: array<wref<inkText>>;
    private let m_bodyTab: Int32;

    // Per pane (0 the rest, 1 slots, 2 carrying, 3 chrome): a pane's refill drops only its own, so the cards a
    // click did not redraw keep theirs and nothing grows while the screen is open.
    private let m_refs: array<ref<NCNCardRefs>>;
    private let m_pane: Int32;
    private let m_takeBack: wref<inkText>;
    private let m_carryGrid: wref<inkVerticalPanel>;
    private let m_eddies: wref<inkText>;
    private let m_rightTitle: wref<inkText>;
    private let m_tabs: wref<inkHorizontalPanel>;
    private let m_vGrid: wref<inkVerticalPanel>;
    private let m_pageText: wref<inkText>;
    private let m_status: wref<inkText>;
    private let m_tooltipHost: wref<inkCanvas>;
    private let m_tooltip: wref<inkWidget>;
    private let m_tooltipCtrl: wref<AGenericTooltipController>;
    private let m_invData: ref<InventoryDataManagerV2>;   // builds the tooltip's data, as the crafting screen's does

    private let m_ctx: ref<ItemDisplayContextData>;
    private let m_mgr: ref<UIInventoryItemsManager>;
    private let m_vItems: array<ref<UIInventoryItem>>;   // V's page apart: it is rebuilt on every flip
    private let m_npc: wref<ScriptedPuppet>;
    private let m_clothes: ref<NCNClothesPane>;   // NCNInventoryClothes.reds
    private let m_vSig: String;      // V's items when V's grid was last built (VSig)
    private let m_selectedSlot: String;
    private let m_tab: Int32;
    private let m_page: Int32;
    private let m_pageCount: Int32;
    private let m_pendingVerb: String;
    private let m_pendingPath: String;
    private let m_pickerToken: ref<inkGameNotificationToken>;

    private static func PageSize() -> Int32 = 18;
    private static func Font() -> String = "base\\gameplay\\gui\\fonts\\raj\\raj.inkfontfamily";

// ================================================ Frame ==============================================================

    protected cb func OnCreate() {
        let root = new inkCanvas();
        root.SetName(n"NCNInvScreenPage");
        root.SetAnchor(inkEAnchor.Fill);
        root.SetSize(Vector2(3840.0, 2160.0));
        root.SetInteractive(true);
        this.SetRootWidget(root);

        // Left column 1600 wide, V's side from 1680 (copy-clothes-screen.md §2).
        let container = new inkCanvas();
        container.SetName(n"container");
        container.SetAnchor(inkEAnchor.Centered);
        container.SetAnchorPoint(Vector2(0.5, 0.5));
        container.SetSize(Vector2(2840.0, 1900.0));
        container.SetInteractive(true);
        container.Reparent(root);
        this.m_container = container;

        this.AddBackground(this.m_container, new HDRColor(0.02, 0.03, 0.05, 1.0), 0.94);
        // Under the boards, so their cards stay on top of the figure (the boards start at 30, 380; the figure at 530).
        this.m_preview = NCNInvPreview.Make(this, this.m_container, (3840.0 - 2840.0) / 2.0, (2160.0 - 1900.0) / 2.0,30.0 + 530.0 - 185.0, 380.0 + NCNBodyBoard.Top(), 880.0);

        this.m_title = this.AddText(this.m_container, n"Title", 34, new HDRColor(1.0, 0.78, 0.22, 1.0), 30.0, 20.0);
        this.m_title.SetLetterCase(textLetterCase.UpperCase);
        // What they are as a fighter, from the DLL: the archetype, or that there is none.
        this.m_subtitle = this.AddText(this.m_container, n"Subtitle", 22, new HDRColor(0.64, 0.70, 0.76, 1.0), 30.0, 62.0);

        this.AddText(this.m_container, n"SlotsLabel", 22, new HDRColor(0.64, 0.70, 0.76, 1.0), 30.0, 98.0).SetText("WEAPON SLOTS -- click a slot, then a weapon on the right");

        let slots = new inkHorizontalPanel();
        slots.SetName(n"Slots");
        slots.SetAnchor(inkEAnchor.TopLeft);
        slots.SetMargin(inkMargin(30.0, 128.0, 0.0, 0.0));
        slots.SetChildMargin(inkMargin(0.0, 0.0, 20.0, 0.0));
        slots.SetInteractive(true);
        slots.Reparent(this.m_container);
        this.m_slotsRow = slots;

        // EQUIPMENT and CYBERWARE: the slots around the body, one board shown at a time (npc-equipment-panel.md §8).
        ArrayPush(this.m_bodyTabs, this.AddButton(this.m_container, n"body0", "EQUIPMENT", 700.0, 350.0));
        ArrayPush(this.m_bodyTabs, this.AddButton(this.m_container, n"body1", "CYBERWARE", 980.0, 350.0));
        this.m_clothesBoard = NCNBodyBoard.Make(this, this.m_container, "clothes", 30.0, 380.0);   // to 1320
        this.m_clothes = NCNClothesPane.Make(this, this.m_clothesBoard);

        // READ-ONLY. Nothing here is interactive: writing chrome is five different routes with very
        // different blast radii (npc-chrome.md S0) and is a separate job.
        this.m_chromeBoard = NCNBodyBoard.Make(this, this.m_container, "chrome", 30.0, 380.0);
        this.AddText(this.m_chromeBoard.Root(), n"ChromeLabel", 22, new HDRColor(0.64, 0.70, 0.76, 1.0), 0.0, 0.0).SetText("CYBERWARE -- what they are wired with");
        this.m_chromeNote = this.AddText(this.m_chromeBoard.Root(), n"ChromeNote", 22, new HDRColor(0.45, 0.50, 0.55, 1.0), 0.0, 30.0);
        this.ShowBody(0);

        this.m_takeBack = this.AddButton(this.m_container, n"takeback", "[ Take back ]", 30.0, 354.0);
        this.m_takeBack.SetVisible(false);

        // Under the boards, which end at 1320.
        this.AddText(this.m_container, n"CarryLabel", 22, new HDRColor(0.64, 0.70, 0.76, 1.0), 30.0, 1340.0).SetText("CARRYING -- click to take back");
        this.m_eddies = this.AddText(this.m_container, n"Eddies", 26, new HDRColor(0.92, 0.95, 0.98, 1.0), 460.0, 1336.0);

        // Rows of panels, not an inkUniformGrid: built in code the grid laid nothing out and every
        // card sat at its origin (measured 2026-09-08). Panels do.
        let carry = new inkVerticalPanel();
        carry.SetName(n"Carry");
        carry.SetAnchor(inkEAnchor.TopLeft);
        carry.SetMargin(inkMargin(30.0, 1374.0, 0.0, 0.0));
        carry.SetInteractive(true);
        carry.Reparent(this.m_container);
        this.m_carryGrid = carry;

        this.m_rightTitle = this.AddText(this.m_container, n"RightTitle", 26, new HDRColor(0.92, 0.95, 0.98, 1.0), 1680.0, 24.0);

        let tabs = new inkHorizontalPanel();
        tabs.SetName(n"Tabs");
        tabs.SetAnchor(inkEAnchor.TopLeft);
        tabs.SetMargin(inkMargin(1680.0, 66.0, 0.0, 0.0));
        tabs.SetChildMargin(inkMargin(0.0, 0.0, 28.0, 0.0));
        tabs.SetInteractive(true);
        tabs.Reparent(this.m_container);
        this.m_tabs = tabs;
        ArrayPush(this.m_tabWidgets, this.AddButton(tabs, n"tab0", "All", 0.0, 0.0));
        ArrayPush(this.m_tabWidgets, this.AddButton(tabs, n"tab1", "Weapons", 0.0, 0.0));
        ArrayPush(this.m_tabWidgets, this.AddButton(tabs, n"tab2", "Clothes", 0.0, 0.0));
        ArrayPush(this.m_tabWidgets, this.AddButton(tabs, n"tab3", "Consumables", 0.0, 0.0));
        ArrayPush(this.m_tabWidgets, this.AddButton(tabs, n"tab4", "Junk", 0.0, 0.0));

        let grid = new inkVerticalPanel();
        grid.SetName(n"VGrid");
        grid.SetAnchor(inkEAnchor.TopLeft);
        grid.SetMargin(inkMargin(1680.0, 110.0, 0.0, 0.0));
        grid.SetInteractive(true);
        grid.Reparent(this.m_container);
        this.m_vGrid = grid;

        // A panel lays the pager out, so a long page count never runs under the next arrow.
        let pager = new inkHorizontalPanel();
        pager.SetName(n"Pager");
        pager.SetAnchor(inkEAnchor.TopLeft);
        pager.SetMargin(inkMargin(1680.0, 1200.0, 0.0, 0.0));
        pager.SetChildMargin(inkMargin(0.0, 0.0, 48.0, 0.0));
        pager.SetInteractive(true);
        pager.Reparent(this.m_container);
        this.AddButton(pager, n"prev", "<  previous", 0.0, 0.0);
        this.m_pageText = this.AddText(pager, n"Page", 24, new HDRColor(0.64, 0.70, 0.76, 1.0), 0.0, 4.0);
        this.AddButton(pager, n"next", "next  >", 0.0, 0.0);

        this.m_status = this.AddText(this.m_container, n"Status", 24, new HDRColor(0.64, 0.70, 0.76, 1.0), 30.0, 1830.0);
        this.m_status.SetText("");
        this.AddText(this.m_container, n"Hint", 22, new HDRColor(0.50, 0.55, 0.60, 1.0), 30.0, 1862.0).SetText("LMB on V's item: hand over (a stack asks how many)   ·   a clothes slot, then V's item: wear it   ·   LMB on a carried item: take back" + (NCNInvPreview.Enabled() ? "   ·   Q / E or drag: turn them   ·   wheel: zoom" : "") + "   ·   Esc: close");

        let host = new inkCanvas();
        host.SetName(n"TooltipHost");
        host.SetAnchor(inkEAnchor.TopLeft);
        host.SetMargin(inkMargin(2460.0, 24.0, 0.0, 0.0));
        host.SetSize(Vector2(10.0, 10.0));
        host.SetInteractive(false);
        host.Reparent(this.m_container);
        this.m_tooltipHost = host;
    }

    public func AddBackground(parent: wref<inkCompoundWidget>, color: HDRColor, opacity: Float) -> Void {
        let bg = new inkImage();
        bg.SetName(n"Background");
        bg.SetAnchor(inkEAnchor.Fill);
        bg.SetAtlasResource(r"base\\gameplay\\gui\\common\\shapes\\atlas_shapes_sync.inkatlas");
        bg.SetTexturePart(n"rect_shape_bg");
        bg.SetNineSliceScale(true);
        bg.SetTintColor(color);
        bg.SetOpacity(opacity);
        bg.Reparent(parent);
    }

    public func AddText(parent: wref<inkCompoundWidget>, name: CName, size: Int32, color: HDRColor, x: Float, y: Float) -> ref<inkText> {
        let t = new inkText();
        t.SetName(name);
        t.SetFontFamily(NCNInvScreenPopup.Font(), n"Medium");
        t.SetFontSize(size);
        t.SetTintColor(color);
        t.SetAnchor(inkEAnchor.TopLeft);
        t.SetMargin(inkMargin(x, y, 0.0, 0.0));
        t.Reparent(parent);
        return t;
    }

    // A text that takes a click; the handler reads the NAME back.
    private func AddButton(parent: wref<inkCompoundWidget>, name: CName, label: String, x: Float, y: Float) -> ref<inkText> {
        let b = this.AddText(parent, name, 26, new HDRColor(0.35, 0.90, 1.0, 1.0), x, y);
        b.SetText(label);
        b.SetInteractive(true);
        b.RegisterToCallback(n"OnRelease", this, n"OnButtonRelease");
        return b;
    }

// ============================================== Lifecycle ============================================================

    protected cb func OnInitialize() {
        super.OnInitialize();
        this.m_ctx = ItemDisplayContextData.Make(this.GetPlayer(), ItemDisplayContext.Backpack);
        this.m_mgr = UIInventoryItemsManager.Make(this.GetPlayer(),
            GameInstance.GetTransactionSystem(this.GetGame()),
            UIScriptableSystem.GetInstance(this.GetGame()));
        this.m_selectedSlot = "";
        this.m_tab = 0;
        this.m_page = 0;
        this.ResolveNpc();
        this.m_shown = true;
        let sys = NCNInvScreen.Sys(this.GetGame());
        if IsDefined(sys) { sys.Pull("all"); };
        this.Refresh();
        this.m_preview.Start(this.m_npc);   // after Refresh: the preview dresses from the rows it pulled
    }

    // The body the DLL opened the screen on, by its eid; the look-at only when none was given. The look-at alone
    // missed whenever V was not facing them as the popup built, and every card on their side fell to text.
    private func ResolveNpc() -> Void {
        let sys = NCNInvScreen.Sys(this.GetGame());
        if IsDefined(sys) && sys.GetEid() != 0ul {
            this.m_npc = GameInstance.FindEntityByID(this.GetGame(), EntityID.FromHash(sys.GetEid())) as ScriptedPuppet;
        };
        if !IsDefined(this.m_npc) {
            let target: wref<GameObject> = GameInstance.GetTargetingSystem(this.GetGame()).GetLookAtObject(this.GetPlayer(), true, false);
            this.m_npc = target as ScriptedPuppet;
        };
        if !IsDefined(this.m_npc) {
            this.SetStatus("no body in the look-at -- cards are placeholders, take back is off");
        };
    }

    // The page left the hub (another menu, Esc, the hub closing): once, whichever came first.
    public func Detach() -> Void {
        if !this.m_shown { return; };
        this.m_shown = false;
        this.m_preview.Stop();
        if IsDefined(this.m_invData) { this.m_invData.UnInitialize(); };
        NCN_CloseInvScreen();
        let sys = NCNInvScreen.Sys(this.GetGame());
        if IsDefined(sys) { sys.NotifyClosed(); };
    }

    public static func Create() -> ref<NCNInvScreenPopup> {
        let page = new NCNInvScreenPopup();
        page.CreateInstance();
        return page;
    }

    // The ripperdoc figure is only what draws while the 3D preview is not up.
    public func TryInput(mode: Int32) -> Void {
        this.m_clothesBoard.SetPassThrough(mode == 1);
        this.m_chromeBoard.SetPassThrough(mode == 1);
        this.m_preview.Front(mode == 2);
    }

    public func PreviewShown(on: Bool) -> Void {
        if IsDefined(this.m_clothesBoard) { this.m_clothesBoard.SetFigure(!on); };
        if IsDefined(this.m_chromeBoard) { this.m_chromeBoard.SetFigure(!on); };
    }

    public func IsShown() -> Bool {
        return this.m_shown;
    }

    public func SetStatus(line: String) -> Void {
        if IsDefined(this.m_status) { this.m_status.SetText(line); };
    }

// ================================================ Panes ==============================================================

    public func Refresh() -> Void {
        let sys = NCNInvScreen.Sys(this.GetGame());
        if !IsDefined(sys) { return; };
        if IsDefined(this.m_tooltip) { this.m_tooltip.SetVisible(false); };
        ArrayClear(this.m_refs);
        this.m_title.SetText(sys.GetName());
        this.m_subtitle.SetText(sys.GetSubtitle());
        let female: Bool = !IsDefined(this.m_npc) || Equals(this.m_npc.GetResolvedGenderName(), n"Female");
        this.m_clothesBoard.SetFemale(female);
        this.m_chromeBoard.SetFemale(female);
        this.FillSlots(sys);
        this.FillCarrying(sys);
        this.FillVGrid();
        // LAST, DELIBERATELY. It was second, and anything it threw took FillCarrying and FillVGrid
        // with it -- V's grid came up empty and no weapon could be equipped at all. The newest pane
        // must never be able to starve the ones that already worked.
        this.FillChrome(sys);
        this.m_clothes.Fill(sys);   // after the panes that already worked, for the same reason
    }

    public func Npc() -> wref<ScriptedPuppet> { return this.m_npc; }

    // The clothes pane picked a slot (on) or let it go: one selection at a time, V's grid on Clothes.
    public func PickClothes(on: Bool) -> Void {
        let hadWeapon: Bool = NotEquals(this.m_selectedSlot, "");
        this.m_selectedSlot = "";
        if on { this.m_tab = 2; };
        this.m_page = 0;
        // only what the pick changes: every rebuilt card loads its icon again, which is the blank wait (run 107)
        let sys = NCNInvScreen.Sys(this.GetGame());
        if hadWeapon && IsDefined(sys) { this.FillSlots(sys); };   // the weapon slot's highlight is on its own cards
        this.m_clothes.Restyle();
        this.FillVGrid();
    }

    // A click answered by the DLL now, then only the panes it changed redrawn (inventory-screen-native.md §3).
    public func Act(cmd: String) -> Void {
        let sys = NCNInvScreen.Sys(this.GetGame());
        if !IsDefined(sys) { return; };
        this.SetStatus(NCN_ClickInvScreen(cmd));
        let verb: String;
        let rest: String;
        if !StrSplitFirst(cmd, ":", verb, rest) { verb = cmd; };
        if Equals(verb, "arm") || Equals(verb, "disarm") {
            sys.Pull("slots");
            this.FillSlots(sys);
            this.FillVGrid();   // the selection decides V's grid
            return;
        };
        sys.Pull("carry");
        this.FillCarrying(sys);
        if Equals(verb, "wear") || Equals(verb, "strip") {
            sys.Pull("clothes");
            this.m_clothes.Fill(sys);
            this.m_preview.Dress();
            this.FillVGrid();
            return;
        };
        if NotEquals(this.VSig(), this.m_vSig) { this.FillVGrid(); };
    }

    // A wear or a row write landed (NCN_ScreenWorn): clothes and carrying, which the landing moves between.
    public func Worn() -> Void {
        let sys = NCNInvScreen.Sys(this.GetGame());
        if !IsDefined(sys) { return; };
        sys.Pull("clothes");
        this.m_clothes.Fill(sys);
        this.m_preview.Dress();
        sys.Pull("carry");
        this.FillCarrying(sys);
    }

    // The pane whose refs SpawnCard and the dry items go into; its refill drops its old ones.
    private func BeginPane(pane: Int32) -> Void {
        while ArraySize(this.m_refs) < 4 { ArrayPush(this.m_refs, new NCNCardRefs()); }
        this.m_refs[pane] = new NCNCardRefs();
        this.m_pane = pane;
    }

    private func EndPane() -> Void { this.m_pane = 0; }

    private func Refs() -> ref<NCNCardRefs> {
        while ArraySize(this.m_refs) < 4 { ArrayPush(this.m_refs, new NCNCardRefs()); }
        return this.m_refs[this.m_pane];
    }

    // What V holds, as a change test: item count and total quantity.
    private func VSig() -> String {
        let carried: array<wref<gameItemData>>;
        GameInstance.GetTransactionSystem(this.GetGame()).GetItemList(this.GetPlayer(), carried);
        let qty: Int32 = 0;
        let i: Int32 = 0;
        while i < ArraySize(carried) {
            qty += carried[i].GetQuantity();
            i += 1;
        }
        return IntToString(ArraySize(carried)) + "/" + IntToString(qty);
    }

    // The `cw` rows. THREE FIELDS ARE LEGITIMATELY EMPTY and none is faked: no item id for the four
    // pieces V can never buy, no tier where neither the ability nor the rarity gave a rung, and the
    // DLL already substitutes the token when the game declined to name the ability.
    // Is this item already drawn as a weapon slot? Only ever true for arm chrome; an empty id never
    // matches, so the four pieces with no record are unaffected.
    private func InWeaponSlot(sys: ref<NCNInvScreenSystem>, item: String) -> Bool {
        if Equals(item, "") { return false; };
        let rows: array<NCNInvRow> = sys.GetRows();
        let i: Int32 = 0;
        while i < ArraySize(rows) {
            if NotEquals(rows[i].slot, "cw") && NotEquals(rows[i].slot, "") && Equals(rows[i].item, item) {
                return true;
            };
            i += 1;
        };
        return false;
    }

    private func FillChrome(sys: ref<NCNInvScreenSystem>) -> Void {
        this.BeginPane(3);
        this.m_chromeBoard.Reset();
        let rows: array<NCNInvRow> = sys.GetRows();
        let shown: Int32 = 0;
        let i: Int32 = 0;
        while i < ArraySize(rows) {
            // ARM CHROME IS BOTH, and that is not a bug in the read: mantis blades are cyberware AND
            // an equipped weapon, and an NPC can have a gun drawn over them. Both facts are true, so
            // both panes keep their own -- the only thing suppressed is drawing ONE item twice.
            if Equals(rows[i].slot, "cw") && !this.InWeaponSlot(sys, rows[i].item) {
                let frame = new inkCanvas();
                this.m_chromeBoard.Place(frame, NCNBodyBoard.ChromeRegion(rows[i].item));   // the first in an area on top
                // SIZED FOR THE CARD, not for the text: the vanilla display inside is ~216x194 and inkCanvas does NOT clip.
                frame.SetName(StringToName("cw:" + rows[i].name));
                frame.SetSize(Vector2(216.0, 250.0));
                this.AddBackground(frame, new HDRColor(0.06, 0.08, 0.10, 1.0), 1.0);

                // A REAL CARD WHERE A REAL RECORD EXISTS -- vanilla icon, rarity frame and tooltip,
                // built from the record rather than anything of ours. An absent id is a real answer
                // (four pieces have no obtainable record at all), and then the name carries the box.
                // THREE OUTCOMES, EACH SAID. The reds side has no logger, so the box itself reports
                // which one happened -- otherwise "no icon" cannot be told from "no record".
                let data: ref<gameItemData> = this.DryItem(rows[i].item);
                if IsDefined(data) { ArrayPush(this.Refs().dry, data); };   // the only owner
                let note: String = "";
                if Equals(rows[i].item, "") {
                    note = "not sold";                       // no obtainable record exists: expected
                } else {
                    if IsDefined(data) {
                        if !IsDefined(this.SpawnCard(frame, data, this.m_npc, shown, false)) {
                            note = "card failed";             // the widget or its controller refused
                        };
                    } else {
                        note = "no item data";                // GetDryGameItemData gave nothing
                    };
                };
                // Under the card, which occupies roughly the top 194.
                this.AddText(frame, n"Name", NCNBodyBoard.Font(19), new HDRColor(0.92, 0.95, 0.98, 1.0), 4.0, 192.0)
                    .SetText(NCNBodyBoard.Short(rows[i].name));
                if NotEquals(rows[i].tier, "") {
                    this.AddText(frame, n"Tier", NCNBodyBoard.Font(16), new HDRColor(0.64, 0.70, 0.76, 1.0), 4.0, 232.0)
                        .SetText(rows[i].tier);
                };
                if NotEquals(note, "") {
                    this.AddText(frame, n"Note", NCNBodyBoard.Font(16), new HDRColor(0.45, 0.50, 0.55, 1.0), 100.0, 232.0)
                        .SetText(note);
                };
                shown += 1;
            };
            i += 1;
        };
        // "we could not read them" already showed nothing from the DLL, so this reads as unwired only when the read
        // succeeded and was empty.
        this.m_chromeNote.SetText(shown == 0 ? "-- none read --" : "");
        this.EndPane();
    }

    // The EQUIPMENT (0) or CYBERWARE (1) board; leaving EQUIPMENT drops a clothes pick, which only it can show.
    private func ShowBody(tab: Int32) -> Void {
        this.m_bodyTab = tab;
        this.m_clothesBoard.SetShown(tab == 0);
        this.m_chromeBoard.SetShown(tab == 1);
        let i: Int32 = 0;
        while i < ArraySize(this.m_bodyTabs) {
            this.m_bodyTabs[i].SetVisible(true);
            this.m_bodyTabs[i].SetOpacity(i == tab ? 1.0 : 0.45);
            i += 1;
        }
        if tab != 0 && NotEquals(this.m_clothes.Slot(), "") {
            this.m_clothes.Clear();
            this.m_clothes.Restyle();
            this.FillVGrid();
        };
    }

    private func FillSlots(sys: ref<NCNInvScreenSystem>) -> Void {
        this.BeginPane(1);
        this.m_slotsRow.RemoveAllChildren();
        this.SpawnSlot(sys, "primary", 0);
        this.SpawnSlot(sys, "secondary", 1);
        this.m_takeBack.SetVisible(NotEquals(this.m_selectedSlot, "") && sys.MayTakeBack(this.m_selectedSlot));
        this.EndPane();
    }

    private func SpawnSlot(sys: ref<NCNInvScreenSystem>, slot: String, index: Int32) -> Void {
        let frame = new inkCanvas();
        frame.SetName(StringToName("slot:" + slot));
        frame.SetSize(Vector2(300.0, 214.0));
        frame.SetInteractive(true);
        let selected: Bool = Equals(slot, this.m_selectedSlot);
        let tint: HDRColor = new HDRColor(0.06, 0.08, 0.10, 1.0);
        if selected { tint = new HDRColor(0.10, 0.35, 0.45, 1.0); };
        this.AddBackground(frame, tint, 1.0);
        frame.RegisterToCallback(n"OnRelease", this, n"OnSlotRelease");
        frame.Reparent(this.m_slotsRow);
        if NotEquals(this.m_selectedSlot, "") && !selected { frame.SetOpacity(0.5); };

        let row: NCNInvRow;
        if !sys.FindRow(slot, row) {
            this.AddText(frame, n"Label", 24, new HDRColor(0.50, 0.55, 0.60, 1.0), 16.0, 12.0).SetText(slot);
            this.AddText(frame, n"Empty", 24, new HDRColor(0.64, 0.70, 0.76, 1.0), 16.0, 100.0).SetText("-- empty --");
            return;
        };

        let data: wref<gameItemData> = this.InstanceOnNpc(row.item);
        let held: Bool = IsDefined(data);
        // NOT ON THE BODY: a cast NPC's record gun before their first draw, or a row with nobody here.
        // The card is built from the record, the chrome pane's route, so it keeps its icon.
        if !held {
            let dry: ref<gameItemData> = this.DryItem(row.item);
            if IsDefined(dry) {
                ArrayPush(this.Refs().dry, dry);   // the only owner
                data = dry;
            };
        };
        let display: ref<InventoryItemDisplayController>;
        if IsDefined(data) { display = this.SpawnCard(frame, data, this.m_npc, index, true); };
        if IsDefined(display) {
            display.RegisterToCallback(n"OnRelease", this, n"OnSlotCardRelease");
            this.AddText(frame, n"Label", 20, new HDRColor(0.50, 0.55, 0.60, 1.0), 220.0, 8.0).SetText(slot);
            let own: String = "";
            if sys.IsTheirOwn(row) { own = "their own"; } else { if !held { own = "on file"; }; };
            if NotEquals(own, "") {
                this.AddText(frame, n"Own", 20, new HDRColor(0.64, 0.70, 0.76, 1.0), 220.0, 34.0).SetText(own);
            };
        } else {
            let note: String = " (on file)";
            if sys.IsTheirOwn(row) { note = " (their own)"; };
            this.AddText(frame, n"Label", 24, new HDRColor(0.50, 0.55, 0.60, 1.0), 16.0, 12.0).SetText(slot);
            this.AddText(frame, n"Name", 26, new HDRColor(0.92, 0.95, 0.98, 1.0), 16.0, 80.0).SetText(row.name);
            this.AddText(frame, n"Tier", 22, new HDRColor(0.64, 0.70, 0.76, 1.0), 16.0, 130.0).SetText(row.tier + note);
        };
    }

    // The cell for card `index` of a grid: a new row every `perRow`, the last row otherwise.
    public func CellParent(grid: wref<inkVerticalPanel>, index: Int32, perRow: Int32) -> wref<inkHorizontalPanel> {
        let onRow: Int32 = index - (index / perRow) * perRow;
        if onRow == 0 || grid.GetNumChildren() == 0 {
            let row = new inkHorizontalPanel();
            row.SetName(n"Row");
            row.SetChildMargin(inkMargin(0.0, 0.0, 12.0, 12.0));
            row.SetInteractive(true);
            row.Reparent(grid);
            return row;
        };
        return grid.GetWidgetByIndex(grid.GetNumChildren() - 1) as inkHorizontalPanel;
    }

    private func FillCarrying(sys: ref<NCNInvScreenSystem>) -> Void {
        this.BeginPane(2);
        this.m_carryGrid.RemoveAllChildren();
        let rows: array<NCNInvRow> = sys.GetRows();
        let eddies: Int32 = 0;
        let n: Int32 = 0;
        let i: Int32 = 0;
        while i < ArraySize(rows) {
            let row: NCNInvRow = rows[i];
            if Equals(row.slot, "") {
                if Equals(row.item, "Items.money") {
                    eddies += row.qty;
                } else {
                    this.SpawnCarried(row, this.CellParent(this.m_carryGrid, n, 7));
                    n += 1;
                };
            };
            i += 1;
        }
        let figure: String = "";
        if eddies > 0 { figure = "$ " + IntToString(eddies) + " on them"; };
        this.m_eddies.SetText(figure);
        this.EndPane();
    }

    private func SpawnCarried(row: NCNInvRow, cell: wref<inkHorizontalPanel>) -> Void {
        let data: wref<gameItemData> = this.InstanceOnNpc(row.item);
        if IsDefined(data) {
            let display = this.SpawnCard(cell, data, this.m_npc, -1, false);
            if IsDefined(display) {
                display.RegisterToCallback(n"OnRelease", this, n"OnCarryCardRelease");
            };
            return;
        };
        let tile = new inkCanvas();
        tile.SetName(StringToName("carry:" + row.item));
        tile.SetSize(Vector2(216.0, 194.0));
        tile.SetInteractive(true);
        this.AddBackground(tile, new HDRColor(0.06, 0.08, 0.10, 1.0), 1.0);
        this.AddText(tile, n"Name", 24, new HDRColor(0.92, 0.95, 0.98, 1.0), 12.0, 14.0).SetText(row.name);
        this.AddText(tile, n"Qty", 24, new HDRColor(0.64, 0.70, 0.76, 1.0), 12.0, 140.0).SetText("x" + IntToString(row.qty) + " (on file)");
        tile.RegisterToCallback(n"OnRelease", this, n"OnCarryTileRelease");
        tile.Reparent(cell);
    }

    private func FillVGrid() -> Void {
        this.m_vSig = this.VSig();
        this.m_vGrid.RemoveAllChildren();
        ArrayClear(this.m_vItems);
        let arming: Bool = NotEquals(this.m_selectedSlot, "");
        let picking: Bool = arming || NotEquals(this.m_clothes.Slot(), "");
        let rightTitle: String = "V";
        if arming { rightTitle = "V -- pick a weapon for " + this.m_selectedSlot; };
        if NotEquals(this.m_clothes.Slot(), "") { rightTitle = "V -- pick clothes for " + this.m_clothes.Slot(); };
        this.m_rightTitle.SetText(rightTitle);
        // The selected tab is the bright one; while picking a weapon the tabs do not apply.
        let t: Int32 = 0;
        while t < ArraySize(this.m_tabWidgets) {
            if IsDefined(this.m_tabWidgets[t]) {
                let tint: HDRColor = new HDRColor(0.35, 0.90, 1.0, 1.0);
                let opacity: Float = 1.0;
                if !picking && t == this.m_tab { tint = new HDRColor(1.0, 0.78, 0.22, 1.0); };
                if picking { opacity = 0.35; };
                this.m_tabWidgets[t].SetTintColor(tint);
                this.m_tabWidgets[t].SetOpacity(opacity);
            };
            t += 1;
        }

        let all: array<wref<gameItemData>> = this.CollectV(arming);
        let size: Int32 = NCNInvScreenPopup.PageSize();
        this.m_pageCount = (ArraySize(all) + size - 1) / size;
        if this.m_pageCount < 1 { this.m_pageCount = 1; };
        if this.m_page >= this.m_pageCount { this.m_page = this.m_pageCount - 1; };
        if this.m_page < 0 { this.m_page = 0; };

        let start: Int32 = this.m_page * size;
        let i: Int32 = start;
        while i < ArraySize(all) && i < start + size {
            let cell: wref<inkHorizontalPanel> = this.CellParent(this.m_vGrid, i - start, 5);
            let display = this.SpawnCard(cell, all[i], this.GetPlayer(), -1, false, true);
            if IsDefined(display) {
                display.RegisterToCallback(n"OnRelease", this, n"OnVCardRelease");
            };
            i += 1;
        }
        this.m_pageText.SetText("page " + IntToString(this.m_page + 1) + " / " + IntToString(this.m_pageCount)
            + "   (" + IntToString(ArraySize(all)) + " items)");
    }

    // What V may hand over (npc-equipment-panel.md §5), then the tab.
    private func CollectV(weaponsOnly: Bool) -> array<wref<gameItemData>> {
        let out: array<wref<gameItemData>>;
        let carried: array<wref<gameItemData>>;
        GameInstance.GetTransactionSystem(this.GetGame()).GetItemList(this.GetPlayer(), carried);
        let i: Int32 = 0;
        while i < ArraySize(carried) {
            let d: wref<gameItemData> = carried[i];
            if this.MayCross(d) && (weaponsOnly ? d.HasTag(n"Weapon") : this.InTab(d)) && this.m_clothes.Fits(d) {
                ArrayPush(out, d);
            };
            i += 1;
        }
        return out;
    }

    // MIRRORS companion/Inventory WhyStays. The hand-over refuses again, but a tile the bridge rejects is a
    // button that lies.
    private func MayCross(d: wref<gameItemData>) -> Bool {
        // Eddies are a balance, not goods (docs/design/npc-money.md).
        if d.HasTag(n"Currency") {
            return false;
        };
        if d.HasTag(n"Quest") || d.HasTag(n"UnequipRestricted") || d.HasTag(n"HideInBackpackUI") || d.HasTag(n"Cyberware") {
            return false;
        };
        if WeaponObject.IsFists(d.GetID()) || WeaponObject.IsCyberwareWeapon(d.GetID()) {
            return false;
        };
        let id: String = TDBID.ToStringDEBUG(ItemID.GetTDBID(d.GetID()));
        if StrContains(id, "Cutscene") { return false; };
        return !EquipmentSystem.GetInstance(this.GetPlayer()).IsEquipped(this.GetPlayer(), d.GetID());
    }

    private func InTab(d: wref<gameItemData>) -> Bool {
        switch this.m_tab {
            case 1: return d.HasTag(n"Weapon");
            case 2: return ItemCategoryFliter.IsOfCategoryType(ItemFilterCategory.Clothes, d);
            case 3: return ItemCategoryFliter.IsOfCategoryType(ItemFilterCategory.Consumables, d);
            case 4: return ItemCategoryFliter.IsOfCategoryType(ItemFilterCategory.Junk, d);
            default: return true;
        };
    }

    // The instance on the body whose record is the row's -- the card needs a gameItemData. Compared
    // by id, not by name: a record Armory cloned at runtime has no name ToStringDEBUG can spell.
    // A gameItemData built from a RECORD, owned by nobody -- CDPR's own path for showing an item the
    // viewer does not have (crafting previews a recipe's output this way). Cyberware needs it because
    // an NPC holds no cyberware items at all, so InstanceOnNpc below can never find one.
    //
    // `SkipActivityLog` is set inside it, which is why this does not spam the player's item feed.
    // RETURNS A STRONG ref, AND THE CALLER MUST KEEP IT. GetDryGameItemData creates a fresh
    // gameItemData registered with nothing -- no inventory, no transaction system -- so the only
    // owner is whoever holds it. Returned as a wref it died before FillChrome could read it, and
    // every card fell through to text. Every CDPR caller keeps it in a strong field
    // (craftingPanelController.m_selectedItemGameData, UIInventoryItem.m_recipeItemData); a
    // UIInventoryItem does NOT rescue it, because its m_realItemData is itself a wref.
    private func DryItem(path: String) -> ref<gameItemData> {
        let none: ref<gameItemData>;
        if !IsDefined(this.m_mgr) { return none; };
        let rec: wref<Item_Record> = TweakDBInterface.GetItemRecord(TDBID.Create(path));
        if !IsDefined(rec) { return none; };
        // Quality() CAN BE NULL and .Type() on it takes the whole Refresh down with it. Common is
        // the overload's own default, and it only matters for a record whose quality is Random.
        let quality: gamedataQuality = gamedataQuality.Common;
        if IsDefined(rec.Quality()) { quality = rec.Quality().Type(); };
        // GetPlayer() inline, as line 216 already does -- an intermediate with a guessed type would
        // be a compile error, and one of those drops the WHOLE file, not just this pane.
        return InventoryDataManagerV2.GetDryGameItemData(rec, this.m_mgr.GetInventoryManager(),
                                                        this.GetPlayer(), quality);
    }

    public func InstanceOnNpc(path: String) -> wref<gameItemData> {
        let none: wref<gameItemData>;
        if !IsDefined(this.m_npc) { return none; };
        let wanted: Uint64 = TDBID.ToNumber(TDBID.Create(path));
        let carried: array<wref<gameItemData>>;
        GameInstance.GetTransactionSystem(this.GetGame()).GetItemList(this.m_npc, carried);
        let i: Int32 = 0;
        while i < ArraySize(carried) {
            if TDBID.ToNumber(ItemID.GetTDBID(carried[i].GetID())) == wanted {
                return carried[i];
            };
            i += 1;
        }
        return none;
    }

    // `forVGrid`: V's page is rebuilt on every flip, so its wrappers live in their own array.
    public func SpawnCard(parent: wref<inkCompoundWidget>, data: wref<gameItemData>, owner: wref<GameObject>, slotIndex: Int32, asWeapon: Bool, opt forVGrid: Bool) -> ref<InventoryItemDisplayController> {
        let none: ref<InventoryItemDisplayController>;
        let widget: wref<inkWidget> = this.GetGameController().SpawnFromExternal(parent,
            r"base\\gameplay\\gui\\common\\components\\slots.inkwidget", n"itemDisplay");
        if !IsDefined(widget) { return none; };
        let display = widget.GetController() as InventoryItemDisplayController;
        if !IsDefined(display) { return none; };
        let item: ref<UIInventoryItem> = UIInventoryItem.Make(owner, data, this.m_mgr);
        if forVGrid {
            ArrayPush(this.m_vItems, item);
        } else {
            ArrayPush(this.Refs().items, item);
        };
        if asWeapon {
            display.Setup(item, gamedataEquipmentArea.Weapon, "", slotIndex, this.m_ctx);
        } else {
            display.Setup(item, this.m_ctx);
        };
        widget.SetInteractive(true);
        display.RegisterToCallback(n"OnHoverOver", this, n"OnCardHoverOver");
        display.RegisterToCallback(n"OnHoverOut", this, n"OnCardHoverOut");
        return display;
    }

// ================================================ Clicks =============================================================

    private func ItemOf(evt: ref<inkPointerEvent>) -> wref<UIInventoryItem> {
        let none: wref<UIInventoryItem>;
        let display = evt.GetCurrentTarget().GetController() as InventoryItemDisplayController;
        if !IsDefined(display) { return none; };
        return display.GetUIInventoryItem();
    }

    private static func PathOf(item: wref<UIInventoryItem>) -> String {
        return TDBID.ToStringDEBUG(ItemID.GetTDBID(item.GetID()));
    }

    protected cb func OnButtonRelease(evt: ref<inkPointerEvent>) -> Bool {
        if !evt.IsAction(n"click") { return false; };
        let name: String = NameToString(evt.GetCurrentTarget().GetName());
        if Equals(name, "prev") { this.m_page -= 1; this.FillVGrid(); return true; };
        if Equals(name, "next") { this.m_page += 1; this.FillVGrid(); return true; };
        if Equals(name, "takeback") {
            let sys = NCNInvScreen.Sys(this.GetGame());
            if NotEquals(this.m_selectedSlot, "") && IsDefined(sys) && sys.MayTakeBack(this.m_selectedSlot) {
                this.Act("disarm:" + this.m_selectedSlot);
            };
            return true;
        };
        if StrBeginsWith(name, "body") { this.ShowBody(StringToInt(StrRight(name, 1))); return true; };
        if StrBeginsWith(name, "tab") {
            this.m_tab = StringToInt(StrRight(name, 1));
            this.m_page = 0;
            this.FillVGrid();
            return true;
        };
        return false;
    }

    private func SelectSlot(slot: String) -> Void {
        // Clicking the selected slot again deselects it, so there is always a way back.
        this.m_selectedSlot = Equals(slot, this.m_selectedSlot) ? "" : slot;
        this.m_clothes.Clear();   // one selection at a time
        // Picking is from V's weapons: on the Weapons tab (1), so the grid stays there once armed.
        if NotEquals(this.m_selectedSlot, "") { this.m_tab = 1; };
        this.m_page = 0;
        let sys = NCNInvScreen.Sys(this.GetGame());
        if IsDefined(sys) { this.FillSlots(sys); };
        this.m_clothes.Restyle();
        this.FillVGrid();
    }

    protected cb func OnSlotRelease(evt: ref<inkPointerEvent>) -> Bool {
        if !evt.IsAction(n"click") { return false; };
        // Only a hit on the frame itself: a click on the card inside has its own handler, and this
        // one would toggle the selection straight back if the event reached both.
        let target: wref<inkWidget> = evt.GetTarget();
        if !IsDefined(target) || NotEquals(target.GetName(), evt.GetCurrentTarget().GetName()) { return false; };
        let name: String = NameToString(evt.GetCurrentTarget().GetName());
        let left: String;
        let slot: String;
        if StrSplitFirst(name, ":", left, slot) { this.SelectSlot(slot); };
        return true;
    }

    protected cb func OnSlotCardRelease(evt: ref<inkPointerEvent>) -> Bool {
        if !evt.IsAction(n"click") { return false; };
        let display = evt.GetCurrentTarget().GetController() as InventoryItemDisplayController;
        if IsDefined(display) {
            this.SelectSlot(display.GetSlotIndex() == 0 ? "primary" : "secondary");
        };
        evt.Handle();
        return true;
    }

    protected cb func OnVCardRelease(evt: ref<inkPointerEvent>) -> Bool {
        if !evt.IsAction(n"click") { return false; };
        let item = this.ItemOf(evt);
        if !IsDefined(item) { return false; };
        let path: String = NCNInvScreenPopup.PathOf(item);
        // no slot picked: clothes still go on, in their own slot, rather than into the bag unseen
        if NotEquals(this.m_clothes.Slot(), "") || (Equals(this.m_selectedSlot, "") && this.m_clothes.CanDress() && item.GetItemData().HasTag(n"Clothing")) {
            this.m_clothes.Clear();
            this.Act("wear:" + path);   // V's item crosses, then is worn (copy-clothes-screen.md §2)
            return true;
        };
        if NotEquals(this.m_selectedSlot, "") {
            if item.GetItemData().HasTag(n"Weapon") {
                let slot: String = this.m_selectedSlot;
                this.m_selectedSlot = "";
                this.Act("arm:" + slot + ":" + path);
            } else {
                this.SetStatus("that is not a weapon");
            };
            return true;
        };
        this.HandOrAsk("hand", item, path);
        return true;
    }

    protected cb func OnCarryCardRelease(evt: ref<inkPointerEvent>) -> Bool {
        if !evt.IsAction(n"click") { return false; };
        let item = this.ItemOf(evt);
        if !IsDefined(item) { return false; };
        this.HandOrAsk("take", item, NCNInvScreenPopup.PathOf(item));
        return true;
    }

    protected cb func OnCarryTileRelease(evt: ref<inkPointerEvent>) -> Bool {
        if !evt.IsAction(n"click") { return false; };
        // A placeholder means no instance on a body here: the DLL answers "not here".
        let name: String = NameToString(evt.GetCurrentTarget().GetName());
        let left: String;
        let path: String;
        if StrSplitFirst(name, ":", left, path) { this.Act("take:" + path + ":1"); };
        return true;
    }

    // One of a kind moves at once; a stack asks how many through the game's own picker.
    private func HandOrAsk(verb: String, item: wref<UIInventoryItem>, path: String) -> Void {
        let qty: Int32 = item.GetItemData().GetQuantity();
        if qty <= 1 {
            this.Act(verb + ":" + path + ":1");
            return;
        };
        this.OpenPicker(item, verb, path, qty);
    }

// ================================================ Hover ==============================================================

    protected cb func OnCardHoverOver(evt: ref<inkPointerEvent>) -> Bool {
        this.ShowTooltip(this.ItemOf(evt));
        return false;
    }

    protected cb func OnCardHoverOut(evt: ref<inkPointerEvent>) -> Bool {
        if IsDefined(this.m_tooltip) { this.m_tooltip.SetVisible(false); };
        return false;
    }

    private func ShowTooltip(item: wref<UIInventoryItem>) -> Void {
        if !IsDefined(item) { return; };
        if !IsDefined(this.m_tooltipCtrl) {
            let w: wref<inkWidget> = this.GetGameController().SpawnFromExternal(this.m_tooltipHost,
                r"base\\gameplay\\gui\\common\\tooltip\\tooltipslibrary_4k.inkwidget", n"itemTooltip");
            if !IsDefined(w) { return; };
            this.m_tooltip = w;
            this.m_tooltipCtrl = w.GetController() as AGenericTooltipController;
            if !IsDefined(this.m_tooltipCtrl) { return; };
        };
        // InventoryTooltipData, as craftingPopupController feeds its bare itemTooltip. A UIInventoryItemTooltipWrapper
        // takes the NEW_ layout, whose modules spawn async under a gameuiTooltipsManager we do not have: every item
        // then showed the widget's placeholder ("Face", "Tier 1").
        if !IsDefined(this.m_invData) {
            this.m_invData = new InventoryDataManagerV2();
            this.m_invData.Initialize(this.GetPlayer() as PlayerPuppet);
        };
        let data: InventoryItemData = this.m_invData.GetInventoryItemData(item.GetOwner(), item.GetItemData());
        this.m_tooltipCtrl.SetData(this.m_invData.GetTooltipDataForInventoryItem(data, false));
        this.m_tooltip.SetVisible(true);
    }

// ================================================ Picker =============================================================

    private func OpenPicker(item: wref<UIInventoryItem>, verb: String, path: String, max: Int32) -> Void {
        if IsDefined(this.m_pickerToken) { return; };
        this.m_pendingVerb = verb;
        this.m_pendingPath = path;
        let data = new QuantityPickerPopupData();
        data.notificationName = n"base\\gameplay\\gui\\widgets\\notifications\\item_quantity_picker.inkwidget";
        data.isBlocking = true;
        data.useCursor = true;
        data.queueName = n"modal_popup";
        data.maxValue = max;
        data.inventoryItem = item;
        data.actionType = Equals(verb, "hand") ? QuantityPickerActionType.TransferToStorage : QuantityPickerActionType.TransferToPlayer;
        this.m_pickerToken = this.GetGameController().ShowGameNotification(data);
        if !IsDefined(this.m_pickerToken) {
            this.SetStatus("the quantity picker did not open");
            return;
        };
        this.m_pickerToken.RegisterListener(this, n"OnPickerClosed");
    }

    protected cb func OnPickerClosed(data: ref<inkGameNotificationData>) -> Bool {
        this.m_pickerToken = null;
        let closeData = data as QuantityPickerPopupCloseData;
        if IsDefined(closeData) && closeData.choosenQuantity > 0 && NotEquals(this.m_pendingVerb, "") {
            this.Act(this.m_pendingVerb + ":" + this.m_pendingPath + ":" + IntToString(closeData.choosenQuantity));
        };
        this.m_pendingVerb = "";
        this.m_pendingPath = "";
        return false;
    }
}

// The rows, the queue and the state, so CET can drive it without holding the popup.
public class NCNInvScreenSystem extends ScriptableSystem {
    private let m_popup: ref<NCNInvScreenPopup>;
    private let m_npcId: String;
    private let m_eid: Uint64;   // the body the DLL opened the screen on; 0 = none
    private let m_name: String;
    private let m_subtitle: String;
    private let m_rows: array<NCNInvRow>;
    private let m_open: Bool;

    public func GetEid() -> Uint64 { return this.m_eid; }
    public func GetName() -> String { return this.m_name; }
    public func GetSubtitle() -> String { return this.m_subtitle; }
    public func GetNpcId() -> String { return this.m_npcId; }
    public func GetRows() -> array<NCNInvRow> { return this.m_rows; }

    // Their own gun, filed at promotion or granted by their record: never V's (npc-weapon-handoff.md §4c).
    public func IsTheirOwn(row: NCNInvRow) -> Bool {
        return Equals(row.source, "own") || Equals(row.source, "record");
    }

    // Only V's gun or a copy V gave comes back; taking their own would hand V nothing and cost them it.
    public func MayTakeBack(slot: String) -> Bool {
        let row: NCNInvRow;
        return this.FindRow(slot, row) && !this.IsTheirOwn(row);
    }

    public func FindRow(slot: String, out row: NCNInvRow) -> Bool {
        let i: Int32 = 0;
        while i < ArraySize(this.m_rows) {
            if Equals(this.m_rows[i].slot, slot) {
                row = this.m_rows[i];
                return true;
            };
            i += 1;
        }
        return false;
    }

    // One pane's rows from the DLL, in place of the ones it had; "all" replaces every row.
    public func Pull(pane: String) -> Void {
        let fresh: array<NCNInvRow> = this.ParseRows(NCN_ReadInvScreenRows(pane));
        if Equals(pane, "all") {
            this.m_rows = fresh;
            return;
        };
        let kept: array<NCNInvRow>;
        for row in this.m_rows {
            if NotEquals(NCNInvScreenSystem.PaneOf(row.slot), pane) { ArrayPush(kept, row); };
        }
        for row in fresh { ArrayPush(kept, row); }
        this.m_rows = kept;
    }

    // Which pane a row belongs to, by its slot field: "" carried, "cw" chrome, "cl:" clothes, else a weapon slot.
    public static func PaneOf(slot: String) -> String {
        if Equals(slot, "") { return "carry"; };
        if Equals(slot, "cw") { return "chrome"; };
        if StrBeginsWith(slot, "cl:") { return "clothes"; };
        return "slots";
    }

    // "slot|item|qty|name|tier|source[|state];..." -- packed by the DLL's phone/InvScreen, parsed nowhere else.
    private func ParseRows(packed: String) -> array<NCNInvRow> {
        let rows: array<NCNInvRow>;
        let rest: String = packed;
        while IsStringValid(rest) {
            let entry: String;
            let tail: String;
            if !StrSplitFirst(rest, ";", entry, tail) {
                entry = rest;
                tail = "";
            };
            rest = tail;
            let f: array<String> = this.Fields(entry);
            if ArraySize(f) >= 5 {
                let source: String = "";
                if ArraySize(f) >= 6 { source = f[5]; };
                let state: String = "";
                if ArraySize(f) >= 7 { state = f[6]; };
                ArrayPush(rows, new NCNInvRow(f[0], f[1], StringToInt(f[2]), f[3], f[4], source, state));
            };
        }
        return rows;
    }

    private func Fields(entry: String) -> array<String> {
        let out: array<String>;
        let rest: String = entry;
        let left: String;
        let right: String;
        while StrSplitFirst(rest, "|", left, right) {
            ArrayPush(out, left);
            rest = right;
        }
        ArrayPush(out, rest);
        return out;
    }

    // The hub opens on our page (NCNInventoryPage.reds), which draws itself and attaches; until then "requested".
    public func Open(npcId: String, eid: String, name: String, subtitle: String) -> Bool {
        if this.m_open { return false; };
        this.m_npcId = npcId;
        this.m_eid = StringToUint64(eid);
        this.m_name = name;
        this.m_subtitle = subtitle;
        ArrayClear(this.m_rows);   // the page pulls them as it draws
        this.m_open = true;
        NCNInvPage.Open();
        return true;
    }

    public func IsOpen() -> Bool { return this.m_open; }

    public func Attach(page: ref<NCNInvScreenPopup>) -> Void { this.m_popup = page; }
    public func Page() -> ref<NCNInvScreenPopup> { return this.m_popup; }

    public func Worn() -> Void {
        if IsDefined(this.m_popup) { this.m_popup.Worn(); };
    }

    public func NotifyClosed() -> Void {
        this.m_open = false;
        this.m_popup = null;
    }

    // The hub's own close; its uninitialize detaches the page, which tells the DLL.
    public func Close() -> Void {
        if this.m_open { NCNInvPage.CloseHub(); };
        this.m_popup = null;
        this.m_open = false;
    }

    public func State() -> String {
        if !this.m_open { return "closed"; };
        if IsDefined(this.m_popup) && this.m_popup.IsShown() { return "shown"; };
        return "requested";
    }
}

public final class NCNInvScreen {
    public static func Sys(game: GameInstance) -> ref<NCNInvScreenSystem> {
        return GameInstance.GetScriptableSystemsContainer(game).Get(n"NCNInvScreenSystem") as NCNInvScreenSystem;
    }
}

// --- Globals, called by the DLL (rtti/Natives_InvScreen.cpp) ---

public static func NCN_ScreenOpen(npcId: String, eid: String, name: String, subtitle: String) -> Bool {
    let sys = NCNInvScreen.Sys(GetGameInstance());
    if IsDefined(sys) { return sys.Open(npcId, eid, name, subtitle); };
    return false;
}

// A wear landed on the body the screen is open on: redraw its clothes.
public static func NCN_ScreenWorn() -> Void {
    let sys = NCNInvScreen.Sys(GetGameInstance());
    if IsDefined(sys) { sys.Worn(); };
}

// "shown" | "requested" | "closed"
public static func NCN_ScreenState() -> String {
    let sys = NCNInvScreen.Sys(GetGameInstance());
    if IsDefined(sys) { return sys.State(); };
    return "closed";
}

public static func NCN_ScreenClose() -> Void {
    let sys = NCNInvScreen.Sys(GetGameInstance());
    if IsDefined(sys) { sys.Close(); };
}
