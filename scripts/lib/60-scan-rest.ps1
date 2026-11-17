<#
.SYNOPSIS  scan, clean, wipe, auto, repair, schedule.
   scan is read-only; the rest delete. wipe is the blind one - guard it.
#>
function Invoke-Scan {
    $d = $Drive.TrimEnd(':')
    $root = "$d`:\"
    $logFile = New-LogFile 'scan'
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $homes = @(Get-WbHomes)
    $psd = Get-PSDrive $d
    $usedB = 0.0
    if ($null -ne $psd -and $null -ne $psd.Used) { $usedB = $psd.Used }
    $freeGB = Get-FreeGB $d
    $totalGB = [math]::Round($usedB / 1GB + $freeGB, 1)

    $SkipNames = @('windows', 'program files', 'program files (x86)', 'programdata',
        'recovery', 'system volume information', '$recycle.bin', 'perflogs', 'windows.old', 'msocache')

    # sz/dep hold ITEMIZED directories only (depth <= limit). Files deeper than the
    # limit roll up into their deepest itemized ancestor, so subtree totals stay
    # exact while the report stays bounded - never an unbounded per-file listing.
    $sz = @{}; $dep = @{}
    $sz[$root] = 0L; $dep[$root] = 0
    $big = New-Object System.Collections.ArrayList
    $skipped = New-Object System.Collections.ArrayList
    $files = 0; $dirs = 0; $nodes = 0
    $timedOut = $false; $capped = $false

    $stack = New-Object System.Collections.Stack
    $stack.Push(@($root, 0, $root))
    while ($stack.Count -gt 0) {
        if ($sw.Elapsed.TotalSeconds -gt $MaxSeconds) { $timedOut = $true; break }
        if ($nodes -gt $MaxNodes) { $capped = $true; break }
        $it = $stack.Pop(); $cur = $it[0]; $lv = [int]$it[1]; $owner = $it[2]
        $dirs++
        try {
            $di = New-Object System.IO.DirectoryInfo $cur
            foreach ($e in $di.EnumerateFileSystemInfos()) {
                $nodes++
                try {
                    if (($e.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                    if (($e.Attributes -band [System.IO.FileAttributes]::Directory) -ne 0) {
                        if ($lv -eq 0 -and (-not $IncludeSystem) -and ($SkipNames -contains $e.Name.ToLower())) {
                            [void]$skipped.Add($e.Name); continue
                        }
                        $childOwner = $owner
                        # workbuddy homes are the primary target: always itemize them
                        # and their first two levels even when ScanDepth is shallow.
                        $childLimit = $ScanDepth
                        foreach ($h in $homes) {
                            if ($e.FullName.Equals($h, [System.StringComparison]::OrdinalIgnoreCase) -or
                                $e.FullName.StartsWith($h + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
                                $childLimit = $ScanDepth + 2; break
                            }
                        }
                        if (($lv + 1) -le $childLimit) {
                            if (-not $sz.ContainsKey($e.FullName)) { $sz[$e.FullName] = 0L; $dep[$e.FullName] = $lv + 1 }
                            $childOwner = $e.FullName
                        }
                        $stack.Push(@($e.FullName, ($lv + 1), $childOwner))
                    } else {
                        $files++
                        $len = $e.Length
                        $sz[$owner] = $sz[$owner] + $len
                        if ($len -gt 1GB -and (Test-SafeBigFile $e.FullName)) { [void]$big.Add(@($len, $e.FullName)) }
                    }
                } catch { }
            }
        } catch { }
    }

    # roll subdirectory totals into parents, deepest first
    foreach ($p in @($sz.Keys | Sort-Object { $dep[$_] } -Descending)) {
        if ($dep[$p] -le 0) { continue }
        $par = [System.IO.Path]::GetDirectoryName($p)
        if ($par -and $sz.ContainsKey($par)) { $sz[$par] = $sz[$par] + $sz[$p] }
    }
    $coveredB = $sz[$root]

    $status = 'COMPLETE'
    if ($timedOut) { $status = 'PARTIAL (time budget)' }
    if ($capped) { $status = 'PARTIAL (node cap)' }
    $pct = {
        param($b)
        if ($usedB -le 0) { return 0 }
        return [math]::Round(100 * $b / $usedB, 1)
    }
    $rel = {
        param($p)
        if ($p.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) { return $p.Substring($root.Length) }
        return $p
    }

    $out = New-Object System.Collections.ArrayList
    [void]$out.Add('== disk-cleanup scan ==')
    [void]$out.Add(("when      {0}" -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')))
    [void]$out.Add(("drive     {0}:  free {1} GB / total {2} GB ({3}% free)" -f `
                $d, $freeGB, $totalGB, (Get-FreePercent $d)))
    [void]$out.Add(("strategy  itemize <= {0} levels (+2 inside workbuddy homes), top {1} per level" -f $ScanDepth, $Top))
    [void]$out.Add(("budget    {0}s / {1} nodes" -f $MaxSeconds, $MaxNodes))
    [void]$out.Add(("result    {0}  walked {1} dirs / {2} files / {3} entries in {4:N0}s" -f `
                $status, $dirs, $files, $nodes, $sw.Elapsed.TotalSeconds))
    [void]$out.Add(("coverage  itemized {0} GB of {1} GB used ({2}%), skipped {3} system dir(s)" -f `
                [math]::Round($coveredB / 1GB, 2), [math]::Round($usedB / 1GB, 1), (& $pct $coveredB), $skipped.Count))
    if ($timedOut -or $capped) {
        [void]$out.Add('WARNING   walked only part of the tree - every size below is a LOWER BOUND')
    }
    [void]$out.Add('')

    $levelRows = @{}
    foreach ($lv in @($dep.Values | Sort-Object -Unique)) {
        if ($lv -le 0) { continue }
        $tmp = @()
        foreach ($k in $sz.Keys) { if ($dep[$k] -eq $lv) { $tmp += , @($k, $sz[$k]) } }
        if ($tmp.Count -eq 0) { continue }
        $items = @($tmp | Sort-Object { $_[1] } -Descending)
        $levelRows[$lv] = $items
        [void]$out.Add(("[L{0}] depth {0} directories, top {1} of {2}" -f $lv, $Top, $items.Count))
        $rest = 0.0
        for ($k = 0; $k -lt $items.Count; $k++) {
            if ($k -lt $Top) {
                [void]$out.Add(("  {0,10}  {1,6}  {2}" -f (Format-Size $items[$k][1]), `
                            ("{0:N1}%" -f (& $pct $items[$k][1])), (& $rel $items[$k][0])))
            }
            else { $rest += $items[$k][1] }
        }
        if ($items.Count -gt $Top) {
            [void]$out.Add(("  {0,10}            ({1} smaller dirs)" -f (Format-Size $rest), ($items.Count - $Top)))
        }
        [void]$out.Add('')
    }

    if ($skipped.Count -gt 0) {
        [void]$out.Add(("[skipped] system dirs not descended: {0}" -f ($skipped -join ', ')))
        [void]$out.Add('')
    }

    [void]$out.Add('[workbuddy homes]')
    if ($homes.Count -eq 0) { [void]$out.Add('  (none resolved - check WORKBUDDY_HOME)') }
    foreach ($h in $homes) {
        if ($sz.ContainsKey($h)) {
            $b = $sz[$h]
            [void]$out.Add(("  {0,10}  {1,6}  {2}" -f (Format-Size $b), ("{0:N1}%" -f (& $pct $b)), (& $rel $h)))
        }
        else { [void]$out.Add(("  {0,10}        {1}   (below itemize depth)" -f '-', (& $rel $h))) }
    }
    [void]$out.Add('')

    [void]$out.Add('[single files > 1 GB, deletable only]')
    if ($big.Count -eq 0) { [void]$out.Add('  (none)') }
    else {
        $bi = 0
        foreach ($b in ($big | Sort-Object { $_[0] } -Descending)) {
            if ($bi -ge $Top) { break }
            [void]$out.Add(("  {0,10}  {1}" -f (Format-Size $b[0]), $b[1]))
            $bi++
        }
    }

    $saved = Save-Log $logFile ($out.ToArray())

    Write-Output ("scan {0}  free {1} GB / {2} GB  {3}" -f $root, $freeGB, $totalGB, $status)
    Write-Output ("  walked {0} dirs / {1} files in {2:N0}s, itemize <= {3} levels (+2 in wb homes)" -f `
            $dirs, $files, $sw.Elapsed.TotalSeconds, $ScanDepth)
    Write-Output ("  covered {0} GB of {1} GB used, {2} system dir(s) skipped" -f `
            [math]::Round($coveredB / 1GB, 2), [math]::Round($usedB / 1GB, 1), $skipped.Count)
    if ($levelRows.ContainsKey(1)) {
        $i = 0
        foreach ($r in $levelRows[1]) {
            if ($i -ge 6) { break }
            Write-Output ("  {0,10}  {1,6}  {2}" -f (Format-Size $r[1]), ("{0:N1}%" -f (& $pct $r[1])), (& $rel $r[0]))
            $i++
        }
        if ($levelRows[1].Count -gt 6) { Write-Output ("  ... {0} more at L1" -f ($levelRows[1].Count - 6)) }
    }
    foreach ($h in $homes) {
        $t = 'not itemized'
        if ($sz.ContainsKey($h)) { $t = Format-Size $sz[$h] }
        Write-Output ("  wb  {0,12}  {1}" -f $t, (& $rel $h))
    }
    if ($saved) { Write-Output ("  log: {0}" -f $logFile) }
    else { Write-Output '  log: write failed, rerun with -LogPath' }
}

function Invoke-Clean {
    if ((Test-WbRunning) -and (-not $Force)) {
        Write-Output 'REFUSED: WorkBuddy is running. Quit it first, or add -Force.'
        return
    }
    $before = Get-FreeGB $Drive
    Write-Output ("clean start: {0} GB free" -f $before)
    $targets = @(Get-KnownCacheTargets) + @(Get-AppCacheTargets)
    $i = 0
    foreach ($t in (Get-TrimmedTargets $targets)) {
        Invoke-RobWipe $t | Out-Null
        $i++
    }
    Write-Output ("clean done: {0} target(s), free {1} -> {2} GB" -f $i, $before, (Get-FreeGB $Drive))
}

function Get-WipeList {
    $list = @()
    if ($Target.Count -gt 0) { return @($Target) }
    if ($Group.Count -gt 0) {
        foreach ($k in (Expand-Group $Group)) {
            switch ($k) {
                'workbuddy' { $list += @(Get-WbTargets) }
                'clash' { $list += @(Get-ClashTargets) }
                'knowncache' { $list += @(Get-KnownCacheTargets) }
                'appcache' { $list += @(Get-AppCacheTargets) }
            }
        }
        return (Get-TrimmedTargets $list)
    }
    return (Get-DefaultWipeTargets)
}

function Invoke-Wipe {
    $list = Get-WipeList
    if (-not $Yes) {
        Write-Output ("DRY-RUN: {0} target(s) selected (add -Yes to execute)" -f $list.Count)
        $list | Select-Object -First 5 | ForEach-Object { Write-Output ("  {0}" -f $_) }
        if ($list.Count -gt 5) { Write-Output ("  ... +{0} more" -f ($list.Count - 5)) }
        Write-Output ("  recycle bin on {0}: would empty contents (root kept)" -f $Drive)
        return
    }
    if ((Test-WbRunning) -and (-not $Force)) {
        Write-Output 'REFUSED: WorkBuddy is running. Quit it first, or add -Force.'
        return
    }
    $before = Get-FreeGB $Drive
    $ok = 0; $skip = 0
    foreach ($t in $list) {
        if ((Test-SafeWipeTarget $t) -ne '') { $skip++; continue }
        if (Invoke-RobWipe $t -Fast:$Fast) { $ok++ } else { $skip++ }
    }
    $r = Clear-RecycleContents $Drive
    Write-Output ("wipe done: {0} removed, {1} skipped, {2} recycle folder(s), free {3} -> {4} GB" -f `
            $ok, $skip, $r, $before, (Get-FreeGB $Drive))
}

function Invoke-Auto {
    $pct = Get-FreePercent $Drive
    if ($pct -ge $MinFreePercent) {
        Write-Output ("auto: {0}% free >= {1}%, nothing to do" -f $pct, $MinFreePercent)
        return
    }
    Write-Output ("auto: {0}% free < {1}%, preflight" -f $pct, $MinFreePercent)
    $script:Yes = $true
    $script:IncludeRecycle = $true
    Invoke-Preflight
    if ((Get-FreePercent $Drive) -lt $MinFreePercent) {
        Write-Output 'auto: still below threshold, default wipe'
        Invoke-Wipe
    }
}

function Invoke-Repair {
    $d = $Drive.TrimEnd(':')
    $rb = "$d`:\`$Recycle.Bin"
    Write-Output ("repair recycle bin on {0}: ..." -f $d)
    if (Test-Path -LiteralPath $rb) {
        try { [System.IO.Directory]::Delete($rb, $true) } catch { Write-Output ('  delete failed: ' + $_.Exception.Message) }
    }
    try {
        [void][System.IO.Directory]::CreateDirectory($rb)
        $i = Get-Item -LiteralPath $rb -Force
        $i.Attributes = [System.IO.FileAttributes]::Hidden -bor [System.IO.FileAttributes]::System
        Write-Output '  rebuilt with Hidden+System'
    } catch { Write-Output ('  rebuild failed: ' + $_.Exception.Message) }
    Write-Output ("  exists: {0}, entries: {1}" -f (Test-Path -LiteralPath $rb),
        (@(Get-ChildItem -LiteralPath $rb -Force -ErrorAction SilentlyContinue).Count))
}

function Invoke-Schedule {
    $tn = 'WB-DiskJanitor'
    if ($Uninstall) {
        & schtasks /Delete /TN $tn /F | Out-Null
        Write-Output ("task {0} removed" -f $tn)
        return
    }
    if (-not $Install) { Write-Output ("usage: -Mode schedule -Install  (or -Uninstall); current time {0}" -f $TaskTime); return }
    $tr = 'powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $ScriptPath + '" -Mode auto'
    & schtasks /Create /TN $tn /SC DAILY /ST $TaskTime /TR $tr /F | Out-Null
    Write-Output ("task {0} installed: daily {1}, mode auto (only acts when free < {2}%)" -f $tn, $TaskTime, $MinFreePercent)
}
