#Requires -Version 5.1
# Read-only checks: the setup script is parsed, never executed.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$setupPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'Setup-SshServer.ps1'
$tokens = $null
$parseErrors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($setupPath, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count -gt 0) { throw ($parseErrors | Out-String) }

foreach ($functionName in @('Enable-GlobalPasswordAuthentication', 'Read-NewAccountPassword', 'Resolve-SshServerPort')) {
    $definition = $ast.Find({
        param($node)
        $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $functionName
    }, $true)
    if ($null -eq $definition) { throw "Missing function: $functionName" }
    . ([scriptblock]::Create($definition.Extent.Text))
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

$cases = @(
    '',
    "# Default config`r`n#PasswordAuthentication yes`r`nSubsystem sftp sftp-server.exe`r`n",
    "PasswordAuthentication no`nPort 22`nPasswordAuthentication yes`n",
    "  passwordauthentication=no`r`nPort 22`r`n",
    "PasswordAuthentication no`nMatch User limited`n    PasswordAuthentication no`n",
    "Port 22`nMatch Address 10.0.0.0/8`n    PasswordAuthentication no`nMatch Group administrators`n    AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys`n"
)
foreach ($config in $cases) {
    $result = Enable-GlobalPasswordAuthentication -ConfigText $config
    Assert-True ($result.StartsWith("PasswordAuthentication yes`r`n")) 'Global password authentication was not enabled.'
    Assert-True ((Enable-GlobalPasswordAuthentication -ConfigText $result) -ceq $result) 'Repeated editing changed the config.'
    $section = [regex]::Match($config, '(?im)^[\t ]*Match[\t ]+')
    if ($section.Success) {
        $newSection = [regex]::Match($result, '(?im)^[\t ]*Match[\t ]+')
        Assert-True ($result.Substring($newSection.Index) -ceq $config.Substring($section.Index)) 'A Match section was modified.'
    }
}

$customPortConfig = Enable-GlobalPasswordAuthentication -ConfigText "Port 22`nPort 2022`nMatch Group administrators`n    AuthorizedKeysFile test`n" -Port 2222
Assert-True ($customPortConfig -match '(?m)^Port 2222\r?$') 'Custom port was not configured.'
Assert-True (@([regex]::Matches($customPortConfig, '(?m)^Port ')).Count -eq 1) 'Old global port directives were kept.'
Assert-True ((Enable-GlobalPasswordAuthentication -ConfigText $customPortConfig -Port 2222) -ceq $customPortConfig) 'Custom port configuration was not repeatable.'

function Test-SshPortAvailable {
    param([int]$Port, [int]$ServiceProcessId)
    return $script:availablePorts -contains $Port
}
$script:availablePorts = @(22, 2222)
Assert-True ((Resolve-SshServerPort -RequestedPort 22 -ExplicitPort $false) -eq 22) 'Available default port was changed.'
$script:availablePorts = @(2222)
Assert-True ((Resolve-SshServerPort -RequestedPort 22 -ExplicitPort $false) -eq 2222) 'Occupied default port did not fall back to 2222.'
$explicitPortRejected = $false
try { $null = Resolve-SshServerPort -RequestedPort 22 -ExplicitPort $true } catch { $explicitPortRejected = $true }
Assert-True $explicitPortRejected 'An explicitly requested unavailable port was silently changed.'
$script:availablePorts = @()
$unavailablePortsRejected = $false
try { $null = Resolve-SshServerPort -RequestedPort 22 -ExplicitPort $false } catch { $unavailablePortsRejected = $true }
Assert-True $unavailablePortsRejected 'Setup accepted a port when both defaults were unavailable.'

# Mock only password input; account creation and service changes are never called.
function Read-Host {
    param([string]$Prompt, [switch]$AsSecureString)
    if (-not $AsSecureString) { throw 'A password prompt was not secure.' }
    return $script:passwordInputs.Dequeue()
}
function Set-PasswordInputs {
    param([string[]]$Values)
    $script:passwordInputs = [Collections.Generic.Queue[Security.SecureString]]::new()
    foreach ($value in $Values) {
        $secure = [Security.SecureString]::new()
        foreach ($character in $value.ToCharArray()) { $secure.AppendChar($character) }
        $script:passwordInputs.Enqueue($secure)
    }
}

Set-PasswordInputs -Values @('Testing-only 123!', 'Testing-only 123!')
$password = Read-NewAccountPassword
Assert-True ($password -is [Security.SecureString] -and $password.Length -gt 0) 'Password was not returned securely.'
$password.Dispose()

foreach ($values in @(
    @('', 'unused'),
    @('Testing-only 123!', 'testing-only 123!'),
    @('longer', 'short')
)) {
    Set-PasswordInputs -Values $values
    $rejected = $false
    try {
        $unexpected = Read-NewAccountPassword
        $unexpected.Dispose()
    } catch {
        $rejected = $_.Exception.Message -match 'nonempty password|Passwords do not match'
    } finally {
        while ($script:passwordInputs.Count -gt 0) { $script:passwordInputs.Dequeue().Dispose() }
    }
    Assert-True $rejected 'An empty or mismatched password was accepted.'
}

# Inspect and exercise the launch command with process creation mocked: no UAC or setup.
$launcherPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'Setup-SshServer.cmd'
$launcherText = [IO.File]::ReadAllText($launcherPath)
$commandMatch = [regex]::Match($launcherText, '(?m)^"%SSH_SETUP_POWERSHELL%" -NoProfile -ExecutionPolicy Bypass -Command "([^\r\n]+)"\r?$')
Assert-True $commandMatch.Success 'Could not find the launcher PowerShell command.'
$launchCommand = [scriptblock]::Create($commandMatch.Groups[1].Value)
function Start-Process {
    param([string]$FilePath, [string]$Verb, [string[]]$ArgumentList)
    $script:launchRecord = @{ FilePath = $FilePath; Verb = $Verb; Arguments = $ArgumentList }
}
$previousPath = $env:SSH_SETUP_SCRIPT
$previousUserName = $env:SSH_SETUP_USERNAME
$previousPort = $env:SSH_SETUP_PORT
try {
    # Spaces and shell metacharacters must remain data, including quotes around the path.
    $env:SSH_SETUP_SCRIPT = "C:\folder with spaces & parentheses (test)\user's files\Setup-SshServer.ps1"
    $env:SSH_SETUP_USERNAME = ''
    $env:SSH_SETUP_PORT = ''
    & $launchCommand
    Assert-True ($script:launchRecord.Verb -eq 'RunAs') 'Launcher does not request elevation.'
    Assert-True ($script:launchRecord.Arguments[2] -eq '-ExecutionPolicy' -and $script:launchRecord.Arguments[3] -eq 'Bypass') 'Execution policy flags missing.'
    Assert-True ($script:launchRecord.Arguments -contains '-NoExit') 'Output window would close immediately.'
    Assert-True ($script:launchRecord.Arguments[5] -ceq ('"' + $env:SSH_SETUP_SCRIPT + '"')) 'Script path quoting was lost.'
    $env:SSH_SETUP_USERNAME = 'tony'
    & $launchCommand
    Assert-True ($script:launchRecord.Arguments[6] -eq '-UserName' -and $script:launchRecord.Arguments[7] -eq 'tony') 'Custom username was not forwarded.'
    $env:SSH_SETUP_PORT = '2222'
    & $launchCommand
    Assert-True ($script:launchRecord.Arguments[8] -eq '-Port' -and $script:launchRecord.Arguments[9] -eq '2222') 'Custom port was not forwarded.'
    foreach ($invalidPort in @('0', '65536', '22;anything')) {
        $env:SSH_SETUP_PORT = $invalidPort
        $invalidPortRejected = $false
        try { & $launchCommand } catch { $invalidPortRejected = $_.Exception.Message -like 'Port must be*' }
        Assert-True $invalidPortRejected 'Launcher accepted an invalid port.'
    }
    $env:SSH_SETUP_PORT = ''
    $env:SSH_SETUP_USERNAME = 'invalid name; anything'
    $invalidNameRejected = $false
    try { & $launchCommand } catch { $invalidNameRejected = $_.Exception.Message -like 'Use an account name*' }
    Assert-True $invalidNameRejected 'Launcher accepted an invalid account name.'

    foreach ($launcherName in @('Stop-SshServer', 'Cleanup-SshServer', 'Diagnose-SshServer')) {
        $env:SSH_SETUP_SCRIPT = "C:\folder with spaces\$launcherName.ps1"
        $env:SSH_SETUP_USERNAME = ''
        $lifecycleLauncher = [IO.File]::ReadAllText((Join-Path (Split-Path $PSScriptRoot -Parent) "$launcherName.cmd"))
        $lifecycleCommand = [regex]::Match($lifecycleLauncher, '(?m)^"%SSH_SETUP_POWERSHELL%" -NoProfile -ExecutionPolicy Bypass -Command "([^\r\n]+)"\r?$')
        Assert-True $lifecycleCommand.Success "Missing launch command for $launcherName."
        & ([scriptblock]::Create($lifecycleCommand.Groups[1].Value))
        Assert-True ($script:launchRecord.Verb -eq 'RunAs') "$launcherName does not request elevation."
        Assert-True ($script:launchRecord.Arguments[5] -ceq ('"' + $env:SSH_SETUP_SCRIPT + '"')) "$launcherName lost its script path."
        if ($launcherName -eq 'Cleanup-SshServer') {
            $env:SSH_SETUP_USERNAME = 'sshuser'
            & ([scriptblock]::Create($lifecycleCommand.Groups[1].Value))
            Assert-True ($script:launchRecord.Arguments[7] -eq 'sshuser') 'Legacy cleanup username was not forwarded.'
        }
    }
} finally {
    $env:SSH_SETUP_SCRIPT = $previousPath
    $env:SSH_SETUP_USERNAME = $previousUserName
    $env:SSH_SETUP_PORT = $previousPort
}
Write-Host 'PASS: script parses; configuration edits preserve Match rules; password confirmation is checked; launcher requests elevation and quotes paths correctly.'
