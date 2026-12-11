# Sandbox-only clean tool. The ownership ledger is written only for verified fresh installs.
$script:KermaCleanAllowedPackages = @{
    'Google.Chrome.EXE' = @{ SetupName = 'Google Chrome'; RegistryName = 'Google Chrome'; RegistryPattern = '^Google Chrome$' }
    'Elgato.StreamDeck' = @{ SetupName = 'Stream Deck'; RegistryName = 'Stream Deck'; RegistryPattern = '^(?:Stream Deck|Elgato Stream Deck)$'; Publishers = @('Corsair Memory, Inc.') }
    'OBSProject.OBSStudio' = @{ SetupName = 'OBS Studio'; RegistryName = 'OBS Studio'; RegistryPattern = '^OBS Studio$' }
    'FocusriteAudioEngineeringLtd.FocusriteControl2' = @{ SetupName = 'Focusrite Control 2 (Scarlett)'; RegistryName = 'Focusrite Control 2'; RegistryPattern = '^Focusrite Control 2(?: [0-9]+(?:\.[0-9]+){1,3})?$'; Publishers = @('Focusrite Audio Engineering Ltd.') }
}

function Test-CleanRegistryPackage($entry, [string]$packageId) {
    if (-not $entry -or -not $script:KermaCleanAllowedPackages.ContainsKey($packageId)) { return $false }
    $expected = $script:KermaCleanAllowedPackages[$packageId]
    if ([string]$entry.DisplayName -cnotmatch $expected.RegistryPattern) { return $false }
    return (-not $expected.Publishers -or @($expected.Publishers | Where-Object { $_ -ceq [string]$entry.Publisher }).Count -eq 1)
}

function Move-CleanFileAtomic([string]$temporary, [string]$destination) {
    if (Test-Path -LiteralPath $destination -PathType Leaf) { [IO.File]::Replace($temporary, $destination, [NullString]::Value) }
    else { [IO.File]::Move($temporary, $destination) }
}

function Assert-CleanInstallPath([string]$path, [bool]$directory) {
    $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        ($directory -and -not $item.PSIsContainer) -or (-not $directory -and $item.PSIsContainer)) {
        throw ('Unsafe existing Sandbox cleanup path: ' + $path)
    }
    $acl = Get-Acl -LiteralPath $path -ErrorAction Stop
    $owner = (New-Object Security.Principal.NTAccount($acl.Owner)).Translate([Security.Principal.SecurityIdentifier]).Value
    if (@('S-1-5-18', 'S-1-5-32-544') -notcontains $owner) { throw ('Untrusted owner on Sandbox cleanup path: ' + $path) }
    $write = [Security.AccessControl.FileSystemRights]::WriteData -bor [Security.AccessControl.FileSystemRights]::AppendData -bor
        [Security.AccessControl.FileSystemRights]::WriteAttributes -bor [Security.AccessControl.FileSystemRights]::WriteExtendedAttributes -bor
        [Security.AccessControl.FileSystemRights]::CreateFiles -bor [Security.AccessControl.FileSystemRights]::CreateDirectories -bor
        [Security.AccessControl.FileSystemRights]::Delete -bor [Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles -bor
        [Security.AccessControl.FileSystemRights]::ChangePermissions -bor [Security.AccessControl.FileSystemRights]::TakeOwnership
    foreach ($rule in $acl.Access) {
        if ($rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow) { continue }
        $sid = $rule.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value
        if (@('S-1-5-18', 'S-1-5-32-544') -notcontains $sid -and ([Security.AccessControl.FileSystemRights]$rule.FileSystemRights -band $write)) {
            throw ('Sandbox cleanup path is writable outside Administrators and SYSTEM: ' + $path)
        }
    }
}

function Get-CleanUninstallSnapshot([string]$packageId) {
    $paths = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    $found = @()
    foreach ($path in $paths) {
        $found += @(Get-ItemProperty -Path $path -ErrorAction SilentlyContinue | Where-Object {
            $_.Publisher -and $_.PSChildName -and (Test-CleanRegistryPackage $_ $packageId)
        } | ForEach-Object {
            [ordered]@{
                registryKey = [string]$_.PSChildName
                registryPath = [string]$_.PSPath
                displayName = [string]$_.DisplayName
                publisher = [string]$_.Publisher
                installLocation = [string]$_.InstallLocation
                displayVersion = [string]$_.DisplayVersion
            }
        })
    }
    return @($found)
}

