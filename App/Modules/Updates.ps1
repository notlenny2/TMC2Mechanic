# TMC2 Mechanic - Windows Update diagnostics (read-only).
# Covers: update services, last success, failure events with error decoding,
# RMM/policy-applied update settings (so a deferred update is not chased as
# "broken"), component store corruption markers, pending reboots, disk space.

$script:WuErrorMap = @{
    '0x80070002' = 'A file the update needed was not found. Usually a corrupt update cache (SoftwareDistribution).'
    '0x8007000E' = 'Out of memory during the update.'
    '0x80070020' = 'A file was locked by another process (commonly antivirus).'
    '0x80070422' = 'The Windows Update service is disabled.'
    '0x800705B4' = 'Timeout. The update service hung or a scan took too long.'
    '0x80072EE2' = 'Network timeout reaching the update servers. Firewall, proxy, or content filter in the way.'
    '0x80072F8F' = 'Secure connection failed. Almost always a wrong clock/date or broken root certificates.'
    '0x8024402C' = 'Could not resolve or reach the update endpoint. Proxy or DNS problem.'
    '0x80244022' = 'The update service endpoint returned 503. Proxy or upstream server issue.'
    '0x80240034' = 'The update failed to download.'
    '0x8024001E' = 'The update operation was cancelled or the service shut down mid-flight.'
    '0x80073712' = 'The component store (WinSxS) is corrupt. DISM /RestoreHealth territory.'
    '0x800F081F' = 'Missing source files while applying the update. DISM with a source, or an in-place repair.'
    '0x800F0922' = 'Update could not commit. Often a too-small or damaged System Reserved/EFI partition.'
    '0xC1900101' = 'A driver crashed during a feature update. Update or remove third-party drivers, especially storage and AV.'
}

