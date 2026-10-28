// NCNScannerQuiet.reds -- the crowd namer must not pop the scanner panel open.
//
// The namer (native/src/rtti/Natives_ScanName.cpp) marks a body scanned for a frame to read the name the
// game gives it. That flips UI_Scanner.CurrentState, and outside scanner mode scannerDetailsGameController
// plays its intro then its outro: a brief pop-up on the talk key. V's own scans only happen in FOCUS, so
// the gate is "not in FOCUS and the namer just touched a body"; the value is kept, only the redraw skipped.
// Its own file: a compile error here must not take NCNScannerName.reds down with it.

public native func NCN_ScanNamerTouchedRecently() -> Bool;

// Asked by the namer, which holds its marks while this is true and briefly after (identity/ScanNamer.h
// MarksAllowed): a mark landing as V leaves FOCUS swallowed the panel's close above.
public static func NCN_ScannerInFocus() -> Bool {
    return Equals(HUDManager.GetActiveMode(GetGameInstance()), ActiveMode.FOCUS);
}

@wrapMethod(scannerDetailsGameController)
protected cb func OnScanningStateChanged(value: Variant) -> Bool {
    if NotEquals(HUDManager.GetActiveMode(GetGameInstance()), ActiveMode.FOCUS) && NCN_ScanNamerTouchedRecently() {
        this.m_scanningState = FromVariant<gameScanningState>(value);
        return true;
    }
    return wrappedMethod(value);
}

// A cleared scanned object plays the outro; under the gate only the fields are cleared.
@wrapMethod(scannerDetailsGameController)
protected cb func OnScannedObjectChanged(value: EntityID) -> Bool {
    if !EntityID.IsDefined(value) && NotEquals(HUDManager.GetActiveMode(GetGameInstance()), ActiveMode.FOCUS)
       && NCN_ScanNamerTouchedRecently() {
        this.m_scannedObjectType = ScannerObjectType.INVALID;
        this.m_isQuickHackAble = false;
        return true;
    }
    return wrappedMethod(value);
}

@wrapMethod(scannerDetailsGameController)
protected cb func OnScannedObjectTypeChanged(value: Int32) -> Bool {
    if NotEquals(HUDManager.GetActiveMode(GetGameInstance()), ActiveMode.FOCUS) && NCN_ScanNamerTouchedRecently() {
        this.m_scannedObjectType = IntEnum<ScannerObjectType>(value);
        return true;
    }
    return wrappedMethod(value);
}
