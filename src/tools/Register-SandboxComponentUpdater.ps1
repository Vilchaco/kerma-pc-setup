[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$PublicCertificatePath
)
$ErrorActionPreference = 'Stop'
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { throw 'Run this enrollment script as Administrator.' }
$computer = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
if ($computer.Name -ne 'KG-TBL-SBX-01') { throw 'Enrollment is restricted to Sandbox 01.' }
$data = Join-Path $env:ProgramData 'Kerma'
$pcFile = Join-Path $data 'pc.json'
if (-not (Test-Path -LiteralPath $pcFile -PathType Leaf)) { throw 'Sandbox setup identity file is missing.' }
$pc = Get-Content -LiteralPath $pcFile -Raw | ConvertFrom-Json
if ($pc.key -ne 'SBX01' -or $pc.game -ne 'sandbox' -or $pc.profile -ne 'Table') { throw 'Setup identity does not match Sandbox 01.' }

$parent = Get-Item -LiteralPath $data -Force -ErrorAction Stop
if ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'The Kerma data folder is a reparse point.' }
$parentAcl = Get-Acl -LiteralPath $data -ErrorAction Stop
$trustedSids = @('S-1-5-18', 'S-1-5-32-544')
try { $trustedSids += @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | ForEach-Object { $_.SID.Value }) }
catch { throw 'Could not verify local administrator membership.' }
$ownerSid = (New-Object Security.Principal.NTAccount($parentAcl.Owner)).Translate([Security.Principal.SecurityIdentifier]).Value
if ($trustedSids -notcontains $ownerSid) { throw 'Kerma data folder owner is not an administrator or SYSTEM.' }
$writeRights = [Security.AccessControl.FileSystemRights]::WriteData -bor [Security.AccessControl.FileSystemRights]::AppendData -bor [Security.AccessControl.FileSystemRights]::WriteAttributes -bor [Security.AccessControl.FileSystemRights]::WriteExtendedAttributes -bor [Security.AccessControl.FileSystemRights]::CreateFiles -bor [Security.AccessControl.FileSystemRights]::CreateDirectories -bor [Security.AccessControl.FileSystemRights]::Delete -bor [Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles -bor [Security.AccessControl.FileSystemRights]::ChangePermissions -bor [Security.AccessControl.FileSystemRights]::TakeOwnership
foreach ($rule in $parentAcl.Access) {
    if ($rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow) { continue }
    $sid = $rule.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value
    if ($trustedSids -notcontains $sid -and ([Security.AccessControl.FileSystemRights]$rule.FileSystemRights -band $writeRights)) {
        throw 'Kerma data folder grants write access to a broad user group.'
    }
}

$base = Join-Path $data 'component-updater'
if (Test-Path -LiteralPath $base) {
    $existing = Get-Item -LiteralPath $base -Force
    if ($existing.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'The updater folder is a reparse point.' }
    $existingAcl = Get-Acl -LiteralPath $base -ErrorAction Stop
    $existingOwner = (New-Object Security.Principal.NTAccount($existingAcl.Owner)).Translate([Security.Principal.SecurityIdentifier]).Value
    if ($trustedSids -notcontains $existingOwner) { throw 'The updater folder owner is not an administrator or SYSTEM.' }
    foreach ($name in @('approval.cer', 'trust.json', 'SandboxComponentUpdater.ps1', 'Register-SandboxComponentUpdater.ps1')) {
        $existingFile = Join-Path $base $name
        if (Test-Path -LiteralPath $existingFile) {
            $existingItem = Get-Item -LiteralPath $existingFile -Force
            if ($existingItem.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw ('Updater trust file is a reparse point: ' + $name) }
        }
    }
} else {
    New-Item -ItemType Directory -Path $base -ErrorAction Stop | Out-Null
}
$security = New-Object Security.AccessControl.DirectorySecurity
$security.SetAccessRuleProtection($true, $false)
$administrators = New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')
$system = New-Object Security.Principal.SecurityIdentifier('S-1-5-18')
$security.SetOwner($administrators)
foreach ($sid in @($system, $administrators)) {
    $security.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($sid, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
}
Set-Acl -LiteralPath $base -AclObject $security -ErrorAction Stop

if (-not (Test-Path -LiteralPath $PublicCertificatePath -PathType Leaf)) { throw 'Public certificate file was not found.' }
$cert = New-Object Security.Cryptography.X509Certificates.X509Certificate2((Resolve-Path -LiteralPath $PublicCertificatePath).Path)
try {
    $rsa = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($cert)
    if (-not $rsa) { throw 'Certificate has no RSA public key.' }
    if ($cert.HasPrivateKey) { throw 'Only the public certificate can be enrolled.' }
    if ($rsa.KeySize -lt 2048) { throw 'Approval certificate RSA key must be at least 2048 bits.' }
    $rsa.Dispose()
    Copy-Item -LiteralPath $PublicCertificatePath -Destination (Join-Path $base 'approval.cer') -Force
    $thumbprint = $cert.Thumbprint
    $trust = [ordered]@{
        approvalUri = 'https://raw.githubusercontent.com/Vilchaco/kerma-pc-setup/refs/heads/codex/sandbox-integrated-test/updates/sandbox/approved.json'
        certificateThumbprint = $thumbprint
    }
    $trust | ConvertTo-Json -Compress | Set-Content -LiteralPath (Join-Path $base 'trust.json') -Encoding ASCII
} finally { $cert.Dispose() }

$updater = Join-Path $base 'SandboxComponentUpdater.ps1'
if (-not (Test-Path -LiteralPath $updater -PathType Leaf)) { throw 'Setup has not installed the component updater script.' }
$taskName = 'Kerma - Sandbox Component Update'
$triggers = @(
    (New-ScheduledTaskTrigger -AtStartup),
    (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 10))
)
$actionArgs = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $updater
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $actionArgs
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 15)
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $triggers -Principal $principal -Settings $settings -Force -ErrorAction Stop | Out-Null
# Fondo de pantalla: tarea en contexto de usuario (lee la plantilla que deja el updater SYSTEM).
$operatorName = 'kg-tbl-sbx-01'
$operatorSid = (Get-LocalUser -Name $operatorName -ErrorAction Stop).SID.Value
$operatorAccount = '{0}\{1}' -f $computer.Name, $operatorName
$systemDirectory = [Environment]::SystemDirectory
$windowsPowerShell = Join-Path $systemDirectory 'WindowsPowerShell\v1.0\powershell.exe'
$conhost = Join-Path $systemDirectory 'conhost.exe'
function Assert-UserTaskPath([string]$path) {
    $item = Get-Item -LiteralPath $path -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw ('User task path is a reparse point: ' + $path) }
    $acl = Get-Acl -LiteralPath $path
    $owner = (New-Object Security.Principal.NTAccount($acl.Owner)).Translate([Security.Principal.SecurityIdentifier]).Value
    if ($trustedSids -notcontains $owner) { throw ('Untrusted owner on user task path: ' + $path) }
    foreach ($rule in $acl.Access) {
        if ($rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow) { continue }
        $sid = $rule.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value
        if ($trustedSids -notcontains $sid -and ([Security.AccessControl.FileSystemRights]$rule.FileSystemRights -band $writeRights)) {
            throw ('Untrusted write access on user task path: ' + $path)
        }
    }
}
# The operator can write an acknowledgement to this fixed file only. The
# parent stays admin-owned, so the task cannot redirect the SYSTEM reader.
function Initialize-ApplyReceipt([string]$directory) {
    $receipt = Join-Path $directory 'apply-result.json'
    if (Test-Path -LiteralPath $receipt) {
        $item = Get-Item -LiteralPath $receipt -Force
        if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Invalid operator receipt path.' }
    } else {
        [IO.File]::WriteAllText($receipt, '{}')
    }
    $acl = New-Object Security.AccessControl.FileSecurity
    $acl.SetOwner($administrators)
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($sid in @($system, $administrators)) {
        $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($sid, 'FullControl', 'Allow')))
    }
    $operator = New-Object Security.Principal.SecurityIdentifier($operatorSid)
    $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($operator, 'Read,Write,Synchronize', 'Allow')))
    Set-Acl -LiteralPath $receipt -AclObject $acl
}
$wallpaperDir = Join-Path $data 'wallpaper'
$wallpaperScript = Join-Path $wallpaperDir 'Apply-SandboxWallpaper.ps1'
if (Test-Path -LiteralPath $wallpaperScript -PathType Leaf) {
    Assert-UserTaskPath $wallpaperDir
    Assert-UserTaskPath $wallpaperScript
    Initialize-ApplyReceipt $wallpaperDir
    $userTriggers = @(
        (New-ScheduledTaskTrigger -AtLogOn -User $operatorAccount),
        (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Hours 1))
    )
    # conhost --headless evita que parpadee una ventana de consola en la sesion del usuario
    $userArgs = '--headless "{0}" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{1}" -OperatorSid "{2}"' -f $windowsPowerShell, $wallpaperScript, $operatorSid
    $userAction = New-ScheduledTaskAction -Execute $conhost -Argument $userArgs
    $userPrincipal = New-ScheduledTaskPrincipal -UserId $operatorAccount -LogonType Interactive -RunLevel Limited
    $userSettings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
    Register-ScheduledTask -TaskName 'Kerma - Sandbox Wallpaper' -Action $userAction -Trigger $userTriggers -Principal $userPrincipal -Settings $userSettings -Force -ErrorAction Stop | Out-Null
    Write-Host 'Sandbox wallpaper task scheduled at logon and hourly (user context).'
} else { Write-Host 'Wallpaper script not installed yet; run Setup to enable the wallpaper task.' }
# Stream Deck: tarea en contexto de usuario que aplica los cambios de posicion de botones del perfil Sandbox.
$streamDeckScript = Join-Path (Join-Path $data 'streamdeck') 'Apply-SandboxStreamDeck.ps1'
if (Test-Path -LiteralPath $streamDeckScript -PathType Leaf) {
    Assert-UserTaskPath (Split-Path -Parent $streamDeckScript)
    Assert-UserTaskPath $streamDeckScript
    Initialize-ApplyReceipt (Split-Path -Parent $streamDeckScript)
    $sdTriggers = @(
        (New-ScheduledTaskTrigger -AtLogOn -User $operatorAccount),
        (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(2) -RepetitionInterval (New-TimeSpan -Hours 1))
    )
    $sdArgs = '--headless "{0}" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{1}" -OperatorSid "{2}"' -f $windowsPowerShell, $streamDeckScript, $operatorSid
    $sdAction = New-ScheduledTaskAction -Execute $conhost -Argument $sdArgs
    # Highest: Stream Deck arranca elevado (tarea de arranque) y un proceso Limited no puede cerrarlo.
    # Solo ejecuta un script de ProgramData (escribible solo por SYSTEM/Admins) y un layout firmado.
    $sdPrincipal = New-ScheduledTaskPrincipal -UserId $operatorAccount -LogonType Interactive -RunLevel Highest
    $sdSettings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
    Register-ScheduledTask -TaskName 'Kerma - Sandbox Stream Deck' -Action $sdAction -Trigger $sdTriggers -Principal $sdPrincipal -Settings $sdSettings -Force -ErrorAction Stop | Out-Null
    Write-Host 'Sandbox Stream Deck task scheduled at logon and hourly (user context).'
} else { Write-Host 'Stream Deck script not installed yet; run Setup or copy it to enable the Stream Deck task.' }
Write-Host ('Approval public key enrolled. Thumbprint: {0}' -f $thumbprint)
Write-Host 'Approved component checks are scheduled every 10 minutes.'
