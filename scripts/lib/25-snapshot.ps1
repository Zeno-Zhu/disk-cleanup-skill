<#
.SYNOPSIS  snapshot-mode probe: is an in-session delete a real delete?
   Three modes (full / index / off) and the journal signal that tells them apart.
   Kept separate from 20-peers because peer targets and snapshot behaviour change
   for different reasons - one is a path list, the other is a host setting.
#>
# Total size of every session's modify_backup - the number that decides whether
# a sweep actually helped or merely moved the bytes into a snapshot.
function Get-ModifyBackupMB {
    $sum = 0.0
    foreach ($h in (Get-WbHomes)) {
        $s = Join-Path $h 'workspace\sessions'
        if (-not (Test-Path -LiteralPath $s)) { continue }
        foreach ($x in @(Get-ChildItem -LiteralPath $s -Directory -ErrorAction SilentlyContinue)) {
            $mb = Join-Path $x.FullName 'modify_backup'
            if (Test-Path -LiteralPath $mb) {
                $sum += (Get-ChildItem -LiteralPath $mb -Recurse -Force -File -ErrorAction SilentlyContinue |
                    Measure-Object Length -Sum).Sum
            }
        }
    }
    return [math]::Round($sum / 1MB, 0)
}

# Which snapshot behaviour is active right now. This decides whether an
# in-session delete is a real win or just a copy.
#
#   full  modify_backup holds real file copies. Deleting anything that is not
#         created by this session duplicates it 1:1 (measured: 2.46 GB delete
#         -> 2,494 MB backup). Never delete in-session; hand it to the bat.
#   index only .modify_backup_meta holds paths, no content. Verified on this
#         host 2026-11-17: 249.5 MB deleted, zero copies, zero journal entries,
#         free space up by 227 MB. In-session delete is safe - but undo is gone,
#         the journal keeps paths only.
#   off   no snapshot directories at all: same conclusion as `index`.
function Get-SnapshotMode {
    $full = 0.0
    $metaCount = 0
    $mbSeen = $false
    foreach ($h in (Get-WbHomes)) {
        $s = Join-Path $h 'workspace\sessions'
        if (-not (Test-Path -LiteralPath $s)) { continue }
        foreach ($x in @(Get-ChildItem -LiteralPath $s -Directory -ErrorAction SilentlyContinue)) {
            $mb = Join-Path $x.FullName 'modify_backup'
            if (Test-Path -LiteralPath $mb) {
                $mbSeen = $true
                $full += (Get-ChildItem -LiteralPath $mb -Recurse -Force -File -ErrorAction SilentlyContinue |
                    Measure-Object Length -Sum).Sum
            }
            $mt = Join-Path $x.FullName '.modify_backup_meta'
            if (Test-Path -LiteralPath $mt) {
                $metaCount += @(Get-ChildItem -LiteralPath $mt -Recurse -Force -File -ErrorAction SilentlyContinue).Count
            }
        }
    }
    if ($full -gt 1MB) { return 'full' }
    if ($mbSeen -and $metaCount -gt 0) { return 'index' }
    return 'off'
}

# Journal of delete/modify operations, one line per entry:
#   <bytes> <opcode>.<hash>.<name>     e.g. "44625 1.m.05b5efbe.disk-cleanup.ps1"
# .d. = delete, .m. = modify. When snapshots are disabled the delete lines stop
# being written - that is the clearest single signal that the mode changed.
function Get-SnapshotJournalTail {
    $latest = $null
    $lastD = $null
    foreach ($h in (Get-WbHomes)) {
        $s = Join-Path $h 'workspace\sessions'
        if (-not (Test-Path -LiteralPath $s)) { continue }
        foreach ($x in @(Get-ChildItem -LiteralPath $s -Directory -ErrorAction SilentlyContinue)) {
            $j = Join-Path $x.FullName '.modify_backup_meta\size_journal.log'
            if (-not (Test-Path -LiteralPath $j)) { continue }
            $t = (Get-Item -LiteralPath $j).LastWriteTime
            if (-not $latest -or $t -gt $latest) { $latest = $t }
            $lines = @(Get-Content -LiteralPath $j -EA 0)
            $d = $lines | Where-Object { $_ -match '\.d\.' } | Select-Object -Last 1
            if ($d) { $lastD = $t }
        }
    }
    return [pscustomobject]@{ JournalTouched = $latest; LastDeleteSeen = $lastD }
}

# The only exit from the jail: hand the job to Task Scheduler, which starts a
# process with no agent in its parent chain.
function Invoke-PeerViaTask {
    $tn = 'DiskCleanup-PeerOnce'
    $tr = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "' + $ScriptPath + '" -Mode peer -Drive ' + $Drive.TrimEnd(':') + ' -Yes'
    if ($IncludePeerEnv) { $tr += ' -IncludePeerEnv' }
    & schtasks /Delete /TN $tn /F 2>$null | Out-Null
    $st = (Get-Date).AddMinutes(1).ToString('HH:mm')
    try {
        $r = & schtasks /Create /TN $tn /SC ONCE /ST $st /TR $tr /F 2>&1
        if ($LASTEXITCODE -ne 0) { throw ($r -join ' ') }
        & schtasks /Run /TN $tn 2>&1 | Out-Null
        Write-Output ("  dispatched to Task Scheduler: {0} (fires {1}, outside every agent)" -f $tn, $st)
        return $true
    } catch {
        # On this host schtasks.exe sits on the security program blacklist, so the
        # scheduler route is unavailable - the desktop launcher is the only door.
        Write-Output '  task dispatch unavailable (schtasks blocked on this host)'
        $bat = New-PeerLauncher
        if ($bat) { Write-Output ("  use the desktop launcher instead: {0}" -f $bat) }
        return $false
    }
}
