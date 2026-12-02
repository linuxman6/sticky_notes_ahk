#Requires AutoHotkey v2.0
#SingleInstance Ignore
Persistent
SetWinDelay(-1)
ProcessSetPriority("High")

; ==============================================================================
; 初期設定・定数
; ==============================================================================
global INI_FILE := A_ScriptDir "\sticky_notes.ini"
global AUTOSAVE_INTERVAL := 300000 ; 5分 (300,000ms)
global THEMES := Map(
    "solarized", {bg: "002b36", text_bg: "073642", fg: "839496"},
    "darknight", {bg: "111111", text_bg: "1e1e1e", fg: "ffffff"},
    "classic",   {bg: "e6c229", text_bg: "fff275", fg: "2c2c2c"}
)
global Notes := Map()
global HwndToNote := Map()
global AllHidden := false
global IsDirty := false

MarkDirty() {
    global IsDirty
    IsDirty := true
}

; ==============================================================================
; 起動処理
; ==============================================================================
SetupTray()
LoadAllNotes()
OnExit(OnAppExit)
SetTimer(AutoSaveCheck, AUTOSAVE_INTERVAL)

OnMessage(0x0020, WM_SETCURSOR)     ; 端のカーソル形状変更
OnMessage(0x0201, WM_LBUTTONDOWN)   ; ウィンドウ移動・リサイズ・スナップ処理
OnMessage(0x0203, WM_LBUTTONDBLCLK) ; ヘッダーダブルクリックで新規作成
OnMessage(0x020A, WM_MOUSEWHEEL)    ; スクロールバー非表示でもホイール有効化
OnMessage(0x0404, AHK_NOTIFYICON)   ; トレイアイコンの左クリック監視

; ==============================================================================
; 付箋ウィンドウクラス
; ==============================================================================
class NoteWindow {
    __New(id, text := "", x := 100, y := 100, w := 300, h := 200, fontFamily := "BIZTER", fontSize := 10, alpha := 255, topmost := true, theme := "solarized", isHidden := false) {
        this.id := id
        this.fontFamily := fontFamily
        this.fontSize := fontSize
        this.alpha := alpha
        this.topmost := topmost
        this.themeName := THEMES.Has(theme) ? theme : "solarized"
        this.isHidden := isHidden

        opt := "-Caption +ToolWindow +E0x10" . (this.topmost ? " +AlwaysOnTop" : "")
        this.gui := Gui(opt, "Solarized Note")
        this.gui.MarginX := 0
        this.gui.MarginY := 0

        this.header := this.gui.AddText("x4 y0 w" Max(50, w - 8) " h15")
        this.edit := this.gui.AddEdit("x4 y15 w" Max(50, w - 8) " h" Max(50, h - 19) " -E0x200 -VScroll +Multi +WantTab", text)

        this.gui.OnEvent("Size", (g, minMax, width, height) => this.OnResize(width, height))
        this.gui.OnEvent("ContextMenu", (g, ctrl, item, isRightClick, mx, my) => this.ShowContextMenu())
        this.gui.OnEvent("DropFiles", (g, ctrl, fileArray, dropX, dropY) => this.OnDropFiles(fileArray))
        this.edit.OnEvent("Change", (*) => MarkDirty())

        this.ApplyTheme()
        this.ApplyFont(false)

        hwnd := this.gui.Hwnd
        Notes[hwnd] := this
        HwndToNote[hwnd] := this
        HwndToNote[this.header.Hwnd] := this
        HwndToNote[this.edit.Hwnd] := this

        try DllCall("dwmapi\DwmSetWindowAttribute", "Ptr", hwnd, "Int", 33, "Int*", 1, "Int", 4)

        showOpt := Format("x{} y{} w{} h{}", x, y, w, h) . (this.isHidden ? " Hide" : "")
        this.gui.Show(showOpt)
        WinSetTransparent(this.alpha, hwnd)

        PostMessage(0x00B1, 0, 0, this.edit.Hwnd)
    }

    ApplyTheme() {
        t := THEMES[this.themeName]
        this.gui.BackColor := t.bg
        this.header.Opt("+Background" t.bg)
        this.edit.Opt("+Background" t.text_bg " c" t.fg)
        this.edit.Redraw()
    }

    ApplyFont(mark := true) {
        this.edit.SetFont("s" this.fontSize, this.fontFamily)
        if mark
            MarkDirty()
    }

