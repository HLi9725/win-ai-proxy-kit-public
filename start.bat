@echo off
chcp 65001 >nul
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\menu.ps1" %*
if errorlevel 1 (
    echo.
    echo [错误] 运行异常，请查看上方提示信息。
    pause
)
endlocal
