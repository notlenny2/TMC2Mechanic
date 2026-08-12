# TMC2 Mechanic - Disk health and space diagnostics (read-only).
# Covers: free space on all fixed drives, SMART/reliability status, and the
# disk error families in the System log that predict dying drives.

function Invoke-DiskDiag {
    param([int]$LookbackDays = 30)
    $f = New-Object System.Collections.Generic.List[object]
    $area = 'Disk'
    $since = Get-LookbackStart $LookbackDays
    Write-MechLog "Disk diagnostics started"

    # --- Space on all fixed drives ---
    Add-Looked 'Free space on all fixed drives (WMI Win32_LogicalDisk)'
    try {
        $disks = @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType=3' -ErrorAction Stop)
        foreach ($d in $disks) {
            if (-not $d.Size) { continue }
            $freeGB = [math]::Round($d.FreeSpace / 1GB, 1)
            $totalGB = [math]::Round($d.Size / 1GB, 1)
            $freePct = [math]::Round(($d.FreeSpace / $d.Size) * 100)
            $detail = "{0} {1} GB free of {2} GB ({3}%)" -f $d.DeviceID, $freeGB, $totalGB, $freePct
            if ($freeGB -lt 5 -or $freePct -lt 5) {
                $f.Add((New-Finding -Area $area -Severity Problem -Title ("Drive {0} is critically full" -f $d.DeviceID) -Detail ($detail + "`r`nWindows gets slow and unstable under ~10% free. Updates and temp files will start failing.")))
            } elseif ($freeGB -lt 20 -or $freePct -lt 12) {
                $f.Add((New-Finding -Area $area -Severity Warning -Title ("Drive {0} is getting full" -f $d.DeviceID) -Detail $detail))
            } else {
                $f.Add((New-Finding -Area $area -Severity OK -Title ("Drive {0} has healthy free space" -f $d.DeviceID) -Detail $detail))
            }
        }
    } catch { Write-MechLog ("Logical disk query failed: " + $_.Exception.Message) }

    # --- Physical health ---
    Add-Looked 'Physical disk health status (Get-PhysicalDisk / Win32_DiskDrive SMART flag)'
    $healthRead = $false
    try {
        $pds = @(Get-PhysicalDisk -ErrorAction Stop)
        foreach ($pd in $pds) {
            $healthRead = $true
            $label = "{0} ({1}, {2} GB)" -f $pd.FriendlyName, $pd.MediaType, [math]::Round($pd.Size / 1GB)
            if ($pd.HealthStatus -eq 'Healthy') {
                $f.Add((New-Finding -Area $area -Severity OK -Title ("Disk reports healthy: {0}" -f $label)))
            } else {
                $f.Add((New-Finding -Area $area -Severity Problem -Title ("Disk health is '{0}': {1}" -f $pd.HealthStatus, $label) -Detail 'Anything other than Healthy from the storage stack deserves an immediate backup and replacement plan.'))
            }
        }
    } catch { Write-MechLog ("Get-PhysicalDisk failed: " + $_.Exception.Message) }
    if (-not $healthRead) {
        try {
            $drives = @(Get-CimInstance -ClassName Win32_DiskDrive -ErrorAction Stop)
            foreach ($dd in $drives) {
                if ($dd.Status -ne 'OK') {
                    $f.Add((New-Finding -Area $area -Severity Problem -Title ("Drive '{0}' reports status {1}" -f $dd.Model, $dd.Status)))
                } else {
                    $f.Add((New-Finding -Area $area -Severity OK -Title ("Drive reports OK: {0}" -f $dd.Model)))
                }
            }
        } catch { Write-MechLog ("Win32_DiskDrive failed: " + $_.Exception.Message) }
    }
    if (Test-MechIsAdmin) {
        try {
            $counters = @(Get-PhysicalDisk -ErrorAction Stop | Get-StorageReliabilityCounter -ErrorAction Stop)
            foreach ($c in $counters) {
                if ($c.ReadErrorsUncorrected -gt 0 -or $c.WriteErrorsUncorrected -gt 0) {
                    $f.Add((New-Finding -Area $area -Severity Problem -Title 'Disk has UNCORRECTED read/write errors' -Detail ("Uncorrected read errors: {0}, write errors: {1}. This drive is failing." -f $c.ReadErrorsUncorrected, $c.WriteErrorsUncorrected)))
                }
                if ($null -ne $c.Wear -and $c.Wear -ge 80) {
                    $f.Add((New-Finding -Area $area -Severity Warning -Title ("SSD wear level is {0}%" -f $c.Wear) -Detail 'The drive is approaching its rated write endurance.'))
                }
            }
        } catch { Write-MechLog ("Reliability counters failed: " + $_.Exception.Message) }
    }

    # --- Disk error events ---
    Add-Looked 'System event log: disk, storage driver, and NTFS error families'
    $diskErrors = Get-RecentEvents -Max 40 -Filter @{ LogName = 'System'; ProviderName = @('disk','Disk'); Id = @(7, 51, 52, 153); StartTime = $since }
    if ($diskErrors.Count -gt 0) {
        $f.Add((New-Finding -Area $area -Severity Problem -Title ("{0} low-level disk error(s) in the last {1} days" -f $diskErrors.Count, $LookbackDays) -Detail ((Format-EventLines -Events $diskErrors) + "`r`nEvents 7/51/52/153 are bad blocks and failed transfers - hardware trouble, not software.")))
    }
    $storTimeouts = Get-RecentEvents -Max 25 -Filter @{ LogName = 'System'; ProviderName = @('stornvme','storahci','iaStorA','iaStorAC'); Id = @(129); StartTime = $since }
    if ($storTimeouts.Count -ge 3) {
        $f.Add((New-Finding -Area $area -Severity Problem -Title ("Storage controller reset {0} time(s) (Event 129)" -f $storTimeouts.Count) -Detail 'Event 129 = the disk stopped responding and was reset. Causes system-wide freezes. Failing drive, bad cable, or aggressive NVMe power saving.'))
    }
    $ntfsErrors = Get-RecentEvents -Max 25 -Filter @{ LogName = 'System'; ProviderName = 'Ntfs'; Id = @(55, 98, 130, 140); Level = @(1,2,3); StartTime = $since }
    if ($ntfsErrors.Count -gt 0) {
        $f.Add((New-Finding -Area $area -Severity Problem -Title ("{0} file system corruption event(s) (NTFS)" -f $ntfsErrors.Count) -Detail ((Format-EventLines -Events $ntfsErrors) + "`r`nNext step for the tech: chkdsk /scan, and treat repeated corruption as a dying-disk symptom.")))
    }

    Write-MechLog ("Disk diagnostics finished with {0} finding(s)" -f $f.Count)
    return ,$f
}
