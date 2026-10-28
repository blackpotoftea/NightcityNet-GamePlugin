@echo off
rem Double-click after a crash: one zip of NightCityNet's logs and the game's crash report, on your Desktop.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0NightCityNet-CrashReport.ps1" %*
pause
