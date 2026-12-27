@echo off
setlocal
title Claude Code Sandbox - Doctor (Anonymized Report)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Doctor.ps1" %*
set "RC=%ERRORLEVEL%"
echo.
echo Doctor report script finished with exit code %RC%.
pause
exit /b %RC%
