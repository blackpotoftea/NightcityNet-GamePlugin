// NCNInventoryPage.reds — the NPC inventory screen as a page of the game's hub menu, and the hooks that give it the
// NPC's 3D preview (docs/design/npc-inventory-preview.md §1-§2, read from NCA Wardrobe Plus 1.0.0).
//
// Every wrap acts only on OUR page name or OUR host (root NCNPreviewHost) and calls the wrapped method in every other
// case, so vanilla's inventory and other mods' pages keep working beside it.

import Codeware.UI.*

public class NCNInvPage {
    public static func Name() -> CName = n"ncn_inv_screen"
    public static func Id() -> Int32 = 7731
    public static func Scene() -> CName = n"ncn_inv"

    public static func Reg() -> ref<NCNInvPageSystem> {
        return GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNInvPageSystem") as NCNInvPageSystem;
    }

    public static func Open() -> Void {
        let reg = NCNInvPage.Reg();
        if IsDefined(reg) { reg.ClearNote(); };
        let evt = new StartHubMenuEvent();
        evt.SetStartMenu(NCNInvPage.Name());
        GameInstance.GetUISystem(GetGameInstance()).QueueEvent(evt);
    }

    public static func CloseHub() -> Void {
        let reg = NCNInvPage.Reg();
        if IsDefined(reg) && IsDefined(reg.Hub()) {
            reg.Hub().QueueBroadcastEvent(new ForceCloseHubMenuEvent());
        };
    }

    public static func Wanted() -> Bool {
        let sys = NCNInvScreen.Sys(GetGameInstance());
        return IsDefined(sys) && sys.IsOpen();
    }
}

// Who is up right now: the hub, the menu's own controller (its "inventory" scene is our scene's template), V's
// inventory puppet, and the preview the host belongs to.
public class NCNInvPageSystem extends ScriptableSystem {
    private let m_hub: wref<MenuHubGameController>;
    private let m_scene: gameuiBaseMenuGameControllerPuppetSceneInfo;   // the menu's "inventory" scene, our template
    private let m_hasScene: Bool;
    private let m_vPuppet: wref<gamePuppet>;
    private let m_preview: wref<NCNInvPreview>;

    public func Hub() -> wref<MenuHubGameController> { return this.m_hub; }
    public func SetHub(hub: wref<MenuHubGameController>) -> Void { this.m_hub = hub; }
    public func HasScene() -> Bool { return this.m_hasScene; }
    public func Scene() -> gameuiBaseMenuGameControllerPuppetSceneInfo { return this.m_scene; }
    public func SetScene(s: gameuiBaseMenuGameControllerPuppetSceneInfo) -> Void { this.m_scene = s; this.m_hasScene = true; }
    public func VPuppet() -> wref<gamePuppet> { return this.m_vPuppet; }
    public func SetVPuppet(p: wref<gamePuppet>) -> Void { this.m_vPuppet = p; }
    public func Preview() -> wref<NCNInvPreview> { return this.m_preview; }
    public func SetPreview(p: wref<NCNInvPreview>) -> Void { this.m_preview = p; }
    // V's figure off while ours shows, by its visible parts and its items' (the gun, its parts, the beard). Not the
    // visibility event: hidden then shown by it, V stayed gone from Inventory (run 2026-10-22). Only what we turned
    // off is turned back on, since some parts are off by design.
    private let m_vOff: array<wref<IComponent>>;

    public func HideV() -> Void {
        if ArraySize(this.m_vOff) > 0 || !IsDefined(this.m_vPuppet) { return; };
        let none: array<TweakDBID>;
        NCNInvPageSystem.FigureOff(this.m_vPuppet, none, this.m_vOff);
        this.AddNote("V's figure off: " + ToString(ArraySize(this.m_vOff)) + " parts");
    }

    // Ours outlives the page in the preview world (the host skips its teardown) and stood in vanilla Inventory where
    // V does (run 2026-10-22): off for good as the page closes. `worn` adds the slots Dress filled.
    private let m_npc: wref<gamePuppet>;
    public func NpcOff(puppet: wref<gamePuppet>, worn: array<TweakDBID>) -> Void {
        if !IsDefined(puppet) { return; };
        this.m_npc = puppet;
        let off: array<wref<IComponent>>;
        NCNInvPageSystem.FigureOff(puppet, worn, off);
        this.AddNote("their figure off: " + ToString(ArraySize(off)) + " parts");
    }

