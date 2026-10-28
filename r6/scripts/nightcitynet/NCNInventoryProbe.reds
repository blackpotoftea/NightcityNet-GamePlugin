// NCNInventoryProbe.reds — phase 0 of the NPC inventory screen (docs/design/npc-equipment-panel.md §6).
//
// THREE QUESTIONS, ONE POPUP. Does a vanilla item card, spawned into a CODE-BUILT Codeware popup with
// the cursor on, draw, hover and click (0.1); does the game's own quantity picker open over that popup
// and hand its answer back (0.2); does the bare itemTooltip draw with no gameuiTooltipsManager in the
// tree (0.3). Nothing here is the screen -- it is the gate the screen's design rests on.
//
// Driven from CET like NCNInput: Game.NCN_InvProbeOpen() / NCN_InvProbePoll() / NCN_InvProbeIsOpen()
// / NCN_InvProbeClose(). Every event the popup sees is a line the Lua side pulls into probe.log, so
// the answer is read off the log, not off the screen.
//
// If launch shows a redscript compile error: delete r6\scripts\nightcitynet\NCNInventoryProbe.reds and
// check r6\logs\redscript_rCURRENT.log. The Lua side reports "not compiled"; nothing else depends on it.

import Codeware.UI.*

public class NCNInvProbePopup extends InGamePopup {
    private let m_cards: wref<inkHorizontalPanel>;
    private let m_tooltipHost: wref<inkCanvas>;
    private let m_status: wref<inkText>;
    private let m_ctx: ref<ItemDisplayContextData>;
    private let m_mgr: ref<UIInventoryItemsManager>;
    private let m_items: array<ref<UIInventoryItem>>;      // the cards hold wrefs; these keep them alive
    private let m_tooltip: wref<inkWidget>;
    private let m_tooltipCtrl: wref<AGenericTooltipController>;
    private let m_pickerToken: ref<inkGameNotificationToken>;

    // The cursor is the whole point: the base returns false.
    public func UseCursor() -> Bool { return true; }
    // Our own queue, so the text box's queue is never the reason this did not show.
    public func GetQueueName() -> CName { return n"ncn_inv_probe"; }

    protected cb func OnCreate() {
        super.OnCreate();
        if IsDefined(this.m_vignette) { this.m_vignette.SetVisible(false); };

        this.m_container.SetSize(Vector2(1400.0, 620.0));
        this.m_container.SetMargin(inkMargin(0.0, 0.0, 0.0, 0.0));
        this.m_container.SetInteractive(true);

        let bg = new inkImage();
        bg.SetName(n"Background");
        bg.SetAnchor(inkEAnchor.Fill);
        bg.SetAtlasResource(r"base\\gameplay\\gui\\common\\shapes\\atlas_shapes_sync.inkatlas");
        bg.SetTexturePart(n"rect_shape_bg");
        bg.SetNineSliceScale(true);
        bg.SetTintColor(new HDRColor(0.02, 0.03, 0.05, 1.0));
        bg.SetOpacity(0.94);
        bg.Reparent(this.m_container);

        let font = "base\\gameplay\\gui\\fonts\\raj\\raj.inkfontfamily";
        let title = new inkText();
        title.SetName(n"Title");
        title.SetFontFamily(font, n"Medium");
        title.SetFontSize(30);
        title.SetLetterCase(textLetterCase.UpperCase);
        title.SetTintColor(new HDRColor(1.0, 0.78, 0.22, 1.0));
        title.SetText("NCN inventory probe -- hover the cards, click the stack, Esc closes");
        title.SetAnchor(inkEAnchor.TopLeft);
        title.SetMargin(inkMargin(30.0, 20.0, 0.0, 0.0));
        title.Reparent(this.m_container);

        let cards = new inkHorizontalPanel();
        cards.SetName(n"Cards");
        cards.SetAnchor(inkEAnchor.TopLeft);
        cards.SetMargin(inkMargin(30.0, 80.0, 0.0, 0.0));
        cards.SetChildMargin(inkMargin(0.0, 0.0, 24.0, 0.0));
        cards.SetInteractive(true);
        cards.Reparent(this.m_container);
        this.m_cards = cards;

        // The tooltip lands to the right of the cards; the library sizes it, so the host is a bare anchor.
        let host = new inkCanvas();
        host.SetName(n"TooltipHost");
        host.SetAnchor(inkEAnchor.TopLeft);
        host.SetMargin(inkMargin(560.0, 60.0, 0.0, 0.0));
        host.SetSize(Vector2(10.0, 10.0));
        host.SetInteractive(false);
        host.Reparent(this.m_container);
        this.m_tooltipHost = host;

        let status = new inkText();
        status.SetName(n"Status");
        status.SetFontFamily(font, n"Medium");
        status.SetFontSize(24);
        status.SetTintColor(new HDRColor(0.64, 0.70, 0.76, 1.0));
        status.SetText("waiting for a hover");
        status.SetAnchor(inkEAnchor.BottomLeft);
        status.SetAnchorPoint(Vector2(0.0, 1.0));
        status.SetMargin(inkMargin(30.0, 0.0, 0.0, 20.0));
        status.Reparent(this.m_container);
        this.m_status = status;
    }

