# Baut ChurchOfBarsik_RepairBench_P.pak: Reparaturbank ohne Talent ab Stufe 1, aus dem Inventar baubar (wie die Werkbank), aus Grundmaterialien.
# Quelle ist immer die D_ProcessorRecipes.json der installierten Server-Version (nach Updates neu bauen).
# -Reparatur: 'null' = Material bleibt, Menge 0 (Spiel verlangt das Material trotzdem im Inventar, getestet 07.12.)
#             'leer' = Materialliste ganz leer (Test, ob dann kostenlos oder "nicht reparierbar")
#             'normal' = Reparaturkosten unveraendert
param([string]$Out = 'C:\GameServers\icarus\mods\ChurchOfBarsik_RepairBench_P.pak',
      [ValidateSet('null', 'leer', 'normal')][string]$Reparatur = 'null')
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\pak_lib.ps1"

$ix = Read-PakIndex 'C:\GameServers\icarus\server\Icarus\Content\Data\data.pak'
$raw = [Text.Encoding]::ASCII.GetString((Read-PakFile $ix 'Crafting/D_ProcessorRecipes.json'))

# Zeile "Repair_Bench" im Rohtext finden (Format der Datei bleibt sonst unveraendert)
$k = $raw.IndexOf('"Name": "Repair_Bench"')
if ($k -lt 0 -or $raw.IndexOf('"Name": "Repair_Bench"', $k + 5) -ge 0) { throw 'Repair_Bench nicht eindeutig gefunden' }
$s = $raw.LastIndexOf('{', $k); $d = 0; $inStr = $false
for ($e = $s; $e -lt $raw.Length; $e++) {
    $c = $raw[$e]
    if ($inStr) { if ($c -eq '\') { $e++ } elseif ($c -eq '"') { $inStr = $false }; continue }
    if ($c -eq '"') { $inStr = $true } elseif ($c -eq '{') { $d++ } elseif ($c -eq '}') { $d--; if ($d -eq 0) { break } }
}
$row = $raw.Substring($s, $e - $s + 1) | ConvertFrom-Json
if ($row.Outputs[0].Element.RowName -ne 'Repair_Bench') { throw 'Unerwartete Zeile' }

function Elem($n, $c) { [pscustomobject]@{ Element = [pscustomobject]@{ RowName = $n; DataTableName = 'D_ItemsStatic' }; Count = $c } }
$row.Requirement = [pscustomobject]@{ RowName = 'None'; DataTableName = 'D_Talents' }   # kein Talent noetig
# wie die Werkbank direkt aus dem Inventar (Character) baubar, zusaetzlich an Werkbank und den alten Baenken
$sets = @([pscustomobject]@{ RowName = 'Character'; DataTableName = 'D_RecipeSets' }, [pscustomobject]@{ RowName = 'Crafting_Bench'; DataTableName = 'D_RecipeSets' }) + @($row.RecipeSets | ? { $_.RowName -notin 'Character', 'Crafting_Bench' })
$row.RecipeSets = $sets
$row.Inputs = @((Elem 'Wood' 30), (Elem 'Stone' 12), (Elem 'Fiber' 20))   # ohne Leder (Betreiberwunsch)

$newRow = $row | ConvertTo-Json -Depth 20
$new = $raw.Substring(0, $s) + $newRow + $raw.Substring($e + 1)
$chk = $new | ConvertFrom-Json
$r2 = $chk.Rows | ? Name -eq 'Repair_Bench'
if ($chk.Rows.Count -ne ($raw | ConvertFrom-Json).Rows.Count) { throw 'Zeilenzahl veraendert' }

$files = @{ 'data/Crafting/D_ProcessorRecipes.json' = [Text.Encoding]::ASCII.GetBytes($new) }

# Reparatur kostenlos: in D_Durable alle ItemsForRepair-Mengen auf 0 (Material bleibt eingetragen)
$dur = [Text.Encoding]::ASCII.GetString((Read-PakFile $ix 'Traits/D_Durable.json'))
$nA = ([regex]::Matches($dur, '"Amount":')).Count
$nR = ([regex]::Matches($dur, '\{\s*"Item":\s*\{[^{}]*\}\s*,\s*"Amount":\s*[0-9]+\s*\}')).Count
if ($nA -ne $nR) { throw "D_Durable: $nA Amount-Felder, aber $nR Reparatur-Eintraege - Aufbau geaendert, bitte pruefen" }
if ($Reparatur -eq 'null') {
    $durNew = [regex]::Replace($dur, '("Amount":\s*)[0-9]+', '${1}0')
    "D_Durable: $nA Reparaturmengen auf 0"
} elseif ($Reparatur -eq 'leer') {
    $nL = ([regex]::Matches($dur, '"ItemsForRepair":\s*\[[^\[\]]*\{[^\[\]]*\]')).Count
    $durNew = [regex]::Replace($dur, '("ItemsForRepair":\s*)\[[^\[\]]*\{[^\[\]]*\]', '${1}[]')
    "D_Durable: $nL Materiallisten geleert"
}
if ($Reparatur -ne 'normal') {
    $chkD = $durNew | ConvertFrom-Json
    if ($chkD.Rows.Count -ne ($dur | ConvertFrom-Json).Rows.Count) { throw 'D_Durable Zeilenzahl veraendert' }
    $files['data/Traits/D_Durable.json'] = [Text.Encoding]::ASCII.GetBytes($durNew)
}

Write-Pak -Out $Out -Files $files
"Geschrieben: $Out ($((Get-Item $Out).Length) Bytes), $($chk.Rows.Count) Rezepte"
"Repair_Bench: " + ($r2 | ConvertTo-Json -Depth 20 -Compress)
