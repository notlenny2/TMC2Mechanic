# TMC2 Mechanic - Investigation engine.
# Routes the tech's complaint to the right specialists, runs them with live
# status updates, correlates app errors against the system timeline, forms a
# one-line verdict, and writes the report.

$Global:MechVersion = '1.0.0'

$Global:MechAreas = [ordered]@{
    Network = @{
        Name = 'Network Connectivity'; Invoker = 'Invoke-NetworkDiag'
        Keywords = @('internet','network','wifi','wi-fi','wireless','ethernet','dns','ip address','connection','connect','disconnect','offline','online','browsing','web','vpn','gateway','slow internet','file share','shared drive','mapped drive','share','domain','login','log in','server')
    }
    Printers = @{
        Name = 'Printers'; Invoker = 'Invoke-PrinterDiag'
        Keywords = @('print','printer','printing','spooler','print queue','scan to','copier','toner')
    }
    OfficeInstall = @{
        Name = 'Office / Installs'; Invoker = 'Invoke-OfficeInstallDiag'
        Keywords = @('install','installer','installation','uninstall','msi','setup','office','word','excel','powerpoint','teams','365','activation','licensed','license','1603','1618','1719','repair')
    }
    Updates = @{
        Name = 'Windows Update'; Invoker = 'Invoke-UpdatesDiag'
        Keywords = @('update','updates','updating','patch','patches','kb','upgrade','feature update','0x8024','0x8007','0x800f','servicing','windows update')
    }
    Power = @{
        Name = 'Power Management'; Invoker = 'Invoke-PowerDiag'
        Keywords = @('power','sleep','sleeps','sleeping','wake','wakes','waking','hibernate','standby','shutdown','shuts down','shut off','turns off','turn on','wont turn on','restart','reboots','battery','charger','overnight')
    }
    Performance = @{
        Name = 'Performance'; Invoker = 'Invoke-PerformanceDiag'
        Keywords = @('slow','sluggish','lag','laggy','freezes','freezing','frozen','hangs','hanging','takes forever','spinning','unresponsive','boot','startup','100%')
    }
    Disk = @{
        Name = 'Disk'; Invoker = 'Invoke-DiskDiag'
        Keywords = @('disk','drive','hard drive','ssd','storage','full','space','low space','corrupt','chkdsk','smart')
    }
    BlueScreen = @{
        Name = 'Blue Screens'; Invoker = 'Invoke-BlueScreenDiag'
        Keywords = @('blue screen','bluescreen','bsod','crash','crashes','crashed','crashing','stop code','memory management','restarted unexpectedly','rebooted itself')
    }
}

function Get-SuggestedAreas {
    # Maps complaint text to area keys, plus which words tripped each match.
    param([string]$Complaint)
    $result = @{ Areas = @(); Matched = @{} }
    if ([string]::IsNullOrWhiteSpace($Complaint)) { return $result }
    foreach ($key in $Global:MechAreas.Keys) {
        $hits = @()
        foreach ($kw in $Global:MechAreas[$key].Keywords) {
            # Leading word boundary so 'kb' can't hide inside 'quickbooks',
            # but no trailing one so 'connect' still matches 'connecting'.
            $pattern = [regex]::Escape($kw)
            if ($kw -match '^\w') { $pattern = '\b' + $pattern }
            if ($Complaint -match ('(?i)' + $pattern)) { $hits += $kw }
        }
        if ($hits.Count -gt 0) {
            $result.Areas += $key
            $result.Matched[$key] = $hits
        }
    }
    # An app mention alone (e.g. "quickbooks keeps dropping") should still pull
    # in Network + Power, the two usual accomplices, if nothing else matched.
    $apps = Get-DetectedApps -Complaint $Complaint
    if ($apps.Count -gt 0) {
        foreach ($needed in @('Network','Power')) {
            if ($result.Areas -notcontains $needed) { $result.Areas += $needed; $result.Matched[$needed] = @('(pulled in for app correlation)') }
        }
        if ($apps | Where-Object { $_.Key -in @('outlook') }) {
            if ($result.Areas -notcontains 'OfficeInstall') { $result.Areas += 'OfficeInstall'; $result.Matched['OfficeInstall'] = @('(Outlook is an Office app)') }
        }
    }
    return $result
}

