@echo off
setlocal
title Claude Code Sandbox - Restore Backup
rem Drag and drop a .7z backup onto this file, or double-click to pick from the backups folder.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Restore-Sandbox.ps1" %*
set "RC=%ERRORLEVEL%"
echo.
if "%RC%"=="0" (echo Restore finished.) else (echo Restore did not complete (exit code %RC%).)
pause
exit /b %RC%
