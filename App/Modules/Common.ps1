# TMC2 Mechanic - shared helpers used by every diagnostic module.
#
# READ-ONLY BY DESIGN. This toolkit diagnoses; it never fixes, changes, or
# deletes anything. Modules may only read: Windows event logs, service status,
# network / printer / power configuration, and Windows system log files
# (e.g. CBS.log). They must NEVER touch user documents, browser data, email,
# or anything else that could contain customer data.

function Write-MechLog {
    param([string]$Message)
    $line = "{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    if ($Global:MechLogFile) {
        try {
            Add-Content -Path $Global:MechLogFile -Value $line -ErrorAction Stop
        } catch {
            # Flash drive may be write-protected; keep the line in memory so it
            # is never silently lost, and surface it in the report footer.
            if ($Global:MechLogMemory) { [void]$Global:MechLogMemory.Add($line) }
        }
    }
}

function New-Finding {
    param(
        [Parameter(Mandatory)][string]$Area,
        [Parameter(Mandatory)][ValidateSet('Problem','Warning','OK','Info')][string]$Severity,
        [Parameter(Mandatory)][string]$Title,
        [string]$Detail = ''
    )
    [pscustomobject]@{
        Area     = $Area
        Severity = $Severity
        Title    = $Title
        Detail   = $Detail
    }
}

function Get-RecentEvents {
    # Safe wrapper around Get-WinEvent: returns an empty array instead of
    # throwing when a log/provider is missing or no events match.
    param(
        [Parameter(Mandatory)][hashtable]$Filter,
        [int]$Max = 25
    )
    try {
        return @(Get-WinEvent -FilterHashtable $Filter -MaxEvents $Max -ErrorAction Stop)
    } catch {
        if ($_.Exception.Message -notmatch 'No events were found') {
            Write-MechLog ("Event query failed ({0}): {1}" -f ($Filter.LogName -join ','), $_.Exception.Message)
        }
        return @()
    }
}

function Format-EventLines {
    # Turns events into short one-per-line summaries for a finding's detail box.
    # Messages are truncated so we report the symptom without dragging in
    # anything sensitive that might appear deep inside an event body.
    param(
        [object[]]$Events,
        [int]$MaxChars = 300,
        [int]$MaxLines = 10
    )
    $lines = @()
    foreach ($e in ($Events | Select-Object -First $MaxLines)) {
        $msg = ''
        if ($e.Message) {
            $msg = ($e.Message -replace '\s+', ' ').Trim()
            if ($msg.Length -gt $MaxChars) { $msg = $msg.Substring(0, $MaxChars) + '...' }
        }
        $lines += ("[{0}] Event {1} ({2}): {3}" -f $e.TimeCreated, $e.Id, $e.ProviderName, $msg)
    }
    return ($lines -join "`r`n")
}

function Get-ServiceInfo {
    param([Parameter(Mandatory)][string]$Name)
    try {
        $svc = Get-CimInstance -ClassName Win32_Service -Filter "Name='$Name'" -ErrorAction Stop
        if ($null -eq $svc) { return $null }
        return [pscustomobject]@{
            Name      = $svc.Name
            Display   = $svc.DisplayName
            State     = $svc.State       # Running / Stopped
            StartMode = $svc.StartMode   # Auto / Manual / Disabled
        }
    } catch {
        Write-MechLog ("Service query failed ({0}): {1}" -f $Name, $_.Exception.Message)
        return $null
    }
}

function Test-PendingReboot {
    # Returns a list of reasons the machine is waiting on a reboot (empty if none).
    $reasons = New-Object System.Collections.Generic.List[string]
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') {
        $reasons.Add('Windows servicing (CBS) has a reboot pending')
    }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') {
        $reasons.Add('Windows Update requires a reboot')
    }
    try {
        $sm = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -ErrorAction Stop
        if ($sm.PSObject.Properties['PendingFileRenameOperations'] -and $sm.PendingFileRenameOperations) {
            $reasons.Add('Files are queued to be replaced at the next reboot')
        }
    } catch {
        Write-MechLog ("Pending-reboot registry read failed: " + $_.Exception.Message)
    }
    return @($reasons)
}

