[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$PublicCertificatePath,
    [string[]]$ReactivateTasks = @()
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

function Assert-TrustedEnrollmentPath([string]$path, [bool]$directory) {
    $item = Get-Item -LiteralPath $path -Force
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $directory -ne [bool]$item.PSIsContainer) {
        throw ('Invalid enrollment path: ' + $path)
    }
    $acl = Get-Acl -LiteralPath $path
    $sidType = [Security.Principal.SecurityIdentifier]
    if ($trustedSids -notcontains $acl.GetOwner($sidType).Value) { throw ('Untrusted owner on: ' + $path) }
    foreach ($rule in $acl.GetAccessRules($true, $true, $sidType)) {
        if ($rule.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
            -not ($rule.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) -and
            $trustedSids -notcontains $rule.IdentityReference.Value -and
            ($rule.FileSystemRights -band $writeRights)) {
            throw ('Untrusted write access on: ' + $path)
        }
    }
}
$base = Join-Path $data 'component-updater'
$updater = Join-Path $base 'SandboxComponentUpdater.ps1'
Assert-TrustedEnrollmentPath $base $true
Assert-TrustedEnrollmentPath $updater $false
$datalogicDir = Join-Path $data 'datalogic-update'
$datalogicApply = Join-Path $datalogicDir 'Apply-SandboxDatalogicBridge.ps1'
if (Test-Path -LiteralPath $datalogicDir) {
    Assert-TrustedEnrollmentPath $datalogicDir $true
    if (Test-Path -LiteralPath $datalogicApply) { Assert-TrustedEnrollmentPath $datalogicApply $false }
}

$approvalPath = Join-Path $base 'approval.cer'
$trustPath = Join-Path $base 'trust.json'
foreach ($path in @($approvalPath, $trustPath)) {
    if (Test-Path -LiteralPath $path) { Assert-TrustedEnrollmentPath $path $false }
}
if (-not (Test-Path -LiteralPath $PublicCertificatePath -PathType Leaf)) { throw 'Public certificate file was not found.' }
$cert = New-Object Security.Cryptography.X509Certificates.X509Certificate2((Resolve-Path -LiteralPath $PublicCertificatePath).Path)
try {
    if ($cert.HasPrivateKey) { throw 'Only the public certificate can be enrolled.' }
    $rsa = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($cert)
    if (-not $rsa) { throw 'Certificate has no RSA public key.' }
    try { if ($rsa.KeySize -lt 2048) { throw 'Approval certificate RSA key must be at least 2048 bits.' } }
    finally { $rsa.Dispose() }
    $certificateBytes = $cert.RawData
    $thumbprint = $cert.Thumbprint
} finally { $cert.Dispose() }
$trust = [ordered]@{
    approvalUri = 'https://raw.githubusercontent.com/Vilchaco/kerma-pc-setup/refs/heads/codex/sandbox-integrated-test/updates/sandbox/approved.json'
    certificateThumbprint = $thumbprint
}
# Setup passes the already-enrolled certificate. Check it agrees with the old
# trust record before replacing any task definition or data.
if ((Resolve-Path -LiteralPath $PublicCertificatePath).Path -ieq $approvalPath -and (Test-Path -LiteralPath $trustPath)) {
    $current = Get-Content -LiteralPath $trustPath -Raw | ConvertFrom-Json
    if ($current.certificateThumbprint -ne $thumbprint) { throw 'The installed certificate does not match the enrolled thumbprint.' }
}
# Re-registering must not drop signature thresholds set by Add-SandboxApprovalSigner.ps1.
if (Test-Path -LiteralPath $trustPath) {
    $existing = Get-Content -LiteralPath $trustPath -Raw | ConvertFrom-Json
    if ($existing.thresholds -and $existing.certificateThumbprint -eq $thumbprint) { $trust['thresholds'] = $existing.thresholds }
}

