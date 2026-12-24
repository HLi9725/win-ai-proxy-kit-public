@echo off
setlocal
chcp 65001 >nul
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\menu.ps1" %*
if errorlevel 1 (
    echo.
    echo [ERROR] Script exited with an error. See details above.
    pause
)
endlocal