function Get-SharpeningQuestion {
    # At most one optional clarifying question, per TJ's spec. Returns $null
    # when the complaint is already sharp enough.
    param([string]$Complaint, [string[]]$AreaKeys)
    if ([string]::IsNullOrWhiteSpace($Complaint)) { return $null }
    if ($AreaKeys -contains 'Printers' -and $Complaint -notmatch '(?i)\ball\b|\bone\b|\bevery\b|name') {
        return 'Is it one printer or all of them? (Add the printer name if you know it.)'
    }
    if ($AreaKeys -contains 'Network' -and $Complaint -match '(?i)internet|network|connection' -and $Complaint -notmatch '(?i)\bthis\b|\ball\b|everyone|other') {
        return 'Is it just this machine, or is the whole office affected?'
    }
    if ($AreaKeys -contains 'Performance' -and $Complaint -notmatch '(?i)always|since|when|after|boot|startup|morning') {
        return 'Is it slow all the time, or only at certain moments (startup, after sleep, in one app)?'
    }
    return $null
}

function Invoke-Investigation {
    # The main run. Callbacks keep the GUI console alive; CLI passes its own.
    param(
        [string]$Complaint = '',
        [string[]]$AreaKeys = @(),
        [int]$LookbackDays = 7,
        [scriptblock]$OnStatus = { param($m) },
        [scriptblock]$OnProgress = { param($p) }
    )
    $Global:MechLedger = New-Object System.Collections.Generic.List[string]
    $findings = New-Object System.Collections.Generic.List[object]
    $appTimelines = @{}

    $isAdmin = Test-MechIsAdmin
    & $OnStatus ("Starting investigation (admin: {0}, lookback: {1})..." -f $isAdmin, $(if ($LookbackDays -le 0) { 'all time' } else { "$LookbackDays days" }))
    Write-MechLog ("=== Investigation start === complaint: '{0}' areas: {1} lookback: {2} admin: {3}" -f $Complaint, ($AreaKeys -join ','), $LookbackDays, $isAdmin)

    $apps = Get-DetectedApps -Complaint $Complaint
    $steps = $AreaKeys.Count + $apps.Count + 2
    $done = 0

    # Area specialists
    foreach ($key in $AreaKeys) {
        $area = $Global:MechAreas[$key]
        if (-not $area) { continue }
        & $OnStatus ("Checking {0}..." -f $area.Name)
        try {
            $result = & $area.Invoker -LookbackDays $LookbackDays
            foreach ($fi in $result) { $findings.Add($fi) }
        } catch {
            Write-MechLog ("Area {0} failed: {1}" -f $key, $_.Exception.Message)
            $findings.Add((New-Finding -Area $area.Name -Severity Warning -Title ("The {0} check hit an error and could not finish" -f $area.Name) -Detail $_.Exception.Message))
        }
        $done++
        & $OnProgress ([int](($done / $steps) * 100))
    }

    # App specialists
    foreach ($app in $apps) {
        & $OnStatus ("Investigating {0} specifically..." -f $app.Name)
        try {
            $appResult = Invoke-AppInvestigation -Profile $app -LookbackDays $LookbackDays
            foreach ($fi in $appResult.Findings) { $findings.Add($fi) }
            $appTimelines[$app.Name] = $appResult.Timeline
        } catch {
            Write-MechLog ("App investigation {0} failed: {1}" -f $app.Name, $_.Exception.Message)
        }
        $done++
        & $OnProgress ([int](($done / $steps) * 100))
    }

    # Timeline + correlation
    & $OnStatus 'Building the event timeline and looking for patterns...'
    $systemTimeline = @()
    try { $systemTimeline = Get-SystemTimeline -LookbackDays $LookbackDays } catch { Write-MechLog ("System timeline failed: " + $_.Exception.Message) }
    $fullTimeline = New-Object System.Collections.Generic.List[object]
    foreach ($t in $systemTimeline) { $fullTimeline.Add($t) }
    foreach ($appName in $appTimelines.Keys) {
        foreach ($t in $appTimelines[$appName]) { $fullTimeline.Add($t) }
        try {
            $correlations = Get-CorrelationFindings -AppTimeline $appTimelines[$appName] -SystemTimeline $systemTimeline -AppName $appName
            foreach ($c in $correlations) { $findings.Add($c) }
        } catch { Write-MechLog ("Correlation for {0} failed: {1}" -f $appName, $_.Exception.Message) }
    }
    $done++
    & $OnProgress ([int](($done / $steps) * 100))

    # Fix suggestions (advice only) + verdict
    & $OnStatus 'Forming a verdict...'
    Add-FixSuggestions -Findings $findings
    $verdict = Get-Verdict -Findings $findings
    $done++
    & $OnProgress 100
    Write-MechLog ("=== Investigation done === verdict: {0}" -f $verdict.Text)

    return [pscustomobject]@{
        Complaint       = $Complaint
        AreaKeys        = $AreaKeys
        AreaNames       = @($AreaKeys | ForEach-Object { $Global:MechAreas[$_].Name })
        DetectedApps    = @($apps | ForEach-Object { $_.Name })
        LookbackDays    = $LookbackDays
        IsAdmin         = $isAdmin
        Findings        = $findings
        Timeline        = $fullTimeline
        Ledger          = @($Global:MechLedger)
        Verdict         = $verdict.Text
        VerdictSeverity = $verdict.Severity
        AiResult        = $null
        WhenRun         = Get-Date
    }
}

