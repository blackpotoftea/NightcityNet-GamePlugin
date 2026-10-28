@echo off
rem Double-click when NightCityNet does not work: checks every file it installed and where the game looks for them.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0NightCityNet-CheckInstall.ps1" %*
pause
