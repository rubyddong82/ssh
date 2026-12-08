#Requires -Version 5.1
# Shared helpers. Loading this file defines functions without changing the PC.

function Write-SshStep {
    param([string]$Message)
    Write-Host ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message)
}

function Start-SshOperationLog {
    param([ValidateSet('Setup', 'Stop', 'Cleanup')][string]$Operation)
    $logDirectory = Join-Path $env:ProgramData 'rubyddong82\WindowsSshSetup\Logs'
    New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null
    $logPath = Join-Path $logDirectory "$Operation-$([DateTime]::Now.ToString('yyyyMMdd-HHmmss-fffffff')).log"
    Start-Transcript -LiteralPath $logPath -Force | Out-Null
    Write-SshStep "$Operation started. Log file: $logPath"
}

function Invoke-SshWindowsCapability {
    param([ValidateSet('Check', 'Install', 'Remove')][string]$Operation)
    Write-SshStep "Windows servicing: $Operation OpenSSH Server. This can take several minutes."
    $dismLog = Join-Path $env:WINDIR 'Logs\DISM\dism.log'
    Write-SshStep "Windows servicing log: $dismLog"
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
    $previousDismLine = ''
    try {
        while ($job.State -in @('NotStarted', 'Running')) {
            if ($timer.Elapsed.TotalSeconds - $lastReport -ge 10) {
                $lastReport = $timer.Elapsed.TotalSeconds
                Write-SshStep ("Windows servicing $Operation still running ({0:N0} seconds elapsed)." -f $lastReport)
                $latestDismLine = Get-Content -LiteralPath $dismLog -Tail 1 -ErrorAction SilentlyContinue
                if ($latestDismLine -and $latestDismLine -cne $previousDismLine) {
                    Write-Host "Latest system DISM entry: $latestDismLine"
                    $previousDismLine = $latestDismLine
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
