#requires -version 5.1
<#
    Buckshot Multiplayer Essentials - Steam edition installer.

    What it does, in order:
      1. finds the game (registry + Steam library folders), or uses -GameDir
      2. copies the mod files you pick into <game>\mods
      3. patches <game>\Buckshot Roulette.exe in place so it loads them,
         keeping the untouched original beside it as
         "Buckshot Roulette (vanilla).exe"

    The patch is a deterministic byte-level rebuild of the game's own data pack
    with one script (res://scripts/Steam.gd, the autoload that runs first)
    replaced by the mod loader. Every other packed file is copied across
    untouched and then re-hashed to prove it.

    Nothing is downloaded, nothing is written outside the game folder and the
    temp folder, and no executable is shipped: this is plain PowerShell plus
    plain text mod files. Uninstall.bat reverses all of it.

    Options (all optional; the menu asks for anything missing):
      -GameDir  <dir>              folder holding "Buckshot Roulette.exe"
      -Mods     both|bots|rr       skip the menu
      -Uninstall                   restore the original exe, remove the mods
      -Quiet                       never prompt; fail instead of asking
#>
param(
    [string]$GameDir = "",
    [ValidateSet("both", "bots", "rr")]
    [string]$Mods = "",
    [switch]$Uninstall,
    [switch]$Quiet
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version 2.0

# The build this patcher has been tested against (Steam, v2.2.0.6 as of late 2026).
$KnownMd5 = "D055790F1D363F144AE373FB19A08740"

# Mod files the installer owns. Anything else in <game>\mods is left alone.
$ManagedMods = @("bot_seats.gd", "bot_brain.gd", "rr_round_randomizer.gd")
$AlwaysMods = @("mp_essentials.gd", "bot_mind.gd")
$Selection = @{
    both = @("bot_seats.gd", "bot_brain.gd", "rr_round_randomizer.gd")
    bots = @("bot_seats.gd", "bot_brain.gd")
    rr   = @("rr_round_randomizer.gd")
}

$ExeName = "Buckshot Roulette.exe"
$VanillaName = "Buckshot Roulette (vanilla).exe"
$OverlayPath = "res://scripts/Steam.gd"
$Marker = "BootMods"

# ---------------------------------------------------------------------------
# Output helpers
# ---------------------------------------------------------------------------

function Say($text) { Write-Host $text }
function Say-Step($text) { Write-Host ""; Write-Host "== $text" }
function Stop-Install($text) {
    Write-Host ""
    Write-Host "ERROR: $text" -ForegroundColor Red
    throw $text
}

# ---------------------------------------------------------------------------
# Finding the game
# ---------------------------------------------------------------------------

function Get-SteamLibraryRoots {
    $roots = New-Object System.Collections.Generic.List[string]
    $keys = @(
        "HKCU:\Software\Valve\Steam",
        "HKLM:\SOFTWARE\WOW6432Node\Valve\Steam",
        "HKLM:\SOFTWARE\Valve\Steam"
    )
    foreach ($key in $keys) {
        $steam = $null
        try { $steam = (Get-ItemProperty -Path $key -ErrorAction Stop).SteamPath } catch { }
        if (-not $steam) { continue }
        $steam = $steam -replace '/', '\'
        if (-not ($roots -contains $steam)) { $roots.Add($steam) }
        $vdf = Join-Path $steam "steamapps\libraryfolders.vdf"
        if (Test-Path $vdf) {
            foreach ($m in [regex]::Matches((Get-Content -Raw $vdf), '"path"\s*"([^"]+)"')) {
                $p = $m.Groups[1].Value -replace '\\\\', '\'
                if (-not ($roots -contains $p)) { $roots.Add($p) }
            }
        }
    }
    return $roots
}

function Find-GameDir {
    foreach ($root in Get-SteamLibraryRoots) {
        $dir = Join-Path $root "steamapps\common\Buckshot Roulette\Buckshot Roulette_windows"
        if (Test-Path (Join-Path $dir $ExeName)) { return $dir }
    }
    return $null
}

function Resolve-GameDir([string]$dir) {
    if (-not $dir) { return $null }
    $dir = $dir.Trim('"').Trim()
    $dir = $dir -replace '/', '\'
    if (Test-Path (Join-Path $dir $ExeName)) { return $dir }
    $nested = Join-Path $dir "Buckshot Roulette_windows"
    if (Test-Path (Join-Path $nested $ExeName)) { return $nested }
    return $null
}

# ---------------------------------------------------------------------------
# The pack: header, entry table, data region, trailer
# ---------------------------------------------------------------------------

function Align16([int64]$n) {
    return [int64]([math]::Ceiling($n / 16.0) * 16)
}

function Read-At([System.IO.FileStream]$fs, [int64]$pos, [int]$count) {
    $fs.Position = $pos
    $buf = [byte[]]::new($count)
    $got = 0
    while ($got -lt $count) {
        $n = $fs.Read($buf, $got, $count - $got)
        if ($n -le 0) { Stop-Install "unexpected end of file while reading the pack" }
        $got += $n
    }
    return ,$buf
}

function U32([byte[]]$b, [int]$at) { return [BitConverter]::ToUInt32($b, $at) }
function U64([byte[]]$b, [int]$at) { return [BitConverter]::ToUInt64($b, $at) }

function Read-Pack([string]$path) {
    $fs = [System.IO.File]::Open($path, 'Open', 'Read', 'Read')
    try {
        $len = $fs.Length
        if ($len -lt 4096) { Stop-Install "that file is far too small to be the game" }

        $trailer = Read-At $fs ($len - 12) 12
        $magic = [System.Text.Encoding]::ASCII.GetString($trailer, 8, 4)
        if ($magic -ne "GDPC") { Stop-Install "'$path' has no Godot 4 pack trailer (wrong exe?)" }
        $packSize = U64 $trailer 0
        $off = $len - 12 - $packSize
        if ($off -lt 0 -or $off -gt ($len - 112)) { Stop-Install "the pack trailer points outside the file" }

        $head = Read-At $fs $off 100
        $packVersion = U32 $head 4
        if ($packVersion -ne 2) { Stop-Install "unexpected pack version $packVersion (this build is not the Godot 4 format this installer knows)" }
        $count = U32 $head 96
        if ($count -le 0 -or $count -gt 500000) { Stop-Install "unexpected entry count $count" }

        $entries = New-Object System.Collections.Generic.List[object]
        $pos = [int64]$off + 100
        for ($i = 0; $i -lt $count; $i++) {
            $plenBuf = Read-At $fs $pos 4
            $plen = [int](U32 $plenBuf 0)
            $pos += 4
            $raw = Read-At $fs $pos $plen
            $pos += $plen
            $nul = [Array]::IndexOf($raw, [byte]0)
            if ($nul -lt 0) { $nul = $raw.Length }
            $entryPath = [System.Text.Encoding]::UTF8.GetString($raw, 0, $nul)

            $meta = Read-At $fs $pos 36
            $pos += 36
            $entries.Add([pscustomobject]@{
                Path   = $entryPath
                Offset = U64 $meta 0
                Size   = U64 $meta 8
                Md5    = @($meta[16..31])
                Flags  = U32 $meta 32
            })
        }

        return [pscustomobject]@{
            Path        = $path
            Length      = $len
            Offset      = [int64]$off
            PackVersion = $packVersion
            VerMajor    = U32 $head 8
            VerMinor    = U32 $head 12
            VerPatch    = U32 $head 16
            Flags       = U32 $head 20
            FileBase    = [int64](U64 $head 24)
            Reserved    = @($head[32..95])
            Count       = $count
            Entries     = $entries
            TableLen    = [int64]($pos - ($off + 100))
            DataEnd     = [int64]0
        }
    } finally { $fs.Dispose() }
}

function Get-DataEnd($pack) {
    # Entry offsets are relative to file_base; the data region is exe-absolute.
    $max = [int64]0
    foreach ($e in $pack.Entries) {
        $eEnd = [int64]$e.Offset + [int64]$e.Size
        if ($eEnd -gt $max) { $max = $eEnd }
    }
    return [int64]$pack.FileBase + $max
}

function Read-EntryBytes($pack, $entry) {
    $fs = [System.IO.File]::Open($pack.Path, 'Open', 'Read', 'Read')
    try {
        return Read-At $fs ([int64]$pack.FileBase + [int64]$entry.Offset) ([int]$entry.Size)
    } finally { $fs.Dispose() }
}

function Test-Patched($pack) {
    $entry = $pack.Entries | Where-Object { $_.Path -eq $OverlayPath } | Select-Object -First 1
    if (-not $entry) { return $false }
    $bytes = Read-EntryBytes $pack $entry
    $text = [System.Text.Encoding]::UTF8.GetString($bytes)
    return $text.Contains($Marker)
}

function Get-Md5Hex([byte[]]$bytes) {
    $md5 = [System.Security.Cryptography.MD5]::Create()
    try {
        $hash = $md5.ComputeHash($bytes, 0, [int]$bytes.Length)
        return [BitConverter]::ToString($hash).Replace("-", "")
    } finally { $md5.Dispose() }
}

# ---------------------------------------------------------------------------
# Patching: rebuild the pack with one entry replaced, exactly as tools/pck.py
# does, so the output is identical either way.
# ---------------------------------------------------------------------------

function New-PatchedExe([string]$source, [string]$overlayFile, [string]$outPath) {

    $pack = Read-Pack $source
    $overlay = [System.IO.File]::ReadAllBytes($overlayFile)
    $md5alg = [System.Security.Cryptography.MD5]::Create()
    try { $overlayDigest = $md5alg.ComputeHash($overlay, 0, [int]$overlay.Length) } finally { $md5alg.Dispose() }
    $overlayMd5 = [BitConverter]::ToString($overlayDigest).Replace("-", "")

    $entries = New-Object System.Collections.Generic.List[object]
    foreach ($e in $pack.Entries) { $entries.Add($e) }

    $oldBase = [int64]$pack.FileBase
    $end = Get-DataEnd $pack
    $blobLen = $end - $oldBase

    $entry = $entries | Where-Object { $_.Path -eq $OverlayPath } | Select-Object -First 1
    if (-not $entry) { Stop-Install "the pack has no $OverlayPath - this is not the build this installer knows" }

    # Payload goes after the original data, like pck.py does: the old bytes stay
    # in place, orphaned, and nothing else moves.
    $pad = (Align16 $blobLen) - $blobLen
    $entry.Offset = [int64]$blobLen + $pad
    $entry.Size = [int64]$overlay.Length
    $entry.Flags = 0
    $entry.Md5 = @($overlayDigest)

    # Serialise the entry table.
    $ms = New-Object System.IO.MemoryStream
    $bw = New-Object System.IO.BinaryWriter($ms)
    foreach ($e in $entries) {
        $raw = [System.Text.Encoding]::UTF8.GetBytes($e.Path)
        $plen = [int64]([math]::Ceiling(($raw.Length + 1) / 4.0) * 4)
        $bw.Write([uint32]$plen)
        $bw.Write($raw)
        if ($plen -gt $raw.Length) { $bw.Write([byte[]]::new([int]($plen - $raw.Length))) }
        $bw.Write([uint64]$e.Offset)
        $bw.Write([uint64]$e.Size)
        $bw.Write([byte[]]$e.Md5)
        $bw.Write([uint32]$e.Flags)
    }
    $bw.Flush()
    $table = $ms.ToArray()
    $bw.Dispose()
    $ms.Dispose()

    $delta = (Align16 $table.Length) - [int64]$pack.TableLen
    if ($delta -lt 0) { Stop-Install "the entry table shrank; refusing to build" }
    $newBase = $oldBase + $delta

    $header = [byte[]]::new(100)
    [BitConverter]::GetBytes([uint32]0x43504447).CopyTo($header, 0)
    [BitConverter]::GetBytes([uint32]$pack.PackVersion).CopyTo($header, 4)
    [BitConverter]::GetBytes([uint32]$pack.VerMajor).CopyTo($header, 8)
    [BitConverter]::GetBytes([uint32]$pack.VerMinor).CopyTo($header, 12)
    [BitConverter]::GetBytes([uint32]$pack.VerPatch).CopyTo($header, 16)
    [BitConverter]::GetBytes([uint32]$pack.Flags).CopyTo($header, 20)
    [BitConverter]::GetBytes([uint64]$newBase).CopyTo($header, 24)
    [Array]::Copy([byte[]]$pack.Reserved, 0, $header, 32, 64)
    [BitConverter]::GetBytes([uint32]$entries.Count).CopyTo($header, 96)

    $gap = [int64]($newBase - $pack.Offset - 100 - $table.Length)
    if ($gap -lt 0) { Stop-Install "internal alignment error" }
    $streamLen = [int64](100 + $table.Length) + $gap + $blobLen + $pad + $overlay.Length

    $src = [System.IO.File]::Open($source, 'Open', 'Read', 'Read')
    $dst = [System.IO.File]::Create($outPath)
    try {
        # 1. everything before the pack header (the exe itself)
        Copy-Range $src $dst 0 $pack.Offset

        # 2. header, entry table, alignment gap
        $dst.Write($header, 0, $header.Length)
        $dst.Write($table, 0, $table.Length)
        if ($gap -gt 0) { $dst.Write([byte[]]::new([int]$gap), 0, [int]$gap) }

        # 3. the original data region, byte for byte at its new base
        Copy-Range $src $dst $oldBase $blobLen

        # 4. padding + the replacement payload
        if ($pad -gt 0) { $dst.Write([byte[]]::new([int]$pad), 0, [int]$pad) }
        $dst.Write($overlay, 0, $overlay.Length)
    } finally {
        $src.Dispose()
        $dst.Dispose()
    }

    $trailer = [byte[]]::new(12)
    [BitConverter]::GetBytes([uint64]$streamLen).CopyTo($trailer, 0)
    [System.Text.Encoding]::ASCII.GetBytes("GDPC").CopyTo($trailer, 8)
    $fs = [System.IO.File]::Open($outPath, 'Append', 'Write', 'Write')
    try { $fs.Write($trailer, 0, 12) } finally { $fs.Dispose() }

    return [pscustomobject]@{
        Offset   = $pack.Offset
        FileBase = $newBase
        Delta    = $delta
        Count    = $entries.Count
        Overlay  = $overlayMd5
    }
}

function Copy-Range([System.IO.FileStream]$src, [System.IO.FileStream]$dst, [int64]$pos, [int64]$length) {
    $chunk = 8MB
    $buffer = [byte[]]::new($chunk)
    $src.Position = $pos
    $left = $length
    while ($left -gt 0) {
        $want = [int][math]::Min($chunk, $left)
        $read = $src.Read($buffer, 0, $want)
        if ($read -le 0) { Stop-Install "unexpected end of file while copying the pack" }
        $dst.Write($buffer, 0, $read)
        $left -= $read
    }
}

# Re-read the result and hash every entry against the table: one replaced file,
# 3571 untouched ones that must still match their original digests.
function Test-PatchedExe([string]$path, [string]$sourceExe) {
    $new = Read-Pack $path
    $old = Read-Pack $sourceExe
    $oldByPath = @{}
    foreach ($e in $old.Entries) { $oldByPath[$e.Path] = $e }

    $fs = [System.IO.File]::Open($path, 'Open', 'Read', 'Read')
    $alg = [System.Security.Cryptography.MD5]::Create()
    $buffer = [byte[]]::new(1MB)
    $bad = 0
    $checked = 0
    try {
        foreach ($e in $new.Entries) {
            $size = [int]$e.Size
            if ($buffer.Length -lt $size) { $buffer = [byte[]]::new($size) }
            $fs.Position = [int64]$new.FileBase + [int64]$e.Offset
            $got = 0
            while ($got -lt $size) {
                $n = $fs.Read($buffer, $got, $size - $got)
                if ($n -le 0) { Stop-Install "unexpected end of file while checking the patched exe" }
                $got += $n
            }
            $hex = [BitConverter]::ToString($alg.ComputeHash($buffer, 0, $size)).Replace("-", "")
            $want = [BitConverter]::ToString([byte[]]$e.Md5).Replace("-", "")
            if ($hex -ne $want) { Write-Host "  digest mismatch: $($e.Path)" -ForegroundColor Red; $bad++ }
            $checked++
            if ($e.Path -ne $OverlayPath) {
                $oe = $oldByPath[$e.Path]
                if (-not $oe) { Write-Host "  entry not in the original: $($e.Path)" -ForegroundColor Red; $bad++ }
                elseif ($oe.Size -ne $e.Size) { Write-Host "  size changed: $($e.Path)" -ForegroundColor Red; $bad++ }
            }
        }
    } finally {
        $alg.Dispose()
        $fs.Dispose()
    }

    if ($checked -ne $old.Count) {
        Write-Host "  entry count changed: $checked vs $($old.Count)" -ForegroundColor Red
        $bad++
    }
    if ($bad -gt 0) { Stop-Install "the patched exe failed its own check ($bad problem(s)); the original was not touched" }
    return $checked
}

# ---------------------------------------------------------------------------
# Mods
# ---------------------------------------------------------------------------

function Get-ModsSource {
    # $PSScriptRoot is the script's folder even inside a function.
    $here = $PSScriptRoot
    $candidates = @(
        (Join-Path (Split-Path -Parent $here) "mods"),
        (Join-Path $here "..\mods"),
        (Join-Path (Split-Path -Parent $here) "..\mods")
    )
    foreach ($c in $candidates) {
        if (Test-Path (Join-Path $c "mp_essentials.gd")) { return (Resolve-Path $c).Path }
    }
    return $null
}

function Install-Mods([string]$gameDir, [string]$choice) {
    $source = Get-ModsSource
    if (-not $source) { Stop-Install "could not find the mods folder next to this installer (mods\mp_essentials.gd)" }

    $dest = Join-Path $gameDir "mods"
    if (-not (Test-Path $dest)) { New-Item -ItemType Directory -Path $dest | Out-Null }

    $wanted = @($Selection[$choice]) + $AlwaysMods
    foreach ($name in $AlwaysMods) {
        if (-not (Test-Path (Join-Path $source $name))) { Stop-Install "the download is incomplete: mods\$name is missing" }
    }
    foreach ($name in $wanted) {
        $from = Join-Path $source $name
        if (-not (Test-Path $from)) { Stop-Install "the download is incomplete: mods\$name is missing" }
        Copy-Item -Path $from -Destination (Join-Path $dest $name) -Force
    }

    # Anything we manage but the user did not pick is removed, so switching from
    # "both" to "round randomizer only" really is that.
    foreach ($name in $ManagedMods) {
        if ($wanted -contains $name) { continue }
        $stale = Join-Path $dest $name
        if (Test-Path $stale) {
            Remove-Item -Path $stale -Force
            Say "  removed $name"
        }
    }
    return ($wanted | Sort-Object)
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

Say ""
Say "  Buckshot Multiplayer Essentials - Steam edition"
Say "  ---------------------------------------------"
Say "  Installs the mod loader into your own copy of the game and puts the"
Say "  mods you choose next to it. Nothing is downloaded, and the original"
Say "  executable is kept beside the patched one."

$game = Resolve-GameDir $GameDir
if (-not $game) { $game = Find-GameDir }
if (-not $game) {
    if ($Quiet) { Stop-Install "could not find the game; pass -GameDir <folder with $ExeName>" }
    Say ""
    Say "  I could not find Buckshot Roulette in your Steam libraries."
    $answer = Read-Host "  Paste the folder that contains '$ExeName' (or press Enter to cancel)"
    if (-not $answer) { Stop-Install "cancelled" }
    $game = Resolve-GameDir $answer
    if (-not $game) { Stop-Install "no '$ExeName' in that folder" }
}
Say ""
Say "  game folder : $game"

$target = Join-Path $game $ExeName
$vanilla = Join-Path $game $VanillaName
$modsFolder = Join-Path $game "mods"

# --- uninstall ------------------------------------------------------------
if ($Uninstall) {
    Say-Step "Uninstall"
    if (Test-Path $vanilla) {
        Copy-Item -Path $vanilla -Destination $target -Force
        Say "  restored the original $ExeName"
    } else {
        Say "  no vanilla backup found; leaving $ExeName as it is"
        Say "  (Steam's 'verify integrity of game files' also restores it)"
    }
    foreach ($name in ($ManagedMods + $AlwaysMods)) {
        $file = Join-Path $modsFolder $name
        if (Test-Path $file) { Remove-Item -Path $file -Force; Say "  removed mods\$name" }
    }
    if ((Test-Path $modsFolder) -and -not (Get-ChildItem $modsFolder -Force)) {
        Remove-Item -Path $modsFolder -Force
    }
    Say ""
    Say "  Done. The game is vanilla again."
    exit 0
}

# --- which mods -----------------------------------------------------------
if (-not $Mods) {
    if ($Quiet) { Stop-Install "pass -Mods both|bots|rr" }
    Say ""
    Say "  Which mods do you want?"
    Say ""
    Say "    1) Bots only              bot seats and the bot brain"
    Say "    2) Round Randomizer only  shells and item counts rerolled each round"
    Say "    3) Both                   (recommended)"
    Say ""
    $answer = Read-Host "  Choose 1-3 [3]"
    switch ($answer.Trim()) {
        "1" { $Mods = "bots" }
        "2" { $Mods = "rr" }
        "3" { $Mods = "both" }
        "" { $Mods = "both" }
        default { Stop-Install "not a choice: $answer" }
    }
}

# --- mods first, so a refused patch never leaves a half install -----------
Say-Step "Mods"
$installed = Install-Mods $game $Mods
foreach ($name in $installed) { Say "  installed mods\$name" }

# --- the executable -------------------------------------------------------
Say-Step "Executable"

if (-not (Test-Path $target)) { Stop-Install "no $ExeName in $game" }

$source = $target
if (Test-Path $vanilla) {
    $source = $vanilla
    Say "  patching the untouched original kept beside the game"
}

$sourceMd5 = (Get-FileHash -Path $source -Algorithm MD5).Hash
if ($sourceMd5 -ne $KnownMd5) {
    Say "  note: this is not the build this installer was tested against"
    Say "        (got $sourceMd5)"
    Say "        it should still work; a game update may need a newer installer"
}

$sourcePack = Read-Pack $source
if (Test-Patched $sourcePack) {
    Stop-Install "that file already has the mod loader in it. Restore the original first (Uninstall.bat, or Steam's 'verify integrity of game files')."
}

if (-not (Test-Path $vanilla) -and ($source -eq $target)) {
    Copy-Item -Path $target -Destination $vanilla -Force
    Say "  kept the original as '$VanillaName'"
}

$overlay = Join-Path (Split-Path -Parent $PSScriptRoot) "overlay\scripts\Steam.gd"
if (-not (Test-Path $overlay)) {
    $overlay = Join-Path $PSScriptRoot "..\overlay\scripts\Steam.gd"
}
if (-not (Test-Path $overlay)) { Stop-Install "the download is incomplete: overlay\scripts\Steam.gd is missing" }

$temp = Join-Path $env:TEMP ("mpe_patch_" + [guid]::NewGuid().ToString("N") + ".exe")
try {
    $info = New-PatchedExe $source $overlay $temp
    Say ("  replaced {0} (entry table +{1} bytes)" -f $OverlayPath, $info.Delta)
    $count = Test-PatchedExe $temp $source
    Say "  verified $count entries against the original byte for byte"

    Copy-Item -Path $temp -Destination $target -Force
} finally {
    if (Test-Path $temp) { Remove-Item -Path $temp -Force }
}

Say ""
Say "  Done. Press Play in Steam - the mods load from:"
Say "    $modsFolder"
Say ""
Say "  Log (what the mods did):"
Say "    $env:APPDATA\Godot\app_userdata\Buckshot Roulette\mpe.log"
Say "  Undo everything:  Uninstall.bat"
Say ""
