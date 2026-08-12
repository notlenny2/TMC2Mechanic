# TMC2 Mechanic - Microsoft install / Office health diagnostics (read-only).
# Aimed squarely at Office (Click-to-Run era) as a SARA stand-in, plus the
# classic Windows Installer (MSI) failure trail for everything else.

$script:MsiErrorMap = @{
    '1603' = 'Fatal error during installation. Usual suspects: permissions on the target folder, antivirus interference, or a pending reboot.'
    '1618' = 'Another installation is already in progress. Wait for it or find the stuck msiexec.'
    '1619' = 'The installation package could not be opened (bad path or blocked download).'
    '1620' = 'The installation package is corrupt.'
    '1624' = 'Error applying transforms (customized MSI is broken).'
    '1625' = 'Installation forbidden by system policy.'
    '1638' = 'Another version of the product is already installed. Uninstall it first.'
    '1719' = 'The Windows Installer service itself could not be accessed.'
    '1720' = 'A script required by the install failed to run.'
    '1935' = 'An assembly (.NET/VC++ component) failed to install. Often fixed by repairing the VC++ runtimes or .NET.'
}

function Invoke-OfficeInstallDiag {
    param([int]$LookbackDays = 30)
    $f = New-Object System.Collections.Generic.List[object]
    $area = 'Office / Installs'
    $since = Get-LookbackStart $LookbackDays
    Write-MechLog "Office/install diagnostics started"

    # --- Office Click-to-Run presence and health ---
    Add-Looked 'Office Click-to-Run configuration (registry) and service status'
    $c2rKey = 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration'
    $officeInstalled = Test-Path $c2rKey
    if ($officeInstalled) {
        try {
            $cfg = Get-ItemProperty -Path $c2rKey -ErrorAction Stop
            $detail = "Version: {0}`r`nUpdate channel: {1}`r`nPlatform: {2}" -f $cfg.VersionToReport, $cfg.UpdateChannel, $cfg.Platform
            $f.Add((New-Finding -Area $area -Severity Info -Title 'Microsoft Office (Click-to-Run) is installed' -Detail $detail))
            if ($cfg.PSObject.Properties['UpdatesEnabled'] -and "$($cfg.UpdatesEnabled)" -eq 'False') {
                $f.Add((New-Finding -Area $area -Severity Warning -Title 'Office updates are disabled on this machine' -Detail 'Old Office builds cause install/repair loops and known-bug crashes.'))
            }
        } catch { Write-MechLog ("C2R config read failed: " + $_.Exception.Message) }
        $c2rSvc = Get-ServiceInfo -Name 'ClickToRunSvc'
        if ($c2rSvc -and $c2rSvc.State -ne 'Running') {
            $f.Add((New-Finding -Area $area -Severity Problem -Title 'Office Click-to-Run service is not running' -Detail ("State: {0}, start mode: {1}. Office cannot update or repair itself while this is down, and apps may fail to launch." -f $c2rSvc.State, $c2rSvc.StartMode)))
        }
    } else {
        $f.Add((New-Finding -Area $area -Severity Info -Title 'No Click-to-Run Office installation detected'))
    }

    # --- Office app crashes ---
    Add-Looked 'Application event log: Office app crashes and hangs (Event 1000/1002)'
    $officeExes = 'OUTLOOK|WINWORD|EXCEL|POWERPNT|MSACCESS|ONENOTE|MSTEAMS|Teams|OfficeClickToRun|OfficeC2RClient'
    $crashes = Get-RecentEvents -Max 60 -Filter @{ LogName = 'Application'; ProviderName = @('Application Error','Application Hang'); StartTime = $since }
    $officeCrashes = @($crashes | Where-Object { $_.Message -match $officeExes })
    if ($officeCrashes.Count -ge 3) {
        $f.Add((New-Finding -Area $area -Severity Problem -Title ("Office apps crashed or hung {0} time(s) in the last {1} days" -f $officeCrashes.Count, $LookbackDays) -Detail ((Format-EventLines -Events $officeCrashes) + "`r`nRepeated crashes in one app point at a bad add-in, corrupt profile (Outlook), or a broken Office build (repair candidate).")))
    } elseif ($officeCrashes.Count -gt 0) {
        $f.Add((New-Finding -Area $area -Severity Warning -Title ("{0} Office app crash/hang event(s) recorded" -f $officeCrashes.Count) -Detail (Format-EventLines -Events $officeCrashes)))
    }

    # --- Office activation / licensing ---
    Add-Looked 'Software Protection Platform (licensing) events in the Application log'
    $sppErrors = Get-RecentEvents -Max 20 -Filter @{ LogName = 'Application'; ProviderName = 'Microsoft-Windows-Security-SPP'; Level = @(1,2); StartTime = $since }
    if ($sppErrors.Count -gt 0) {
        $f.Add((New-Finding -Area $area -Severity Warning -Title ("{0} licensing/activation error(s) recorded" -f $sppErrors.Count) -Detail (Format-EventLines -Events $sppErrors)))
    }

    # --- Windows Installer (MSI) trail ---
    Add-Looked 'Application event log: Windows Installer (MsiInstaller) results'
    $msiSvc = Get-ServiceInfo -Name 'msiserver'
    if ($msiSvc -and $msiSvc.StartMode -eq 'Disabled') {
        $f.Add((New-Finding -Area $area -Severity Problem -Title 'Windows Installer service is DISABLED' -Detail 'No MSI-based software can install or uninstall until this is re-enabled.'))
    }
    $msiEvents = Get-RecentEvents -Max 60 -Filter @{ LogName = 'Application'; ProviderName = 'MsiInstaller'; StartTime = $since }
    $failures = New-Object System.Collections.Generic.List[object]
    $seenCodes = @{}
    foreach ($e in $msiEvents) {
        $isFailureId = ($e.Id -eq 11708 -or $e.Id -eq 11725)
        $code = $null
        if ($e.Message -match 'error status:\s*(\d{3,5})' -or $e.Message -match 'status:\s*(\d{3,5})\.') {
            $code = $Matches[1]
        }
        if ($isFailureId -or ($code -and $code -ne '0' -and $code -ne '1641' -and $code -ne '3010')) {
            [void]$failures.Add($e)
            if ($code -and $script:MsiErrorMap.ContainsKey($code)) { $seenCodes[$code] = $script:MsiErrorMap[$code] }
        }
    }
    if ($failures.Count -gt 0) {
        $decoded = ''
        foreach ($k in $seenCodes.Keys) { $decoded += ("Error {0}: {1}`r`n" -f $k, $seenCodes[$k]) }
        $f.Add((New-Finding -Area $area -Severity Problem -Title ("{0} failed installation(s) in the last {1} days" -f $failures.Count, $LookbackDays) -Detail ($decoded + (Format-EventLines -Events $failures))))
    } elseif ($msiEvents.Count -gt 0) {
        $f.Add((New-Finding -Area $area -Severity OK -Title 'No failed installs in the Windows Installer log' -Detail ("{0} installer event(s) reviewed." -f $msiEvents.Count)))
    }

    # --- Stuck install state ---
    Add-Looked 'Registry: in-progress installer flag and pending reboot markers'
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\InProgress') {
        $f.Add((New-Finding -Area $area -Severity Problem -Title 'An installation is flagged as still in progress' -Detail 'The InProgress registry key exists. A stuck or crashed install is blocking new ones (error 1618 territory).'))
    }
    $rebootReasons = Test-PendingReboot
    if ($rebootReasons.Count -gt 0) {
        $f.Add((New-Finding -Area $area -Severity Warning -Title 'A reboot is pending on this machine' -Detail (($rebootReasons -join "`r`n") + "`r`nPending reboots are a top cause of 1603 install failures. Restart before retrying the install.")))
    }

    Add-DiskSpaceFindings -Findings $f -Area $area

    Write-MechLog ("Office/install diagnostics finished with {0} finding(s)" -f $f.Count)
    return ,$f
}
