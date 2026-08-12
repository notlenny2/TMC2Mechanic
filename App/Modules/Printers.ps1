# TMC2 Mechanic - Printer diagnostics (read-only, plus live pings to printers).
# Covers: spooler health and crashes, installed printers and their status,
# stuck jobs, network printer reachability, and PrintService log errors.

function Invoke-PrinterDiag {
    param([int]$LookbackDays = 7)
    $f = New-Object System.Collections.Generic.List[object]
    $area = 'Printers'
    $since = Get-LookbackStart $LookbackDays
    Write-MechLog "Printer diagnostics started"

    # --- Spooler service ---
    Add-Looked 'Print Spooler service status and crash history'
    $spooler = Get-ServiceInfo -Name 'Spooler'
    if ($null -eq $spooler) {
        $f.Add((New-Finding -Area $area -Severity Warning -Title 'Could not read Print Spooler service status'))
    } elseif ($spooler.State -ne 'Running') {
        $f.Add((New-Finding -Area $area -Severity Problem -Title 'Print Spooler service is NOT running' -Detail ("State: {0}, start mode: {1}. Nothing prints while the spooler is down." -f $spooler.State, $spooler.StartMode)))
    } else {
        $f.Add((New-Finding -Area $area -Severity OK -Title 'Print Spooler service is running'))
    }
    $scmEvents = Get-RecentEvents -Max 40 -Filter @{ LogName = 'System'; ProviderName = 'Service Control Manager'; Id = @(7031, 7034); StartTime = $since }
    $spoolerCrashes = @($scmEvents | Where-Object { $_.Message -match '(?i)spooler' })
    if ($spoolerCrashes.Count -gt 0) {
        $f.Add((New-Finding -Area $area -Severity Problem -Title ("Print Spooler crashed {0} time(s) in the last {1} days" -f $spoolerCrashes.Count, $LookbackDays) -Detail ((Format-EventLines -Events $spoolerCrashes) + "`r`nRepeated spooler crashes are almost always a bad printer driver.")))
    }

    # --- Printers ---
    Add-Looked 'Installed printers, their status, and queued jobs (Get-Printer / Get-PrintJob)'
    $printers = @()
    try {
        $printers = @(Get-Printer -ErrorAction Stop)
    } catch {
        Write-MechLog ("Get-Printer failed: " + $_.Exception.Message)
        $f.Add((New-Finding -Area $area -Severity Warning -Title 'Could not enumerate printers' -Detail $_.Exception.Message))
    }
    $realPrinters = @($printers | Where-Object { $_.Name -notmatch 'Microsoft Print to PDF|Microsoft XPS|OneNote|Fax' })
    if ($printers.Count -gt 0 -and $realPrinters.Count -eq 0) {
        $f.Add((New-Finding -Area $area -Severity Warning -Title 'No physical printers are installed' -Detail 'Only virtual printers (PDF/XPS/OneNote) exist on this machine.'))
    }
    foreach ($p in $realPrinters) {
        $status = "$($p.PrinterStatus)"
        $jobCount = 0
        $oldestJob = $null
        try {
            $jobs = @(Get-PrintJob -PrinterName $p.Name -ErrorAction Stop)
            $jobCount = $jobs.Count
            if ($jobCount -gt 0) { $oldestJob = ($jobs | Sort-Object SubmittedTime | Select-Object -First 1).SubmittedTime }
        } catch { }
        $detailParts = @("Driver: $($p.DriverName)", "Port: $($p.PortName)", "Status: $status", "Jobs queued: $jobCount")
        if ($p.WorkOffline -or $status -match 'Offline') {
            $f.Add((New-Finding -Area $area -Severity Problem -Title ("Printer '{0}' shows OFFLINE" -f $p.Name) -Detail (($detailParts -join "`r`n") + "`r`nWindows has marked it offline. Either it is unreachable or 'Use Printer Offline' got toggled.")))
        } elseif ($status -match 'Error|PaperProblem|TonerLow|DoorOpen|PaperJam|PaperOut') {
            $f.Add((New-Finding -Area $area -Severity Problem -Title ("Printer '{0}' reports a hardware problem: {1}" -f $p.Name, $status) -Detail ($detailParts -join "`r`n")))
        } elseif ($jobCount -ge 3) {
            $f.Add((New-Finding -Area $area -Severity Warning -Title ("Printer '{0}' has {1} jobs stuck in the queue" -f $p.Name, $jobCount) -Detail (($detailParts -join "`r`n") + "`r`nOldest job submitted: $oldestJob")))
        } else {
            $f.Add((New-Finding -Area $area -Severity OK -Title ("Printer '{0}' looks healthy" -f $p.Name) -Detail ($detailParts -join "`r`n")))
        }
    }

    # --- Actively reach out to network printers ---
    Add-Looked 'Live ping of network printer addresses (up to 6 printer ports)'
    $ports = @()
    try { $ports = @(Get-PrinterPort -ErrorAction Stop | Where-Object { $_.PrinterHostAddress }) } catch { Write-MechLog ("Get-PrinterPort failed: " + $_.Exception.Message) }
    $tested = 0
    foreach ($port in $ports) {
        if ($tested -ge 6) { break }
        $tested++
        $addr = $port.PrinterHostAddress
        $alive = $false
        try { $alive = Test-Connection -ComputerName $addr -Count 2 -Quiet -ErrorAction Stop } catch { $alive = $false }
        $usedBy = @($realPrinters | Where-Object { $_.PortName -eq $port.Name } | ForEach-Object { $_.Name }) -join ', '
        if ($alive) {
            $f.Add((New-Finding -Area $area -Severity OK -Title ("Network printer at {0} answers on the network" -f $addr) -Detail "Port: $($port.Name)  Used by: $usedBy"))
        } else {
            $f.Add((New-Finding -Area $area -Severity Problem -Title ("Network printer at {0} is NOT answering" -f $addr) -Detail ("Port: {0}  Used by: {1}`r`nThe printer itself is off, asleep, unplugged from the network, or got a new IP address (DHCP drift is the classic cause)." -f $port.Name, $usedBy)))
        }
    }

    # --- PrintService admin log ---
    Add-Looked 'PrintService Admin event log (driver and connection errors); messages truncated'
    $printEvents = Get-RecentEvents -Max 30 -Filter @{ LogName = 'Microsoft-Windows-PrintService/Admin'; Level = @(1,2,3); StartTime = $since }
    if ($printEvents.Count -gt 0) {
        $f.Add((New-Finding -Area $area -Severity Warning -Title ("{0} print system error(s) in the last {1} days" -f $printEvents.Count, $LookbackDays) -Detail (Format-EventLines -Events $printEvents -MaxChars 200)))
    }

    Write-MechLog ("Printer diagnostics finished with {0} finding(s)" -f $f.Count)
    return ,$f
}
