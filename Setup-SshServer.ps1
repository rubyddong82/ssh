#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
Sets up Windows OpenSSH Server and a local password login.
.EXAMPLE
.\Setup-SshServer.cmd
.EXAMPLE
.\Setup-SshServer.cmd tony
.NOTES
Run locally in an elevated, 64-bit Windows PowerShell window.
Existing local accounts keep their current password and permissions.
#>
[CmdletBinding()]
param(
    [ValidatePattern('^[a-z][a-z0-9_-]{0,19}$')]
    [string]$UserName = 'sshuser'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# DISM's generic progress overlay can hide the useful setup messages in PowerShell 5.1.
$ProgressPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'SshServer.Common.ps1')

function Read-NewAccountPassword {
    $password = Read-Host 'Enter a password for the new account' -AsSecureString
    $confirmation = $null
    $firstPointer = [IntPtr]::Zero
    $secondPointer = [IntPtr]::Zero
    $accepted = $false
    try {
        if ($password.Length -eq 0) {
            throw 'A nonempty password is required. Run the script again.'
        }
        $confirmation = Read-Host 'Confirm the password' -AsSecureString
        $passwordsMatch = $password.Length -eq $confirmation.Length
        if ($passwordsMatch) {
            $firstPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($password)
            $secondPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($confirmation)
            for ($index = 0; $index -lt $password.Length; $index++) {
                if ([Runtime.InteropServices.Marshal]::ReadInt16($firstPointer, $index * 2) -ne
                    [Runtime.InteropServices.Marshal]::ReadInt16($secondPointer, $index * 2)) {
                    $passwordsMatch = $false
                }
            }
        }
        if (-not $passwordsMatch) {
            throw 'Passwords do not match. Run the script again.'
        }
        $accepted = $true
        return $password
    } finally {
        if ($firstPointer -ne [IntPtr]::Zero) {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($firstPointer)
        }
        if ($secondPointer -ne [IntPtr]::Zero) {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($secondPointer)
        }
        if ($null -ne $confirmation) { $confirmation.Dispose() }
        if (-not $accepted) { $password.Dispose() }
    }
}

function Enable-GlobalPasswordAuthentication {
    param([AllowEmptyString()][string]$ConfigText)

    # Edit only the global section; preserve per-user/group/address Match rules.
    $matchSection = [regex]::Match($ConfigText, '(?im)^[\t ]*Match[\t ]+')
    $globalText = $ConfigText
    $matchText = ''
    if ($matchSection.Success) {
        $globalText = $ConfigText.Substring(0, $matchSection.Index)
        $matchText = $ConfigText.Substring($matchSection.Index)
    }
    $globalText = [regex]::Replace(
        $globalText,
        '(?im)^[\t ]*PasswordAuthentication(?:[\t ]+|[\t ]*=[\t ]*)[^\r\n]*(?:\r?\n|$)',
        ''
    )
    return "PasswordAuthentication yes`r`n" + $globalText + $matchText
}

