# Removes what Install.ps1 added: the program folder, the Start menu entry and the "Installed apps" entry.
# Settings, the session and mapped volumes in %APPDATA%\Dualis stay, and so do stored passwords in the Windows
# Credential Manager (entries named dev.dualis.volume:...); remove those by hand if you want them gone.
$ErrorActionPreference = "Stop"
$key = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Dualis"
$target = (Get-ItemProperty $key -ErrorAction SilentlyContinue).InstallLocation
if (-not $target) { $target = Join-Path $env:LOCALAPPDATA "Programs\Dualis" }
if (Get-Process Dualis -ErrorAction SilentlyContinue) { throw "Dualis is running. Close it and run the uninstaller again." }

Remove-Item (Join-Path ([Environment]::GetFolderPath("Programs")) "Dualis.lnk") -Force -ErrorAction SilentlyContinue
Remove-Item $key -Recurse -Force -ErrorAction SilentlyContinue
# This script may be running from inside the folder it removes; PowerShell has read it completely by now.
Set-Location $env:TEMP
# Only a folder that really holds Dualis is removed, whatever the registry entry says.
if ((Test-Path (Join-Path $target "Dualis.exe")) -and (Test-Path (Join-Path $target "dualisd.exe"))) {
    Remove-Item $target -Recurse -Force -Confirm:$false
    "Dualis was removed from $target."
} else {
    "No Dualis installation found in $target; nothing was deleted there."
}
"Settings in $env:APPDATA\Dualis were kept."
