<#
.SYNOPSIS  helpers, guard rails, logging.
   Everything else depends on this file: sizing, safe-target checks, the
   robocopy/delete primitives, and log writing all live here.
   Do not add target lists here - they belong in 10/20.
#>
# ---------------------------------------------------------------- helpers
function Get-FreeGB([string]$d) {
    $ps = Get-PSDrive -Name ($d.TrimEnd(':'))
    if ($null -eq $ps) { return 0 }
    return [math]::Round($ps.Free / 1GB, 2)
}
function Get-FreePercent([string]$d) {
    $ps = Get-PSDrive -Name ($d.TrimEnd(':'))
    if ($null -eq $ps -or $ps.Used -eq $null) { return 100 }
    $total = $ps.Free + $ps.Used
    if ($total -le 0) { return 100 }
    return [math]::Round(100 * $ps.Free / $total, 1)
}
function Test-WbRunning {
    return [bool](Get-Process -Name 'WorkBuddy', 'sandbox-center' -ErrorAction SilentlyContinue)
}
function Format-Size([double]$b) {
    foreach ($u in @('B', 'KB', 'MB', 'GB', 'TB')) {
        if ($b -lt 1024) { return ("{0:N1}{1}" -f $b, $u) }
        $b = $b / 1024
    }
    return ("{0:N1}PB" -f $b)
}
function Ensure-EmptySrc {
    if (-not (Test-Path $EmptySrc)) { [void][System.IO.Directory]::CreateDirectory($EmptySrc) }
}

# powershell.exe -File passes "-Group a,b" as ONE string, so split it back apart.
function Expand-Group([string[]]$g) {
    $o = @()
    foreach ($x in $g) {
        if (-not $x) { continue }
        foreach ($part in $x.Split(',')) { $o += $part.Trim() }
    }
    return ($o | Where-Object { $_ } | Select-Object -Unique)
}

# Drop children whose ancestor is already listed (EBWebView\Default\Cache under EBWebView).
function Get-TrimmedTargets([string[]]$paths) {
    $kept = @()
    foreach ($p in ($paths | Where-Object { $_ } | Sort-Object { $_.Length })) {
        $covered = $false
        foreach ($q in $kept) {
            if ($p.StartsWith($q + '\', [System.StringComparison]::OrdinalIgnoreCase)) { $covered = $true; break }
        }
        if (-not $covered) { $kept += $p }
    }
    return $kept
}

# Bypass the shell (and therefore the recycle bin) for a single file. This is the "shred" path.
function Remove-HardFile([string]$p) {
    try {
        $a = [System.IO.File]::GetAttributes($p)
        if (($a -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
            [System.IO.File]::SetAttributes($p, ($a -bxor [System.IO.FileAttributes]::ReadOnly))
        }
        [System.IO.File]::Delete($p)
        return (-not (Test-Path -LiteralPath $p))
    } catch { return $false }
}

# Guard against catastrophic targets
$BlockedNames = @('windows', 'program files', 'program files (x86)', 'programdata', 'users',
    'recovery', 'system volume information', 'perflogs', 'windows.old')
function Test-SafeWipeTarget([string]$path) {
    $full = [System.IO.Path]::GetFullPath($path).TrimEnd('\')
    if (-not (Test-Path -LiteralPath $full)) { return "not found" }
    $root = [System.IO.Path]::GetPathRoot($full).TrimEnd('\')
    if ($full -eq $root) { return "drive root refused" }
    $leaf = (Split-Path $full -Leaf)
    if ($leaf -eq '$Recycle.Bin') { return "use -Mode repair or wipe defaults" }
    $parent = Split-Path $full -Parent
    if ($parent.TrimEnd('\') -eq $root -and ($BlockedNames -contains $leaf.ToLower())) {
        return "system directory refused"
    }
    return ''
}

function Invoke-RobWipe([string]$path, [switch]$KeepRoot, [switch]$Fast) {
    if (-not (Test-Path -LiteralPath $path)) { return $false }
    # -Fast: one native recursive delete instead of a robocopy mirror pass.
    # For trees with tens of thousands of small files this is 10-50x faster.
    # Still bypasses the shell, so nothing lands in the recycle bin.
    if ($Fast) {
        if ($KeepRoot) {
            foreach ($c in (Get-ChildItem -LiteralPath $path -Force -ErrorAction SilentlyContinue)) {
                try {
                    if ($c.PSIsContainer) { [System.IO.Directory]::Delete($c.FullName, $true) }
                    else { [System.IO.File]::Delete($c.FullName) }
                } catch { }
            }
            return $true
        }
        try { [System.IO.Directory]::Delete($path, $true) } catch { }
        if (-not (Test-Path -LiteralPath $path)) { return $true }
        # fall through: a locked file aborted the whole delete, let robocopy mop up
    }
    Ensure-EmptySrc
    & robocopy $EmptySrc $path /MIR /R:0 /W:0 /NFL /NDL /NJH /NJS /NC /NS /NP | Out-Null
    if (-not $KeepRoot) {
        try { [System.IO.Directory]::Delete($path, $true) } catch { }
    }
    # KeepRoot: the shell surviving is the goal, not a failure - report success.
    if ($KeepRoot) { return $true }
    return (-not (Test-Path -LiteralPath $path))
}

function Clear-RecycleContents([string]$d) {
    $root = "$($d.TrimEnd(':')):\`$Recycle.Bin"
    if (-not (Test-Path -LiteralPath $root)) { return 0 }
    $n = 0
    foreach ($sid in (Get-ChildItem -LiteralPath $root -Force -Directory -ErrorAction SilentlyContinue)) {
        Invoke-RobWipe $sid.FullName -KeepRoot | Out-Null
        $n++
    }
    return $n
}

# Detail goes to a log file; the console keeps a handful of headline lines.
# Reason: every console line is replayed into a ~100MB sandbox log, so a verbose
# scan pays twice - once to walk the disk, once to write the report out.
function New-LogFile([string]$tag) {
    if ($LogPath) { return $LogPath }
    $dir = Join-Path $env:TEMP 'disk-cleanup'
    if (-not (Test-Path -LiteralPath $dir)) { [void][System.IO.Directory]::CreateDirectory($dir) }
    return (Join-Path $dir ("{0}-{1}-{2}.log" -f $tag, $Drive.TrimEnd(':'), (Get-Date).ToString('yyyyMMdd-HHmmss')))
}

function Save-Log([string]$path, $lines) {
    try {
        # UTF-8 WITH BOM: PS 5.1 Get-Content and most Windows tools sniff the BOM.
        # Without it, Chinese paths come back as mojibake and the log looks corrupt.
        [System.IO.File]::WriteAllLines($path, [string[]]$lines, (New-Object System.Text.UTF8Encoding $true))
        return $true
    } catch { return $false }
}
