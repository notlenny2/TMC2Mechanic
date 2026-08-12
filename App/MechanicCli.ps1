# TMC2 Mechanic - unattended command-line mode (for Datto RMM or scripting).
#
# Examples:
#   powershell -NoProfile -ExecutionPolicy Bypass -File MechanicCli.ps1 -Complaint "client keeps losing connection to quickbooks"
#   powershell ... -File MechanicCli.ps1 -Areas Network,Power -Lookback 30
#   powershell ... -File MechanicCli.ps1 -Complaint "updates failing" -AllowAI -ApiKey sk-ant-...
#
# Output goes to stdout (Datto captures it) and the HTML report lands in
# C:\ProgramData\TMC2 Mechanic\Reports on the machine.
#
# AI policy for unattended runs: OFFLINE ONLY unless -AllowAI is passed.
# Typing the switch in the remote command IS the tech's approval to send
# scrubbed log evidence to Claude. Without it, nothing leaves the machine.
#
# Exit codes: 0 = ran, problems may exist (read the output); 2 = bad arguments; 3 = crashed.

param(
    [string]$Complaint = '',
    [string[]]$Areas = @(),
    [int]$Lookback = 7,          # 7, 30, or 0 for all time
    [switch]$Everything,
    [switch]$AllowAI,
    [string]$ApiKey = ''
)