$operatorName = 'kg-tbl-sbx-01'
$operatorSid = (Get-LocalUser -Name $operatorName -ErrorAction Stop).SID.Value
$operatorAccount = '{0}\{1}' -f $computer.Name, $operatorName
$systemDirectory = [Environment]::SystemDirectory
$windowsPowerShell = Join-Path $systemDirectory 'WindowsPowerShell\v1.0\powershell.exe'
$conhost = Join-Path $systemDirectory 'conhost.exe'
$administrators = New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')
$system = New-Object Security.Principal.SecurityIdentifier('S-1-5-18')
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
function Get-EnrollmentTaskPlan {
    $taskPlan = @()
    foreach ($config in @(
        @{ Name = 'Kerma - Sandbox Wallpaper'; Folder = 'wallpaper'; Script = 'Apply-SandboxWallpaper.ps1'; Level = 'Limited' },
        @{ Name = 'Kerma - Sandbox Stream Deck'; Folder = 'streamdeck'; Script = 'Apply-SandboxStreamDeck.ps1'; Level = 'Highest' }
    )) {
        $directory = Join-Path $data $config.Folder
        $apply = Join-Path $directory $config.Script
        if (-not (Test-Path -LiteralPath $apply -PathType Leaf)) {
            if (Get-ScheduledTask -TaskPath '\' -TaskName $config.Name -ErrorAction SilentlyContinue) {
                throw ('Cannot migrate an existing task whose script is missing: ' + $config.Name)
            }
            continue
        }
        Assert-TrustedEnrollmentPath $directory $true
        Assert-TrustedEnrollmentPath $apply $false
        $arguments = '--headless "{0}" -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "{1}" -OperatorSid "{2}"' -f $windowsPowerShell, $apply, $operatorSid
        $taskPlan += @{
            TaskName = $config.Name
            Action = (New-ScheduledTaskAction -Execute $conhost -Argument $arguments)
            Trigger = @(
                (New-ScheduledTaskTrigger -AtLogOn -User $operatorAccount),
                (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(2) -RepetitionInterval (New-TimeSpan -Hours 1))
            )
            Principal = (New-ScheduledTaskPrincipal -UserId $operatorAccount -LogonType Interactive -RunLevel $config.Level)
            Settings = (New-ScheduledTaskSettingsSet -Disable -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 10))
        }
    }
    $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $updater
    $taskPlan += @{
        TaskName = 'Kerma - Sandbox Component Update'
        Action = (New-ScheduledTaskAction -Execute $windowsPowerShell -Argument $arguments)
        Trigger = @(
            (New-ScheduledTaskTrigger -AtStartup),
            (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 10))
        )
        Principal = (New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest)
        Settings = (New-ScheduledTaskSettingsSet -Disable -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 15))
    }
    return $taskPlan
}
function Invoke-EnrollmentTransaction($taskPlan, [string[]]$receiptDirectories) {
    $previous = @{}
    foreach ($definition in $taskPlan) {
        $name = $definition.TaskName
        $task = Get-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction SilentlyContinue
        if ($task.State -in @('Running', 'Queued')) { throw ('Wait for the task to finish before enrollment: ' + $name) }
        if ($task) {
            $previous[$name] = Export-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction Stop
        }
    }

    $receiptPaths = @($receiptDirectories | ForEach-Object { Join-Path $_ 'apply-result.json' })
    $previousFiles = @{}
    foreach ($path in @($approvalPath, $trustPath) + $receiptPaths) {
        if (-not (Test-Path -LiteralPath $path)) { continue }
        $item = Get-Item -LiteralPath $path -Force
        if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $item.Length -gt 65536) {
            throw ('Invalid enrollment file: ' + $path)
        }
        $previousFiles[$path] = @{ Bytes = [IO.File]::ReadAllBytes($path); Acl = (Get-Acl -LiteralPath $path) }
    }

    $mutatedTasks = @()
    $mutatedFiles = @()
    try {
        foreach ($definition in $taskPlan) {
            $name = $definition.TaskName
            if ((Get-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction SilentlyContinue).State -in @('Running', 'Queued')) {
                throw ('Task started during preflight; retry when idle: ' + $name)
            }
            $mutatedTasks += $name
            Register-ScheduledTask @definition -TaskPath '\' -Force -ErrorAction Stop | Out-Null
        }
        foreach ($directory in $receiptDirectories) {
            $mutatedFiles += Join-Path $directory 'apply-result.json'
            Initialize-ApplyReceipt $directory
        }
        $mutatedFiles += $approvalPath
        [IO.File]::WriteAllBytes($approvalPath, $certificateBytes)
        $mutatedFiles += $trustPath
        $trust | ConvertTo-Json -Compress | Set-Content -LiteralPath $trustPath -Encoding ASCII

        foreach ($name in $mutatedTasks) {
            # Keep deliberately disabled tasks disabled during a migration.
            if ($ReactivateTasks -notcontains $name -and $previous.ContainsKey($name) -and
                ([xml]$previous[$name]).Task.Settings.Enabled -eq 'false') { continue }
            Enable-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction Stop | Out-Null
        }
    } catch {
        $original = $_
        $rollbackErrors = @()
        foreach ($name in $mutatedTasks) {
            try {
                if (Get-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction SilentlyContinue) {
                    Disable-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction Stop | Out-Null
                }
            } catch { $rollbackErrors += $_.Exception.Message }
        }
        foreach ($path in $mutatedFiles) {
            try {
                if ($previousFiles.ContainsKey($path)) {
                    [IO.File]::WriteAllBytes($path, $previousFiles[$path].Bytes)
                    Set-Acl -LiteralPath $path -AclObject $previousFiles[$path].Acl
                } elseif (Test-Path -LiteralPath $path) {
                    Remove-Item -LiteralPath $path -Force
                }
            } catch { $rollbackErrors += $_.Exception.Message }
        }
        foreach ($name in $mutatedTasks) {
            try {
                if ($previous.ContainsKey($name)) {
                    Register-ScheduledTask -TaskPath '\' -TaskName $name -Xml $previous[$name] -Force -ErrorAction Stop | Out-Null
                } elseif (Get-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction SilentlyContinue) {
                    Unregister-ScheduledTask -TaskPath '\' -TaskName $name -Confirm:$false -ErrorAction Stop
                }
            } catch { $rollbackErrors += $_.Exception.Message }
        }
        if ($rollbackErrors.Count) {
            throw ('Enrollment failed: {0}. Rollback incomplete: {1}' -f $original.Exception.Message, ($rollbackErrors -join ' | '))
        }
        throw ('Enrollment failed and previous setup was restored: ' + $original.Exception.Message)
    }
}

$taskPlan = @(Get-EnrollmentTaskPlan)
$receipts = @()
if ($taskPlan.TaskName -contains 'Kerma - Sandbox Wallpaper') { $receipts += Join-Path $data 'wallpaper' }
if ($taskPlan.TaskName -contains 'Kerma - Sandbox Stream Deck') { $receipts += Join-Path $data 'streamdeck' }
Invoke-EnrollmentTransaction $taskPlan $receipts
Write-Host ('Approval public key enrolled. Thumbprint: {0}' -f $thumbprint)
Write-Host 'Approved component checks are scheduled every 10 minutes.'
