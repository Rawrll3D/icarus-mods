# Church of Barsik – Icarus-Mods installieren / entfernen
# Wird von INSTALLIEREN.bat bzw. DEINSTALLIEREN.bat aufgerufen.
param(
    [switch]$Entfernen,
    [string]$IcarusPfad = '',     # nur zum Testen: Pfad zu ...\steamapps\common\Icarus
    [switch]$Automatisch          # vom Update-Skript: am Ende nicht auf Enter warten, nur Exit-Code
)

$ErrorActionPreference = 'Stop'
$hier = Split-Path -Parent $MyInvocation.MyCommand.Path
$PAKS = @('ChurchOfBarsik_XP2x_P.pak', 'ChurchOfBarsik_ToolYield2x_P.pak', 'ChurchOfBarsik_RepairBench_P.pak', 'ChurchOfBarsik_StorageNames_P.pak')

function Zeile($text, $farbe = 'Gray') { Write-Host $text -ForegroundColor $farbe }
function Ende($code) {
    if (-not $Automatisch) {
        Write-Host ''
        Read-Host 'Zum Schließen Enter drücken'
    }
    exit $code
}

function Test-IcarusOrdner($p) {
    return ($p -and (Test-Path (Join-Path $p 'Icarus\Binaries\Win64\Icarus-Win64-Shipping.exe')))
}

