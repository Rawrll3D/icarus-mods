# Erzeugt repair_data.lua fuer die UE4SS-Mod BarsikRepair: Gegenstand (D_ItemsStatic-Zeile) -> maximale Haltbarkeit.
# Quelle: installierte data.pak (nach Icarus-Updates neu laufen lassen).
param([string]$Out = 'C:\GameServers\icarus\mods\BarsikRepair\Scripts\repair_data.lua', [string]$AltOut = '')
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\pak_lib.ps1"
$ix = Read-PakIndex 'C:\GameServers\icarus\server\Icarus\Content\Data\data.pak'
$items = [Text.Encoding]::UTF8.GetString((Read-PakFile $ix 'Items/D_ItemsStatic.json')) | ConvertFrom-Json
$dur = [Text.Encoding]::UTF8.GetString((Read-PakFile $ix 'Traits/D_Durable.json')) | ConvertFrom-Json
$defMax = [int]$dur.Defaults.Max_Durability
$max = @{}; foreach ($r in $dur.Rows) { $max[$r.Name] = if ($null -ne $r.Max_Durability) { [int]$r.Max_Durability } else { $defMax } }
$sb = New-Object Text.StringBuilder
[void]$sb.AppendLine('-- automatisch erzeugt von build_reparatur_daten.ps1 - nicht von Hand aendern')
[void]$sb.AppendLine('return {')
$n = 0
foreach ($it in $items.Rows) {
    $d = $it.Durable.RowName
    if ($d -and $d -ne 'None' -and $max.ContainsKey($d)) { [void]$sb.AppendLine(('  ["{0}"] = {1},' -f $it.Name, $max[$d])); $n++ }
}
[void]$sb.AppendLine('}')
New-Item -ItemType Directory -Force (Split-Path $Out) | Out-Null
[IO.File]::WriteAllText($Out, $sb.ToString(), (New-Object Text.UTF8Encoding($false)))
"$n Gegenstaende mit Haltbarkeit -> $Out"
# Zweite Datei: Veraenderungen (D_Alterations, z. B. "Dauerhaft III" = Durability_3) -> Bonus auf die maximale
# Haltbarkeit in Prozent (Stat BaseMaximumHealth_+%). Damit rechnet die Notloesung das echte Maximum aus.
if (-not $AltOut) { $AltOut = Join-Path (Split-Path $Out) 'alteration_data.lua' }
$alt = [Text.Encoding]::UTF8.GetString((Read-PakFile $ix 'Alterations/D_Alterations.json')) | ConvertFrom-Json
$sb2 = New-Object Text.StringBuilder
[void]$sb2.AppendLine('-- automatisch erzeugt von build_reparatur_daten.ps1 - nicht von Hand aendern')
[void]$sb2.AppendLine('-- Veraenderung -> Bonus maximale Haltbarkeit in Prozent (BaseMaximumHealth_+%)')
[void]$sb2.AppendLine('return {')
$n2 = 0
foreach ($r in $alt.Rows) {
    if (-not $r.Stats) { continue }
    foreach ($p in $r.Stats.PSObject.Properties) {
        if ($p.Name -eq '(Value="BaseMaximumHealth_+%")' -and $r.Name -notmatch 'Building') {
            [void]$sb2.AppendLine(('  ["{0}"] = {1},' -f $r.Name, [int]$p.Value)); $n2++
        }
    }
}
[void]$sb2.AppendLine('}')
[IO.File]::WriteAllText($AltOut, $sb2.ToString(), (New-Object Text.UTF8Encoding($false)))
"$n2 Veraenderungen mit Haltbarkeits-Bonus -> $AltOut"