#Requires -Version 5.1
<#
  disk-cleanup.ps1 - deterministic Windows disk audit / cleanup
  Design rules (learned the hard way, do not "simplify" them away):
    0. Triage ladder: rescue -> hot -> big -> scan. NEVER open with a full-disk scan.
       On a nearly-full disk the walk itself is the thing that hangs or dies halfway.
       Known cache paths do not need to be discovered; they only need to be deleted.
    1. Never bulk-delete with Remove-Item -> safe-delete guard routes to trash (no space freed).
    2. Delete via child process: robocopy <empty> <target> /MIR  +  [IO.Directory]::Delete.
    3. Never measure directory size before AND after a delete (two full walks = slower than the delete).
    4. Keep output tiny: every agent command spawns a ~100MB sandbox log.
    5. Refuse to run bulk deletes while WorkBuddy is running (its file watcher dies).
       Exception: -Mode hot / rescue, which only touch known cache paths and skip fresh sessions.
    6. Every traversal carries a wall-clock budget (-MaxSeconds) and reports PARTIAL instead of hanging.
    7. Known-immutable items (pagefile.sys, Windows, Program Files) are NOT scanned or
       reported - they can never be deleted and their size is static. See targets.md.

  Modes:
    preflight BLIND space-first sweep. Always the first action, never a scan.
              recycle bin -> sandbox/backup snapshots -> wb logs -> clash -> recycle bin.
              No discovery, no sizing, no process check. See the rationale on Invoke-Preflight.
    status   read-only facts + which rung of the ladder to take
    rescue   near-full-disk emergency: known paths only, zero measuring
    hot      zero-discovery whitelist sweep (workbuddy + clash + caches), per-group deltas
    big      bounded-depth big-file hunt over curated roots, hard delete, no recycle bin
    scan     bounded, layered occupancy map written to a log file (last resort)
    clean    whitelist app caches only
    wipe     default junk or -Target, robocopy blind delete
    auto     scheduled: hot, then wipe if still below threshold
    repair   rebuild $Recycle.Bin
    schedule install / remove the daily task
#>
param(
    [ValidateSet('preflight', 'status', 'rescue', 'hot', 'peer', 'big', 'scan', 'clean', 'wipe', 'auto', 'repair', 'schedule')]
    [string]$Mode = 'status',
    [string]$Drive = 'C',
    [string[]]$Target = @(),
    [string[]]$Group = @(),
    [string[]]$Exclude = @(),
    [switch]$Force,
    [switch]$Yes,
    [switch]$Install,
    [switch]$Uninstall,
    [switch]$IncludeRecycle,
    [switch]$IncludeSystem,
    [switch]$IncludeStale,
    [switch]$Fast,
    [switch]$IncludeToday,
    [switch]$IncludePeerEnv,
    [switch]$List,
    [switch]$ViaTask,
    [int]$Top = 12,
    [int]$ScanDepth = 3,
    [int]$MaxNodes = 2000000,
    [string]$LogPath = '',
    [double]$MinFreePercent = 12,
    [double]$MinGB = 2,
    [int]$Depth = 3,
    [int]$DiscoverDepth = 4,
    [int]$MaxSeconds = 120,
    [int]$SessionGraceMin = 30,
    [string]$TaskTime = '12:30'
)

$ErrorActionPreference = 'SilentlyContinue'
$ScriptPath = $MyInvocation.MyCommand.Path
$EmptySrc = Join-Path $env:TEMP '_dc_empty'

$ErrorActionPreference = 'SilentlyContinue'
$ScriptPath = $MyInvocation.MyCommand.Path
$EmptySrc = Join-Path $env:TEMP '_dc_empty'

# Modules are dot-sourced in dependency order: common defines the primitives,
# the rest only compose them. Every module is plain function definitions, so a
# missing one shows up as a command-not-found at dispatch, not at load time.
$LibDir = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'lib'
foreach ($m in @('00-common', '10-targets-workbuddy', '20-peers', '25-snapshot',
                 '50-big', '60-scan-rest', '30-sweep', '40-preflight')) {
    $mp = Join-Path $LibDir ($m + '.ps1')
    if (-not (Test-Path -LiteralPath $mp)) { throw ("missing module: " + $mp) }
    . $mp
}

switch ($Mode) {
    'preflight' { Invoke-Preflight }
    'status' { Show-Status }
    'rescue' { Invoke-Rescue }
    'hot' { Invoke-Hot }
    'peer' { Invoke-Peer }
    'big' { Invoke-Big }
    'scan' { Invoke-Scan }
    'clean' { Invoke-Clean }
    'wipe' { Invoke-Wipe }
    'auto' { Invoke-Auto }
    'repair' { Invoke-Repair }
    'schedule' { Invoke-Schedule }
}
