Dualis for Windows
==================

Try it without installing: start Dualis.exe in this folder.

Install for your account (no administrator rights needed):
  right-click Install.ps1 > Run with PowerShell
  or, in a PowerShell window in this folder:
      powershell -ExecutionPolicy Bypass -File .\Install.ps1
It copies this folder to %LOCALAPPDATA%\Programs\Dualis and adds a Start menu entry.
Remove it again with Uninstall.ps1 in that folder, or from Settings > Apps > Installed apps.

First start: the program is not signed. Windows SmartScreen may show "Windows protected your PC";
choose "More info", then "Run anyway". An antivirus may want to scan dualisd.exe (the file and network
core) the first time.

What is in the folder
  Dualis.exe      the window
  dualisd.exe     the core: all file and network work, started by the window
  dualisctl.exe   the same core for the command line (dualisctl help)
  the rest        runtimes of .NET, the Windows App SDK and Swift

Your data
  Settings, the session and mapped volumes:  %APPDATA%\Dualis
  Passwords:  Windows Credential Manager, entries named dev.dualis.volume:...