# --- Fix suggestions (advice only, the tool never performs any of these) ----
# First matching rule wins. Keyed on finding titles so every module benefits
# without each check needing its own advice text.
$Global:MechFixRules = @(
    @{ Match = 'PATTERN: .* sleep';                      Fix = 'Stop that machine from sleeping during work hours (Power settings, set Sleep to Never on the host running the app). If the app lives on a server, this is the whole story.' }
    @{ Match = 'PATTERN: .* (network|Wi-Fi|DNS)';        Fix = 'The app is a victim here: fix the network drops first (NIC driver, cabling, access point), then re-test the app.' }
    @{ Match = 'PATTERN: .* service crashing';           Fix = 'Chase the crashing service (System log, Event 7031/7034) rather than the app itself.' }
    @{ Match = 'Print Spooler service is NOT running';   Fix = 'Start it: net start spooler (or services.msc). If it stops again, a bad printer driver is crashing it: remove the most recently added printer/driver.' }
    @{ Match = 'Print Spooler crashed';                  Fix = 'Clear the queue folder (stop spooler, delete C:\Windows\System32\spool\PRINTERS\*, start spooler) and update or remove the newest printer driver.' }
    @{ Match = 'jobs stuck in the queue';                Fix = 'Clear the queue: stop the spooler, delete the files in C:\Windows\System32\spool\PRINTERS, start the spooler, reprint.' }
    @{ Match = "shows OFFLINE";                          Fix = 'Power-cycle the printer, check the "Use Printer Offline" toggle in its queue window, and confirm its current IP still matches the port.' }
    @{ Match = 'Network printer at .* is NOT answering'; Fix = 'Power-cycle the printer and verify its IP. If it moved (DHCP drift), set a DHCP reservation and repoint the printer port.' }
    @{ Match = 'self-assigned \(APIPA\)';                Fix = 'Check the DHCP server and scope, then ipconfig /release + /renew on this machine. Verify cable/VLAN if it persists.' }
    @{ Match = 'no default gateway';                     Fix = 'Fix the IP settings: if static, add the gateway; if DHCP, correct the scope''s router option.' }
    @{ Match = 'gateway\) does not answer';              Fix = 'Work outward: cable/Wi-Fi to switch, switch port, then the router itself. This is local infrastructure, not the ISP.' }
    @{ Match = 'internet is not reachable|No network reachability'; Fix = 'Restart modem/firewall, check ISP status, and verify firewall rules. The local network is fine.' }
    @{ Match = 'DNS lookups fail';                       Fix = 'Point DNS at a working server (on domains: the DC), restart the DNS service there, and ipconfig /flushdns on this machine.' }
    @{ Match = 'proxy is set|proxy is enabled';          Fix = 'Confirm the proxy is intentional. If not, remove it (netsh winhttp reset proxy + user Internet Options) and scan for unwanted software.' }
    @{ Match = 'VPN failed';                             Fix = 'Use the decoded error above: 691 = fix credentials, 809 = open/forward the VPN ports on the firewall, 868 = fix the DNS name of the VPN server.' }
    @{ Match = 'file-share connectivity';                Fix = 'Confirm the file server is up and reachable (ping it), then check credentials and that the share still exists at that path.' }
    @{ Match = 'Trust with the domain is BROKEN';        Fix = 'Run as admin: Reset-ComputerMachinePassword -Server <DC> -Credential (Get-Credential). If that fails, unjoin/rejoin the domain.' }
    @{ Match = 'NETLOGON';                               Fix = 'Verify this machine''s DNS points ONLY at the domain controller(s), and that a DC is reachable.' }
    @{ Match = 'Group Policy failure';                   Fix = 'Run gpupdate /force and check SYSVOL reachability (\\domain\SYSVOL). Usually DNS or DC connectivity underneath.' }
    @{ Match = 'Wi-Fi dropped';                          Fix = 'Update the wireless driver, and turn off "Allow the computer to turn off this device" on the Wi-Fi adapter. Then look at AP signal/roaming.' }
    @{ Match = 'Network disconnected \d+ times';         Fix = 'Update the NIC driver and disable its power saving; if wired, swap the cable and try another switch port.' }
    @{ Match = 'Windows Update failure';                 Fix = 'Restart first (clears most). Then use the decoded error above; for cache errors, stop wuauserv/bits, rename C:\Windows\SoftwareDistribution, start them again.' }
    @{ Match = 'corruption markers';                     Fix = 'Run sfc /scannow, then DISM /Online /Cleanup-Image /RestoreHealth, then retry updates.' }
    @{ Match = 'service is DISABLED';                    Fix = 'Re-enable it in services.msc (Automatic for Windows Update/BITS/Installer), start it, and find out what disabled it (optimizer tools, malware, or policy).' }
    @{ Match = 'No successful update install';           Fix = 'Check the policy note in the findings first (may be deliberate RMM deferral). If not, restart and run a manual check; clear the update cache if it still fails.' }
    @{ Match = 'reboot is pending';                      Fix = 'Restart the machine before anything else. Half of install/update failures clear on their own after this.' }
    @{ Match = 'critically full|is getting full';        Fix = 'Run Disk Cleanup/Storage Sense, empty temp folders and recycle bin, and hunt big files (Downloads, old user profiles, shadow copies).' }
    @{ Match = 'Disk health is|UNCORRECTED|Storage controller reset|reports status'; Fix = 'Back up NOW and plan drive replacement. Do not trust this disk. Check cable/firmware only after the backup exists.' }
    @{ Match = 'file system corruption';                 Fix = 'Run chkdsk /scan (then /f if flagged). Repeated corruption = treat the drive as failing; back up and replace.' }
    @{ Match = 'SSD wear level';                         Fix = 'Plan a proactive drive replacement; the drive is near its write endurance.' }
    @{ Match = 'lost power or hard-crashed|unexpected shutdown'; Fix = 'Check the power chain: UPS batteries, power strip, PSU. If power is clean, check thermals and update BIOS/firmware. On desktops, reseat the power connectors.' }
    @{ Match = 'blue screen\(s\)';                       Fix = 'Use the decoded stop codes above: memory codes = run MemTest86, driver codes = update network/storage/GPU drivers, watchdog = storage firmware. Dumps are listed for WinDbg.' }
    @{ Match = 'hardware error report\(s\) \(WHEA\)';    Fix = 'Run the manufacturer hardware diagnostics (CPU/RAM), check cooling and dust, and update BIOS. WHEA is the hardware itself complaining.' }
    @{ Match = 'BLOCKING sleep';                         Fix = 'The list above names the offender. Close/update that app or driver; audio streams and remote-control tools are the usual suspects. (Servers are supposed to block sleep.)' }
    @{ Match = 'wake timers';                            Fix = 'Power Options > advanced > Sleep > Allow wake timers > Disable, and check Task Scheduler tasks with "wake the computer" enabled.' }
    @{ Match = 'CPU was speed-limited';                  Fix = 'Clean vents/fans, verify the correct wattage charger, and update BIOS. This is heat or power delivery.' }
    @{ Match = 'Office apps crashed|logged \d+ error/crash'; Fix = 'Update the app first. For Office: start in safe mode (e.g. outlook.exe /safe) to test add-ins, then Office Quick Repair. One-app crashes = add-in or profile; many apps = RAM/driver/system.' }
    @{ Match = 'Click-to-Run service is not running';    Fix = 'Start ClickToRunSvc in services.msc, then run Office Quick Repair (Settings > Apps > Microsoft 365 > Modify).' }
    @{ Match = 'failed installation\(s\)';               Fix = 'Restart, then retry using the decoded error above. 1603: temporarily disable AV and check target-folder permissions. 1618: wait out or kill the stuck msiexec.' }
    @{ Match = 'flagged as still in progress';           Fix = 'Reboot (clears the stuck flag), or end the hung msiexec.exe in Task Manager, then retry the install.' }
    @{ Match = 'licensing/activation error';             Fix = 'Sign out and back into the Microsoft 365 account in the Office app, verify the subscription is active in the admin center, check system date/time.' }
    @{ Match = 'Windows Installer service is DISABLED';  Fix = 'Set msiserver to Manual in services.msc and start it.' }
    @{ Match = 'known error signature matched';          Fix = 'The meaning above is the diagnosis. For QuickBooks H-series and 6000-series errors, run QuickBooks Tool Hub on the HOST machine and verify Database Server Manager.' }
    @{ Match = "Service 'QuickBooksDB";                  Fix = 'Start the QuickBooksDB service on the host and set it to Automatic. Every workstation reconnects once it''s up.' }
    @{ Match = 'Memory is \d+% used';                    Fix = 'Close the heavy hitters listed under Performance, and consider a RAM upgrade if this is the daily normal.' }
    @{ Match = 'only has [\d\.]+ GB of RAM';             Fix = 'Quote a RAM upgrade; 16 GB is the comfortable business standard now. No software tweak fixes missing RAM.' }
    @{ Match = 'Average boot time';                      Fix = 'Trim startup programs (Task Manager > Startup), check disk health findings, and make sure the machine isn''t booting from a nearly-full drive.' }
    @{ Match = 'programs launch at startup';             Fix = 'Disable the non-essential ones in Task Manager > Startup apps.' }
    @{ Match = 'startup slowdown';                       Fix = 'The flagged culprits above are the place to start: update or remove those specific apps/drivers.' }
    @{ Match = 'app crashes/hangs in the last';          Fix = 'Focus on the top app in the count list: update it, then repair/reinstall. If crashes span many apps, suspect RAM or disk instead.' }
    @{ Match = 'Firewall is OFF';                        Fix = 'Re-enable it: Set-NetFirewallProfile -All -Enabled True, then find out what turned it off.' }
    @{ Match = 'Battery is critically low';              Fix = 'Check the charger and charging port first; if it charges fine, generate powercfg /batteryreport to judge battery wear.' }
)

