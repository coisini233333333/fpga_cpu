@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\program_hx7a75c.ps1"
set "program_result=%ERRORLEVEL%"
pause
exit /b %program_result%
