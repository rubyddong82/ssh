#Requires -Version 5.1
# Read-only checks: the setup script is parsed, never executed.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$setupPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'Setup-SshServer.ps1'
$tokens = $null
$parseErrors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($setupPath, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count -gt 0) { throw ($parseErrors | Out-String) }

foreach ($functionName in @('Enable-GlobalPasswordAuthentication', 'Read-NewAccountPassword')) {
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
Write-Host 'PASS: script parses; configuration editing is repeatable and preserves Match rules; password confirmation rejects empty or mismatched input.'
