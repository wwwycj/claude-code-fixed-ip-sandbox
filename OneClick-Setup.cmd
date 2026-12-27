@echo off
setlocal
title Claude Code Sandbox - One-Click Initial Setup
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\OneClick-Setup.ps1" %*
set "RC=%ERRORLEVEL%"
echo.
echo Setup script finished with exit code %RC%.
pause
exit /b %RC%
