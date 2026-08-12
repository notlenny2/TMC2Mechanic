# TMC2 Mechanic - Privacy scrubber.
# Local reports keep real details (TJ's call). Anything leaving the machine
# for the AI escalation passes through here first: usernames, machine name,
# domain names, and email addresses are replaced with neutral tokens.

function Get-ScrubMap {
    $map = [ordered]@{}
    $i = 1
    $userNames = New-Object System.Collections.Generic.List[string]
    try {
        foreach ($dir in (Get-ChildItem -Path (Join-Path $env:SystemDrive 'Users') -Directory -ErrorAction Stop)) {
            if ($dir.Name -in @('Public','Default','Default User','All Users','defaultuser0')) { continue }
            [void]$userNames.Add($dir.Name)
        }
    } catch { Write-MechLog ("User folder listing for scrub map failed: " + $_.Exception.Message) }
    if ($env:USERNAME -and -not $userNames.Contains($env:USERNAME)) { [void]$userNames.Add($env:USERNAME) }
    foreach ($u in ($userNames | Sort-Object { $_.Length } -Descending)) {
        if ($u.Length -ge 3) { $map[$u] = "USER_$i"; $i++ }
    }
    if ($env:COMPUTERNAME) { $map[$env:COMPUTERNAME] = 'THIS-MACHINE' }
    if ($env:USERDNSDOMAIN) { $map[$env:USERDNSDOMAIN] = 'company.domain' }
    if ($env:USERDOMAIN -and $env:USERDOMAIN -ne $env:COMPUTERNAME) { $map[$env:USERDOMAIN] = 'COMPANY' }
    return $map
}

function Invoke-Scrub {
    param(
        [string]$Text,
        [Parameter(Mandatory)]$ScrubMap
    )
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    $out = $Text
    foreach ($key in $ScrubMap.Keys) {
        $out = [regex]::Replace($out, [regex]::Escape($key), $ScrubMap[$key], 'IgnoreCase')
    }
    # Email addresses and UPNs
    $out = [regex]::Replace($out, '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}', '[EMAIL]')
    # SIDs
    $out = [regex]::Replace($out, 'S-1-5-21-[\d-]+', '[SID]')
    return $out
}
