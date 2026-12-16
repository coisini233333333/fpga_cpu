@echo off
setlocal
rem Prefer the repository virtual environment, then try the Windows Python launcher.
if exist "%~dp0..\.venv\Scripts\pythonw.exe" (
    start "" "%~dp0..\.venv\Scripts\pythonw.exe" "%~dp0fpga_gui.py"
    exit /b
)
py -3 "%~dp0fpga_gui.py"
if errorlevel 1 pause
