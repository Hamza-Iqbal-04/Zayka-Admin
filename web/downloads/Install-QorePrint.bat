@echo off
title QorePrint Installer
echo ====================================================
echo   Setting up QorePrint Silent Print Service...
echo ====================================================

set INSTALL_DIR=%LOCALAPPDATA%\QorePrint
if not exist "%INSTALL_DIR%" mkdir "%INSTALL_DIR%"

:: Kill any existing instance first before overwriting
taskkill /F /IM QorePrint.exe >nul 2>&1
ping 127.0.0.1 -n 2 >nul 2>&1

:: If QorePrint.exe is in the current folder, copy it.
if exist "%~dp0QorePrint.exe" (
    echo [1/3] Copying QorePrint.exe...
    copy /Y "%~dp0QorePrint.exe" "%INSTALL_DIR%\QorePrint.exe" >nul
)

if exist "%~dp0qore_spooler.ps1" (
    copy /Y "%~dp0qore_spooler.ps1" "%INSTALL_DIR%\qore_spooler.ps1" >nul
)

:: Create invisible launcher script (0 = hidden window, set working directory)
echo [2/3] Configuring invisible background launcher...
echo Set oShell = CreateObject("WScript.Shell") > "%INSTALL_DIR%\run_silent.vbs"
echo oShell.CurrentDirectory = "%INSTALL_DIR%" >> "%INSTALL_DIR%\run_silent.vbs"
echo oShell.Run "QorePrint.exe", 0, False >> "%INSTALL_DIR%\run_silent.vbs"
echo Set oShell = Nothing >> "%INSTALL_DIR%\run_silent.vbs"

:: Register in Windows Startup registry using wscript.exe
echo [3/3] Registering auto-start on Windows boot...
reg add "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v "QorePrint" /t REG_SZ /d "wscript.exe \"%INSTALL_DIR%\run_silent.vbs\"" /f >nul

:: Start clean silent background instance
start "" wscript.exe "%INSTALL_DIR%\run_silent.vbs"

echo.
echo ====================================================
echo   [SUCCESS] QorePrint is now running in the background!
echo   - Connected to Thermal Printers
echo   - Starts automatically on Windows startup (100%% Invisible)
echo ====================================================
echo.
ping 127.0.0.1 -n 3 >nul 2>&1
exit
