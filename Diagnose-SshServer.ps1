#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
Collects SSH installation diagnostics without starting Windows servicing operations.
.EXAMPLE
.\Diagnose-SshServer.cmd
#>
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'SshServer.Common.ps1')
Assert-SshWindowsEnvironment
Start-SshOperationLog -Operation Diagnose
try {
    Write-SshStep 'Reading Windows version, service status, update policies and log tails. No installation or repair is started.'
    Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' |
        Select-Object ProductName, DisplayVersion, CurrentBuildNumber, UBR | Format-List | Out-Host

    Write-SshStep 'SSH binary and related services:'
    Write-Host ('sshd.exe exists: {0}' -f (Test-Path -LiteralPath (Join-Path $env:WINDIR 'System32\OpenSSH\sshd.exe')))
    Get-Service -Name sshd, wuauserv, bits, TrustedInstaller -ErrorAction SilentlyContinue |
        Select-Object Name, Status, StartType | Format-Table -AutoSize | Out-Host
    Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\OpenSSH' -ErrorAction SilentlyContinue |
        Select-Object DefaultShell | Format-List | Out-Host

    Write-SshStep 'Recent SSH service errors and listeners:'
    Get-WinEvent -LogName 'OpenSSH/Admin' -MaxEvents 12 -ErrorAction SilentlyContinue |
        Select-Object TimeCreated, Id, Message | Format-List | Out-Host
    Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
        Where-Object { $_.LocalPort -in @(22, 2222) } |
        Select-Object LocalAddress, LocalPort, OwningProcess | Format-Table -AutoSize | Out-Host

    Write-SshStep 'Servicing processes (CPU is cumulative, not proof of current activity):'
    Get-Process -Name TiWorker, TrustedInstaller, dism, DismHost -ErrorAction SilentlyContinue |
        Select-Object ProcessName, Id, CPU, StartTime | Format-Table -AutoSize | Out-Host

    Write-SshStep 'Common pending-restart markers:'
    foreach ($path in @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
    )) {
        Write-Host ('{0}: {1}' -f $path, (Test-Path -LiteralPath $path))
    }

    Write-SshStep 'Windows Update policies (an absent policy key is normal):'
    $policy = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' -ErrorAction SilentlyContinue
    if ($null -ne $policy) {
        $policy | Select-Object WUServer, WUStatusServer, DoNotConnectToWindowsUpdateInternetLocations | Format-List | Out-Host
    }
    $auPolicy = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' -ErrorAction SilentlyContinue
    if ($null -ne $auPolicy) { $auPolicy | Select-Object UseWUServer | Format-List | Out-Host }

    foreach ($relativePath in @('Logs\DISM\dism.log', 'Logs\CBS\CBS.log')) {
        $logPath = Join-Path $env:WINDIR $relativePath
        Write-SshStep "Last 80 lines of ${logPath}:"
        if (Test-Path -LiteralPath $logPath) {
            Get-Content -LiteralPath $logPath -Tail 80 | ForEach-Object { Write-Host $_ }
        } else {
            Write-Host 'Log file not found.'
        }
    }
    Write-SshStep 'Diagnostics finished. No capability query, install, uninstall or repair was started.'
} catch {
    Write-SshStep "ERROR: $($_.Exception.Message)"
    throw
} finally {
    Stop-Transcript | Out-Null
}