function Add-FixSuggestions {
    # Attaches a Fix property to findings that match a rule (advice only).
    param([Parameter(Mandatory)]$Findings)
    foreach ($fi in $Findings) {
        if ($fi.Severity -notin @('Problem','Warning')) { continue }
        foreach ($rule in $Global:MechFixRules) {
            if ($fi.Title -match $rule.Match) {
                $fi | Add-Member -NotePropertyName Fix -NotePropertyValue $rule.Fix -Force
                break
            }
        }
    }
}

function Get-ProblemWeight {
    # Repeat offenders should take the headline: "crashed 9 time(s)" beats
    # "1 failure event(s)". Only counts attached to occurrence words are used,
    # so "30 days" and event IDs don't skew the ranking.
    param($Finding)
    $w = 1
    foreach ($m in [regex]::Matches($Finding.Title, '(\d+)\s*(?:time|event|error|report|failure|shutdown|crash|hit|occasion)')) {
        $v = [int]$m.Groups[1].Value
        if ($v -gt $w) { $w = $v }
    }
    return $w
}

function Get-Verdict {
    param([Parameter(Mandatory)]$Findings)
    $correlations = @($Findings | Where-Object { $_.Area -eq 'Correlation' -and $_.Severity -eq 'Problem' })
    $problems = @($Findings | Where-Object { $_.Severity -eq 'Problem' -and $_.Area -ne 'Correlation' })
    $problems = @($problems | Sort-Object { -1 * (Get-ProblemWeight -Finding $_) })
    $warnings = @($Findings | Where-Object { $_.Severity -eq 'Warning' })
    if ($correlations.Count -gt 0) {
        return @{ Text = $correlations[0].Title; Severity = 'Problem' }
    }
    if ($problems.Count -eq 1) {
        return @{ Text = ("Most likely culprit: {0}" -f $problems[0].Title); Severity = 'Problem' }
    }
    if ($problems.Count -gt 1) {
        return @{ Text = ("Found {0} real problems - top suspect: {1}" -f $problems.Count, $problems[0].Title); Severity = 'Problem' }
    }
    if ($warnings.Count -gt 0) {
        return @{ Text = ("Nothing definitively broken, but {0} thing(s) look off - see the warnings below." -f $warnings.Count); Severity = 'Warning' }
    }
    return @{ Text = 'No clear culprit found in the local logs. This is a good candidate for the AI second opinion.'; Severity = 'Inconclusive' }
}

