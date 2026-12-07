@echo off
cd /d "%~dp0"
if not exist .venv\Scripts\python.exe (
  echo Run install.bat first.
  pause
  exit /b 1
)
title Secret Co Studio Control - close this window to turn it OFF
.venv\Scripts\python.exe studio_control.py
pause
