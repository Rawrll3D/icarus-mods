# Baut das Mitspieler-Paket dist\ChurchOfBarsik_Icarus_Mods.zip aus diesem Repository.
# Aufruf:  powershell -File tools\build_release.ps1 -Version v1.0.0
# Optional danach veröffentlichen:  -Veroeffentlichen -Notizen "Was ist neu"
param(
    [Parameter(Mandatory)][string]$Version,
    [string]$PaksQuelle = 'C:\GameServers\icarus\mods',              # fertige *_P.pak (Live-Stand)
    [string]$UE4SSBasis = 'C:\GameServers\icarus\mods\ue4ss_basis',  # dwmapi.dll + ue4ss\ ohne eigene Mods
    [switch]$Veroeffentlichen,
    [string]$Notizen = ''
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dist = Join-Path $root 'dist'
$name = 'ChurchOfBarsik_Icarus_Mods'
$st = Join-Path $dist $name
$PAKS = @('ChurchOfBarsik_XP2x_P.pak', 'ChurchOfBarsik_ToolYield2x_P.pak', 'ChurchOfBarsik_RepairBench_P.pak', 'ChurchOfBarsik_StorageNames_P.pak')
$u8 = New-Object Text.UTF8Encoding $false

if (Test-Path $dist) { Remove-Item $dist -Recurse -Force }
New-Item -ItemType Directory -Force "$st\dateien\Paks_mods" | Out-Null

foreach ($f in 'INSTALLIEREN.bat', 'DEINSTALLIEREN.bat', 'ANLEITUNG.txt') { Copy-Item "$root\installer\$f" $st }
Copy-Item "$root\installer\installieren.ps1" "$st\dateien\"
foreach ($p in $PAKS) { Copy-Item (Join-Path $PaksQuelle $p) "$st\dateien\Paks_mods\" }

New-Item -ItemType Directory -Force "$st\dateien\Binaries_Win64" | Out-Null
Copy-Item "$UE4SSBasis\dwmapi.dll" "$st\dateien\Binaries_Win64\"
Copy-Item "$UE4SSBasis\ue4ss" "$st\dateien\Binaries_Win64\" -Recurse
$bc = "$st\dateien\Binaries_Win64\ue4ss\Mods\BarsikCraft"
New-Item -ItemType Directory -Force "$bc\Scripts" | Out-Null
New-Item -ItemType File "$bc\enabled.txt" -Force | Out-Null
foreach ($luaDatei in Get-ChildItem "$root\client\BarsikCraft\Scripts" -Filter *.lua) {   # alle Lua-Dateien (main.lua, kistennamen.lua, ...)
    $lua = [IO.File]::ReadAllText($luaDatei.FullName).Replace('Debug = true,', 'Debug = false,')
    [IO.File]::WriteAllText("$bc\Scripts\$($luaDatei.Name)", $lua, $u8)
}
Set-Content -Path "$st\VERSION.txt" -Value $Version -Encoding ascii

# Zip mit Vorwärts-Schrägstrichen (Compress-Archive in PS 5.1 schreibt Backslashes)
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$zip = Join-Path $dist "$name.zip"
$fs = [IO.File]::Open($zip, 'Create')
$za = New-Object IO.Compression.ZipArchive($fs, [IO.Compression.ZipArchiveMode]::Create)
foreach ($file in Get-ChildItem $st -Recurse -File) {
    $rel = $name + '/' + $file.FullName.Substring($st.Length + 1).Replace('\', '/')
    [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($za, $file.FullName, $rel, [IO.Compression.CompressionLevel]::Optimal)
}
$za.Dispose(); $fs.Dispose()
Write-Host "Gebaut: $zip ($([math]::Round((Get-Item $zip).Length / 1MB, 1)) MB), Version $Version"

if ($Veroeffentlichen) {
    if (-not $Notizen) { $Notizen = "Church of Barsik Icarus-Mods $Version" }
    & gh release create $Version $zip "$root\installer\ChurchOfBarsik_Icarus.bat" --repo Rawrll3D/icarus-mods --title $Version --notes $Notizen
    if ($LASTEXITCODE -ne 0) { throw "gh release create fehlgeschlagen ($LASTEXITCODE)" }
    Write-Host "Veröffentlicht: https://github.com/Rawrll3D/icarus-mods/releases/tag/$Version"
}
