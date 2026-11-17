<#
.SYNOPSIS  preflight: the blind space-first sweep.
   Always the first action for a cleanup request. Known paths only, zero
   discovery, and the 2/3 steps are held (not aborted) while WorkBuddy runs.
#>
# ---------------------------------------------------------------- preflight
# THE FIRST ACTION. Always. No scan, no status, no sizing, no questions.
#
# Why this exists: on a disk with 0 bytes free, every other mode dies at its
# own first step - scan cannot write its log, status cannot enumerate, even the
# sandbox that runs this script needs ~100MB of log space. You cannot diagnose
# your way out of a full disk; you can only delete your way out.
# Every path below is a KNOWN location. None of it needs discovery.
#
# HARD CONSTRAINT (measured, 2026-11-05, do not argue with it):
# while the WorkBuddy process is alive, every delete is snapshotted into the
# current session's modify_backup at full size. Deleting 780 MB of junk left
# free space UNCHANGED (664MB logs + 13MB clash out, 780MB backup in). Deleting
# modify_backup itself made it worse: the directory regrew to 780.7 MB within
# 4 seconds and free space DROPPED by 792 MB. It is self-replicating, so there
# is no in-process trick that wins - only running with the app closed does.
# The gate below is therefore not caution, it is correctness.
function Get-WbLogRoots {
    $list = @()
    foreach ($wb in (Get-WbHomes)) {
        $x = Join-Path $wb 'logs'
        if (Test-Path -LiteralPath $x) { $list += $x }
    }
    return ($list | Select-Object -Unique)
}

function Get-WbSandboxTargets {
    $list = @()
    foreach ($wb in (Get-WbHomes)) {
        foreach ($p in @('editor-sdk-sandbox-ws', 'logs\sandbox', 'sandbox', 'sandbox-ws')) {
            $x = Join-Path $wb $p
            if (Test-Path -LiteralPath $x) { $list += $x }
        }
        # modify_backup is pure derived data (pre-delete snapshots). It is the one
        # item that grew to 10 GB with no ceiling, so it goes blind as well.
        foreach ($pat in @('workspace\sessions', 'profile\WorkBuddy')) {
            $base = Join-Path $wb $pat
            if (-not (Test-Path -LiteralPath $base)) { continue }
            $list += @(Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue |
                ForEach-Object { Join-Path $_.FullName 'modify_backup' } |
                Where-Object { Test-Path -LiteralPath $_ })
        }
        $list += @(Get-ChildItem -LiteralPath $wb -Directory -Filter '_dead_backup_*' -ErrorAction SilentlyContinue |
            ForEach-Object { $_.FullName })
    }
    return (Get-TrimmedTargets $list)
}

# A double-clickable entry point, generated on demand: the only moment anyone
# needs it is the moment the in-process run refuses to act.
function New-PreflightLauncher {
    $desk = Join-Path (Get-RealHome) 'Desktop'
    if (-not (Test-Path -LiteralPath $desk)) { $desk = Join-Path $env:USERPROFILE 'Desktop' }
    $bat = Join-Path $desk 'Clean-WorkBuddy-Junk.bat'
    $run = 'powershell -NoProfile -ExecutionPolicy Bypass -File "{0}" -Mode peer -Drive C -Yes' -f $ScriptPath
    $lines = @(
        '@echo off',
        'chcp 65001 >nul',
        'title Clean WorkBuddy junk',
        'echo.',
        'echo   WorkBuddy must be CLOSED first.',
        'echo   While it runs, every deleted file is snapshotted back at full size,',
        'echo   so the cleanup frees nothing at all.',
        'echo.',
        'pause',
        $run,
        'echo.',
        'pause'
    )
    try {
        [System.IO.File]::WriteAllLines($bat, [string[]]$lines, (New-Object System.Text.UTF8Encoding $false))
        return $bat
    } catch { return '' }
}

