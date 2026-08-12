# TMC2 Mechanic - Power management diagnostics (read-only powercfg queries + logs).
# TJ's crews mostly chase "won't sleep" and "hard to wake", so that gets the
# spotlight; unexpected shutdowns and battery health are covered too.

function Invoke-PowerDiag {
    param([int]$LookbackDays = 7)
    $f = New-Object System.Collections.Generic.List[object]
    $area = 'Power'
    $since = Get-LookbackStart $LookbackDays
    Write-MechLog "Power diagnostics started"

    # --- Active plan and supported sleep states ---
    Add-Looked 'Power plan, supported sleep states, wake sources (powercfg read-only queries)'
    $scheme = Invoke-PowerCfg -Arguments @('/getactivescheme')
    if ($scheme) {
        $f.Add((New-Finding -Area $area -Severity Info -Title 'Active power plan' -Detail $scheme))
    }
    $states = Invoke-PowerCfg -Arguments @('/a')
    if ($states) {
        if ($states -match 'Standby \(S0 Low Power Idle\)' -and $states -notmatch 'Standby \(S3\)[^\r\n]*\r?\n(?![^\r\n]*not available)') {
            $f.Add((New-Finding -Area $area -Severity Info -Title 'Machine uses Modern Standby (S0)' -Detail 'Modern Standby machines never fully sleep the old way. Wake/battery-drain complaints on these are usually driver or firmware behavior, not settings.'))
        }
        $f.Add((New-Finding -Area $area -Severity Info -Title 'Sleep states this machine supports' -Detail $states))
    }

    # --- What woke it, what keeps it awake ---
    $lastWake = Invoke-PowerCfg -Arguments @('/lastwake')
    if ($lastWake) {
        $f.Add((New-Finding -Area $area -Severity Info -Title 'Most recent wake source' -Detail $lastWake))
    }
    $wakeTimers = Invoke-PowerCfg -Arguments @('/waketimers')
    if ($wakeTimers -and $wakeTimers -notmatch 'There are no active wake timers') {
        $f.Add((New-Finding -Area $area -Severity Warning -Title 'Active wake timers exist' -Detail ($wakeTimers + "`r`nSomething is scheduled to wake this machine. Prime suspect when it wakes on its own.")))
    }
    if (Test-MechIsAdmin) {
        $requests = Invoke-PowerCfg -Arguments @('/requests')
        if ($requests) {
            $blockers = @()
            $section = ''
            foreach ($line in ($requests -split "`r?`n")) {
                if ($line -match '^(DISPLAY|SYSTEM|AWAYMODE|EXECUTION|PERFBOOST|ACTIVELOCKSCREEN):') { $section = $Matches[1]; continue }
                if ($line.Trim() -and $line.Trim() -ne 'None.' -and $section -in @('SYSTEM','AWAYMODE','EXECUTION')) {
                    $blockers += ("[{0}] {1}" -f $section, $line.Trim())
                }
            }
            if ($blockers.Count -gt 0) {
                $f.Add((New-Finding -Area $area -Severity Problem -Title 'Something is actively BLOCKING sleep right now' -Detail (($blockers -join "`r`n") + "`r`nThese are live power requests. Audio streams, remote sessions, and legacy drivers are the usual offenders.")))
            } else {
                $f.Add((New-Finding -Area $area -Severity OK -Title 'Nothing is blocking sleep at this moment' -Detail 'No live SYSTEM/AWAYMODE power requests. If sleep still fails, check the wake timers and event history above.'))
            }
        }
    } else {
        $f.Add((New-Finding -Area $area -Severity Info -Title 'Sleep-blocker check skipped (needs admin)' -Detail 'Re-run elevated to see live powercfg /requests output.'))
    }

    # --- Fast startup ---
    Add-Looked 'Fast Startup and hibernation registry settings'
    try {
        $hib = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -ErrorAction Stop
        if ($hib.PSObject.Properties['HiberbootEnabled']) {
            if ($hib.HiberbootEnabled -eq 1) {
                $f.Add((New-Finding -Area $area -Severity Info -Title 'Fast Startup is ON' -Detail 'Fast Startup causes a family of weird symptoms after "shutdown" (stale network, devices half-awake). A true Restart bypasses it.'))
            }
        }
    } catch { Write-MechLog ("Fast startup read failed: " + $_.Exception.Message) }

    # --- Event history: sleep/wake trouble and dirty shutdowns ---
    Add-Looked 'System event log: Kernel-Power, Power-Troubleshooter, unexpected shutdowns'
    $kernel41 = Get-RecentEvents -Max 20 -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = @(41); StartTime = (Get-Date).AddDays(-30) }
    if ($kernel41.Count -gt 0) {
        $f.Add((New-Finding -Area $area -Severity Problem -Title ("Machine lost power or hard-crashed {0} time(s) in 30 days (Kernel-Power 41)" -f $kernel41.Count) -Detail ((Format-EventLines -Events $kernel41) + "`r`nEvent 41 means Windows did not shut down cleanly: power loss, hard hang, or crash during sleep/resume.")))
    }
    $dirty = Get-RecentEvents -Max 15 -Filter @{ LogName = 'System'; ProviderName = 'EventLog'; Id = @(6008); StartTime = (Get-Date).AddDays(-30) }
    if ($dirty.Count -gt 0) {
        $f.Add((New-Finding -Area $area -Severity Warning -Title ("{0} unexpected shutdown(s) logged in 30 days" -f $dirty.Count) -Detail (Format-EventLines -Events $dirty)))
    }
    $wakes = Get-RecentEvents -Max 30 -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Power-Troubleshooter'; Id = @(1); StartTime = $since }
    if ($wakes.Count -gt 0) {
        $sources = @{}
        foreach ($e in $wakes) {
            if ($e.Message -match 'Wake Source:\s*(.+?)(\r|\n|$)') {
                $src = $Matches[1].Trim()
                if (-not $sources.ContainsKey($src)) { $sources[$src] = 0 }
                $sources[$src]++
            }
        }
        $srcSummary = ($sources.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object { "{0} x{1}" -f $_.Key, $_.Value }) -join "`r`n"
        $unknownWakes = 0
        if ($sources.ContainsKey('Unknown')) { $unknownWakes = $sources['Unknown'] }
        $sev = 'Info'
        if ($wakes.Count -ge 10 -or $unknownWakes -ge 5) { $sev = 'Warning' }
        $f.Add((New-Finding -Area $area -Severity $sev -Title ("Machine woke from sleep {0} time(s) in the last {1} days" -f $wakes.Count, $LookbackDays) -Detail ("Wake sources:`r`n" + $srcSummary)))
    }
    $restarts = Get-RecentEvents -Max 10 -Filter @{ LogName = 'System'; ProviderName = 'User32'; Id = @(1074); StartTime = $since }
    if ($restarts.Count -gt 0) {
        $f.Add((New-Finding -Area $area -Severity Info -Title ("Recent restarts and who requested them ({0})" -f $restarts.Count) -Detail (Format-EventLines -Events $restarts -MaxChars 220)))
    }
    $throttle = Get-RecentEvents -Max 15 -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Processor-Power'; Id = @(37); StartTime = $since }
    if ($throttle.Count -gt 0) {
        $f.Add((New-Finding -Area $area -Severity Warning -Title ("CPU was speed-limited by firmware {0} time(s)" -f $throttle.Count) -Detail 'Event 37 = the processor was throttled. On laptops this usually means heat or a failing/undersized charger.'))
    }

    # --- Battery ---
    Add-Looked 'Battery presence and status (WMI Win32_Battery)'
    try {
        $batteries = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction Stop)
        foreach ($b in $batteries) {
            $statusMap = @{ 1 = 'Discharging'; 2 = 'On AC power'; 3 = 'Fully charged'; 4 = 'Low'; 5 = 'Critical'; 6 = 'Charging'; 7 = 'Charging (high)'; 8 = 'Charging (low)'; 9 = 'Charging (critical)'; 10 = 'Undefined'; 11 = 'Partially charged' }
            $statusText = "$($b.BatteryStatus)"
            if ($statusMap.ContainsKey([int]$b.BatteryStatus)) { $statusText = $statusMap[[int]$b.BatteryStatus] }
            $detail = "Charge: {0}%  Status: {1}" -f $b.EstimatedChargeRemaining, $statusText
            if ($b.BatteryStatus -in @(4,5)) {
                $f.Add((New-Finding -Area $area -Severity Warning -Title 'Battery is critically low right now' -Detail $detail))
            } else {
                $f.Add((New-Finding -Area $area -Severity Info -Title 'Battery detected (laptop)' -Detail ($detail + "`r`nFor wear-level detail, powercfg /batteryreport can be generated on request.")))
            }
        }
    } catch { Write-MechLog ("Battery query failed: " + $_.Exception.Message) }

    Write-MechLog ("Power diagnostics finished with {0} finding(s)" -f $f.Count)
    return ,$f
}
