#Requires -Version 5.1
# Shared helpers. Loading this file defines functions without changing the PC.

function Write-SshStep {
    param([string]$Message)
    Write-Host ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message)
}

function Start-SshOperationLog {
    param([ValidateSet('Setup', 'Stop', 'Cleanup', 'Diagnose')][string]$Operation)
    $logDirectory = Join-Path $env:ProgramData 'rubyddong82\WindowsSshSetup\Logs'
    New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null
    $logPath = Join-Path $logDirectory "$Operation-$([DateTime]::Now.ToString('yyyyMMdd-HHmmss-fffffff')).log"
    Start-Transcript -LiteralPath $logPath -Force | Out-Null
    Write-SshStep "$Operation started. Log file: $logPath"
}

function Invoke-SshWindowsCapability {
    param(
        [ValidateSet('Check', 'Install', 'Remove')][string]$Operation,
        [ValidateRange(1, 7200)][int]$TimeoutSeconds = 600
    )
    Write-SshStep "Windows servicing: $Operation OpenSSH Server. This can take several minutes."
    $dismLog = Join-Path $env:WINDIR 'Logs\DISM\dism.log'
    $cbsLog = Join-Path $env:WINDIR 'Logs\CBS\CBS.log'
    Write-SshStep "Windows servicing log: $dismLog"
    Write-SshStep "Windows component servicing log: $cbsLog"
    Write-SshStep "Script wait limit: $TimeoutSeconds seconds. A running job alone does not prove installation progress."
    $job = Start-Job -ArgumentList $Operation -ScriptBlock {
        param($Action)
        $ErrorActionPreference = 'Stop'
        $ProgressPreference = 'SilentlyContinue'
        $name = 'OpenSSH.Server~~~~0.0.1.0'
        switch ($Action) {
            'Check' { Get-WindowsCapability -Online -Name $name }
            'Install' { Add-WindowsCapability -Online -Name $name }
            'Remove' { Remove-WindowsCapability -Online -Name $name }
        }
    }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $lastReport = -10.0
    $previousLogLines = @{}
    try {
        while ($job.State -in @('NotStarted', 'Running')) {
            if ($timer.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
                foreach ($logPath in @($dismLog, $cbsLog)) {
                    Write-Host "`nLast 30 lines of ${logPath}:"
                    Get-Content -LiteralPath $logPath -Tail 30 -ErrorAction SilentlyContinue | ForEach-Object { Write-Host $_ }
                }
                throw "Windows servicing $Operation exceeded the $TimeoutSeconds-second script wait limit. Its result is unknown; the Windows operation has NOT been cancelled. Do not start another setup/cleanup. Run Diagnose-SshServer.cmd and inspect the saved logs. If servicing remains stuck, save your work and restart Windows normally before retrying."
            }
            if ($timer.Elapsed.TotalSeconds - $lastReport -ge 10) {
                $lastReport = $timer.Elapsed.TotalSeconds
                Write-SshStep ("Windows servicing $Operation job has not returned ({0:N0} seconds elapsed)." -f $lastReport)
                foreach ($logPath in @($dismLog, $cbsLog)) {
                    $latestLine = Get-Content -LiteralPath $logPath -Tail 1 -ErrorAction SilentlyContinue
                    if ($latestLine -and $latestLine -cne $previousLogLines[$logPath]) {
                        Write-Host "Latest system log entry (${logPath}): $latestLine"
                        $previousLogLines[$logPath] = $latestLine
                    }
                }
            }
            Wait-Job -Job $job -Timeout 1 | Out-Null
        }
        $result = Receive-Job -Job $job -ErrorAction Stop
        if ($job.State -ne 'Completed') {
            throw "Windows servicing $Operation failed. Inspect $dismLog for details."
        }
        Write-SshStep "Windows servicing $Operation completed."
        return $result
    } finally {
        if ($job.State -notin @('NotStarted', 'Running')) {
            Remove-Job -Job $job
        } else {
            Write-Warning 'Windows servicing is still running in a background job. Do not start another setup or cleanup; use Get-Job to inspect it.'
        }
    }
}

function Assert-SshWindowsEnvironment {
    if ($env:OS -ne 'Windows_NT' -or -not [Environment]::Is64BitProcess) {
        throw 'Run this on the target Windows PC using 64-bit PowerShell as administrator.'
    }
}