function Find-Icarus {
    $kandidaten = New-Object System.Collections.Generic.List[string]
    $steam = $null
    foreach ($key in 'HKCU:\Software\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'HKLM:\SOFTWARE\Valve\Steam') {
        try {
            $it = Get-ItemProperty $key -ErrorAction Stop
            if ($it.SteamPath) { $steam = $it.SteamPath; break }
            if ($it.InstallPath) { $steam = $it.InstallPath; break }
        } catch {}
    }
    $libs = New-Object System.Collections.Generic.List[string]
    if ($steam) {
        $steam = $steam -replace '/', '\'
        $libs.Add($steam)
        $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
        if (Test-Path $vdf) {
            foreach ($m in [regex]::Matches((Get-Content $vdf -Raw), '"path"\s+"([^"]+)"')) {
                $libs.Add(($m.Groups[1].Value -replace '\\\\', '\'))
            }
        }
    }
    $libs.Add('C:\Program Files (x86)\Steam')
    foreach ($l in $libs) { $kandidaten.Add((Join-Path $l 'steamapps\common\Icarus')) }
    foreach ($k in $kandidaten) { if (Test-IcarusOrdner $k) { return $k } }
    return $null
}

# Ton-Fix: Icarus nutzt FMOD und setzt dessen Kanal-Grenze nicht (Standard vermutlich 64 hoerbare Toene). In einer
# Basis mit vielen Maschinen ist die schnell voll -> die meisten Geraeusche fehlen. Wir heben sie in der
# Benutzer-Engine.ini an (getestet 12.12. beim Betreiber). Eigener Abschnitt, andere Eintraege bleiben unberuehrt.
$FMOD_ABSCHNITT = '[/Script/FMODStudio.FMODSettings]'
$FMOD_WERTE = @('RealChannelCount=256', 'TotalChannelCount=1024')
function Set-TonFix([switch]$Weg) {
    $dir = Join-Path $env:LOCALAPPDATA 'Icarus\Saved\Config\WindowsNoEditor'
    $ini = Join-Path $dir 'Engine.ini'
    $zeilen = @()
    if (Test-Path $ini) { $zeilen = @(Get-Content -LiteralPath $ini) }
    elseif ($Weg) { return }
    # unseren Abschnitt (falls vorhanden) herausnehmen
    $neu = New-Object System.Collections.Generic.List[string]
    $drin = $false
    foreach ($z in $zeilen) {
        if ($z.Trim() -match '^\[.*\]$') { $drin = ($z.Trim() -eq $FMOD_ABSCHNITT) }
        if (-not $drin) { $neu.Add($z) }
    }
    while ($neu.Count -gt 0 -and $neu[$neu.Count - 1].Trim() -eq '') { $neu.RemoveAt($neu.Count - 1) }
    if (-not $Weg) {
        $neu.Add(''); $neu.Add($FMOD_ABSCHNITT); foreach ($w in $FMOD_WERTE) { $neu.Add($w) }
    }
    New-Item -ItemType Directory -Force $dir | Out-Null
    if ((Test-Path $ini) -and -not (Test-Path "$ini.vor_tonfix")) { Copy-Item -LiteralPath $ini "$ini.vor_tonfix" }
    [IO.File]::WriteAllLines($ini, [string[]]$neu, (New-Object Text.UTF8Encoding $false))
}

Zeile '================================================' Cyan
if ($Entfernen) { Zeile '  Church of Barsik – Icarus-Mods ENTFERNEN' Cyan }
else            { Zeile '  Church of Barsik – Icarus-Mods installieren' Cyan }
Zeile '================================================' Cyan
Zeile ''

# 1) Icarus finden
$ica = $IcarusPfad
if (-not (Test-IcarusOrdner $ica)) { $ica = Find-Icarus }
if (-not $ica) {
    Zeile 'Icarus wurde nicht automatisch gefunden.' Yellow
    Zeile 'So findest du den Ordner: Steam -> Bibliothek -> Rechtsklick auf "Icarus" ->'
    Zeile 'Verwalten -> Lokale Dateien durchsuchen. Den Pfad oben aus der Adresszeile kopieren.'
    Zeile '(Er endet auf ...\steamapps\common\Icarus)'
    $ica = (Read-Host 'Pfad hier einfügen und Enter drücken').Trim('" ')
    if (-not (Test-IcarusOrdner $ica)) {
        Zeile "In diesem Ordner liegt kein Icarus: $ica" Red
        Ende 1
    }
}
Zeile "Icarus gefunden: $ica" Green
$win64 = Join-Path $ica 'Icarus\Binaries\Win64'
$paksZiel = Join-Path $ica 'Icarus\Content\Paks\mods'

# 2) Icarus darf nicht laufen
while (Get-Process -Name 'Icarus-Win64-Shipping', 'Icarus' -ErrorAction SilentlyContinue) {
    Zeile ''
    Zeile 'Icarus läuft gerade. Bitte das Spiel komplett beenden.' Yellow
    Read-Host 'Danach Enter drücken'
}

try {
    if ($Entfernen) {
        Zeile ''
        $ok = Read-Host 'Wirklich alle Church-of-Barsik-Mods entfernen? (j/n)'
        if ($ok -notmatch '^[jJyY]') { Zeile 'Abgebrochen, nichts geändert.'; Ende 0 }
        foreach ($p in $PAKS) {
            $f = Join-Path $paksZiel $p
            if (Test-Path $f) { Remove-Item $f -Force; Zeile "entfernt: $p" }
        }
        $dll = Join-Path $win64 'dwmapi.dll'
        if (Test-Path $dll) { Remove-Item $dll -Force; Zeile 'entfernt: dwmapi.dll' }
        $ue = Join-Path $win64 'ue4ss'
        if (Test-Path $ue) { Remove-Item $ue -Recurse -Force; Zeile 'entfernt: Ordner ue4ss' }
        try { Set-TonFix -Weg; Zeile 'entfernt: Ton-Fix aus Engine.ini' } catch { Zeile "Ton-Fix nicht entfernt: $($_.Exception.Message)" Yellow }
        Zeile ''
        Zeile 'Fertig. Icarus ist wieder ohne Mods (passt so aber nicht mehr zum Server "Church of Barsik").' Green
        Ende 0
    }

    # 3) Paks
    Zeile ''
    Zeile 'Kopiere die Spieldaten-Mods ...'
    New-Item -ItemType Directory -Force $paksZiel | Out-Null
    foreach ($p in $PAKS) {
        Copy-Item (Join-Path $hier "Paks_mods\$p") (Join-Path $paksZiel $p) -Force
        Zeile "  $p"
    }

    # 4) UE4SS + BarsikCraft
    Zeile 'Kopiere UE4SS und BarsikCraft (Craften aus Kisten) ...'
    Copy-Item (Join-Path $hier 'Binaries_Win64\dwmapi.dll') (Join-Path $win64 'dwmapi.dll') -Force
    Copy-Item (Join-Path $hier 'Binaries_Win64\ue4ss') $win64 -Recurse -Force
    Zeile '  dwmapi.dll und Ordner ue4ss'

    # 5) alte Mod 277 abschalten
    $alt = Join-Path $win64 'ue4ss\Mods\IcarusCraftNet\enabled.txt'
    if (Test-Path $alt) {
        $off = "$alt.off"
        if (Test-Path $off) { Remove-Item $off -Force }
        Rename-Item $alt 'enabled.txt.off'
        Zeile '  alte Mod "IcarusCraftNet" (Taste N) abgeschaltet' Yellow
    }

    # 6) Ton-Fix (fehlende Geraeusche in grossen Basen)
    try { Set-TonFix; Zeile 'Ton-Fix eingetragen (mehr gleichzeitige Geräusche, Engine.ini)' }
    catch { Zeile "  Hinweis: Ton-Fix nicht eingetragen ($($_.Exception.Message)) – Mods funktionieren trotzdem." Yellow }

    # 7) Prüfen
    $fehler = 0
    foreach ($p in $PAKS) {
        $a = (Get-FileHash (Join-Path $hier "Paks_mods\$p")).Hash
        $b = (Get-FileHash (Join-Path $paksZiel $p)).Hash
        if ($a -ne $b) { $fehler++; Zeile "  FEHLER: $p ist nicht richtig angekommen" Red }
    }
    if (-not (Test-Path (Join-Path $win64 'ue4ss\Mods\BarsikCraft\enabled.txt'))) { $fehler++; Zeile '  FEHLER: BarsikCraft fehlt' Red }

    Zeile ''
    if ($fehler -eq 0) {
        Zeile 'Fertig! Alles ist installiert.' Green
        Zeile 'Jetzt Icarus normal über Steam starten und "Church of Barsik" beitreten.'
        Zeile 'Falls Windows Defender bei dwmapi.dll warnt: Die Datei gehört zu UE4SS (Mod-Werkzeug).'
        Ende 0
    } else {
        Zeile "Es gab $fehler Fehler. Bitte Bescheid sagen und ein Foto von diesem Fenster schicken." Red
        Ende 1
    }
}
catch {
    Zeile ''
    Zeile "Fehler: $($_.Exception.Message)" Red
    Zeile 'Häufige Ursache: Icarus läuft noch oder Steam aktualisiert gerade. Bitte Bescheid sagen.' Yellow
    Ende 1
}