$ErrorActionPreference = 'Continue'
# RMM tools pass lists as one comma-joined string; split them back apart.
$Areas = @($Areas | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$Global:MechAppRoot = Split-Path -Parent $PSCommandPath
$Global:MechLogMemory = New-Object System.Collections.Generic.List[string]
$Global:MechLedger = New-Object System.Collections.Generic.List[string]

. (Join-Path $Global:MechAppRoot 'Modules\Common.ps1')
. (Join-Path $Global:MechAppRoot 'Modules\Network.ps1')
. (Join-Path $Global:MechAppRoot 'Modules\Printers.ps1')
. (Join-Path $Global:MechAppRoot 'Modules\OfficeInstall.ps1')
. (Join-Path $Global:MechAppRoot 'Modules\Updates.ps1')
. (Join-Path $Global:MechAppRoot 'Modules\Power.ps1')
. (Join-Path $Global:MechAppRoot 'Modules\Performance.ps1')
. (Join-Path $Global:MechAppRoot 'Modules\Disk.ps1')
. (Join-Path $Global:MechAppRoot 'Modules\BlueScreen.ps1')
. (Join-Path $Global:MechAppRoot 'Engine\AppProfiles.ps1')
. (Join-Path $Global:MechAppRoot 'Engine\Scrubber.ps1')
. (Join-Path $Global:MechAppRoot 'Engine\AiEscalation.ps1')
. (Join-Path $Global:MechAppRoot 'Engine\Engine.ps1')

$Global:MechDataFolder = Get-MechDataFolder
if ($Global:MechDataFolder) {
    $Global:MechLogFile = Join-Path (Join-Path $Global:MechDataFolder 'Logs') ("MechanicCli_{0}.log" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
}
Write-MechLog ("TMC2 Mechanic v{0} CLI starting on {1}" -f $Global:MechVersion, $env:COMPUTERNAME)

Write-Output ("TMC2 Mechanic v{0} (unattended) on {1}" -f $Global:MechVersion, $env:COMPUTERNAME)

# Resolve which areas to run
$areaKeys = @()
if ($Everything) {
    $areaKeys = @($Global:MechAreas.Keys)
} elseif ($Areas.Count -gt 0) {
    foreach ($a in $Areas) {
        $match = @($Global:MechAreas.Keys | Where-Object { $_ -ieq $a })
        if ($match.Count -eq 1) { $areaKeys += $match[0] }
        else { Write-Output ("WARNING: unknown area '{0}'. Valid: {1}" -f $a, ($Global:MechAreas.Keys -join ', ')) }
    }
} elseif (-not [string]::IsNullOrWhiteSpace($Complaint)) {
    $suggestion = Get-SuggestedAreas -Complaint $Complaint
    $areaKeys = $suggestion.Areas
    if ($areaKeys.Count -eq 0) {
        Write-Output "The complaint text didn't match any known symptoms. Running the full workup instead."
        $areaKeys = @($Global:MechAreas.Keys)
    }
}
if ($areaKeys.Count -eq 0) {
    Write-Output "Nothing to do: pass -Complaint, -Areas, or -Everything."
    Write-Output ("Valid areas: " + ($Global:MechAreas.Keys -join ', '))
    exit 2
}

try {
    # Status lines must use Write-Host: Write-Output inside the callback would
    # leak into Invoke-Investigation's return value and corrupt $inv.
    $inv = Invoke-Investigation -Complaint $Complaint -AreaKeys $areaKeys -LookbackDays $Lookback `
        -OnStatus { param($m) Write-Host ("  ... " + $m) } `
        -OnProgress { param($p) }
    $inv = @($inv) | Select-Object -Last 1

    Write-Output ''
    Write-Output ('VERDICT: ' + $inv.Verdict)
    Write-Output ('=' * 70)

    # AI escalation: only with the explicit switch, and only when useful
    if ($AllowAI) {
        $key = $ApiKey
        if ([string]::IsNullOrWhiteSpace($key)) {
            $settings = Get-MechSettings
            $key = Unprotect-MechSecret $settings.AnthropicApiKeyObfuscated
        }
        if ([string]::IsNullOrWhiteSpace($key)) {
            Write-Output 'AI: -AllowAI was passed but no API key is available (pass -ApiKey or save one in Settings.json).'
        } else {
            Write-Output 'AI: sending scrubbed evidence to Claude (authorized by the -AllowAI switch)...'
            $settings = Get-MechSettings
            $scrubMap = Get-ScrubMap
            $payload = Build-AiPayloadText -Complaint $Complaint -Findings $inv.Findings -Timeline $inv.Timeline -ScrubMap $scrubMap
            $ai = Invoke-AiEscalation -ScrubbedPayload $payload -ApiKey $key -Model $settings.Model -MaxTokens $settings.MaxAiTokens
            if ($ai -and $ai.Success) {
                $inv.AiResult = $ai
                Write-Output ('AI VERDICT: ' + $ai.Verdict + ' (confidence: ' + $ai.Confidence + ')')
                Write-Output ('AI explanation: ' + $ai.Explanation)
                $n = 1
                foreach ($s in $ai.NextSteps) { Write-Output ("AI next step {0}: {1}" -f $n, $s); $n++ }
            } else {
                $err = 'unknown error'
                if ($ai -and $ai.Error) { $err = $ai.Error }
                Write-Output ('AI: escalation failed: ' + $err)
            }
        }
    }

    # Findings summary to stdout
    $order = @{ Problem = 0; Warning = 1; Info = 2; OK = 3 }
    foreach ($fi in ($inv.Findings | Sort-Object { $order[$_.Severity] })) {
        Write-Output ("[{0}] ({1}) {2}" -f $fi.Severity.ToUpper(), $fi.Area, $fi.Title)
        if ($fi.PSObject.Properties['Fix'] -and $fi.Fix) {
            Write-Output ("         TRY: " + $fi.Fix)
        }
    }

    $reportFolder = Join-Path $Global:MechDataFolder 'Reports'
    $reportPath = New-MechReport -Investigation $inv -ReportFolder $reportFolder
    Write-Output ''
    if ($reportPath) { Write-Output ('Full report: ' + $reportPath) }
    Write-Output ('Run log: ' + $Global:MechLogFile)
    exit 0
} catch {
    Write-MechLog ("CLI run crashed: " + $_.Exception.ToString())
    Write-Output ("ERROR: the investigation crashed: " + $_.Exception.Message)
    exit 3
}
