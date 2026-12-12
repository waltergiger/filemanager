# Looks at a running Dualis window from outside: prints the path line, the status line and the first rows, optionally
# types keys into it first (SendKeys names separated by spaces: DOWN UP ENTER BACKSPACE HOME END F5 …), and saves a
# picture of the window. Used to check a build without clicking through it by hand.
param(
    [string]$Keys = "",
    [string]$Picture = "",
    # Takes the picture of another window of the app whose title contains this text (the viewer, find, synchronize).
    [string]$PictureOf = "",
    # Drags a pane row (by the name shown in its first column, or a tab written "tab:Title") onto another pane row, a tab or a navigation row, with the
    # real mouse pointer. Only done while Dualis is in front and both points lie in its window. -DragShift moves.
    # Clicks the first text of that exact wording (a part of the path line, a column title) with the real pointer,
    # under the same guard as dragging.
    [string]$Click = "",
    [string]$DragFrom = "",
    [string]$DragTo = "",
    [switch]$DragShift,
    # Presses a button by its label through UI Automation (no mouse), after the report.
    [string]$Press = "",
    # With -Press: take the button of that name in the left or the right half of the window (the two navigations
    # hold the same names). Without it the first one found is pressed.
    [ValidateSet("", "left", "right")] [string]$PressSide = "",
    # When more than one Dualis runs (the installed one beside a test build): the process to look at. Without it the
    # copy started from the build folder is preferred, so a test never types into the owner's own window.
    [int]$ProcessId = 0,
    [int]$Rows = 12
)

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms, System.Drawing
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class DualisWin32 {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, uint data, UIntPtr extra);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT p);
    [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr w, uint flags);
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
    public static bool Inside(IntPtr top, int x, int y) { POINT p; p.X = x; p.Y = y; return GetAncestor(WindowFromPoint(p), 2) == top; }
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out int processId);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hWnd, IntPtr hdc, uint flags);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
}
"@

$process = Get-Process Dualis -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 -and (-not $ProcessId -or $_.Id -eq $ProcessId) } |
    Sort-Object { $_.Path -notlike "*\bin\x64\*" } | Select-Object -First 1
if (-not $process) { Write-Error "Dualis is not running."; exit 1 }
# The process may own several windows (the F3 viewer); the main one is titled exactly "Dualis".
$windows = [System.Windows.Automation.AutomationElement]::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children,
    (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $process.Id)))
$main = $windows | Where-Object { $_.Current.Name -eq "Dualis" } | Select-Object -First 1
if (-not $main) { Write-Error "The Dualis main window was not found."; exit 1 }
$handle = [IntPtr]$main.Current.NativeWindowHandle

# True while the window in front belongs to Dualis: the main window or one of its own (the F3 viewer).
function Test-Front {
    $owner = 0
    [DualisWin32]::GetWindowThreadProcessId([DualisWin32]::GetForegroundWindow(), [ref]$owner) | Out-Null
    $owner -eq $process.Id
}

if ($Keys) {
    # Typed keys go to whatever window is in front, so nothing is sent unless that window is Dualis.
    if (-not (Test-Front)) {
        try { [System.Windows.Automation.AutomationElement]::FromHandle($handle).SetFocus() } catch {}
        [DualisWin32]::SetForegroundWindow($handle) | Out-Null
    }
    Start-Sleep -Milliseconds 400
    if (-not (Test-Front)) { Write-Error "Dualis could not be brought to the front; no keys were sent."; exit 1 }
    foreach ($key in $Keys.Split(" ", [StringSplitOptions]::RemoveEmptyEntries)) {
        if (-not (Test-Front)) { Write-Error "Dualis lost the front; stopped sending keys."; exit 1 }
        # A name is a SendKeys key ("DOWN", "F7"); "text:abc" types the letters; "raw:+{F8}" is SendKeys syntax as it is.
        if ($key.StartsWith("raw:")) { [System.Windows.Forms.SendKeys]::SendWait($key.Substring(4)) }
        elseif ($key.StartsWith("text:")) { [System.Windows.Forms.SendKeys]::SendWait($key.Substring(5)) } else { [System.Windows.Forms.SendKeys]::SendWait("{$key}") }
        Start-Sleep -Milliseconds 120
    }
    Start-Sleep -Milliseconds 800
}

