# Lesen/Schreiben von Unreal-Pak v11 (Icarus), nur unverschluesselt.
# Lesen: zlib-komprimiert oder unkomprimiert. Schreiben: unkomprimiert.
# Einbinden: . C:\GameServers\icarus\scripts\pak_lib.ps1

function Read-PakIndex([string]$Path) {
    $fs = [IO.File]::OpenRead($Path)
    try {
        $L = $fs.Length
        $foot = New-Object byte[] 221
        $fs.Position = $L - 221; [void]$fs.Read($foot, 0, 221)
        if ([BitConverter]::ToUInt32($foot, 17) -ne 0x5A6F12E1) { throw "$Path ist kein Pak" }
        $ver = [BitConverter]::ToUInt32($foot, 21)
        if ($ver -ne 11) { throw "Pak-Version $ver nicht unterstuetzt" }
        if ($foot[16] -ne 0) { throw 'Index verschluesselt' }
        $io = [BitConverter]::ToInt64($foot, 25); $is = [BitConverter]::ToInt64($foot, 33)
        $comp = @(); for ($c = 0; $c -lt 5; $c++) { $comp += [Text.Encoding]::ASCII.GetString($foot, 61 + 32 * $c, 32).TrimEnd([char]0) }
        $idx = New-Object byte[] $is; $fs.Position = $io; [void]$fs.Read($idx, 0, $is)
        $p = 0
        $ml = [BitConverter]::ToInt32($idx, $p); $p += 4
        $mount = [Text.Encoding]::ASCII.GetString($idx, $p, $ml - 1); $p += $ml
        $num = [BitConverter]::ToInt32($idx, $p); $p += 4
        $seed = [BitConverter]::ToUInt64($idx, $p); $p += 8
        if ([BitConverter]::ToInt32($idx, $p) -ne 0) { $p += 4 + 36 } else { $p += 4 }
        if ([BitConverter]::ToInt32($idx, $p) -eq 0) { throw 'Kein vollstaendiges Verzeichnis im Pak' }
        $p += 4
        $fdiOff = [BitConverter]::ToInt64($idx, $p); $fdiSize = [BitConverter]::ToInt64($idx, $p + 8); $p += 36
        $encSize = [BitConverter]::ToInt32($idx, $p); $p += 4
        $enc = New-Object byte[] $encSize; [Array]::Copy($idx, $p, $enc, 0, $encSize)
        $fdi = New-Object byte[] $fdiSize; $fs.Position = $fdiOff; [void]$fs.Read($fdi, 0, $fdiSize)
        $files = @{}
        $q = 0; $nd = [BitConverter]::ToInt32($fdi, $q); $q += 4
        for ($d = 0; $d -lt $nd; $d++) {
            $l = [BitConverter]::ToInt32($fdi, $q); $q += 4; $dir = [Text.Encoding]::ASCII.GetString($fdi, $q, $l - 1); $q += $l
            $nf = [BitConverter]::ToInt32($fdi, $q); $q += 4
            for ($f = 0; $f -lt $nf; $f++) {
                $l = [BitConverter]::ToInt32($fdi, $q); $q += 4; $fn = [Text.Encoding]::ASCII.GetString($fdi, $q, $l - 1); $q += $l
                $eo = [BitConverter]::ToInt32($fdi, $q); $q += 4
                $full = ($dir.TrimStart('/') + $fn)
                $files[$full] = Decode-PakEntry $enc $eo
            }
        }
        [pscustomobject]@{ Path = $Path; Mount = $mount; Count = $num; Seed = $seed; Compression = $comp; Files = $files }
    } finally { $fs.Dispose() }
}