    public func ShowV() -> Void {
        let n = 0;
        for c in this.m_vOff { if IsDefined(c) { c.Toggle(true); n += 1; }; }
        if ArraySize(this.m_vOff) > 0 { this.AddNote("V's figure on: " + ToString(n) + " of " + ToString(ArraySize(this.m_vOff))); };
        ArrayClear(this.m_vOff);
    }

    // Visible parts on and off, V's figure and the last of ours, read back for a check.
    public func VState() -> String {
        return "V " + NCNInvPageSystem.Parts(this.m_vPuppet) + " ours-off=" + ToString(ArraySize(this.m_vOff))
            + " | their figure " + NCNInvPageSystem.Parts(this.m_npc);
    }

    private static func Parts(e: wref<Entity>) -> String {
        if !IsDefined(e) { return "gone"; };
        let on = 0;
        let off = 0;
        for c in e.GetComponents() {
            if IsDefined(c) && c.IsA(n"entIVisualComponent") { if c.IsEnabled() { on += 1; } else { off += 1; }; };
        }
        return "on=" + ToString(on) + " off=" + ToString(off);
    }

    // A figure, what it holds in its items' slots and in `extra`, and their parts (a gun's scope): every visible part off.
    private static func FigureOff(fig: ref<gamePuppet>, extra: array<TweakDBID>, out off: array<wref<IComponent>>) -> Void {
        let ts = GameInstance.GetTransactionSystem(GetGameInstance());
        NCNInvPageSystem.PartsOff(fig, off);
        let items: array<wref<gameItemData>>;
        ts.GetItemList(fig, items);
        for d in items {
            let rec = TweakDBInterface.GetItemRecord(ItemID.GetTDBID(d.GetID()));
            if IsDefined(rec) {
                let slots: array<wref<AttachmentSlot_Record>>;
                rec.PlacementSlots(slots);
                for s in slots { if IsDefined(s) { NCNInvPageSystem.ItemOff(ts, ts.GetItemInSlot(fig, s.GetID()), off); }; }
            };
        }
        for s in NCNInvPreview.GunSlots() { NCNInvPageSystem.ItemOff(ts, ts.GetItemInSlot(fig, s), off); }
        for s in extra { NCNInvPageSystem.ItemOff(ts, ts.GetItemInSlot(fig, s), off); }
    }

    private static func ItemOff(ts: ref<TransactionSystem>, obj: ref<ItemObject>, out off: array<wref<IComponent>>) -> Void {
        if !IsDefined(obj) { return; };
        NCNInvPageSystem.PartsOff(obj, off);
        for s in NCNInvPreview.GunSlots() {
            let part = ts.GetItemInSlot(obj, s);
            if IsDefined(part) && part != obj { NCNInvPageSystem.PartsOff(part, off); };
        }
    }

    private static func PartsOff(e: ref<Entity>, out off: array<wref<IComponent>>) -> Void {
        for c in e.GetComponents() {   // entIVisualComponent: the runtime name; IsA("IVisualComponent") never matches
            if IsDefined(c) && c.IsA(n"entIVisualComponent") && c.IsEnabled() { c.Toggle(false); ArrayPush(off, c); };
        }
    }

    private let m_note: String;
    public func Note() -> String { return this.m_note; }
    public func ClearNote() -> Void { this.m_note = ""; }
    public func AddNote(line: String) -> Void { this.m_note += line + " | "; }
}

// --- The preview host: a canvas carrying an in-game menu controller, whose scene list is ours alone ---

@addMethod(gameuiInGameMenuGameController)
public func NCNIsPreviewHost() -> Bool {
    return IsDefined(this.GetRootWidget()) && Equals(this.GetRootWidget().GetName(), n"NCNPreviewHost");
}