$root = [System.Windows.Automation.AutomationElement]::FromHandle($handle)

if ($Click) {
    $hit = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants,
        (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text))) |
        Where-Object { $_.Current.Name -eq $Click -and $_.Current.BoundingRectangle.Width -gt 2 } | Select-Object -First 1
    if (-not $hit) { Write-Error "No text '$Click' on screen."; exit 1 }
    $r = $hit.Current.BoundingRectangle
    $cx = [int]($r.X + $r.Width / 2); $cy = [int]($r.Y + $r.Height / 2)
    if (-not (Test-Front)) {
        try { $root.SetFocus() } catch {}
        [DualisWin32]::SetForegroundWindow($handle) | Out-Null
        Start-Sleep -Milliseconds 400
    }
    if (-not (Test-Front) -or -not [DualisWin32]::Inside($handle, $cx, $cy)) { Write-Error "Dualis is not in front or the point lies outside its window; the mouse was not touched."; exit 1 }
    [DualisWin32]::SetCursorPos($cx, $cy) | Out-Null; Start-Sleep -Milliseconds 150
    [DualisWin32]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 60
    [DualisWin32]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 900
    "clicked: $Click"
}

if ($DragFrom -and $DragTo) {
    $all = [System.Windows.Automation.TreeScope]::Descendants
    $isItem = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::ListItem)
    $isText = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
    $isButton = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
    $rowOf = { param($name) $root.FindAll($all, $isItem) | Where-Object { ($_.FindFirst($all, $isText)).Current.Name -eq $name } | Select-Object -First 1 }
    # "tab:Name" stands for a tab of that title (the first one found; the left pane comes first).
    $tabOf = { param($name) $root.FindAll($all, $isText) | Where-Object { $_.Current.Name -eq $name -and $_.Current.AutomationId -like "Tab*" } | Select-Object -First 1 }
    $from = if ($DragFrom -like "tab:*") { & $tabOf $DragFrom.Substring(4) } else { & $rowOf $DragFrom }
    $to = if ($DragTo -like "tab:*") { & $tabOf $DragTo.Substring(4) } else { & $rowOf $DragTo }
    if (-not $to) { $to = $root.FindAll($all, $isButton) | Where-Object { $_.Current.Name -eq $DragTo -and $_.Current.AutomationId -like "Nav*" } | Select-Object -First 1 }
    if (-not $from -or -not $to) { Write-Error "Row not found: from=$([bool]$from) to=$([bool]$to)"; exit 1 }
    $a = $from.Current.BoundingRectangle; $b = $to.Current.BoundingRectangle
    $x1 = [int]($a.X + [Math]::Min(60, $a.Width / 2)); $y1 = [int]($a.Y + $a.Height / 2); $x2 = [int]($b.X + [Math]::Min(60, $b.Width / 2)); $y2 = [int]($b.Y + $b.Height / 2)
    if (-not (Test-Front)) {
        try { $root.SetFocus() } catch {}
        [DualisWin32]::SetForegroundWindow($handle) | Out-Null
        Start-Sleep -Milliseconds 400
    }
    # The pointer is only taken when both ends of the drag are on Dualis itself, never on another program's window.
    if (-not (Test-Front) -or -not [DualisWin32]::Inside($handle, $x1, $y1) -or -not [DualisWin32]::Inside($handle, $x2, $y2)) {
        Write-Error "Dualis is not in front or a drag point lies outside its window; the mouse was not touched."; exit 1
    }
    [DualisWin32]::SetCursorPos($x1, $y1) | Out-Null; Start-Sleep -Milliseconds 150
    if ($DragShift) { [DualisWin32]::keybd_event(0x10, 0, 0, [UIntPtr]::Zero) }
    [DualisWin32]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 150
    foreach ($i in 1..20) {
        [DualisWin32]::SetCursorPos([int]($x1 + ($x2 - $x1) * $i / 20), [int]($y1 + ($y2 - $y1) * $i / 20)) | Out-Null
        [DualisWin32]::mouse_event(1, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 30
    }
    foreach ($j in 1..4) { [DualisWin32]::mouse_event(1, [uint32]1, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 80 }
    Start-Sleep -Milliseconds $(if ($env:DUALIS_DRAG_REST) { [int]$env:DUALIS_DRAG_REST } else { 300 })
    [DualisWin32]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
    if ($DragShift) { [DualisWin32]::keybd_event(0x10, 0, 2, [UIntPtr]::Zero) }
    Start-Sleep -Milliseconds 900
    "dragged: $DragFrom -> $DragTo$(if ($DragShift) { ' (Shift)' })"
}
function Find-All($element, $type) {
    $element.FindAll([System.Windows.Automation.TreeScope]::Descendants,
        (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, $type)))
}
$paths = @(); $states = @(); $tabLines = @(); $tabsSoFar = @()
foreach ($t in (Find-All $root ([System.Windows.Automation.ControlType]::Text))) {
    $id = $t.Current.AutomationId
    # Tabs come before their pane's path line; the active one is in brackets, a pinned one has a star.
    if ($id -like "Tab*") {
        $label = $t.Current.Name + $(if ($id -like "*Pinned") { "*" } else { "" })
        $tabsSoFar += $(if ($id -like "TabActive*") { "[$label]" } else { $label })
    }
    if ($id -eq "PathText") { $paths += $t.Current.Name; $tabLines += ($tabsSoFar -join "  "); $tabsSoFar = @() }
    if ($id -eq "StatusText") { $states += $t.Current.Name }
}
"theme: " + ((Find-All $root ([System.Windows.Automation.ControlType]::Button) | Where-Object { $_.Current.Name -like "Switch to *" } | ForEach-Object { if ($_.Current.Name -eq "Switch to light") { "dark" } else { "light" } }) -join "")
# One list per pane, left first.
$pane = 0
foreach ($list in (Find-All $root ([System.Windows.Automation.ControlType]::List))) {
    $items = Find-All $list ([System.Windows.Automation.ControlType]::ListItem)
    $focused = @($items | Where-Object { $_.Current.HasKeyboardFocus }).Count -gt 0 -or $list.Current.HasKeyboardFocus
    "--- pane $pane$(if ($focused) { ' (keyboard)' })"
    "tabs:   $($tabLines[$pane])"
    "path:   $($paths[$pane])"
    "status: $($states[$pane])"
    $shown = 0
    foreach ($item in $items) {
        if ($shown -ge $Rows) { break }
        $selected = $false
        try { $selected = $item.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Current.IsSelected } catch {}
        $line = ((Find-All $item ([System.Windows.Automation.ControlType]::Text)) | ForEach-Object { $_.Current.Name }) -join " | "
        "{0} {1}" -f $(if ($selected) { ">" } else { " " }), $line
        $shown++
    }
    $pane++
}
# Navigation rows are buttons; the one its pane is in has a ">" and a state other than online follows in brackets.
$bounds = $root.Current.BoundingRectangle
$middle = $bounds.X + $bounds.Width / 2
$sides = @{ left = @(); right = @() }
foreach ($b in (Find-All $root ([System.Windows.Automation.ControlType]::Button) | Where-Object { $_.Current.AutomationId -like "Nav*" })) {
    $id = $b.Current.AutomationId
    # Tree rows are indented by a dot per level.
    $depth = if ($id -match "\+(\d+)$") { [int]$Matches[1] } else { 0 }
    $label = ("." * $depth) + $(if ($id -like "NavCurrent*") { ">" } else { "" }) + $b.Current.Name + $(if ($id -match "-([a-zA-Z]+)") { " ($($Matches[1]))" } else { "" })
    $side = if ($b.Current.BoundingRectangle.X -lt $middle) { "left" } else { "right" }
    $sides[$side] += $label
}
if ($sides.left.Count) { "nav left:  " + ($sides.left -join ", ") }
if ($sides.right.Count) { "nav right: " + ($sides.right -join ", ") }
$jobText = @(Find-All $root ([System.Windows.Automation.ControlType]::Text) | Where-Object { $_.Current.AutomationId -like "Job*" })
foreach ($t in $jobText) { "$($t.Current.AutomationId): $($t.Current.Name)" }
$buttons = @(Find-All $root ([System.Windows.Automation.ControlType]::Button) | Where-Object { $_.Current.Name -in "Pause","Resume","Cancel","Dismiss" } | ForEach-Object { $_.Current.Name })
if ($buttons.Count) { "job buttons: " + ($buttons -join ", ") }
if ($Press) {
    # In the main window first, then in the app's other windows (find, synchronize).
    $button = $windows | ForEach-Object { Find-All $_ ([System.Windows.Automation.ControlType]::Button); Find-All $_ ([System.Windows.Automation.ControlType]::MenuItem) } | Where-Object { $_.Current.Name -eq $Press } |
        Where-Object { -not $PressSide -or (($_.Current.BoundingRectangle.X -lt $middle) -eq ($PressSide -eq "left")) } | Select-Object -First 1
    if ($button) { $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke(); "pressed: $Press" } else { "no button named $Press" }
}
$menu = @(Find-All $root ([System.Windows.Automation.ControlType]::MenuItem) | ForEach-Object { $_.Current.Name + $(if (-not $_.Current.IsEnabled) { " (off)" } else { "" }) })
if ($menu.Count) { "menu: " + ($menu -join " | ") }
foreach ($t in (Find-All $root ([System.Windows.Automation.ControlType]::Window))) { "dialog: $($t.Current.Name)" }

