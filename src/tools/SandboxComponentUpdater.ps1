# Sandbox pilot updater. This file is provisioned by Setup and runs as SYSTEM.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$data = Join-Path $env:ProgramData 'Kerma'
$base = Join-Path $data 'component-updater'
$log = Join-Path $base 'updater.log'
$script:securePathsValidated = $false
$trustedSids = @('S-1-5-18', 'S-1-5-32-544')
try { $trustedSids += @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | ForEach-Object { $_.SID.Value }) }
catch { throw 'Could not verify local administrator membership; refusing updater execution.' }
$writeRights = [Security.AccessControl.FileSystemRights]::WriteData -bor [Security.AccessControl.FileSystemRights]::AppendData -bor [Security.AccessControl.FileSystemRights]::WriteAttributes -bor [Security.AccessControl.FileSystemRights]::WriteExtendedAttributes -bor [Security.AccessControl.FileSystemRights]::CreateFiles -bor [Security.AccessControl.FileSystemRights]::CreateDirectories -bor [Security.AccessControl.FileSystemRights]::Delete -bor [Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles -bor [Security.AccessControl.FileSystemRights]::ChangePermissions -bor [Security.AccessControl.FileSystemRights]::TakeOwnership
function Assert-SecurePath([string]$path, [bool]$directory) {
    $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or ($directory -and -not $item.PSIsContainer) -or (-not $directory -and $item.PSIsContainer)) { throw ('Unsafe updater path: ' + $path) }
    $acl = Get-Acl -LiteralPath $path -ErrorAction Stop
    $owner = (New-Object Security.Principal.NTAccount($acl.Owner)).Translate([Security.Principal.SecurityIdentifier]).Value
    if ($trustedSids -notcontains $owner) { throw ('Untrusted owner on updater path: ' + $path) }
    foreach ($rule in $acl.Access) {
        if ($rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow) { continue }
        $sid = $rule.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value
        if ($trustedSids -notcontains $sid -and ([Security.AccessControl.FileSystemRights]$rule.FileSystemRights -band $writeRights)) { throw ('Untrusted write permission on updater path: ' + $path) }
    }
}
function Write-UpdateLog([string]$message) {
    try { Add-Content -LiteralPath $log -Value ('{0:u} {1}' -f (Get-Date), $message) -Encoding UTF8 } catch { }
}
function Stop-Update([string]$message) {
    Write-UpdateLog $message
    exit 1
}
function Save-InstalledState([string]$version, [string]$hash) {
    $stateFile = Join-Path $base 'installed.json'
    $stateBackup = Join-Path $base 'installed.json.previous'
    $stateTemp = Join-Path $base ('installed-' + [guid]::NewGuid() + '.tmp')
    try {
        ([ordered]@{ component = 'sandbox-status-collector'; version = $version; sha256 = $hash; updatedAt = (Get-Date).ToUniversalTime().ToString('o') } | ConvertTo-Json -Compress) | Set-Content -LiteralPath $stateTemp -Encoding ASCII
        if (Test-Path -LiteralPath $stateFile) { [IO.File]::Replace($stateTemp, $stateFile, $stateBackup) }
        else { [IO.File]::Move($stateTemp, $stateFile) }
    } finally {
        if (Test-Path -LiteralPath $stateTemp) { Remove-Item -LiteralPath $stateTemp -Force -ErrorAction SilentlyContinue }
    }
}

