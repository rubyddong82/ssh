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
    [string]$UserName = 'sshuser',
    [ValidateRange(1, 65535)]
    [int]$Port = 22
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
    param([AllowEmptyString()][string]$ConfigText, [int]$Port = 22)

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
    $globalText = [regex]::Replace(
        $globalText,
        '(?im)^[\t ]*Port(?:[\t ]+|[\t ]*=[\t ]*)[^\r\n]*(?:\r?\n|$)',
        ''
    )
    return "PasswordAuthentication yes`r`nPort $Port`r`n" + $globalText + $matchText
}

function Test-SshPortAvailable {
    param([int]$Port, [int]$ServiceProcessId = 0)
    $listeners = @(Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue)
    if ($listeners.Count -gt 0) {
        return ($ServiceProcessId -gt 0 -and @($listeners | Where-Object { $_.OwningProcess -ne $ServiceProcessId }).Count -eq 0)
    }
    # WSL mirrored listeners and some reservations are invisible to the Windows TCP table.
    foreach ($address in @([Net.IPAddress]::Any, [Net.IPAddress]::IPv6Any)) {
        if ($address.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetworkV6 -and -not [Net.Sockets.Socket]::OSSupportsIPv6) { continue }
        $listener = [Net.Sockets.TcpListener]::new($address, $Port)
        try {
            $listener.Server.ExclusiveAddressUse = $true
            if ($address.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetworkV6) { $listener.Server.DualMode = $false }
            $listener.Start()
        } catch {
            return $false
        } finally {
            $listener.Stop()
        }
    }
    return $true
}

function Resolve-SshServerPort {
    param([int]$RequestedPort, [bool]$ExplicitPort, [int]$ServiceProcessId = 0)
    if (Test-SshPortAvailable -Port $RequestedPort -ServiceProcessId $ServiceProcessId) { return $RequestedPort }
    if (-not $ExplicitPort -and $RequestedPort -eq 22 -and (Test-SshPortAvailable -Port 2222 -ServiceProcessId $ServiceProcessId)) {
        Write-Warning 'Port 22 is occupied or unavailable (for example, WSL mirrored networking). Using port 2222 for Windows SSH.'
        return 2222
    }
    throw "TCP port $RequestedPort is unavailable. Choose a free port using -Port, or Setup-SshServer.cmd USERNAME PORT."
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

$sshdExe = Join-Path $env:WINDIR 'System32\OpenSSH\sshd.exe'
if ((Test-Path -LiteralPath $sshdExe) -and (Get-Service -Name sshd -ErrorAction SilentlyContinue)) {
    Write-SshStep 'Existing Windows OpenSSH server found. Reusing it without contacting Windows Update.'
} else {
    Write-SshStep 'Checking the Windows OpenSSH Server feature...'
    $capability = Invoke-SshWindowsCapability -Operation Check
    if ($capability.State -ne 'Installed') {
        Write-SshStep 'Installing OpenSSH Server using Windows servicing/Windows Update...'
        $installation = Invoke-SshWindowsCapability -Operation Install
        if ($installation.RestartNeeded) {
            throw 'Windows requires a restart. Restart this PC, then run this script again; the account will be reused.'
        }
    }
}
Write-SshStep 'OpenSSH Server feature is installed. Configuring the service...'

if (-not (Test-Path -LiteralPath $sshdExe)) {
    throw "OpenSSH Server installation did not provide $sshdExe."
}
$serviceInfo = Get-CimInstance Win32_Service -Filter 'Name="sshd"'
$serviceWasRunning = $serviceInfo.State -eq 'Running'
$Port = Resolve-SshServerPort -RequestedPort $Port -ExplicitPort $PSBoundParameters.ContainsKey('Port') -ServiceProcessId $serviceInfo.ProcessId
Write-SshStep "Configuring Windows SSH on TCP port $Port."
$configPath = Join-Path $env:ProgramData 'ssh\sshd_config'
if (-not (Test-Path -LiteralPath $configPath)) {
    $defaultConfig = Join-Path $env:WINDIR 'System32\OpenSSH\sshd_config_default'
    New-Item -ItemType Directory -Path (Split-Path $configPath -Parent) -Force | Out-Null
    Copy-Item -LiteralPath $defaultConfig -Destination $configPath
}
# Generate only missing host keys so configuration can be checked before first startup.
$sshKeygen = Join-Path $env:WINDIR 'System32\OpenSSH\ssh-keygen.exe'
& $sshKeygen -A
if ($LASTEXITCODE -ne 0) { throw 'Could not generate missing SSH host keys.' }

$originalText = [IO.File]::ReadAllText($configPath)
$updatedText = Enable-GlobalPasswordAuthentication -ConfigText $originalText -Port $Port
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
    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $effectiveConfig = @(& $sshdExe -T -f $configPath -C "user=$UserName,host=localhost,addr=127.0.0.1" 2>&1 | ForEach-Object { $_.ToString() })
        $effectiveExitCode = $LASTEXITCODE
        if ($effectiveExitCode -ne 0 -and ($effectiveConfig -match 'ga_init, unable to resolve user')) {
            Write-Warning 'Windows could not evaluate per-user group rules in this validation process. Checking global settings; verify any Match rules with an actual SSH login.'
            $effectiveConfig = @(& $sshdExe -T -f $configPath 2>&1 | ForEach-Object { $_.ToString() })
            $effectiveExitCode = $LASTEXITCODE
        }
    } finally {
        $ErrorActionPreference = $previousPreference
    }
    if ($effectiveExitCode -ne 0) {
        $effectiveConfig | ForEach-Object { Write-Host $_ }
        throw "Could not inspect the effective SSH configuration (sshd exit $effectiveExitCode)."
    }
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
    if ($effectiveConfig -notcontains "port $Port") {
        throw "The effective SSH configuration does not use the selected port $Port."
    }
    $sshShell = Set-SshDefaultPowerShell
    Set-Service -Name sshd -StartupType Automatic
    if ($serviceWasRunning) { Restart-Service -Name sshd } else { Start-Service -Name sshd }
    (Get-Service -Name sshd).WaitForStatus('Running', [TimeSpan]::FromSeconds(20))
} catch {
    if ($null -ne $backupPath) {
        Copy-Item -LiteralPath $backupPath -Destination $configPath -Force
        Write-Warning 'Restored the previous SSH configuration.'
        try {
            if ($serviceWasRunning) { Restart-Service -Name sshd } else { Stop-Service -Name sshd }
        } catch { Write-Warning $_.Exception.Message }
    }
    throw
}