function Add-KermaCleanOwnedPackage([string]$packageId, [string]$setupName, $before, [bool]$wasAbsent, [bool]$machineInstallSucceeded, [bool]$machineListed) {
    if (-not $wasAbsent -or -not $machineInstallSucceeded -or -not $machineListed -or
        -not $script:KermaCleanAllowedPackages.ContainsKey($packageId) -or
        $script:KermaCleanAllowedPackages[$packageId].SetupName -cne $setupName) { return }
    $cleanRoot = Join-Path $env:ProgramData 'Kerma\clean'
    $ledgerPath = Join-Path $cleanRoot 'installed-packages.json'
    if (-not (Test-Path -LiteralPath $cleanRoot -PathType Container)) { return }
    if ((Get-Item -LiteralPath $cleanRoot -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { return }
    $after = @(Get-CleanUninstallSnapshot $packageId)
    $beforeKeys = @($before | ForEach-Object { [string]$_.registryKey })
    $created = @($after | Where-Object { $beforeKeys -notcontains [string]$_.registryKey })
    if ($created.Count -ne 1) { return }

    $ledger = if (Test-Path -LiteralPath $ledgerPath -PathType Leaf) {
        try {
            if ((Get-Item -LiteralPath $ledgerPath -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { return }
            @(Get-Content -LiteralPath $ledgerPath -Raw | ConvertFrom-Json)
        } catch { return }
    } else { @() }
    if (@($ledger | Where-Object { $_.packageId -ceq $packageId }).Count) { return }

    $ledger += [ordered]@{
        packageId = $packageId
        scope = 'machine'
        installedAt = (Get-Date).ToUniversalTime().ToString('o')
        registryKey = $created[0].registryKey
        registryPath = $created[0].registryPath
        displayName = $created[0].displayName
        publisher = $created[0].publisher
        installLocation = $created[0].installLocation
        displayVersion = $created[0].displayVersion
    }
    $temporary = $ledgerPath + '.tmp'
    ConvertTo-Json -InputObject @($ledger) -Depth 5 | Set-Content -LiteralPath $temporary -Encoding UTF8
    Move-CleanFileAtomic $temporary $ledgerPath
}

function Install-SandboxCleanTool($pc) {
    if ($pc.Key -ne 'SBX01' -or $pc.Game -ne 'sandbox' -or $pc.Profile -ne 'Table') { return }
    $data = Initialize-KermaDataDir
    Assert-CleanInstallPath $data $true
    $destination = Join-Path $data 'clean'
    if (Test-Path -LiteralPath $destination) {
        Assert-CleanInstallPath $destination $true
    }
    New-Item -ItemType Directory -Path $destination -Force | Out-Null
    $security = New-Object Security.AccessControl.DirectorySecurity
    $security.SetAccessRuleProtection($true, $false)
    $security.SetOwner((New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')))
    foreach ($sid in @('S-1-5-18', 'S-1-5-32-544')) {
        $identity = New-Object Security.Principal.SecurityIdentifier($sid)
        $security.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($identity, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
    }
    Set-Acl -LiteralPath $destination -AclObject $security -ErrorAction Stop
    $scriptPath = Join-Path $destination 'Kerma-Clean.ps1'
    $sourcePath = Join-Path $Root 'tools\Kerma-Clean.ps1'
    if ((Get-Item -LiteralPath $sourcePath -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Sandbox cleanup source script is a reparse point.' }
    $ledger = Join-Path $destination 'installed-packages.json'
    foreach ($path in @($scriptPath, $ledger)) {
        if (Test-Path -LiteralPath $path) { Assert-CleanInstallPath $path $false }
    }
    Copy-Item -LiteralPath $sourcePath -Destination $scriptPath -Force -ErrorAction Stop
    if (-not (Test-Path -LiteralPath $ledger)) { '[]' | Set-Content -LiteralPath $ledger -Encoding UTF8 }
    foreach ($path in @($scriptPath, $ledger)) {
        if ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw ('Unsafe Sandbox cleanup file: ' + $path) }
        $fileSecurity = New-Object Security.AccessControl.FileSecurity
        $fileSecurity.SetAccessRuleProtection($true, $false)
        $fileSecurity.SetOwner((New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')))
        foreach ($sid in @('S-1-5-18', 'S-1-5-32-544')) {
            $identity = New-Object Security.Principal.SecurityIdentifier($sid)
            $fileSecurity.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($identity, 'FullControl', 'None', 'None', 'Allow')))
        }
        Set-Acl -LiteralPath $path -AclObject $fileSecurity -ErrorAction Stop
    }
    Write-Note (L '  Sandbox cleanup is available at C:\ProgramData\Kerma\clean\Kerma-Clean.ps1. Set its password manually before use.' '  La limpieza de Sandbox está en C:\ProgramData\Kerma\clean\Kerma-Clean.ps1. Configura su contraseña manualmente antes de usarla.')
}
