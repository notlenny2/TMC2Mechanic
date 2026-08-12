# TMC2 Mechanic

Portable, **read-only** Windows diagnostic investigator for MSP technicians.
The tech describes the problem in plain English ("client keeps losing
connection to QuickBooks, figure out why"); the tool picks the right checks,
digs through Windows event logs and settings, correlates app errors against a
system timeline (sleep/wake, network drops, service crashes), and returns a
one-line verdict with the evidence and a suggested fix underneath.

**It diagnoses only. It never fixes, and it never reads customer documents,
email, or personal files.** Every run produces an "Everywhere I Looked" ledger
listing exactly what was read.

## Running it

Hands-on: copy the folder to the machine (or a flash drive) and double-click
`TMC2Mechanic.bat`. Full GUI: type the complaint, click Match Symptoms, then
Investigate. `README.txt` is the tech-facing manual.

Unattended (Datto RMM or any shell):

```
powershell -NoProfile -ExecutionPolicy Bypass -File "App\MechanicCli.ps1" -Complaint "losing connection to quickbooks"
powershell -NoProfile -ExecutionPolicy Bypass -File "App\MechanicCli.ps1" -Everything -Lookback 30
```

Reports and logs land in `C:\ProgramData\TMC2 Mechanic\` on the target machine.
`Deploy/TMC2Mechanic-DattoComponent.ps1` is the ready-made Datto RMM component
script (attach a zip of `App` + `TMC2Mechanic.bat` + `README.txt` named
`TMC2Mechanic.zip`).

## AI escalation (optional)

When the local engine is inconclusive, the tool can send **scrubbed** evidence
(usernames, machine name, domain, and emails removed) to Claude for a second
opinion. Attended runs show the exact payload for approval before anything is
sent; unattended runs stay offline unless `-AllowAI` is passed explicitly.
The API key goes in `App/Settings.json` (copy `Settings.example.json`; the file
is gitignored and the key is stored lightly disguised, not encrypted).

## Developing

Pure PowerShell 5.1 + WPF. No build step, no dependencies. **Hard rule: no
PowerShell 7-only syntax** (no ternary `? :`, no `??`, no `&&`/`||` chains);
the code must run on stock Windows 10/11 PowerShell.

Layout and architecture are documented in [`CLAUDE.md`](CLAUDE.md). The spec
came from a 40-question interview recorded in
[`TEAM_MEETING_2026-08-10_kickoff.md`](TEAM_MEETING_2026-08-10_kickoff.md).

Where to add things:

| You want to add | Go to |
|---|---|
| A new "Try this" fix suggestion | `App/Engine/Engine.ps1` → `$Global:MechFixRules` (regex on finding title → advice string; first match wins) |
| A new app specialist (e.g. Dentrix) | `App/Engine/AppProfiles.ps1` → add a profile block (keywords, process regex, services, known error signatures) |
| A new diagnostic area | New file in `App/Modules/` returning `New-Finding` objects; register it in `$Global:MechAreas` in `Engine.ps1`; dot-source it in `Mechanic.ps1` and `MechanicCli.ps1` |
| A new error-code decode | The `$script:*Map` tables at the top of `Updates.ps1`, `OfficeInstall.ps1`, `BlueScreen.ps1`, or the VPN map in `Network.ps1` |
| Timeline correlation tweaks | `App/Engine/AppProfiles.ps1` → `Get-SystemTimeline` / `Get-CorrelationFindings` |

Ground rules for contributions:

1. **Read-only, always.** Modules may read event logs, registry, WMI, service
   status, and system log files. The only writes allowed anywhere are the
   tool's own report/log folders and `Settings.json`. No `Set-*`, no `Stop-*`,
   no remediation, even behind a flag.
2. **Register every read location** with `Add-Looked` so the transparency
   ledger stays honest.
3. **Time-box everything.** Use `Get-RecentEvents` (never raw `Get-WinEvent`
   without `-MaxEvents`), cap pings at 2, and assume a machine where any
   given log or provider may not exist.
4. **Errors are never swallowed silently.** Catch, `Write-MechLog`, and
   surface a Warning finding when a check can't finish.
5. Syntax-check before pushing (works on any OS with PowerShell 7):
   `pwsh -NoProfile -Command "[System.Management.Automation.Language.Parser]::ParseFile('path\to\file.ps1', [ref]$null, [ref]$e); $e"`

The GUI (`App/Mechanic.ps1`) is single-threaded WPF; long work pumps the
dispatcher between steps via `Update-UI`. Keep new checks chunky-but-bounded so
the activity console keeps moving.
