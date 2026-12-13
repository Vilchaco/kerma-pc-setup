# =====================================================================
#  PANEL DE ESTADO: el PC envia su estado cada 5 minutos a
#  https://kermasetup.netlify.app/estado (tarea "Kerma - Status")
# =====================================================================

# Lo que el recolector debe buscar en este PC (pc.json)
function Get-StatusConfig($pc) {
    $saved = Get-SavedAppPaths
    $list = [ordered]@{}
    foreach ($k in (Get-ProgramList $pc)) {
        $p = $Packages[$k]
        if (-not $p -or -not $p.Check) { continue }
        $proc = if ($p.Process) { $p.Process } elseif ($p.Check -match '\.exe$') { [IO.Path]::GetFileNameWithoutExtension($p.Check) } else { '' }
        $list[$k] = @{ name = $p.Name; check = $p.Check; process = $proc; autostart = $false }
    }
    # task = su tarea de arranque: el vigilante del recolector la lanza si la app se cierra
    $hostName = if ($State.HostRenamed -or $State.RenameWanted) { $pc.Hostname } else { $env:COMPUTERNAME }
    foreach ($k in @($pc.Apps)) {
        $a = $Apps[$k]
        $path = if ($saved[$k]) { $saved[$k] } elseif ($a.Path) { [Environment]::ExpandEnvironmentVariables([string]$a.Path) } else { '' }
        $proc = if ($path -match '\.exe$') { [IO.Path]::GetFileNameWithoutExtension($path) } else { '' }
        $task = if ($a.SelfStarts) { '' } else { "$hostName - $($a.Name) Startup" }
        if ($k -eq 'Scanner') {
            $scannerTask = Get-ScheduledTask -TaskPath '\' -TaskName 'Datalogic Matrix120 Keyboard Wedge' -ErrorAction SilentlyContinue
            if ($scannerTask) {
                $path = [string]$scannerTask.Actions[0].Execute
                $proc = 'Datalogic-Launcher'
                $task = $scannerTask.TaskName
            }
        }
        if ($list.Contains($k)) { $list[$k].autostart = $true; $list[$k].task = $task; continue }
        # sin ruta en un PC que no es mesa (Cameras de la oficina): como antes, no se manda
        if (-not $path -and $pc.Profile -ne 'Table') { continue }
        # sin ruta (Card Scanner o Dealer App sin instalar): se manda igual, para que el
        # panel sepa que esta mesa la necesita y la marque como que falta
        $list[$k] = @{ name = $a.Name; check = $path; process = $proc; autostart = $true; task = $task }
    }
    # Kerma Remote: un .ps1, el panel lo ve abierto si corre desde su carpeta
    $rc = Get-RemoteCommands $pc
    if ($Prof.Remote -and $rc -and $rc.Count) {
        $list['KermaRemote'] = @{ name = 'Kerma Remote'; check = 'C:\ProgramData\Kerma\remote\KermaRemote.ps1'; process = ''; autostart = $true; task = 'Kerma - Remote' }
    }
    # Lo que debe tener el PC segun su perfil (el panel lo compara con lo que hay: "Montaje")
    $progs = @(Get-ProgramList $pc)
    $isTable = ($pc.Profile -eq 'Table')
    $expect = [ordered]@{
        scarlett = $isTable
        ethernet = ($isTable -and $pc.Adapter -ne 'Wi-Fi')
        obs      = ($progs -contains 'OBS' -and [bool]$Prof.ProgramSettings)
        hdmi     = ($progs -contains 'HdmiMirror' -and @($pc.Without) -notcontains 'HdmiMirror')
    }
    return [ordered]@{
        key = $pc.Key; label = $pc.Label; type = $pc.Type; group = $pc.Group; game = $pc.Game; profile = $pc.Profile
        script_version = $ScriptVersion; apps = @($list.Values)
        # el recolector corre como SYSTEM: la carpeta del usuario de la mesa (OBS, Stream Deck)
        profile_dir = $env:USERPROFILE; expect = $expect
    }
}

