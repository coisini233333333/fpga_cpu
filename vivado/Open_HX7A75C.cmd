@echo off
rem Keep this window open until Vivado exits so the short drive stays available.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\scripts\open_hx7a75c.ps1"
if errorlevel 1 pause
