# Installs Dualis for the current user: copies this folder to %LOCALAPPDATA%\Programs\Dualis, adds a Start menu
# entry and an entry under "Installed apps". No administrator rights, nothing outside the user's own profile.
# Run it from the unpacked folder:  powershell -ExecutionPolicy Bypass -File .\Install.ps1
param([string]$Target = (Join-Path $env:LOCALAPPDATA "Programs\Dualis"))
$ErrorActionPreference = "Stop"
$source = $PSScriptRoot
if (-not (Test-Path (Join-Path $source "Dualis.exe"))) { throw "Dualis.exe is not in $source. Unpack the whole zip first." }
if (Get-Process Dualis -ErrorAction SilentlyContinue) { throw "Dualis is running. Close it and run the installer again." }

if (Test-Path $Target) { Remove-Item $Target -Recurse -Force -Confirm:$false }
New-Item -ItemType Directory $Target -Force | Out-Null
Copy-Item (Join-Path $source "*") $Target -Recurse -Force
# Files from a downloaded zip carry a mark that makes Windows ask before each start; inside the install folder it is taken off.
Get-ChildItem $Target -Recurse -File | Unblock-File

$shell = New-Object -ComObject WScript.Shell
$link = $shell.CreateShortcut((Join-Path ([Environment]::GetFolderPath("Programs")) "Dualis.lnk"))
$link.TargetPath = Join-Path $Target "Dualis.exe"
$link.WorkingDirectory = $Target
$link.Description = "Dualis file manager"
$link.Save()

$version = (Get-Content (Join-Path $Target "VERSION.txt") -ErrorAction SilentlyContinue | Select-Object -First 1)
$key = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Dualis"
New-Item $key -Force | Out-Null
Set-ItemProperty $key DisplayName "Dualis"
Set-ItemProperty $key DisplayVersion (($version -split " ")[0])
Set-ItemProperty $key Publisher "Dualis"
Set-ItemProperty $key InstallLocation $Target
Set-ItemProperty $key DisplayIcon (Join-Path $Target "Dualis.exe")
Set-ItemProperty $key UninstallString "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Target 'Uninstall.ps1')`""
Set-ItemProperty $key NoModify 1 -Type DWord
Set-ItemProperty $key NoRepair 1 -Type DWord

"Dualis $version is installed in $Target."
"Start it from the Start menu. Your settings and mapped volumes live in $env:APPDATA\Dualis."
