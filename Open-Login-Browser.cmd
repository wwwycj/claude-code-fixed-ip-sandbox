@echo off
setlocal
title Claude Code Sandbox - Clean OAuth Login Browser
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Start-CleanLoginBrowser.ps1" %*
set "RC=%ERRORLEVEL%"
echo.
if "%RC%"=="0" (echo Press any key to close this launcher window (the browser stays open).) else (echo Launcher failed with exit code %RC%.)
pause >nul
exit /b %RC%
