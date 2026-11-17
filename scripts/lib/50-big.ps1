<#
.SYNOPSIS  bounded-depth big-file hunt.
   Reads the big-file safety tables; never walks the whole volume.
#>
function Get-BigRoots {
    $L = $env:LOCALAPPDATA; $A = $env:APPDATA; $U = Get-RealHome
    $list = @("$L", "$A", "$U\.workbuddy", "$U\.cache", "$U\.config", "$U\.npm",
        "$U\.gradle", "$U\.m2", "$U\.cargo", "$U\.docker", "$U\.ollama",
        $env:ProgramData)
    $list += @(Get-WbHomes)
    return ($list | Where-Object { $_ } | Select-Object -Unique)
}

$BigSafeExt = @('.log', '.dmp', '.etl', '.tmp', '.old', '.bak', '.crdownload',
    '.part', '.partial', '.trace', '.stackdump')
$BigSafeHints = @('\cache\', '\caches\', '\log\', '\logs\', '\temp\', '\tmp\',
    '\crashdumps\', '\ebwebview\', '\code cache\', '\gpucache\', '\sandbox\',
    '\traces\', '\service worker\')
$BigNeverExt = @('.vhdx', '.vhd', '.vmdk', '.iso', '.db', '.sqlite', '.sqlite3',
    '.edb', '.pst', '.ost', '.key', '.pem', '.pfx')

function Test-SafeBigFile([string]$p) {
    $low = $p.ToLower()
    $ext = [System.IO.Path]::GetExtension($low)
    if ($BigNeverExt -contains $ext) { return $false }
    if ($low.Contains('\.git\') -or $low.Contains('\.ssh\') -or
        $low.Contains('\.aws\') -or $low.Contains('\.kube\')) { return $false }
    if ($BigSafeExt -contains $ext) { return $true }
    foreach ($h in $BigSafeHints) { if ($low.Contains($h)) { return $true } }
    return $false
}

function Invoke-Big {
    $minB = $MinGB * 1GB
    $logFile = New-LogFile 'big'
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $found = New-Object System.Collections.ArrayList
    $files = 0; $dirs = 0; $timedOut = $false

    foreach ($root in (Get-BigRoots)) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        if ($sw.Elapsed.TotalSeconds -gt $MaxSeconds) { $timedOut = $true; break }
        $stack = New-Object System.Collections.Stack
        $stack.Push(@($root, 0))
        while ($stack.Count -gt 0) {
            if ($sw.Elapsed.TotalSeconds -gt $MaxSeconds) { $timedOut = $true; break }
            $it = $stack.Pop(); $cur = $it[0]; $lv = [int]$it[1]
            $dirs++
            try {
                $di = New-Object System.IO.DirectoryInfo $cur
                foreach ($e in $di.EnumerateFileSystemInfos()) {
                    try {
                        if (($e.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                        if (($e.Attributes -band [System.IO.FileAttributes]::Directory) -ne 0) {
                            if ($lv -lt $Depth) { $stack.Push(@($e.FullName, ($lv + 1))) }
                        } else {
                            $files++
                            $len = $e.Length
                            if ($len -ge $minB -and (Test-SafeBigFile $e.FullName)) {
                                [void]$found.Add(@($len, $e.FullName))
                            }
                        }
                    } catch { }
                }
            } catch { }
        }
    }

    $ranked = @($found | Sort-Object { $_[0] } -Descending)
    $sum = 0.0
    foreach ($f in $ranked) { $sum += $f[0] }

    $out = New-Object System.Collections.ArrayList
    [void]$out.Add('== disk-cleanup big hunt ==')
    [void]$out.Add(("when      {0}" -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')))
    [void]$out.Add(("filter    files >= {0} GB under curated roots, depth <= {1}" -f $MinGB, $Depth))
    [void]$out.Add(("budget    {0}s   walked {1} dirs / {2} files in {3:N0}s" -f `
                $MaxSeconds, $dirs, $files, $sw.Elapsed.TotalSeconds))
    [void]$out.Add(("result    {0} candidate(s), {1} GB   apply={2}" -f `
                $ranked.Count, [math]::Round($sum / 1GB, 2), $Yes))
    if ($timedOut) { [void]$out.Add('WARNING   PARTIAL: time budget exhausted, lower -Depth for a full pass') }
    [void]$out.Add('')
    [void]$out.Add('  bytes        size  deletable  path')
    foreach ($f in $ranked) {
        $ok = 'no'
        if (Test-SafeBigFile $f[1]) { $ok = 'yes' }
        [void]$out.Add(("  {0,12}  {1,10}  {2,9}  {3}" -f $f[0], (Format-Size $f[0]), $ok, $f[1]))
    }
    $saved = Save-Log $logFile ($out.ToArray())

    Write-Output ("big hunt: {0} file(s) >= {1} GB, total {2} GB ({3} dirs / {4} files in {5:N0}s)" -f `
            $ranked.Count, $MinGB, [math]::Round($sum / 1GB, 2), $dirs, $files, $sw.Elapsed.TotalSeconds)
    if ($timedOut) { Write-Output ("  PARTIAL: {0}s budget exhausted, lower -Depth for a full pass" -f $MaxSeconds) }

    $show = $Top
    if ($show -gt 10) { $show = 10 }
    foreach ($f in ($ranked | Select-Object -First $show)) {
        Write-Output ("  {0,10}  {1}" -f (Format-Size $f[0]), $f[1])
    }
    if ($ranked.Count -gt $show) { Write-Output ("  ... +{0} more in log" -f ($ranked.Count - $show)) }
    if ($saved) { Write-Output ("  log: {0}" -f $logFile) }

    if (-not $Yes) { Write-Output 'DRY-RUN (add -Yes to hard-delete the listed files, no recycle bin)'; return }
    $ok = 0; $fail = 0; $freed = 0.0
    foreach ($f in $ranked) {
        if (Remove-HardFile $f[1]) { $ok++; $freed += $f[0] } else { $fail++ }
    }
    Write-Output ("big done: {0} deleted, {1} locked/failed, ~{2} GB reclaimed" -f `
            $ok, $fail, [math]::Round($freed / 1GB, 2))
}
