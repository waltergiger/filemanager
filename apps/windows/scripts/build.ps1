# Builds the core (dualisd) and the Windows app, and puts the core next to the app.
# Usage: .\apps\windows\scripts\build.ps1 [-Configuration Debug|Release] [-Run]
param(
    [ValidateSet("Debug", "Release")] [string]$Configuration = "Debug",
    [switch]$Run
)
$ErrorActionPreference = "Stop"
# swift-nio (below the SFTP provider) has symbolic links in its test data, which git may not create on Windows
# without Developer Mode. For the package checkouts of this build only, links are written as plain files.
$env:GIT_CONFIG_COUNT = "1"
$env:GIT_CONFIG_KEY_0 = "core.symlinks"
$env:GIT_CONFIG_VALUE_0 = "false"
$repo = Resolve-Path (Join-Path $PSScriptRoot "..\..\..")
$core = Join-Path $repo "core"

Push-Location $core
try {
    # Visual Studio 2026's C++ library refuses the Clang that Swift 6.4 ships; the define lets swift-crypto compile.
    swift build -c $Configuration.ToLower() --product dualisd -Xcxx -D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH
    if ($LASTEXITCODE -ne 0) { throw "The core did not build." }
    # A Windows build drops the Mac-only packages from the tracked lock file; that change must never be committed.
    git checkout -- Package.resolved
} finally {
    Pop-Location
}
$daemon = Get-ChildItem (Join-Path $core ".build") -Recurse -Filter dualisd.exe |
    Where-Object { $_.FullName -match $Configuration } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $daemon) { throw "dualisd.exe was not found after the build." }

$project = Join-Path $repo "apps\windows\Dualis\Dualis.csproj"
dotnet build $project -c $Configuration -p:Platform=x64 -nologo -v q
if ($LASTEXITCODE -ne 0) { throw "The app did not build." }
$app = Get-ChildItem (Join-Path $repo "apps\windows\Dualis\bin\x64\$Configuration") -Recurse -Filter Dualis.exe | Select-Object -First 1
Copy-Item $daemon.FullName (Join-Path $app.DirectoryName "dualisd.exe") -Force
# libnfs is a library of its own beside the core (NFS volumes).
$nfs = Join-Path $daemon.DirectoryName "CNFS.dll"
if (Test-Path $nfs) { Copy-Item $nfs $app.DirectoryName -Force }
# libcurl, libarchive and what they need (FTP, archives), when vcpkg has built them: the core loads them from its own folder.
$libraries = Join-Path $repo "apps\windows\vcpkg\vcpkg_installed\x64-windows\bin"
if (Test-Path $libraries) { Copy-Item (Join-Path $libraries "*.dll") $app.DirectoryName -Force }
"Built $($app.FullName)"
if ($Run) { Start-Process $app.FullName }
