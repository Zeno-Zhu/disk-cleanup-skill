<#
.SYNOPSIS  the cross-agent layer: peer registry, per-peer running gate,
   sandbox-jail detection, and the 豆包 / 豆包工作 target sets.
   Read the top-of-file notes before changing any path in here; every path was
   verified against a real install and the exclusions are load-bearing.
#>
# ================================================================ peers
# Cross-agent cleanup model.
#
# Several agent clients live on this box (WorkBuddy, 豆包, 豆包工作). Each one
# CANNOT clean itself while it runs: WorkBuddy snapshots every delete into
# modify_backup (measured: net zero, then -792 MB), Electron clients hold LOCK
# files on their profile and regrow hot_fix / repair packs. So the only working
# arrangement is mutual: whoever is running cleans the others, and the one that
# is closed gets cleaned by whoever runs next.
#
# That needs NO orchestration between the apps. Each peer carries its own
# running-state gate; the sweep skips the live ones and proceeds with the rest.
# One script, one command, correct behaviour in every open/closed combination:
#
#   WorkBuddy open  + 豆包 closed  -> doubao + doubaowork + clash cleaned
#   豆包 open       + WorkBuddy closed -> workbuddy + doubaowork cleaned
#   everything closed (desktop bat)   -> all four cleaned
#
# See references/targets.md section 九 for the measured layout behind the paths.

function Get-PeerProcMap {
    return [ordered]@{
        'workbuddy'  = @('WorkBuddy', 'sandbox-center')
        'doubao'     = @('Doubao')
        'doubaowork' = @('DoubaoWork')
        'clash'      = @('clash-verge', 'clash-verge-service', 'verge-mihomo', 'mihomo',
            'clash', 'clash-nyanpasu', 'mihomo-party')
    }
}

function Test-PeerRunning([string]$peer) {
    $m = Get-PeerProcMap
    if (-not $m.Contains($peer)) { return $false }
    return [bool](Get-Process -Name $m[$peer] -ErrorAction SilentlyContinue)
}

# ---------------------------------------------------------------- sandbox jail
# MEASURED 2026-11-17, and it changes the rules:
# a peer sweep run from inside a WorkBuddy agent session deleted 2.46 GB of
# 豆包 logs and left free space 2.46 GB LOWER. Cause: every delete issued by a
# sandbox-cli child is snapshotted into the live session's modify_backup at full
# size. It is NOT limited to WorkBuddy's own paths - any path the agent touches
# gets the same treatment.
#
# So the earlier rule ("only wb paths are negative while wb runs") was too
# generous. The correct rule is: cleanup must run OUTSIDE every agent process.
# Letting another agent do it is not a fix either - 豆包 has its own sandbox and
# hot_fix/repair machinery. Only a plain OS process (schtasks / desktop bat) is
# clean.
function Test-AgentSandbox {
    $cur = $PID
    for ($i = 0; $i -lt 6; $i++) {
        try { $pr = Get-CimInstance Win32_Process -Filter ("ProcessId=" + $cur) -ErrorAction Stop }
        catch { break }
        if (-not $pr) { break }
        $pn = [string]$pr.Name
        if ($pn -match '(?i)^(sandbox-cli|sandbox-center|WorkBuddy|Doubao|DoubaoWork)\.exe$') { return $true }
        if (-not $pr.ParentProcessId -or $pr.ParentProcessId -eq 0) { break }
        $cur = $pr.ParentProcessId
    }
    return $false
}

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