    protected cb func OnInitialize() {
        super.OnInitialize();
        // m_closeAction stays "cancel": the base closing on Esc is one of the answers.
        this.m_ctx = ItemDisplayContextData.Make(this.GetPlayer(), ItemDisplayContext.Backpack);
        this.m_mgr = UIInventoryItemsManager.Make(this.GetPlayer(),
            GameInstance.GetTransactionSystem(this.GetGame()),
            UIScriptableSystem.GetInstance(this.GetGame()));
        this.SpawnCards();
    }

    protected cb func OnShow() {
        super.OnShow();
        this.Log("popup shown");
    }

    protected cb func OnHide() {
        super.OnHide();
        this.Log("popup hidden");
        let sys = NCNInvProbe.Sys(this.GetGame());
        if IsDefined(sys) { sys.NotifyClosed(); };
    }

    // The world stays live behind the probe, as behind the text box.
    protected func SetTimeDilation() {}
    protected func ResetTimeDilation() {}
    protected func SetBackgroundBlur() {}
    protected func ResetBackgroundBlur() {}
    protected func SetUIContext() {
        GameInstance.GetUISystem(this.GetGame()).PushGameContext(UIGameContext.ModalPopup);
    }
    protected func ResetUIContext() {
        GameInstance.GetUISystem(this.GetGame()).PopGameContext(UIGameContext.ModalPopup);
    }

    public func IsShown() -> Bool {
        return IsDefined(this.m_notificationData);
    }

    private func Log(line: String) -> Void {
        let sys = NCNInvProbe.Sys(this.GetGame());
        if IsDefined(sys) { sys.Log(line); };
        if IsDefined(this.m_status) { this.m_status.SetText(line); };
    }

// ================================================ Cards ==============================================================

    // One weapon and one stack off V, said which -- a probe that seeds itself is a check that cannot fail.
    private func SpawnCards() -> Void {
        let ts = GameInstance.GetTransactionSystem(this.GetGame());
        let carried: array<wref<gameItemData>>;
        ts.GetItemList(this.GetPlayer(), carried);

        let weapon: wref<gameItemData>;
        let stack: wref<gameItemData>;
        let i: Int32 = 0;
        while i < ArraySize(carried) {
            let d: wref<gameItemData> = carried[i];
            if !IsDefined(weapon) && d.HasTag(n"Weapon") && !d.HasTag(n"Quest") && !WeaponObject.IsFists(d.GetID()) {
                weapon = d;
            };
            if !IsDefined(stack) && !d.HasTag(n"Weapon") && !d.HasTag(n"Quest") && !d.HasTag(n"HideInBackpackUI")
            && d.GetQuantity() > 1 {
                stack = d;
            };
            i += 1;
        }
        this.Log("V holds " + IntToString(ArraySize(carried)) + " item kind(s)");

        if IsDefined(weapon) {
            this.SpawnCard(n"weaponDisplay", weapon, true);
        } else {
            this.Log("no weapon on V -- the weaponDisplay card is not spawned");
        };
        if IsDefined(stack) {
            this.SpawnCard(n"itemDisplay", stack, false);
        } else {
            this.Log("no stack on V (qty > 1, not a weapon) -- the itemDisplay card is not spawned");
        };
    }

