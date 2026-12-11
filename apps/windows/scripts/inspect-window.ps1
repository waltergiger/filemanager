# Looks at a running Dualis window from outside: prints the path line, the status line and the first rows, optionally
# types keys into it first (SendKeys names separated by spaces: DOWN UP ENTER BACKSPACE HOME END F5 …), and saves a
# picture of the window. Used to check a build without clicking through it by hand.
param(
    [string]$Keys = "",
    [string]$Picture = "",
    [int]$Rows = 12
)

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms, System.Drawing
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class DualisWin32 {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hWnd, IntPtr hdc, uint flags);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
}
"@

$process = Get-Process Dualis -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
if (-not $process) { Write-Error "Dualis is not running."; exit 1 }
$handle = $process.MainWindowHandle

if ($Keys) {
    # Typed keys go to whatever window is in front, so nothing is sent unless that window is Dualis.
    try { [System.Windows.Automation.AutomationElement]::FromHandle($handle).SetFocus() } catch {}
    [DualisWin32]::SetForegroundWindow($handle) | Out-Null
    Start-Sleep -Milliseconds 400
    if ([DualisWin32]::GetForegroundWindow() -ne $handle) { Write-Error "Dualis could not be brought to the front; no keys were sent."; exit 1 }
    foreach ($key in $Keys.Split(" ", [StringSplitOptions]::RemoveEmptyEntries)) {
        if ([DualisWin32]::GetForegroundWindow() -ne $handle) { Write-Error "Dualis lost the front; stopped sending keys."; exit 1 }
        [System.Windows.Forms.SendKeys]::SendWait("{$key}")
        Start-Sleep -Milliseconds 120
    }
    Start-Sleep -Milliseconds 800
}

$root = [System.Windows.Automation.AutomationElement]::FromHandle($handle)
$texts = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants,
    (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)))
$byId = @{}
foreach ($t in $texts) { if ($t.Current.AutomationId) { $byId[$t.Current.AutomationId] = $t.Current.Name } }
"path:   $($byId['PathText'])"
"status: $($byId['StatusText'])"

$items = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants,
    (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::ListItem)))
"rows realized: $($items.Count)"
$shown = 0
foreach ($item in $items) {
    if ($shown -ge $Rows) { break }
    $cells = $item.FindAll([System.Windows.Automation.TreeScope]::Descendants,
        (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)))
    $selected = $false
    try { $selected = $item.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Current.IsSelected } catch {}
    $line = ($cells | ForEach-Object { $_.Current.Name }) -join " | "
    "{0} {1}" -f $(if ($selected) { ">" } else { " " }), $line
    $shown++
}

if ($Picture) {
    $rect = New-Object DualisWin32+RECT
    [DualisWin32]::GetWindowRect($handle, [ref]$rect) | Out-Null
    $bitmap = New-Object System.Drawing.Bitmap ($rect.Right - $rect.Left), ($rect.Bottom - $rect.Top)
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $hdc = $graphics.GetHdc()
    # 2 = PW_RENDERFULLCONTENT, needed for windows drawn by the compositor.
    [DualisWin32]::PrintWindow($handle, $hdc, 2) | Out-Null
    $graphics.ReleaseHdc($hdc)
    $graphics.Dispose()
    $bitmap.Save($Picture, [System.Drawing.Imaging.ImageFormat]::Png)
    $bitmap.Dispose()
    "picture: $Picture"
}
