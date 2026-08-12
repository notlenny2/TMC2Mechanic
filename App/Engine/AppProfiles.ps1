# TMC2 Mechanic - Application specialist knowledge.
# One profile per business app TJ's clients live in. Each profile knows the
# app's process names, services, and known error signatures, and contributes
# timestamped error events to the correlation timeline.

$Global:MechAppProfiles = @(
    @{
        Key = 'quickbooks'; Name = 'QuickBooks'
        Keywords = @('quickbooks','quick books','qb','qbw')
        Processes = 'QBW32|QBW\.exe|qbupdate|QBDBMgr|QBCFMonitor'
        ServicePattern = '^QuickBooksDB|^QBCFMonitorService'
        KnownIssues = @(
            @{ Pattern = 'H202|H505'; Meaning = 'Multi-user hosting error: this machine cannot reach the QuickBooks database server. Network path or the server''s database service is the problem.' },
            @{ Pattern = 'H101|H303'; Meaning = 'Hosting misconfiguration: a workstation thinks it is the server.' },
            @{ Pattern = '6000,\s*-?\d+|-6177|-6189|-6190|-6073' ; Meaning = 'Company file access error: file locked, path unreachable, or hosting conflict.' },
            @{ Pattern = 'QBWC|Web Connector'; Meaning = 'QuickBooks Web Connector trouble (third-party sync).' }
        )
        Notes = 'Losing connection to QuickBooks usually correlates with the SERVER machine sleeping, the network dropping, or the QuickBooksDB service stopping. The timeline correlation below is the key evidence.'
    },
    @{
        Key = 'onedrive'; Name = 'OneDrive'
        Keywords = @('onedrive','one drive','sync','synching','syncing')
        Processes = 'OneDrive\.exe|FileCoAuth|FileSyncHelper'
        ServicePattern = $null
        KnownIssues = @(
            @{ Pattern = '0x8004de40|0x8004de44'; Meaning = 'OneDrive cannot reach the cloud: network, proxy, or TLS problem.' },
            @{ Pattern = '0x8004da9a|0x80070005'; Meaning = 'Permission problem on local OneDrive folders.' },
            @{ Pattern = '0x8007016a'; Meaning = 'Files On-Demand / cloud provider not running. Classic after a bad update; restart OneDrive or re-link.' }
        )
        Notes = 'OneDrive symptoms cluster: check crash history, then network drops, then whether the machine sleeps mid-sync.'
    },
    @{
        Key = 'outlook'; Name = 'Outlook'
        Keywords = @('outlook','email','e-mail','mailbox','mail')
        Processes = 'OUTLOOK\.EXE'
        ServicePattern = $null
        KnownIssues = @(
            @{ Pattern = '0x8004010F'; Meaning = 'Outlook data file (OST/PST) cannot be accessed: profile corruption or a moved data file.' },
            @{ Pattern = '0x800CCC0E|0x800CCC0F'; Meaning = 'Connection to the mail server dropped: network, firewall, or antivirus mail scanning.' },
            @{ Pattern = 'hang|not responding'; Meaning = 'Outlook hangs: oversized OST, bad add-in, or antivirus integration are the usual causes.' }
        )
        Notes = 'For repeated Outlook crashes, suspect add-ins first (start once in safe mode), then OST size/corruption.'
    },
    @{
        Key = 'chrome'; Name = 'Chrome'
        Keywords = @('chrome','google chrome')
        Processes = 'chrome\.exe'
        ServicePattern = $null
        KnownIssues = @(
            @{ Pattern = 'STATUS_ACCESS_VIOLATION|STATUS_BREAKPOINT'; Meaning = 'Chrome renderer crashes: often a bad extension, GPU driver, or shortage of RAM.' }
        )
        Notes = 'Frequent Chrome crashes on many profiles = look at RAM and GPU driver. On one profile = extensions or profile corruption.'
    },
    @{
        Key = 'edge'; Name = 'Edge'
        Keywords = @('edge','microsoft edge')
        Processes = 'msedge\.exe'
        ServicePattern = $null
        KnownIssues = @()
        Notes = 'Edge shares the Chrome engine; the same crash logic applies. Also check Windows Update health since Edge updates ride alongside.'
    },
    @{
        Key = 'firefox'; Name = 'Firefox'
        Keywords = @('firefox','mozilla')
        Processes = 'firefox\.exe'
        ServicePattern = $null
        KnownIssues = @()
        Notes = 'Firefox crash loops usually mean a corrupt profile or a bad graphics driver interaction.'
    },
    @{
        Key = 'adobereader'; Name = 'Adobe Reader'
        Keywords = @('adobe','acrobat','reader','pdf')
        Processes = 'AcroRd32\.exe|Acrobat\.exe|AcroCEF'
        ServicePattern = $null
        KnownIssues = @(
            @{ Pattern = 'AcroCEF'; Meaning = 'Crashes in AcroCEF are Adobe''s embedded browser component: usually fixed by an Adobe update or disabling Protected Mode.' }
        )
        Notes = 'PDF problems split into: Reader crashing (this profile), and print-to-PDF or printing problems (Printers area).'
    }
)