try {
    Assert-SecurePath $data $true
    Assert-SecurePath $base $true
    foreach ($protected in @((Join-Path $data 'pc.json'), (Join-Path $data 'Kerma-Status.ps1'), (Join-Path $base 'trust.json'), (Join-Path $base 'approval.cer'), (Join-Path $base 'installed.json'), (Join-Path $base 'installed.json.previous'), (Join-Path $base 'Kerma-Status.ps1.previous'), (Join-Path $base 'approved.json'), (Join-Path $base 'approved.sig'), (Join-Path $base 'updater.log'))) {
        if (Test-Path -LiteralPath $protected) { Assert-SecurePath $protected $false }
    }
    $script:securePathsValidated = $true
    $computer = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
    if ($computer.Name -ne 'KG-TBL-SBX-01') { exit 0 }

    $pcFile = Join-Path $data 'pc.json'
    if (-not (Test-Path -LiteralPath $pcFile -PathType Leaf)) { Stop-Update 'Sandbox identity file is missing.' }
    $pc = Get-Content -LiteralPath $pcFile -Raw | ConvertFrom-Json
    if ($pc.key -ne 'SBX01' -or $pc.game -ne 'sandbox' -or $pc.profile -ne 'Table') { Stop-Update 'Computer identity does not match Sandbox 01.' }

    $trustFile = Join-Path $base 'trust.json'
    if (-not (Test-Path -LiteralPath $trustFile -PathType Leaf)) { exit 0 }
    $trust = Get-Content -LiteralPath $trustFile -Raw | ConvertFrom-Json
    $approvalUri = [uri][string]$trust.approvalUri
    if ($approvalUri.Scheme -ne 'https' -or $approvalUri.Host -ne 'raw.githubusercontent.com' -or
        $approvalUri.AbsolutePath -ne '/Vilchaco/kerma-pc-setup/refs/heads/codex/sandbox-integrated-test/updates/sandbox/approved.json') {
        Stop-Update 'Approval manifest URL is invalid.'
    }
    $certPath = Join-Path $base 'approval.cer'
    if (-not (Test-Path -LiteralPath $certPath -PathType Leaf)) { Stop-Update 'Approval signing certificate is missing.' }
    $cert = New-Object Security.Cryptography.X509Certificates.X509Certificate2($certPath)
    if ($cert.Thumbprint -ne [string]$trust.certificateThumbprint) { Stop-Update 'Approval signing certificate thumbprint does not match the enrolled value.' }
    $now = Get-Date
    if ($now -lt $cert.NotBefore -or $now -gt $cert.NotAfter) { Stop-Update 'Approval signing certificate is outside its validity period.' }

    $manifestPath = Join-Path $base 'approved.json'
    $signaturePath = Join-Path $base 'approved.sig'
    Invoke-WebRequest -Uri $approvalUri -OutFile $manifestPath -UseBasicParsing -TimeoutSec 30 -ErrorAction Stop
    Invoke-WebRequest -Uri ([uri]($approvalUri.AbsoluteUri -replace 'approved\.json$', 'approved.sig')) -OutFile $signaturePath -UseBasicParsing -TimeoutSec 30 -ErrorAction Stop
    $manifestBytes = [IO.File]::ReadAllBytes($manifestPath)
    $signature = [Convert]::FromBase64String(([IO.File]::ReadAllText($signaturePath)).Trim())
    $rsa = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($cert)
    if (-not $rsa.VerifyData([byte[]]$manifestBytes, $signature,
            [Security.Cryptography.HashAlgorithmName]::SHA256,
            [Security.Cryptography.RSASignaturePadding]::Pkcs1)) {
        Stop-Update 'Approval manifest signature is invalid.'
    }

    $manifestText = [Text.Encoding]::UTF8.GetString($manifestBytes)
    $approval = $manifestText | ConvertFrom-Json
    if ($approval.schema -ne 1 -or $approval.component -ne 'sandbox-status-collector' -or
        $approval.assetName -notmatch '^Kerma_PC_Setup-v[0-9]+\.[0-9]+\.[0-9]+\.zip$' -or
        $approval.version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+$' -or
        $approval.zipSha256 -notmatch '^[A-Fa-f0-9]{64}$' -or
        $approval.collectorSha256 -notmatch '^[A-Fa-f0-9]{64}$') {
        Stop-Update 'Approval manifest has unsupported fields.'
    }
    $expectedUrl = 'https://github.com/Vilchaco/kerma-pc-setup/releases/download/v{0}/{1}' -f $approval.version, $approval.assetName
    if ([string]$approval.assetUrl -cne $expectedUrl) { Stop-Update 'Approved asset URL does not match its version.' }

    $target = Join-Path $data 'Kerma-Status.ps1'
    if (-not (Test-Path -LiteralPath $target -PathType Leaf)) { Stop-Update 'Status collector is not installed.' }
    $approvedVersion = [version]$approval.version
    if ([version]$pc.script_version -ge $approvedVersion) { exit 0 }
    $stateFile = Join-Path $base 'installed.json'
    $installed = $null
    if (Test-Path -LiteralPath $stateFile -PathType Leaf) {
        try { $installed = Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json } catch { Stop-Update 'Installed component state is invalid.' }
        if ($installed.component -ne 'sandbox-status-collector' -or
            $installed.version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+$' -or
            $installed.sha256 -notmatch '^[A-Fa-f0-9]{64}$') { Stop-Update 'Installed component state has unsupported fields.' }
    }
    if ($installed -and [version]$installed.version -gt $approvedVersion) { exit 0 }
    $approvedHash = $approval.collectorSha256.ToUpperInvariant()
    $currentHash = (Get-FileHash -LiteralPath $target -Algorithm SHA256 -ErrorAction Stop).Hash
    if ($currentHash -eq $approvedHash) {
        if (-not $installed -or [version]$installed.version -lt $approvedVersion) {
            Save-InstalledState ([string]$approval.version) $approvedHash
            Write-UpdateLog ('Approved collector hash already present; recorded version {0} without replacing the file.' -f $approval.version)
        }
        exit 0
    }

    $stage = Join-Path $base ('stage-' + [guid]::NewGuid())
    $zipPath = Join-Path $stage $approval.assetName
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    try {
        Invoke-WebRequest -Uri $expectedUrl -OutFile $zipPath -UseBasicParsing -TimeoutSec 180 -ErrorAction Stop
        $actualHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256 -ErrorAction Stop).Hash
        if ($actualHash -ne $approval.zipSha256.ToUpperInvariant()) { Stop-Update 'Release archive SHA-256 does not match the signed approval.' }

        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $archive = [IO.Compression.ZipFile]::OpenRead($zipPath)
        try {
            $setupEntry = $archive.GetEntry('Kerma_PC_Setup/Kerma-PCSetup.ps1')
            $entry = $archive.GetEntry('Kerma_PC_Setup/Kerma-Status.ps1')
            if (-not $setupEntry -or -not $entry) { Stop-Update 'Approved release does not contain the required setup files.' }
            $setupReader = New-Object IO.StreamReader($setupEntry.Open())
            try { $setupText = $setupReader.ReadToEnd() } finally { $setupReader.Dispose() }
            $setupVersionMatch = [regex]::Match($setupText, '\$ScriptVersion\s*=\s*''([0-9]+\.[0-9]+\.[0-9]+)''')
            if (-not $setupVersionMatch.Success -or [version]$setupVersionMatch.Groups[1].Value -ne $approvedVersion) {
                Stop-Update 'Setup version in the release archive does not match the approved version.'
            }
            $stream = $entry.Open()
            try {
                $file = [IO.File]::Create((Join-Path $stage 'Kerma-Status.ps1'))
                try { $stream.CopyTo($file) } finally { $file.Dispose() }
            } finally { $stream.Dispose() }
        } finally { $archive.Dispose() }

        $stagedFile = Join-Path $stage 'Kerma-Status.ps1'
        $stagedHash = (Get-FileHash -LiteralPath $stagedFile -Algorithm SHA256 -ErrorAction Stop).Hash
        if ($stagedHash -ne $approval.collectorSha256.ToUpperInvariant()) { Stop-Update 'Status collector hash does not match the signed approval.' }
        $parserErrors = $null
        $tokens = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($stagedFile, [ref]$tokens, [ref]$parserErrors)
        if ($parserErrors.Count) { Stop-Update 'Status collector failed PowerShell syntax validation.' }
        if ([version]$pc.script_version -gt $approvedVersion) { exit 0 }
        $probeOut = Join-Path $stage 'probe.out'
        $probeErr = Join-Path $stage 'probe.err'
        $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $probeArgs = '-NoProfile -ExecutionPolicy Bypass -File "{0}" -Print -NoSend -Lang es' -f $stagedFile
        $probe = Start-Process -FilePath $psExe -ArgumentList $probeArgs -Wait -PassThru -WindowStyle Hidden -RedirectStandardOutput $probeOut -RedirectStandardError $probeErr
        if ($probe.ExitCode -ne 0) { Stop-Update 'Status collector safe-mode probe failed; current collector was kept.' }
        $backup = Join-Path $base 'Kerma-Status.ps1.previous'
        if (Test-Path -LiteralPath $backup) { Remove-Item -LiteralPath $backup -Force }
        [IO.File]::Replace($stagedFile, $target, $backup)
        try {
            Save-InstalledState ([string]$approval.version) $approvedHash
        } catch {
            if (Test-Path -LiteralPath $backup) {
                $rollbackBackup = Join-Path $base ('rollback-' + [guid]::NewGuid() + '.tmp')
                try { [IO.File]::Replace($backup, $target, $rollbackBackup) }
                finally { if (Test-Path -LiteralPath $rollbackBackup) { Remove-Item -LiteralPath $rollbackBackup -Force -ErrorAction SilentlyContinue } }
            }
            throw
        }
        Write-UpdateLog ('Updated sandbox-status-collector to {0} from approved release.' -f $approval.version)
    } finally {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    }
} catch {
    if ($script:securePathsValidated) { Write-UpdateLog ('Update failed: ' + $_.Exception.Message) }
    exit 1
} finally {
    if ($rsa) { $rsa.Dispose() }
    if ($cert) { $cert.Dispose() }
}
