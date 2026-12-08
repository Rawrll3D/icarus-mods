# Erzeugt recipe_data.lua fuer die UE4SS-Mod BarsikRepair: Rezept (D_ProcessorRecipes-Zeile) -> Zutaten
# (D_ItemsStatic-Zeile, Anzahl je Herstellung). Wird beim Herstellen im Inventar gebraucht: der Server holt die
# fehlenden Zutaten vorher aus Kisten im Umkreis in den Rucksack. Quelle: installierte data.pak
# (nach Icarus-Updates neu laufen lassen).
param([string]$Out = "$PSScriptRoot\..\..\server\BarsikRepair\Scripts\recipe_data.lua")
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\pak_lib.ps1"
$ix = Read-PakIndex 'C:\GameServers\icarus\server\Icarus\Content\Data\data.pak'
$rec = [Text.Encoding]::UTF8.GetString((Read-PakFile $ix 'Crafting/D_ProcessorRecipes.json')) | ConvertFrom-Json
$sb = New-Object Text.StringBuilder
[void]$sb.AppendLine('-- automatisch erzeugt von build_rezept_daten.ps1 - nicht von Hand aendern')
[void]$sb.AppendLine('return {')
$n = 0
foreach ($r in $rec.Rows) {
    $parts = @()
    foreach ($i in @($r.Inputs)) {
        if ($i -and $i.Element -and $i.Element.DataTableName -eq 'D_ItemsStatic' -and $i.Element.RowName -and [int]$i.Count -gt 0) {
            $parts += ('{{"{0}",{1}}}' -f $i.Element.RowName, [int]$i.Count)
        }
    }
    if ($parts.Count -gt 0) { [void]$sb.AppendLine(('  ["{0}"] = {{{1}}},' -f $r.Name, ($parts -join ','))); $n++ }
}
[void]$sb.AppendLine('}')
$full = [IO.Path]::GetFullPath($Out)
New-Item -ItemType Directory -Force (Split-Path $full) | Out-Null
[IO.File]::WriteAllText($full, $sb.ToString(), (New-Object Text.UTF8Encoding($false)))
"$n Rezepte mit Zutaten -> $full"
