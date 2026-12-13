[CmdletBinding(DefaultParameterSetName = 'Clean')]
param(
    [Parameter(Mandatory, ParameterSetName = 'SetPassword')][switch]$SetPassword,
    [Parameter(Mandatory, ParameterSetName = 'Preview')][switch]$Preview
)

$ErrorActionPreference = 'Stop'
$cleanRoot = Join-Path $env:ProgramData 'Kerma\clean'
$identityPath = Join-Path $env:ProgramData 'Kerma\pc.json'
$credentialPath = Join-Path $cleanRoot 'credential.json'
$ownershipPath = Join-Path $cleanRoot 'installed-packages.json'
$logPath = Join-Path $cleanRoot 'clean.log'
$dataRoot = Join-Path $env:ProgramData 'Kerma'
$script:securePathsValidated = $false
$script:KermaCleanAllowedPackages = @{
    'Google.Chrome.EXE' = @{ SetupName = 'Google Chrome'; RegistryName = 'Google Chrome'; RegistryPattern = '^Google Chrome$' }
    'Elgato.StreamDeck' = @{ SetupName = 'Stream Deck'; RegistryName = 'Stream Deck'; RegistryPattern = '^(?:Stream Deck|Elgato Stream Deck)$'; Publishers = @('Corsair Memory, Inc.') }
    'OBSProject.OBSStudio' = @{ SetupName = 'OBS Studio'; RegistryName = 'OBS Studio'; RegistryPattern = '^OBS Studio$' }
    'FocusriteAudioEngineeringLtd.FocusriteControl2' = @{ SetupName = 'Focusrite Control 2 (Scarlett)'; RegistryName = 'Focusrite Control 2'; RegistryPattern = '^Focusrite Control 2(?: [0-9]+(?:\.[0-9]+){1,3})?$'; Publishers = @('Focusrite Audio Engineering Ltd.') }
}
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
    if ($null -eq $passwordBytes -or $passwordBytes.Length -eq 0) { throw 'Cleanup password cannot be empty.' }
    if ($null -eq $salt -or $salt.Length -ne 16) { throw 'Cleanup credential salt is invalid.' }
    if ($iterations -ne 310000) { throw 'Cleanup credential iteration count is invalid.' }
    $derive = [Security.Cryptography.Rfc2898DeriveBytes]::new([byte[]]$passwordBytes, [byte[]]$salt, [int]$iterations, [Security.Cryptography.HashAlgorithmName]::SHA256)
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
    if (Test-Path -LiteralPath $cleanRoot) { Assert-SecurePath $cleanRoot $true }
    Protect-CleanFolder
    $replaceLegacy = $false
    if (Test-Path -LiteralPath $credentialPath) {
        Assert-SecurePath $credentialPath $false
        try {
            $existing = Get-Content -LiteralPath $credentialPath -Raw | ConvertFrom-Json -ErrorAction Stop
            $existingSalt = [Convert]::FromBase64String([string]$existing.salt)
            $existingVerifier = [Convert]::FromBase64String([string]$existing.verifier)
        }
        catch { throw 'Cleanup credential file is malformed. It was left unchanged; have an administrator inspect it.' }
        if ($existing.algorithm -cne 'PBKDF2-HMAC-SHA256' -or $existing.iterations -ne 310000 -or $existingSalt.Length -ne 16 -or $existingVerifier.Length -ne 32) {
            throw 'Cleanup credential record is malformed. It was left unchanged.'
        }
        if ($existing.schema -eq 2) {
            throw 'A valid schema 2 cleanup password already exists. It cannot be overwritten.'
        }
        if ($existing.schema -eq 1) { $replaceLegacy = $true }
        else { throw 'Cleanup credential record is unknown or invalid. It was left unchanged.' }
    }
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
        $record = [ordered]@{ schema = 2; algorithm = 'PBKDF2-HMAC-SHA256'; iterations = $iterations; salt = [Convert]::ToBase64String($salt); verifier = [Convert]::ToBase64String($hash) }
        $tmp = $credentialPath + '.tmp'
        if (Test-Path -LiteralPath $tmp) { throw 'A temporary cleanup credential file already exists. It was left unchanged.' }
        $json = $record | ConvertTo-Json -Compress
        $stream = [IO.File]::Open($tmp, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try {
            $encoded = [Text.Encoding]::ASCII.GetBytes($json)
            $stream.Write($encoded, 0, $encoded.Length)
            $stream.Flush($true)
        } finally { $stream.Dispose() }
        if ($replaceLegacy) {
            [IO.File]::Replace($tmp, $credentialPath, [NullString]::Value)
            Write-Host 'Legacy cleanup password was replaced. Run cleanup again with the new password.'
        } else {
            [IO.File]::Move($tmp, $credentialPath)
            Write-Host 'Cleanup password configured. It is never stored as readable text.'
        }
    } finally {
        [Array]::Clear($firstBytes, 0, $firstBytes.Length)
        [Array]::Clear($secondBytes, 0, $secondBytes.Length)
        $first.Dispose()
        $second.Dispose()
    }
}
function Test-CleanPassword {
    if (-not (Test-Path -LiteralPath $credentialPath -PathType Leaf)) { throw 'Configure the cleanup password first with -SetPassword.' }
    try { $record = Get-Content -LiteralPath $credentialPath -Raw | ConvertFrom-Json -ErrorAction Stop }
    catch { throw 'Cleanup credential file is malformed. No cleanup was performed.' }
    if ($record.schema -eq 1) { throw 'This legacy cleanup password is not safe to verify. Run Kerma-Clean.ps1 -SetPassword to replace it, then retry.' }
    if ($record.schema -ne 2 -or $record.algorithm -cne 'PBKDF2-HMAC-SHA256' -or $record.iterations -ne 310000) { throw 'Cleanup credential record is invalid. No cleanup was performed.' }
    try {
        $salt = [Convert]::FromBase64String([string]$record.salt)
        $expected = [Convert]::FromBase64String([string]$record.verifier)
    } catch { throw 'Cleanup credential encoding is invalid. No cleanup was performed.' }
    if ($salt.Length -ne 16 -or $expected.Length -ne 32) { throw 'Cleanup credential lengths are invalid. No cleanup was performed.' }
    $secret = Read-Host 'Cleanup password' -AsSecureString
    $bytes = Convert-SecureStringToBytes $secret
    try {
        $actual = Get-Pbkdf2Sha256 $bytes $salt ([int]$record.iterations)
        if (-not (Test-HashEqual $actual $expected)) { throw 'Incorrect cleanup password. No cleanup was performed.' }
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
function Test-KermaAllowedRegistryEntry($entry, [string]$packageId) {
    if (-not $entry -or -not $script:KermaCleanAllowedPackages.ContainsKey($packageId)) { return $false }
    $expected = $script:KermaCleanAllowedPackages[$packageId]
    if ([string]$entry.displayName -cnotmatch $expected.RegistryPattern) { return $false }
    return (-not $expected.Publishers -or @($expected.Publishers | Where-Object { $_ -ceq [string]$entry.publisher }).Count -eq 1)
}
function Test-OwnedAppStillMatches($entry) {
    if (-not $entry.registryKey -or -not $entry.registryPath -or -not $entry.displayName -or -not $entry.publisher -or
        -not $entry.displayVersion -or -not $script:KermaCleanAllowedPackages.ContainsKey([string]$entry.packageId)) { return $false }
    $expected = $script:KermaCleanAllowedPackages[[string]$entry.packageId]
    if ($entry.scope -ne 'machine' -or -not (Test-KermaAllowedRegistryEntry $entry ([string]$entry.packageId))) { return $false }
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
function Test-NoReparseChildren([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $false }
    $target = [IO.Path]::GetFullPath($path)
    $current = $target
    while ($current) {
        $ancestor = Get-Item -LiteralPath $current -Force -ErrorAction Stop
        if ($ancestor.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw ('Refusing path with reparse-point ancestor: ' + $current) }
        $parent = Split-Path -Path $current -Parent
        if (-not $parent -or $parent -eq $current) { break }
        $current = $parent
    }
    $root = Get-Item -LiteralPath $target -Force -ErrorAction Stop
    if ($root.PSIsContainer) {
        $pending = New-Object 'System.Collections.Generic.Stack[string]'
        $pending.Push($target)
        while ($pending.Count) {
            $directory = $pending.Pop()
            foreach ($child in @(Get-ChildItem -LiteralPath $directory -Force -ErrorAction Stop)) {
                if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw ('Refusing tree containing reparse point: ' + $child.FullName) }
                if ($child.PSIsContainer) { $pending.Push($child.FullName) }
            }
        }
    }
    return $true
}
function Get-CleanTask([string]$name, [string]$expectedFragment) {
    $task = Get-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction SilentlyContinue
    if (-not $task) { return $null }
    $actions = @($task.Actions)
    if ($actions.Count -ne 1) { return $null }
    $execute = ([string]$actions[0].Execute).Trim().Trim('"').Replace('/', '\')
    $arguments = ([string]$actions[0].Arguments).Replace('/', '\')
    $expected = [string]$expectedFragment
    $escaped = [regex]::Escape($expected)
    $pathToken = '(?i)(?:^|[\s"''])' + $escaped + '(?=$|[\s"''])'
    $fileArgument = '(?i)(?:^|\s)-File\s+"?' + $escaped + '"?(?=\s|$)'
    $isScriptAction = ([IO.Path]::GetFileName($execute) -ieq 'powershell.exe') -and ($arguments -match $fileArgument)
    $isDirectAction = $execute -ieq $expected
    $isEncodedStartupAction = ([IO.Path]::GetFileName($execute) -ieq 'conhost.exe' -or [IO.Path]::GetFileName($execute) -ieq 'cmd.exe') -and ($arguments -match $pathToken)
    if (-not ($isScriptAction -or $isDirectAction -or $isEncodedStartupAction)) { return $null }
    return $task
}
function Get-VerifiedObsProcesses {
    $approvedExecutables = @(
        [IO.Path]::GetFullPath('C:\Program Files\obs-studio\bin\64bit\obs64.exe'),
        [IO.Path]::GetFullPath('C:\Program Files (x86)\obs-studio\bin\64bit\obs64.exe')
    )
    $verified = @()
    $unverified = $false
    foreach ($process in @(Get-Process -Name 'obs64' -ErrorAction SilentlyContinue)) {
        try {
            $imagePath = [IO.Path]::GetFullPath([string]$process.MainModule.FileName)
            if ($approvedExecutables -icontains $imagePath) { $verified += $process }
            else { $unverified = $true }
        } catch { $unverified = $true }
    }
    return [pscustomobject]@{ Processes = @($verified); HasUnverifiedProcess = $unverified }
}
function Close-VerifiedObsGracefully($processes) {
    $allClosed = $true
    foreach ($process in @($processes)) {
        try {
            if ($process.HasExited) { continue }
            if (-not $process.CloseMainWindow()) { $allClosed = $false; continue }
            if (-not $process.WaitForExit(15000)) { $allClosed = $false }
        } catch { $allClosed = $false }
    }
    return $allClosed
}
function Get-CleanPlan {
    $plan = @()
    $ledger = if (Test-Path -LiteralPath $ownershipPath -PathType Leaf) { @(Get-Content -LiteralPath $ownershipPath -Raw | ConvertFrom-Json) } else { @() }
    $ownedIds = @($ledger | ForEach-Object { [string]$_.packageId })
    foreach ($id in $script:KermaCleanAllowedPackages.Keys) {
        $expected = $script:KermaCleanAllowedPackages[$id]
        $registered = @(Get-KermaUninstallEntries | Where-Object { Test-KermaAllowedRegistryEntry $_ $id })
        $wingetExe = if (Get-Command winget.exe -ErrorAction SilentlyContinue) { (Get-Command winget.exe).Source } else { Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe' }
        $packageState = Test-WinGetMachinePackage $wingetExe $id
        if ($packageState -eq 'Unknown') { Write-Warning ('Could not verify WinGet state for ' + $id + '; it will not be removed.') }
        if ($packageState -eq 'Present' -and $registered.Count -ne 1) { Write-Warning ('Found ' + $id + ' but its uninstall registration is missing or ambiguous; it will not be removed.') }
        if ($registered.Count -eq 1 -and $packageState -eq 'Present') {
            $plan += [pscustomobject]@{ Type='App'; Name=$expected.RegistryName; Entry=($ledger | Where-Object packageId -CEQ $id | Select-Object -First 1); PackageId=$id; Legacy=($ownedIds -notcontains $id) }
        }
    }
    $files = @(
        @{ Name='HDMI Mirror'; Path='C:\Kerma\HdmiMirror'; Marker='.kerma-version-HdmiMirror'; Type='Directory' },
        @{ Name='atkAudio OBS plugin'; Path=(Join-Path $env:ProgramData 'obs-studio\plugins\atkaudio-pluginforobs'); Type='Directory' },
                @{ Name='CPU temperature provider and LibreHardwareMonitor'; Path='C:\Program Files\Kerma-LibreHardwareMonitor-0.9.6'; Type='Directory'; Marker='LibreHardwareMonitorLib.dll' },
        @{ Name='Datalogic scanner bridge'; Path=(Join-Path $env:LOCALAPPDATA 'Kerma\Datalogic v2'); Type='Directory' },
        @{ Name='Kerma Remote'; Path=(Join-Path $env:ProgramData 'Kerma\remote'); Type='Directory' },
        @{ Name='Sandbox wallpaper staging'; Path=(Join-Path $env:ProgramData 'Kerma\wallpaper'); Type='Directory' },
        @{ Name='Sandbox Stream Deck staging'; Path=(Join-Path $env:ProgramData 'Kerma\streamdeck'); Type='Directory' },
        @{ Name='Sandbox component updater'; Path=(Join-Path $env:ProgramData 'Kerma\component-updater'); Type='Directory' },
        @{ Name='Sandbox Datalogic update helper and staged payload'; Path=(Join-Path $env:ProgramData 'Kerma\datalogic-update'); Type='Directory' },
        @{ Name='Scarlett agent'; Path='C:\ProgramData\KermaGames\ScarlettReset'; Type='Directory'; Marker='Kerma-ScarlettAgent.ps1' }
    )
    foreach ($f in $files) {
        if (-not (Test-Path -LiteralPath $f.Path)) { continue }
        if ($f.Marker -and -not (Test-Path -LiteralPath (Join-Path $f.Path $f.Marker) -PathType Leaf)) { continue }
        if (Test-NoReparseChildren $f.Path) { $plan += [pscustomobject]@{ Type='Directory'; Name=$f.Name; Path=$f.Path; Entry=$null; Legacy=$false } }
    }
    $singleFiles = @(
        @{ Name='Alt Denoiser VST3'; Path='C:\Program Files\Common Files\VST3\Alt-Denoiser.vst3' },
        @{ Name='Status collector'; Path=(Join-Path $env:ProgramData 'Kerma\Kerma-Status.ps1') },
        @{ Name='Scarlett reset helper'; Path=(Join-Path $env:ProgramData 'Kerma\Kerma-ScarlettReset.ps1') },
        @{ Name='Status panel key'; Path=(Join-Path $env:ProgramData 'Kerma\status.key') },
        @{ Name='Time sync helper'; Path=(Join-Path $env:ProgramData 'Kerma\Kerma-TimeSync.ps1') },
        @{ Name='Stream Deck startup file'; Path='C:\KermaStartup\KG-TBL-SBX-01\02_streamdeck.bat' },
        @{ Name='HDMI Mirror startup file'; Path='C:\KermaStartup\KG-TBL-SBX-01\04_hdmimirror.bat' },
        @{ Name='OBS startup file'; Path='C:\KermaStartup\KG-TBL-SBX-01\05_obs.bat' },
        @{ Name='Scanner startup file'; Path='C:\KermaStartup\KG-TBL-SBX-01\01_scanner.bat' }
    )
    foreach ($f in $singleFiles) { if (Test-Path -LiteralPath $f.Path -PathType Leaf) { $plan += [pscustomobject]@{ Type='File'; Name=$f.Name; Path=$f.Path; Entry=$null; Legacy=$false } } }
    $pawnIoService = Get-CimInstance -ClassName Win32_SystemDriver -Filter "Name = 'PawnIO'" -ErrorAction SilentlyContinue
    $pawnIoRegistration = Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\PawnIO'
    if ($pawnIoService -or $pawnIoRegistration) { $plan += [pscustomobject]@{ Type='Manual'; Name='PawnIO driver: requiere desinstalación manual del fabricante'; Entry=$null; Legacy=$false } }
    $tasks = @(
        @{ Name='Kerma - Status'; Fragment=(Join-Path $env:ProgramData 'Kerma\Kerma-Status.ps1'); Label='Kerma - Status task' },
        @{ Name='Kerma - Time Sync'; Fragment=(Join-Path $env:ProgramData 'Kerma\Kerma-TimeSync.ps1'); Label='Kerma - Time Sync task' },
        @{ Name='Kerma - Time Sync (daily)'; Fragment=(Join-Path $env:ProgramData 'Kerma\Kerma-TimeSync.ps1'); Label='Kerma - Time Sync (daily) task' },
        @{ Name='Kerma - Remote'; Fragment=(Join-Path $env:ProgramData 'Kerma\remote\KermaRemote.ps1'); Label='Kerma - Remote task' },
        @{ Name='Kerma - Sandbox Wallpaper'; Fragment=(Join-Path $env:ProgramData 'Kerma\wallpaper\Apply-SandboxWallpaper.ps1'); Label='Sandbox wallpaper task' },
        @{ Name='Kerma - Sandbox Stream Deck'; Fragment=(Join-Path $env:ProgramData 'Kerma\streamdeck\Apply-SandboxStreamDeck.ps1'); Label='Sandbox Stream Deck task' },
        @{ Name='Kerma - Sandbox Component Update'; Fragment=(Join-Path $env:ProgramData 'Kerma\component-updater\SandboxComponentUpdater.ps1'); Label='Sandbox component updater task' },
        @{ Name='Kerma Games Scarlett Solo Reset Agent'; Fragment='C:\ProgramData\KermaGames\ScarlettReset\Kerma-ScarlettAgent.ps1'; Label='Scarlett reset agent task' },
        @{ Name='Datalogic Matrix120 Keyboard Wedge'; Fragment=(Join-Path $env:LOCALAPPDATA 'Kerma\Datalogic v2\Datalogic-Launcher.exe'); Label='Datalogic scanner task' }
    )
    foreach ($t in $tasks) { if (Get-CleanTask $t.Name $t.Fragment) { $plan += [pscustomobject]@{ Type='Task'; Name=$t.Label; TaskName=$t.Name; Fragment=$t.Fragment; Entry=$null; Legacy=$false } } }
    foreach ($name in @('Card Scanner','StreamDeck','HDMI Mirror','OBS')) {
        $taskName = "KG-TBL-SBX-01 - $name Startup"
        $frag="C:\KermaStartup\KG-TBL-SBX-01\"
        if ($name -eq 'Card Scanner') { $frag += '01_scanner.bat' } elseif ($name -eq 'StreamDeck') { $frag += '02_streamdeck.bat' } elseif ($name -eq 'HDMI Mirror') { $frag += '04_hdmimirror.bat' } elseif ($name -eq 'OBS') { $frag += '05_obs.bat' }
        if (Get-CleanTask $taskName $frag) { $plan += [pscustomobject]@{ Type='Task'; Name="$name startup task"; TaskName=$taskName; Fragment=$frag; Entry=$null; Legacy=$false } }
    }
    return @($plan)
}
function Invoke-KermaClean {
    Test-CleanPassword
    $plan = @(Get-CleanPlan | Sort-Object @{ Expression = { if ($_.Type -eq 'Task') { 0 } elseif ($_.Type -eq 'App') { 2 } else { 1 } } })
    if (-not $plan.Count) { Write-Host 'No eligible Kerma-owned components were found.'; return }
    Write-Host ''
    if ($Preview) { Write-Host 'Sandbox cleanup preview (read-only):' }
    else { Write-Host 'Sandbox cleanup plan:' }
    foreach ($item in $plan) {
        $suffix = if ($item.Type -eq 'Manual') { ' [manual only]' }
        elseif ($item.Type -eq 'App' -and $item.Legacy) { ' [sin registro de instalación de Kerma Setup]' }
        else { '' }
        Write-Host ('  - ' + $item.Name + $suffix)
    }
    Write-Host 'Se conservan RustDesk, Dealer App, configuración de red/firewall, identidad SBX01, contraseña de limpieza y sus evidencias.'
    if ($Preview) { return }
    Write-Host 'Kerma Remote, agente Scarlett, monitor de CPU, componentes de OBS, escáner, tareas y programas listados sí se eliminan.'
    $legacy = @($plan | Where-Object { $_.Type -eq 'App' -and $_.Legacy })
    if ($legacy.Count) {
        $legacyConsent = Read-Host 'Los elementos [sin registro] solo se desinstalan con autorización adicional. Escribe QUITAR APPS SBX01'
        if ($legacyConsent -cne 'QUITAR APPS SBX01') { Write-Host 'Limpieza cancelada: no se autorizó desinstalar apps sin registro.'; return }
    }
    $confirmation = Read-Host 'Type CLEAN SBX01 to continue'
    if ($confirmation -cne 'CLEAN SBX01') { Write-Host 'Cleanup cancelled.'; return }
    $obsState = Get-VerifiedObsProcesses
    $obsCleanupAllowed = (-not $obsState.HasUnverifiedProcess -and @($obsState.Processes).Count -eq 0)
    if ($obsState.HasUnverifiedProcess) {
        Write-Warning 'OBS is running but its executable path could not be verified. OBS files and app will be left for a safe retry.'
        Write-CleanLog 'OBS cleanup skipped: a running obs64 process did not match an approved executable path.'
    } elseif (@($obsState.Processes).Count -gt 0) {
        $obsConsent = Read-Host 'OBS is running from its verified install path. Type CLOSE OBS SBX01 to request a graceful close (no forced termination)'
        if ($obsConsent -ceq 'CLOSE OBS SBX01') {
            $obsCleanupAllowed = Close-VerifiedObsGracefully $obsState.Processes
            if (-not $obsCleanupAllowed) {
                Write-Warning 'OBS did not close within 15 seconds. Its files and app will be left for a safe retry.'
                Write-CleanLog 'OBS cleanup skipped: verified OBS did not close gracefully within 15 seconds.'
            }
        } else {
            Write-Warning 'OBS was not closed. Its files and app will be left for a safe retry.'
            Write-CleanLog 'OBS cleanup skipped: graceful close was not confirmed.'
        }
    }
    $wingetCommand = Get-Command winget.exe -ErrorAction SilentlyContinue
    $wingetExe = if ($wingetCommand) { $wingetCommand.Source } else { Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe' }
    $ledger = if (Test-Path -LiteralPath $ownershipPath -PathType Leaf) { @(Get-Content -LiteralPath $ownershipPath -Raw | ConvertFrom-Json) } else { @() }
    $failures = 0
    $manualPending = @()
    foreach ($item in $plan) {
        try {
        $isObsComponent = ($item.Name -eq 'atkAudio OBS plugin' -or $item.Name -eq 'Alt Denoiser VST3' -or ($item.Type -eq 'App' -and $item.PackageId -eq 'OBSProject.OBSStudio'))
        if ($isObsComponent -and $obsCleanupAllowed) {
            $currentObsState = Get-VerifiedObsProcesses
            if ($currentObsState.HasUnverifiedProcess -or @($currentObsState.Processes).Count -gt 0) {
                $obsCleanupAllowed = $false
                Write-CleanLog ('Skipped OBS component because OBS started again or could not be verified: ' + $item.Name)
            }
        }
        if ($isObsComponent -and -not $obsCleanupAllowed) {
            $failures++
            Write-CleanLog ('Skipped OBS component because OBS may still be using it: ' + $item.Name)
            Write-Warning ('Kept ' + $item.Name + ': close OBS and rerun cleanup to retry.')
            continue
        }
        if ($item.Type -eq 'App') {
            $entry = $item.Entry
            $id = [string]$item.PackageId
            $registration = @(Get-KermaUninstallEntries | Where-Object { Test-KermaAllowedRegistryEntry $_ $id })
            $stillMatches = if ($item.Legacy) { $registration.Count -eq 1 } else { Test-OwnedAppStillMatches $entry }
            if (-not $stillMatches -or (Test-WinGetMachinePackage $wingetExe $id) -cne 'Present') {
                Write-CleanLog ('Installed app identity changed; skipped: ' + $id)
                $failures++
                Write-Warning ('Skipped ' + $item.Name + ': its exact installed identity no longer matches.')
                continue
            }
            $args = @('uninstall', '--id', $id, '--exact', '--source', 'winget', '--scope', 'machine', '--silent', '--accept-source-agreements', '--disable-interactivity')
            if (-not (Test-Path -LiteralPath $wingetExe -PathType Leaf)) {
                Write-CleanLog ('winget unavailable while removing: ' + $id)
                $failures++
                Write-Warning ('Could not remove ' + $item.Name + ': winget is unavailable. Ownership record was kept.')
                continue
            }
            $result = & $wingetExe @args 2>&1
            $uninstallExitCode = $LASTEXITCODE
            $remaining = Test-WinGetMachinePackage $wingetExe $id
            $registryRemaining = if ($item.Legacy) { @(Get-KermaUninstallEntries | Where-Object { Test-KermaAllowedRegistryEntry $_ $id }).Count -gt 0 } else { Test-OwnedAppStillMatches $entry }
            if ($uninstallExitCode -ne 0 -or $registryRemaining -or $remaining -cne 'Absent') {
                Write-CleanLog ('Uninstall failed or app remains: ' + $id + ', exit=' + $uninstallExitCode)
                $failures++
                Write-Warning ('Kept ownership record because removal was not confirmed: ' + $item.Name)
                continue
            }
            if (-not $item.Legacy) {
                $ledger = @($ledger | Where-Object { $_.packageId -ne $id })
                $tmp = $ownershipPath + '.tmp'
                ConvertTo-Json -InputObject @($ledger) -Depth 5 | Set-Content -LiteralPath $tmp -Encoding UTF8
                Move-Item -LiteralPath $tmp -Destination $ownershipPath -Force -ErrorAction Stop
            }
            Write-CleanLog ('Removed package: ' + $id)
            Write-Host ('Removed ' + $item.Name)
            continue
        }
        if ($item.Type -eq 'Task') {
            if (-not (Get-CleanTask $item.TaskName $item.Fragment)) { $failures++; Write-Warning ('Skipped changed task: ' + $item.TaskName); continue }
            Stop-ScheduledTask -TaskPath '\' -TaskName $item.TaskName -ErrorAction SilentlyContinue
            Unregister-ScheduledTask -TaskPath '\' -TaskName $item.TaskName -Confirm:$false -ErrorAction Stop
            Write-CleanLog ('Removed scheduled task: ' + $item.TaskName)
            Write-Host ('Removed ' + $item.Name)
            continue
        }
        if ($item.Type -eq 'Manual') {
            $manualPending += $item.Name
            Write-CleanLog ('Manual removal required: ' + $item.Name)
            Write-Warning $item.Name
            continue
        }
        if ($item.Type -eq 'Directory' -or $item.Type -eq 'File') {
            if (-not (Test-NoReparseChildren $item.Path)) { continue }
            $dependentTasks = @()
            switch -Exact ($item.Path) {
                (Join-Path $env:ProgramData 'Kerma\Kerma-Status.ps1') { $dependentTasks = @('Kerma - Status') }
                (Join-Path $env:ProgramData 'Kerma\status.key') { $dependentTasks = @('Kerma - Status') }
                (Join-Path $env:ProgramData 'Kerma\Kerma-TimeSync.ps1') { $dependentTasks = @('Kerma - Time Sync', 'Kerma - Time Sync (daily)') }
                (Join-Path $env:ProgramData 'Kerma\remote') { $dependentTasks = @('Kerma - Remote') }
                (Join-Path $env:ProgramData 'Kerma\wallpaper') { $dependentTasks = @('Kerma - Sandbox Wallpaper', 'Kerma - Sandbox Component Update') }
                (Join-Path $env:ProgramData 'Kerma\streamdeck') { $dependentTasks = @('Kerma - Sandbox Stream Deck', 'Kerma - Sandbox Component Update') }
                (Join-Path $env:ProgramData 'Kerma\component-updater') { $dependentTasks = @('Kerma - Sandbox Component Update') }
                (Join-Path $env:ProgramData 'Kerma\datalogic-update') { $dependentTasks = @('Kerma - Sandbox Component Update') }
                'C:\ProgramData\KermaGames\ScarlettReset' { $dependentTasks = @('Kerma Games Scarlett Solo Reset Agent') }
                (Join-Path $env:LOCALAPPDATA 'Kerma\Datalogic v2') { $dependentTasks = @('Datalogic Matrix120 Keyboard Wedge', 'KG-TBL-SBX-01 - Card Scanner Startup') }
                'C:\Program Files\Kerma-LibreHardwareMonitor-0.9.6' { $dependentTasks = @('Kerma - Status') }
                'C:\Kerma\HdmiMirror' { $dependentTasks = @('KG-TBL-SBX-01 - HDMI Mirror Startup') }
                'C:\KermaStartup\KG-TBL-SBX-01\01_scanner.bat' { $dependentTasks = @('KG-TBL-SBX-01 - Card Scanner Startup') }
                'C:\KermaStartup\KG-TBL-SBX-01\02_streamdeck.bat' { $dependentTasks = @('KG-TBL-SBX-01 - StreamDeck Startup') }
                'C:\KermaStartup\KG-TBL-SBX-01\04_hdmimirror.bat' { $dependentTasks = @('KG-TBL-SBX-01 - HDMI Mirror Startup') }
                'C:\KermaStartup\KG-TBL-SBX-01\05_obs.bat' { $dependentTasks = @('KG-TBL-SBX-01 - OBS Startup') }
            }
            $remainingTasks = @($dependentTasks | Where-Object { Get-ScheduledTask -TaskPath '\' -TaskName $_ -ErrorAction SilentlyContinue })
            if ($remainingTasks.Count) { $failures++; Write-Warning ('Kept ' + $item.Path + ' because a related task still exists: ' + ($remainingTasks -join ', ')); continue }
            if ($item.Path -match '\\Dealer Control|RustDesk|\\Network') { throw ('Protected path blocked cleanup: ' + $item.Path) }
            Remove-Item -LiteralPath $item.Path -Recurse:($item.Type -eq 'Directory') -Force -ErrorAction Stop
            Write-CleanLog ('Removed component path: ' + $item.Path)
            Write-Host ('Removed ' + $item.Name)
            continue
        }
        } catch {
            $failures++
            $message = $_.Exception.Message
            Write-CleanLog ('Failed item [' + $item.Type + '] ' + $item.Name + ': ' + $message)
            Write-Warning ('Could not remove ' + $item.Name + ': ' + $message + ' Removal was not confirmed; cleanup will continue with other items and can be rerun.')
            continue
        }
    }
    if ($manualPending.Count) {
        Write-Warning ('Manual removal remains (rerunning cleanup will not remove it): ' + ($manualPending -join '; '))
    }
    if ($failures -gt 0) { throw ('Cleanup had {0} incomplete item(s). Rerun it to retry the remaining entries.' -f $failures) }
    Write-Host 'Automatic cleanup finished. Kept RustDesk, Dealer App, network/firewall, Sandbox identity, cleanup password, and cleanup evidence.'
    if ($manualPending.Count) { exit 2 }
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
    if ($script:securePathsValidated -and -not $Preview) { Write-CleanLog ('Cleanup stopped: ' + $_.Exception.Message) }
    Write-Error $_.Exception.Message
    exit 1
}