    OnResize(w, h) {
        if (w <= 0 || h <= 0)
            return
        this.header.Move(4, 0, Max(50, w - 8), 15)
        this.edit.Move(4, 15, Max(50, w - 8), Max(50, h - 19))
    }

    OnDropFiles(fileArray) {
        insertText := ""
        for filePath in fileArray {
            SplitPath(filePath, , , &ext)
            if (ext ~= "i)^(txt|md|ahk|ini|csv|log|json|xml|html|css|js|py)$") {
                try {
                    content := FileRead(filePath, "UTF-8")
                    insertText .= (insertText != "" ? "`r`n" : "") . content
                } catch {
                    insertText .= (insertText != "" ? "`r`n" : "") . filePath
                }
            } else {
                insertText .= (insertText != "" ? "`r`n" : "") . filePath
            }
        }
        if (insertText != "") {
            SendMessage(0x00C2, 1, StrPtr(insertText), this.edit.Hwnd)
            MarkDirty()
        }
    }

    ChangeTheme(newTheme) {
        if THEMES.Has(newTheme) {
            this.themeName := newTheme
            this.ApplyTheme()
            MarkDirty()
        }
    }

    ChangeAlpha(percent) {
        this.alpha := Round(255 * (percent / 100))
        WinSetTransparent(this.alpha, this.gui.Hwnd)
        MarkDirty()
    }

    ToggleTopmost() {
        this.topmost := !this.topmost
        WinSetAlwaysOnTop(this.topmost ? 1 : 0, this.gui.Hwnd)
        MarkDirty()
    }

    OpenFontDialog() {
        ib := InputBox("フォント名を入力してください:`n(例: BIZTER, MS Gothic, Meiryo)", "フォントの変更", "w300 h130", this.fontFamily)
        if (ib.Result = "OK" && Trim(ib.Value) != "") {
            this.fontFamily := Trim(ib.Value)
            this.ApplyFont(true)
        }
    }

    OpenSizeDialog() {
        ib := InputBox("サイズを入力 (5 〜 72):", "サイズ指定", "w250 h120", this.fontSize)
        if (ib.Result = "OK" && IsInteger(ib.Value)) {
            sz := Integer(ib.Value)
            if (sz >= 5 && sz <= 72) {
                this.fontSize := sz
                this.ApplyFont(true)
            }
        }
    }

    HideNote() {
        this.gui.Hide()
        this.isHidden := true
        SaveAllNotes()
    }

    CloseNote() {
        if (MsgBox("この付箋を削除しますか？", "削除確認", "YesNo Icon? Owner" this.gui.Hwnd) = "Yes") {
            hwnd := this.gui.Hwnd
            HwndToNote.Delete(hwnd)
            HwndToNote.Delete(this.header.Hwnd)
            HwndToNote.Delete(this.edit.Hwnd)
            Notes.Delete(hwnd)
            this.gui.Destroy()
            SaveAllNotes()
        }
    }

    ShowContextMenu() {
        m := Menu()
        m.Add("➕ 新しい付箋を追加", (*) => CreateNewNote())
        m.Add("💾 現状を保存", (*) => SaveAllNotes())
        m.Add()

        colorMenu := Menu()
        colorMenu.Add("🟢 標準 (Solarized)", (*) => this.ChangeTheme("solarized"))
        colorMenu.Add("🔵 ダークナイト", (*) => this.ChangeTheme("darknight"))
        colorMenu.Add("🟡 クラシック", (*) => this.ChangeTheme("classic"))
        m.Add("🎨 付箋の色を変更", colorMenu)
        m.Add()

        m.Add("🔤 フォント名を指定...", (*) => this.OpenFontDialog())
        m.Add("📏 サイズを数値指定...", (*) => this.OpenSizeDialog())

        alphaMenu := Menu()
        Loop 10 {
            pct := (11 - A_Index) * 10
            alphaMenu.Add(pct "%", ((p, *) => this.ChangeAlpha(p)).Bind(pct))
        }
        m.Add("👻 不透明度", alphaMenu)

        m.Add("📌 常に最前面に表示", (*) => this.ToggleTopmost())
        if (this.topmost)
            m.Check("📌 常に最前面に表示")

        m.Add()
        m.Add("👁️ この付箋を一時的に閉じる", (*) => this.HideNote())
        m.Add("❌ この付箋を完全に削除", (*) => this.CloseNote())
        m.Add("🚪 すべて終了", (*) => ExitApp())

        m.Show()
    }
}
; ==============================================================================
; ショートカットキー・Win32 API直結の高速マウス操作
; ==============================================================================
#HotIf Notes.Has(WinActive("A"))
^s::SaveAllNotes()
#HotIf

