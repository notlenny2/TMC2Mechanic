TMC2 MECHANIC  v1.0
Diagnose only. Never fixes. Never touches customer files.

WHAT IT DOES
Reads Windows system logs, settings, and service status to figure out WHY a
machine is misbehaving. You tell it what's wrong in plain English, it picks
the right checks, digs through the logs, and gives you a one-line verdict
with the evidence underneath.

HOW TO RUN IT (hands-on)
1. Plug in the drive (or copy the folder anywhere on the machine).
2. Double-click TMC2Mechanic.bat. Say yes to the admin prompt for full checks.
3. Type the customer's complaint the way they said it
   ("keeps losing connection to QuickBooks", "printer disappears").
4. Click Match Symptoms, glance at the suggested checks, then INVESTIGATE.
5. Verdict on top, evidence below, report auto-saved.

You can also skip typing and just tick areas, or hit Check Everything.

AREAS IT KNOWS
Network (internet, VPN, shares, domain) - Printers - Office/Installs -
Windows Update - Power/Sleep - Performance - Disk - Blue Screens
App specialists: QuickBooks, Outlook, OneDrive, Chrome, Edge, Firefox,
Adobe Reader.

THE AI SECOND OPINION (Ask Claude)
If the local checks come up empty, the Ask Claude button sends the evidence
to Claude AI for a smarter diagnosis. Before anything is sent you see the
EXACT text going out. Usernames, machine name, domain, and email addresses
are scrubbed automatically. Nothing is sent without your click.
The API key lives in Settings (stored disguised on the drive).

WHERE STUFF GOES
Reports + run logs: C:\ProgramData\TMC2 Mechanic\  (on the customer machine,
so each machine builds a history between visits). Nothing phones home.

UNATTENDED / DATTO RMM
Run App\MechanicCli.ps1 remotely; output lands in the job's stdout and the
report saves to the folder above. Examples:

  powershell -NoProfile -ExecutionPolicy Bypass -File "App\MechanicCli.ps1" -Complaint "losing connection to quickbooks"
  powershell -NoProfile -ExecutionPolicy Bypass -File "App\MechanicCli.ps1" -Everything -Lookback 30
  powershell -NoProfile -ExecutionPolicy Bypass -File "App\MechanicCli.ps1" -Complaint "updates failing" -AllowAI

Unattended runs NEVER use the AI unless you pass -AllowAI. Typing that
switch is your approval to send scrubbed log evidence to the cloud. Think
twice on HIPAA/legal/CPA clients.

Areas for -Areas: Network, Printers, OfficeInstall, Updates, Power,
Performance, Disk, BlueScreen. Lookback: 7 (default), 30, or 0 for all time.

THE PROMISE
Read-only. It makes zero changes to the machine (its own report folder
aside). The "Everywhere I Looked" button lists every place it read, so you
can show the customer exactly what it did and didn't touch.
