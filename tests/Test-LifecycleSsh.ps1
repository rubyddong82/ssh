#Requires -Version 5.1
# All Windows mutations and job creation below are mocked. No elevation needed.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repositoryPath = Split-Path $PSScriptRoot -Parent
foreach ($path in [IO.Directory]::GetFiles($repositoryPath, '*.ps1')) {
    $tokens = $null
    $parseErrors = $null
    $null = [Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count -gt 0) { throw ($parseErrors | Out-String) }
}
. (Join-Path $repositoryPath 'SshServer.Common.ps1')

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}
function New-TestAccount {
    param([string]$Name, [string]$Sid, [string]$Description = 'SSH login account')
    return [pscustomobject]@{ Name = $Name; SID = [pscustomobject]@{ Value = $Sid }; Description = $Description }
}
function Reset-TestState {
    $script:events = [Collections.Generic.List[string]]::new()
    $script:records = @{}
    $script:accounts = @()
    $script:ruleExists = $true
    $script:serviceExists = $true
    $script:featureState = 'Installed'
    $script:failAccountRemoval = $false
    $script:jobState = 'Running'
    $script:jobThrows = $false
    $script:neverComplete = $false
}

# Registry/account mocks. The tracking records live only in an in-memory dictionary.
function Test-Path {
    param([string]$LiteralPath)
    return $script:records.Count -gt 0
}
function New-Item {
    param([string]$Path, [switch]$Force)
    $sid = $Path.Substring($Path.LastIndexOf('\') + 1)
    $script:records[$sid] = ''
}
function New-ItemProperty {
    param([string]$LiteralPath, [string]$Name, [string]$Value, [string]$PropertyType, [switch]$Force)
    Assert-True ($Name -eq 'UserName') 'Tracking attempted to store more than a username.'
    $sid = $LiteralPath.Substring($LiteralPath.LastIndexOf('\') + 1)
    $script:records[$sid] = $Value
}
function Get-ChildItem {
    param([string]$LiteralPath)
    foreach ($sid in @($script:records.Keys)) {
        [pscustomobject]@{ PSPath = "$LiteralPath\$sid"; PSChildName = $sid }
    }
}
function Get-ItemProperty {
    param([string]$LiteralPath, [string]$Name)
    $sid = $LiteralPath.Substring($LiteralPath.LastIndexOf('\') + 1)
    return [pscustomobject]@{ UserName = $script:records[$sid] }
}
function Remove-Item {
    param([string]$LiteralPath)
    Assert-True ($LiteralPath.StartsWith('HKLM:\SOFTWARE\rubyddong82\WindowsSshSetup\Accounts')) 'Cleanup tried to delete non-tracking data.'
    $sid = $LiteralPath.Substring($LiteralPath.LastIndexOf('\') + 1)
    $script:records.Remove($sid)
}
function Get-LocalUser { return $script:accounts }
function Remove-LocalUser {
    param($SID)
    if ($script:failAccountRemoval) { throw 'Simulated account deletion failure' }
    $script:events.Add("delete-account:$($SID.Value)")
    $script:accounts = @($script:accounts | Where-Object { $_.SID.Value -ne $SID.Value })
}

# Service and firewall mocks.
function Get-NetFirewallRule {
    [CmdletBinding()]
    param([string]$Name)
    if ($script:ruleExists) { return [pscustomobject]@{ Name = $Name } }
}
function Disable-NetFirewallRule { param([string]$Name) $script:events.Add('disable-firewall') }
function Remove-NetFirewallRule {
    param([string]$Name)
    $script:ruleExists = $false
    $script:events.Add('remove-firewall')
}
function Get-Service {
    [CmdletBinding()]
    param([string]$Name)
    if ($script:serviceExists) {
        $service = [pscustomobject]@{ Name = $Name }
        $service | Add-Member -MemberType ScriptMethod -Name WaitForStatus -Value {
            param($Status, $Timeout)
            $script:events.Add("wait:$Status")
        }
        return $service
    }
}
function Set-Service { param([string]$Name, [string]$StartupType) $script:events.Add("startup:$StartupType") }
function Stop-Service { param([string]$Name) $script:events.Add('stop-service') }

# Servicing runs inside a mocked job, not a real Windows installation process.
function Get-WindowsCapability {
    param([switch]$Online, [string]$Name)
    Assert-True ($Online -and $Name -eq 'OpenSSH.Server~~~~0.0.1.0') 'Servicing targeted a feature other than OpenSSH Server.'
    return [pscustomobject]@{ State = $script:featureState }
}
function Add-WindowsCapability {
    param([switch]$Online, [string]$Name)
    Assert-True ($Online -and $Name -eq 'OpenSSH.Server~~~~0.0.1.0') 'Install targeted a feature other than OpenSSH Server.'
    $script:featureState = 'Installed'
    return [pscustomobject]@{ RestartNeeded = $false }
}
function Remove-WindowsCapability {
    param([switch]$Online, [string]$Name)
    Assert-True ($Online -and $Name -eq 'OpenSSH.Server~~~~0.0.1.0') 'Removal targeted a feature other than OpenSSH Server.'
    $script:featureState = 'NotPresent'
    return [pscustomobject]@{ RestartNeeded = $false }
}
function Start-Job {
    param($ArgumentList, [scriptblock]$ScriptBlock)
    $script:events.Add("servicing:$ArgumentList")
    $result = & $ScriptBlock $ArgumentList
    return [pscustomobject]@{ State = $script:jobState; Operation = $ArgumentList; Result = $result }
}
function Wait-Job {
    param($Job, $Timeout)
    if ($script:neverComplete) { Start-Sleep -Milliseconds 1100 } else { $Job.State = 'Completed' }
}
function Get-Content {
    [CmdletBinding()]
    param([string]$LiteralPath, [int]$Tail)
    return 'Simulated servicing log entry'
}
function Receive-Job {
    [CmdletBinding()]
    param($Job)
    if ($script:jobThrows) { throw 'Simulated servicing failure' }
    return $Job.Result
}
function Remove-Job { param($Job) $script:events.Add('remove-job') }

Reset-TestState
Disable-SshServer
Assert-True (($script:events -join ',') -eq 'disable-firewall,startup:Disabled,stop-service,wait:Stopped') 'Stop did not disable access and startup before stopping the service.'
Assert-True ($script:featureState -eq 'Installed') 'Stop uninstalled the server.'
Reset-TestState
$script:serviceExists = $false
$script:ruleExists = $false
Disable-SshServer
Assert-True ($script:events.Count -eq 0) 'Stop was not repeatable with no service or firewall rule.'

Reset-TestState
$script:accounts = @(
    (New-TestAccount 'sshuser' 'sid-owned'),
    (New-TestAccount 'existing' 'sid-existing'),
    (New-TestAccount 'reused-name' 'sid-replacement'),
    (New-TestAccount 'renamed' 'sid-renamed'),
    (New-TestAccount 'current' 'sid-current')
)
Register-SshSetupAccount -UserName 'sshuser' -Sid 'sid-owned'
$script:records['sid-old-deleted'] = 'reused-name'
$script:records['sid-renamed'] = 'old-name'
$script:records['sid-current'] = 'current'
Remove-SshSetupAccounts -CurrentUserSid 'sid-current'
Assert-True (($script:events -join ',') -eq 'delete-account:sid-owned') 'Cleanup deleted an unowned, replacement, renamed, or current account.'
Assert-True ($script:records.ContainsKey('sid-current') -and $script:records.ContainsKey('sid-renamed')) 'Skipped accounts lost their tracking records.'
Assert-True (-not $script:records.ContainsKey('sid-old-deleted')) 'Stale account tracking was not removed.'

Reset-TestState
$script:accounts = @((New-TestAccount 'sshuser' 'sid-owned'))
Register-SshSetupAccount -UserName 'sshuser' -Sid 'sid-owned'
$script:failAccountRemoval = $true
$failureReported = $false
try { Remove-SshSetupAccounts -CurrentUserSid 'sid-current' } catch { $failureReported = $true }
Assert-True ($failureReported -and $script:records.ContainsKey('sid-owned')) 'Failed account deletion lost its tracking record.'

Reset-TestState
$script:accounts = @((New-TestAccount 'sshuser' 'sid-legacy'))
Uninstall-SshServer -CurrentUserSid 'sid-current' -LegacyUserName 'sshuser'
Assert-True ($script:featureState -eq 'NotPresent' -and -not $script:ruleExists) 'Cleanup did not uninstall the server and remove its firewall rule.'
Assert-True ($script:events -contains 'delete-account:sid-legacy') 'Explicit legacy account cleanup did not remove the account/credentials.'
Assert-True ($script:events.IndexOf('delete-account:sid-legacy') -lt $script:events.IndexOf('servicing:Check')) 'Credentials were left in place while waiting for Windows servicing.'
Assert-True ($script:records.Count -eq 0) 'Cleanup left completed account tracking behind.'
Uninstall-SshServer -CurrentUserSid 'sid-current'
Assert-True (@($script:events | Where-Object { $_ -eq 'servicing:Remove' }).Count -eq 1) 'Repeat cleanup tried to uninstall an absent feature.'

Reset-TestState
$script:featureState = 'NotPresent'
$null = Invoke-SshWindowsCapability -Operation Install
Assert-True ($script:featureState -eq 'Installed') 'Install worker did not dispatch the OpenSSH Server installation.'

foreach ($testCase in @(
    @{ Description = 'Pre-existing account'; Sid = 'sid-other' },
    @{ Description = 'SSH login account'; Sid = 'sid-current' }
)) {
    Reset-TestState
    $script:accounts = @((New-TestAccount 'sshuser' $testCase.Sid $testCase.Description))
    $rejected = $false
    try { Register-LegacySshSetupAccount -UserName 'sshuser' -CurrentUserSid 'sid-current' } catch { $rejected = $true }
    Assert-True ($rejected -and $script:records.Count -eq 0) 'Legacy opt-in adopted a pre-existing or current account.'
}

Reset-TestState
$script:jobThrows = $true
$servicingErrorReported = $false
try { $null = Invoke-SshWindowsCapability -Operation Check } catch { $servicingErrorReported = $_.Exception.Message -eq 'Simulated servicing failure' }
Assert-True ($servicingErrorReported -and $script:events -contains 'remove-job') 'A servicing failure was swallowed or its completed job leaked.'

Reset-TestState
$script:neverComplete = $true
$timeoutReported = $false
try {
    $null = Invoke-SshWindowsCapability -Operation Install -TimeoutSeconds 1
} catch {
    $timeoutReported = $_.Exception.Message -like '*script wait limit*NOT been cancelled*'
}
Assert-True $timeoutReported 'A running servicing job could keep the script waiting indefinitely.'
Assert-True ($script:events -notcontains 'remove-job') 'Timeout removed a job whose servicing operation might still be running.'
Write-Host 'PASS: scripts parse; stop preserves credentials; cleanup removes only owned accounts; legacy opt-in is guarded; servicing failures propagate.'