if ($env:OS -ne 'Windows_NT') {
    throw 'This script must run on the Windows PC you want to connect to.'
}
if (-not [Environment]::Is64BitProcess) {
    throw 'Open 64-bit Windows PowerShell as administrator and run the script again.'
}
Start-SshOperationLog -Operation Setup
try {
$UserName = $UserName.ToLowerInvariant()
Import-Module Microsoft.PowerShell.LocalAccounts

# Check accounts before changing the server. Never reset an existing password.
$account = Get-LocalUser | Where-Object { $_.Name -ieq $UserName }
if ($null -ne $account -and -not $account.Enabled) {
    throw "Local account '$UserName' is disabled. Choose a different -UserName or enable it yourself."
}
if ($null -eq $account) {
    Write-Host "Creating local account '$UserName'. Its password will not be saved in this script."
    $password = Read-NewAccountPassword
    try {
        $account = New-LocalUser -Name $UserName -Password $password -Description 'SSH login account'
        Register-SshSetupAccount -UserName $account.Name -Sid $account.SID.Value
    } finally {
        $password.Dispose()
    }
    # Resolve the built-in Users group by SID so this also works on non-English Windows.
    $usersGroup = Get-LocalGroup -SID 'S-1-5-32-545'
    Add-LocalGroupMember -Group $usersGroup -Member $account
} else {
    Write-Host "Reusing local account '$UserName'. Use its existing Windows password."
}

Write-SshStep 'Checking the Windows OpenSSH Server feature...'
$capability = Invoke-SshWindowsCapability -Operation Check
if ($capability.State -ne 'Installed') {
    Write-SshStep 'Installing OpenSSH Server using Windows servicing/Windows Update...'
    $installation = Invoke-SshWindowsCapability -Operation Install
    if ($installation.RestartNeeded) {
        throw 'Windows requires a restart. Restart this PC, then run this script again; the account will be reused.'
    }
}
Write-SshStep 'OpenSSH Server feature is installed. Configuring the service...'

$sshdExe = Join-Path $env:WINDIR 'System32\OpenSSH\sshd.exe'
if (-not (Test-Path -LiteralPath $sshdExe)) {
    throw "OpenSSH Server installation did not provide $sshdExe."
}
Set-Service -Name sshd -StartupType Automatic
Start-Service -Name sshd
$configPath = Join-Path $env:ProgramData 'ssh\sshd_config'
if (-not (Test-Path -LiteralPath $configPath)) {
    throw "The sshd service did not generate $configPath."
}

$originalText = [IO.File]::ReadAllText($configPath)
$updatedText = Enable-GlobalPasswordAuthentication -ConfigText $originalText
$backupPath = $null
try {
    if ($updatedText -cne $originalText) {
        $backupPath = "$configPath.backup.$([DateTime]::UtcNow.ToString('yyyyMMddHHmmssfffffff'))"
        Copy-Item -LiteralPath $configPath -Destination $backupPath
        [IO.File]::WriteAllText($configPath, $updatedText, [Text.UTF8Encoding]::new($false))
        Write-Host "SSH configuration backup: $backupPath"
    }

    & $sshdExe -t -f $configPath
    if ($LASTEXITCODE -ne 0) { throw 'sshd rejected the configuration.' }

    # Match rules can override global settings. Check the selected account too.
    $effectiveConfig = @(& $sshdExe -T -f $configPath -C "user=$UserName,host=localhost,addr=127.0.0.1")
    if ($LASTEXITCODE -ne 0) { throw 'Could not inspect the effective SSH configuration.' }
    if ($effectiveConfig -notcontains 'passwordauthentication yes') {
        throw 'An existing Match rule disables password authentication for this account.'
    }
    $authLine = @($effectiveConfig | Where-Object { $_ -match '^authenticationmethods ' })
    if ($authLine.Count -gt 0) {
        $methods = ($authLine[0] -replace '^authenticationmethods\s+', '') -split '\s+'
        if ($methods -notcontains 'any' -and $methods -notcontains 'password') {
            throw 'Existing AuthenticationMethods rules require more than a password. Review sshd_config.'
        }
    }
    if ($effectiveConfig -notcontains 'port 22') {
        throw 'This script expects SSH on port 22. Your existing server uses another port.'
    }
    Restart-Service -Name sshd
    (Get-Service -Name sshd).WaitForStatus('Running', [TimeSpan]::FromSeconds(20))
} catch {
    if ($null -ne $backupPath) {
        Copy-Item -LiteralPath $backupPath -Destination $configPath -Force
        Write-Warning 'Restored the previous SSH configuration.'
        try { Restart-Service -Name sshd } catch { Write-Warning $_.Exception.Message }
    }
    throw
}

Write-Host 'Allowing inbound SSH on TCP port 22 in Windows Firewall...'
$ruleName = 'OpenSSH-Server-In-TCP'
if (Get-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue) {
    Set-NetFirewallRule -Name $ruleName -Enabled True -Direction Inbound -Action Allow
    Get-NetFirewallRule -Name $ruleName | Get-NetFirewallPortFilter |
        Set-NetFirewallPortFilter -Protocol TCP -LocalPort 22
} else {
    New-NetFirewallRule -Name $ruleName -DisplayName 'OpenSSH Server (sshd)' `
        -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 | Out-Null
}

$listeners = @(Get-NetTCPConnection -State Listen -LocalPort 22 -ErrorAction SilentlyContinue)
if ($listeners.Count -eq 0) {
    throw 'No listener was found on port 22. Check ListenAddress in sshd_config and the sshd service logs.'
}

Write-Host "`nSSH server is running. Login account: $UserName"
$addresses = @(Get-NetIPAddress -AddressFamily IPv4 | Where-Object {
    $_.AddressState -eq 'Preferred' -and $_.IPAddress -notmatch '^(127\.|169\.254\.)'
} | Select-Object -ExpandProperty IPAddress -Unique)
Write-Host 'Local network connection commands (choose the address reachable from your other PC):'
foreach ($address in $addresses) { Write-Host "  ssh $UserName@$address" }
if ($addresses.Count -eq 0) { Write-Host '  No usable local IPv4 address found. Check ipconfig.' }

Write-Host "`nLooking up your public IPv4 address using api.ipify.org..."
try {
    $publicAddress = [string](Invoke-RestMethod -Uri 'https://api.ipify.org' -TimeoutSec 10)
    $publicAddress = $publicAddress.Trim()
    $parsedAddress = $null
    if (-not [Net.IPAddress]::TryParse($publicAddress, [ref]$parsedAddress) -or
        $parsedAddress.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork) {
        throw 'The IP lookup service did not return a valid IPv4 address.'
    }
    Write-Host "Public IPv4 address: $publicAddress"
    Write-Host "Internet connection command (requires router port forwarding to this PC):"
    Write-Host "  ssh $UserName@$publicAddress"
    Write-Host "If external port 2222 forwards to this PC's port 22:"
    Write-Host "  ssh -p 2222 $UserName@$publicAddress"
} catch {
    Write-Warning "SSH setup completed, but public IP lookup failed: $($_.Exception.Message)"
    Write-Host "Try later: Invoke-RestMethod -Uri 'https://api.ipify.org'"
}

$hostKeyPath = Join-Path $env:ProgramData 'ssh\ssh_host_ed25519_key.pub'
$sshKeygen = Join-Path $env:WINDIR 'System32\OpenSSH\ssh-keygen.exe'
if ((Test-Path -LiteralPath $hostKeyPath) -and (Test-Path -LiteralPath $sshKeygen)) {
    Write-Host "`nServer host key fingerprint (compare at the first connection):"
    & $sshKeygen -lf $hostKeyPath
}
Write-Host "`nUse the account password, not a Windows Hello PIN. Keep this PC awake."
Write-Host 'For different networks, configure router port forwarding or connect the machines using a VPN.'
Write-Host 'A public IP may belong to a VPN/proxy or carrier-grade NAT; public IP lookup does not open an internet route.'
} catch {
    Write-SshStep "ERROR: $($_.Exception.Message)"
    throw
} finally {
    Stop-Transcript | Out-Null
}
