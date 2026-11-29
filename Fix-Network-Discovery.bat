@echo off
title Fix Windows Network Discovery (FDResPub / fdPHost)

:: Check for Administrator privileges
net session >nul 2>&1
if %errorLevel% neq 0 (
    echo Requesting Administrator privileges...
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

echo ======================================================================
echo   FIX WINDOWS NETWORK DISCOVERY (FDResPub / fdPHost)
echo ======================================================================
echo.
echo [1/3] Setting FDResPub to Automatic (Delayed Start) and fdPHost to Automatic...
sc.exe config FDResPub start= delayed-auto
sc.exe config fdPHost start= auto
echo.

echo [2/3] Restarting Network Discovery services...
powershell -NoProfile -ExecutionPolicy Bypass -Command "Restart-Service -Name fdPHost, FDResPub -Force; Start-Sleep -Seconds 2; Get-Service -Name fdPHost, FDResPub | Select-Object Name, Status, StartType | Format-Table -AutoSize"

echo [3/3] Checking Network Profiles (read-only)...
powershell -NoProfile -ExecutionPolicy Bypass -Command "Get-NetConnectionProfile | Select-Object InterfaceAlias, Name, NetworkCategory | Format-Table -AutoSize"

if exist "%~dp0Fix-Network-Discovery.local.bat" (
    call "%~dp0Fix-Network-Discovery.local.bat"
)

echo.
echo ======================================================================
echo   DONE! Go to File Explorer ^> Network and press F5 (wait ~10 seconds).
echo   (You can run this same .bat on any Windows 10/11 PC on your LAN.)
echo ======================================================================
echo.
pause