function Get-DetectedApps {
    # Returns the profiles whose keywords appear in the complaint text.
    param([string]$Complaint)
    $hits = @()
    if ([string]::IsNullOrWhiteSpace($Complaint)) { return $hits }
    foreach ($profile in $Global:MechAppProfiles) {
        foreach ($kw in $profile.Keywords) {
            if ($Complaint -match ('(?i)\b' + [regex]::Escape($kw) + '\b')) { $hits += $profile; break }
        }
    }
    return ,$hits
}

function Invoke-AppInvestigation {
    # Digs into one app: crash/hang history, services, known error signatures.
    # Returns @{ Findings = [...]; Timeline = [...] } - timeline events feed
    # the correlation engine.
    param(
        [Parameter(Mandatory)]$Profile,
        [int]$LookbackDays = 7
    )
    $f = New-Object System.Collections.Generic.List[object]
    $timeline = New-Object System.Collections.Generic.List[object]
    $area = $Profile.Name
    $since = Get-LookbackStart $LookbackDays
    Write-MechLog ("App investigation started: {0}" -f $Profile.Name)

    Add-Looked ("Application event log entries mentioning {0} processes" -f $Profile.Name)

    # Crash / hang / error events that mention this app's processes
    $appEvents = Get-RecentEvents -Max 120 -Filter @{ LogName = 'Application'; Level = @(1,2,3); StartTime = $since }
    $mine = @($appEvents | Where-Object { $_.Message -match $Profile.Processes -or ($_.ProviderName -and $_.ProviderName -match $Profile.Processes) })
    foreach ($e in $mine) {
        $kind = 'AppError'
        if ($e.ProviderName -eq 'Application Hang') { $kind = 'Hang' }
        elseif ($e.ProviderName -eq 'Application Error') { $kind = 'Crash' }
        [void]$timeline.Add((New-TimelineEvent -Time $e.TimeCreated -Kind $kind -Label ("{0} {1} (Event {2})" -f $Profile.Name, $kind.ToLower(), $e.Id) -Source $e.ProviderName))
    }
    if ($mine.Count -ge 3) {
        $f.Add((New-Finding -Area $area -Severity Problem -Title ("{0} logged {1} error/crash event(s) in the last {2} days" -f $Profile.Name, $mine.Count, $LookbackDays) -Detail (Format-EventLines -Events $mine -MaxLines 12)))
    } elseif ($mine.Count -gt 0) {
        $f.Add((New-Finding -Area $area -Severity Warning -Title ("{0} logged {1} error event(s)" -f $Profile.Name, $mine.Count) -Detail (Format-EventLines -Events $mine)))
    } else {
        $f.Add((New-Finding -Area $area -Severity Info -Title ("No {0} errors found in the Application log for this window" -f $Profile.Name) -Detail 'If the user still reports trouble, the failure may be on the far end (server/cloud side) or not logged locally.'))
    }

    # Known error signatures
    foreach ($issue in $Profile.KnownIssues) {
        $matched = @($mine | Where-Object { $_.Message -match $issue.Pattern })
        if ($matched.Count -gt 0) {
            $f.Add((New-Finding -Area $area -Severity Problem -Title ("{0}: known error signature matched ({1} hit(s))" -f $Profile.Name, $matched.Count) -Detail ($issue.Meaning + "`r`n`r`n" + (Format-EventLines -Events $matched -MaxLines 5))))
        }
    }

    # Related services
    if ($Profile.ServicePattern) {
        Add-Looked ("{0} related services" -f $Profile.Name)
        try {
            $svcs = @(Get-CimInstance -ClassName Win32_Service -ErrorAction Stop | Where-Object { $_.Name -match $Profile.ServicePattern })
            foreach ($s in $svcs) {
                if ($s.State -ne 'Running') {
                    $f.Add((New-Finding -Area $area -Severity Problem -Title ("Service '{0}' is {1}" -f $s.Name, $s.State) -Detail ("Start mode: {0}. For QuickBooks multi-user, a stopped database service on the host explains every workstation losing connection." -f $s.StartMode)))
                } else {
                    $f.Add((New-Finding -Area $area -Severity OK -Title ("Service '{0}' is running" -f $s.Name)))
                }
            }
        } catch { Write-MechLog ("Service scan for {0} failed: {1}" -f $Profile.Name, $_.Exception.Message) }
    }

    # Is it installed / running right now?
    try {
        $procPattern = ($Profile.Processes -replace '\\\.exe','') -replace '\\\.EXE',''
        $running = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match $procPattern })
        if ($running.Count -gt 0) {
            $f.Add((New-Finding -Area $area -Severity Info -Title ("{0} is running right now ({1} process(es))" -f $Profile.Name, $running.Count)))
        }
    } catch { }

    if ($Profile.Notes) {
        $f.Add((New-Finding -Area $area -Severity Info -Title ("Specialist note: {0}" -f $Profile.Name) -Detail $Profile.Notes))
    }

    Write-MechLog ("App investigation finished: {0} ({1} finding(s), {2} timeline event(s))" -f $Profile.Name, $f.Count, $timeline.Count)
    return @{ Findings = $f; Timeline = $timeline }
}

