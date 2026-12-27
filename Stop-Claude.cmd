@echo off
setlocal
title Claude Code Sandbox - Stop
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Stop-Sandbox.ps1"
echo.
echo Sandbox stopped. Closing in 3 seconds...
timeout /t 3 >nul
exit /b 0
