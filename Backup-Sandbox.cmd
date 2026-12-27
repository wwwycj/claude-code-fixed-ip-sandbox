@echo off
setlocal
title Claude Code Sandbox - Encrypted Backup
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Backup-Sandbox.ps1" %*
set "RC=%ERRORLEVEL%"
echo.
if "%RC%"=="0" (echo Backup finished successfully.) else (echo Backup failed with exit code %RC%.)
pause
exit /b %RC%
