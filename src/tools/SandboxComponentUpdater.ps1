# Sandbox pilot updater. This file is provisioned by Setup and runs as SYSTEM.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$data = Join-Path $env:ProgramData 'Kerma'
$base = Join-Path $data 'component-updater'
$log = Join-Path $base 'updater.log'
$stagedDir = Join-Path $data 'wallpaper'
$streamDeckDir = Join-Path $data 'streamdeck'
$script:securePathsValidated = $false
$script:componentMode = $false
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
    # Inside the component loop a stop only fails that component; the loop logs it and continues.
    if ($script:componentMode) { throw $message }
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
function Save-WallpaperState([string]$version, [string]$hash) {
    $stateFile = Join-Path $base 'installed-wallpaper.json'
    $stateBackup = Join-Path $base 'installed-wallpaper.json.previous'
    $stateTemp = Join-Path $base ('installed-wallpaper-' + [guid]::NewGuid() + '.tmp')
    try {
        ([ordered]@{ component = 'wallpaper-template'; version = $version; sha256 = $hash; updatedAt = (Get-Date).ToUniversalTime().ToString('o') } | ConvertTo-Json -Compress) | Set-Content -LiteralPath $stateTemp -Encoding ASCII
        if (Test-Path -LiteralPath $stateFile) { [IO.File]::Replace($stateTemp, $stateFile, $stateBackup) }
        else { [IO.File]::Move($stateTemp, $stateFile) }
    } finally {
        if (Test-Path -LiteralPath $stateTemp) { Remove-Item -LiteralPath $stateTemp -Force -ErrorAction SilentlyContinue }
    }
}
function Test-ManifestText([object]$value, [string]$pattern) {
    return (($value -is [string]) -and ($value -match $pattern))
}
function Test-ReleaseUrl([object]$item) {
    $expectedUrl = 'https://github.com/Vilchaco/kerma-pc-setup/releases/download/v{0}/{1}' -f $item.version, $item.assetName
    return ([string]$item.assetUrl -ceq $expectedUrl)
}
function Test-CollectorFields([object]$item) {
    return ((Test-ManifestText $item.assetName '^Kerma_PC_Setup-v[0-9]+\.[0-9]+\.[0-9]+\.zip$') -and
        (Test-ManifestText $item.version '^[0-9]+\.[0-9]+\.[0-9]+$') -and
        (Test-ManifestText $item.zipSha256 '^[A-Fa-f0-9]{64}$') -and
        (Test-ManifestText $item.collectorSha256 '^[A-Fa-f0-9]{64}$'))
}
function Test-WallpaperFields([object]$item) {
    return ((Test-ManifestText $item.assetName '^Kerma_PC_Setup-v[0-9]+\.[0-9]+\.[0-9]+\.zip$') -and
        (Test-ManifestText $item.version '^[0-9]+\.[0-9]+\.[0-9]+$') -and
        (Test-ManifestText $item.zipSha256 '^[A-Fa-f0-9]{64}$') -and
        ($item.entry -is [string]) -and ($item.entry -ceq 'Kerma_PC_Setup/assets/wallpaper/base.jpg') -and
        (Test-ManifestText $item.entrySha256 '^[A-Fa-f0-9]{64}$'))
}
$script:wallpaperBranchUrl = 'https://raw.githubusercontent.com/Vilchaco/kerma-pc-setup/refs/heads/codex/sandbox-integrated-test/assets/wallpaper/base.jpg'
function Test-WallpaperBranchFields([object]$item) {
    return ((Test-ManifestText $item.version '^[0-9]+\.[0-9]+\.[0-9]+$') -and
        (Test-ManifestText $item.sha256 '^[A-Fa-f0-9]{64}$') -and
        ($item.assetUrl -is [string]) -and ($item.assetUrl -ceq $script:wallpaperBranchUrl))
}
function Update-StatusCollector([object]$approval) {
    $expectedUrl = 'https://github.com/Vilchaco/kerma-pc-setup/releases/download/v{0}/{1}' -f $approval.version, $approval.assetName
    $target = Join-Path $data 'Kerma-Status.ps1'
    if (-not (Test-Path -LiteralPath $target -PathType Leaf)) { Stop-Update 'Status collector is not installed.' }
    $approvedVersion = [version]$approval.version
    if ([version]$pc.script_version -ge $approvedVersion) { return }
    $stateFile = Join-Path $base 'installed.json'
    $installed = $null
    if (Test-Path -LiteralPath $stateFile -PathType Leaf) {
        try { $installed = Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json } catch { Stop-Update 'Installed component state is invalid.' }
        if ($installed.component -ne 'sandbox-status-collector' -or
            $installed.version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+$' -or
            $installed.sha256 -notmatch '^[A-Fa-f0-9]{64}$') { Stop-Update 'Installed component state has unsupported fields.' }
    }
    if ($installed -and [version]$installed.version -gt $approvedVersion) { return }
    $approvedHash = $approval.collectorSha256.ToUpperInvariant()
    $currentHash = (Get-FileHash -LiteralPath $target -Algorithm SHA256 -ErrorAction Stop).Hash
    if ($currentHash -eq $approvedHash) {
        if (-not $installed -or [version]$installed.version -lt $approvedVersion) {
            Save-InstalledState ([string]$approval.version) $approvedHash
            Write-UpdateLog ('Approved collector hash already present; recorded version {0} without replacing the file.' -f $approval.version)
        }
        return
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
        if ([version]$pc.script_version -gt $approvedVersion) { return }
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
}
function Reset-WallpaperAcl {
    # Un archivo movido dentro del volumen conserva los permisos de su origen (carpeta solo SYSTEM/Administradores).
    # Se restablecen los heredados de la carpeta del fondo para que el aplicador de usuario pueda leerlo.
    foreach ($name in @('wallpaper-base.jpg', 'wallpaper-base.jpg.previous')) {
        $path = Join-Path $stagedDir $name
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $output = & icacls.exe $path /reset 2>&1
            if ($LASTEXITCODE -ne 0) { throw ('Could not reset permissions on {0}: {1}' -f $path, ($output -join ' ')) }
        }
    }
}
function Publish-WallpaperFile([string]$extracted, [string]$version, [string]$entrySha) {
    $stagedFile = Join-Path $stagedDir 'wallpaper-base.jpg'
    $stagedBackup = Join-Path $stagedDir 'wallpaper-base.jpg.previous'
    $extractedHash = (Get-FileHash -LiteralPath $extracted -Algorithm SHA256 -ErrorAction Stop).Hash
    if ($extractedHash -ne $entrySha) { Stop-Update 'Wallpaper template SHA-256 does not match the signed approval.' }
    $bytes = [IO.File]::ReadAllBytes($extracted)
    if ($bytes.Length -lt 3 -or $bytes[0] -ne 0xFF -or $bytes[1] -ne 0xD8 -or $bytes[2] -ne 0xFF) { Stop-Update 'Wallpaper template is not a JPEG file.' }
    Add-Type -AssemblyName System.Drawing
    $image = [System.Drawing.Image]::FromFile($extracted)
    try {
        if ($image.Width -ne 1920 -or $image.Height -ne 1080) { Stop-Update 'Wallpaper template dimensions must be 1920x1080.' }
    } finally { $image.Dispose() }

    if (Test-Path -LiteralPath $stagedBackup) { Remove-Item -LiteralPath $stagedBackup -Force }
    $hadPrevious = Test-Path -LiteralPath $stagedFile -PathType Leaf
    if ($hadPrevious) { [IO.File]::Replace($extracted, $stagedFile, $stagedBackup) }
    else { [IO.File]::Move($extracted, $stagedFile) }
    Reset-WallpaperAcl
    try {
        Save-WallpaperState $version $entrySha
    } catch {
        if ($hadPrevious) {
            $rollbackBackup = Join-Path $stagedDir ('rollback-' + [guid]::NewGuid() + '.tmp')
            try { [IO.File]::Replace($stagedBackup, $stagedFile, $rollbackBackup) }
            finally { if (Test-Path -LiteralPath $rollbackBackup) { Remove-Item -LiteralPath $rollbackBackup -Force -ErrorAction SilentlyContinue } }
        } else {
            Remove-Item -LiteralPath $stagedFile -Force -ErrorAction SilentlyContinue
        }
        throw
    }
    Write-UpdateLog ('Staged wallpaper-template {0}' -f $version)
    # Avisa al aplicador de usuario para que no espere a su propio horario. Si nadie ha iniciado sesion,
    # no pasa nada: la tarea se ejecuta en el siguiente inicio de sesion.
    try { Start-ScheduledTask -TaskName 'Kerma - Sandbox Wallpaper' -ErrorAction Stop }
    catch { Write-UpdateLog ('Wallpaper task was not started: ' + $_.Exception.Message) }
}
function Update-WallpaperBranchTemplate([object]$component) {
    $version = [string]$component.version
    $entrySha = ([string]$component.sha256).ToUpperInvariant()
    $stateFile = Join-Path $base 'installed-wallpaper.json'
    $stagedFile = Join-Path $stagedDir 'wallpaper-base.jpg'
    if (-not (Test-Path -LiteralPath $stagedDir)) { New-Item -ItemType Directory -Path $stagedDir -Force | Out-Null }
    Assert-SecurePath $stagedDir $true
    if (Test-Path -LiteralPath $stateFile -PathType Leaf) {
        try { $wallState = Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json } catch { Stop-Update 'Installed wallpaper state is invalid.' }
        if ($wallState.component -ne 'wallpaper-template' -or $wallState.sha256 -notmatch '^[A-Fa-f0-9]{64}$') { Stop-Update 'Installed wallpaper state has unsupported fields.' }
        if (([string]$wallState.sha256).ToUpperInvariant() -eq $entrySha -and (Test-Path -LiteralPath $stagedFile -PathType Leaf) -and
            ((Get-FileHash -LiteralPath $stagedFile -Algorithm SHA256 -ErrorAction Stop).Hash -eq $entrySha)) { Reset-WallpaperAcl; return }
    }
    $stage = Join-Path $base ('stage-' + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    try {
        $extracted = Join-Path $stage 'wallpaper-base.jpg'
        Invoke-WebRequest -Uri ([string]$component.assetUrl) -OutFile $extracted -UseBasicParsing -TimeoutSec 120 -ErrorAction Stop
        $size = (Get-Item -LiteralPath $extracted -ErrorAction Stop).Length
        if ($size -le 0 -or $size -gt 26214400) { Stop-Update 'Wallpaper template size is outside the allowed range.' }
        Publish-WallpaperFile $extracted $version $entrySha
    } finally {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
function Test-StreamDeckLayoutFields([object]$item) {
    if (-not (Test-ManifestText $item.version '^[0-9]+\.[0-9]+\.[0-9]+$')) { return $false }
    if (-not (($item.profile -is [string]) -and ($item.profile -ceq 'Sandbox'))) { return $false }
    $moves = @($item.moves)
    if ($moves.Count -lt 1 -or $moves.Count -gt 15) { return $false }
    $froms = @(); $tos = @()
    foreach ($move in $moves) {
        if (-not (Test-ManifestText $move.from '^[0-4],[0-2]\z') -or -not (Test-ManifestText $move.to '^[0-4],[0-2]\z')) { return $false }
        if ($move.from -ceq $move.to) { return $false }
        $froms += [string]$move.from; $tos += [string]$move.to
    }
    # sin duplicados y sin cadenas: ninguna casilla de destino es origen de otro movimiento
    if (@($froms | Select-Object -Unique).Count -ne $froms.Count -or @($tos | Select-Object -Unique).Count -ne $tos.Count) { return $false }
    foreach ($t in $tos) { if ($froms -contains $t) { return $false } }
    return $true
}
function Update-StreamDeckLayout([object]$component) {
    $file = Join-Path $streamDeckDir 'layout.json'
    if (-not (Test-Path -LiteralPath $streamDeckDir)) { New-Item -ItemType Directory -Path $streamDeckDir -Force | Out-Null }
    Assert-SecurePath $streamDeckDir $true
    $moves = @($component.moves | ForEach-Object { [ordered]@{ from = [string]$_.from; to = [string]$_.to } })
    $json = ([ordered]@{ version = [string]$component.version; profile = 'Sandbox'; moves = $moves } | ConvertTo-Json -Compress -Depth 5)
    $bytes = (New-Object Text.UTF8Encoding $false).GetBytes($json)
    if (Test-Path -LiteralPath $file -PathType Leaf) {
        if ([Convert]::ToBase64String([IO.File]::ReadAllBytes($file)) -ceq [Convert]::ToBase64String($bytes)) { return }
    }
    # El archivo se crea dentro de la carpeta del Stream Deck (legible para el usuario, solo escribible por SYSTEM/Administradores)
    $temp = Join-Path $streamDeckDir ('layout-' + [guid]::NewGuid() + '.tmp')
    try {
        [IO.File]::WriteAllBytes($temp, $bytes)
        if (Test-Path -LiteralPath $file -PathType Leaf) { [IO.File]::Replace($temp, $file, [NullString]::Value) }
        else { [IO.File]::Move($temp, $file) }
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
    Write-UpdateLog ('Staged streamdeck-sandbox-layout {0}' -f $component.version)
    try { Start-ScheduledTask -TaskName 'Kerma - Sandbox Stream Deck' -ErrorAction Stop }
    catch { Write-UpdateLog ('Stream Deck task was not started: ' + $_.Exception.Message) }
}
function Update-WallpaperTemplate([object]$component) {
    $version = [string]$component.version
    $expectedUrl = 'https://github.com/Vilchaco/kerma-pc-setup/releases/download/v{0}/{1}' -f $version, $component.assetName
    $entryName = 'Kerma_PC_Setup/assets/wallpaper/base.jpg'
    $entrySha = ([string]$component.entrySha256).ToUpperInvariant()
    $stateFile = Join-Path $base 'installed-wallpaper.json'
    $stagedFile = Join-Path $stagedDir 'wallpaper-base.jpg'
    $stagedBackup = Join-Path $stagedDir 'wallpaper-base.jpg.previous'
    if (-not (Test-Path -LiteralPath $stagedDir)) { New-Item -ItemType Directory -Path $stagedDir -Force | Out-Null }
    Assert-SecurePath $stagedDir $true

    if (Test-Path -LiteralPath $stateFile -PathType Leaf) {
        try { $wallState = Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json } catch { Stop-Update 'Installed wallpaper state is invalid.' }
        if ($wallState.component -ne 'wallpaper-template' -or $wallState.sha256 -notmatch '^[A-Fa-f0-9]{64}$') { Stop-Update 'Installed wallpaper state has unsupported fields.' }
        if (([string]$wallState.sha256).ToUpperInvariant() -eq $entrySha -and (Test-Path -LiteralPath $stagedFile -PathType Leaf) -and
            ((Get-FileHash -LiteralPath $stagedFile -Algorithm SHA256 -ErrorAction Stop).Hash -eq $entrySha)) { Reset-WallpaperAcl; return }
    }

    $stage = Join-Path $base ('stage-' + [guid]::NewGuid())
    $zipPath = Join-Path $stage ([string]$component.assetName)
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    try {
        Invoke-WebRequest -Uri $expectedUrl -OutFile $zipPath -UseBasicParsing -TimeoutSec 180 -ErrorAction Stop
        $actualHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256 -ErrorAction Stop).Hash
        if ($actualHash -ne ([string]$component.zipSha256).ToUpperInvariant()) { Stop-Update 'Release archive SHA-256 does not match the signed approval.' }

        $extracted = Join-Path $stage 'wallpaper-base.jpg'
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $archive = [IO.Compression.ZipFile]::OpenRead($zipPath)
        try {
            $entry = $archive.GetEntry($entryName)
            if (-not $entry) { Stop-Update 'Approved release does not contain the wallpaper template.' }
            if ($entry.Length -le 0 -or $entry.Length -gt 26214400) { Stop-Update 'Wallpaper template size is outside the allowed range.' }
            $stream = $entry.Open()
            try {
                $file = [IO.File]::Create($extracted)
                try { $stream.CopyTo($file) } finally { $file.Dispose() }
            } finally { $stream.Dispose() }
        } finally { $archive.Dispose() }

        Publish-WallpaperFile $extracted $version $entrySha
    } finally {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

try {
    Assert-SecurePath $data $true
    Assert-SecurePath $base $true
    foreach ($protected in @((Join-Path $data 'pc.json'), (Join-Path $data 'Kerma-Status.ps1'), (Join-Path $base 'trust.json'), (Join-Path $base 'approval.cer'), (Join-Path $base 'installed.json'), (Join-Path $base 'installed.json.previous'), (Join-Path $base 'Kerma-Status.ps1.previous'), (Join-Path $base 'approved.json'), (Join-Path $base 'approved.sig'), (Join-Path $base 'updater.log'), (Join-Path $base 'installed-wallpaper.json'), (Join-Path $base 'installed-wallpaper.json.previous'), (Join-Path $stagedDir 'wallpaper-base.jpg'), (Join-Path $stagedDir 'wallpaper-base.jpg.previous'), (Join-Path $streamDeckDir 'layout.json'))) {
        if (Test-Path -LiteralPath $protected) { Assert-SecurePath $protected $false }
    }
    if (Test-Path -LiteralPath $stagedDir) { Assert-SecurePath $stagedDir $true }
    if (Test-Path -LiteralPath $streamDeckDir) { Assert-SecurePath $streamDeckDir $true }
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
    if ($approval.schema -eq 1) {
        if ($approval.component -ne 'sandbox-status-collector' -or -not (Test-CollectorFields $approval)) {
            Stop-Update 'Approval manifest has unsupported fields.'
        }
        if (-not (Test-ReleaseUrl $approval)) { Stop-Update 'Approved asset URL does not match its version.' }
        Update-StatusCollector $approval
    } elseif ($approval.schema -eq 2) {
        # Validate the whole manifest before applying anything.
        $components = @($approval.components)
        if ($components.Count -lt 1 -or $components.Count -gt 4) { Stop-Update 'Approval manifest has an unsupported number of components.' }
        $types = @()
        foreach ($component in $components) {
            $type = [string]$component.type
            if ($type -cne 'status-collector' -and $type -cne 'wallpaper-template' -and $type -cne 'wallpaper-branch-template' -and $type -cne 'streamdeck-sandbox-layout') { Stop-Update 'Approval manifest contains an unsupported component type.' }
            if ($types -contains $type) { Stop-Update 'Approval manifest contains duplicate component types.' }
            $types += $type
            if ($type -ceq 'status-collector') {
                if (-not (Test-CollectorFields $component) -or -not (Test-ReleaseUrl $component)) { Stop-Update 'Approval manifest has unsupported fields.' }
            } elseif ($type -ceq 'wallpaper-branch-template') {
                if (-not (Test-WallpaperBranchFields $component)) { Stop-Update 'Approval manifest has unsupported fields.' }
            } elseif ($type -ceq 'streamdeck-sandbox-layout') {
                if (-not (Test-StreamDeckLayoutFields $component)) { Stop-Update 'Approval manifest has unsupported fields.' }
            } else {
                if (-not (Test-WallpaperFields $component) -or -not (Test-ReleaseUrl $component)) { Stop-Update 'Approval manifest has unsupported fields.' }
            }
        }

        # Each component runs independently; a failure is logged and the remaining components still run.
        $componentFailed = $false
        $script:componentMode = $true
        foreach ($component in $components) {
            $type = [string]$component.type
            try {
                if ($type -ceq 'status-collector') { Update-StatusCollector $component }
                elseif ($type -ceq 'wallpaper-branch-template') { Update-WallpaperBranchTemplate $component }
                elseif ($type -ceq 'streamdeck-sandbox-layout') { Update-StreamDeckLayout $component }
                else { Update-WallpaperTemplate $component }
            } catch {
                $componentFailed = $true
                Write-UpdateLog ('Component {0} failed: {1}' -f $type, $_.Exception.Message)
            }
        }
        $script:componentMode = $false
        if ($componentFailed) { exit 1 }
    } else {
        Stop-Update 'Approval manifest has unsupported fields.'
    }
} catch {
    if ($script:securePathsValidated) { Write-UpdateLog ('Update failed: ' + $_.Exception.Message) }
    exit 1
} finally {
    if ($rsa) { $rsa.Dispose() }
    if ($cert) { $cert.Dispose() }
}
