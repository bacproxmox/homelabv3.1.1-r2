@echo off
setlocal
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Push-Homelab-Path-To-GitHub-v2.ps1"
pause