function Get-SystemTimeline {
    # Builds the machine's "what happened when" backbone: sleep, wake, network
    # drops, service stops, crashes. App errors get correlated against this.
    param([int]$LookbackDays = 7)
    $t = New-Object System.Collections.Generic.List[object]
    $since = Get-LookbackStart $LookbackDays
    Add-Looked 'System event log: sleep/wake, network connect/disconnect, and shutdown history (for the timeline)'

    foreach ($e in (Get-RecentEvents -Max 100 -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = @(42); StartTime = $since })) {
        [void]$t.Add((New-TimelineEvent -Time $e.TimeCreated -Kind 'Sleep' -Label 'Machine went to sleep' -Source 'Kernel-Power'))
    }
    foreach ($e in (Get-RecentEvents -Max 100 -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Power-Troubleshooter'; Id = @(1); StartTime = $since })) {
        [void]$t.Add((New-TimelineEvent -Time $e.TimeCreated -Kind 'Wake' -Label 'Machine woke from sleep' -Source 'Power-Troubleshooter'))
    }
    foreach ($e in (Get-RecentEvents -Max 100 -Filter @{ LogName = 'Microsoft-Windows-NetworkProfile/Operational'; Id = @(10001); StartTime = $since })) {
        [void]$t.Add((New-TimelineEvent -Time $e.TimeCreated -Kind 'NetDown' -Label 'Network disconnected' -Source 'NetworkProfile'))
    }
    foreach ($e in (Get-RecentEvents -Max 100 -Filter @{ LogName = 'Microsoft-Windows-NetworkProfile/Operational'; Id = @(10000); StartTime = $since })) {
        [void]$t.Add((New-TimelineEvent -Time $e.TimeCreated -Kind 'NetUp' -Label 'Network connected' -Source 'NetworkProfile'))
    }
    foreach ($e in (Get-RecentEvents -Max 60 -Filter @{ LogName = 'Microsoft-Windows-WLAN-AutoConfig/Operational'; Id = @(8003); StartTime = $since })) {
        [void]$t.Add((New-TimelineEvent -Time $e.TimeCreated -Kind 'WifiDrop' -Label 'Wi-Fi disconnected' -Source 'WLAN-AutoConfig'))
    }
    foreach ($e in (Get-RecentEvents -Max 40 -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-DNS-Client'; Level = @(1,2,3); StartTime = $since })) {
        [void]$t.Add((New-TimelineEvent -Time $e.TimeCreated -Kind 'DnsFail' -Label 'DNS lookup trouble' -Source 'DNS-Client'))
    }
    foreach ($e in (Get-RecentEvents -Max 20 -Filter @{ LogName = 'System'; ProviderName = 'EventLog'; Id = @(6008); StartTime = $since })) {
        [void]$t.Add((New-TimelineEvent -Time $e.TimeCreated -Kind 'BadShutdown' -Label 'Unexpected shutdown' -Source 'EventLog'))
    }
    foreach ($e in (Get-RecentEvents -Max 30 -Filter @{ LogName = 'System'; ProviderName = 'Service Control Manager'; Id = @(7031,7034); StartTime = $since })) {
        [void]$t.Add((New-TimelineEvent -Time $e.TimeCreated -Kind 'ServiceCrash' -Label 'A Windows service crashed' -Source 'SCM'))
    }
    return ,$t
}

function Get-CorrelationFindings {
    # The detective step: for each app error, look for a system event shortly
    # before it (within the window). Repeated pairings become a named suspect.
    param(
        [Parameter(Mandatory)]$AppTimeline,
        [Parameter(Mandatory)]$SystemTimeline,
        [string]$AppName = 'the application',
        [int]$WindowMinutes = 10
    )
    $f = New-Object System.Collections.Generic.List[object]
    if ($AppTimeline.Count -eq 0 -or $SystemTimeline.Count -eq 0) { return ,$f }

    $pairCounts = @{}
    $examples = @{}
    foreach ($appEvt in $AppTimeline) {
        foreach ($sysEvt in $SystemTimeline) {
            $delta = ($appEvt.Time - $sysEvt.Time).TotalMinutes
            if ($delta -ge -2 -and $delta -le $WindowMinutes) {
                $key = $sysEvt.Kind
                if (-not $pairCounts.ContainsKey($key)) { $pairCounts[$key] = 0; $examples[$key] = @() }
                $pairCounts[$key]++
                if ($examples[$key].Count -lt 4) {
                    $examples[$key] += ("{0:g}: {1}  ->  {2:g}: {3}" -f $sysEvt.Time, $sysEvt.Label, $appEvt.Time, $appEvt.Label)
                }
                break
            }
        }
    }

    $kindStory = @{
        'Sleep'        = 'the machine going to sleep'
        'Wake'         = 'the machine waking from sleep'
        'NetDown'      = 'the network disconnecting'
        'WifiDrop'     = 'Wi-Fi dropping'
        'DnsFail'      = 'DNS lookup failures'
        'BadShutdown'  = 'an unexpected shutdown'
        'ServiceCrash' = 'a Windows service crashing'
    }
    foreach ($kind in ($pairCounts.Keys | Sort-Object { $pairCounts[$_] } -Descending)) {
        $count = $pairCounts[$kind]
        if ($count -lt 2) { continue }
        $story = $kind
        if ($kindStory.ContainsKey($kind)) { $story = $kindStory[$kind] }
        $f.Add((New-Finding -Area 'Correlation' -Severity Problem `
            -Title ("PATTERN: {0} errors follow {1} ({2} times)" -f $AppName, $story, $count) `
            -Detail (("On {0} occasions, a {1} error appeared within {2} minutes after {3}. That is unlikely to be coincidence.`r`n`r`nExamples:`r`n{4}" -f $count, $AppName, $WindowMinutes, $story, ($examples[$kind] -join "`r`n")))))
    }
    return ,$f
}