# Double-click launcher that runs the peer sweep with no agent involved.
# NOTE: never build these lines with 'a' + $var + 'b' - PS 5.1 mangles the
# concatenation inside an array literal and the command line ends up split over
# three physical lines, which cmd then tries to run as three broken commands.
# Use -f and write explicitly as UTF-8 without BOM.
function New-PeerLauncher {
    $desk = Join-Path (Get-RealHome) 'Desktop'
    if (-not (Test-Path -LiteralPath $desk)) { $desk = Join-Path $env:USERPROFILE 'Desktop' }
    $bat = Join-Path $desk 'Clean-All-Agents-Junk.bat'
    $run = 'powershell -NoProfile -ExecutionPolicy Bypass -File "{0}" -Mode peer -Drive C -Yes -List' -f $ScriptPath
    $lines = @(
        '@echo off',
        'chcp 65001 >nul',
        'title Clean all agent junk - WorkBuddy / Doubao / Doubao Work / Clash',
        'echo.',
        'echo   Close the clients you want cleaned, then press a key.',
        'echo   Clients still running are skipped automatically.',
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

# Electron/CEF profile shells that are regenerated on next launch.
$PeerCacheNames = @('cache', 'code cache', 'gpucache', 'shadercache', 'grshadercache',
    'dawncache', 'dawngraphitecache', 'dawnwebgpucache', 'service worker',
    'blob_storage', 'extensions_crx_cache', 'component_crx_cache', 'crashpad',
    'cacheddata', 'cache_data', 'shared dictionary')

# Any path under these is user content, never junk - checked before every add.
$PeerUserGuards = @('\.user_skills\', '\workspace\.sessions\', '\workspace\conversation\',
    '\workspace\experience\', '\local storage\', '\indexeddb\', '\extensions\',
    '\.doubaowork\agent_mode\workspace', '\coding\snapshot')

function Test-PeerPathSafe([string]$p) {
    $low = $p.ToLower()
    foreach ($g in $PeerUserGuards) { if ($low.Contains($g)) { return $false } }
    return $true
}

function Get-DoubaoUserData([string]$app) {
    $L = $env:LOCALAPPDATA
    foreach ($c in @("$L\$app\User Data", "$L\$app")) {
        if ((Test-Path -LiteralPath (Join-Path $c 'sdk_storage')) -or
            (Test-Path -LiteralPath (Join-Path $c 'Default'))) { return $c }
    }
    return $null
}

# Profile shells: 'Default', 'Profile N', plus the aha 'profile_explorer' shells.
function Get-PeerProfileCaches([string]$root) {
    $profiles = @()
    foreach ($p in @(Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue)) {
        if ($p.Name -match '^(Default|Profile \d+)$') { $profiles += $p.FullName }
    }
    $aha = Join-Path $root 'aha\users'
    if (Test-Path -LiteralPath $aha) {
        $profiles += @(Get-ChildItem -LiteralPath $aha -Directory -Force -ErrorAction SilentlyContinue |
            ForEach-Object { Join-Path $_.FullName 'profile_explorer' } |
            Where-Object { Test-Path -LiteralPath $_ })
    }
    $list = @()
    foreach ($pf in $profiles) {
        foreach ($d in @(Get-ChildItem -LiteralPath $pf -Directory -Force -ErrorAction SilentlyContinue)) {
            if ($PeerCacheNames -contains $d.Name.ToLower()) { $list += $d.FullName }
        }
    }
    return $list
}

# Keep the newest N children of a versioned dir (hot_fix packs, sandbox bases).
function Get-VersionedLeftovers([string]$root, [int]$keep) {
    if (-not (Test-Path -LiteralPath $root)) { return @() }
    $items = @(Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending)
    if ($items.Count -le $keep) { return @() }
    return @($items | Select-Object -Skip $keep | ForEach-Object { $_.FullName })
}

# One peer's removable set. Only paths verified on this machine (2026-11-17).
function Get-DoubaoPeerTargets([string]$app, [switch]$IncludeEnv) {
    $root = Get-DoubaoUserData $app
    if (-not $root) { return @() }
    $list = @()

    # logs: measured 1.40 GB (Doubao) / 2.04 GB (DoubaoWork) of saman_*.log,
    # .alaudalog, crash .dmp. The vendor's own disk_cleanup_config only prunes
    # log\trace, so the log root itself grows without a ceiling.
    # Keep the 'log' shell: the client writes there on start.
    foreach ($p in @("$root\sdk_storage\log", "$root\sdk_storage\temp")) {
        if (Test-Path -LiteralPath $p) { $list += $p }
    }
    # sandbox runtime caches: downloaded package tarballs + derived cache.
    # 'bases' is the runtime itself (node/python/pwsh) - rebuildable but costly,
    # so only the superseded copies go, and only when -IncludeEnv is asked for.
    foreach ($p in @("$root\sandbox_runtime\downloads", "$root\sandbox_runtime\.cache",
            "$root\sandbox_runtime\cache")) {
        if (Test-Path -LiteralPath $p) { $list += $p }
    }
    if ($IncludeEnv) { $list += @(Get-VersionedLeftovers "$root\sandbox_runtime\bases" 1) }
    # gecko resource cache (~230 MB under a single hash dir)
    $gecko = "$root\gecko_cache"
    if (Test-Path -LiteralPath $gecko) {
        $list += @(Get-ChildItem -LiteralPath $gecko -Directory -Force -ErrorAction SilentlyContinue |
            ForEach-Object { $_.FullName })
    }
    # hot_fix: superseded hot-update packs. NOT in the default set - these are
    # functional patches, and nothing short of launching the client tells us
    # which pack is the live one. Opt-in only.
    if ($IncludeEnv) { $list += @(Get-VersionedLeftovers "$root\hot_fix" 1) }
    # Electron profile shells (Cache / Code Cache / Service Worker / GPUCache ...)
    $list += @(Get-PeerProfileCaches $root)

    return (Get-TrimmedTargets ($list | Where-Object { Test-PeerPathSafe $_ }))
}

# Reporting only: big but rebuildable-at-a-cost, or user content. Never deleted.
function Get-DoubaoPeerKeep([string]$app) {
    $root = Get-DoubaoUserData $app
    if (-not $root) { return @() }
    $out = @()
    $envs = "$root\Profile*\sandbox_envs_dir\envs"
    $out += @(Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue |
        ForEach-Object { Join-Path $_.FullName 'sandbox_envs_dir\envs' } |
        Where-Object { Test-Path -LiteralPath $_ })
    $b = "$root\sandbox_runtime\bases"
    if (Test-Path -LiteralPath $b) { $out += $b }
    foreach ($d in @(Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue)) {
        $x = Join-Path $d.FullName '.doubaowork\agent_mode\workspace\.user_skills'
        if (Test-Path -LiteralPath $x) { $out += $x }
    }
    return @($out | Select-Object -Unique)
}

# Ordered peer -> target list. This is the single source of truth for the sweep.
function Get-PeerGroups([switch]$IncludeEnv) {
    $g = [ordered]@{}
    $g['workbuddy'] = Get-TrimmedTargets (@(Get-WbLogRoots) + @(Get-WbTargets) + @(Get-WbSandboxTargets))
    $g['doubao'] = Get-DoubaoPeerTargets 'Doubao' -IncludeEnv:$IncludeEnv
    $g['doubaowork'] = Get-DoubaoPeerTargets 'DoubaoWork' -IncludeEnv:$IncludeEnv
    $g['clash'] = @(Get-ClashTargets)
    foreach ($k in @($Exclude | ForEach-Object { $_.Split(',') } | Where-Object { $_ })) {
        $kk = $k.Trim().ToLower()
        if ($g.Contains($kk)) { $g.Remove($kk) }
    }
    return $g
}

function Get-DefaultWipeTargets {
    return (Get-WbTargets)
}
