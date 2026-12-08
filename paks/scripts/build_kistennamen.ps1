# Baut ChurchOfBarsik_StorageNames_P.pak: "F halten: Umbenennen" an allen Lagermoebeln.
# - D_Interactions: neue Zeile Interact_RenameStorage (Verhalten wie "Schild bearbeiten", Text "Umbenennen")
# - D_Interactable: neue Zeile Deployable_Storage = Kopie von "Deployable" + Halten-Aktion Umbenennen
# - D_ItemsStatic: Lagermoebel (Tag Item.Deployable.Storage, Inventar, Interactable "Deployable") -> Deployable_Storage
# Den eingegebenen Namen speichert/verteilt der Server (BarsikRepair/kistennamen.lua), angezeigt wird er von BarsikCraft.
# Quelle ist immer die data.pak der installierten Server-Version (nach Icarus-Updates neu bauen).
param([string]$Out = 'C:\GameServers\icarus\mods\ChurchOfBarsik_StorageNames_P.pak',
      [string]$DataPak = 'C:\GameServers\icarus\server\Icarus\Content\Data\data.pak',
      [string]$Text = 'Umbenennen')
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\pak_lib.ps1"
$utf8 = New-Object Text.UTF8Encoding $false

$ix = Read-PakIndex $DataPak
function Get-Raw($p) { $utf8.GetString((Read-PakFile $ix $p)) }

# Zeile (Objekt) mit "Name": "<n>" im Rohtext finden -> Start/Ende
function Find-Row([string]$raw, [string]$name) {
    $k = $raw.IndexOf("`"Name`": `"$name`"")
    if ($k -lt 0 -or $raw.IndexOf("`"Name`": `"$name`"", $k + 5) -ge 0) { throw "$name nicht eindeutig gefunden" }
    $s = $raw.LastIndexOf('{', $k); $d = 0; $inStr = $false
    for ($e = $s; $e -lt $raw.Length; $e++) {
        $c = $raw[$e]
        if ($inStr) { if ($c -eq '\') { $e++ } elseif ($c -eq '"') { $inStr = $false }; continue }
        if ($c -eq '"') { $inStr = $true } elseif ($c -eq '{') { $d++ } elseif ($c -eq '}') { $d--; if ($d -eq 0) { break } }
    }
    return @($s, $e)
}

# 1. D_Interactions: neue Zeile hinter Interact_UpdateSign
$rawI = Get-Raw 'Interactions/D_Interactions.json'
$se = Find-Row $rawI 'Interact_UpdateSign'
$sign = $rawI.Substring($se[0], $se[1] - $se[0] + 1)
$ren = $sign.Replace('"Name": "Interact_UpdateSign"', '"Name": "Interact_RenameStorage"').Replace('Interact_UpdateSign-InteractionText\", \"Update Sign\"', "Interact_RenameStorage-InteractionText\`", \`"$Text\`"")
if ($ren -notmatch 'Interact_RenameStorage-InteractionText' -or $ren -notmatch [regex]::Escape($Text)) { throw 'Interaktionstext nicht ersetzt' }
$newI = $rawI.Substring(0, $se[1] + 1) + ",`n        " + $ren + $rawI.Substring($se[1] + 1)

# 2. D_Interactable: Deployable_Storage = Deployable + Halten Umbenennen
$rawT = Get-Raw 'Traits/D_Interactable.json'
$se = Find-Row $rawT 'Deployable'
$row = $rawT.Substring($se[0], $se[1] - $se[0] + 1) | ConvertFrom-Json
$row.Name = 'Deployable_Storage'
$hold = [pscustomobject]@{ InteractionRow = [pscustomobject]@{ RowName = 'Interact_RenameStorage'; DataTableName = 'D_Interactions' }; Tag = '' }
# Umbenennen zuerst, das Ein/Aus-Halten der Geraete dahinter (bei Kisten ohnehin nicht aktiv)
$row.WorldHoldInteracts = @($hold) + @($row.WorldHoldInteracts)
$newRowT = ($row | ConvertTo-Json -Depth 20)
$newT = $rawT.Substring(0, $se[1] + 1) + ",`n        " + $newRowT + $rawT.Substring($se[1] + 1)

# 3. D_ItemsStatic: Lagermoebel umstellen
$rawS = Get-Raw 'Items/D_ItemsStatic.json'
$jS = $rawS | ConvertFrom-Json
$storage = @($jS.Rows | ? { $_.Interactable.RowName -eq 'Deployable' -and $_.Inventory.RowName -and ($_.Manual_Tags.GameplayTags.TagName -contains 'Item.Deployable.Storage') } | % Name)
$newS = $rawS
foreach ($n in $storage) {
    $se = Find-Row $newS $n
    $blk = $newS.Substring($se[0], $se[1] - $se[0] + 1)
    $rx = [regex]'("Interactable":\s*\{\s*"RowName":\s*")Deployable(")'
    if ($rx.Matches($blk).Count -ne 1) { throw "Interactable in $n nicht eindeutig" }
    $blk2 = $rx.Replace($blk, '${1}Deployable_Storage${2}', 1)
    $newS = $newS.Substring(0, $se[0]) + $blk2 + $newS.Substring($se[1] + 1)
}

# Pruefen
$cI = $newI | ConvertFrom-Json; $cT = $newT | ConvertFrom-Json; $cS = $newS | ConvertFrom-Json
if ($cI.Rows.Count -ne ($rawI | ConvertFrom-Json).Rows.Count + 1) { throw 'D_Interactions Zeilenzahl' }
if ($cT.Rows.Count -ne ($rawT | ConvertFrom-Json).Rows.Count + 1) { throw 'D_Interactable Zeilenzahl' }
if ($cS.Rows.Count -ne $jS.Rows.Count) { throw 'D_ItemsStatic Zeilenzahl' }
$umg = @($cS.Rows | ? { $_.Interactable.RowName -eq 'Deployable_Storage' }).Count
if ($umg -ne $storage.Count) { throw "nur $umg von $($storage.Count) umgestellt" }

$files = @{
    'data/Interactions/D_Interactions.json' = $utf8.GetBytes($newI)
    'data/Traits/D_Interactable.json'       = $utf8.GetBytes($newT)
    'data/Items/D_ItemsStatic.json'         = $utf8.GetBytes($newS)
}
Write-Pak -Out $Out -Files $files
"Geschrieben: $Out ($((Get-Item $Out).Length) Bytes), $($storage.Count) Lagermoebel: $($storage -join ', ')"
