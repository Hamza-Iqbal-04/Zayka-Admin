@echo off
title QoreHardware Installer
echo ====================================================
echo   Setting up QoreHardware Bridge Service...
echo   (Thermal Printers + Physical Cash Drawer)
echo ====================================================

set INSTALL_DIR=%LOCALAPPDATA%\QoreHardware
if not exist "%INSTALL_DIR%" mkdir "%INSTALL_DIR%"

:: Kill any existing QorePrint or QoreHardware instance first
taskkill /F /IM QoreHardware.exe >nul 2>&1
taskkill /F /IM QorePrint.exe >nul 2>&1
ping 127.0.0.1 -n 2 >nul 2>&1

:: Clean up legacy QorePrint startup entry if present
reg delete "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v "QorePrint" /f >nul 2>&1

:: Copy QoreHardware.exe
if exist "%~dp0QoreHardware.exe" (
    echo [1/3] Copying QoreHardware.exe...
    copy /Y "%~dp0QoreHardware.exe" "%INSTALL_DIR%\QoreHardware.exe" >nul
) else if exist "%~dp0QorePrint.exe" (
    echo [1/3] Copying QorePrint.exe as QoreHardware.exe...
    copy /Y "%~dp0QorePrint.exe" "%INSTALL_DIR%\QoreHardware.exe" >nul
)

if exist "%~dp0qore_spooler.ps1" (
    copy /Y "%~dp0qore_spooler.ps1" "%INSTALL_DIR%\qore_spooler.ps1" >nul
)

:: Create invisible launcher script (0 = hidden window, set working directory)
echo [2/3] Configuring invisible background launcher...
echo Set oShell = CreateObject("WScript.Shell") > "%INSTALL_DIR%\run_silent.vbs"
echo oShell.CurrentDirectory = "%INSTALL_DIR%" >> "%INSTALL_DIR%\run_silent.vbs"
echo oShell.Run "QoreHardware.exe", 0, False >> "%INSTALL_DIR%\run_silent.vbs"
echo Set oShell = Nothing >> "%INSTALL_DIR%\run_silent.vbs"

:: Register in Windows Startup registry using wscript.exe
echo [3/3] Registering auto-start on Windows boot...
reg add "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v "QoreHardware" /t REG_SZ /d "wscript.exe \"%INSTALL_DIR%\run_silent.vbs\"" /f >nul

:: Start clean silent background instance
start "" wscript.exe "%INSTALL_DIR%\run_silent.vbs"
ping 127.0.0.1 -n 3 >nul 2>&1

:: Verify health endpoint responds
powershell -NoProfile -NonInteractive -Command "try { $r = Invoke-RestMethod http://127.0.0.1:18888/health -TimeoutSec 4; Write-Host ('[OK] QoreHardware v' + $r.version + ' multiPageSafe=' + $r.multiPageSafe + ' sliceSafe=' + $r.sliceSafe) } catch { Write-Host '[WARN] Agent did not answer /health yet. Wait 5 seconds and refresh POS.' }"

echo.
echo ====================================================
echo   [SUCCESS] QoreHardware is now active in the background!
echo   - Thermal Printers & Silent Receipt/KOT Printing
echo   - Electronic Cash Drawer (DK Port Solenoid Kick)
echo   - Starts automatically on Windows startup
echo ====================================================
echo.
ping 127.0.0.1 -n 3 >nul 2>&1
exit
