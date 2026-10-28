// NCNTargetDot.reds — a small white dot over whoever would answer V. Design: docs/design/target-dot.md.
//
// WHO is the DLL's (rtti/Natives_TargetDot.cpp), told here only when it changes: NCN_TargetDotShow(eid) and
// NCN_TargetDotHide(). WHERE is the engine's: our own screen projection on the game's NPC nameplate controller,
// anchored as the nameplate is (npcNamePlate.swift:117), so the engine places the dot every frame and script runs
// for the listener only. On the HUD canvas the nameplate sits in, so a hidden HUD hides it too.
//
// Placed in the controller's own OnScreenProjectionUpdate, the pass the nameplate moves in: a listener on our
// projection trailed the head on a camera turn (2026-10-24). The controller sleeps when no projection is enabled
// (EnableSleeping, :144), so a Show wakes it.

public class NCNTargetDotSystem extends ScriptableSystem {
    private let m_ctrl: wref<NpcNameplateGameController>;

    // Last one wins; the one it replaces would keep its dot up where Hide no longer reaches.
    public func Attach(ctrl: ref<NpcNameplateGameController>) -> Void {
        if IsDefined(this.m_ctrl) && this.m_ctrl != ctrl { this.m_ctrl.NCNDotHide(); };
        this.m_ctrl = ctrl;
    }

    public func Show(eid: String) -> Bool {
        if !IsDefined(this.m_ctrl) { return false; };
        return this.m_ctrl.NCNDotShow(EntityID.FromHash(StringToUint64(eid)));
    }

    public func Hide() -> Void {
        if IsDefined(this.m_ctrl) { this.m_ctrl.NCNDotHide(); };
    }
}

public static func NCN_TargetDotShow(eid: String) -> Bool {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNTargetDotSystem") as NCNTargetDotSystem;
    if IsDefined(sys) { return sys.Show(eid); };
    return false;
}

public static func NCN_TargetDotHide() -> Void {
    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNTargetDotSystem") as NCNTargetDotSystem;
    if IsDefined(sys) { sys.Hide(); };
}

@addField(NpcNameplateGameController) private let m_ncnDot: wref<inkText>;
@addField(NpcNameplateGameController) private let m_ncnDotProjection: ref<inkScreenProjection>;
@addField(NpcNameplateGameController) private let m_ncnDotRaised: Bool;

@wrapMethod(NpcNameplateGameController)
protected cb func OnInitialize() -> Bool {
    let r = wrappedMethod();
    this.NCNDotBuild();
    return r;
}

@wrapMethod(NpcNameplateGameController)
protected cb func OnUninitialize() -> Bool {
    if IsDefined(this.m_ncnDotProjection) {
        this.UnregisterScreenProjection(this.m_ncnDotProjection);
        this.m_ncnDotProjection = null;
    };
    // The canvas is not ours and may outlive this controller.
    let dot = this.m_ncnDot;
    if IsDefined(dot) {
        let host = dot.GetParentWidget() as inkCompoundWidget;
        if IsDefined(host) { host.RemoveChild(dot); };
    };
    return wrappedMethod();
}

// Above the head with the nameplate's own slot; raised clear of the nameplate when it is up on the same body.
@addMethod(NpcNameplateGameController)
private func NCNDotLift(raised: Bool) -> Vector4 { return new Vector4(0.0, 0.0, raised ? 0.55 : 0.30, 0.0); }

