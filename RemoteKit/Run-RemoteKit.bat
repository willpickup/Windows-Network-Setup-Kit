@echo off
setlocal
set "SCRIPT_PS=%~dp0Setup-RemoteKit.ps1"

net session >nul 2>&1
if %errorLevel% neq 0 (
    echo Requesting Administrator privileges...
    powershell -NoProfile -Command "$ps = $env:SCRIPT_PS; Start-Process -FilePath 'powershell.exe' -WorkingDirectory \"$env:SystemRoot\System32\" -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File \"' + $ps + '\" -PauseOnExit') -Verb RunAs"
    exit /b
)

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_PS%"
set "PS_EXIT=%errorLevel%"
echo.
pause
exit /b %PS_EXIT%
