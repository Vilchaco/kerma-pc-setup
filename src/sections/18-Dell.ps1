# =====================================================================
#  DELL: drivers al dia (una sola vez, en el primer montaje) y fuera el
#  software de Dell. Solo en PCs Dell; en los demas no hace nada.
#
#  Probado en BJ05 (Dell Pro Micro QCM1250, 28-dic-2026): el software de
#  Dell eran 17 procesos y 1,3 GB de RAM. Command Update trae ademas Core
#  Services y TechHub: por eso primero los drivers y despues la limpieza.
#  No hay lista fija: se quita lo que haya, menos DellKeep (programas.psd1).
# =====================================================================

$DellDriversMark = 'C:\KermaSetup\dell-drivers.txt'
$DellDriversTodo = 'C:\KermaSetup\dell-drivers-pendiente.txt'   # el primer montaje no pudo acabarlos: la proxima pasada repite

function Test-DellPC {
    try { return ([string](Get-CimInstance Win32_ComputerSystem).Manufacturer) -like 'Dell*' } catch { return $false }
}

function Get-DellPrograms {
    $keys = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
              'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')
    return @(Get-ItemProperty -Path $keys -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -like 'Dell*' -and $_.Publisher -like 'Dell*' -and -not (Test-AppNameMatch $_.DisplayName $DellKeep) })
}

function Get-DellCli {
    return @("$env:ProgramFiles\Dell\CommandUpdate\dcu-cli.exe", "${env:ProgramFiles(x86)}\Dell\CommandUpdate\dcu-cli.exe") |
        Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
}

# Lanza un programa sin ventana y espera. -1 = no arranco; $null = sigue tras el tiempo
# maximo (no se corta: podria estar a mitad de instalar un driver).
function Invoke-DellProcess([string]$exe, [string]$arguments, [int]$minutes) {
    try { $p = Start-Process -FilePath $exe -ArgumentList $arguments -WindowStyle Hidden -PassThru -ErrorAction Stop }
    catch { Write-Warn $_.Exception.Message; return -1 }
    $null = $p.Handle   # en PowerShell 5.1, sin esto ExitCode sale vacio
    if (-not $p.WaitForExit($minutes * 60 * 1000)) { return $null }
    return $p.ExitCode
}

# Dispositivos con error de verdad (sin los desactivados a mano ni los que solo salen "Degraded")
function Get-ProblemDevices {
    return @(Get-CimInstance Win32_PnPEntity -ErrorAction SilentlyContinue |
        Where-Object { $_.ConfigManagerErrorCode -and @(22, 45) -notcontains [int]$_.ConfigManagerErrorCode })
}

