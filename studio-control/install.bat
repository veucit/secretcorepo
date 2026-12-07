@echo off
cd /d "%~dp0"
where py >nul 2>nul
if errorlevel 1 (
  echo Python is not installed. Get it from https://www.python.org/downloads/windows/
  echo During setup tick "Add python.exe to PATH", then run this again.
  pause
  exit /b 1
)
py -3 -m venv .venv
.venv\Scripts\python -m pip install --upgrade pip
.venv\Scripts\python -m pip install -r requirements.txt
if errorlevel 1 (
  echo Install failed - see the messages above.
  pause
  exit /b 1
)
echo Installing Windows OCR support (optional - only used to read long dropdown lists)...
.venv\Scripts\python -m pip install winsdk
if errorlevel 1 echo (OCR support did not install - everything else still works.)
echo.
echo Done. Double-click run.bat to start Studio Control.
pause
