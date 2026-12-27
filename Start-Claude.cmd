@echo off
setlocal
title Claude Code Sandbox - One-Click Start
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\OneClick-Start.ps1" %*
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" (
    echo.
    echo Press any key to close this window...
    pause >nul
)
exit /b %RC%
