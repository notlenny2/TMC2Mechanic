# TMC2 Mechanic - Network Connectivity diagnostics (read-only).
# Covers: adapters, IP/DHCP/DNS, gateway + internet reachability, proxy,
# firewall profiles, VPN (RasClient), file shares (SMB client), and
# domain health (secure channel, NETLOGON, Group Policy).

function Invoke-NetworkDiag {
    param([int]$LookbackDays = 7)
    $f = New-Object System.Collections.Generic.List[object]
    $area = 'Network'
    $since = Get-LookbackStart $LookbackDays
    Write-MechLog "Network diagnostics started (lookback $LookbackDays days)"

    # --- Adapters ---
    Add-Looked 'Network adapter status and configuration (Get-NetAdapter / Get-NetIPConfiguration)'
    $upAdapters = @()
    try {
        $adapters = @(Get-NetAdapter -ErrorAction Stop | Where-Object { $_.InterfaceDescription -notmatch 'Loopback|ISATAP|Teredo' })
        $upAdapters = @($adapters | Where-Object { $_.Status -eq 'Up' })
        if ($upAdapters.Count -eq 0) {
            $f.Add((New-Finding -Area $area -Severity Problem -Title 'No network adapter is connected' -Detail (($adapters | ForEach-Object { "$($_.Name): $($_.Status)" }) -join "`r`n")))
        } else {
            $list = ($upAdapters | ForEach-Object { "$($_.Name) ($($_.InterfaceDescription)) at $($_.LinkSpeed)" }) -join "`r`n"
            $f.Add((New-Finding -Area $area -Severity OK -Title ("{0} network adapter(s) connected" -f $upAdapters.Count) -Detail $list))
        }
        foreach ($a in ($adapters | Where-Object { $_.Status -eq 'Disabled' })) {
            $f.Add((New-Finding -Area $area -Severity Info -Title ("Adapter '{0}' is disabled" -f $a.Name) -Detail 'Worth checking if this is the adapter the user expects to be using.'))
        }
    } catch {
        Write-MechLog ("Adapter query failed: " + $_.Exception.Message)
        $f.Add((New-Finding -Area $area -Severity Warning -Title 'Could not read network adapter status' -Detail $_.Exception.Message))
    }

    # --- IP configuration ---
    $gateway = $null
    $dnsServers = @()
    try {
        $configs = @(Get-NetIPConfiguration -ErrorAction Stop | Where-Object { $_.NetAdapter -and $_.NetAdapter.Status -eq 'Up' })
        foreach ($cfg in $configs) {
            $v4 = @($cfg.IPv4Address | ForEach-Object { $_.IPAddress })
            $apipa = @($v4 | Where-Object { $_ -like '169.254.*' })
            if ($apipa.Count -gt 0 -and $v4.Count -eq $apipa.Count) {
                $f.Add((New-Finding -Area $area -Severity Problem -Title ("'{0}' has a self-assigned (APIPA) address - DHCP is not answering" -f $cfg.InterfaceAlias) -Detail ("Address: {0}. The machine asked for an IP and no DHCP server responded. Check the DHCP server, VLAN, cabling, or wireless association." -f ($apipa -join ', '))))
            }
            if ($cfg.IPv4DefaultGateway) { $gateway = $cfg.IPv4DefaultGateway | Select-Object -First 1 -ExpandProperty NextHop }
            if ($cfg.DNSServer) { $dnsServers += @($cfg.DNSServer | Where-Object { $_.AddressFamily -eq 2 } | ForEach-Object { $_.ServerAddresses }) }
            $detail = "IPv4: {0}`r`nGateway: {1}`r`nDNS: {2}" -f (($v4 -join ', ')), $(if ($cfg.IPv4DefaultGateway) { ($cfg.IPv4DefaultGateway.NextHop -join ', ') } else { 'none' }), (($cfg.DNSServer | ForEach-Object { $_.ServerAddresses }) -join ', ')
            $f.Add((New-Finding -Area $area -Severity Info -Title ("IP configuration for '{0}'" -f $cfg.InterfaceAlias) -Detail $detail))
        }
        $dnsServers = @($dnsServers | Select-Object -Unique | Where-Object { $_ })
        if ($upAdapters.Count -gt 0 -and -not $gateway) {
            $f.Add((New-Finding -Area $area -Severity Problem -Title 'Connected, but no default gateway is set' -Detail 'The machine has a link but no route out. Points at DHCP scope options or a static IP misconfiguration.'))
        }
    } catch {
        Write-MechLog ("IP configuration query failed: " + $_.Exception.Message)
    }

    # --- Reachability: gateway, internet, DNS ---
    Add-Looked 'Live reachability checks (ping gateway, ping 8.8.8.8, DNS lookup of msftconnecttest.com)'
    $gatewayOk = $false
    $internetOk = $false
    $dnsOk = $false
    if ($gateway) {
        try { $gatewayOk = Test-Connection -ComputerName $gateway -Count 2 -Quiet -ErrorAction Stop } catch { $gatewayOk = $false }
        if ($gatewayOk) {
            $f.Add((New-Finding -Area $area -Severity OK -Title 'Router (gateway) answers ping' -Detail "Gateway $gateway is reachable."))
        } else {
            $f.Add((New-Finding -Area $area -Severity Problem -Title 'Router (gateway) does not answer ping' -Detail "Gateway $gateway did not respond. Local network problem: switch, cable, Wi-Fi, or the router itself."))
        }
    }
    try { $internetOk = Test-Connection -ComputerName '8.8.8.8' -Count 2 -Quiet -ErrorAction Stop } catch { $internetOk = $false }
    try {
        $resolved = Resolve-DnsName -Name 'www.msftconnecttest.com' -ErrorAction Stop -QuickTimeout
        if ($resolved) { $dnsOk = $true }
    } catch { $dnsOk = $false }

    if ($internetOk -and $dnsOk) {
        $f.Add((New-Finding -Area $area -Severity OK -Title 'Internet is reachable and DNS resolves' -Detail 'Ping to 8.8.8.8 and a DNS lookup both succeeded right now. If the user reports drops, the problem is likely intermittent - see the event timeline.'))
    } elseif ($internetOk -and -not $dnsOk) {
        $f.Add((New-Finding -Area $area -Severity Problem -Title 'Internet works by IP address but DNS lookups fail' -Detail ("Classic DNS problem. Configured DNS servers: {0}. Check the DNS server (often the domain controller at small sites) or the DHCP-handed DNS settings." -f ($dnsServers -join ', '))))
    } elseif (-not $internetOk -and $gatewayOk) {
        $f.Add((New-Finding -Area $area -Severity Problem -Title 'Local network is fine but the internet is not reachable' -Detail 'Gateway answers, 8.8.8.8 does not. Points at the ISP, modem, or firewall rules rather than this machine.'))
    } elseif (-not $internetOk -and -not $gatewayOk -and $upAdapters.Count -gt 0) {
        $f.Add((New-Finding -Area $area -Severity Problem -Title 'No network reachability at all' -Detail 'Neither the router nor the internet responds even though an adapter shows connected.'))
    }

    # --- Proxy ---
    Add-Looked 'Proxy configuration (netsh winhttp + user proxy registry setting)'
    try {
        $winhttp = (& netsh.exe winhttp show proxy 2>&1 | Out-String).Trim()
        if ($winhttp -match 'Proxy Server\(s\)\s*:\s*(\S+)') {
            $f.Add((New-Finding -Area $area -Severity Warning -Title ("System-wide proxy is set: {0}" -f $Matches[1]) -Detail "$winhttp`r`nA dead or misconfigured proxy breaks browsing and Windows Update while pings still succeed."))
        }
    } catch { Write-MechLog ("winhttp proxy query failed: " + $_.Exception.Message) }
    try {
        $userProxy = Get-ItemProperty -Path 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction Stop
        if ($userProxy.ProxyEnable -eq 1 -and $userProxy.ProxyServer) {
            $f.Add((New-Finding -Area $area -Severity Warning -Title ("User-level proxy is enabled: {0}" -f $userProxy.ProxyServer) -Detail 'Browsers honor this even when the rest of the network is healthy. Malware and leftover VPN clients often set it.'))
        }
    } catch { }

    # --- Firewall profiles ---
    Add-Looked 'Windows Firewall profile status (Get-NetFirewallProfile)'
    try {
        $profiles = Get-NetFirewallProfile -ErrorAction Stop
        $off = @($profiles | Where-Object { -not $_.Enabled })
        if ($off.Count -gt 0) {
            $f.Add((New-Finding -Area $area -Severity Warning -Title ("Windows Firewall is OFF for: {0}" -f (($off | ForEach-Object { $_.Name }) -join ', ')) -Detail 'Not a connectivity problem by itself, but a security flag worth reporting.'))
        }
    } catch { Write-MechLog ("Firewall query failed: " + $_.Exception.Message) }

    # --- Event history: drops, DHCP, DNS, Wi-Fi ---
    Add-Looked 'System event log: network drop/restore, DHCP, DNS client, and Wi-Fi events'
    $dropEvents = Get-RecentEvents -Max 50 -Filter @{ LogName = 'Microsoft-Windows-NetworkProfile/Operational'; Id = @(10001); StartTime = $since }
    if ($dropEvents.Count -ge 5) {
        $f.Add((New-Finding -Area $area -Severity Problem -Title ("Network disconnected {0} times in the last {1} days" -f $dropEvents.Count, $LookbackDays) -Detail (Format-EventLines -Events $dropEvents)))
    } elseif ($dropEvents.Count -gt 0) {
        $f.Add((New-Finding -Area $area -Severity Info -Title ("{0} network disconnect event(s) recorded" -f $dropEvents.Count) -Detail (Format-EventLines -Events $dropEvents)))
    }
    $wifiDrops = Get-RecentEvents -Max 40 -Filter @{ LogName = 'Microsoft-Windows-WLAN-AutoConfig/Operational'; Id = @(8003); StartTime = $since }
    if ($wifiDrops.Count -ge 5) {
        $f.Add((New-Finding -Area $area -Severity Warning -Title ("Wi-Fi dropped {0} times in the last {1} days" -f $wifiDrops.Count, $LookbackDays) -Detail (Format-EventLines -Events $wifiDrops)))
    }
    $dhcpErrors = Get-RecentEvents -Max 25 -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Dhcp-Client'; Level = @(1,2,3); StartTime = $since }
    if ($dhcpErrors.Count -gt 0) {
        $f.Add((New-Finding -Area $area -Severity Warning -Title ("{0} DHCP client error(s) in the log" -f $dhcpErrors.Count) -Detail (Format-EventLines -Events $dhcpErrors)))
    }
    $dnsErrors = Get-RecentEvents -Max 25 -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-DNS-Client'; Level = @(1,2,3); StartTime = $since }
    if ($dnsErrors.Count -gt 0) {
        $f.Add((New-Finding -Area $area -Severity Warning -Title ("{0} DNS client error(s) in the log (name resolution timeouts)" -f $dnsErrors.Count) -Detail (Format-EventLines -Events $dnsErrors)))
    }

    # --- VPN (RasClient) ---
    Add-Looked 'VPN connection events (RasClient in the Application log)'
    $vpnFail = Get-RecentEvents -Max 25 -Filter @{ LogName = 'Application'; ProviderName = 'RasClient'; Id = @(20227); StartTime = $since }
    if ($vpnFail.Count -gt 0) {
        $codes = @()
        foreach ($e in $vpnFail) { if ($e.Message -match 'error code (\d+)') { $codes += $Matches[1] } }
        $codeNote = ''
        $vpnCodeMap = @{ '691' = 'bad username/password'; '809' = 'VPN server unreachable (firewall/NAT blocking)'; '812' = 'policy/authentication mismatch on the server'; '868' = 'VPN server name did not resolve in DNS'; '806' = 'GRE blocked (PPTP)'; '619' = 'port/connection closed by remote' }
        foreach ($c in ($codes | Select-Object -Unique)) { if ($vpnCodeMap.ContainsKey($c)) { $codeNote += ("Code {0} = {1}. " -f $c, $vpnCodeMap[$c]) } }
        $f.Add((New-Finding -Area $area -Severity Problem -Title ("VPN failed to connect {0} time(s)" -f $vpnFail.Count) -Detail ($codeNote + "`r`n" + (Format-EventLines -Events $vpnFail))))
    }

    # --- File shares (SMB client) ---
    Add-Looked 'File share connectivity events (SMB client logs)'
    $smbErrors = Get-RecentEvents -Max 30 -Filter @{ LogName = 'Microsoft-Windows-SmbClient/Connectivity'; Level = @(1,2,3); StartTime = $since }
    if ($smbErrors.Count -ge 3) {
        $f.Add((New-Finding -Area $area -Severity Problem -Title ("{0} file-share connectivity error(s) (SMB)" -f $smbErrors.Count) -Detail (Format-EventLines -Events $smbErrors)))
    } elseif ($smbErrors.Count -gt 0) {
        $f.Add((New-Finding -Area $area -Severity Warning -Title ("{0} file-share connectivity warning(s) (SMB)" -f $smbErrors.Count) -Detail (Format-EventLines -Events $smbErrors)))
    }

    # --- Domain health ---
    Add-Looked 'Domain membership health (secure channel test, NETLOGON and Group Policy events)'
    try {
        $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
        if ($cs.PartOfDomain) {
            $f.Add((New-Finding -Area $area -Severity Info -Title ("Domain-joined: {0}" -f $cs.Domain)))
            $secureChannelOk = $null
            try { $secureChannelOk = Test-ComputerSecureChannel -ErrorAction Stop } catch { Write-MechLog ("Secure channel test failed to run: " + $_.Exception.Message) }
            if ($secureChannelOk -eq $false) {
                $f.Add((New-Finding -Area $area -Severity Problem -Title 'Trust with the domain is BROKEN' -Detail 'The secure channel to the domain controller failed verification. Causes domain login failures and share access problems. Fix is usually a machine-account reset/rejoin.'))
            } elseif ($secureChannelOk -eq $true) {
                $f.Add((New-Finding -Area $area -Severity OK -Title 'Domain trust (secure channel) is healthy'))
            }
            $netlogon = Get-RecentEvents -Max 20 -Filter @{ LogName = 'System'; ProviderName = 'NETLOGON'; Level = @(1,2,3); StartTime = $since }
            if ($netlogon.Count -gt 0) {
                $f.Add((New-Finding -Area $area -Severity Warning -Title ("{0} NETLOGON error(s) - trouble reaching a domain controller" -f $netlogon.Count) -Detail (Format-EventLines -Events $netlogon)))
            }
            $gpo = Get-RecentEvents -Max 20 -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-GroupPolicy'; Level = @(1,2); StartTime = $since }
            if ($gpo.Count -gt 0) {
                $f.Add((New-Finding -Area $area -Severity Warning -Title ("{0} Group Policy failure(s)" -f $gpo.Count) -Detail (Format-EventLines -Events $gpo)))
            }
        }
    } catch {
        Write-MechLog ("Domain check failed: " + $_.Exception.Message)
    }

    Write-MechLog ("Network diagnostics finished with {0} finding(s)" -f $f.Count)
    return ,$f
}
