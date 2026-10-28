// NCNWeatherScreen.reds — the weather panel on our own LCD screens (docs/design/weather-window.md).
//
// Only a screen carrying our tag is touched: the game's LCD screens and E3 Smart Windows' panels (a
// different device class) never are. The data is native (NCN_ReadWeatherScreen, `|` rows, Forecast.h
// ScreenRows); this draws it on a 1600x1000 board scaled to the screen, and redraws every few seconds.

public native func NCN_ReadWeatherScreen() -> String;

public abstract class NCNWeatherScreen {
    public static func Tag() -> CName { return n"ncn_wxscreen"; }
    public static func RepaintSeconds() -> Float { return 10.0; }
    public static func BoardW() -> Float { return 1600.0; }
    public static func BoardH() -> Float { return 1000.0; }
    public static func Font() -> String { return "base\\gameplay\\gui\\fonts\\raj\\raj.inkfontfamily"; }

    public static func IsOurs(owner: ref<GameObject>) -> Bool {
        if !IsDefined(owner) { return false; };
        let des = GameInstance.GetDynamicEntitySystem();
        return IsDefined(des) && des.IsTagged(owner.GetEntityID(), NCNWeatherScreen.Tag());
    }

    public static func Teal() -> HDRColor { return new HDRColor(0.36, 0.85, 0.89, 1.0); }
    public static func Gold() -> HDRColor { return new HDRColor(1.0, 0.84, 0.35, 1.0); }
    public static func Dim() -> HDRColor { return new HDRColor(0.55, 0.66, 0.70, 1.0); }
    public static func Red() -> HDRColor { return new HDRColor(0.95, 0.30, 0.28, 1.0); }

    public static func KindColor(kind: String) -> HDRColor {
        switch kind {
            case "sunny":     return new HDRColor(1.0, 0.76, 0.10, 1.0);
            case "cloudy":    return new HDRColor(0.62, 0.68, 0.74, 1.0);
            case "rain":      return new HDRColor(0.30, 0.62, 1.0, 1.0);
            case "storm":     return new HDRColor(0.62, 0.45, 1.0, 1.0);
            case "sandstorm": return new HDRColor(0.92, 0.56, 0.20, 1.0);
            case "acid_rain": return new HDRColor(0.45, 0.95, 0.30, 1.0);
            case "fog":       return new HDRColor(0.78, 0.78, 0.88, 1.0);
        };
        return NCNWeatherScreen.Dim();
    }

    public static func IsSevere(kind: String) -> Bool {
        return Equals(kind, "storm") || Equals(kind, "sandstorm") || Equals(kind, "acid_rain");
    }

    public static func Text(parent: ref<inkCompoundWidget>, s: String, x: Float, y: Float, size: Int32,
                            color: HDRColor, upper: Bool) -> ref<inkText> {
        let t = new inkText();
        t.SetFontFamily(NCNWeatherScreen.Font(), n"Medium");
        t.SetFontSize(size);
        if upper { t.SetLetterCase(textLetterCase.UpperCase); };
        t.SetTintColor(color);
        t.SetText(s);
        t.SetAnchor(inkEAnchor.TopLeft);
        t.SetMargin(new inkMargin(x, y, 0.0, 0.0));
        t.Reparent(parent);
        return t;
    }

    public static func Rect(parent: ref<inkCompoundWidget>, x: Float, y: Float, w: Float, h: Float,
                            color: HDRColor, opacity: Float) -> ref<inkRectangle> {
        let r = new inkRectangle();
        r.SetAnchor(inkEAnchor.TopLeft);
        r.SetMargin(new inkMargin(x, y, 0.0, 0.0));
        r.SetSize(new Vector2(w, h));
        r.SetTintColor(color);
        r.SetOpacity(opacity);
        r.Reparent(parent);
        return r;
    }

    public static func Dot(parent: ref<inkCompoundWidget>, x: Float, y: Float, d: Float, color: HDRColor) -> Void {
        let c = new inkCircle();
        c.SetAnchor(inkEAnchor.TopLeft);
        c.SetMargin(new inkMargin(x, y, 0.0, 0.0));
        c.SetSize(new Vector2(d, d));
        c.SetTintColor(color);
        c.Reparent(parent);
    }

