# Church of Barsik – Icarus-Mods: installieren und aktualisieren
# Wird von ChurchOfBarsik_Icarus.bat aus GitHub geladen und ausgeführt.
# Lädt das neueste Release von github.com/Rawrll3D/icarus-mods, prüft die Version und installiert.
param([switch]$Erzwingen)

$ErrorActionPreference = 'Stop'
$REPO  = 'Rawrll3D/icarus-mods'
$ZIPNAME = 'ChurchOfBarsik_Icarus_Mods.zip'
$state = Join-Path $env:LOCALAPPDATA 'ChurchOfBarsik'
$verFile = Join-Path $state 'icarus_version.txt'

function Zeile($t, $f = 'Gray') { Write-Host $t -ForegroundColor $f }
function Ende($code) { Write-Host ''; Read-Host 'Zum Schließen Enter drücken'; exit $code }

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$ProgressPreference = 'SilentlyContinue'   # Download sonst sehr langsam in PowerShell 5.1

Zeile '================================================' Cyan
Zeile '  Church of Barsik – Icarus-Mods (Update)' Cyan
Zeile '================================================' Cyan
Zeile ''

# Windows-Sicherheitsabfrage ("Herausgeber konnte nicht verifiziert werden") fuer die Bat abschalten:
# Die heruntergeladene Bat traegt die Internet-Markierung (Zone.Identifier). Wir entfernen sie bei der Bat,
# die dieses Skript gestartet hat (wie Rechtsklick > Eigenschaften > Zulassen). Wirkt ab dem naechsten Start.
try {
    $bat = $null
    $me = Get-CimInstance Win32_Process -Filter "ProcessId=$PID"
    $parent = Get-CimInstance Win32_Process -Filter "ProcessId=$($me.ParentProcessId)"
    if ($parent -and $parent.CommandLine -match '([A-Za-z]:\\[^"]*?\.(bat|cmd))') { $bat = $Matches[1] }
    if ($bat -and (Test-Path -LiteralPath $bat) -and (Get-Item -LiteralPath $bat -Stream Zone.Identifier -ErrorAction SilentlyContinue)) {
        Unblock-File -LiteralPath $bat
        Zeile 'Windows-Sicherheitsabfrage fuer diese Bat abgeschaltet (ab dem naechsten Start).' DarkGray
        Zeile ''
    }
} catch { }   # nie wegen dieser Komfortfunktion abbrechen

try {
    $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/$REPO/releases/latest" -Headers @{ 'User-Agent' = 'ChurchOfBarsik-Updater' }
} catch {
    Zeile 'GitHub ist gerade nicht erreichbar. Internet prüfen und später nochmal versuchen.' Red
    Zeile "($($_.Exception.Message))"
    Ende 1
}
$neu = $rel.tag_name
$anhang = $rel.assets | Where-Object { $_.name -eq $ZIPNAME } | Select-Object -First 1
if (-not $anhang) { Zeile "Im neuesten Release fehlt $ZIPNAME. Bitte Bescheid sagen." Red; Ende 1 }

$alt = ''
if (Test-Path $verFile) { $alt = (Get-Content $verFile -Raw).Trim() }
Zeile "Neueste Version:     $neu" Green
Zeile ("Installierte Version: " + ($(if ($alt) { $alt } else { '(noch keine)' })))
if ($rel.body) { Zeile ''; Zeile 'Neu in dieser Version:' Cyan; Zeile $rel.body }

if ($alt -eq $neu -and -not $Erzwingen) {
    Zeile ''
    Zeile 'Du bist schon auf dem neuesten Stand.' Green
    $j = Read-Host 'Trotzdem neu installieren (z. B. nach einem Icarus-Update)? (j/n)'
    if ($j -notmatch '^[jJyY]') { Ende 0 }
}

$tmp = Join-Path $env:TEMP ("ChurchOfBarsik_" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force $tmp | Out-Null
try {
    $zip = Join-Path $tmp $ZIPNAME
    Zeile ''
    Zeile "Lade $ZIPNAME ($([math]::Round($anhang.size / 1MB, 1)) MB) ..."
    Invoke-WebRequest -Uri $anhang.browser_download_url -OutFile $zip -UseBasicParsing -Headers @{ 'User-Agent' = 'ChurchOfBarsik-Updater' }
    if ((Get-Item $zip).Length -ne $anhang.size) { throw 'Download unvollständig' }
    Expand-Archive -Path $zip -DestinationPath $tmp -Force
    $inst = Get-ChildItem $tmp -Recurse -Filter 'installieren.ps1' | Select-Object -First 1
    if (-not $inst) { throw 'installieren.ps1 nicht im Paket gefunden' }
    & powershell -NoProfile -ExecutionPolicy Bypass -File $inst.FullName -Automatisch
    $code = $LASTEXITCODE
    if ($code -eq 0) {
        New-Item -ItemType Directory -Force $state | Out-Null
        Set-Content -Path $verFile -Value $neu -Encoding ascii
        Zeile ''
        Zeile "Version $neu ist installiert. Viel Spaß auf Church of Barsik!" Green
        Ende 0
    } else {
        Zeile ''
        Zeile 'Die Installation hat nicht geklappt (siehe oben). Bitte ein Foto von diesem Fenster schicken.' Red
        Ende 1
    }
}
catch {
    Zeile "Fehler: $($_.Exception.Message)" Red
    Ende 1
}
finally {
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
