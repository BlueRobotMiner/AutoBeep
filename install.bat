@echo off
:: install.bat — Double-click launcher for install.ps1
:: Runs the PowerShell installer with the correct execution policy.
:: UAC elevation is handled inside install.ps1 automatically.

title Web Auto Bleeper -- Plugin Installer

echo.
echo  Web Auto Bleeper -- DaVinci Resolve Plugin Installer
echo  ======================================================
echo.

:: Check that PowerShell is available
where powershell >nul 2>&1
if errorlevel 1 (
    echo  [ERR] PowerShell not found. Please install PowerShell 5.1 or later.
    echo.
    pause
    exit /b 1
)

:: Confirm install.ps1 is beside this .bat file
if not exist "%~dp0install.ps1" (
    echo  [ERR] install.ps1 not found in the same folder as this script.
    echo        Make sure all plugin files are in one directory.
    echo.
    pause
    exit /b 1
)

echo  Launching installer...
echo.

powershell.exe -NoProfile -ExecutionPolicy Bypass ^
    -File "%~dp0install.ps1"

echo.
if errorlevel 1 (
    echo  Installation encountered errors. See messages above.
) else (
    echo  Done. You can close this window.
)

echo.
pause