    // One draw of the whole board from the native rows.
    public static func Draw(board: ref<inkCanvas>, data: String) -> Void {
        board.RemoveAllChildren();
        NCNWeatherScreen.Rect(board, 0.0, 0.0, NCNWeatherScreen.BoardW(), NCNWeatherScreen.BoardH(),
                              new HDRColor(0.0, 0.17, 0.19, 1.0), 0.78);
        NCNWeatherScreen.Rect(board, 0.0, 0.0, NCNWeatherScreen.BoardW(), 6.0, NCNWeatherScreen.Teal(), 0.9);
        NCNWeatherScreen.Text(board, "Night City weather", 50.0, 30.0, 46, NCNWeatherScreen.Teal(), true);

        let hours: array<String>;
        let days: array<String>;
        for row in StrSplit(data, "\n") {
            let f = StrSplit(row, "|", true);
            let tag = ArraySize(f) > 0 ? f[0] : "";   // no `continue` in redscript; "" matches no case
            switch tag {
                case "HDR":
                    if ArraySize(f) >= 3 {
                        NCNWeatherScreen.Text(board, f[1] + "   " + f[2], 1080.0, 34.0, 40, NCNWeatherScreen.Gold(), false);
                    };
                    break;
                case "OFF":
                    NCNWeatherScreen.Text(board, "No weather right now", 50.0, 200.0, 70, NCNWeatherScreen.Dim(), false);
                    if ArraySize(f) >= 2 {
                        NCNWeatherScreen.Text(board, f[1], 50.0, 300.0, 40, NCNWeatherScreen.Dim(), false);
                    };
                    return;
                case "NOW":
                    if ArraySize(f) >= 6 { NCNWeatherScreen.DrawNow(board, f); };
                    break;
                case "SEV":
                    if ArraySize(f) >= 5 { NCNWeatherScreen.DrawSevere(board, f); };
                    break;
                case "H":
                    ArrayPush(hours, row);
                    break;
                case "D":
                    ArrayPush(days, row);
                    break;
                default:
                    break;
            };
        };
        NCNWeatherScreen.DrawHours(board, hours);
        NCNWeatherScreen.DrawDays(board, days);
    }

    // NOW|kind|temp|Label|event|watch
    public static func DrawNow(board: ref<inkCanvas>, f: array<String>) -> Void {
        let color = NCNWeatherScreen.KindColor(f[1]);
        NCNWeatherScreen.Dot(board, 50.0, 120.0, 190.0, color);
        NCNWeatherScreen.Text(board, f[2], 280.0, 100.0, 150, NCNWeatherScreen.Gold(), false);
        NCNWeatherScreen.Text(board, f[3], 280.0, 255.0, 60, color, true);
        if NCNWeatherScreen.IsSevere(f[1]) {
            NCNWeatherScreen.Rect(board, 600.0, 265.0, 190.0, 54.0, NCNWeatherScreen.Red(), 0.95);
            NCNWeatherScreen.Text(board, "Severe", 624.0, 268.0, 42, new HDRColor(0.05, 0.02, 0.02, 1.0), true);
        };
        if NotEquals(f[4], "-") { NCNWeatherScreen.Text(board, f[4], 50.0, 345.0, 38, NCNWeatherScreen.Teal(), false); };
        if NotEquals(f[5], "-") { NCNWeatherScreen.Text(board, "Watch: " + f[5], 50.0, 392.0, 34, NCNWeatherScreen.Dim(), false); };
    }

    // SEV|kind|Label|in|for, or SEV|none|sentence||
    public static func DrawSevere(board: ref<inkCanvas>, f: array<String>) -> Void {
        NCNWeatherScreen.Text(board, "Severe weather", 1000.0, 130.0, 32, NCNWeatherScreen.Dim(), true);
        if Equals(f[1], "none") {
            NCNWeatherScreen.Text(board, f[2], 1000.0, 175.0, 42, new HDRColor(0.45, 0.95, 0.55, 1.0), false);
            return;
        };
        let color = NCNWeatherScreen.KindColor(f[1]);
        NCNWeatherScreen.Rect(board, 1000.0, 180.0, 10.0, 150.0, color, 1.0);
        NCNWeatherScreen.Text(board, f[2], 1030.0, 170.0, 64, color, true);
        NCNWeatherScreen.Text(board, f[3] + "  ·  " + f[4], 1030.0, 250.0, 44, NCNWeatherScreen.Gold(), false);
    }

    // H|kind|temp rows: a bar per hour, as tall as it is warm, coloured by its weather.
    public static func DrawHours(board: ref<inkCanvas>, rows: array<String>) -> Void {
        let n = ArraySize(rows);
        if n == 0 { return; };
        NCNWeatherScreen.Text(board, "Next 24 hours", 50.0, 455.0, 32, NCNWeatherScreen.Dim(), true);
        let lo = 1000.0;
        let hi = -1000.0;
        for r in rows {
            let t = StringToFloat(StrSplit(r, "|", true)[2], 0.0);
            lo = MinF(lo, t);
            hi = MaxF(hi, t);
        };
        let span = MaxF(hi - lo, 1.0);
        let baseY = 690.0;
        let w = 1500.0 / Cast<Float>(n);
        let i = 0;
        for r in rows {
            let f = StrSplit(r, "|", true);
            let h = 40.0 + (StringToFloat(f[2], 0.0) - lo) / span * 150.0;
            NCNWeatherScreen.Rect(board, 50.0 + Cast<Float>(i) * w, baseY - h, w - 8.0, h,
                                  NCNWeatherScreen.KindColor(f[1]), 0.9);
            i += 1;
        };
        NCNWeatherScreen.Text(board, FloatToStringPrec(hi, 0) + "°", 1555.0, baseY - 200.0, 28, NCNWeatherScreen.Dim(), false);
        NCNWeatherScreen.Text(board, FloatToStringPrec(lo, 0) + "°", 1555.0, baseY - 40.0, 28, NCNWeatherScreen.Dim(), false);
    }