function Get-SshPowerShellPath {
    foreach ($candidate in @(
        (Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe'),
        'C:\Tools\pwsh\pwsh.exe'
    )) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    # Use the actual packaged executable, not an alias in the installing user's profile.
    if (Get-Command Get-AppxPackage -ErrorAction SilentlyContinue) {
        $packages = @(Get-AppxPackage -Name Microsoft.PowerShell -ErrorAction SilentlyContinue | Sort-Object Version -Descending)
        foreach ($package in $packages) {
            if ($package.InstallLocation) {
                $candidate = Join-Path $package.InstallLocation 'pwsh.exe'
                if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
            }
        }
    }
    $fallback = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (Test-Path -LiteralPath $fallback -PathType Leaf) { return $fallback }
    throw 'No usable PowerShell executable was found for the SSH default shell.'
}

function Set-SshDefaultPowerShell {
    $shellPath = Get-SshPowerShellPath
    if (-not (Test-Path -LiteralPath 'HKLM:\SOFTWARE\OpenSSH')) {
        New-Item -Path 'HKLM:\SOFTWARE\OpenSSH' -Force | Out-Null
    }
    New-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -Value $shellPath -PropertyType String -Force | Out-Null
    Write-SshStep "New SSH sessions will use PowerShell: $shellPath"
    return $shellPath
}

function Register-SshSetupAccount {
    param([string]$UserName, [string]$Sid)
    # HKLM requires administrator access. Store identity only, never a password.
    $recordPath = "HKLM:\SOFTWARE\rubyddong82\WindowsSshSetup\Accounts\$Sid"
    New-Item -Path $recordPath -Force | Out-Null
    New-ItemProperty -LiteralPath $recordPath -Name UserName -Value $UserName -PropertyType String -Force | Out-Null
}

function Remove-SshSetupAccounts {
    param([string]$CurrentUserSid)
    $accountsPath = 'HKLM:\SOFTWARE\rubyddong82\WindowsSshSetup\Accounts'
    if (-not (Test-Path -LiteralPath $accountsPath)) {
        Write-Host 'No tracked setup accounts found. Existing and older untracked accounts are kept.'
        return
    }
    $accounts = @(Get-LocalUser)
    foreach ($record in @(Get-ChildItem -LiteralPath $accountsPath)) {
        $recordedName = (Get-ItemProperty -LiteralPath $record.PSPath -Name UserName).UserName
        $account = @($accounts | Where-Object { $_.SID.Value -eq $record.PSChildName })
        if ($account.Count -eq 0) {
            # The original account was already deleted; do not touch a replacement with the same name.
            Remove-Item -LiteralPath $record.PSPath
            continue
        }
        if ($account[0].Name -ine $recordedName -or $record.PSChildName -eq $CurrentUserSid) {
            Write-Warning "Keeping renamed or currently active account '$($account[0].Name)'. Its tracking record is retained."
            continue
        }
        Remove-LocalUser -SID $account[0].SID
        Remove-Item -LiteralPath $record.PSPath
        Write-Host "Removed setup-created account '$recordedName'. Its profile files are kept."
    }
    if (@(Get-ChildItem -LiteralPath $accountsPath).Count -eq 0) {
        Remove-Item -LiteralPath $accountsPath
    }
}

function Register-LegacySshSetupAccount {
    param([string]$UserName, [string]$CurrentUserSid)
    $account = Get-LocalUser | Where-Object { $_.Name -ieq $UserName }
    if ($null -eq $account) {
        Write-SshStep "Account '$UserName' is already absent."
        return
    }
    if ($account.SID.Value -eq $CurrentUserSid -or $account.Description -cne 'SSH login account') {
        throw "Account '$UserName' is the current user or does not have the earlier setup's 'SSH login account' description. It will not be deleted."
    }
    Register-SshSetupAccount -UserName $account.Name -Sid $account.SID.Value
}

function Disable-SshServer {
    $ruleName = 'OpenSSH-Server-In-TCP'
    if (Get-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue) {
        Disable-NetFirewallRule -Name $ruleName
    }
    $service = Get-Service -Name sshd -ErrorAction SilentlyContinue
    if ($null -ne $service) {
        Set-Service -Name sshd -StartupType Disabled
        Stop-Service -Name sshd
        $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(20))
    }
    Write-Host 'SSH is off: the sshd service is stopped, automatic startup is disabled, and the standard SSH firewall rule is disabled.'
}

function Uninstall-SshServer {
    param([string]$CurrentUserSid, [string]$LegacyUserName = '')
    Disable-SshServer
    if ($LegacyUserName) {
        Register-LegacySshSetupAccount -UserName $LegacyUserName -CurrentUserSid $CurrentUserSid
    }
    # Remove the login credentials before potentially slow Windows feature removal.
    Remove-SshSetupAccounts -CurrentUserSid $CurrentUserSid
    $capability = Invoke-SshWindowsCapability -Operation Check
    if ($capability.State -ne 'NotPresent') {
        $removal = Invoke-SshWindowsCapability -Operation Remove
        if ($removal.RestartNeeded) {
            Write-Warning 'Restart Windows to finish removing OpenSSH Server.'
        }
    }
    $ruleName = 'OpenSSH-Server-In-TCP'
    if (Get-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue) {
        Remove-NetFirewallRule -Name $ruleName
    }
    Write-Host 'Cleanup finished. The SSH client, server configuration/host keys, and user profile files are kept.'
    Write-Host 'Remove any router port forwarding separately. Run Setup-SshServer.cmd to install the server again.'
}
