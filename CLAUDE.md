# TMC2 Mechanic

## What this is
Portable, read-only Windows diagnostic investigator for TJ's MSP (TMC2). A tech
(4 techs, intermediate to senior, always have admin) describes a problem in
plain English ("client keeps losing connection to QuickBooks, figure out why");
the tool picks the right checks, digs through system logs, correlates app
errors against a system event timeline (sleep/wake, network drops, service
crashes), and produces a one-line verdict plus evidence. **Diagnose only, never
fixes.** Runs from a flash drive or deployed via Datto RMM.

Spec came from a 40-question interview with TJ on 2026-08-10; the team meeting
and all 40 questions are in `TEAM_MEETING_2026-08-10_kickoff.md`. Key decisions:
- Internal tool only, never a product. Plain/normalcore UI, follows system dark mode.
- Hybrid brain: offline engine first; Claude API second opinion only when local
  results are inconclusive (or tech asks). Local reports keep real usernames;
  **anything sent to the AI is scrubbed** (usernames, machine name, domain, emails).
- Attended AI runs show the exact payload for approval every time (HIPAA
  dentists / lawyers / CPAs among clients). Unattended runs are offline-only
  unless the remote command passes `-AllowAI` (the switch = approval).
- Reports auto-save per machine to `C:\ProgramData\TMC2 Mechanic\Reports`
  (history builds per machine; no central phone-home, TJ declined fleet sync).
- Lookback: 7 days default, 30/all-time options.
- API key stored XOR+base64 disguised in `App/Settings.json` (TJ accepted the
  lost-drive risk; it is NOT encryption).

## Stack
Pure PowerShell 5.1 (Windows-inbox, no dependencies) + WPF GUI. No build step.
Target: Windows 11 (99% of fleet), must stay Win10-compatible. **No PS7-only
syntax** (no ternary, no `??`, no `&&` chains) — parse-checking with pwsh 7 on
the Mac will NOT catch those, so watch for them in review.

## Layout
```
TMC2Mechanic.bat            launcher: elevate (optional) then run GUI
App/
  Mechanic.ps1              WPF GUI (STA guard, theme, console feed, AI approval dialog)
  MechanicCli.ps1           unattended mode for Datto (exit codes 0/2/3)
  Settings.json             model + obfuscated API key + defaults
  Engine/
    Engine.ps1              area routing/keywords, Invoke-Investigation, verdict, HTML report
    AppProfiles.ps1         7 app specialists (QuickBooks, Outlook, OneDrive, Chrome,
                            Edge, Firefox, Adobe Reader) + Get-SystemTimeline +
                            Get-CorrelationFindings (the "detective" step)
    Scrubber.ps1            PII scrub map + Invoke-Scrub (AI payloads only)
    AiEscalation.ps1        Claude API call (claude-opus-5, raw HTTPS, structured
                            output json_schema, refusal handling)
  Modules/
    Common.ps1              logging, findings, safe event queries, pending-reboot,
                            settings, key obfuscation, data folder, theme detect
    Network.ps1             internet/VPN/shares/domain (deep per TJ)
    Printers.ps1            spooler, printers, live pings to printer IPs
    OfficeInstall.ps1       SARA-replacement focus: C2R, Office crashes, MSI decode
    Updates.ps1             WU services, failure decode, RMM policy detection, CBS
    Power.ps1               sleep/wake focus (TJ's #1), powercfg /requests, battery
    Performance.ps1         slow-computer: RAM, boot times, startup load, crash freq
    Disk.ps1                space, SMART/health, disk error event families
    BlueScreen.ps1          bugcheck decode, WHEA, minidump listing (never opened)
```

## Architecture notes
- Every module returns a List of findings from `New-Finding` (Severity:
  Problem/Warning/OK/Info). Engine sorts, ranks, verdicts.
- `Add-Looked` builds the transparency ledger ("Everywhere I Looked") — every
  read location must be registered; this is a customer-trust feature.
- Correlation: app profiles emit timeline events (crashes/errors); Engine
  matches them against `Get-SystemTimeline` (sleep, wake, net drops, service
  crashes) within a 10-minute window; 2+ pairings = a PATTERN finding, which
  always wins the verdict. This is what catches "QuickBooks dies because the
  server sleeps" (see TJ's QB server story, 204 sleeps/day).
- GUI is single-threaded; long checks pump the dispatcher between steps via
  `Update-UI` (console feed keeps the tech informed, per TJ's "show me when
  it's stuck" requirement). Checks are time-boxed (MaxEvents, 2-count pings).
- Guardrails: modules may read system logs/settings/services only. The ONLY
  writes are the tool's own folders (ProgramData reports/logs, Settings.json).
  PrintService messages get truncated (doc names can appear in them).

## Dev workflow
- Written on TJ's Mac; cannot run here. `pwsh` parse-check each file:
  `pwsh -NoProfile -Command "[System.Management.Automation.Language.Parser]::ParseFile(...)"`.
- Real testing must happen on a Windows box (TJ has clients + a Datto sandbox).
- Deploy = copy the folder to a flash drive, or zip + push via Datto and call
  `App\MechanicCli.ps1`.

## Status / TODO (as of 2026-08-16)
- **DEPLOYED and working via Datto RMM.** Component "TMC2 Mechanic" in TJ's
  Datto: paste `Deploy/TMC2Mechanic-DattoComponent.ps1` as the script, attach
  `TMC2Mechanic.zip` (built locally: `zip -r Deploy/TMC2Mechanic.zip App
  TMC2Mechanic.bat README.txt`), six variables (Complaint, Areas, Lookback=7,
  Everything, AllowAI, ApiKey; all String/Boolean, Datto has no Password type).
  Updating the tool in the field = rebuild zip, re-upload the attachment.
- Real runs on IBMS-SVR01 succeeded and caught a genuine issue (9x Kernel-Power
  41 + WHEA in 30 days; power/hardware suspect).
- Fixed since v1: 'kb'-in-'quickbooks' routing bug (leading word boundaries);
  verdict now ranks repeat offenders first (Get-ProblemWeight); ~50-rule
  "Try this" fix-suggestion table (Engine.ps1 MechFixRules, advice only);
  CLI -AllowAI crash (callback Write-Output polluted the return value; engine
  callbacks must NEVER Write-Output, use Write-Host).
- AI key: lives ONLY in gitignored `App/Settings.json` (obfuscated) and inside
  the Datto zip; with it baked in, techs leave the ApiKey variable empty.
- Public repo: https://github.com/notlenny2/TMC2Mechanic (coworker contributes
  fixes; see README.md for the contribution map). Repo is PUBLIC: no secrets,
  ever; gitleaks pre-commit hook is active.
- Open items: GUI (`TMC2Mechanic.bat`) still untested on a real Windows box;
  awaiting first `-AllowAI` end-to-end output after the crash fix.
- Ideas parked by TJ: fleet/central report sync (declined for now), automated
  fix execution (never; suggestions only), personality (declined, keep plain).

## Secrets policy
NEVER put API keys in this file or anywhere else in the repo - it is PUBLIC on
GitHub. The Anthropic key lives only in `App/Settings.json` (gitignored,
obfuscated via Protect-MechSecret) on TJ's Mac and inside the Datto zip.