GetWindowRectFast(hwnd, &x, &y, &w, &h) {
    static rect := Buffer(16, 0)
    DllCall("GetWindowRect", "Ptr", hwnd, "Ptr", rect)
    x := NumGet(rect, 0, "Int")
    y := NumGet(rect, 4, "Int")
    w := NumGet(rect, 8, "Int") - x
    h := NumGet(rect, 12, "Int") - y
}

GetCursorPosFast(&x, &y) {
    static pt := Buffer(8, 0)
    DllCall("GetCursorPos", "Ptr", pt)
    x := NumGet(pt, 0, "Int")
    y := NumGet(pt, 4, "Int")
}

GetResizeMode(targetHwnd) {
    GetCursorPosFast(&mx, &my)
    GetWindowRectFast(targetHwnd, &wx, &wy, &ww, &wh)
    border := 5
    l := (mx >= wx - 2 && mx <= wx + border)
    r := (mx >= wx + ww - border && mx <= wx + ww + 2)
    t := (my >= wy - 2 && my <= wy + 2)
    b := (my >= wy + wh - border && my <= wy + wh + 2)

    if (t && l)
        return "tl"
    if (t && r)
        return "tr"
    if (b && l)
        return "bl"
    if (b && r)
        return "br"
    if (l)
        return "l"
    if (r)
        return "r"
    if (t)
        return "t"
    if (b)
        return "b"
    return "move"
}

WM_SETCURSOR(wParam, lParam, msg, hwnd) {
    if !HwndToNote.Has(hwnd)
        return
    note := HwndToNote[hwnd]
    mode := GetResizeMode(note.gui.Hwnd)

    if (hwnd = note.edit.Hwnd && mode = "move")
        return
    if (mode = "move")
        return

    static cursors := Map(
        "tl", DllCall("LoadCursor", "Ptr", 0, "Ptr", 32642, "Ptr"),
        "br", DllCall("LoadCursor", "Ptr", 0, "Ptr", 32642, "Ptr"),
        "tr", DllCall("LoadCursor", "Ptr", 0, "Ptr", 32643, "Ptr"),
        "bl", DllCall("LoadCursor", "Ptr", 0, "Ptr", 32643, "Ptr"),
        "l",  DllCall("LoadCursor", "Ptr", 0, "Ptr", 32644, "Ptr"),
        "r",  DllCall("LoadCursor", "Ptr", 0, "Ptr", 32644, "Ptr"),
        "t",  DllCall("LoadCursor", "Ptr", 0, "Ptr", 32645, "Ptr"),
        "b",  DllCall("LoadCursor", "Ptr", 0, "Ptr", 32645, "Ptr")
    )
    DllCall("SetCursor", "Ptr", cursors[mode])
    return 1
}

