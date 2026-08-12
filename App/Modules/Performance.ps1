# TMC2 Mechanic - "Computer is slow" diagnostics (read-only).
# Looks at live CPU/memory pressure, boot slowness history, startup load,
# and app crash/hang frequency from reliability data.

function Invoke-PerformanceDiag {
    param([int]$LookbackDays = 7)
    $f = New-Object System.Collections.Generic.List[object]
    $area = 'Performance'
    $since = Get-LookbackStart $LookbackDays
    Write-MechLog "Performance diagnostics started"

    # --- Live memory pressure ---
    Add-Looked 'Live memory and CPU snapshot (WMI + process list)'
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $totalGB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
        $freeGB = [math]::Round($os.FreePhysicalMemory / 1MB, 1)
        $usedPct = [math]::Round((1 - ($os.FreePhysicalMemory / $os.TotalVisibleMemorySize)) * 100)
        $detail = "RAM: {0} GB total, {1} GB free ({2}% in use)" -f $totalGB, $freeGB, $usedPct
        if ($totalGB -lt 7.5) {
            $f.Add((New-Finding -Area $area -Severity Warning -Title ("Machine only has {0} GB of RAM" -f $totalGB) -Detail ($detail + "`r`n8 GB is the practical floor for business Windows 11; under that, slowness is expected.")))
        } elseif ($usedPct -ge 90) {
            $f.Add((New-Finding -Area $area -Severity Problem -Title ("Memory is {0}% used right now" -f $usedPct) -Detail $detail))
        } else {
            $f.Add((New-Finding -Area $area -Severity OK -Title 'Memory pressure looks normal' -Detail $detail))
        }
    } catch { Write-MechLog ("Memory query failed: " + $_.Exception.Message) }

    # --- Top consumers snapshot ---
    try {
        $topCpu = @(Get-Process -ErrorAction Stop | Sort-Object CPU -Descending | Select-Object -First 5 | ForEach-Object { "{0}  CPU-seconds: {1}  RAM: {2} MB" -f $_.ProcessName, [math]::Round($_.CPU), [math]::Round($_.WorkingSet64 / 1MB) })
        $topMem = @(Get-Process -ErrorAction Stop | Sort-Object WorkingSet64 -Descending | Select-Object -First 5 | ForEach-Object { "{0}  RAM: {1} MB" -f $_.ProcessName, [math]::Round($_.WorkingSet64 / 1MB) })
        $f.Add((New-Finding -Area $area -Severity Info -Title 'Heaviest processes at scan time' -Detail ("By accumulated CPU:`r`n" + ($topCpu -join "`r`n") + "`r`n`r`nBy memory:`r`n" + ($topMem -join "`r`n"))))
    } catch { Write-MechLog ("Process snapshot failed: " + $_.Exception.Message) }

    # --- Boot performance history ---
    Add-Looked 'Boot performance event log (Diagnostics-Performance)'
    $slowBoots = Get-RecentEvents -Max 20 -Filter @{ LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'; Id = @(100); StartTime = (Get-Date).AddDays(-30) }
    if ($slowBoots.Count -gt 0) {
        $times = @()
        foreach ($e in $slowBoots) {
            if ($e.Message -match 'Boot Duration\s*:\s*(\d+)ms') { $times += [int]$Matches[1] }
        }
        if ($times.Count -gt 0) {
            $avgSec = [math]::Round((($times | Measure-Object -Average).Average) / 1000)
            $sev = 'Info'
            if ($avgSec -ge 120) { $sev = 'Problem' } elseif ($avgSec -ge 60) { $sev = 'Warning' }
            $f.Add((New-Finding -Area $area -Severity $sev -Title ("Average boot time over 30 days: {0} seconds" -f $avgSec) -Detail ("Sampled from {0} boot(s). Over 60s is slow for an SSD-era machine; over 120s means something is badly wrong at startup." -f $times.Count)))
        }
    }
    $bootDegrade = Get-RecentEvents -Max 15 -Filter @{ LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'; Id = @(101,102,103,106); StartTime = (Get-Date).AddDays(-30) }
    if ($bootDegrade.Count -ge 3) {
        $f.Add((New-Finding -Area $area -Severity Warning -Title ("Windows flagged {0} startup slowdown culprits" -f $bootDegrade.Count) -Detail (Format-EventLines -Events $bootDegrade -MaxChars 200)))
    }

    # --- Startup load ---
    Add-Looked 'Startup program list (WMI Win32_StartupCommand, names only)'
    try {
        $startup = @(Get-CimInstance -ClassName Win32_StartupCommand -ErrorAction Stop)
        if ($startup.Count -ge 15) {
            $f.Add((New-Finding -Area $area -Severity Warning -Title ("{0} programs launch at startup" -f $startup.Count) -Detail (($startup | ForEach-Object { $_.Name } | Select-Object -First 25) -join "`r`n")))
        } else {
            $f.Add((New-Finding -Area $area -Severity Info -Title ("{0} startup programs registered" -f $startup.Count) -Detail (($startup | ForEach-Object { $_.Name }) -join "`r`n")))
        }
    } catch { Write-MechLog ("Startup list failed: " + $_.Exception.Message) }

    # --- App crash/hang frequency (reliability) ---
    Add-Looked 'Application crash and hang history (Application event log)'
    $appIssues = Get-RecentEvents -Max 60 -Filter @{ LogName = 'Application'; ProviderName = @('Application Error','Application Hang'); StartTime = $since }
    if ($appIssues.Count -ge 10) {
        $byApp = @{}
        foreach ($e in $appIssues) {
            if ($e.Message -match '([\w\-\.]+\.exe)') {
                $exe = $Matches[1].ToLower()
                if (-not $byApp.ContainsKey($exe)) { $byApp[$exe] = 0 }
                $byApp[$exe]++
            }
        }
        $summary = ($byApp.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 8 | ForEach-Object { "{0} x{1}" -f $_.Key, $_.Value }) -join "`r`n"
        $f.Add((New-Finding -Area $area -Severity Warning -Title ("{0} app crashes/hangs in the last {1} days" -f $appIssues.Count, $LookbackDays) -Detail ("Crash counts by app:`r`n" + $summary)))
    }

    # A slow machine with a full or dying disk is really a disk problem;
    # the Disk area covers that and runs alongside this one for slow complaints.

    Write-MechLog ("Performance diagnostics finished with {0} finding(s)" -f $f.Count)
    return ,$f
}
