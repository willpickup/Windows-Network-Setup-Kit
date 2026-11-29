@echo off
:: ==============================================================================
:: Launcher for Windows LAN Network & File Sharing Setup Tool
:: Automatically elevates to Administrator and runs NetworkSetup.ps1
:: ==============================================================================

title Starting LAN Network Setup Utility...

:: Check for Administrator privileges
net session >nul 2>&1
if %errorLevel% == 0 (
    goto :RunScript
) else (
    goto :Elevate
)

:Elevate
echo Requesting Administrator privileges...
powershell -Command "Start-Process cmd -ArgumentList '/c \"\"%~f0\"\"' -Verb RunAs"
exit /b

:RunScript
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0NetworkSetup.ps1"
if %errorLevel% neq 0 (
    echo.
    echo Script ended or encountered an issue.
    pause
)
