param([string]$Template, [string]$OrigJson, [string]$Out, [double]$Factor = 2,
      [string]$RowStruct = '/Script/Icarus.ExperienceEvent', [string]$Field = 'ExperienceGranted')
$ErrorActionPreference = 'Stop'
$b = [IO.File]::ReadAllBytes($Template)
$sha = [Security.Cryptography.SHA1]::Create()
function U32($a, $o) { [BitConverter]::ToUInt32($a, $o) }
function U64($a, $o) { [BitConverter]::ToUInt64($a, $o) }

# --- Vorlage auslesen (Pak v11, 2 unkomprimierte Eintraege) ---
$L = $b.Length
$foot = $L - 221
if ((U32 $b ($foot + 17)) -ne 0x5A6F12E1 -or (U32 $b ($foot + 21)) -ne 11) { throw 'Kein Pak v11' }
$idxOff = [int](U64 $b ($foot + 25)); $idxSize = [int](U64 $b ($foot + 33))
$p = $idxOff
$mlen = [int](U32 $b $p); $p += 4 + $mlen
if ((U32 $b $p) -ne 2) { throw 'Erwartet 2 Eintraege' }; $p += 4
$p += 8                                   # PathHashSeed
if ((U32 $b $p) -ne 1) { throw 'kein PHI' }; $p += 4
$posPhiOff = $p; $phiOff = [int](U64 $b $p); $phiSize = [int](U64 $b ($p + 8)); $p += 36
if ((U32 $b $p) -ne 1) { throw 'kein FDI' }; $p += 4
$posFdiOff = $p; $fdiOff = [int](U64 $b $p); $fdiSize = [int](U64 $b ($p + 8)); $p += 36
$encSize = [int](U32 $b $p); $p += 4; $encPos = $p
if ($encSize -ne 24) { throw 'Unerwartete Eintragsliste' }
$e1Off = U32 $b ($encPos + 4); $e1Size = [int](U32 $b ($encPos + 8))
$e2Off = [int](U32 $b ($encPos + 16)); $e2Size = [int](U32 $b ($encPos + 20))
if ($e1Off -ne 0 -or $e2Off -ne (53 + $e1Size)) { throw 'Unerwartete Anordnung' }
$jsonOld = [Text.Encoding]::ASCII.GetString($b, 53, $e1Size)
if (-not $jsonOld.Contains("`"$RowStruct`"")) { throw "Eintrag 1 ist nicht $RowStruct" }

# --- neue Tabelle: aktuelle Spieltabelle, Feld(er) * Faktor ---
$orig = [IO.File]::ReadAllText($OrigJson)
if (-not $orig.Contains("`"$RowStruct`"")) { throw "Originaltabelle ist nicht $RowStruct" }
$inv = [Globalization.CultureInfo]::InvariantCulture
$n = 0
$new = [regex]::Replace($orig, "(`"(?:$Field)`":\s*)(-?[0-9]+(?:\.[0-9]+)?(?:[eE][-+]?[0-9]+)?)", {
    param($m) $script:n++
    $v = [double]::Parse($m.Groups[2].Value, $inv) * $Factor
    $s = if ($m.Groups[2].Value -match '[.eE]') { $v.ToString('R', $inv) } else { [string][int64][Math]::Round($v) }
    $m.Groups[1].Value + $s })
$null = $new | ConvertFrom-Json
$data1 = [Text.Encoding]::ASCII.GetBytes($new)
$delta = $data1.Length - $e1Size

# --- neu zusammensetzen ---
$h1 = $b[0..52]
[BitConverter]::GetBytes([uint64]$data1.Length).CopyTo($h1, 8)
[BitConverter]::GetBytes([uint64]$data1.Length).CopyTo($h1, 16)
$sha.ComputeHash($data1).CopyTo($h1, 28)

$rest = $b[$e2Off..($idxOff - 1)]                       # Kopf + Daten von Eintrag 2 (unveraendert)
$index = $b[$idxOff..($idxOff + $idxSize - 1)]
$rel = { param($abs) $abs - $idxOff }
[BitConverter]::GetBytes([uint64]($phiOff + $delta)).CopyTo($index, (& $rel $posPhiOff))
[BitConverter]::GetBytes([uint64]($fdiOff + $delta)).CopyTo($index, (& $rel $posFdiOff))
[BitConverter]::GetBytes([uint32]$data1.Length).CopyTo($index, (& $rel ($encPos + 8)))
[BitConverter]::GetBytes([uint32]($e2Off + $delta)).CopyTo($index, (& $rel ($encPos + 16)))
$tail = $b[($idxOff + $idxSize)..($foot - 1)]          # PHI + FDI unveraendert
$footer = $b[$foot..($L - 1)]
[BitConverter]::GetBytes([uint64]($idxOff + $delta)).CopyTo($footer, 25)
$sha.ComputeHash($index).CopyTo($footer, 41)

$ms = New-Object IO.MemoryStream
foreach ($part in @($h1, $data1, $rest, $index, $tail, $footer)) { $ms.Write($part, 0, $part.Length) }
[IO.File]::WriteAllBytes($Out, $ms.ToArray())
"Geschrieben: $Out ($($ms.Length) Bytes), $n Werte x$Factor, Tabelle $($data1.Length) Bytes"