@addMethod(NpcNameplateGameController)
private func NCNDotBuild() -> Void {
    // The nameplate's own root is a 100x100 box hidden whenever the nameplate is (measured 2026-10-24): the dot
    // lives one up, on the full-screen canvas that box sits in.
    let host = this.GetRootCompoundWidget().GetParentWidget() as inkCompoundWidget;
    if !IsDefined(host) { return; };
    let dot = new inkText();
    dot.SetName(n"ncn_target_dot");
    dot.SetFontFamily("base\\gameplay\\gui\\fonts\\raj\\raj.inkfontfamily", n"Medium");
    dot.SetFontSize(44);
    dot.SetText("•");
    dot.SetTintColor(new HDRColor(1.0, 1.0, 1.0, 1.0));
    dot.SetOpacity(0.9);
    dot.SetAnchor(inkEAnchor.TopLeft);
    dot.SetAnchorPoint(new Vector2(0.5, 0.5));
    dot.SetInteractive(false);
    dot.SetVisible(false);
    dot.Reparent(host);
    this.m_ncnDot = dot;

    let data: inkScreenProjectionData;
    data.slotComponentName = n"UI_Slots";
    data.slotName = n"UI_Interaction";
    data.fixedWorldOffset = this.NCNDotLift(false);
    data.adjustWithDistance = false;
    this.m_ncnDotProjection = this.RegisterScreenProjection(data);
    this.m_ncnDotProjection.SetEnabled(false);

    let sys = GameInstance.GetScriptableSystemsContainer(GetGameInstance()).Get(n"NCNTargetDotSystem") as NCNTargetDotSystem;
    if IsDefined(sys) { sys.Attach(this); };
}

// False when the body is not streamed in: the DLL asks again next tick rather than leave it on the last one.
@addMethod(NpcNameplateGameController)
public func NCNDotShow(id: EntityID) -> Bool {
    if !IsDefined(this.m_ncnDotProjection) { return false; };
    let body = GameInstance.FindEntityByID(GetGameInstance(), id);
    if !IsDefined(body) {
        this.NCNDotHide();
        return false;
    };
    this.m_ncnDotRaised = false;
    this.m_ncnDotProjection.SetFixedWorldOffset(this.NCNDotLift(false));
    this.m_ncnDotProjection.SetEntity(body);
    this.m_ncnDotProjection.SetEnabled(true);
    this.WakeUp();
    return true;
}

@addMethod(NpcNameplateGameController)
public func NCNDotHide() -> Void {
    if IsDefined(this.m_ncnDotProjection) {
        this.m_ncnDotProjection.SetEnabled(false);
        this.m_ncnDotProjection.ResetEntity();
    };
    if IsDefined(this.m_ncnDot) { this.m_ncnDot.SetVisible(false); };
}

@wrapMethod(NpcNameplateGameController)
protected cb func OnScreenProjectionUpdate(projections: ref<gameuiScreenProjectionsData>) -> Bool {
    let r = wrappedMethod(projections);
    if IsDefined(this.m_ncnDotProjection) { this.NCNDotPlace(this.m_ncnDotProjection); };
    return r;
}

@addMethod(NpcNameplateGameController)
private func NCNDotPlace(projection: ref<inkScreenProjection>) -> Void {
    let dot = this.m_ncnDot;
    if !IsDefined(dot) { return; };
    let body = projection.GetEntity();
    if !IsDefined(body) {
        if dot.IsVisible() { dot.SetVisible(false); };
        return;
    };
    // The game's own conversation or a braindance owns the screen, as the nameplate hides for them (npcNamePlate.swift:267).
    let hubs = FromVariant<DialogChoiceHubs>(this.m_uiBlackboardInteractions.GetVariant(GetAllBlackboardDefs().UIInteractions.DialogChoiceHubs));
    if !projection.IsInScreen() || ArraySize(hubs.choiceHubs) > 0
        || GameInstance.GetSceneSystem(GetGameInstance()).GetScriptInterface().IsRewindableSectionActive() {
        dot.SetVisible(false);
        return;
    };
    let raised = this.GetNameplateVisible() && IsDefined(this.m_bufferedGameObject)
        && this.m_bufferedGameObject.GetEntityID() == body.GetEntityID();
    if NotEquals(raised, this.m_ncnDotRaised) {
        this.m_ncnDotRaised = raised;
        projection.SetFixedWorldOffset(this.NCNDotLift(raised));
    };
    this.ApplyProjectionMarginOnWidget(dot, new inkMargin(projection.currentPosition.X, projection.currentPosition.Y, 0.0, 0.0));
    dot.SetVisible(true);
}