function Invoke-UpdatesDiag {
    param([int]$LookbackDays = 30)
    $f = New-Object System.Collections.Generic.List[object]
    $area = 'Windows Update'
    $since = Get-LookbackStart $LookbackDays
    Write-MechLog "Windows Update diagnostics started"

    # --- Services ---
    Add-Looked 'Update-related services (wuauserv, BITS, cryptsvc, DoSvc, TrustedInstaller)'
    $required = @(
        @{ Name = 'wuauserv'; Friendly = 'Windows Update' },
        @{ Name = 'bits'; Friendly = 'Background Intelligent Transfer (downloads)' },
        @{ Name = 'cryptsvc'; Friendly = 'Cryptographic Services (verifies updates)' },
        @{ Name = 'TrustedInstaller'; Friendly = 'Windows Modules Installer (applies updates)' }
    )
    foreach ($svc in $required) {
        $info = Get-ServiceInfo -Name $svc.Name
        if ($null -eq $info) { continue }
        if ($info.StartMode -eq 'Disabled') {
            $f.Add((New-Finding -Area $area -Severity Problem -Title ("{0} service is DISABLED" -f $svc.Friendly) -Detail ("Service '{0}' is disabled. Updates cannot work. Sometimes done by 'optimizer' tools or malware." -f $svc.Name)))
        }
    }

    # --- Last successful update + recent hotfixes ---
    Add-Looked 'Update history (COM update agent results + installed hotfix list)'
    try {
        $au = New-Object -ComObject 'Microsoft.Update.AutoUpdate'
        $lastSuccess = $au.Results.LastInstallationSuccessDate
        if ($lastSuccess) {
            $daysAgo = [int]((Get-Date).ToUniversalTime() - $lastSuccess).TotalDays
            if ($daysAgo -gt 45) {
                $f.Add((New-Finding -Area $area -Severity Problem -Title ("No successful update install in {0} days" -f $daysAgo) -Detail ("Last success (UTC): {0}. A healthy Windows 11 machine installs something at least monthly." -f $lastSuccess)))
            } else {
                $f.Add((New-Finding -Area $area -Severity OK -Title ("Updates last installed successfully {0} day(s) ago" -f $daysAgo) -Detail ("Last success (UTC): {0}" -f $lastSuccess)))
            }
        }
    } catch {
        Write-MechLog ("Update COM agent query failed: " + $_.Exception.Message)
    }
    try {
        $hotfixes = @(Get-HotFix -ErrorAction Stop | Where-Object { $_.InstalledOn } | Sort-Object InstalledOn -Descending | Select-Object -First 5)
        if ($hotfixes.Count -gt 0) {
            $list = ($hotfixes | ForEach-Object { "{0}  {1}  {2}" -f $_.HotFixID, $_.Description, $_.InstalledOn.ToShortDateString() }) -join "`r`n"
            $f.Add((New-Finding -Area $area -Severity Info -Title 'Most recent installed updates' -Detail $list))
        }
    } catch { Write-MechLog ("Get-HotFix failed: " + $_.Exception.Message) }

    # --- Failure events with decode ---
    Add-Looked 'System event log: WindowsUpdateClient failures'
    $wuEvents = Get-RecentEvents -Max 40 -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WindowsUpdateClient'; Level = @(1,2,3); StartTime = $since }
    $wuFailures = @($wuEvents) + @(Get-RecentEvents -Max 20 -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WindowsUpdateClient'; Id = @(20); StartTime = $since })
    $wuFailures = @($wuFailures | Sort-Object RecordId -Unique)
    if ($wuFailures.Count -gt 0) {
        $decoded = ''
        $codesSeen = @{}
        foreach ($e in $wuFailures) {
            foreach ($m in ([regex]::Matches($e.Message, '0x[0-9A-Fa-f]{8}'))) {
                $code = $m.Value.ToUpper().Replace('0X','0x')
                if (-not $codesSeen.ContainsKey($code)) {
                    $codesSeen[$code] = $true
                    if ($script:WuErrorMap.ContainsKey($code)) { $decoded += ("{0}: {1}`r`n" -f $code, $script:WuErrorMap[$code]) }
                    else { $decoded += ("{0}: (not in the built-in decode list)`r`n" -f $code) }
                }
            }
        }
        $f.Add((New-Finding -Area $area -Severity Problem -Title ("{0} Windows Update failure event(s) in the last {1} days" -f $wuFailures.Count, $LookbackDays) -Detail ($decoded + (Format-EventLines -Events $wuFailures))))
    } else {
        $f.Add((New-Finding -Area $area -Severity OK -Title 'No Windows Update failure events in the reviewed window'))
    }

    # --- Policy / RMM-managed settings ---
    Add-Looked 'Update policy registry keys (RMM- or GPO-managed deferrals and target versions)'
    try {
        $polPath = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
        if (Test-Path $polPath) {
            $pol = Get-ItemProperty -Path $polPath -ErrorAction Stop
            $notes = @()
            if ($pol.PSObject.Properties['DeferQualityUpdatesPeriodInDays'] -and $pol.DeferQualityUpdatesPeriodInDays -gt 0) { $notes += ("Quality updates deferred {0} days" -f $pol.DeferQualityUpdatesPeriodInDays) }
            if ($pol.PSObject.Properties['DeferFeatureUpdatesPeriodInDays'] -and $pol.DeferFeatureUpdatesPeriodInDays -gt 0) { $notes += ("Feature updates deferred {0} days" -f $pol.DeferFeatureUpdatesPeriodInDays) }
            if ($pol.PSObject.Properties['TargetReleaseVersionInfo'] -and $pol.TargetReleaseVersionInfo) { $notes += ("Pinned to release {0}" -f $pol.TargetReleaseVersionInfo) }
            if ($pol.PSObject.Properties['WUServer'] -and $pol.WUServer) { $notes += ("Custom update server: {0}" -f $pol.WUServer) }
            if ($pol.PSObject.Properties['NoAutoUpdate'] -and $pol.NoAutoUpdate -eq 1) { $notes += 'Automatic updates are turned OFF by policy' }
            if ($notes.Count -gt 0) {
                $f.Add((New-Finding -Area $area -Severity Info -Title 'Update behavior is managed by policy (likely the RMM)' -Detail (($notes -join "`r`n") + "`r`nIf the complaint is 'updates are not installing', it may be deliberate deferral, not a fault.")))
            }
        }
    } catch { Write-MechLog ("Update policy read failed: " + $_.Exception.Message) }

    # --- Component store corruption markers ---
    Add-Looked 'Tail of CBS.log scanned for corruption markers (read-only)'
    try {
        $cbs = Join-Path $env:windir 'Logs\CBS\CBS.log'
        if (Test-Path $cbs) {
            $tail = Get-Content -Path $cbs -Tail 400 -ErrorAction Stop
            $corrupt = @($tail | Where-Object { $_ -match 'corrupt|Cannot repair|Failed to repair' })
            if ($corrupt.Count -gt 0) {
                $sample = ($corrupt | Select-Object -First 6) -join "`r`n"
                $f.Add((New-Finding -Area $area -Severity Problem -Title 'Windows servicing log shows corruption markers' -Detail ($sample + "`r`nNext step for the tech: sfc /scannow and DISM /Online /Cleanup-Image /RestoreHealth.")))
            }
        }
    } catch { Write-MechLog ("CBS.log read failed: " + $_.Exception.Message) }

    # --- Pending reboot + disk ---
    $rebootReasons = Test-PendingReboot
    if ($rebootReasons.Count -gt 0) {
        $f.Add((New-Finding -Area $area -Severity Warning -Title 'A reboot is pending' -Detail (($rebootReasons -join "`r`n") + "`r`nUpdates frequently refuse to proceed until the machine restarts.")))
    }
    Add-DiskSpaceFindings -Findings $f -Area $area

    Write-MechLog ("Windows Update diagnostics finished with {0} finding(s)" -f $f.Count)
    return ,$f
}