# Sube el log de esta ejecucion al panel (necesita que el PC este registrado).
function Send-SetupLog([string]$key) {
    $keyFile = Join-Path $env:ProgramData 'Kerma\status.key'
    if (-not (Test-Path -LiteralPath $keyFile) -or -not $script:LogFile -or -not (Test-Path -LiteralPath $script:LogFile)) {
        Write-Host (L '  (Log not uploaded: this PC is not registered in the status panel.)' '  (El log no se subió: este PC no está registrado en el panel.)') -ForegroundColor DarkGray
        return
    }
    if (-not $key) { $key = $env:COMPUTERNAME }
    $fs = [IO.File]::Open($script:LogFile, 'Open', 'Read', 'ReadWrite')
    try { $sr = New-Object IO.StreamReader($fs, $true); $text = $sr.ReadToEnd(); $sr.Dispose() } finally { $fs.Dispose() }
    $body = [Text.Encoding]::UTF8.GetBytes($text)
    $url = "$PanelBase/api/log?id=$([uri]::EscapeDataString($key))"
    Invoke-RestMethod -Uri $url -Method Post -Headers @{ 'x-kerma-key' = (Get-Content -LiteralPath $keyFile -Raw).Trim() } -Body $body -ContentType 'text/plain; charset=utf-8' -UseBasicParsing -TimeoutSec 30 | Out-Null
    Write-Host ((L '  Log uploaded to the status panel ({0}).' '  Log subido al panel de estado ({0}).') -f $key) -ForegroundColor Green
}


