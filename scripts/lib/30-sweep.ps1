<#
.SYNOPSIS  sweep modes: status, rescue, hot, peer.
   All of these delete. Every one must respect Test-SafeWipeTarget and, for
   peer targets, the running-process gate.
#>
# ---------------------------------------------------------------- modes
function Show-Status {
    $d = $Drive.TrimEnd(':')
    $gb = Get-FreeGB $d
    $pct = Get-FreePercent $d
    Write-Output ("drive {0}: free {1} GB ({2}%)" -f $d, $gb, $pct)
    if ($gb -lt 2) { Write-Output '  ladder: CRITICAL -> -Mode rescue -Yes' }
    elseif ($pct -lt $MinFreePercent) { Write-Output '  ladder: LOW -> -Mode hot -Yes' }
    else { Write-Output '  ladder: healthy -> hot only if you need headroom' }

    $homes = @(Get-WbHomes)
    Write-Output ("  wb homes: {0}" -f $homes.Count)
    foreach ($h in $homes) { Write-Output ("    {0}" -f $h) }
    $db = 0
    foreach ($h in $homes) {
        $db += @(Get-ChildItem $h -Directory -Filter '_dead_backup_*' -ErrorAction SilentlyContinue).Count
    }
    if ($db -gt 0) { Write-Output ("  leftover dead backups: {0}" -f $db) }
    $stale = @(Get-StaleWbHomes)
    if ($stale.Count -gt 0) { Write-Output ("  stale wb copies: {0} (add -IncludeStale to purge)" -f $stale.Count) }
    Write-Output ("  hot targets: wb={0} clash={1} knowncache={2}" -f `
        (@(Get-WbTargets).Count), (@(Get-ClashTargets).Count), (@(Get-KnownCacheTargets).Count))
    $thr = $env:CODEBUDDY_SAFE_DELETE_BULK_THRESHOLD
    if ([string]::IsNullOrEmpty($thr)) { $thr = 'unset (default 20, this host 50)' }
    Write-Output ("safe-delete bulk threshold: {0}" -f $thr)
    Write-Output ("workbuddy running: {0}" -f (Test-WbRunning))
    $sm = Get-SnapshotMode
    Write-Output ("snapshot mode: {0}{1}" -f $sm, $(if ($sm -eq 'full') { '  (in-session delete = copy, use the bat)' } else { '  (in-session delete is real)' }))
    Write-Output ("modify_backup total: {0:N0} MB" -f (Get-ModifyBackupMB))
    Write-Output '  peers:'
    foreach ($pk in @('workbuddy', 'doubao', 'doubaowork', 'clash')) {
        $st = 'closed'
        if (Test-PeerRunning $pk) { $st = 'RUNNING (blocked)' }
        $cnt = 0
        if ($pk -eq 'doubao') { $cnt = @(Get-DoubaoPeerTargets 'Doubao').Count }
        elseif ($pk -eq 'doubaowork') { $cnt = @(Get-DoubaoPeerTargets 'DoubaoWork').Count }
        elseif ($pk -eq 'clash') { $cnt = @(Get-ClashTargets).Count }
        else { $cnt = @(Get-WbTargets).Count }
        Write-Output ("    {0,-11} {1,-18} {2,4} target(s)" -f $pk, $st, $cnt)
    }
}

# Near-full emergency. No sizing, no discovery, no per-target chatter.
function Invoke-Rescue {
    $gb = Get-FreeGB $Drive
    Write-Output ("rescue: start free {0} GB" -f $gb)
    if ($gb -gt 2 -and (-not $Force)) {
        Write-Output '  free > 2 GB, rescue not warranted -> use -Mode hot -Yes (or add -Force)'
        return
    }
    if (-not $Yes) { Write-Output 'DRY-RUN: would purge wb known junk + recycle bin (add -Yes)'; return }

    $n = 0
    foreach ($t in (Get-WbTargets)) {
        if ((Test-SafeWipeTarget $t) -ne '') { continue }
        if (Invoke-RobWipe $t) { $n++ }
    }
    $r = Clear-RecycleContents $Drive
    Write-Output ("rescue done: {0} path(s) purged, {1} recycle folder(s) emptied, free {2} -> {3} GB" -f `
            $n, $r, $gb, (Get-FreeGB $Drive))
}