# Devuelve $false solo si Command Update se quedo trabajando: entonces no se quita nada.
function Update-DellDrivers {
    if (-not (Test-Internet)) { Write-Warn (L 'No internet: drivers not updated.' 'Sin internet: drivers sin actualizar.'); return $true }
    if (-not (Get-DellCli)) {
        Write-Host (L '  Installing Dell Command Update (removed again afterwards)...' '  Instalando Dell Command Update (se quita al terminar)...')
        $script:Winget = Initialize-Winget
        if (-not $script:Winget -or -not (Initialize-WingetSource $script:Winget)) { Write-Warn (L 'winget is not available: drivers not updated.' 'winget no está disponible: drivers sin actualizar.'); return $true }
        $r = Invoke-WingetLive 'DellCommandUpdate' @('install', '--id', 'Dell.CommandUpdate.Universal', '--exact', '--source', 'winget', '--silent',
            '--accept-source-agreements', '--accept-package-agreements', '--disable-interactivity')
        if (-not (Get-DellCli)) { Write-Warn ((L 'Dell Command Update was not installed (code {0}): drivers not updated.' 'No se instaló Dell Command Update (código {0}): drivers sin actualizar.') -f $r.Code); return $true }
    }
    $cli = Get-DellCli
    $log = 'C:\KermaSetup\logs\dell-drivers.log'
    New-Item -ItemType Directory -Path (Split-Path -Path $log) -Force | Out-Null
    Remove-FileQuiet $log
    Write-Host (L '  Looking for drivers and installing them (up to 40 min; the screen may flicker and the network may drop for a moment)...' '  Buscando e instalando drivers (hasta 40 min; la pantalla puede parpadear y la red cortarse un momento)...')
    # solo drivers: la BIOS y el firmware, a mano y en mantenimiento.
    # -forceUpdate: sin el, Command Update se pausa al notar que alguien usa el PC y deja
    # drivers a medias devolviendo 0 o 1 (BJ07 y BJ08, 29-dic-2026: 5 y hasta 13 sin poner)
    $dcuArgs = "/applyUpdates -updateType=driver -reboot=disable -forceUpdate=enable `"-outputLog=$log`""
    $pending = @()
    for ($round = 1; $round -le 4; $round++) {
        Remove-FileQuiet $log
        for ($try = 1; $try -le 4; $try++) {
            $code = Invoke-DellProcess $cli $dcuArgs 40
            # 3000-3005: su servicio esta arrancando, ocupado o actualizandose a si mismo
            if ($null -eq $code -or $code -lt 3000 -or $code -gt 3005 -or $try -eq 4) { break }
            Start-Sleep -Seconds 30
        }
        $lines = @(if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -ErrorAction SilentlyContinue | ForEach-Object { [string]$_ -replace '^\[[^\]]*\]\s*:\s*', '' } })
        foreach ($l in @($lines | Where-Object { $_ -match '^Installing updates|successfully installed|interrupted|requires a reboot|^\[\d+\] |No updates available|return code|(?i)\b(error|fail)' })) { Write-Host "    $l" -ForegroundColor DarkGray }
        # los que Command Update dice que ha dejado a medias: la lista va detras de ese aviso
        $before = $pending
        $pending = @(); $inList = $false
        foreach ($l in $lines) {
            if ($l -match 'updates were interrupted') { $inList = $true }
            elseif ($inList -and $l -match '^\[\d+\] (.+)$') { $pending += $Matches[1] }
        }
        if ($code -eq 5 -and $before.Count) { $pending = $before }
        if ($code -eq 1) { $State.NeedsRestart = $true }
        if ($null -eq $code -or @(0, 1) -notcontains $code -or -not $pending.Count) { break }
        Write-Host ((L '  {0} drivers were left halfway: trying again...' '  Han quedado {0} drivers a medias: se repite...') -f $pending.Count)
    }
    # si cambio el driver de red, se espera a que vuelva
    for ($i = 0; $i -lt 12 -and -not (Test-Internet); $i++) { Start-Sleep -Seconds 10 }

    if ($null -eq $code) {
        Write-Warn (L 'Dell Command Update is still working after 40 min: left running, Dell software NOT removed. Run the script again later.' 'Dell Command Update sigue trabajando tras 40 min: se deja terminar y NO se quita el software de Dell. Vuelve a pasar el script más tarde.')
        Add-Change (L 'Dell drivers: not finished, run the script again' 'Drivers de Dell: sin terminar, vuelve a pasar el script')
        return $false
    }
    if ($pending.Count -and @(0, 1, 5) -contains $code) {
        Write-Warn ((L '{0} drivers are still missing. Restart and run the script again: {1}' 'Faltan {0} drivers. Reinicia y vuelve a pasar el script: {1}') -f $pending.Count, ($pending -join '; '))
        Add-Change ((L 'Dell drivers: {0} missing, restart and run the script again' 'Drivers de Dell: faltan {0}, reinicia y vuelve a pasar el script') -f $pending.Count)
        $State.NeedsRestart = $true
        return $true
    }
    switch ($code) {
        500 { Write-Ok (L 'Drivers: already up to date.' 'Drivers: ya estaban al día.') }
        0   { Write-Ok (L 'Drivers updated.' 'Drivers actualizados.'); Add-Change (L 'Dell drivers updated' 'Drivers de Dell actualizados') }
        1   {
            Write-Ok (L 'Drivers updated: they finish installing after the restart.' 'Drivers actualizados: terminan de instalarse al reiniciar.')
            Add-Change (L 'Dell drivers updated (restart needed)' 'Drivers de Dell actualizados (falta reiniciar)')
            $State.NeedsRestart = $true
        }
        5   {
            Write-Warn (L 'Windows had a restart pending: drivers NOT updated. Restart and run the script again.' 'Windows tenía un reinicio pendiente: drivers SIN actualizar. Reinicia y vuelve a pasar el script.')
            Add-Change (L 'Dell drivers: restart and run the script again' 'Drivers de Dell: reinicia y vuelve a pasar el script')
            $State.NeedsRestart = $true
        }
        default {
            Write-Warn ((L 'Dell Command Update ended with code {0}: some driver may be missing. Log: {1}' 'Dell Command Update acabó con el código {0}: puede faltar algún driver. Registro: {1}') -f $code, $log)
            Add-Change ((L 'Dell drivers: code {0}, check' 'Drivers de Dell: código {0}, revisar') -f $code)
        }
    }
    if (@(0, 1, 500) -contains $code) {
        Set-Content -LiteralPath $DellDriversMark -Value "$(Get-Date -Format s) code $code" -Encoding ASCII
        Remove-FileQuiet $DellDriversTodo
    }
    return $true
}

function Remove-DellProgram($a) {
    $id = [string]$a.PSChildName
    if     ([string]$a.QuietUninstallString -match '^"([^"]+)"\s*(.*)$') { $exe = $Matches[1]; $argLine = $Matches[2] }
    elseif ([string]$a.UninstallString -match '(?i)msiexec' -and $id -match '^\{[0-9A-Fa-f-]{36}\}$') { $exe = "$env:SystemRoot\System32\msiexec.exe"; $argLine = "/x $id /qn /norestart" }
    # InstallShield (Dell Optimizer): -silent le quita la ventana
    elseif ([string]$a.UninstallString -match '^"([^"]+)"\s*(.*)$') { $exe = $Matches[1]; $argLine = "$($Matches[2]) -silent" }
    else { return }
    if (-not (Test-Path -LiteralPath $exe)) { return }
    Write-Host ((L '  Removing {0}...' '  Quitando {0}...') -f $a.DisplayName)
    $code = Invoke-DellProcess $exe $argLine 10
    if ($code -eq 3010 -or $code -eq 1641) { $State.NeedsRestart = $true }
    elseif ($code -ne 0) { Write-Host ((L '    code {0}' '    código {0}') -f $(if ($null -eq $code) { '> 10 min' } else { $code })) -ForegroundColor DarkGray }
}

function Remove-DellSoftware {
    $before = @(Get-DellPrograms)
    # 1. los programas; Core Services (TechHub), del que cuelgan otros, al final
    foreach ($a in @($before | Where-Object { -not $_.SystemComponent } | Sort-Object { $_.DisplayName -like 'Dell Core Services*' }, DisplayName)) { Remove-DellProgram $a }
    # 2. las piezas ocultas que hayan quedado sueltas
    foreach ($a in @(Get-DellPrograms)) { Remove-DellProgram $a }
    # 3. sus apps de la Tienda, tambien para cuentas nuevas
    try {
        foreach ($n in $DellStoreApps) {
            foreach ($pkg in @(Get-AppxPackage -AllUsers -Name $n -ErrorAction Stop)) { try { Remove-AppxPackage -Package $pkg.PackageFullName -AllUsers -ErrorAction Stop } catch { } }
        }
        foreach ($pp in @(Get-AppxProvisionedPackage -Online -ErrorAction Stop | Where-Object { Test-AppNameMatch $_.DisplayName $DellStoreApps })) {
            try { Remove-AppxProvisionedPackage -Online -PackageName $pp.PackageName -ErrorAction Stop | Out-Null } catch { }
        }
    } catch { Write-Warn ((L 'Dell Store apps: {0}' 'Apps de Dell de la Tienda: {0}') -f $_.Exception.Message) }
    # 4. la tarea que reinstala SupportAssist
    Get-ScheduledTask -TaskName 'Dell SupportAssist*' -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false -ErrorAction SilentlyContinue

    $left = @(Get-DellPrograms | ForEach-Object { $_.DisplayName } | Sort-Object -Unique)
    if ($left.Count) { Write-Warn ((L 'Still installed: {0}. Restart and run the script again.' 'Sigue instalado: {0}. Reinicia y vuelve a pasar el script.') -f ($left -join ', ')) }
    elseif ($before.Count) { Write-Ok (L 'Dell software removed.' 'Software de Dell quitado.') }
    else { Write-Ok (L 'No Dell software to remove.' 'No hay software de Dell que quitar.') }
    if ($before.Count -and -not $left.Count) { Add-Change (L 'Removed Dell software' 'Software de Dell quitado') }
}

function Invoke-DellSetup($pc) {
    if (-not (Test-DellPC)) { return }
    Write-Section (L 'DELL  (drivers up to date, Dell software out)' 'DELL  (drivers al día y fuera el software de Dell)')

    # Windows baja solo la app del fabricante al detectar sus dispositivos: se bloquea
    $md = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Device Metadata'
    Initialize-RegistryKey $md
    Set-ItemProperty -Path $md -Name PreventDeviceMetadataFromNetwork -Value 1 -Type DWord

    # Drivers: solo en el primer montaje. En una mesa que ya funciona no se cambian solos.
    $first = -not (Test-Path -LiteralPath $DellDriversMark) -and (-not (Test-PanelRegistered) -or (Test-Path -LiteralPath $DellDriversTodo))
    if ($first) {
        New-Item -ItemType Directory -Path (Split-Path -Path $DellDriversTodo) -Force | Out-Null
        Set-Content -LiteralPath $DellDriversTodo -Value (Get-Date -Format s) -Encoding ASCII
    } else { Write-Note (L '  This PC was already set up: by default its drivers are not touched.' '  Este PC ya estaba montado: por defecto no se tocan sus drivers.') }
    $canRemove = $true
    if (Ask-YesNo (L '  Update the drivers with the Dell tool? (never the BIOS)' '  ¿Actualizar los drivers con la herramienta de Dell? (nunca la BIOS)') $first) { $canRemove = Update-DellDrivers }
    else { Write-Skip (L 'Drivers left as they are.' 'Drivers sin tocar.') }

    if ($canRemove) {
        if (Ask-YesNo (L '  Remove the Dell software? (the drivers stay)' '  ¿Quitar el software de Dell? (los drivers se quedan)') ([bool]$Prof.RemoveApps)) { Remove-DellSoftware }
        else { Write-Skip (L 'Dell software kept.' 'Software de Dell sin tocar.') }
    }

    $bad = @(Get-ProblemDevices)
    if ($bad.Count -eq 0) { Write-Ok (L 'Every device has its driver.' 'Todos los dispositivos tienen su driver.') }
    else {
        $txt = @($bad | ForEach-Object { '{0} ({1})' -f $(if ($_.Name) { $_.Name } else { $_.DeviceID }), $_.ConfigManagerErrorCode }) -join ', '
        Write-Warn ((L 'Devices without driver or with an error: {0}. If they are still there after the restart, get the driver from dell.com/support with the serial number.' 'Dispositivos sin driver o con error: {0}. Si siguen así tras reiniciar, baja el driver de dell.com/support con el número de serie.') -f $txt)
        Add-Change ((L 'CHECK devices: {0}' 'REVISAR dispositivos: {0}') -f $txt)
    }
}
