<#
.SYNOPSIS  WorkBuddy instance discovery and its junk targets,
   plus Clash / known-cache / app-cache target tables.
   Rule: a target is a path we can delete without asking. Anything that needs
   a judgement call belongs in the peer section or nowhere.
#>
# ---------------------------------------------------------------- target tables
# USERPROFILE is frequently redirected into a sandbox profile
# (%USERPROFILE%\.workbuddy then resolves to an empty shell and every wb target silently vanishes).
# HOMEDRIVE+HOMEPATH still points at the real profile root, so prefer it.
function Get-RealHome {
    $cand = @()
    if ($env:HOMEDRIVE -and $env:HOMEPATH) { $cand += ($env:HOMEDRIVE + $env:HOMEPATH) }
    try {
        $id = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
        if ($id -and $id.Contains('\')) { $cand += (Join-Path 'C:\Users' ($id.Split('\')[-1])) }
    } catch { }
    $cand += $env:USERPROFILE
    foreach ($p in $cand) { if ($p -and (Test-Path -LiteralPath $p)) { return $p } }
    return $env:USERPROFILE
}

function Get-WbHomeCandidates {
    $cand = @()
    if ($env:WORKBUDDY_HOME) { $cand += $env:WORKBUDDY_HOME }
    $roots = @((Get-RealHome), $env:USERPROFILE) | Where-Object { $_ } | Select-Object -Unique
    foreach ($r in $roots) {
        $cand += @(Get-ChildItem -LiteralPath $r -Directory -Force -Filter '.workbuddy*' -ErrorAction SilentlyContinue |
            ForEach-Object { $_.FullName })
    }
    return ($cand | Where-Object { $_ } | Select-Object -Unique)
}

# A real home carries at least one of these markers; a stale .bak copy is excluded on purpose.
function Get-WbHomes {
    $markers = @('workspace', 'logs', 'cache', 'blobs', 'changes-detail', 'audit-log', 'app')
    $keep = @()
    foreach ($h in (Get-WbHomeCandidates)) {
        if ($h -match '(?i)\.(bak|old|backup)') { continue }
        foreach ($m in $markers) {
            if (Test-Path -LiteralPath (Join-Path $h $m)) { $keep += $h; break }
        }
    }
    return ($keep | Select-Object -Unique)
}

function Get-StaleWbHomes {
    return (Get-WbHomeCandidates | Where-Object { $_ -match '(?i)\.(bak|old|backup)' } | Select-Object -Unique)
}

# WorkBuddy self-inflicted growth: backup nesting, sandbox logs, traces.
function Get-WbTargets {
    $list = @()
    $today = (Get-Date).ToString('yyyyMMdd')
    $cut = (Get-Date).AddMinutes(-1 * $SessionGraceMin)
    foreach ($wb in (Get-WbHomes)) {
        $list += @(Get-ChildItem $wb -Directory -Filter '_dead_backup_*' -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
        foreach ($pat in @('workspace\sessions', 'profile\WorkBuddy')) {
            $base = Join-Path $wb $pat
            if (-not (Test-Path $base)) { continue }
            $list += @(Get-ChildItem $base -Directory -ErrorAction SilentlyContinue |
                Where-Object { $_.LastWriteTime -lt $cut } |
                ForEach-Object { Join-Path $_.FullName 'modify_backup' } | Where-Object { Test-Path $_ })
        }
        foreach ($p in @('traces', 'cache', 'tmp')) {
            $x = Join-Path $wb $p
            if (Test-Path $x) { $list += $x }
        }
        $sb = Join-Path $wb 'logs\sandbox'
        if (Test-Path $sb) {
            $list += @(Get-ChildItem $sb -Directory -ErrorAction SilentlyContinue |
                Where-Object { $IncludeToday -or $_.Name -ne $today } | ForEach-Object { $_.FullName })
        }
    }
    if ($IncludeStale) { $list += @(Get-StaleWbHomes) }
    return (Get-TrimmedTargets $list)
}

# Proxy clients accumulate WebView2 data, cache and logs for as long as they run.
# Config and profiles are NEVER touched - only cache / log shells.
function Get-ClashTargets {
    $A = $env:APPDATA; $L = $env:LOCALAPPDATA; $U = Get-RealHome
    $roots = @(
        "$A\io.github.clash-verge-rev.clash-verge-rev",
        "$L\io.github.clash-verge-rev.clash-verge-rev",
        "$A\io.github.clash-verge.clash-verge",
        "$L\io.github.clash-verge.clash-verge",
        "$A\mihomo-party", "$L\mihomo-party",
        "$A\clash-nyanpasu", "$L\clash-nyanpasu",
        "$A\Clash for Windows", "$L\Programs\Clash for Windows",
        "$U\.config\clash", "$U\.clash", "$U\.config\mihomo",
        "$A\v2rayN", "$L\v2rayN"
    )
    $names = @('logs', 'cache', 'caches', 'ebwebview', 'code cache', 'gpucache',
        'shadercache', 'grshadercache', 'crashpad', 'blob_storage',
        'service worker', 'cacheddata', 'crash dumps')
    # EBWebView is the live WebView2 profile. Deleting it while the client runs
    # blanks its UI and leaves locked files behind - defer to a closed-app run.
    $running = [bool](Get-Process -Name 'clash-verge', 'clash-verge-service', 'verge-mihomo',
        'mihomo', 'clash', 'clash-nyanpasu', 'mihomo-party' -ErrorAction SilentlyContinue)
    $list = @()
    foreach ($r in $roots) {
        if (-not (Test-Path -LiteralPath $r)) { continue }
        Get-ChildItem -LiteralPath $r -Directory -Recurse -Depth 2 -ErrorAction SilentlyContinue | ForEach-Object {
            $n = $_.Name.ToLower()
            if (-not ($names -contains $n)) { return }
            if ($running -and $n -eq 'ebwebview') { return }
            $list += $_.FullName
        }
    }
    return (Get-TrimmedTargets $list)
}

# Package manager + OS caches that regrow predictably.
function Get-KnownCacheTargets {
    $L = $env:LOCALAPPDATA
    $list = @()
    foreach ($c in @("$L\Temp", "$L\pip\cache", "$L\npm-cache", "$L\uv\cache",
            "$L\pnpm-store", "$L\Yarn\Cache", "$L\CrashDumps",
            "$L\Microsoft\Windows\WER\ReportArchive", "$L\Microsoft\Windows\WER\ReportQueue",
            "$L\NVIDIA\DXCache", "$L\NVIDIA\GLCache",
            "$env:ProgramData\NVIDIA Corporation\Downloader")) {
        if (Test-Path $c) { $list += $c }
    }
    return (Get-TrimmedTargets $list)
}

# App cache shells, discovered by directory NAME inside known vendor roots. Bounded depth.
function Get-AppCacheTargets {
    $L = $env:LOCALAPPDATA
    $A = $env:APPDATA
    # 豆包 / 豆包工作 are NOT here on purpose: their layout is not a plain
    # Electron profile (sdk_storage\log, sandbox_runtime, hot_fix, gecko_cache),
    # so name-matching would miss the 3.4 GB that actually matters. They own a
    # dedicated peer target set - see Get-DoubaoPeerTargets.
    $roots = @(
        "$L\QuanX", "$L\Quark", "$L\JianyingPro",
        "$L\kingsoft", "$L\Google", "$L\BraveSoftware", "$L\Microsoft\Edge",
        "$L\Programs", "$L\Microsoft\Windows\INetCache",
        "$A\Trae CN", "$A\Trae SOLO CN", "$A\Trae", "$A\Code", "$A\Cursor",
        "$A\Windsurf", "$A\LarkShell", "$A\Tencent", "$A\BaiduNetdisk",
        "$A\360se6", "$A\kingsoft", "$A\Mozilla"
    )
    $names = @('cache', 'code cache', 'gpucache', 'shadercache', 'grshadercache',
        'cacheddata', 'dawncache', 'dawngraphitecache', 'service worker',
        'crashpad', 'blob_storage', 'component_crx_cache', 'cache_data', 'logs')
    $list = @()
    foreach ($r in $roots) {
        if (-not (Test-Path -LiteralPath $r)) { continue }
        Get-ChildItem -LiteralPath $r -Directory -Recurse -Depth $DiscoverDepth -ErrorAction SilentlyContinue | ForEach-Object {
            if ($_.FullName.ToLower().Contains('project')) { return }
            if ($names -contains $_.Name.ToLower()) { $list += $_.FullName }
        }
    }
    return (Get-TrimmedTargets $list)
}