@addMethod(gameuiInGameMenuGameController)
public func NCNInventoryScene(out scene: gameuiBaseMenuGameControllerPuppetSceneInfo) -> Bool {
    for s in this.puppetSceneInfos {
        if Equals(s.sceneName, n"inventory") { scene = s; return true; };
    }
    return false;
}

@addMethod(gameuiInGameMenuGameController)
public func NCNInstallScene(template: gameuiBaseMenuGameControllerPuppetSceneInfo, record: TweakDBID, female: Bool) -> Bool {
    let scene = template;
    scene.sceneName = NCNInvPage.Scene();
    scene.puppetRecordId = record;
    scene.gender = female ? gameuiBaseMenuGameControllerPuppetGenderInfo.Female : gameuiBaseMenuGameControllerPuppetGenderInfo.Male;
    ArrayClear(this.puppetSceneInfos);
    ArrayPush(this.puppetSceneInfos, scene);
    return true;
}

@wrapMethod(gameuiInGameMenuGameController)
protected cb func OnInitialize() -> Bool {
    let reg = NCNInvPage.Reg();
    if this.NCNIsPreviewHost() {
        if IsDefined(reg) && IsDefined(reg.Preview()) && reg.HasScene() {
            this.NCNInstallScene(reg.Scene(), reg.Preview().Record(), reg.Preview().Female());
        };
        return true;
    };
    let scene: gameuiBaseMenuGameControllerPuppetSceneInfo;
    if IsDefined(reg) && this.NCNInventoryScene(scene) {
        reg.SetScene(scene);
    };
    return wrappedMethod();
}

@wrapMethod(gameuiInGameMenuGameController)
protected cb func OnUninitialize() -> Bool {
    if this.NCNIsPreviewHost() { return true; };
    return wrappedMethod();
}

@wrapMethod(gameuiInGameMenuGameController)
protected cb func OnPlayerAttach(playerPuppet: ref<GameObject>) -> Bool {
    if this.NCNIsPreviewHost() { return true; };
    return wrappedMethod(playerPuppet);
}

@wrapMethod(gameuiInGameMenuGameController)
protected cb func OnPlayerDetach(playerPuppet: ref<GameObject>) -> Bool {
    if this.NCNIsPreviewHost() { return true; };
    return wrappedMethod(playerPuppet);
}

@wrapMethod(gameuiInGameMenuGameController)
protected cb func OnPuppetReady(sceneName: CName, puppet: ref<gamePuppet>) -> Bool {
    let reg = NCNInvPage.Reg();
    if !this.NCNIsPreviewHost() {
        let result = wrappedMethod(sceneName, puppet);
        // every time V's figure comes up, as NCA does: off under our preview, else back on
        if IsDefined(reg) && Equals(sceneName, n"inventory") {
            let seen: wref<gamePuppet> = puppet;   // wref against wref, as Owns compares
            if reg.VPuppet() != seen { reg.ShowV(); };
            reg.SetVPuppet(puppet);
            if IsDefined(reg.Preview()) && reg.Preview().Owns(reg.Preview().Puppet()) { reg.HideV(); } else { reg.ShowV(); };
        };
        return result;
    };
    if IsDefined(reg) && IsDefined(reg.Preview()) && Equals(sceneName, NCNInvPage.Scene()) {
        reg.Preview().Ready(this, puppet);
    };
    return true;
}

@wrapMethod(inkPuppetPreviewGameController)
protected cb func OnPreviewInitialized() -> Bool {
    let result = wrappedMethod();
    let reg = NCNInvPage.Reg();
    if IsDefined(reg) && IsDefined(reg.Preview()) && reg.Preview().Owns(this.GetGamePuppet()) { reg.Preview().Bound(this); };
    return result;
}

// --- The page in the hub: an entry while the screen is open, drawn under the hub's root ---

@wrapMethod(HubMenuUtility)
public final static func CreateMenuData(player: wref<PlayerPuppet>) -> ref<MenuDataBuilder> {
    let builder = wrappedMethod(player);
    let sys = NCNInvScreen.Sys(GetGameInstance());
    if !IsDefined(sys) || !sys.IsOpen() { return builder; };
    let data: MenuData;
    data.identifier = NCNInvPage.Id();
    data.parentIdentifier = -1;
    data.label = sys.GetName();
    data.icon = n"ico_inventory";
    data.fullscreenName = NCNInvPage.Name();
    data.disabled = false;
    ArrayPush(builder.m_data, data);
    return builder;
}