# Other windows of the app (the F3 viewer): title, note line and the start of the text.
$others = [System.Windows.Automation.AutomationElement]::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children,
    (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $process.Id)))
foreach ($w in $others) {
    if ($w.Current.NativeWindowHandle -eq [int]$handle) { continue }
    "window: $($w.Current.Name)"
    foreach ($t in (Find-All $w ([System.Windows.Automation.ControlType]::Text) | Where-Object { $_.Current.AutomationId -eq "ViewerNote" -or $_.Current.AutomationId -like "Tool*" })) { "  note: $($t.Current.Name)" }
    foreach ($i in (Find-All $w ([System.Windows.Automation.ControlType]::ListItem) | Select-Object -First $Rows)) { "  item: $($i.Current.Name)" }
    foreach ($e in (Find-All $w ([System.Windows.Automation.ControlType]::Edit) | Where-Object { $_.Current.AutomationId -eq "ViewerText" })) {
        $value = $e.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value
        "  text: " + ($value.Substring(0, [Math]::Min(160, $value.Length)) -replace "[\r\n]+", " / ")
    }
}

if ($Picture) {
    $target = $handle
    if ($PictureOf) {
        $other = $windows | Where-Object { $_.Current.Name -like "*$PictureOf*" -and $_.Current.NativeWindowHandle -ne [int]$handle } | Select-Object -First 1
        if ($other) { $target = [IntPtr]$other.Current.NativeWindowHandle } else { "no window titled like $PictureOf" }
    }
    $rect = New-Object DualisWin32+RECT
    [DualisWin32]::GetWindowRect($target, [ref]$rect) | Out-Null
    $bitmap = New-Object System.Drawing.Bitmap ($rect.Right - $rect.Left), ($rect.Bottom - $rect.Top)
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $hdc = $graphics.GetHdc()
    # 2 = PW_RENDERFULLCONTENT, needed for windows drawn by the compositor.
    [DualisWin32]::PrintWindow($target, $hdc, 2) | Out-Null
    $graphics.ReleaseHdc($hdc)
    $graphics.Dispose()
    $bitmap.Save($Picture, [System.Drawing.Imaging.ImageFormat]::Png)
    $bitmap.Dispose()
    "picture: $Picture"
}
