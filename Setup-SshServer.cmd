@echo off
setlocal
set "SSH_SETUP_SCRIPT=%~dp0Setup-SshServer.ps1"
set "SSH_SETUP_USERNAME=%~1"
set "SSH_SETUP_PORT=%~2"
set "SSH_SETUP_POWERSHELL=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "SSH_SETUP_POWERSHELL=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
"%SSH_SETUP_POWERSHELL%" -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference = 'Stop'; $launchArguments = @('-NoProfile', '-NoExit', '-ExecutionPolicy', 'Bypass', '-File', ([char]34 + $env:SSH_SETUP_SCRIPT + [char]34)); if ($env:SSH_SETUP_USERNAME) { if ($env:SSH_SETUP_USERNAME -notmatch '^[a-z][a-z0-9_-]{0,19}$') { throw 'Use an account name of up to 20 letters, digits, underscores or hyphens, starting with a letter.' }; $launchArguments += @('-UserName', $env:SSH_SETUP_USERNAME) }; if ($env:SSH_SETUP_PORT) { if ($env:SSH_SETUP_PORT -notmatch '^[0-9]{1,5}$' -or [int]$env:SSH_SETUP_PORT -lt 1 -or [int]$env:SSH_SETUP_PORT -gt 65535) { throw 'Port must be a number from 1 to 65535.' }; $launchArguments += @('-Port', $env:SSH_SETUP_PORT) }; $null = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -Verb RunAs -ArgumentList $launchArguments"
if errorlevel 1 (
    echo Could not launch setup. Check the error above and accept the administrator prompt when retrying.
    pause
    exit /b 1
)
endlocal
