@echo off
chcp 65001 >nul
set "BASE_DIR=%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%BASE_DIR%app\manager.ps1"
if errorlevel 1 (
    echo.
    echo [错误] 启动失败，请截图上述错误信息反馈。
    pause
)