    // Two Setup shapes on purpose: NCA's five-arg one for the weapon, the vendor panels' two-arg one
    // for the stack -- whichever draws is the one the screen uses.
    private func SpawnCard(lib: CName, data: wref<gameItemData>, asWeapon: Bool) -> Void {
        let widget: wref<inkWidget> = this.GetGameController().SpawnFromExternal(this.m_cards,
            r"base\\gameplay\\gui\\common\\components\\slots.inkwidget", lib);
        if !IsDefined(widget) {
            this.Log("SpawnFromExternal " + NameToString(lib) + " -> no widget");
            return;
        };
        let display = widget.GetController() as InventoryItemDisplayController;
        if !IsDefined(display) {
            this.Log(NameToString(lib) + " spawned but has no InventoryItemDisplayController");
            return;
        };

        let item: ref<UIInventoryItem> = UIInventoryItem.Make(this.GetPlayer(), data, this.m_mgr);
        ArrayPush(this.m_items, item);
        if asWeapon {
            display.Setup(item, gamedataEquipmentArea.Weapon, "", ArraySize(this.m_items) - 1, this.m_ctx);
        } else {
            display.Setup(item, this.m_ctx);
        };

        widget.SetInteractive(true);
        display.RegisterToCallback(n"OnHoverOver", this, n"OnCardHoverOver");
        display.RegisterToCallback(n"OnHoverOut", this, n"OnCardHoverOut");
        display.RegisterToCallback(n"OnRelease", this, n"OnCardRelease");

        let size: Vector2 = widget.GetSize();
        this.Log("card " + NameToString(lib) + " = " + item.GetName() + " x" + IntToString(data.GetQuantity())
            + " size=" + FloatToStringPrec(size.X, 0) + "x" + FloatToStringPrec(size.Y, 0)
            + " setup=" + (asWeapon ? "area" : "context"));
    }

    private func ItemOf(evt: ref<inkPointerEvent>) -> wref<UIInventoryItem> {
        let none: wref<UIInventoryItem>;
        let display = evt.GetCurrentTarget().GetController() as InventoryItemDisplayController;
        if !IsDefined(display) { return none; };
        return display.GetUIInventoryItem();
    }

    private func NameOf(item: wref<UIInventoryItem>) -> String {
        return IsDefined(item) ? item.GetName() : "?";
    }

// ================================================ Events =============================================================

    protected cb func OnCardHoverOver(evt: ref<inkPointerEvent>) -> Bool {
        let item = this.ItemOf(evt);
        this.Log("hover over: " + this.NameOf(item));
        this.ShowTooltip(item);
        return false;
    }

    protected cb func OnCardHoverOut(evt: ref<inkPointerEvent>) -> Bool {
        this.Log("hover out: " + this.NameOf(this.ItemOf(evt)));
        if IsDefined(this.m_tooltip) { this.m_tooltip.SetVisible(false); };
        return false;
    }

    protected cb func OnCardRelease(evt: ref<inkPointerEvent>) -> Bool {
        if !evt.IsAction(n"click") { return false; };
        let item = this.ItemOf(evt);
        this.Log("click: " + this.NameOf(item));
        if IsDefined(item) && IsDefined(item.GetItemData()) && item.GetItemData().GetQuantity() > 1 {
            this.OpenPicker(item);
        };
        return false;
    }

// =============================================== Tooltip =============================================================

    // Bare: no gameuiTooltipsManager in a code-built tree, so the library item is spawned once and
    // fed directly (craftingPopupController.swift:54-66 does the same).
    private func ShowTooltip(item: wref<UIInventoryItem>) -> Void {
        if !IsDefined(item) { return; };
        if !IsDefined(this.m_tooltipCtrl) {
            let w: wref<inkWidget> = this.GetGameController().SpawnFromExternal(this.m_tooltipHost,
                r"base\\gameplay\\gui\\common\\tooltip\\tooltipslibrary_4k.inkwidget", n"itemTooltip");
            if !IsDefined(w) {
                this.Log("tooltip: SpawnFromExternal itemTooltip -> no widget");
                return;
            };
            this.m_tooltip = w;
            this.m_tooltipCtrl = w.GetController() as AGenericTooltipController;
            if !IsDefined(this.m_tooltipCtrl) {
                this.Log("tooltip: spawned but no AGenericTooltipController");
                return;
            };
            this.Log("tooltip: spawned");
        };
        this.m_tooltipCtrl.SetData(UIInventoryItemTooltipWrapper.Make(item, this.m_ctx));
        this.m_tooltip.SetVisible(true);
        let size: Vector2 = this.m_tooltip.GetSize();
        this.Log("tooltip: data set for " + item.GetName() + " size=" + FloatToStringPrec(size.X, 0) + "x" + FloatToStringPrec(size.Y, 0));
    }

// ================================================ Picker =============================================================

    // The vendor screen's own call (fullscreenVendorGameController.swift:893-909), stacked over our modal.
    private func OpenPicker(item: wref<UIInventoryItem>) -> Void {
        if IsDefined(this.m_pickerToken) {
            this.Log("picker: already open");
            return;
        };
        let data = new QuantityPickerPopupData();
        data.notificationName = n"base\\gameplay\\gui\\widgets\\notifications\\item_quantity_picker.inkwidget";
        data.isBlocking = true;
        data.useCursor = true;
        data.queueName = n"modal_popup";
        data.maxValue = item.GetItemData().GetQuantity();
        data.inventoryItem = item;
        data.actionType = QuantityPickerActionType.TransferToStorage;
        this.m_pickerToken = this.GetGameController().ShowGameNotification(data);
        if !IsDefined(this.m_pickerToken) {
            this.Log("picker: ShowGameNotification -> no token");
            return;
        };
        this.m_pickerToken.RegisterListener(this, n"OnPickerClosed");
        this.Log("picker: opened, max=" + IntToString(data.maxValue));
    }