function Get-SystemDriveSpace {
    # Returns free/total GB on the Windows drive, or $null if unavailable.
    try {
        $drive = $env:SystemDrive
        if (-not $drive) { $drive = 'C:' }
        $disk = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$drive'" -ErrorAction Stop
        if ($null -eq $disk) { return $null }
        return [pscustomobject]@{
            Drive   = $drive
            FreeGB  = [math]::Round($disk.FreeSpace / 1GB, 1)
            TotalGB = [math]::Round($disk.Size / 1GB, 1)
        }
    } catch {
        Write-MechLog ("Disk space query failed: " + $_.Exception.Message)
        return $null
    }
}

function Add-DiskSpaceFindings {
    # Shared by the install and update modules - both fail when the disk is full.
    param(
        [Parameter(Mandatory)]$Findings,
        [Parameter(Mandatory)][string]$Area
    )
    $space = Get-SystemDriveSpace
    if ($null -eq $space) {
        $Findings.Add((New-Finding -Area $Area -Severity Info -Title 'Could not read free disk space'))
        return
    }
    $summary = "{0} has {1} GB free of {2} GB" -f $space.Drive, $space.FreeGB, $space.TotalGB
    if ($space.FreeGB -lt 2) {
        $Findings.Add((New-Finding -Area $Area -Severity Problem -Title 'Windows drive is critically low on space' -Detail "$summary. Installs and updates will fail with almost no free space."))
    } elseif ($space.FreeGB -lt 10) {
        $Findings.Add((New-Finding -Area $Area -Severity Warning -Title 'Windows drive is low on space' -Detail "$summary. Large updates typically need 10+ GB free."))
    } else {
        $Findings.Add((New-Finding -Area $Area -Severity OK -Title 'Disk space looks fine' -Detail $summary))
    }
}

function Test-MechIsAdmin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($id)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Invoke-PowerCfg {
    # Runs powercfg with read-only query switches and returns its text output.
    param([Parameter(Mandatory)][string[]]$Arguments)
    try {
        $out = & powercfg.exe @Arguments 2>&1 | Out-String
        return $out.Trim()
    } catch {
        Write-MechLog ("powercfg {0} failed: {1}" -f ($Arguments -join ' '), $_.Exception.Message)
        return ''
    }
}

function Add-Looked {
    # Transparency ledger: every module records exactly where it read from,
    # so the tech can show the customer nothing personal was touched.
    param([Parameter(Mandatory)][string]$Description)
    if ($Global:MechLedger -and -not $Global:MechLedger.Contains($Description)) {
        [void]$Global:MechLedger.Add($Description)
    }
}

function Get-LookbackStart {
    # 0 means "all time" - we use a far past date instead of skipping StartTime
    # so every event query stays uniform.
    param([int]$Days)
    if ($Days -le 0) { return (Get-Date '2000-01-01') }
    return (Get-Date).AddDays(-1 * $Days)
}

function New-TimelineEvent {
    # Normalized event for cross-source correlation.
    # Kind examples: Sleep, Wake, NetDown, NetUp, WifiDrop, DnsFail, DhcpFail,
    # DiskError, ServiceStop, Crash, Hang, BadShutdown, AppError
    param(
        [Parameter(Mandatory)][datetime]$Time,
        [Parameter(Mandatory)][string]$Kind,
        [Parameter(Mandatory)][string]$Label,
        [string]$Source = ''
    )
    [pscustomobject]@{ Time = $Time; Kind = $Kind; Label = $Label; Source = $Source }
}

