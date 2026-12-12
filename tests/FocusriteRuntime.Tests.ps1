$ErrorActionPreference = 'Stop'
$script:Lang = 'en'
$script:State = @{ NeedsRestart = $false }
$script:FixtureRoot = Join-Path ([IO.Path]::GetTempPath()) ('kerma-focusrite-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $script:FixtureRoot | Out-Null
$script:InstallerFixture = Join-Path $script:FixtureRoot 'source.exe'
[IO.File]::WriteAllBytes($script:InstallerFixture, [byte[]](1, 2, 3))
$env:KERMA_VCREDIST_X86_PATH = $script:InstallerFixture
$script:InstallerExitCode = 0
$script:InstalledRuntime = $true
$script:RuntimeVersion = '14.52.37025.0'

function L([string]$en, [string]$es) { return $en }
function Write-Warn([string]$message) { Write-Host "WARN: $message" }
function Get-KermaTemp([string]$name) { return (Join-Path $script:FixtureRoot $name) }
function Initialize-KermaDataDir { return $script:FixtureRoot }
function Invoke-Native([string]$exe, [string[]]$arguments) { return [pscustomobject]@{ ExitCode = 0; Text = '' } }
function Invoke-WebRequest { throw 'The test requires the explicit offline file path, not a download.' }
function Get-AuthenticodeSignature([string]$LiteralPath) {
    return [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = 'CN=Microsoft Corporation, O=Microsoft Corporation, C=US' } }
}
function Get-Item([string]$LiteralPath, [switch]$ErrorAction) {
    return [pscustomobject]@{ VersionInfo = [pscustomobject]@{
        ProductVersion = '14.52.37025.0'; CompanyName = 'Microsoft Corporation'
        ProductName = 'Microsoft Visual C++ Redistributable (x86)'
    } }
}
function Start-Process([string]$FilePath, [string]$ArgumentList, [switch]$Wait, [switch]$PassThru) {
    return [pscustomobject]@{ ExitCode = $script:InstallerExitCode }
}
function Get-ItemProperty([string]$LiteralPath, [switch]$ErrorAction) {
    return [pscustomobject]@{ Installed = if ($script:InstalledRuntime) { 1 } else { 0 }; Version = $script:RuntimeVersion }
}

$sourcePath = Join-Path (Split-Path -Parent $PSScriptRoot) 'src/sections/07-Programas.ps1'
$tokens = $null; $parseErrors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($sourcePath, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw "Source parse error: $($parseErrors[0])" }
$definition = $ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Install-FocusriteVCRedistX86' }, $true)
if (-not $definition) { throw 'Install-FocusriteVCRedistX86 was not found.' }
. ([scriptblock]::Create($definition.Extent.Text))

try {
    $script:InstallerExitCode = 0
    $result = Install-FocusriteVCRedistX86
    if ($result -ne 'Installed') { throw "Expected Installed; got '$result'." }

    $script:InstallerExitCode = 3010
    $script:State.NeedsRestart = $false
    $result = Install-FocusriteVCRedistX86
    if ($result -ne 'RestartRequired' -or -not $script:State.NeedsRestart) { throw '3010 must defer and request restart.' }

    $script:InstallerExitCode = 1638
    $script:InstalledRuntime = $true
    $script:RuntimeVersion = '14.52.37025.0'
    $result = Install-FocusriteVCRedistX86
    if ($result -ne 'AlreadyInstalled') { throw "Expected validated AlreadyInstalled; got '$result'." }

    $script:RuntimeVersion = '14.49.33519.0'
    $result = Install-FocusriteVCRedistX86
    if ($null -ne $result) { throw '1638 with an old runtime must fail verification.' }

    Write-Output 'Focusrite runtime fallback mocked checks passed.'
} finally {
    Remove-Item Env:\KERMA_VCREDIST_X86_PATH -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $script:FixtureRoot -Recurse -Force -ErrorAction SilentlyContinue
}
