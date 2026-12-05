@echo off
setlocal
cd /d "%~dp0"
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0CrashLens.ps1" -AllLevels -PerLog 1500 -TotalLimit 50000 %*
if errorlevel 1 echo CrashLens ended with an error. Review the output above.
pause