function Decode-PakEntry([byte[]]$e, [int]$o) {
    $v = [BitConverter]::ToUInt32($e, $o); $o += 4
    $bs = $v -band 0x3F
    if ($bs -eq 0x3F) { $bs = [BitConverter]::ToUInt32($e, $o); $o += 4 } else { $bs = $bs -shl 11 }
    $blocks = ($v -shr 6) -band 0xFFFF
    $enc = (($v -shr 22) -band 1) -eq 1
    $cm = ($v -shr 23) -band 0x3F
    if ($v -band 0x80000000) { $off = [BitConverter]::ToUInt32($e, $o); $o += 4 } else { $off = [BitConverter]::ToInt64($e, $o); $o += 8 }
    if ($v -band 0x40000000) { $us = [BitConverter]::ToUInt32($e, $o); $o += 4 } else { $us = [BitConverter]::ToInt64($e, $o); $o += 8 }
    if ($cm -ne 0) { if ($v -band 0x20000000) { $sz = [BitConverter]::ToUInt32($e, $o); $o += 4 } else { $sz = [BitConverter]::ToInt64($e, $o); $o += 8 } } else { $sz = $us }
    $hdr = 8 + 8 + 8 + 4 + 20 + 1 + 4
    if ($cm -ne 0) { $hdr += 4 + 16 * $blocks }
    $bl = @()
    if ($blocks -gt 0) {
        if ($blocks -eq 1 -and -not $enc) { $bl += [int64]$sz }
        else { for ($b = 0; $b -lt $blocks; $b++) { $bl += [int64][BitConverter]::ToUInt32($e, $o); $o += 4 } }
    }
    [pscustomobject]@{ Offset = [int64]$off; Size = [int64]$sz; USize = [int64]$us; Method = $cm; Encrypted = $enc; BlockSize = $bs; Blocks = $bl; HeaderSize = $hdr }
}

function Read-PakFile($Index, [string]$Name) {
    $en = $Index.Files[$Name]; if (-not $en) { throw "Datei $Name nicht im Pak" }
    if ($en.Encrypted) { throw 'verschluesselt' }
    $fs = [IO.File]::OpenRead($Index.Path)
    try {
        $start = $en.Offset + $en.HeaderSize
        if ($en.Method -eq 0) { $buf = New-Object byte[] $en.USize; $fs.Position = $start; [void]$fs.Read($buf, 0, $buf.Length); return , $buf }
        $mname = $Index.Compression[$en.Method - 1]
        if ($mname -ne 'Zlib') { throw "Kompression $mname nicht unterstuetzt" }
        $out = New-Object IO.MemoryStream
        $pos = $start
        foreach ($b in $en.Blocks) {
            $cb = New-Object byte[] $b; $fs.Position = $pos; [void]$fs.Read($cb, 0, $b); $pos += $b
            $ms = [IO.MemoryStream]::new($cb, 2, $b - 2)
            $ds = New-Object IO.Compression.DeflateStream($ms, [IO.Compression.CompressionMode]::Decompress)
            $ds.CopyTo($out); $ds.Dispose()
        }
        $r = $out.ToArray()
        if ($r.Length -ne $en.USize) { throw "Groesse falsch: $($r.Length) statt $($en.USize)" }
        return , $r
    } finally { $fs.Dispose() }
}

function Get-PakPathHash([string]$RelPath, [uint64]$Seed) {
    # FNV-1a 64 ueber UTF-16LE des kleingeschriebenen Pfads; Startwert = Offset-Basis + Seed (UE FFnv::MemFnv64)
    $bytes = [Text.Encoding]::Unicode.GetBytes($RelPath.ToLowerInvariant())
    $h = [Numerics.BigInteger]::Parse('14695981039346656037') + [Numerics.BigInteger]$Seed
    $mod = [Numerics.BigInteger]::Pow(2, 64); $h = $h % $mod
    $prime = [Numerics.BigInteger]::Parse('1099511628211')
    foreach ($by in $bytes) { $h = (($h -bxor [Numerics.BigInteger]$by) * $prime) % $mod }
    [uint64]$h
}

function Write-FString([IO.BinaryWriter]$w, [string]$s) { $b = [Text.Encoding]::ASCII.GetBytes($s); $w.Write([int]($b.Length + 1)); $w.Write($b); $w.Write([byte]0) }

