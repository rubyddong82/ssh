#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
Stops Windows SSH, disables startup, and disables its standard firewall rule.
.EXAMPLE
.\Stop-SshServer.cmd
#>
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'SshServer.Common.ps1')
Assert-SshWindowsEnvironment
Start-SshOperationLog -Operation Stop
try {
Write-SshStep 'Disabling the SSH service, startup, and standard firewall rule...'
Disable-SshServer
Write-Host 'Accounts and server installation are kept. Run Setup-SshServer.cmd to turn SSH on again.'
} catch {
    Write-SshStep "ERROR: $($_.Exception.Message)"
    throw
} finally {
    Stop-Transcript | Out-Null
}