    // D|Sat 08|kind|Label|min|max rows: one column a day.
    public static func DrawDays(board: ref<inkCanvas>, rows: array<String>) -> Void {
        let i = 0;
        for r in rows {
            let f = StrSplit(r, "|", true);
            if ArraySize(f) >= 6 {
                let x = 50.0 + Cast<Float>(i) * 215.0;
                let color = NCNWeatherScreen.KindColor(f[2]);
                NCNWeatherScreen.Text(board, f[1], x, 730.0, 38, NCNWeatherScreen.Teal(), true);
                NCNWeatherScreen.Dot(board, x, 790.0, 56.0, color);
                NCNWeatherScreen.Text(board, f[3], x, 860.0, 30, color, true);
                NCNWeatherScreen.Text(board, f[5] + " / " + f[4], x, 905.0, 32, NCNWeatherScreen.Gold(), false);
                i += 1;
            };
        };
    }
}

public class NCNWeatherRepaint extends DelayCallback {
    public let screen: wref<LcdScreenInkGameController>;

    public func Call() -> Void {
        if IsDefined(this.screen) { this.screen.NCNRepaintDue(); };
    }
}

@addField(LcdScreenInkGameController)
private let m_ncnRepaintPending: Bool;

@addField(LcdScreenInkGameController)
private let m_ncnRepaintId: DelayID;

@addField(LcdScreenInkGameController)
private let m_ncnBoard: wref<inkCanvas>;

@wrapMethod(LcdScreenInkGameController)
public func Refresh(state: EDeviceStatus) -> Void {
    wrappedMethod(state);
    if NCNWeatherScreen.IsOurs(this.GetOwner()) { this.NCNPaintWeather(); };
}

@wrapMethod(LcdScreenInkGameController)
protected cb func OnUninitialize() -> Bool {
    if this.m_ncnRepaintPending {
        GameInstance.GetDelaySystem(this.GetOwner().GetGame()).CancelCallback(this.m_ncnRepaintId);
        this.m_ncnRepaintPending = false;
    };
    return wrappedMethod();
}

@addMethod(LcdScreenInkGameController)
public func NCNRepaintDue() -> Void {
    this.m_ncnRepaintPending = false;
    this.NCNPaintWeather();
}

@addMethod(LcdScreenInkGameController)
public func NCNPaintWeather() -> Void {
    this.m_rootWidget.SetVisible(true);
    // The screen's own message and video stay hidden under ours.
    if IsDefined(this.m_defaultUI) { this.m_defaultUI.SetVisible(false); };
    if IsDefined(this.m_mainDisplayWidget) {
        this.m_mainDisplayWidget.Stop();
        this.m_mainDisplayWidget.SetVisible(false);
    };
    if !IsDefined(this.m_ncnBoard) {
        let board = new inkCanvas();
        board.SetName(n"ncn_weather_board");
        board.SetAnchor(inkEAnchor.Centered);
        board.SetAnchorPoint(new Vector2(0.5, 0.5));
        board.SetSize(new Vector2(NCNWeatherScreen.BoardW(), NCNWeatherScreen.BoardH()));
        board.Reparent(this.m_rootWidget);
        this.m_ncnBoard = board;
    };
    // Fit the board to whatever size this screen's look has.
    let size = this.m_rootWidget.GetSize();
    if size.X > 0.0 && size.Y > 0.0 {
        let s = MinF(size.X / NCNWeatherScreen.BoardW(), size.Y / NCNWeatherScreen.BoardH());
        this.m_ncnBoard.SetScale(new Vector2(s, s));
    };
    NCNWeatherScreen.Draw(this.m_ncnBoard, NCN_ReadWeatherScreen());

    // One pending repaint per screen: Refresh also paints, and must not start a second chain.
    if !this.m_ncnRepaintPending {
        let cb = new NCNWeatherRepaint();
        cb.screen = this;
        let delays = GameInstance.GetDelaySystem(this.GetOwner().GetGame());
        this.m_ncnRepaintId = delays.DelayCallback(cb, NCNWeatherScreen.RepaintSeconds(), false);
        this.m_ncnRepaintPending = true;
    };
}