WM_LBUTTONDOWN(wParam, lParam, msg, hwnd) {
    if !HwndToNote.Has(hwnd)
        return
    note := HwndToNote[hwnd]
    targetHwnd := note.gui.Hwnd
    mode := GetResizeMode(targetHwnd)

    if (hwnd = note.edit.Hwnd && mode = "move")
        return

    GetCursorPosFast(&startMX, &startMY)
    GetWindowRectFast(targetHwnd, &startWX, &startWY, &startW, &startH)
    snapDist := 15

    otherRects := []
    for hnd, n in Notes {
        if (hnd != targetHwnd && !n.isHidden) {
            GetWindowRectFast(hnd, &ox, &oy, &ow, &oh)
            otherRects.Push({x: ox, y: oy, w: ow, h: oh})
        }
    }

    lastX := startWX, lastY := startWY, lastW := startW, lastH := startH

    while GetKeyState("LButton", "P") {
        GetCursorPosFast(&curMX, &curMY)
        dx := curMX - startMX
        dy := curMY - startMY

        if (mode = "move") {
            newX := startWX + dx
            newY := startWY + dy

            if !GetKeyState("Shift", "P") {
                for r in otherRects {
                    if (Abs(newX - (r.x + r.w)) < snapDist)
                        newX := r.x + r.w
                    else if (Abs((newX + startW) - r.x) < snapDist)
                        newX := r.x - startW

                    if (Abs(newY - (r.y + r.h)) < snapDist)
                        newY := r.y + r.h
                    else if (Abs((newY + startH) - r.y) < snapDist)
                        newY := r.y - startH

                    if (Abs(newX - r.x) < snapDist)
                        newX := r.x
                    if (Abs(newY - r.y) < snapDist)
                        newY := r.y
                }

                if (Abs(newX) < snapDist)
                    newX := 0
                else if (Abs((newX + startW) - A_ScreenWidth) < snapDist)
                    newX := A_ScreenWidth - startW

                if (Abs(newY) < snapDist)
                    newY := 0
                else if (Abs((newY + startH) - A_ScreenHeight) < snapDist)
                    newY := A_ScreenHeight - startH
            }

            if (newX != lastX || newY != lastY) {
                DllCall("SetWindowPos", "Ptr", targetHwnd, "Ptr", 0, "Int", newX, "Int", newY, "Int", 0, "Int", 0, "UInt", 0x15)
                lastX := newX, lastY := newY
            }
        } else {
            newX := startWX
            newY := startWY
            newW := startW
            newH := startH

            if InStr(mode, "r") {
                newW := Max(150, startW + dx)
            } else if InStr(mode, "l") {
                newW := Max(150, startW - dx)
                newX := startWX + (startW - newW)
            }

            if InStr(mode, "b") {
                newH := Max(100, startH + dy)
            } else if InStr(mode, "t") {
                newH := Max(100, startH - dy)
                newY := startWY + (startH - newH)
            }

            if (newX != lastX || newY != lastY || newW != lastW || newH != lastH) {
                DllCall("SetWindowPos", "Ptr", targetHwnd, "Ptr", 0, "Int", newX, "Int", newY, "Int", newW, "Int", newH, "UInt", 0x14)
                lastX := newX, lastY := newY, lastW := newW, lastH := newH
            }
        }
        Sleep(1)
    }

    if (lastX != startWX || lastY != startWY || lastW != startW || lastH != startH)
        MarkDirty()
    return 0
}

WM_LBUTTONDBLCLK(wParam, lParam, msg, hwnd) {
    if (HwndToNote.Has(hwnd) && hwnd != HwndToNote[hwnd].edit.Hwnd) {
        CreateNewNote()
    }
}

WM_MOUSEWHEEL(wParam, lParam, msg, hwnd) {
    MouseGetPos(, , &hoverHwnd)
    targetHwnd := HwndToNote.Has(hoverHwnd) ? hoverHwnd : hwnd
    if !HwndToNote.Has(targetHwnd)
        return
    note := HwndToNote[targetHwnd]
    delta := (wParam >> 16) << 48 >> 48
    lines := Round(-delta / 120 * 3)
    if (lines != 0) {
        SendMessage(0x00B6, 0, lines, note.edit.Hwnd)
        return 0
    }
}
; ==============================================================================
; 管理・メモリ一括保存・バックアップ処理 (INI形式)
; ==============================================================================
GenerateNoteId() {
    return A_TickCount "_" Random(1000, 9999)
}