function New-MechReport {
    # Writes the HTML report into the machine's TMC2 Mechanic folder.
    param(
        [Parameter(Mandatory)]$Investigation,
        [Parameter(Mandatory)][string]$ReportFolder,
        [bool]$OverrideUsed = $false
    )
    $enc = { param($s) if ($null -eq $s) { '' } else { [System.Net.WebUtility]::HtmlEncode([string]$s) } }
    $sevColor = @{ Problem = '#C0392B'; Warning = '#B9770E'; OK = '#1E8449'; Info = '#5D6D7E' }
    $stamp = $Investigation.WhenRun.ToString('yyyy-MM-dd_HHmmss')
    $fileName = "Mechanic_{0}_{1}.html" -f $env:COMPUTERNAME, $stamp
    $path = Join-Path $ReportFolder $fileName

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('<!DOCTYPE html><html><head><meta charset="utf-8"><title>TMC2 Mechanic Report</title>')
    [void]$sb.AppendLine('<style>body{font-family:Segoe UI,Arial,sans-serif;margin:24px;color:#212F3D;background:#FDFEFE}h1{font-size:20px}h2{font-size:15px;border-bottom:1px solid #D5D8DC;padding-bottom:4px;margin-top:28px}.verdict{padding:14px 18px;border-radius:6px;color:#fff;font-size:16px;font-weight:600}.meta{color:#5D6D7E;font-size:12px}table{border-collapse:collapse;width:100%;font-size:13px}td,th{border:1px solid #D5D8DC;padding:6px 8px;text-align:left;vertical-align:top}th{background:#EBEDEF}pre{white-space:pre-wrap;font-size:12px;margin:4px 0;font-family:Consolas,monospace}.sev{font-weight:700}.footer{margin-top:32px;color:#5D6D7E;font-size:11px;border-top:1px solid #D5D8DC;padding-top:8px}li{margin-bottom:4px}</style></head><body>')
    [void]$sb.AppendLine('<h1>TMC2 Mechanic - Diagnostic Report</h1>')
    [void]$sb.AppendLine(('<div class="meta">Machine: <b>{0}</b> &nbsp; Date: {1} &nbsp; Lookback: {2} &nbsp; Admin rights: {3} &nbsp; Tool v{4}</div>' -f (& $enc $env:COMPUTERNAME), $Investigation.WhenRun, $(if ($Investigation.LookbackDays -le 0) { 'all time' } else { "$($Investigation.LookbackDays) days" }), $Investigation.IsAdmin, $Global:MechVersion))

    $vColor = '#5D6D7E'
    if ($Investigation.VerdictSeverity -eq 'Problem') { $vColor = '#C0392B' }
    elseif ($Investigation.VerdictSeverity -eq 'Warning') { $vColor = '#B9770E' }
    [void]$sb.AppendLine(('<h2>Verdict</h2><div class="verdict" style="background:{0}">{1}</div>' -f $vColor, (& $enc $Investigation.Verdict)))

    if ($Investigation.Complaint) {
        [void]$sb.AppendLine(('<h2>Reported Problem</h2><p>{0}</p>' -f (& $enc $Investigation.Complaint)))
    }
    [void]$sb.AppendLine(('<p class="meta">Areas checked: {0}{1}</p>' -f (& $enc ($Investigation.AreaNames -join ', ')), $(if ($Investigation.DetectedApps.Count -gt 0) { ' &nbsp; App specialists: ' + (& $enc ($Investigation.DetectedApps -join ', ')) } else { '' })))

    if ($Investigation.AiResult -and $Investigation.AiResult.Success) {
        $ai = $Investigation.AiResult
        [void]$sb.AppendLine('<h2>AI Second Opinion (Claude)</h2>')
        [void]$sb.AppendLine(('<p><b>{0}</b> <span class="meta">(confidence: {1})</span></p>' -f (& $enc $ai.Verdict), (& $enc $ai.Confidence)))
        [void]$sb.AppendLine(('<p>{0}</p>' -f (& $enc $ai.Explanation)))
        if ($ai.LikelyCauses.Count -gt 0) {
            [void]$sb.AppendLine('<p><b>Likely causes:</b></p><ul>')
            foreach ($c in $ai.LikelyCauses) { [void]$sb.AppendLine(('<li>{0}</li>' -f (& $enc $c))) }
            [void]$sb.AppendLine('</ul>')
        }
        if ($ai.NextSteps.Count -gt 0) {
            [void]$sb.AppendLine('<p><b>Recommended next steps:</b></p><ol>')
            foreach ($s in $ai.NextSteps) { [void]$sb.AppendLine(('<li>{0}</li>' -f (& $enc $s))) }
            [void]$sb.AppendLine('</ol>')
        }
        [void]$sb.AppendLine('<p class="meta">Only scrubbed system log data was sent (no usernames, machine names, or personal files).</p>')
    }

    [void]$sb.AppendLine('<h2>Findings</h2><table><tr><th style="width:80px">Severity</th><th style="width:140px">Area</th><th>Finding</th></tr>')
    $order = @{ Problem = 0; Warning = 1; Info = 2; OK = 3 }
    foreach ($fi in ($Investigation.Findings | Sort-Object { $order[$_.Severity] })) {
        $color = $sevColor[$fi.Severity]
        $detailHtml = ''
        if ($fi.Detail) { $detailHtml = ('<pre>{0}</pre>' -f (& $enc $fi.Detail)) }
        if ($fi.PSObject.Properties['Fix'] -and $fi.Fix) {
            $detailHtml += ('<div style="margin-top:6px;padding:6px 8px;background:#EAF2E9;border-left:3px solid #1E8449;font-size:12px"><b>Try this:</b> {0}</div>' -f (& $enc $fi.Fix))
        }
        [void]$sb.AppendLine(('<tr><td class="sev" style="color:{0}">{1}</td><td>{2}</td><td><b>{3}</b>{4}</td></tr>' -f $color, $fi.Severity, (& $enc $fi.Area), (& $enc $fi.Title), $detailHtml))
    }
    [void]$sb.AppendLine('</table>')

    [void]$sb.AppendLine('<h2>Everywhere I Looked</h2><ul>')
    foreach ($l in $Investigation.Ledger) { [void]$sb.AppendLine(('<li>{0}</li>' -f (& $enc $l))) }
    [void]$sb.AppendLine('</ul>')

    $overrideNote = ''
    if ($OverrideUsed) { $overrideNote = ' A technician override was enabled for this run (extra app log locations were readable).' }
    [void]$sb.AppendLine(('<div class="footer">TMC2 Mechanic v{0}. DIAGNOSTIC ONLY: this tool made no changes to the computer. It reads system logs, settings, and service status; it never opens customer documents, email, or personal files.{1}</div>' -f $Global:MechVersion, $overrideNote))
    [void]$sb.AppendLine('</body></html>')

    try {
        $sb.ToString() | Set-Content -Path $path -Encoding UTF8 -ErrorAction Stop
        Write-MechLog ("Report written: " + $path)
        return $path
    } catch {
        Write-MechLog ("Report write failed: " + $_.Exception.Message)
        return $null
    }
}
