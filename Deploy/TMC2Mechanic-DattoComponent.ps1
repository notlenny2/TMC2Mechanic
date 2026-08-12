# TMC2 Mechanic - Datto RMM component script.
# Paste this into a new Datto RMM Component (Script > PowerShell) and attach
# TMC2Mechanic.zip as the component file.
#
# Component input variables to define in Datto (all optional):
#   Complaint  (Value/text)     - the problem in plain English
#   Areas      (Value/text)     - comma list: Network,Printers,OfficeInstall,Updates,Power,Performance,Disk,BlueScreen
#   Lookback   (Value/text)     - 7 (default), 30, or 0 for all time
#   Everything (Boolean)        - true = full workup
#   AllowAI    (Boolean)        - true = permit the Claude second opinion (scrubbed logs leave the machine!)
#   ApiKey     (Password)       - Anthropic API key, only needed with AllowAI
#
# Output: verdict + findings in the job's stdout. Full HTML report saved on the
# machine at C:\ProgramData\TMC2 Mechanic\Reports.

# The Datto agent is 32-bit; hop to 64-bit PowerShell so all checks work.
if ($env:PROCESSOR_ARCHITEW6432 -and [IntPtr]::Size -eq 4) {
    $ps64 = Join-Path $env:windir 'sysnative\WindowsPowerShell\v1.0\powershell.exe'
    & $ps64 -NoProfile -ExecutionPolicy Bypass -File $MyInvocation.MyCommand.Path
    exit $LASTEXITCODE
}

$ErrorActionPreference = 'Stop'
try {
    $zip = Join-Path (Get-Location).Path 'TMC2Mechanic.zip'
    if (-not (Test-Path $zip)) { Write-Output 'ERROR: TMC2Mechanic.zip is not attached to this component.'; exit 2 }

    $dest = Join-Path $env:ProgramData 'TMC2 Mechanic\Tool'
    if (Test-Path $dest) { Remove-Item -Path $dest -Recurse -Force }   # replace old tool version; reports/logs live elsewhere and are kept
    New-Item -ItemType Directory -Path $dest -Force | Out-Null
    Expand-Archive -Path $zip -DestinationPath $dest -Force
    Write-Output ("TMC2 Mechanic unpacked to {0}" -f $dest)

    $cli = Join-Path $dest 'App\MechanicCli.ps1'
    if (-not (Test-Path $cli)) { Write-Output 'ERROR: MechanicCli.ps1 missing from the zip.'; exit 2 }

    $cliArgs = @('-NoProfile','-ExecutionPolicy','Bypass','-File', $cli)
    if ($env:Complaint) { $cliArgs += @('-Complaint', $env:Complaint) }
    if ($env:Areas)     { $cliArgs += @('-Areas', $env:Areas) }
    if ($env:Lookback)  { $cliArgs += @('-Lookback', $env:Lookback) }
    if ($env:Everything -eq 'true') { $cliArgs += '-Everything' }
    if (-not $env:Complaint -and -not $env:Areas -and $env:Everything -ne 'true') { $cliArgs += '-Everything' }
    if ($env:AllowAI -eq 'true') {
        $cliArgs += '-AllowAI'
        if ($env:ApiKey) { $cliArgs += @('-ApiKey', $env:ApiKey) }
    }

    & powershell.exe @cliArgs
    exit $LASTEXITCODE
} catch {
    Write-Output ("ERROR: component failed: " + $_.Exception.Message)
    exit 3
}