function Write-Pak([string]$Out, [hashtable]$Files, [string]$Mount = '../../../Icarus/Content/', [uint64]$Seed = 3520442439) {
    # $Files: relativer Pfad (z. B. data/Crafting/D_ProcessorRecipes.json) -> byte[]
    $sha = [Security.Cryptography.SHA1]::Create()
    $ms = New-Object IO.MemoryStream; $w = New-Object IO.BinaryWriter($ms)
    $names = @($Files.Keys | Sort-Object)
    $encMs = New-Object IO.MemoryStream; $ew = New-Object IO.BinaryWriter($encMs)
    $encOff = @{}
    foreach ($n in $names) {
        $data = [byte[]]$Files[$n]; $off = $ms.Position
        $w.Write([uint64]0); $w.Write([uint64]$data.Length); $w.Write([uint64]$data.Length); $w.Write([uint32]0)
        $w.Write($sha.ComputeHash($data)); $w.Write([byte]0); $w.Write([uint32]0)
        $w.Write($data)
        if ($off -gt [uint32]::MaxValue -or $data.Length -gt [uint32]::MaxValue) { throw 'zu gross' }
        $encOff[$n] = [int]$encMs.Position
        $ew.Write([uint32]3758096384);$ew.Write([uint32]$off); $ew.Write([uint32]$data.Length)
    }
    $ew.Flush(); $encBytes = $encMs.ToArray()
    # Pfad-Hash-Index
    $phiMs = New-Object IO.MemoryStream; $pw = New-Object IO.BinaryWriter($phiMs)
    $pw.Write([int]$names.Count); foreach ($n in $names) { $pw.Write([uint64](Get-PakPathHash $n $Seed)); $pw.Write([int]$encOff[$n]) }; $pw.Write([int]0); $pw.Flush()
    $phi = $phiMs.ToArray()
    # Verzeichnis-Index (alle Elternordner, Wurzel "/")
    $dirs = [ordered]@{ '/' = New-Object Collections.ArrayList }
    foreach ($n in $names) {
        $parts = $n.Split('/'); $acc = ''
        for ($i = 0; $i -lt $parts.Length - 1; $i++) { $acc += $parts[$i] + '/'; if (-not $dirs.Contains($acc)) { $dirs[$acc] = New-Object Collections.ArrayList } }
        $d = if ($parts.Length -gt 1) { $acc } else { '/' }
        [void]$dirs[$d].Add(@($parts[-1], $encOff[$n]))
    }
    $fdiMs = New-Object IO.MemoryStream; $fw = New-Object IO.BinaryWriter($fdiMs)
    $fw.Write([int]$dirs.Count)
    foreach ($k in $dirs.Keys) { Write-FString $fw $k; $fw.Write([int]$dirs[$k].Count); foreach ($f in $dirs[$k]) { Write-FString $fw $f[0]; $fw.Write([int]$f[1]) } }
    $fw.Flush(); $fdi = $fdiMs.ToArray()
    # Primaerindex
    $w.Flush(); $indexOff = $ms.Position
    $phiOff = 0; $fdiOff = 0
    $build = {
        param($phiOff, $fdiOff)
        $im = New-Object IO.MemoryStream; $iw = New-Object IO.BinaryWriter($im)
        Write-FString $iw $Mount; $iw.Write([int]$names.Count); $iw.Write([uint64]$Seed)
        $iw.Write([int]1); $iw.Write([int64]$phiOff); $iw.Write([int64]$phi.Length); $iw.Write($sha.ComputeHash($phi))
        $iw.Write([int]1); $iw.Write([int64]$fdiOff); $iw.Write([int64]$fdi.Length); $iw.Write($sha.ComputeHash($fdi))
        $iw.Write([int]$encBytes.Length); $iw.Write($encBytes); $iw.Write([int]0); $iw.Flush(); , $im.ToArray()
    }
    $tmp = & $build 0 0
    $phiOff = $indexOff + $tmp.Length; $fdiOff = $phiOff + $phi.Length
    $index = & $build $phiOff $fdiOff
    $w.Write($index); $w.Write($phi); $w.Write($fdi)
    # Fusszeile
    $w.Write((New-Object byte[] 16)); $w.Write([byte]0); $w.Write([uint32]0x5A6F12E1); $w.Write([uint32]11)
    $w.Write([int64]$indexOff); $w.Write([int64]$index.Length); $w.Write($sha.ComputeHash($index)); $w.Write((New-Object byte[] 160))
    $w.Flush(); [IO.File]::WriteAllBytes($Out, $ms.ToArray())
}
