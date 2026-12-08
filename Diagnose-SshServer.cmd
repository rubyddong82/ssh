@echo off
setlocal
set "SSH_SETUP_SCRIPT=%~dp0Diagnose-SshServer.ps1"
set "SSH_SETUP_POWERSHELL=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "SSH_SETUP_POWERSHELL=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
"%SSH_SETUP_POWERSHELL%" -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference = 'Stop'; $launchArguments = @('-NoProfile', '-NoExit', '-ExecutionPolicy', 'Bypass', '-File', ([char]34 + $env:SSH_SETUP_SCRIPT + [char]34)); $null = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -Verb RunAs -ArgumentList $launchArguments"
if errorlevel 1 (
    echo Could not launch SSH diagnostics. Check the error above and accept the administrator prompt when retrying.
    pause
    exit /b 1
)
endlocal
