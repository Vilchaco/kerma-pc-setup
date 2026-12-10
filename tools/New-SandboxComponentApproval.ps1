[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][ValidatePattern('^[0-9]+\.[0-9]+\.[0-9]+$')][string]$Version,
    [Parameter(Mandatory = $true)][ValidatePattern('^[A-Fa-f0-9 ]{40,64}$')][string]$CertificateThumbprint,
    [string]$DestinationPath = (Join-Path $PSScriptRoot '..\updates\sandbox')
)
$ErrorActionPreference = 'Stop'
$repo = 'Vilchaco/kerma-pc-setup'
$tag = 'v' + $Version
$assetName = 'Kerma_PC_Setup-v' + $Version + '.zip'
$release = Invoke-RestMethod -Uri ('https://api.github.com/repos/{0}/releases/tags/{1}' -f $repo, $tag) -UseBasicParsing -Headers @{ 'User-Agent' = 'Kerma-Sandbox-Approval' } -TimeoutSec 30
if ($release.tag_name -cne $tag -or $release.draft -or $release.prerelease) { throw 'The exact release must be published and stable before approval.' }
$asset = @($release.assets | Where-Object { $_.name -ceq $assetName })
if ($asset.Count -ne 1) { throw 'The exact setup ZIP was not found in the release.' }
$expectedUrl = 'https://github.com/{0}/releases/download/{1}/{2}' -f $repo, $tag, $assetName
if ($asset[0].browser_download_url -cne $expectedUrl) { throw 'Release asset URL does not match the approved GitHub release path.' }
$temp = Join-Path ([IO.Path]::GetTempPath()) ('kerma-approval-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $temp | Out-Null
try {
    $zip = Join-Path $temp $assetName
    Invoke-WebRequest -Uri $asset[0].browser_download_url -OutFile $zip -UseBasicParsing -TimeoutSec 180
    $hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($zip)
    try {
        $setupEntry = $archive.GetEntry('Kerma_PC_Setup/Kerma-PCSetup.ps1')
        $collectorEntry = $archive.GetEntry('Kerma_PC_Setup/Kerma-Status.ps1')
        if (-not $setupEntry -or -not $collectorEntry) { throw 'Release is missing the status collector or setup version file.' }
        $reader = New-Object IO.StreamReader($setupEntry.Open())
        try { $setupText = $reader.ReadToEnd() } finally { $reader.Dispose() }
        $versionMatch = [regex]::Match($setupText, '\$ScriptVersion\s*=\s*''([0-9]+\.[0-9]+\.[0-9]+)''')
        if (-not $versionMatch.Success -or $versionMatch.Groups[1].Value -ne $Version) { throw 'Release archive setup version does not match its tag.' }
        $contentStream = $collectorEntry.Open()
        try {
            $sha = [Security.Cryptography.SHA256]::Create()
            try { $collectorHash = ([BitConverter]::ToString($sha.ComputeHash($contentStream))).Replace('-', '') } finally { $sha.Dispose() }
        } finally { $contentStream.Dispose() }
    } finally { $archive.Dispose() }
    if ($asset[0].digest -and $asset[0].digest -match '^sha256:(.+)$' -and $Matches[1] -ne $hash.ToLowerInvariant()) {
        throw 'The downloaded release asset does not match GitHub SHA-256.'
    }
} finally { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }

$cert = Get-Item -LiteralPath ('Cert:\CurrentUser\My\' + ($CertificateThumbprint -replace '\s',''))
if (-not $cert.HasPrivateKey) { throw 'The selected certificate must have an RSA private key in the current user store.' }
$now = Get-Date
if ($now -lt $cert.NotBefore -or $now -gt $cert.NotAfter) { throw 'Signing certificate is outside its validity period.' }
$privateKey = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($cert)
if (-not $privateKey) { throw 'The selected certificate must have an RSA private key in the current user store.' }
if ($privateKey.KeySize -lt 2048) { $privateKey.Dispose(); throw 'Signing RSA key must be at least 2048 bits.' }
$privateKey.Dispose()
$manifest = [ordered]@{
    schema = 1
    component = 'sandbox-status-collector'
    version = $Version
    assetName = $assetName
    assetUrl = ('https://github.com/{0}/releases/download/{1}/{2}' -f $repo, $tag, $assetName)
    zipSha256 = $hash
    collectorSha256 = $collectorHash
}
$bytes = [Text.Encoding]::UTF8.GetBytes(($manifest | ConvertTo-Json -Compress))
$rsa = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($cert)
try { $signature = $rsa.SignData($bytes, [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1) }
finally { $rsa.Dispose() }
New-Item -ItemType Directory -Path $DestinationPath -Force | Out-Null
[IO.File]::WriteAllBytes((Join-Path $DestinationPath 'approved.json'), $bytes)
[IO.File]::WriteAllText((Join-Path $DestinationPath 'approved.sig'), [Convert]::ToBase64String($signature), [Text.Encoding]::ASCII)
Write-Host ('Signed approval generated for v{0}.' -f $Version)
Write-Host ('Submit {0}\approved.json and approved.sig in a reviewed PR.' -f (Resolve-Path $DestinationPath))