    protected cb func OnPickerClosed(data: ref<inkGameNotificationData>) -> Bool {
        this.m_pickerToken = null;
        let closeData = data as QuantityPickerPopupCloseData;
        if IsDefined(closeData) {
            this.Log("picker: closed, chosen=" + IntToString(closeData.choosenQuantity));
        } else {
            this.Log("picker: closed with no close data (cancelled)");
        };
        return false;
    }
}

// The state and the log, so CET can read both without holding the popup.
public class NCNInvProbeSystem extends ScriptableSystem {
    private let m_popup: ref<NCNInvProbePopup>;
    private let m_lines: array<String>;
    private let m_open: Bool;

    public func Log(line: String) -> Void {
        ArrayPush(this.m_lines, line);
    }

    public func NotifyClosed() -> Void {
        this.m_open = false;
        this.m_popup = null;
    }

    public func Open() -> Bool {
        if this.m_open { this.Close(); };
        let inkSystem = GameInstance.GetInkSystem();
        if !IsDefined(inkSystem) { this.Log("open: no ink system"); return false; };
        let layer = inkSystem.GetLayer(n"inkHUDLayer");
        if !IsDefined(layer) { this.Log("open: no HUD layer"); return false; };
        let controller = layer.GetGameController() as inkGameController;
        if !IsDefined(controller) { this.Log("open: no HUD game controller"); return false; };
        // Codeware's manager binds in PopupsManager.OnPlayerAttach and drops a request silently while
        // its queue is busy -- NCNInputSystem.Open learned this the hard way.
        let mgr = CustomPopupManager.GetInstance();
        if !IsDefined(mgr) || !mgr.IsInitialized() { this.Log("open: popup manager not initialised"); return false; };

        let popup = new NCNInvProbePopup();
        popup.Open(controller);
        this.m_popup = popup;
        this.m_open = true;
        this.Log("open: requested");
        return true;
    }

    public func Close() -> Void {
        if IsDefined(this.m_popup) { this.m_popup.Close(); };
        this.m_popup = null;
        this.m_open = false;
    }

    // Open AND attached: the request can be dropped by the manager, and then only the widget side knows.
    public func IsOpen() -> Bool {
        return this.m_open && IsDefined(this.m_popup) && this.m_popup.IsShown();
    }

    public func IsRequested() -> Bool {
        return this.m_open;
    }

    // Everything logged since the last poll, "||"-joined (no escape sequence to get wrong across the
    // boundary); empty when nothing happened.
    public func Poll() -> String {
        let out: String = "";
        let i: Int32 = 0;
        while i < ArraySize(this.m_lines) {
            out += (i > 0 ? "||" : "") + this.m_lines[i];
            i += 1;
        }
        ArrayClear(this.m_lines);
        return out;
    }
}

public final class NCNInvProbe {
    public static func Sys(game: GameInstance) -> ref<NCNInvProbeSystem> {
        return GameInstance.GetScriptableSystemsContainer(game).Get(n"NCNInvProbeSystem") as NCNInvProbeSystem;
    }
}

// --- Globals, callable from CET Lua as Game.NCN_InvProbe*() ---

public static func NCN_InvProbeOpen() -> Bool {
    let sys = NCNInvProbe.Sys(GetGameInstance());
    if IsDefined(sys) { return sys.Open(); };
    return false;
}

public static func NCN_InvProbePoll() -> String {
    let sys = NCNInvProbe.Sys(GetGameInstance());
    if IsDefined(sys) { return sys.Poll(); };
    return "";
}

// "shown" while the manager holds the widget, "requested" between Open and attach, "closed" otherwise.
public static func NCN_InvProbeState() -> String {
    let sys = NCNInvProbe.Sys(GetGameInstance());
    if !IsDefined(sys) { return "closed"; };
    if sys.IsOpen() { return "shown"; };
    if sys.IsRequested() { return "requested"; };
    return "closed";
}

public static func NCN_InvProbeClose() -> Void {
    let sys = NCNInvProbe.Sys(GetGameInstance());
    if IsDefined(sys) { sys.Close(); };
}
