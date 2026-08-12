@echo off
rem TMC2 Mechanic launcher - double-click me on the customer machine.
rem Asks for admin rights (recommended); still runs limited if declined.
setlocal
cd /d "%~dp0"

net session >nul 2>&1
if %errorlevel% equ 0 goto :run

echo Requesting administrator rights (recommended for full diagnostics)...
powershell -NoProfile -Command "try { Start-Process -FilePath '%~f0' -Verb RunAs -ErrorAction Stop; exit 0 } catch { exit 1 }"
if %errorlevel% equ 0 exit /b
echo Running WITHOUT administrator rights. Some checks will be limited.

:run
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0App\Mechanic.ps1"