function Install-SandboxComponentUpdater($pc, [string]$dataDir) {
    if ($pc.Key -ne 'SBX01' -or $pc.Game -ne 'sandbox' -or $pc.Profile -ne 'Table') { return }
    $oldTasks = @{}
    $pausedTasks = @()
    $previousFiles = @{}
    $writtenFiles = @()
    $taskNames = @('Kerma - Sandbox Component Update', 'Kerma - Sandbox Wallpaper', 'Kerma - Sandbox Stream Deck')
    try {
        $parent = Get-Item -LiteralPath $dataDir -Force -ErrorAction Stop
        if ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'The Kerma data folder is a reparse point.' }
        $parentAcl = Get-Acl -LiteralPath $dataDir -ErrorAction Stop
        $trustedSids = @('S-1-5-18', 'S-1-5-32-544')
        $trustedSids += @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | ForEach-Object { $_.SID.Value })
        $ownerSid = (New-Object Security.Principal.NTAccount($parentAcl.Owner)).Translate([Security.Principal.SecurityIdentifier]).Value
        if ($trustedSids -notcontains $ownerSid) { throw 'The Kerma data folder is not owned by an administrator or SYSTEM.' }
        $writeRights = [Security.AccessControl.FileSystemRights]::WriteData -bor [Security.AccessControl.FileSystemRights]::AppendData -bor [Security.AccessControl.FileSystemRights]::WriteAttributes -bor [Security.AccessControl.FileSystemRights]::WriteExtendedAttributes -bor [Security.AccessControl.FileSystemRights]::CreateFiles -bor [Security.AccessControl.FileSystemRights]::CreateDirectories -bor [Security.AccessControl.FileSystemRights]::Delete -bor [Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles -bor [Security.AccessControl.FileSystemRights]::ChangePermissions -bor [Security.AccessControl.FileSystemRights]::TakeOwnership
        foreach ($rule in $parentAcl.Access) {
            if ($rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow) { continue }
            $sid = $rule.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value
            if ($trustedSids -notcontains $sid -and ([Security.AccessControl.FileSystemRights]$rule.FileSystemRights -band $writeRights)) {
                throw 'The Kerma data folder grants write access outside Administrators and SYSTEM.'
            }
        }

        $source = Join-Path $Root 'tools'
        $base = Join-Path $dataDir 'component-updater'
        $wallDir = Join-Path $dataDir 'wallpaper'
        $fontsDir = Join-Path $wallDir 'fonts'
        $sdDir = Join-Path $dataDir 'streamdeck'
        $datalogicDir = Join-Path $dataDir 'datalogic-update'
        $trustFile = Join-Path $base 'trust.json'
        $certFile = Join-Path $base 'approval.cer'
        $hasTrust = Test-Path -LiteralPath $trustFile -PathType Leaf
        $hasCertificate = Test-Path -LiteralPath $certFile -PathType Leaf
        if ($hasTrust -ne $hasCertificate) { throw 'Incomplete Sandbox approval enrollment; repair the certificate and trust record before updating.' }
        $migrate = $hasTrust -and $hasCertificate

        foreach ($name in $taskNames) {
            $task = Get-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction SilentlyContinue
            if (-not $task) { continue }
            if (-not $migrate) { throw 'Sandbox updater tasks exist without the enrolled certificate and trust record; repair enrollment before updating.' }
            if ($task.State -in @('Running', 'Queued')) { throw ('Wait for the Sandbox updater task to finish: ' + $name) }
            $oldTasks[$name] = [bool]$task.Settings.Enabled
        }

        $sidType = [Security.Principal.SecurityIdentifier]
        foreach ($directory in @($base, $wallDir, $fontsDir, $sdDir, $datalogicDir)) {
            if (-not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Path $directory -ErrorAction Stop | Out-Null }
            $item = Get-Item -LiteralPath $directory -Force
            if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw ('Invalid Sandbox directory: ' + $directory) }
            $acl = Get-Acl -LiteralPath $directory
            if ($trustedSids -notcontains $acl.GetOwner($sidType).Value) { throw ('Untrusted owner on: ' + $directory) }
            foreach ($rule in $acl.GetAccessRules($true, $true, $sidType)) {
                if ($rule.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
                    -not ($rule.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) -and
                    $trustedSids -notcontains $rule.IdentityReference.Value -and ($rule.FileSystemRights -band $writeRights)) {
                    throw ('Untrusted write access on: ' + $directory)
                }
            }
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

        # Staged bytes and the manual apply helper are readable by the operator,
        # but only SYSTEM/Administrators can replace either one.
        $operatorSid = (Get-LocalUser -Name 'kg-tbl-sbx-01' -ErrorAction Stop).SID
        $datalogicSecurity = New-Object Security.AccessControl.DirectorySecurity
        $datalogicSecurity.SetAccessRuleProtection($true, $false)
        $datalogicSecurity.SetOwner($administrators)
        foreach ($sid in @($system, $administrators)) {
            $datalogicSecurity.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($sid, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
        }
        $datalogicSecurity.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($operatorSid, 'ReadAndExecute', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
        Set-Acl -LiteralPath $datalogicDir -AclObject $datalogicSecurity -ErrorAction Stop

        $files = @(
            @{ Source = (Join-Path $source 'SandboxComponentUpdater.ps1'); Destination = (Join-Path $base 'SandboxComponentUpdater.ps1') },
            @{ Source = (Join-Path $source 'Register-SandboxComponentUpdater.ps1'); Destination = (Join-Path $base 'Register-SandboxComponentUpdater.ps1') },
            @{ Source = (Join-Path $source 'Apply-SandboxWallpaper.ps1'); Destination = (Join-Path $wallDir 'Apply-SandboxWallpaper.ps1') },
            @{ Source = (Join-Path $Root 'sections\12-Fondo.ps1'); Destination = (Join-Path $wallDir 'Fondo-Dibujo.ps1') },
            @{ Source = (Join-Path $source 'Apply-SandboxStreamDeck.ps1'); Destination = (Join-Path $sdDir 'Apply-SandboxStreamDeck.ps1') },
            @{ Source = (Join-Path $source 'Apply-SandboxDatalogicBridge.ps1'); Destination = (Join-Path $datalogicDir 'Apply-SandboxDatalogicBridge.ps1') }
        )
        foreach ($fontName in @('Orbitron-Black.ttf', 'Sora-Regular.ttf')) {
            $files += @{ Source = (Join-Path (Get-AssetsDir) ('fonts\' + $fontName)); Destination = (Join-Path $fontsDir $fontName) }
        }
        $cardFile = Join-Path $wallDir 'wallpaper-card.json'
        foreach ($path in @($files.Destination) + @($cardFile)) {
            if (Test-Path -LiteralPath $path) {
                $item = Get-Item -LiteralPath $path -Force
                if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw ('Invalid Sandbox file: ' + $path) }
                $acl = Get-Acl -LiteralPath $path
                if ($trustedSids -notcontains $acl.GetOwner($sidType).Value) { throw ('Untrusted owner on: ' + $path) }
                foreach ($rule in $acl.GetAccessRules($true, $true, $sidType)) {
                    if ($rule.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
                        $trustedSids -notcontains $rule.IdentityReference.Value -and ($rule.FileSystemRights -band $writeRights)) {
                        throw ('Untrusted write access on: ' + $path)
                    }
                }
                $previousFiles[$path] = [IO.File]::ReadAllBytes($path)
            }
        }
        foreach ($name in $oldTasks.Keys) {
            if ((Get-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction Stop).State -in @('Running', 'Queued')) {
                throw ('Task started during preflight; retry when idle: ' + $name)
            }
            if ($oldTasks[$name]) {
                Disable-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction Stop | Out-Null
                $pausedTasks += $name
            }
        }

        foreach ($file in $files) {
            $writtenFiles += $file.Destination
            Copy-Item -LiteralPath $file.Source -Destination $file.Destination -Force -ErrorAction Stop
        }
        $tagInfo = Get-WallpaperTag $pc
        $cardName = if ($pc.WallpaperText) { $pc.WallpaperText } else { $pc.Label }
        $writtenFiles += $cardFile
        [ordered]@{ name = [string]$cardName; tag = [string]$tagInfo.Text; color = [string]$tagInfo.Color } |
            ConvertTo-Json -Compress | Set-Content -LiteralPath $cardFile -Encoding UTF8

        if (-not $migrate) {
            Write-Note (L '  Sandbox component updater is prepared but not enrolled. An administrator must enroll the approval certificate once.' '  El actualizador por componentes de Sandbox quedó preparado, pero falta enrolarlo. Un administrador debe agregar el certificado de aprobación una vez.')
            Write-Note (L '  Enrollment script: C:\ProgramData\Kerma\component-updater\Register-SandboxComponentUpdater.ps1' '  Script de enrolamiento: C:\ProgramData\Kerma\component-updater\Register-SandboxComponentUpdater.ps1')
            return
        }
        & (Join-Path $base 'Register-SandboxComponentUpdater.ps1') -PublicCertificatePath $certFile -ReactivateTasks $pausedTasks
        Write-Ok (L 'Sandbox component updater tasks migrated with the enrolled certificate.' 'Se migraron las tareas del actualizador de Sandbox con el certificado enrolado.')
        Write-Note (L 'Datalogic bridge approvals are staged automatically and require a manual safe-window apply in the interactive operator session.' 'Las aprobaciones del puente Datalogic se preparan automáticamente; aplíquelas manualmente en una ventana segura desde la sesión interactiva del operador: powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:ProgramData\Kerma\datalogic-update\Apply-SandboxDatalogicBridge.ps1"')
    } catch {
        $original = $_
        $rollbackErrors = @()
        foreach ($path in $writtenFiles) {
            try {
                if ($previousFiles.ContainsKey($path)) { [IO.File]::WriteAllBytes($path, $previousFiles[$path]) }
                elseif (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
            } catch { $rollbackErrors += $_.Exception.Message }
        }
        foreach ($name in $pausedTasks) {
            try { Enable-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction Stop | Out-Null }
            catch { $rollbackErrors += $_.Exception.Message }
        }
        Write-Fail ((L 'Sandbox component updater could not be prepared: {0}' 'No se pudo preparar el actualizador de componentes de Sandbox: {0}') -f $original.Exception.Message)
        foreach ($rollbackError in $rollbackErrors) {
            Write-Fail ((L 'Sandbox updater rollback could not be completed: {0}' 'No se pudo completar la reversión del actualizador de Sandbox: {0}') -f $rollbackError)
        }
    }
}
function Test-PanelRegistered { return (Test-Path -LiteralPath (Join-Path $env:ProgramData 'Kerma\status.key')) }

function Install-CpuTemperatureProvider {
    $programFiles = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
    $provider = Join-Path $programFiles 'Kerma-LibreHardwareMonitor-0.9.6'
    $dll = Join-Path $provider 'LibreHardwareMonitorLib.dll'
    $installed = Get-ItemPropertyValue -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\PawnIO' `
        -Name DisplayVersion -ErrorAction SilentlyContinue
    $driverVersion = $null
    $currentDriver = [version]::TryParse([string]$installed, [ref]$driverVersion) -and $driverVersion -ge [version]'2.2.0'
    $driver = Get-CimInstance -ClassName Win32_SystemDriver -Filter "Name = 'PawnIO'" -ErrorAction Stop
    if ($currentDriver -and $driver -and (Test-Path -LiteralPath $dll -PathType Leaf)) { return }

    $stage = Join-Path $programFiles ('Kerma-CpuTemperature-' + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $stage -ErrorAction Stop | Out-Null
    try {
        if (-not ($currentDriver -and $driver)) {
            if ($currentDriver -and $driverVersion -gt [version]'2.2.0') {
                throw (L 'A newer PawnIO is registered without its driver service. Repair that version first.' 'Hay una versión más reciente de PawnIO registrada sin su servicio. Repara esa versión primero.')
            }
            $installer = Join-Path $stage 'PawnIO_setup.exe'
            $uri = 'https://github.com/namazso/PawnIO.Setup/releases/download/2.2.0/PawnIO_setup.exe'
            Invoke-WebRequest -Uri $uri -OutFile $installer -UseBasicParsing -TimeoutSec 90 -ErrorAction Stop
            if ((Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash -ne '1F519A22E47187F70A1379A48CA604981C4FCF694F4E65B734AAA74A9FBA3032') {
                throw (L 'PawnIO installer SHA-256 mismatch.' 'El SHA-256 del instalador de PawnIO no coincide.')
            }
            $process = Start-Process -FilePath $installer -ArgumentList '-install', '-silent' -Wait -PassThru -ErrorAction Stop
            if ($process.ExitCode -eq 3010) {
                $State.NeedsRestart = $true
                Write-Warn (L 'PawnIO requires a restart before CPU temperature is available.' 'PawnIO requiere reiniciar para que esté disponible la temperatura del CPU.')
            } elseif ($process.ExitCode -ne 0) {
                throw ((L 'PawnIO setup returned code {0}.' 'El instalador de PawnIO devolvió el código {0}.') -f $process.ExitCode)
            } elseif (-not (Get-CimInstance -ClassName Win32_SystemDriver -Filter "Name = 'PawnIO'" -ErrorAction Stop)) {
                throw (L 'PawnIO setup exited without registering the driver.' 'El instalador de PawnIO terminó sin registrar el controlador.')
            }
        }

        if (-not (Test-Path -LiteralPath $dll -PathType Leaf)) {
            $zip = Join-Path $stage 'LibreHardwareMonitor.zip'
            $uri = 'https://github.com/LibreHardwareMonitor/LibreHardwareMonitor/releases/download/v0.9.6/LibreHardwareMonitor.zip'
            Invoke-WebRequest -Uri $uri -OutFile $zip -UseBasicParsing -TimeoutSec 90 -ErrorAction Stop
            if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne '086D9F1B5A99E643EDC2CFAAAC16051685B551E4C5AC0B32A57C58C0E529C001') {
                throw (L 'LibreHardwareMonitor ZIP SHA-256 mismatch.' 'El SHA-256 del ZIP de LibreHardwareMonitor no coincide.')
            }
            $unpacked = Join-Path $stage 'provider'
            Expand-Archive -LiteralPath $zip -DestinationPath $unpacked -ErrorAction Stop
            if (-not (Test-Path -LiteralPath (Join-Path $unpacked 'LibreHardwareMonitorLib.dll') -PathType Leaf)) {
                throw (L 'LibreHardwareMonitorLib.dll is missing from the verified ZIP.' 'Falta LibreHardwareMonitorLib.dll en el ZIP verificado.')
            }
            [IO.Directory]::Move($unpacked, $provider)
        }
        Write-Ok (L 'CPU temperature provider installed.' 'Proveedor de temperatura del CPU instalado.')
    } finally { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
}

function Invoke-StatusPanel($pc) {
    Write-Section (L 'STATUS PANEL  (kermasetup.netlify.app/estado)' 'PANEL DE ESTADO  (kermasetup.netlify.app/estado)')
    Write-Host (L '  This PC will send its state every 5 minutes: clock, apps, disk, network, RustDesk.' '  Este PC enviará su estado cada 5 minutos: hora, apps, disco, red, RustDesk.')
    Write-Host ''
    if (-not (Ask-YesNo (L '  Register this PC in the status panel?' '  ¿Registrar este PC en el panel de estado?') ([bool]$Prof.Panel))) { Write-Skip (L 'Not registered.' 'No registrado.'); return }

    $dir = Initialize-KermaDataDir
    $collector = Join-Path $dir 'Kerma-Status.ps1'
    Copy-Item -LiteralPath (Join-Path $Root 'Kerma-Status.ps1') -Destination $collector -Force
    # reinicio de la Scarlett (boton del panel y de Companion); lo carga Kerma-Status
    Copy-Item -LiteralPath (Join-Path $Root 'Kerma-ScarlettReset.ps1') -Destination (Join-Path $dir 'Kerma-ScarlettReset.ps1') -Force
    (Get-StatusConfig $pc) | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $dir 'pc.json') -Encoding UTF8

    # ---- clave de escritura: se pide una vez con el PIN; el PIN no se guarda
    $keyFile = Join-Path $dir 'status.key'
    if (Test-Path -LiteralPath $keyFile) {
        Write-Ok (L 'This PC is already registered in the panel.' 'Este PC ya estaba registrado en el panel.')
    } else {
        $pin = $script:Secrets.PanelPin
        if (-not $pin -and -not $script:Auto) { $pin = Read-Secret (L '  Panel PIN (input is hidden; Enter to skip)' '  PIN del panel (no se ve al escribir; Enter para saltar)') }
        if (-not $pin) { Write-Skip (L 'No PIN given - not registered (run the script again to do it).' 'Sin PIN: no se registró (vuelve a pasar el script para hacerlo).'); return }
        try {
            $resp = Invoke-RestMethod -Uri "$PanelBase/api/register" -Method Post -Headers @{ 'x-pin' = $pin } -UseBasicParsing -TimeoutSec 20
            Set-Content -LiteralPath $keyFile -Value $resp.key -Encoding Ascii
            Write-Ok (L 'PC registered in the status panel.' 'PC registrado en el panel de estado.')
        } catch {
            $code = 0
            try { $code = [int]$_.Exception.Response.StatusCode } catch { }
            if ($code -eq 401) { Write-Fail (L 'Wrong panel PIN - not registered.' 'PIN del panel incorrecto: no se registró.') }
            elseif ($code -eq 429) { Write-Fail (L 'Too many wrong PINs: the panel is locked for 15 minutes.' 'Demasiados PIN incorrectos: el panel queda bloqueado 15 minutos.') }
            else { Write-Fail ((L 'Could not reach the panel: {0}' 'No se pudo contactar con el panel: {0}') -f $_.Exception.Message) }
            return
        } finally { $pin = $null }
    }

    if ($pc.Type -eq 'Table' -or $pc.Profile -eq 'MCR') {
        try { Install-CpuTemperatureProvider }
        catch {
            Write-Warn ((L 'CPU temperature setup failed: {0}. Status reporting will continue.' 'Falló la instalación del monitor de temperatura del CPU: {0}. El equipo seguirá reportando.') -f $_.Exception.Message)
        }
    }

    # ---- tarea: cada 5 minutos y al encender, como SYSTEM
    $taskName = 'Kerma - Status'
    $triggers = @((New-ScheduledTaskTrigger -AtStartup), (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 5)))
    $err = Register-SystemTask $taskName $collector $triggers 3 @(, @('/sc', 'minute', '/mo', '5'))
    if ($err) { Write-Fail ((L 'Status task NOT created: {0}' 'La tarea del panel NO se creó: {0}') -f $err); return }
    if ($pc.Key -eq 'SBX01' -and $pc.Game -eq 'sandbox' -and $pc.Profile -eq 'Table') {
        Install-SandboxComponentUpdater $pc $dir
    }

    # ---- primer informe ya
    try {
        $res = Invoke-TaskAndWait $taskName
        if ($res -eq 0) { Write-Ok ((L 'First report sent. See it at {0}/estado' 'Primer informe enviado. Míralo en {0}/estado') -f $PanelBase) }
        else { Write-Fail ((L 'The first report failed (code {0}). See {1}\status.log' 'El primer informe falló (código {0}). Mira {1}\status.log') -f $res, $dir) }
    } catch { Write-Fail ((L 'Could not send the first report now: {0}' 'No se pudo enviar el primer informe ahora: {0}') -f $_.Exception.Message) }
    Add-Change (L 'Status panel: reports every 5 minutes' 'Panel de estado: informa cada 5 minutos')
}
