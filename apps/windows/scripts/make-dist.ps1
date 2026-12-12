# Builds a folder and a zip that run on a Windows PC without Swift, .NET or Visual Studio installed:
#   build\Dualis-<version>-win-x64\      the app, the core, their runtimes, Install.ps1 / Uninstall.ps1
#   build\Dualis-<version>-win-x64.zip   the same, for copying to another PC
# Usage: .\apps\windows\scripts\make-dist.ps1
$ErrorActionPreference = "Stop"
# swift-nio (below the SFTP provider) has symbolic links in its test data, which git may not create on Windows
# without Developer Mode. For the package checkouts of this build only, links are written as plain files.
$env:GIT_CONFIG_COUNT = "1"
$env:GIT_CONFIG_KEY_0 = "core.symlinks"
$env:GIT_CONFIG_VALUE_0 = "false"
$repo = (Resolve-Path (Join-Path $PSScriptRoot "..\..\..")).Path
$version = (Get-Content (Join-Path $repo "VERSION") -Raw).Trim()
$build = (git -C $repo rev-list --count HEAD).Trim()
$name = "Dualis-$version-win-x64"
$out = Join-Path $repo "build\$name"

# 1. The core, optimized.
Push-Location (Join-Path $repo "core")
try {
    foreach ($product in "dualisd", "dualisctl") {
        # Visual Studio 2026's C++ library refuses the Clang that Swift 6.4 ships; the define lets swift-crypto compile.
        swift build -c release --product $product -Xcxx -D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH
        if ($LASTEXITCODE -ne 0) { throw "The core ($product) did not build." }
    }
    # A Windows build drops the Mac-only packages from the tracked lock file; that change must never be committed.
    git checkout -- Package.resolved
} finally {
    Pop-Location
}
$products = Get-ChildItem (Join-Path $repo "core\.build") -Recurse -Filter dualisd.exe |
    Where-Object { $_.FullName -match "Release" } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $products) { throw "The release build of dualisd.exe was not found." }

# 2. The app with .NET and the Windows App SDK inside, so the target PC needs neither. This is a build, not
#    `dotnet publish`: publish leaves out the compiled XAML (.xbf) of an unpackaged WinUI app, and the program
#    then dies at start without a window.
if (Test-Path $out) { Remove-Item $out -Recurse -Force -Confirm:$false }
$project = Join-Path $repo "apps\windows\Dualis"
dotnet build (Join-Path $project "Dualis.csproj") -c Release -r win-x64 --self-contained true -p:Platform=x64 `
    -p:Version=$version -p:FileVersion="$version.$build" -nologo -v q
if ($LASTEXITCODE -ne 0) { throw "The app did not build." }
$built = Get-ChildItem (Join-Path $project "bin\x64\Release") -Recurse -Filter Dualis.exe |
    Where-Object { $_.DirectoryName -match "win-x64$" } | Select-Object -First 1
if (-not $built) { throw "The release build of Dualis.exe was not found." }
foreach ($needed in "Dualis.pri", "MainWindow.xbf", "coreclr.dll") {
    if (-not (Test-Path (Join-Path $built.DirectoryName $needed))) { throw "The app build is incomplete: $needed is missing." }
}
New-Item -ItemType Directory $out -Force | Out-Null
Copy-Item (Join-Path $built.DirectoryName "*") $out -Recurse
# Debug symbols are of no use on another PC and make up a good part of the size.
Get-ChildItem $out -Recurse -Filter *.pdb | Remove-Item -Force -Confirm:$false

# 3. The core beside the app, with the Swift runtime it loads at start.
Copy-Item $products.FullName $out
Copy-Item (Join-Path $products.DirectoryName "dualisctl.exe") $out
# libnfs is a library of its own beside the core (NFS volumes).
Copy-Item (Join-Path $products.DirectoryName "CNFS.dll") $out
$runtime = Split-Path (Get-Command swiftCore.dll -ErrorAction Stop).Source
Get-ChildItem $runtime -Filter *.dll | Copy-Item -Destination $out
# libcurl, libarchive and what they need (FTP, archives), when vcpkg has built them.
$libraries = Join-Path $repo "apps\windows\vcpkg\vcpkg_installed\x64-windows\bin"
if (Test-Path $libraries) { Copy-Item (Join-Path $libraries "*.dll") $out -Force }
# The Swift runtime needs Microsoft's C runtime; a PC without Visual Studio or the redistributable does not have it.
foreach ($dll in "vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll") {
    $source = Join-Path $env:WINDIR "System32\$dll"
    if ((Test-Path $source) -and -not (Test-Path (Join-Path $out $dll))) { Copy-Item $source $out }
}

# 4. Install and uninstall for one user, without administrator rights.
Copy-Item (Join-Path $PSScriptRoot "dist\Install.ps1"), (Join-Path $PSScriptRoot "dist\Uninstall.ps1"), (Join-Path $PSScriptRoot "dist\README.txt") $out
# Shown in About Dualis. Date and author come from git, so nothing personal is written into the sources.
$date = (git -C $repo log -1 --format=%cs).Trim()
$author = ((git -C $repo config user.name) -replace '[<>&]', '').Trim()
Set-Content (Join-Path $out "VERSION.txt") @("$version (build $build, $(git -C $repo rev-parse --short HEAD))", "Date: $date", "Author: $author") -Encoding utf8

# 5. One file to carry.
$zip = Join-Path $repo "build\$name.zip"
if (Test-Path $zip) { Remove-Item $zip -Force -Confirm:$false }
Compress-Archive -Path $out -DestinationPath $zip
$size = [math]::Round((Get-Item $zip).Length / 1MB)
"Built $out"
"Built $zip ($size MB)"
