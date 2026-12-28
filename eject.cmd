@echo off
setlocal
set "EJECT_SCRIPT=%~dp0eject.ps1"
cd /d "%SystemDrive%\"
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%EJECT_SCRIPT%" %*
exit /b %ERRORLEVEL%
