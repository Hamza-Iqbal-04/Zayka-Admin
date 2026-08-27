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

:: Copy executable and companion spooler
copy /Y "%~dp0QorePrint.exe" "%INSTALL_DIR%\QorePrint.exe" >nul
if exist "%~dp0qore_spooler.ps1" copy /Y "%~dp0qore_spooler.ps1" "%INSTALL_DIR%\qore_spooler.ps1" >nul

:: Create invisible launcher script (0 = hidden window, set working directory)
echo Set oShell = CreateObject("WScript.Shell") > "%INSTALL_DIR%\run_silent.vbs"
echo oShell.CurrentDirectory = "%INSTALL_DIR%" >> "%INSTALL_DIR%\run_silent.vbs"
echo oShell.Run "QorePrint.exe", 0, False >> "%INSTALL_DIR%\run_silent.vbs"
echo Set oShell = Nothing >> "%INSTALL_DIR%\run_silent.vbs"

:: Register in Windows Startup registry using wscript.exe
reg add "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v "QorePrint" /t REG_SZ /d "wscript.exe \"%INSTALL_DIR%\run_silent.vbs\"" /f >nul

:: Start clean silent background instance
start "" wscript.exe "%INSTALL_DIR%\run_silent.vbs"

echo.
echo [SUCCESS] QorePrint is now running in the background!
echo - Connected to POS printers
echo - Starts automatically on Windows startup (100%% Invisible)
echo.
ping 127.0.0.1 -n 2 >nul 2>&1
exit