function Get-MechDataFolder {
    # Per-machine home for reports and history: C:\ProgramData\TMC2 Mechanic
    # Falls back to a folder next to the app (e.g. the flash drive) if that
    # can't be created.
    $candidates = @()
    if ($env:ProgramData) { $candidates += (Join-Path $env:ProgramData 'TMC2 Mechanic') }
    if ($Global:MechAppRoot) { $candidates += (Join-Path $Global:MechAppRoot 'TMC2 Mechanic Data') }
    $candidates += (Join-Path ([IO.Path]::GetTempPath()) 'TMC2 Mechanic')
    foreach ($c in $candidates) {
        try {
            if (-not (Test-Path $c)) { New-Item -ItemType Directory -Path $c -Force -ErrorAction Stop | Out-Null }
            foreach ($sub in @('Reports','Logs')) {
                $p = Join-Path $c $sub
                if (-not (Test-Path $p)) { New-Item -ItemType Directory -Path $p -Force -ErrorAction Stop | Out-Null }
            }
            return $c
        } catch { }
    }
    return $null
}

# --- Settings + light API-key disguise -------------------------------------
# The key is XOR-scrambled and base64'd. This is a speed bump against casual
# snooping on a lost drive, not encryption; TJ accepted the residual risk.

$script:MechXorKey = [byte[]](84,77,67,50,77,101,99,104,97,110,105,99,33,55,52,49)

function Protect-MechSecret {
    param([string]$Plain)
    if ([string]::IsNullOrEmpty($Plain)) { return '' }
    $bytes = [Text.Encoding]::UTF8.GetBytes($Plain)
    for ($i = 0; $i -lt $bytes.Length; $i++) {
        $bytes[$i] = $bytes[$i] -bxor $script:MechXorKey[$i % $script:MechXorKey.Length]
    }
    return [Convert]::ToBase64String($bytes)
}

function Unprotect-MechSecret {
    param([string]$Scrambled)
    if ([string]::IsNullOrEmpty($Scrambled)) { return '' }
    try {
        $bytes = [Convert]::FromBase64String($Scrambled)
        for ($i = 0; $i -lt $bytes.Length; $i++) {
            $bytes[$i] = $bytes[$i] -bxor $script:MechXorKey[$i % $script:MechXorKey.Length]
        }
        return [Text.Encoding]::UTF8.GetString($bytes)
    } catch {
        Write-MechLog ("Could not decode stored API key: " + $_.Exception.Message)
        return ''
    }
}

function Get-MechSettings {
    $path = Join-Path $Global:MechAppRoot 'Settings.json'
    $defaults = [pscustomobject]@{
        AnthropicApiKeyObfuscated = ''
        Model                     = 'claude-opus-5'
        DefaultLookbackDays       = 7
        MaxAiTokens               = 8000
    }
    if (-not (Test-Path $path)) { return $defaults }
    try {
        $loaded = Get-Content -Path $path -Raw -ErrorAction Stop | ConvertFrom-Json
        foreach ($p in $defaults.PSObject.Properties) {
            if (-not $loaded.PSObject.Properties[$p.Name]) {
                $loaded | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value
            }
        }
        return $loaded
    } catch {
        Write-MechLog ("Settings.json unreadable, using defaults: " + $_.Exception.Message)
        return $defaults
    }
}

function Save-MechSettings {
    param([Parameter(Mandatory)]$Settings)
    $path = Join-Path $Global:MechAppRoot 'Settings.json'
    try {
        $Settings | ConvertTo-Json -Depth 4 | Set-Content -Path $path -Encoding UTF8 -ErrorAction Stop
        return $true
    } catch {
        Write-MechLog ("Could not save settings (drive may be write-protected): " + $_.Exception.Message)
        return $false
    }
}

function Test-MechDarkMode {
    # Follows the machine's app theme. Defaults to light when unreadable.
    try {
        $v = Get-ItemProperty -Path 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop
        return ($v.AppsUseLightTheme -eq 0)
    } catch {
        return $false
    }
}