Write-Host "Allowing inbound SSH on TCP port $Port in Windows Firewall..."
$ruleName = 'OpenSSH-Server-In-TCP'
if (Get-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue) {
    Set-NetFirewallRule -Name $ruleName -Enabled True -Direction Inbound -Action Allow -Profile Any
    Get-NetFirewallRule -Name $ruleName | Get-NetFirewallPortFilter |
        Set-NetFirewallPortFilter -Protocol TCP -LocalPort $Port
} else {
    New-NetFirewallRule -Name $ruleName -DisplayName 'OpenSSH Server (sshd)' `
        -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort $Port -Profile Any | Out-Null
}

$listeners = @(Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue)
if ($listeners.Count -eq 0) {
    throw "No listener was found on port $Port. Check ListenAddress in sshd_config and the sshd service logs."
}

Write-Host "`nSSH server is running. Login account: $UserName"
$addresses = @(Get-NetIPAddress -AddressFamily IPv4 | Where-Object {
    $_.AddressState -eq 'Preferred' -and $_.IPAddress -notmatch '^(127\.|169\.254\.)'
} | Select-Object -ExpandProperty IPAddress -Unique)
Write-Host 'Local network connection commands (choose the address reachable from your other PC):'
foreach ($address in $addresses) { Write-Host "  ssh -p $Port $UserName@$address" }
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
    Write-Host "Internet command (requires forwarding external TCP port $Port to this PC's port $Port):"
    Write-Host "  ssh -p $Port $UserName@$publicAddress"
    Write-Host 'If you choose a different external router port, use that external port with ssh -p.'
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