@wrapMethod(MenuHubGameController)
protected cb func OnOpenMenuRequest(evt: ref<OpenMenuRequest>) -> Bool {
    let ours = Equals(evt.m_menuName, NCNInvPage.Name()) || Equals(evt.m_eventData.fullscreenName, NCNInvPage.Name())
        || evt.m_eventData.identifier == NCNInvPage.Id();
    if ours && !NCNInvPage.Wanted() { return false; };
    return wrappedMethod(evt);
}

@wrapMethod(MenuScenario_HubMenu)
protected cb func OnOpenMenu(menuName: CName, opt userData: ref<IScriptable>) -> Bool {
    let reg = NCNInvPage.Reg();
    let hub: wref<MenuHubGameController> = IsDefined(reg) ? reg.Hub() : null;
    if Equals(menuName, NCNInvPage.Name()) {
        if !NCNInvPage.Wanted() { return false; };
        let state = this.GetMenusState();
        if NotEquals(this.m_currMenuName, n"None") && NotEquals(this.m_currMenuName, this.GetMenuName()) {
            state.DispatchEvent(this.m_currMenuName, n"OnCloseMenu");
            state.CloseMenu(this.m_currMenuName);
        };
        this.m_currMenuName = menuName;
        if IsDefined(hub) { hub.NCNInvAttach(); };
        return true;
    };
    if IsDefined(hub) { hub.NCNInvDetach(); };
    if Equals(this.m_currMenuName, NCNInvPage.Name()) { this.m_currMenuName = this.GetMenuName(); };
    return wrappedMethod(menuName, userData);
}

@addField(MenuHubGameController)
private let m_ncnInvPage: ref<NCNInvScreenPopup>;

@addField(MenuHubGameController)
private let m_ncnInvHidden: array<wref<inkWidget>>;   // the hub's frame (tabs, V's stats, time), put back on detach

@wrapMethod(MenuHubGameController)
protected cb func OnInitialize() -> Bool {
    let reg = NCNInvPage.Reg();
    if IsDefined(reg) { reg.SetHub(this); };
    return wrappedMethod();
}

@wrapMethod(MenuHubGameController)
protected cb func OnUninitialize() -> Bool {
    this.NCNInvDetach();
    let reg = NCNInvPage.Reg();
    if IsDefined(reg) && reg.Hub() == this { reg.SetHub(null); };
    return wrappedMethod();
}

@addMethod(MenuHubGameController)
public func NCNInvAttach() -> Void {
    if IsDefined(this.m_ncnInvPage) { return; };
    let root = this.GetRootCompoundWidget();
    ArrayClear(this.m_ncnInvHidden);
    let i: Int32 = 0;
    while i < root.GetNumChildren() {
        let w = root.GetWidgetByIndex(i);
        if IsDefined(w) && w.IsVisible() { w.SetVisible(false); ArrayPush(this.m_ncnInvHidden, w); };
        i += 1;
    }
    let page = NCNInvScreenPopup.Create();
    page.Reparent(this.GetRootCompoundWidget(), this);
    this.m_ncnInvPage = page;
    let sys = NCNInvScreen.Sys(this.GetPlayerControlledObject().GetGame());
    if IsDefined(sys) { sys.Attach(page); };
}

// Whichever comes first -- another hub page, the hub closing -- ends the screen once.
@addMethod(MenuHubGameController)
public func NCNInvDetach() -> Void {
    if !IsDefined(this.m_ncnInvPage) { return; };
    this.m_ncnInvPage.Detach();
    this.GetRootCompoundWidget().RemoveChild(this.m_ncnInvPage.GetRootWidget());
    this.m_ncnInvPage = null;
    for w in this.m_ncnInvHidden { if IsDefined(w) { w.SetVisible(true); }; }
    ArrayClear(this.m_ncnInvHidden);
}
