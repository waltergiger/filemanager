# Looks at a running Dualis window from outside: prints the path line, the status line and the first rows, optionally
# types keys into it first (SendKeys names separated by spaces: DOWN UP ENTER BACKSPACE HOME END F5 …), and saves a
# picture of the window. Used to check a build without clicking through it by hand.
param(
    [string]$Keys = "",
    [string]$Picture = "",
    # Takes the picture of another window of the app whose title contains this text (the viewer, find, synchronize).
    [string]$PictureOf = "",
    # Presses a button by its label through UI Automation (no mouse), after the report.
    [string]$Press = "",
    [int]$Rows = 12
)

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms, System.Drawing
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class DualisWin32 {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out int processId);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hWnd, IntPtr hdc, uint flags);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
}
"@

$process = Get-Process Dualis -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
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
$navs = @(Find-All $root ([System.Windows.Automation.ControlType]::Button) | Where-Object { $_.Current.AutomationId -like "Nav*" } | ForEach-Object {
    $id = $_.Current.AutomationId
    $(if ($id -like "NavCurrent*") { ">" } else { "" }) + $_.Current.Name + $(if ($id -match "-(.+)$") { " ($($Matches[1]))" } else { "" })
})
if ($navs.Count) { $half = [int]($navs.Count / 2); "nav left:  " + ($navs[0..($half - 1)] -join ", "); "nav right: " + ($navs[$half..($navs.Count - 1)] -join ", ") }
foreach ($t in (Find-All $root ([System.Windows.Automation.ControlType]::Text) | Where-Object { $_.Current.AutomationId -like "Connect*" -or $_.Current.AutomationId -like "Tool*" })) { "$($t.Current.AutomationId): $($t.Current.Name)" }
# The preview list of a sheet (multi-rename): list items that are not pane rows.
$sheetItems = @(Find-All $root ([System.Windows.Automation.ControlType]::ListItem) | Where-Object { $_.Current.Name -match "→|unchanged" } | Select-Object -First 8)
foreach ($i in $sheetItems) { "preview: $($i.Current.Name)" }
$jobText = @(Find-All $root ([System.Windows.Automation.ControlType]::Text) | Where-Object { $_.Current.AutomationId -like "Job*" })
foreach ($t in $jobText) { "$($t.Current.AutomationId): $($t.Current.Name)" }
$buttons = @(Find-All $root ([System.Windows.Automation.ControlType]::Button) | Where-Object { $_.Current.Name -in "Pause","Resume","Cancel","Dismiss" } | ForEach-Object { $_.Current.Name })
if ($buttons.Count) { "job buttons: " + ($buttons -join ", ") }
if ($Press) {
    # In the main window first, then in the app's other windows (find, synchronize).
    $button = $windows | ForEach-Object { Find-All $_ ([System.Windows.Automation.ControlType]::Button); Find-All $_ ([System.Windows.Automation.ControlType]::MenuItem) } | Where-Object { $_.Current.Name -eq $Press } | Select-Object -First 1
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
