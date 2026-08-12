# TMC2 Mechanic - Blue screen (BSOD) history diagnostics (read-only).
# Reads bugcheck events and lists crash dump files. Never opens dumps.

$script:BugcheckMap = @{
    '0x0000000a' = 'IRQL_NOT_LESS_OR_EQUAL - usually a bad driver, sometimes RAM.'
    '0x0000001a' = 'MEMORY_MANAGEMENT - strongly suggests failing RAM. Run a memory test.'
    '0x0000001e' = 'KMODE_EXCEPTION_NOT_HANDLED - driver fault.'
    '0x00000050' = 'PAGE_FAULT_IN_NONPAGED_AREA - bad driver, bad RAM, or corrupt NTFS.'
    '0x0000007e' = 'SYSTEM_THREAD_EXCEPTION_NOT_HANDLED - driver fault.'
    '0x0000009f' = 'DRIVER_POWER_STATE_FAILURE - a driver failed during sleep/resume. Directly related to sleep complaints.'
    '0x000000d1' = 'DRIVER_IRQL_NOT_LESS_OR_EQUAL - network or storage driver, most often.'
    '0x000000ef' = 'CRITICAL_PROCESS_DIED - a core Windows process crashed; corruption or disk trouble.'
    '0x00000133' = 'DPC_WATCHDOG_VIOLATION - classic on failing SSDs or old storage firmware/drivers.'
    '0x00000139' = 'KERNEL_SECURITY_CHECK_FAILURE - memory corruption; driver or RAM.'
    '0x0000015c' = 'Related to hardware watchdog timeouts.'
    '0x00000124' = 'WHEA_UNCORRECTABLE_ERROR - genuine hardware fault (CPU, RAM, board, or overheating).'
}

function Invoke-BlueScreenDiag {
    param([int]$LookbackDays = 30)
    $f = New-Object System.Collections.Generic.List[object]
    $area = 'Blue Screens'
    if ($LookbackDays -gt 0 -and $LookbackDays -lt 30) { $LookbackDays = 30 }  # BSODs are rare; always look at least 30 days back
    $since = Get-LookbackStart $LookbackDays
    Write-MechLog "Blue screen diagnostics started"

    # --- Bugcheck events ---
    Add-Looked 'System event log: BugCheck (Event 1001) and WHEA hardware errors'
    $bugchecks = Get-RecentEvents -Max 20 -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting'; Id = @(1001); StartTime = $since }
    if ($bugchecks.Count -eq 0) {
        $f.Add((New-Finding -Area $area -Severity OK -Title 'No blue screens recorded in the reviewed window'))
    } else {
        $decoded = ''
        $codes = @{}
        foreach ($e in $bugchecks) {
            if ($e.Message -match '(0x[0-9a-fA-F]{8})') {
                $code = $Matches[1].ToLower()
                if (-not $codes.ContainsKey($code)) {
                    $codes[$code] = $true
                    if ($script:BugcheckMap.ContainsKey($code)) { $decoded += ("{0}: {1}`r`n" -f $code, $script:BugcheckMap[$code]) }
                    else { $decoded += ("{0}: (not in the built-in decode list)`r`n" -f $code) }
                }
            }
        }
        $f.Add((New-Finding -Area $area -Severity Problem -Title ("{0} blue screen(s) in the last {1} days" -f $bugchecks.Count, $LookbackDays) -Detail ($decoded + (Format-EventLines -Events $bugchecks))))
    }
    $whea = Get-RecentEvents -Max 20 -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WHEA-Logger'; Level = @(1,2,3); StartTime = $since }
    if ($whea.Count -ge 3) {
        $f.Add((New-Finding -Area $area -Severity Problem -Title ("{0} hardware error report(s) (WHEA)" -f $whea.Count) -Detail ((Format-EventLines -Events $whea) + "`r`nWHEA errors are the hardware itself complaining: CPU, RAM, PCIe, or overheating.")))
    }

    # --- Dump files (listed, never opened) ---
    Add-Looked 'Crash dump folder listing (file names and dates only, contents never read)'
    try {
        $miniDir = Join-Path $env:windir 'Minidump'
        if (Test-Path $miniDir) {
            $dumps = @(Get-ChildItem -Path $miniDir -Filter '*.dmp' -ErrorAction Stop | Sort-Object LastWriteTime -Descending | Select-Object -First 10)
            if ($dumps.Count -gt 0) {
                $list = ($dumps | ForEach-Object { "{0}  {1}" -f $_.Name, $_.LastWriteTime }) -join "`r`n"
                $f.Add((New-Finding -Area $area -Severity Info -Title ("{0} crash dump file(s) available for deeper analysis" -f $dumps.Count) -Detail ($list + "`r`nA tech can feed these to WinDbg/BlueScreenView to name the exact driver.")))
            }
        }
    } catch { Write-MechLog ("Minidump listing failed: " + $_.Exception.Message) }

    Write-MechLog ("Blue screen diagnostics finished with {0} finding(s)" -f $f.Count)
    return ,$f
}