function Invoke-Preflight {
    $start = Get-FreeGB $Drive
    $sandbox = Get-WbSandboxTargets
    $logs = Get-WbLogRoots
    $clash = Get-ClashTargets
    $wbLive = Test-WbRunning

    # In-session deletes are net zero or worse ONLY while the snapshot is in
    # `full` mode. With the snapshot switched to `index` (paths only, no copies)
    # a live WorkBuddy no longer blocks its own steps - probe, do not assume.
    $snapMode = 'off'
    if (Test-AgentSandbox) { $snapMode = Get-SnapshotMode }
    $wbBlocked = $wbLive -and ($snapMode -eq 'full') -and (-not $Force)

    # A live WorkBuddy therefore blocks ONLY the workbuddy step - it must not abort
    # the whole sweep, because the other clients on this box may be closed and
    # their junk is perfectly removable right now. Blocking one peer and cleaning
    # the rest is the entire point of the cross-agent model.
    $bat = ''
    if ($wbBlocked) { $bat = New-PreflightLauncher }

    if (-not $Yes) {
        Write-Output ("preflight DRY-RUN (add -Yes to execute): free {0} GB" -f $start)
        Write-Output ("  snapshot mode: {0}  (wb step {1})" -f $snapMode, $(if ($wbBlocked) { 'HELD' } else { 'runnable' }))
        Write-Output ("  1 recycle bin")
        Write-Output ("  2 sandbox + snapshots  {0} path(s){1}" -f @($sandbox).Count, $(if ($wbBlocked) { '  BLOCKED (workbuddy running, full snapshot)' } else { '' }))
        Write-Output ("  3 wb logs (blind)      {0} root(s), contents only{1}" -f @($logs).Count, $(if ($wbBlocked) { '  BLOCKED' } else { '' }))
        Write-Output ("  4 clash cache          {0} path(s)" -f @($clash).Count)
        foreach ($pk in @('doubao', 'doubaowork')) {
            $st = 'ready'
            if (Test-PeerRunning $pk) { $st = 'BLOCKED (running)' }
            Write-Output ("  5 peer {0,-10}  {1,3} path(s)  {2}" -f $pk, @(Get-DoubaoPeerTargets $(if ($pk -eq 'doubao') { 'Doubao' } else { 'DoubaoWork' })).Count, $st)
        }
        Write-Output ("  6 recycle bin again")
        return
    }

    $mark = $start
    $mbBefore = Get-ModifyBackupMB

    # 1. recycle bin first: cheapest GB on a full disk, and the place where a
    #    previous failed cleanup is usually still sitting.
    $r1 = Clear-RecycleContents $Drive
    $now = Get-FreeGB $Drive
    Write-Output ("  {0}  recycle bin     {1,3} folder(s)   +{2} GB" -f '[1/6]', $r1, [math]::Round($now - $mark, 2))
    $mark = $now

    # 2. sandbox workspaces + modify_backup snapshots (workbuddy only)
    if ($wbBlocked) {
        Write-Output ("  {0}  sandbox+snap    HELD - workbuddy running  +0 GB" -f '[2/6]')
    } else {
        $n = 0
        foreach ($t in @($sandbox)) {
            if ((Test-SafeWipeTarget $t) -ne '') { continue }
            if (Invoke-RobWipe $t -KeepRoot) { $n++ }
        }
        $now = Get-FreeGB $Drive
        Write-Output ("  {0}  sandbox+snap    {1,3} purged      +{2} GB" -f '[2/6]', $n, [math]::Round($now - $mark, 2))
        $mark = $now
    }

    # 3. wb logs, blind. Keep the 'logs' shell so the app has somewhere to write.
    if ($wbBlocked) {
        Write-Output ("  {0}  wb logs         HELD - workbuddy running  +0 GB" -f '[3/6]')
    } else {
        $n = 0
        foreach ($t in @($logs)) {
            if (Invoke-RobWipe $t -KeepRoot) { $n++ }
        }
        $now = Get-FreeGB $Drive
        Write-Output ("  {0}  wb logs         {1,3} purged      +{2} GB" -f '[3/6]', $n, [math]::Round($now - $mark, 2))
        $mark = $now
    }

    # 4. clash cache / log shells (EBWebView still skipped while the client runs)
    $n = 0
    foreach ($t in @($clash)) {
        if (Invoke-RobWipe $t) { $n++ }
    }
    $now = Get-FreeGB $Drive
    Write-Output ("  {0}  clash cache     {1,3} purged      +{2} GB" -f '[4/6]', $n, [math]::Round($now - $mark, 2))
    $mark = $now

    # 5. peers (豆包 / 豆包工作) - known paths only, no discovery.
    foreach ($pk in @('doubao', 'doubaowork')) {
        $app = 'Doubao'
        if ($pk -eq 'doubaowork') { $app = 'DoubaoWork' }
        if (Test-PeerRunning $pk) {
            Write-Output ("  {0}  {1,-10}   BLOCKED - running  +0 GB" -f '[5/6]', $pk)
            continue
        }
        $root = Get-DoubaoUserData $app
        if (-not $root) { Write-Output ("  {0}  {1,-10}   not installed  +0 GB" -f '[5/6]', $pk); continue }
        $known = @("$root\sdk_storage\log", "$root\sdk_storage\temp",
            "$root\sandbox_runtime\downloads", "$root\sandbox_runtime\.cache")
        $known += @(Get-ChildItem -LiteralPath "$root\gecko_cache" -Directory -Force -ErrorAction SilentlyContinue |
            ForEach-Object { $_.FullName })
        $n = 0
        foreach ($t in (Get-TrimmedTargets $known)) {
            if (-not (Test-Path -LiteralPath $t)) { continue }
            if (-not (Test-PeerPathSafe $t)) { continue }
            $leaf = (Split-Path $t -Leaf).ToLower()
            if (Invoke-RobWipe $t -KeepRoot:($leaf -eq 'log' -or $leaf -eq 'logs')) { $n++ }
        }
        $now = Get-FreeGB $Drive
        Write-Output ("  {0}  {1,-10}   {2,3} purged      +{3} GB" -f '[5/6]', $pk, $n, [math]::Round($now - $mark, 2))
        $mark = $now
    }

    # 6. recycle bin again: anything the guard bounced to trash during steps 2-5
    $r2 = Clear-RecycleContents $Drive
    $now = Get-FreeGB $Drive
    Write-Output ("  {0}  recycle bin     {1,3} folder(s)   +{2} GB" -f '[6/6]', $r2, [math]::Round($now - $mark, 2))

    Write-Output ("preflight done: free {0} -> {1} GB  (+{2} GB)" -f $start, $now, [math]::Round($now - $start, 2))
    $mbDelta = (Get-ModifyBackupMB) - $mbBefore
    if ($mbDelta -gt 50) {
        Write-Output ("  WARNING snapshot grew {0:N0} MB during this pass (mode {1})" -f $mbDelta, $snapMode)
        Write-Output '  the bytes moved into a backup instead of off the disk.'
    }
    if ($wbBlocked) {
        Write-Output 'workbuddy steps were HELD: each delete would be snapshotted back at full size.'
        if ($bat) { Write-Output ("  close WorkBuddy, then double-click: {0}" -f $bat) }
        Write-Output '  everything else on this box was cleaned in the same pass.'
    }
    Write-Output 'next: only if still short -> -Mode status, then -Mode peer, then hot.'
}
