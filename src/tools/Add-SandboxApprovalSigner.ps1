#Requires -RunAsAdministrator
<#
Inscribe (o retira) un administrador firmante adicional en Sandbox 01 y fija el umbral de firmas.
  Add-SandboxApprovalSigner.ps1 -PublicCertificatePath C:\ruta\admin2.cer
  Add-SandboxApprovalSigner.ps1 -RemoveThumbprint <HUELLA>
  Add-SandboxApprovalSigner.ps1 -Level2Threshold 2     # software (collector/Datalogic) exige 2 firmantes distintos
Solo certificados PUBLICOS. Ejecutar como administrador en el PC.
#>
[CmdletBinding()]
param(
    [string]$PublicCertificatePath,
    [string]$RemoveThumbprint,
    [ValidateRange(1, 5)][int]$Level1Threshold,
    [ValidateRange(1, 5)][int]$Level2Threshold
)
$ErrorActionPreference = 'Stop'
$base = Join-Path $env:ProgramData 'Kerma\component-updater'
$trustPath = Join-Path $base 'trust.json'
$signersDir = Join-Path $base 'signers'
if (-not (Test-Path -LiteralPath $trustPath)) { throw 'Run Register-SandboxComponentUpdater.ps1 first.' }
$trust = Get-Content -LiteralPath $trustPath -Raw | ConvertFrom-Json
if ($PublicCertificatePath) {
    $cert = New-Object Security.Cryptography.X509Certificates.X509Certificate2((Resolve-Path -LiteralPath $PublicCertificatePath).Path)
    try {
        if ($cert.HasPrivateKey) { throw 'Only the public certificate can be enrolled.' }
        $rsa = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($cert)
        if (-not $rsa) { throw 'Certificate has no RSA public key.' }
        try { if ($rsa.KeySize -lt 2048) { throw 'RSA key must be at least 2048 bits.' } } finally { $rsa.Dispose() }
        if (-not (Test-Path -LiteralPath $signersDir)) { New-Item -ItemType Directory -Path $signersDir | Out-Null }
        $dest = Join-Path $signersDir ($cert.Thumbprint.ToUpperInvariant() + '.cer')
        [IO.File]::WriteAllBytes($dest, $cert.RawData)
        Write-Host ('Signer enrolled: {0} ({1})' -f $cert.Thumbprint, $cert.Subject)
    } finally { $cert.Dispose() }
}
if ($RemoveThumbprint) {
    $file = Join-Path $signersDir ($RemoveThumbprint.ToUpperInvariant() + '.cer')
    if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force; Write-Host ('Signer removed: ' + $RemoveThumbprint) }
    else { Write-Warning 'Thumbprint not found in signers (the primary certificate is removed by re-running Register).' }
}
$thresholds = [ordered]@{ '1' = 1; '2' = 1 }
if ($trust.thresholds) { foreach ($p in $trust.thresholds.PSObject.Properties) { $thresholds[$p.Name] = [int]$p.Value } }
if ($PSBoundParameters.ContainsKey('Level1Threshold')) { $thresholds['1'] = $Level1Threshold }
if ($PSBoundParameters.ContainsKey('Level2Threshold')) { $thresholds['2'] = $Level2Threshold }
$count = 1 + @(Get-ChildItem -LiteralPath $signersDir -Filter '*.cer' -File -ErrorAction SilentlyContinue).Count
foreach ($level in @($thresholds.Keys)) {
    if ($thresholds[$level] -gt $count) { throw ('Threshold {0} for level {1} exceeds the {2} enrolled signers; enroll more first.' -f $thresholds[$level], $level, $count) }
}
$updated = [ordered]@{ approvalUri = $trust.approvalUri; certificateThumbprint = $trust.certificateThumbprint; thresholds = $thresholds }
$updated | ConvertTo-Json -Compress | Set-Content -LiteralPath $trustPath -Encoding ASCII
Write-Host ('Signers enrolled: {0}. Thresholds: level1={1}, level2={2}.' -f $count, $thresholds['1'], $thresholds['2'])