function Invoke-Hot {
    $want = @('workbuddy', 'clash', 'knowncache', 'appcache')
    if ($Group.Count -gt 0) { $want = Expand-Group $Group }

    $groups = [ordered]@{}
    foreach ($k in $want) {
        switch ($k) {
            'workbuddy' { $groups['workbuddy'] = Get-WbTargets }
            'clash' { $groups['clash'] = Get-ClashTargets }
            'knowncache' { $groups['knowncache'] = Get-KnownCacheTargets }
            'appcache' { $groups['appcache'] = Get-AppCacheTargets }
        }
    }

    if (-not $Yes) {
        Write-Output 'DRY-RUN: whitelist sweep (add -Yes to execute)'
        foreach ($k in $groups.Keys) { Write-Output ("  {0,-11} {1} target(s)" -f $k, @($groups[$k]).Count) }
        if ($IncludeRecycle) { Write-Output ("  {0,-11} would empty (root kept)" -f 'recycle') }
        return
    }

    $total = Get-FreeGB $Drive
    Write-Output ("hot start: {0} GB free" -f $total)
    foreach ($k in $groups.Keys) {
        $before = Get-FreeGB $Drive
        $n = 0; $skip = 0
        foreach ($t in @($groups[$k])) {
            if ((Test-SafeWipeTarget $t) -ne '') { $skip++; continue }
            if (Invoke-RobWipe $t -Fast:$Fast) { $n++ } else { $skip++ }
        }
        $delta = [math]::Round((Get-FreeGB $Drive) - $before, 2)
        Write-Output ("  {0,-11} {1,3} purged {2,3} skipped  +{3} GB" -f $k, $n, $skip, $delta)
    }
    if ($IncludeRecycle) {
        $before = Get-FreeGB $Drive
        $r = Clear-RecycleContents $Drive
        Write-Output ("  {0,-11} {1,3} folder(s) emptied  +{2} GB" -f 'recycle', $r, `
                [math]::Round((Get-FreeGB $Drive) - $before, 2))
    }
    Write-Output ("hot done: free {0} -> {1} GB" -f $total, (Get-FreeGB $Drive))
}

# ---------------------------------------------------------------- peer sweep
# The mutual-cleanup entry point. Skips whatever is running, cleans the rest.
# A blocked peer is not a failure: it is the queue for the next run, when a
# different client is the one that happens to be open.
function Invoke-Peer {
    $groups = Get-PeerGroups -IncludeEnv:$IncludePeerEnv
    $running = @{}
    foreach ($k in $groups.Keys) { $running[$k] = Test-PeerRunning $k }

    if (-not $Yes) {
        Write-Output ("DRY-RUN peer sweep (add -Yes to execute): free {0} GB" -f (Get-FreeGB $Drive))
        $smp = Get-SnapshotMode
        Write-Output ("  snapshot mode: {0}{1}" -f $smp, $(if ($smp -eq 'full') { '  -> in-session delete would be COPIED, use the bat' } else { '  -> in-session delete is real' }))
        foreach ($k in $groups.Keys) {
            $state = 'ready'
            if ($running[$k]) { $state = 'BLOCKED (running)' }
            Write-Output ("  {0,-11} {1,4} target(s)  {2}" -f $k, @($groups[$k]).Count, $state)
            if ($List) {
                foreach ($t in @($groups[$k]) | Select-Object -First $Top) { Write-Output ("       {0}" -f $t) }
            }
        }
        $keeps = @(Get-DoubaoPeerKeep 'Doubao') + @(Get-DoubaoPeerKeep 'DoubaoWork')
        if ($keeps.Count -gt 0) { Write-Output ("  {0,-11} {1,4} reported only (never deleted)" -f 'keep', $keeps.Count) }
        return
    }

    # Live deletion from inside an agent is net-negative while the snapshot is
    # in `full` mode: each delete is copied back into modify_backup at full size.
    # When the host has been switched to `index` (paths only, no content) the
    # copy stops and an in-session sweep is a real win - measured on this host:
    # 249.5 MB deleted, free +227 MB, zero copies. Probe the mode, do not assume.
    $inSandbox = Test-AgentSandbox
    $snap = 'off'
    if ($inSandbox) { $snap = Get-SnapshotMode }
    if ($inSandbox -and $snap -eq 'full' -and (-not $Force)) {
        Write-Output ("peer sweep REFUSED (in-session): free {0} GB, modify_backup {1:N0} MB" -f `
                (Get-FreeGB $Drive), (Get-ModifyBackupMB))
        Write-Output '  snapshot mode is `full`: each delete is copied back into modify_backup at full size'
        Write-Output '  (measured 2.46 GB deleted -> free space DOWN by 2.46 GB). Nothing here can beat that.'
        if ($ViaTask) { [void](Invoke-PeerViaTask) }
        else {
            Write-Output '  run it outside the agent instead:'
            $bat = New-PeerLauncher
            if ($bat) { Write-Output ("    double-click: {0}" -f $bat) }
            Write-Output ("    or: -Mode peer -Yes -ViaTask   (hands it to Task Scheduler)")
        }
        return
    }
    if ($inSandbox -and $snap -ne 'full') {
        Write-Output ("in-session allowed: snapshot mode = {0} (no file copies)" -f $snap)
        Write-Output '  note: undo is unavailable in this mode - the journal keeps paths, not content.'
    }

    $total = Get-FreeGB $Drive
    $mbBefore = Get-ModifyBackupMB
    Write-Output ("peer sweep start: {0} GB free, modify_backup {1:N0} MB" -f $total, $mbBefore)
    $blocked = @()
    foreach ($k in $groups.Keys) {
        if ($running[$k] -and (-not $Force)) {
            $blocked += $k
            Write-Output ("  {0,-11} BLOCKED  running - close it and run again (or stay on another client)" -f $k)
            continue
        }
        $before = Get-FreeGB $Drive
        $n = 0; $skip = 0
        foreach ($t in @($groups[$k])) {
            if ((Test-SafeWipeTarget $t) -ne '') { $skip++; continue }
            $leaf = (Split-Path $t -Leaf).ToLower()
            $keepRoot = ($leaf -eq 'log' -or $leaf -eq 'logs')
            if (Invoke-RobWipe $t -KeepRoot:$keepRoot -Fast:$Fast) { $n++ } else { $skip++ }
        }
        $delta = [math]::Round((Get-FreeGB $Drive) - $before, 2)
        Write-Output ("  {0,-11} {1,3} purged {2,3} skipped  +{3} GB" -f $k, $n, $skip, $delta)
    }
    $mbAfter = Get-ModifyBackupMB
    Write-Output ("peer sweep done: free {0} -> {1} GB  (+{2} GB)" -f `
            $total, (Get-FreeGB $Drive), [math]::Round((Get-FreeGB $Drive) - $total, 2))

    # The honest number. Free-space delta alone lies when a snapshot grew in the
    # same window - that is exactly how a 2.46 GB "win" turned out to be a loss.
    $mbDelta = $mbAfter - $mbBefore
    if ($mbDelta -gt 50) {
        Write-Output ("  WARNING snapshot grew {0:N0} MB during this sweep (modify_backup now {1:N0} MB)" -f $mbDelta, $mbAfter)
        Write-Output '  this sweep ran inside an agent sandbox; the bytes moved into a backup,'
        Write-Output '  not off the disk. Re-run from -ViaTask or the desktop launcher.'
    }
    if ($blocked.Count -gt 0) {
        Write-Output ("  queued for a closed-app run: {0}" -f ($blocked -join ', '))
        Write-Output '  those keep their junk until the client is closed - by design, not an error.'
    }
}

# Bounded-depth hunt over curated roots. Never walks the whole volume.
