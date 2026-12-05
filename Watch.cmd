@echo off
setlocal
cd /d "%~dp0"
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0CrashLens.ps1" -Watch %*
if errorlevel 1 echo CrashLens monitor ended with an error.
pause
