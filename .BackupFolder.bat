@echo off
setlocal enabledelayedexpansion

:: ==================================================================
:: CONFIGURED SCRIPT PATH
:: This is the full, hardcoded path to your main backup PowerShell script.
set "BACKUP_SCRIPT_PATH=C:\Scripts\Backup_Whole_Directories\BackupFolder.ps1"
:: ==================================================================

:: 1. Check if the main PowerShell script exists
if not exist "%BACKUP_SCRIPT_PATH%" (
    echo ERROR: PowerShell script not found at the configured path:
    echo %BACKUP_SCRIPT_PATH%
    pause
    exit /b 1
)

:: 2. Get the current directory (this is what we will back up)
set "CURRENT_DIR=%CD%"

:: 3. Launch the PowerShell script
echo Launching backup for: %CURRENT_DIR%
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%BACKUP_SCRIPT_PATH%" -Pause

:: 4. Exit with the PowerShell script's exit code
set "EXIT_CODE=!ERRORLEVEL!"
endlocal
exit /b %EXIT_CODE%