EscapeText(str) {
    s := StrReplace(str, "\", "\\")
    s := StrReplace(s, "`r`n", "\n")
    s := StrReplace(s, "`n", "\n")
    s := StrReplace(s, '"', '\"')
    return s
}

UnescapeText(str) {
    ph := Chr(1)
    s := StrReplace(str, "\\", ph)
    s := StrReplace(s, "\n", "`n")
    s := StrReplace(s, '\"', '"')
    s := StrReplace(s, ph, "\")
    return s
}

CreateNewNote() {
    bx := 100, by := 100, offset := 25
    Loop {
        overlap := false
        for hwnd, n in Notes {
            GetWindowRectFast(hwnd, &nx, &ny, &nw, &nh)
            if (Abs(nx - bx) < 10 && Abs(ny - by) < 10) {
                overlap := true
                break
            }
        }
        if overlap {
            bx += offset
            by += offset
            if (bx > A_ScreenWidth - 300) {
                bx := 100, by := 100
                break
            }
        } else {
            break
        }
    }
    NoteWindow(GenerateNoteId(), "", bx, by)
    MarkDirty()
}

ToggleAllVisibility() {
    global AllHidden
    anyVisible := false
    for hwnd, n in Notes {
        if !n.isHidden {
            anyVisible := true
            break
        }
    }

    AllHidden := anyVisible
    for hwnd, n in Notes {
        if AllHidden {
            n.gui.Hide()
            n.isHidden := true
        } else {
            n.gui.Show("NoActivate")
            WinSetAlwaysOnTop(n.topmost ? 1 : 0, hwnd)
            n.isHidden := false
        }
    }
    SaveAllNotes()
}

AutoSaveCheck() {
    global IsDirty
    if (IsDirty && !GetKeyState("LButton", "P")) {
        SaveAllNotes()
    }
}

SaveAllNotes() {
    global IsDirty
    buf := ""
    idx := 0
    for hwnd, n in Notes {
        idx++
        GetWindowRectFast(hwnd, &x, &y, &w, &h)
        buf .= "[Note_" idx "]`r`n"
            .  "id=" n.id "`r`n"
            .  'text="' EscapeText(n.edit.Value) '"`r`n'
            .  "x=" x "`r`n"
            .  "y=" y "`r`n"
            .  "w=" w "`r`n"
            .  "h=" h "`r`n"
            .  "font_family=" n.fontFamily "`r`n"
            .  "font_size=" n.fontSize "`r`n"
            .  "alpha=" n.alpha "`r`n"
            .  "topmost=" (n.topmost ? 1 : 0) "`r`n"
            .  "theme=" n.themeName "`r`n"
            .  "is_hidden=" (n.isHidden ? 1 : 0) "`r`n`r`n"
    }
    buf := "[Meta]`r`nCount=" idx "`r`n`r`n" . buf

    tmpIni := INI_FILE ".tmp"
    if FileExist(tmpIni)
        FileDelete(tmpIni)
    FileAppend(buf, tmpIni, "UTF-16")
    FileMove(tmpIni, INI_FILE, 1)
    IsDirty := false
}

LoadAllNotes() {
    if !FileExist(INI_FILE) {
        NoteWindow(GenerateNoteId())
        return
    }
    count := Integer(IniRead(INI_FILE, "Meta", "Count", 0))
    if (count = 0) {
        NoteWindow(GenerateNoteId())
        return
    }
    Loop count {
        sec := "Note_" A_Index
        id := IniRead(INI_FILE, sec, "id", GenerateNoteId())
        rawText := IniRead(INI_FILE, sec, "text", "")
        text := UnescapeText(rawText)
        x := Integer(IniRead(INI_FILE, sec, "x", 100))
        y := Integer(IniRead(INI_FILE, sec, "y", 100))
        w := Integer(IniRead(INI_FILE, sec, "w", 300))
        h := Integer(IniRead(INI_FILE, sec, "h", 200))
        ff := IniRead(INI_FILE, sec, "font_family", "BIZTER")
        fs := Integer(IniRead(INI_FILE, sec, "font_size", 10))
        alpha := Integer(IniRead(INI_FILE, sec, "alpha", 255))
        top := IniRead(INI_FILE, sec, "topmost", 1) = "1"
        theme := IniRead(INI_FILE, sec, "theme", "solarized")
        hidden := IniRead(INI_FILE, sec, "is_hidden", 0) = "1"

        NoteWindow(id, text, x, y, w, h, ff, fs, alpha, top, theme, hidden)
    }
}

RotateBackups() {
    if !FileExist(INI_FILE)
        return
    Loop 4 {
        i := 5 - A_Index
        o := INI_FILE ".bak" i
        n := INI_FILE ".bak" (i + 1)
        if FileExist(o)
            FileCopy(o, n, 1)
    }
    FileCopy(INI_FILE, INI_FILE ".bak1", 1)
}

OnAppExit(ExitReason, ExitCode) {
    RotateBackups()
    SaveAllNotes()
}

; ==============================================================================
; タスクトレイ設定
; ==============================================================================
SetupTray() {
    A_TrayMenu.Delete()
    A_TrayMenu.Add("➕ 新しい付箋を追加", (*) => CreateNewNote())
    A_TrayMenu.Add("👁️ 表示/非表示切替", (*) => ToggleAllVisibility())
    A_TrayMenu.Add()
    A_TrayMenu.Add("🚪 アプリ終了", (*) => ExitApp())
    A_IconTip := "Solarized Notes"
}

AHK_NOTIFYICON(wParam, lParam, msg, hwnd) {
    if (lParam = 0x0202) {
        ToggleAllVisibility()
    }
}
