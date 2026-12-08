#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
Uninstalls Windows OpenSSH Server and removes tracked setup-created accounts.
.EXAMPLE
.\Cleanup-SshServer.cmd
.EXAMPLE
.\Cleanup-SshServer.cmd sshuser
.NOTES
Keeps untracked accounts, profile files, server configuration, host keys, and the SSH client.
#>
[CmdletBinding()]
param(
    [ValidatePattern('^[a-z][a-z0-9_-]{0,19}$')]
    [string]$UserName = ''
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'SshServer.Common.ps1')
Assert-SshWindowsEnvironment
Start-SshOperationLog -Operation Cleanup
try {
Import-Module Microsoft.PowerShell.LocalAccounts
$currentUserSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
Write-SshStep 'Removing the SSH server and setup-created accounts/credentials...'
Uninstall-SshServer -CurrentUserSid $currentUserSid -LegacyUserName $UserName
} catch {
    Write-SshStep "ERROR: $($_.Exception.Message)"
    throw
} finally {
    Stop-Transcript | Out-Null
}
