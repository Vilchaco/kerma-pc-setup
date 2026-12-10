[CmdletBinding()]
param([switch]$SetPassword)

$ErrorActionPreference = 'Stop'
$cleanRoot = Join-Path $env:ProgramData 'Kerma\clean'
$identityPath = Join-Path $env:ProgramData 'Kerma\pc.json'
$credentialPath = Join-Path $cleanRoot 'credential.json'
$ownershipPath = Join-Path $cleanRoot 'installed-packages.json'
$logPath = Join-Path $cleanRoot 'clean.log'
$dataRoot = Join-Path $env:ProgramData 'Kerma'
$script:securePathsValidated = $false
function Write-CleanLog([string]$message) {
    try { Add-Content -LiteralPath $logPath -Value ('{0:u} {1}' -f (Get-Date), $message) -Encoding UTF8 } catch { }
}
function Convert-SecureStringToBytes([Security.SecureString]$secret) {
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secret)
    try {
        $text = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
        return [Text.Encoding]::UTF8.GetBytes($text)
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
        $text = $null
    }
}
function Get-Pbkdf2Sha256([byte[]]$passwordBytes, [byte[]]$salt, [int]$iterations) {
    $derive = New-Object Security.Cryptography.Rfc2898DeriveBytes -ArgumentList (,$passwordBytes, $salt, $iterations, [Security.Cryptography.HashAlgorithmName]::SHA256)
    try {
        return ,$derive.GetBytes(32)
    } finally { $derive.Dispose() }
}
function Test-HashEqual([byte[]]$left, [byte[]]$right) {
    if ($left.Length -ne $right.Length) { return $false }
    $difference = 0
    for ($i = 0; $i -lt $left.Length; $i++) { $difference = $difference -bor ($left[$i] -bxor $right[$i]) }
    return ($difference -eq 0)
}
$trustedSids = @('S-1-5-18', 'S-1-5-32-544')
$writeRights = [Security.AccessControl.FileSystemRights]::WriteData -bor [Security.AccessControl.FileSystemRights]::AppendData -bor [Security.AccessControl.FileSystemRights]::WriteAttributes -bor [Security.AccessControl.FileSystemRights]::WriteExtendedAttributes -bor [Security.AccessControl.FileSystemRights]::CreateFiles -bor [Security.AccessControl.FileSystemRights]::CreateDirectories -bor [Security.AccessControl.FileSystemRights]::Delete -bor [Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles -bor [Security.AccessControl.FileSystemRights]::ChangePermissions -bor [Security.AccessControl.FileSystemRights]::TakeOwnership
function Assert-SecurePath([string]$path, [bool]$directory) {
    $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or ($directory -and -not $item.PSIsContainer) -or (-not $directory -and $item.PSIsContainer)) {
        throw ('Unsafe cleanup path: ' + $path)
    }
    $acl = Get-Acl -LiteralPath $path -ErrorAction Stop
    $owner = (New-Object Security.Principal.NTAccount($acl.Owner)).Translate([Security.Principal.SecurityIdentifier]).Value
    if ($trustedSids -notcontains $owner) { throw ('Cleanup path has an untrusted owner: ' + $path) }
    foreach ($rule in $acl.Access) {
        if ($rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow) { continue }
        $sid = $rule.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value
        if ($trustedSids -notcontains $sid -and ([Security.AccessControl.FileSystemRights]$rule.FileSystemRights -band $writeRights)) {
            throw ('Cleanup path grants write access outside Administrators and SYSTEM: ' + $path)
        }
    }
}
function Assert-Sandbox {
    $computer = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
    if ($computer.Name -cne 'KG-TBL-SBX-01') { throw 'This cleanup is restricted to Sandbox 01.' }
    Assert-SecurePath $dataRoot $true
    Assert-SecurePath $identityPath $false
    $pc = Get-Content -LiteralPath $identityPath -Raw | ConvertFrom-Json
    if ($pc.key -ne 'SBX01' -or $pc.game -ne 'sandbox' -or $pc.profile -ne 'Table') { throw 'The local Setup identity is not Sandbox 01.' }
    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $admin) { throw 'Run Kerma-Clean from an elevated PowerShell window.' }
    if (-not [Environment]::UserInteractive -or $Host.Name -ne 'ConsoleHost') { throw 'Kerma-Clean requires an interactive PowerShell console.' }
}
function Protect-CleanFolder {
    Assert-SecurePath $dataRoot $true
    if (Test-Path -LiteralPath $cleanRoot) {
        $existing = Get-Item -LiteralPath $cleanRoot -Force
        if ($existing.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'The cleanup folder is a reparse point.' }
    }
    New-Item -ItemType Directory -Path $cleanRoot -Force | Out-Null
    $acl = New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true, $false)
    $acl.SetOwner((New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')))
    foreach ($sid in @('S-1-5-18', 'S-1-5-32-544')) {
        $identity = New-Object Security.Principal.SecurityIdentifier($sid)
        $rule = New-Object Security.AccessControl.FileSystemAccessRule($identity, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
        $acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $cleanRoot -AclObject $acl -ErrorAction Stop
}
function Set-CleanPassword {
    Protect-CleanFolder
    if (Test-Path -LiteralPath $credentialPath) { throw 'A cleanup password already exists. Contact an administrator to reset it locally.' }
    $first = Read-Host 'Create the Sandbox cleanup password' -AsSecureString
    $second = Read-Host 'Enter it again' -AsSecureString
    $firstBytes = Convert-SecureStringToBytes $first
    $secondBytes = Convert-SecureStringToBytes $second
    try {
        if ($firstBytes.Length -lt 12) { throw 'Use a password of at least 12 characters.' }
        if (-not (Test-HashEqual $firstBytes $secondBytes)) { throw 'The passwords do not match.' }
        $salt = New-Object byte[] 16
        [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($salt)
        $iterations = 310000
        $hash = Get-Pbkdf2Sha256 $firstBytes $salt $iterations
        $record = [ordered]@{ schema = 1; algorithm = 'PBKDF2-HMAC-SHA256'; iterations = $iterations; salt = [Convert]::ToBase64String($salt); verifier = [Convert]::ToBase64String($hash) }
        $tmp = $credentialPath + '.tmp'
        $record | ConvertTo-Json -Compress | Set-Content -LiteralPath $tmp -Encoding ASCII
        Move-Item -LiteralPath $tmp -Destination $credentialPath -ErrorAction Stop
        Write-Host 'Cleanup password configured. It is never stored as readable text.'
    } finally {
        [Array]::Clear($firstBytes, 0, $firstBytes.Length)
        [Array]::Clear($secondBytes, 0, $secondBytes.Length)
        $first.Dispose()
        $second.Dispose()
    }
}
function Test-CleanPassword {
    if (-not (Test-Path -LiteralPath $credentialPath -PathType Leaf)) { throw 'Configure the cleanup password first with -SetPassword.' }
    $record = Get-Content -LiteralPath $credentialPath -Raw | ConvertFrom-Json
    if ($record.schema -ne 1 -or $record.algorithm -ne 'PBKDF2-HMAC-SHA256' -or $record.iterations -ne 310000) { throw 'Cleanup credential record is invalid.' }
    $secret = Read-Host 'Cleanup password' -AsSecureString
    $bytes = Convert-SecureStringToBytes $secret
    try {
        $actual = Get-Pbkdf2Sha256 $bytes ([Convert]::FromBase64String($record.salt)) ([int]$record.iterations)
        if (-not (Test-HashEqual $actual ([Convert]::FromBase64String($record.verifier)))) { throw 'Incorrect cleanup password.' }
    } finally {
        [Array]::Clear($bytes, 0, $bytes.Length)
        $secret.Dispose()
    }
}
function Get-KermaUninstallEntries {
    $keys = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')
    foreach ($key in $keys) {
        Get-ItemProperty -Path $key -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName } | ForEach-Object {
            [pscustomobject]@{ registryKey = [string]$_.PSChildName; registryPath = [string]$_.PSPath; displayName = [string]$_.DisplayName; publisher = [string]$_.Publisher; installLocation = [string]$_.InstallLocation; displayVersion = [string]$_.DisplayVersion }
        }
    }
}
function Test-OwnedAppStillMatches($entry) {
    if (-not $entry.registryKey -or -not $entry.registryPath -or -not $entry.displayName -or -not $entry.publisher -or
        -not $entry.displayVersion -or -not $script:KermaCleanAllowedPackages.ContainsKey([string]$entry.packageId)) { return $false }
    $expected = $script:KermaCleanAllowedPackages[[string]$entry.packageId]
    if ($entry.scope -ne 'machine' -or $entry.displayName -cne $expected.RegistryName) { return $false }
    $match = @(Get-KermaUninstallEntries | Where-Object {
        $_.registryPath -ieq [string]$entry.registryPath -and $_.registryKey -ieq [string]$entry.registryKey -and
        $_.displayName -ceq [string]$entry.displayName -and $_.publisher -ceq [string]$entry.publisher -and
        $_.displayVersion -ceq [string]$entry.displayVersion -and $_.installLocation -ceq [string]$entry.installLocation
    })
    return ($match.Count -eq 1)
}
function Test-WinGetMachinePackage([string]$wingetExe, [string]$packageId) {
    try {
        $prev = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        & $wingetExe list --id $packageId --exact --source winget --scope machine --accept-source-agreements --disable-interactivity 2>&1 | Out-Null
        $code = $LASTEXITCODE
        $ErrorActionPreference = $prev
        if ($code -eq 0) { return 'Present' }
        if ($code -eq -1978335212) { return 'Absent' }
        return 'Unknown'
    } catch {
        $ErrorActionPreference = $prev
        return 'Unknown'
    }
}
function Test-KermaStatusTask {
    $task = Get-ScheduledTask -TaskPath '\' -TaskName 'Kerma - Status' -ErrorAction SilentlyContinue
    if (-not $task) { return $false }
    $actions = @($task.Actions)
    if ($actions.Count -ne 1) { return $false }
    $expected = Join-Path $env:ProgramData 'Kerma\Kerma-Status.ps1'
    $arguments = ([string]$actions[0].Arguments -replace '"', '').Trim()
    $expectedArguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ' + $expected
    return ([IO.Path]::GetFileName([string]$actions[0].Execute) -ieq 'powershell.exe' -and
        $arguments -ieq $expectedArguments -and (Test-Path -LiteralPath $expected -PathType Leaf))
}
function Get-CleanPlan {
    $plan = @()
    $ledger = if (Test-Path -LiteralPath $ownershipPath -PathType Leaf) { Get-Content -LiteralPath $ownershipPath -Raw | ConvertFrom-Json } else { @() }
    foreach ($entry in @($ledger)) {
        if (-not $script:KermaCleanAllowedPackages.ContainsKey([string]$entry.packageId) -or $entry.scope -ne 'machine') { continue }
        if (Test-OwnedAppStillMatches $entry) { $plan += [pscustomobject]@{ Type = 'App'; Name = $script:KermaCleanAllowedPackages[[string]$entry.packageId].RegistryName; Entry = $entry } }
    }
    if (Test-KermaStatusTask) {
        $plan += [pscustomobject]@{ Type = 'Status'; Name = 'Kerma status collector task and script'; Entry = $null }
    }
    return @($plan)
}
function Invoke-KermaClean {
    Test-CleanPassword
    $plan = @(Get-CleanPlan | Sort-Object @{ Expression = { if ($_.Type -eq 'Status') { 0 } else { 1 } } })
    if (-not $plan.Count) { Write-Host 'No eligible Kerma-owned components were found.'; return }
    Write-Host ''
    Write-Host 'Sandbox cleanup will remove the following items:'
    foreach ($item in $plan) { Write-Host ('  - ' + $item.Name) }
    Write-Host 'RustDesk, Kerma Remote, the Scarlett agent, network settings, panel key, setup logs and user data are kept.'
    Write-Host ''
    $confirmation = Read-Host 'Type CLEAN SBX01 to continue'
    if ($confirmation -cne 'CLEAN SBX01') { Write-Host 'Cleanup cancelled.'; return }
    $wingetCommand = Get-Command winget.exe -ErrorAction SilentlyContinue
    $wingetExe = if ($wingetCommand) { $wingetCommand.Source } else { Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe' }
    $ledger = if (Test-Path -LiteralPath $ownershipPath -PathType Leaf) { @(Get-Content -LiteralPath $ownershipPath -Raw | ConvertFrom-Json) } else { @() }
    $failures = 0
    foreach ($item in $plan) {
        if ($item.Type -eq 'App') {
            $entry = $item.Entry
            if (-not (Test-OwnedAppStillMatches $entry) -or (Test-WinGetMachinePackage $wingetExe ([string]$entry.packageId)) -cne 'Present') {
                Write-CleanLog ('Installed app identity changed; skipped: ' + $entry.packageId)
                $failures++
                Write-Warning ('Skipped ' + $item.Name + ': its installed identity no longer matches the recorded install.')
                continue
            }
            $args = @('uninstall', '--id', [string]$entry.packageId, '--exact', '--source', 'winget', '--scope', 'machine', '--silent', '--accept-source-agreements', '--disable-interactivity')
            if (-not (Test-Path -LiteralPath $wingetExe -PathType Leaf)) {
                Write-CleanLog ('winget unavailable while removing: ' + $entry.packageId)
                $failures++
                Write-Warning ('Could not remove ' + $item.Name + ': winget is unavailable. Ownership record was kept.')
                continue
            }
            $result = & $wingetExe @args 2>&1
            $uninstallExitCode = $LASTEXITCODE
            $remaining = Test-WinGetMachinePackage $wingetExe ([string]$entry.packageId)
            $registryRemaining = Test-OwnedAppStillMatches $entry
            if ($uninstallExitCode -ne 0 -or $registryRemaining -or $remaining -cne 'Absent') {
                Write-CleanLog ('Uninstall failed or app remains: ' + $entry.packageId + ', exit=' + $uninstallExitCode)
                $failures++
                Write-Warning ('Kept ownership record because removal was not confirmed: ' + $item.Name)
                continue
            }
            $ledger = @($ledger | Where-Object { $_.packageId -ne $entry.packageId })
            $tmp = $ownershipPath + '.tmp'
            ConvertTo-Json -InputObject @($ledger) -Depth 5 | Set-Content -LiteralPath $tmp -Encoding UTF8
            Move-Item -LiteralPath $tmp -Destination $ownershipPath -Force -ErrorAction Stop
            Write-CleanLog ('Removed owned package: ' + $entry.packageId)
            Write-Host ('Removed ' + $item.Name)
            continue
        }
        if ($item.Type -eq 'Status') {
            if (-not (Test-KermaStatusTask)) {
                $failures++
                Write-Warning 'Skipped the status task because its action changed after the plan was shown.'
                continue
            }
            $source = Join-Path $env:ProgramData 'Kerma\Kerma-Status.ps1'
            $backup = Join-Path $cleanRoot ('Kerma-Status-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.ps1')
            Assert-SecurePath $source $false
            if (Test-Path -LiteralPath $backup) { throw 'A status collector archive already exists for this timestamp.' }
            Copy-Item -LiteralPath $source -Destination $backup -ErrorAction Stop
            Assert-SecurePath $backup $false
            if (-not (Test-KermaStatusTask)) { throw 'The status task changed before it could be stopped.' }
            Stop-ScheduledTask -TaskName 'Kerma - Status' -ErrorAction SilentlyContinue
            if (-not (Test-KermaStatusTask)) { throw 'The status task changed before removal.' }
            Unregister-ScheduledTask -TaskPath '\' -TaskName 'Kerma - Status' -Confirm:$false -ErrorAction Stop
            Assert-SecurePath $source $false
            Remove-Item -LiteralPath $source -Force -ErrorAction Stop
            Write-CleanLog 'Removed the exact Kerma status task and archived its collector.'
            Write-Host 'Removed Kerma status collector task. Its script was archived.'
        }
    }
    if ($failures -gt 0) { throw ('Cleanup had {0} incomplete item(s). Rerun it to retry the remaining entries.' -f $failures) }
    Write-Host 'Cleanup finished. Kept config, credentials, status key, logs, and backups.'
}

try {
    Assert-Sandbox
    Assert-SecurePath $dataRoot $true
    Assert-SecurePath $PSCommandPath $false
    if ($SetPassword) { Set-CleanPassword; exit 0 }
    Assert-SecurePath $cleanRoot $true
    foreach ($path in @($credentialPath, $ownershipPath, $logPath)) {
        if (Test-Path -LiteralPath $path) { Assert-SecurePath $path $false }
    }
    $script:securePathsValidated = $true
    Invoke-KermaClean
} catch {
    if ($script:securePathsValidated) { Write-CleanLog ('Cleanup stopped: ' + $_.Exception.Message) }
    Write-Error $_.Exception.Message
    exit 1
}
