<#
=====================================================================
  Kerma Games - PC status (installed by Kerma-PCSetup.ps1)
=====================================================================
  Collects the state of this PC and sends it to the status panel
  (https://kermasetup.netlify.app/estado). Runs as SYSTEM every 5
  minutes and at startup (task "Kerma - Status"), from
  C:\ProgramData\Kerma, next to pc.json (what this PC should have)
  and status.key (write key, never the panel PIN).

    -Print   show the report on screen (review mode)
    -NoSend  do not send it to the panel
    -Lang    es / en for the screen report
    -Config  pc.json to use (default: next to this script)

  Plain ASCII on purpose (Windows PowerShell 5.1).
=====================================================================
#>
[CmdletBinding()]
param([switch]$Print, [switch]$NoSend, [string]$Lang = 'es', [string]$Config)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$CollectorVersion = '5.24.3'
$PanelUrl    = 'https://kermasetup.netlify.app/api/status'
$TimeServers = @('time.cloudflare.com', 'time.windows.com')
$Here        = $PSScriptRoot
$Warnings    = New-Object System.Collections.ArrayList

function Get-Safe([scriptblock]$sb) { try { & $sb } catch { $null } }

# ------------------------------------------------------------- config
$cfg = $null
foreach ($f in @($Config, (Join-Path $Here 'pc.json'), 'C:\ProgramData\Kerma\pc.json') | Where-Object { $_ }) {
    if (Test-Path -LiteralPath $f) { $cfg = Get-Safe { Get-Content -LiteralPath $f -Raw | ConvertFrom-Json }; if ($cfg) { break } }
}
if (-not $cfg) { [void]$Warnings.Add('pc.json not found: this PC was not configured with Kerma PC Setup 4.3 or later.') }

# ------------------------------------------------------------- clock (raw NTP, same as the setup script)
function ConvertFrom-NtpTimestamp([byte[]]$b, [int]$o) {
    [double]$sec = 0
    [double]$frac = 0
    for ($i = 0; $i -lt 4; $i++) {
        $sec  = ($sec * 256)  + $b[$o + $i]
        $frac = ($frac * 256) + $b[$o + 4 + $i]
    }
    $ms = ($sec * 1000) + (($frac * 1000) / 4294967296)
    return (New-Object DateTime 1900, 1, 1, 0, 0, 0, ([DateTimeKind]::Utc)).AddMilliseconds($ms)
}
function Get-NtpOffset([string]$server) {
    $udp = $null
    try {
        $req = New-Object byte[] 48
        $req[0] = 0x1B
        $udp = New-Object System.Net.Sockets.UdpClient
        $udp.Client.ReceiveTimeout = 3000
        $udp.Connect($server, 123)
        $t1 = [DateTime]::UtcNow
        [void]$udp.Send($req, $req.Length)
        $ep = New-Object System.Net.IPEndPoint ([System.Net.IPAddress]::Any), 0
        $resp = $udp.Receive([ref]$ep)
        $t4 = [DateTime]::UtcNow
        if ($resp.Length -lt 48) { return $null }
        $t2 = ConvertFrom-NtpTimestamp $resp 32
        $t3 = ConvertFrom-NtpTimestamp $resp 40
        return ((($t2 - $t1).TotalSeconds + ($t3 - $t4).TotalSeconds) / 2)
    } catch { return $null } finally { if ($udp) { $udp.Close() } }
}

function Measure-Clock {
    foreach ($srv in $TimeServers) {
        $o = Get-NtpOffset $srv
        if ($null -ne $o) { return @{ Offset = [Math]::Round($o, 3); Server = $srv } }
    }
    return $null
}

# Pone el reloj en hora: w32tm y, si sigue a mas de 1 s, ajuste directo con
# el desfase medido (como el setup). No toca saltos de mas de 12 h: eso seria
# una respuesta NTP mala, no un reloj desfasado.
function Invoke-TimeFix([string]$reason) {
    $before = Measure-Clock
    $res = [ordered]@{ action = 'timesync'; reason = $reason; at = (Get-Date).ToUniversalTime().ToString('o'); before_s = $null; after_s = $null; ok = $false; msg = '' }
    if ($before) { $res.before_s = $before.Offset }
    try { if ((Get-Service -Name w32time).Status -ne 'Running') { Start-Service -Name w32time } } catch { }
    & w32tm.exe /resync /force 2>&1 | Out-Null
    Start-Sleep -Seconds 2
    $after = Measure-Clock
    if ($after -and [Math]::Abs($after.Offset) -gt 1 -and [Math]::Abs($after.Offset) -lt 43200) {
        try {
            Set-Date -Adjust ([TimeSpan]::FromSeconds($after.Offset)) | Out-Null
            $res.msg = 'adjusted directly'
            Start-Sleep -Seconds 1
            $after = Measure-Clock
        } catch { $res.msg = 'Set-Date failed: ' + $_.Exception.Message }
    }
    if ($after) { $res.after_s = $after.Offset; $res.ok = ([Math]::Abs($after.Offset) -le 1) }
    else { $res.msg = 'no time server answered' }
    return $res
}

$clock = @{ offset_s = $null; server = $null; service = $null; timezone = (Get-Safe { (Get-TimeZone).Id }) }
$m = Measure-Clock
# Si se ha ido mas de 1 s, se corrige solo (las cuentas atras de la Dealer App dependen de ello)
if ($m -and [Math]::Abs($m.Offset) -gt 1 -and -not $NoSend) {
    $clock.auto_fix = Invoke-TimeFix 'auto'
    $m = Measure-Clock
}
if ($m) { $clock.offset_s = $m.Offset; $clock.server = $m.Server }
if ($null -eq $clock.offset_s) { [void]$Warnings.Add('No internet time server answered (UDP 123 blocked or no network).') }
$clock.service = [string](Get-Safe { (Get-Service -Name w32time).Status })

# ------------------------------------------------------------- system
function Get-CpuPackageTemperatureC {
    $programFiles = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
    if (-not $programFiles) { return }
    $dll = Join-Path $programFiles 'Kerma-LibreHardwareMonitor-0.9.6\LibreHardwareMonitorLib.dll'
    if (-not (Test-Path -LiteralPath $dll -PathType Leaf)) {
        $dll = Join-Path $programFiles 'Kerma-Piloto-CPU\LibreHardwareMonitorLib.dll'
    }
    if (-not (Test-Path -LiteralPath $dll -PathType Leaf)) { return }

    Get-Safe {
        [void][Reflection.Assembly]::LoadFrom($dll)
        $monitor = [LibreHardwareMonitor.Hardware.Computer]::new()
        try {
            $monitor.IsCpuEnabled = $true
            $monitor.Open()
            $max = $null
            foreach ($processor in $monitor.Hardware) {
                if ($processor.HardwareType -ne 'Cpu') { continue }
                $processor.Update()
                foreach ($sensor in $processor.Sensors) {
                    if ($sensor.SensorType -ne 'Temperature' -or $sensor.Name -notin @('CPU Package', 'Core (Tctl/Tdie)') -or $null -eq $sensor.Value) { continue }
                    $value = [double]$sensor.Value
                    if ($value -ge -40 -and $value -le 150 -and ($null -eq $max -or $value -gt $max)) { $max = $value }
                }
            }
            if ($null -ne $max) { [Math]::Round($max, 1) }
        } finally { $monitor.Close() }
    }
}

$os   = Get-Safe { Get-CimInstance Win32_OperatingSystem }
$cs   = Get-Safe { Get-CimInstance Win32_ComputerSystem }
$bios = Get-Safe { Get-CimInstance Win32_BIOS }
$cpu  = Get-Safe { Get-CimInstance Win32_Processor | Select-Object -First 1 }
$cv   = Get-Safe { Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' }
$disk = Get-Safe { Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'" }

$windows = @{
    caption         = if ($os) { [string]$os.Caption } else { $null }
    build           = if ($os) { [string]$os.BuildNumber } else { $null }
    display_version = if ($cv) { [string]$cv.DisplayVersion } else { $null }
    boot_time       = if ($os) { $os.LastBootUpTime.ToUniversalTime().ToString('o') } else { $null }
}
$hardware = @{
    manufacturer = if ($cs) { [string]$cs.Manufacturer } else { $null }
    model        = if ($cs) { [string]$cs.Model } else { $null }
    serial       = if ($bios) { [string]$bios.SerialNumber } else { $null }
    cpu          = if ($cpu) { ([string]$cpu.Name).Trim() } else { $null }
    ram_gb       = if ($cs) { [Math]::Round($cs.TotalPhysicalMemory / 1GB, 1) } else { $null }
    cpu_package_temperature_c = Get-CpuPackageTemperatureC
}
$diskInfo = if ($disk) { @{ free_gb = [Math]::Round($disk.FreeSpace / 1GB, 1); total_gb = [Math]::Round($disk.Size / 1GB, 1) } } else { $null }
if ($diskInfo -and $diskInfo.free_gb -lt 10) { [void]$Warnings.Add("Low disk space on C: ($($diskInfo.free_gb) GB free).") }
$user = if ($cs -and $cs.UserName) { [string]$cs.UserName } else { $null }

# ------------------------------------------------------------- network
$network = @()
foreach ($a in @(Get-Safe { Get-NetAdapter -Physical | Sort-Object -Property ifIndex })) {
    if (-not $a) { continue }
    $ip  = Get-Safe { Get-NetIPAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction Stop | Where-Object { $_.IPAddress -notlike '169.254.*' } | Select-Object -First 1 }
    $gw  = Get-Safe { Get-NetRoute -InterfaceIndex $a.ifIndex -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Select-Object -First 1 }
    $ipi = Get-Safe { Get-NetIPInterface -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction Stop }
    $dns = Get-Safe { (Get-DnsClientServerAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction Stop).ServerAddresses }
    $network += @{
        name    = [string]$a.Name
        desc    = [string]$a.InterfaceDescription
        status  = [string]$a.Status
        mac     = [string]$a.MacAddress
        ip      = if ($ip) { [string]$ip.IPAddress } else { $null }
        prefix  = if ($ip) { [int]$ip.PrefixLength } else { $null }
        gateway = if ($gw) { [string]$gw.NextHop } else { $null }
        dhcp    = if ($ipi) { [string]$ipi.Dhcp -eq 'Enabled' } else { $null }
        dns     = @($dns | Where-Object { $_ })
        speed   = [string]$a.LinkSpeed
        type    = [string]$a.MediaType
    }
}

# ------------------------------------------------------------- apps (from pc.json)
# apps que solo deben tener una copia abierta (se cuentan sus procesos)
$SingleInstanceProcs = @('obs64')
$apps = @()
if ($cfg -and $cfg.apps) {
    foreach ($app in $cfg.apps) {
        $installed = $false
        $version = $null
        if ($app.check) {
            $installed = Test-Path -LiteralPath $app.check
            if ($installed -and $app.check -match '\.exe$') { $version = Get-Safe { ([string](Get-Item -LiteralPath $app.check).VersionInfo.ProductVersion).Trim() } }
        }
        $running = $null
        $instances = $null
        if ($app.process) {
            $pl = @(Get-Safe { Get-Process -Name $app.process -ErrorAction SilentlyContinue } | Where-Object { $_ })
            $running = $pl.Count -gt 0
            # OBS va en un solo proceso: dos = abierto dos veces (audio doble). Otras apps
            # (Electron...) usan varios procesos con el mismo nombre: ahi no se cuenta.
            if ($SingleInstanceProcs -contains [string]$app.process) { $instances = $pl.Count }
        }
        elseif ($installed -and $app.check -match '\.(bat|cmd|ps1|vbs)$') {
            # lanzador (.bat): no hay un proceso con su nombre. Se busca algo que corra
            # desde su carpeta o que lo nombre en la linea de comandos (Card Scanner)
            if ($null -eq $script:Procs) { $script:Procs = @(Get-Safe { Get-CimInstance Win32_Process -ErrorAction Stop | Select-Object ProcessId, ExecutablePath, CommandLine }) }
            $dir  = Split-Path -Path $app.check -Parent
            $stem = [IO.Path]::GetFileNameWithoutExtension($app.check)
            $hit = $script:Procs | Where-Object { $_.ProcessId -ne $PID -and (([string]$_.ExecutablePath).StartsWith($dir, [StringComparison]::OrdinalIgnoreCase) -or ([string]$_.CommandLine).IndexOf($dir, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or ([string]$_.CommandLine).IndexOf($stem, [StringComparison]::OrdinalIgnoreCase) -ge 0) } | Select-Object -First 1
            # encontrado = abierta; si no, no se sabe (puede lanzar algo de otra carpeta)
            if ($hit) { $running = $true }
        }
        $apps += @{ name = [string]$app.name; installed = $installed; version = $version; running = $running; instances = $instances; autostart = [bool]$app.autostart; path = [string]$app.check; task = [string]$app.task }
    }
}

# ------------------------------------------------------------- vigilante
# Si una app que arranca con Windows esta cerrada (crash, alguien la cerro...), se
# lanza otra vez SU tarea de arranque: abre igual que al encender (OBS sin el aviso de
# modo seguro). Maximo 3 veces por hora y app; si no basta, el panel avisa
# (watchdog_failed). Se pausa desde el panel ("Pausar vigilante", 2 h por defecto).
$WatchFile = Join-Path $Here 'watchdog.json'
$watch = if (Test-Path -LiteralPath $WatchFile) { Get-Safe { Get-Content -LiteralPath $WatchFile -Raw | ConvertFrom-Json } } else { $null }
if (-not $watch) { $watch = [pscustomobject]@{ pausedUntil = $null; restarts = @() } }
$watchEvents = @()
$watchFailed = @()
$nowUtc = (Get-Date).ToUniversalTime()
$restarts = @($watch.restarts | Where-Object { $_ -and ($nowUtc - [datetime]$_.at).TotalHours -lt 24 })
$paused = $watch.pausedUntil -and ([datetime]$watch.pausedUntil) -gt $nowUtc
$bootMin = if ($os) { ((Get-Date) - $os.LastBootUpTime).TotalMinutes } else { 0 }
# mientras corre el setup no se reabre nada: el setup cierra OBS, Stream Deck... a proposito
$setupRunning = [bool](Get-Safe { Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction Stop | Where-Object { $_.CommandLine -like '*Kerma-PCSetup.ps1*' } })
if ($cfg -and $user -and -not $Print -and -not $NoSend -and -not $paused -and -not $setupRunning -and $bootMin -ge 4) {
    foreach ($app in @($cfg.apps)) {
        $a = $apps | Where-Object { $_.name -eq [string]$app.name } | Select-Object -First 1
        if (-not $a -or -not $app.task -or -not $a.autostart -or -not $a.installed -or $a.running -ne $false) { continue }
        $recent = @($restarts | Where-Object { $_.app -eq $a.name -and ($nowUtc - [datetime]$_.at).TotalMinutes -lt 60 })
        if ($recent.Count -ge 3) { $watchFailed += $a.name; continue }
        $ok = $true
        try { Start-ScheduledTask -TaskName ([string]$app.task) -ErrorAction Stop } catch { $ok = $false; $watchFailed += $a.name }
        if ($ok) { $restarts += [pscustomobject]@{ app = $a.name; at = $nowUtc.ToString('o') } }
    }
}
$watch.restarts = @($restarts)
Get-Safe { $watch | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $WatchFile -Encoding UTF8 } | Out-Null
$watchEvents = @($restarts | ForEach-Object { @{ app = [string]$_.app; at = [string]$_.at } })

# ------------------------------------------------------------- scheduled tasks created by the setup
$tasks = @()
foreach ($t in @(Get-Safe { Get-ScheduledTask | Where-Object { $_.TaskName -like 'Kerma - *' -or $_.TaskName -like '* Startup' -or $_.TaskName -eq 'Datalogic Matrix120 Keyboard Wedge' } })) {
    if (-not $t) { continue }
    $info = Get-Safe { Get-ScheduledTaskInfo -TaskName $t.TaskName -TaskPath $t.TaskPath }
    $tasks += @{
        name        = [string]$t.TaskName
        state       = [string]$t.State
        last_result = if ($info) { [int64]$info.LastTaskResult } else { $null }
        last_run    = if ($info -and $info.LastRunTime -and $info.LastRunTime.Year -gt 2000) { $info.LastRunTime.ToUniversalTime().ToString('o') } else { $null }
    }
}

# ------------------------------------------------------------- audio
# Scarlett: cual reiniciarian los botones, su estado y el ultimo reinicio (Kerma-ScarlettReset.ps1,
# misma carpeta). Sin ese script (setup antiguo) no se manda nada y el panel no ensena el boton.
$KsScript = Join-Path $Here 'Kerma-ScarlettReset.ps1'
$scarlett = $null
if (Test-Path -LiteralPath $KsScript) {
    try { . $KsScript; $scarlett = Get-KsScarlettInfo } catch { $scarlett = $null }
}
# Ultimo arranque de la mesa: lo que decidio la pantalla "PREPARING THE TABLE" (startup.log)
$startupLog = @()
$sl = Get-Safe { Get-ChildItem -Path 'C:\KermaStartup\*\startup\startup.log' -ErrorAction Stop | Sort-Object LastWriteTime -Descending | Select-Object -First 1 }
if ($sl) { $startupLog = @(Get-Safe { Get-Content -LiteralPath $sl.FullName -Tail 12 -ErrorAction Stop } | Where-Object { $_ } | ForEach-Object { [string]$_ }) }
$focusrite = @(Get-Safe { Get-PnpDevice -PresentOnly -ErrorAction Stop | Where-Object { $_.InstanceId -like 'USB\VID_1235*' } | ForEach-Object { [string]$_.FriendlyName } } | Where-Object { $_ })
$audio = @{ default_recording = $null; default_playback = $null }
if (Get-Module -ListAvailable -Name AudioDeviceCmdlets) {
    try {
        Import-Module AudioDeviceCmdlets -ErrorAction Stop
        $audio.default_recording = [string](Get-AudioDevice -Recording).Name
        $audio.default_playback  = [string](Get-AudioDevice -Playback).Name
    } catch { }
}

# ------------------------------------------------------------- remote access (RustDesk by direct IP)
$remote = $null
$rsvc = Get-Safe { Get-CimInstance Win32_Service -Filter "Name='RustDesk'" -ErrorAction Stop }
if ($rsvc) {
    $rport = 21118
    $remote = @{
        rustdesk_service = [string]$rsvc.State
        rustdesk_start   = [string]$rsvc.StartMode
        port             = $rport
        listening        = [bool](Get-Safe { Get-NetTCPConnection -LocalPort $rport -State Listen -ErrorAction Stop })
    }
}

# ------------------------------------------------------------- user profile
# This runs as SYSTEM: OBS, Stream Deck... live in the profile of the table user
# (on BJ04 that is C:\Users\Usuario although the account is kg-tbl-bj-04).
function Get-UserProfileDir {
    if ($user) {
        $p = Get-Safe {
            $sid = (New-Object Security.Principal.NTAccount($user)).Translate([Security.Principal.SecurityIdentifier]).Value
            [Environment]::ExpandEnvironmentVariables([string](Get-ItemProperty -LiteralPath "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$sid" -ErrorAction Stop).ProfileImagePath)
        }
        if ($p -and (Test-Path -LiteralPath $p)) { return [string]$p }
    }
    if ($cfg -and $cfg.profile_dir -and (Test-Path -LiteralPath ([string]$cfg.profile_dir))) { return [string]$cfg.profile_dir }
    return $null
}
$ProfileDir = Get-UserProfileDir
$ObsDir = if ($ProfileDir) { Join-Path $ProfileDir 'AppData\Roaming\obs-studio' } else { $null }

# ------------------------------------------------------------- OBS audio (obs-websocket 5, read only)
# Asks OBS for the table microphone ("Mic Dealer"): does it exist, is it muted, is it
# monitored (that is what goes out through the Scarlett), its filters, and its level for
# a few seconds. Never changes anything. Any failure = "unknown", never a problem: the
# report must always go out. Hard limit of 8 s for the whole thing.
function Get-ObsAudio([string]$obsDir, [string]$mic = 'Mic Dealer', [int]$sampleMs = 3000) {
    $r = [ordered]@{ state = 'unknown'; version = $null; mic = $null; error = $null }
    if (-not $obsDir) { $r.state = 'no_profile'; return $r }
    $wsFile = Join-Path $obsDir 'plugin_config\obs-websocket\config.json'
    $wsCfg = if (Test-Path -LiteralPath $wsFile) { Get-Safe { Get-Content -LiteralPath $wsFile -Raw | ConvertFrom-Json } } else { $null }
    if (-not $wsCfg) { $r.state = 'no_config'; return $r }
    if ($wsCfg.server_enabled -ne $true) { $r.state = 'disabled'; return $r }
    if (-not (Get-Process -Name 'obs64' -ErrorAction SilentlyContinue)) { $r.state = 'closed'; return $r }
    $port = if ([int]$wsCfg.server_port -gt 0) { [int]$wsCfg.server_port } else { 4455 }
    $ws = $null
    $cts = New-Object System.Threading.CancellationTokenSource 8000
    try {
        $ws = New-Object System.Net.WebSockets.ClientWebSocket
        # [void]: in PowerShell these calls leave an empty object in the output, and the
        # function would return a list instead of one result (seen on BJ04, 8-dec-2026)
        [void]$ws.ConnectAsync([uri]"ws://127.0.0.1:$port", $cts.Token).GetAwaiter().GetResult()
        $buf = New-Object byte[] 65536
        $recv = {
            $ms = New-Object IO.MemoryStream
            do {
                $res = $ws.ReceiveAsync([ArraySegment[byte]]::new($buf), $cts.Token).GetAwaiter().GetResult()
                if ($res.MessageType -eq [System.Net.WebSockets.WebSocketMessageType]::Close) { throw 'OBS closed the connection' }
                $ms.Write($buf, 0, $res.Count)
            } until ($res.EndOfMessage)
            [Text.Encoding]::UTF8.GetString($ms.ToArray()) | ConvertFrom-Json
        }
        $send = {
            param($obj)
            $bytes = [Text.Encoding]::UTF8.GetBytes(($obj | ConvertTo-Json -Depth 6 -Compress))
            [void]$ws.SendAsync([ArraySegment[byte]]::new($bytes), [System.Net.WebSockets.WebSocketMessageType]::Text, $true, $cts.Token).GetAwaiter().GetResult()
        }
        $hello = & $recv
        if ([int]$hello.op -ne 0) { throw 'no Hello from OBS' }
        $r.version = [string]$hello.d.obsWebSocketVersion
        # InputVolumeMeters (1 << 16) is not in "All": it has to be asked for by itself
        $identify = [ordered]@{ rpcVersion = 1; eventSubscriptions = 65536 }
        if ($hello.d.authentication) {
            $pass = [string]$wsCfg.server_password
            $sha = [Security.Cryptography.SHA256]::Create()
            $secret = [Convert]::ToBase64String($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($pass + [string]$hello.d.authentication.salt)))
            $identify.authentication = [Convert]::ToBase64String($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($secret + [string]$hello.d.authentication.challenge)))
        }
        & $send @{ op = 1; d = $identify }
        $ident = & $recv
        if ([int]$ident.op -ne 2) { throw 'OBS did not accept the connection (password?)' }
        $reqs = [ordered]@{
            mute    = @{ requestType = 'GetInputMute';             requestData = @{ inputName = $mic } }
            monitor = @{ requestType = 'GetInputAudioMonitorType'; requestData = @{ inputName = $mic } }
            volume  = @{ requestType = 'GetInputVolume';           requestData = @{ inputName = $mic } }
            filters = @{ requestType = 'GetSourceFilterList';      requestData = @{ sourceName = $mic } }
        }
        foreach ($k in $reqs.Keys) { & $send @{ op = 6; d = @{ requestType = $reqs[$k].requestType; requestId = $k; requestData = $reqs[$k].requestData } } }
        $answers = @{}
        $peak = $null; $magSum = 0.0; $magN = 0
        $until = (Get-Date).AddMilliseconds($sampleMs)
        while ($answers.Count -lt $reqs.Count -or (Get-Date) -lt $until) {
            # with no audio inputs OBS sends no meters: once the answers are in, the 8 s
            # limit ending the wait is not an error
            try { $m = & $recv } catch { if ($answers.Count -ge $reqs.Count) { break } else { throw } }
            if ([int]$m.op -eq 7) { $answers[[string]$m.d.requestId] = $m.d; continue }
            if ([int]$m.op -eq 5 -and $m.d.eventType -eq 'InputVolumeMeters') {
                foreach ($in in @($m.d.eventData.inputs)) {
                    if ([string]$in.inputName -ne $mic) { continue }
                    foreach ($ch in @($in.inputLevelsMul)) {
                        $ch = @($ch)
                        if ($ch.Count -lt 2) { continue }
                        $mag = [double]$ch[0]; $pk = [double]$ch[1]
                        if ($null -eq $peak -or $pk -gt $peak) { $peak = $pk }
                        $magSum += $mag; $magN++
                    }
                }
            }
        }
        $dB = { param($x) if ($null -eq $x) { $null } elseif ($x -le 0.000001) { -120 } else { [Math]::Round(20 * [Math]::Log10($x), 1) } }
        $ok = { param($k) $answers[$k] -and $answers[$k].requestStatus.result -eq $true }
        $micInfo = [ordered]@{ name = $mic; exists = [bool](& $ok 'mute') }
        if ($micInfo.exists) {
            $micInfo.muted = [bool]$answers['mute'].responseData.inputMuted
            if (& $ok 'monitor') { $micInfo.monitor = [string]$answers['monitor'].responseData.monitorType }
            if (& $ok 'volume') { $micInfo.volume_db = [Math]::Round([double]$answers['volume'].responseData.inputVolumeDb, 1) }
            if (& $ok 'filters') {
                $micInfo.filters = @(@($answers['filters'].responseData.filters) | Where-Object { $_ } | ForEach-Object {
                    @{ name = [string]$_.filterName; kind = [string]$_.filterKind; enabled = [bool]$_.filterEnabled } })
            }
            $micInfo.peak_db = & $dB $peak
            $micInfo.level_db = if ($magN) { & $dB ($magSum / $magN) } else { $null }
            $micInfo.sampled_s = [Math]::Round($sampleMs / 1000, 1)
        }
        $r.mic = $micInfo
        $r.state = 'ok'
    } catch {
        $r.state = 'error'
        $e = $_.Exception
        while ($e.InnerException) { $e = $e.InnerException }
        $r.error = [string]$e.Message
    } finally {
        if ($ws) { try { $ws.Abort(); $ws.Dispose() } catch { } }
        $cts.Dispose()
    }
    return $r
}
$obs = $null
if ($cfg -and $cfg.expect -and $cfg.expect.obs) {
    # while the setup runs (it closes OBS) or OBS is still starting, do not ask
    # (the review of the setup, -Print, does ask: it is read only)
    if ($setupRunning -and -not $Print) { $obs = [ordered]@{ state = 'setup_running' } }
    elseif ($bootMin -lt 3) { $obs = [ordered]@{ state = 'booting' } }
    else { $obs = try { Get-ObsAudio $ObsDir } catch { [ordered]@{ state = 'error'; error = [string]$_.Exception.Message } } }
}

# ------------------------------------------------------------- HDMI Mirror config
$hdmiConfig = $null
if ($cfg -and $cfg.expect -and $cfg.expect.hdmi) {
    $hf = 'C:\Kerma\HdmiMirror\hdmimirror.config.json'
    $hj = if (Test-Path -LiteralPath $hf) { Get-Safe { Get-Content -LiteralPath $hf -Raw | ConvertFrom-Json } } else { $null }
    $hdmiConfig = @{ exists = [bool](Test-Path -LiteralPath $hf); mirror_on_open = [bool]($hj -and $hj.IniciarAlAbrir -eq $true) }
}

# ------------------------------------------------------------- config backup
# Once an hour it checks whether the settings of OBS, Stream Deck, HDMI Mirror and the
# startup tasks changed; if so, it sends a zip to the panel (one copy per day is kept
# there and in Kerma's Drive). ONLY the files listed here: never status.key, the Kerma
# Remote key, RustDesk or anything else of C:\ProgramData\Kerma.
$BackupState = Join-Path $Here 'backup.json'
# the panel takes up to ~4.4 MB (measured 3-dec-2026; 4.8 MB is refused by Netlify)
$BackupMaxBytes = 4MB
function Get-BackupFiles([string]$profileDir) {
    $out = New-Object System.Collections.ArrayList
    function Add-Tree([string]$root, [string]$zipRoot, [string[]]$include, [string[]]$skipDirs) {
        if (-not $root -or -not (Test-Path -LiteralPath $root)) { return }
        foreach ($f in @(Get-ChildItem -LiteralPath $root -Recurse -File -Force -ErrorAction SilentlyContinue)) {
            $rel = $f.FullName.Substring($root.Length).TrimStart('\')
            if ($skipDirs | Where-Object { $rel -like "$_\*" }) { continue }
            if ($include -and -not ($include | Where-Object { $f.Name -like $_ })) { continue }
            if ($f.Name -like '*.bak*' -or $f.Name -like '*.log') { continue }
            # service.json = stream key of OBS: never in a copy (the tables do not stream from OBS)
            if ($f.Name -ieq 'service.json') { continue }
            [void]$out.Add(@{ Path = $f.FullName; Zip = ($zipRoot + '/' + ($rel -replace '\\', '/')) })
        }
    }
    function Add-One([string]$path, [string]$zip) {
        if ($path -and (Test-Path -LiteralPath $path -PathType Leaf)) { [void]$out.Add(@{ Path = $path; Zip = $zip }) }
    }
    if ($profileDir) {
        $o = Join-Path $profileDir 'AppData\Roaming\obs-studio'
        Add-Tree (Join-Path $o 'basic') 'obs-studio/basic' @('*.json', '*.ini') @()
        Add-Tree (Join-Path $o 'themes') 'obs-studio/themes' @() @()
        Add-One (Join-Path $o 'user.ini') 'obs-studio/user.ini'
        Add-One (Join-Path $o 'global.ini') 'obs-studio/global.ini'
        Add-One (Join-Path $o 'plugin_config\obs-websocket\config.json') 'obs-studio/plugin_config/obs-websocket/config.json'
        Add-Tree (Join-Path $profileDir 'AppData\Roaming\Elgato\StreamDeck\ProfilesV3') 'streamdeck/ProfilesV3' @() @()
    }
    Add-One 'C:\Kerma\HdmiMirror\hdmimirror.config.json' 'hdmi-mirror/hdmimirror.config.json'
    Add-Tree 'C:\KermaStartup' 'KermaStartup' @('*.bat', '*.cmd', '*.ps1', '*.vbs', '*.json') @()
    Add-One (Join-Path $Here 'pc.json') 'kerma/pc.json'
    Add-One 'C:\KermaSetup\app-paths.json' 'kerma/app-paths.json'
    return @($out | Sort-Object { $_.Zip })
}
function Read-Shared([string]$path) {
    # OBS / Stream Deck may have the file open: read it without locking them out
    $fs = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try { $ms = New-Object IO.MemoryStream; $fs.CopyTo($ms); return $ms.ToArray() } finally { $fs.Dispose() }
}
function Invoke-ConfigBackup([string]$profileDir, [bool]$force) {
    $st = if (Test-Path -LiteralPath $BackupState) { Get-Safe { Get-Content -LiteralPath $BackupState -Raw | ConvertFrom-Json } } else { $null }
    if (-not $st) { $st = [pscustomobject]@{ hash = $null; sent_at = $null; checked_at = $null; size = $null; files = $null; error = $null; note = $null } }
    $now = (Get-Date).ToUniversalTime()
    if (-not $force -and $st.checked_at -and ($now - [datetime]$st.checked_at).TotalMinutes -lt 60) { return $st }
    $st.checked_at = $now.ToString('o')
    if (-not ($st.PSObject.Properties.Name -contains 'note')) { $st | Add-Member -NotePropertyName note -NotePropertyValue $null }
    try {
        $entries = New-Object System.Collections.ArrayList
        foreach ($f in (Get-BackupFiles $profileDir)) {
            $bytes = Get-Safe { Read-Shared $f.Path }
            if ($null -ne $bytes) { [void]$entries.Add(@{ Zip = $f.Zip; Bytes = $bytes }) }
        }
        # scheduled tasks of the setup, as XML (Register-ScheduledTask -Xml restores them)
        foreach ($t in @(Get-Safe { Get-ScheduledTask | Where-Object { $_.TaskName -like 'Kerma - *' -or $_.TaskName -like '* Startup' -or $_.TaskName -eq 'Datalogic Matrix120 Keyboard Wedge' } })) {
            if (-not $t) { continue }
            $xml = Get-Safe { Export-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath }
            if ($xml) { [void]$entries.Add(@{ Zip = 'tasks/' + ($t.TaskName -replace '[\\/:*?"<>|]', '_') + '.xml'; Bytes = [Text.Encoding]::UTF8.GetBytes([string]$xml) }) }
        }
        $sha = [Security.Cryptography.SHA256]::Create()
        $sb = New-Object Text.StringBuilder
        foreach ($e in $entries) { [void]$sb.Append($e.Zip).Append(':').Append([BitConverter]::ToString($sha.ComputeHash([byte[]]$e.Bytes))).Append("`n") }
        $hash = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($sb.ToString()))) -replace '-', '').ToLower()
        $st.files = $entries.Count
        if ($hash -eq $st.hash -and $st.sent_at -and -not $st.error) {
            # nothing changed: remember the check, so the next one waits an hour
            Get-Safe { $st | ConvertTo-Json -Compress | Set-Content -LiteralPath $BackupState -Encoding UTF8 } | Out-Null
            return $st
        }
        Add-Type -AssemblyName System.IO.Compression
        $makeZip = {
            param($list, [string]$omitted)
            $zms = New-Object IO.MemoryStream
            $zip = New-Object IO.Compression.ZipArchive($zms, [IO.Compression.ZipArchiveMode]::Create, $true)
            try {
                $manifest = [ordered]@{ key = if ($cfg) { [string]$cfg.key } else { $null }; hostname = $env:COMPUTERNAME; at = $now.ToString('o')
                    script_version = if ($cfg) { [string]$cfg.script_version } else { $null }; profile_dir = $profileDir; hash = $hash; omitted = $omitted
                    files = @($list | ForEach-Object { $_.Zip }) }
                $all = @($list) + @(@{ Zip = 'manifest.json'; Bytes = [Text.Encoding]::UTF8.GetBytes(($manifest | ConvertTo-Json -Depth 4)) })
                foreach ($e in $all) {
                    $ze = $zip.CreateEntry([string]$e.Zip, [IO.Compression.CompressionLevel]::Optimal)
                    $s = $ze.Open(); try { $s.Write([byte[]]$e.Bytes, 0, $e.Bytes.Length) } finally { $s.Dispose() }
                }
            } finally { $zip.Dispose() }
            , $zms.ToArray()
        }
        $body = & $makeZip $entries $null
        $st.note = $null
        if ($body.Length -gt $BackupMaxBytes) {
            # too big: the Stream Deck profiles (images) go out first; they can be made again
            # from the repository (assets\streamdeck). The rest must fit.
            $big = $body.Length
            $body = & $makeZip @($entries | Where-Object { $_.Zip -notlike 'streamdeck/*' }) 'streamdeck'
            $st.note = ('sin perfiles de Stream Deck: con ellos ocupaba {0:N1} MB' -f ($big / 1MB))
        }
        $st.size = $body.Length
        if ($body.Length -gt $BackupMaxBytes) { throw ('la copia ocupa {0:N1} MB, mas de los {1} MB que acepta el panel' -f ($body.Length / 1MB), ($BackupMaxBytes / 1MB)) }
        $keyFile = Join-Path $Here 'status.key'
        if (-not (Test-Path -LiteralPath $keyFile)) { throw 'este PC no esta registrado en el panel' }
        $id = if ($cfg -and $cfg.key) { [string]$cfg.key } else { $env:COMPUTERNAME }
        $url = ($PanelUrl -replace '/api/status$', '/api/backup') + '?id=' + [uri]::EscapeDataString($id)
        Invoke-RestMethod -Uri $url -Method Post -Headers @{ 'x-kerma-key' = (Get-Content -LiteralPath $keyFile -Raw).Trim(); 'x-backup-sha' = $hash } -Body $body -ContentType 'application/zip' -TimeoutSec 60 -UseBasicParsing | Out-Null
        $st.hash = $hash; $st.sent_at = $now.ToString('o'); $st.error = $null
    } catch {
        $st.error = [string]$_.Exception.Message
    }
    Get-Safe { $st | ConvertTo-Json -Compress | Set-Content -LiteralPath $BackupState -Encoding UTF8 } | Out-Null
    return $st
}
$backup = $null
if ($cfg -and -not $NoSend -and -not $setupRunning -and $bootMin -ge 10) {
    $b = try { Invoke-ConfigBackup $ProfileDir $false } catch { [pscustomobject]@{ error = [string]$_.Exception.Message } }
    $backup = @{ sent_at = $b.sent_at; checked_at = $b.checked_at; size = $b.size; files = $b.files; error = $b.error; note = $b.note; hash = if ($b.hash) { ([string]$b.hash).Substring(0, 12) } else { $null } }
} elseif (Test-Path -LiteralPath $BackupState) {
    $b = Get-Safe { Get-Content -LiteralPath $BackupState -Raw | ConvertFrom-Json }
    if ($b) { $backup = @{ sent_at = $b.sent_at; checked_at = $b.checked_at; size = $b.size; files = $b.files; error = $b.error; note = $b.note; hash = if ($b.hash) { ([string]$b.hash).Substring(0, 12) } else { $null } } }
}

# ------------------------------------------------------------- report
$lastFile = Join-Path $Here 'last_command.json'
$lastCmd = if (Test-Path -LiteralPath $lastFile) { Get-Safe { Get-Content -LiteralPath $lastFile -Raw | ConvertFrom-Json } } else { $null }
$status = [ordered]@{
    schema         = 1
    key            = if ($cfg) { [string]$cfg.key } else { $null }
    label          = if ($cfg) { [string]$cfg.label } else { $env:COMPUTERNAME }
    type           = if ($cfg) { [string]$cfg.type } else { $null }
    game           = if ($cfg) { [string]$cfg.game } else { $null }
    group          = if ($cfg) { [string]$cfg.group } else { $null }
    hostname       = $env:COMPUTERNAME
    script_version = if ($cfg) { [string]$cfg.script_version } else { $null }
    collectorVersion = $CollectorVersion
    collected_at   = (Get-Date).ToUniversalTime().ToString('o')
    user           = $user
    windows        = $windows
    hardware       = $hardware
    disk           = $diskInfo
    clock          = $clock
    network        = $network
    apps           = $apps
    tasks          = $tasks
    focusrite      = $focusrite
    scarlett       = $scarlett
    startup_log    = $startupLog
    audio          = $audio
    expect         = if ($cfg -and $cfg.expect) { $cfg.expect } else { $null }
    obs            = $obs
    hdmi_config    = $hdmiConfig
    backup         = $backup
    remote         = $remote
    last_command   = $lastCmd
    watchdog       = $watchEvents
    watchdog_failed = @($watchFailed)
    watchdog_paused_until = if ($paused) { [string]$watch.pausedUntil } else { $null }
    warnings       = @($Warnings)
}

if ($Print) {
    function T([string]$en, [string]$es) { if ($Lang -eq 'es') { $es } else { $en } }
    function Show([string]$k, $v, [string]$color = 'Gray') { Write-Host ('  {0,-18} ' -f $k) -NoNewline; Write-Host ([string]$v) -ForegroundColor $color }
    Write-Host ''
    Write-Host '===============================================' -ForegroundColor Cyan
    Write-Host ("  {0} - $($status.label) ($env:COMPUTERNAME)" -f (T 'PC REVIEW' 'REVISION DEL PC')) -ForegroundColor Cyan
    Write-Host '===============================================' -ForegroundColor Cyan
    Show (T 'Type / game' 'Tipo / juego')   "$($status.type) $($status.game)"
    Show (T 'Setup version' 'Version setup') $status.script_version
    Show (T 'Collector version' 'Version colector') $status.collectorVersion
    Show 'Windows'       "$($windows.caption) $($windows.display_version) (build $($windows.build))"
    Show (T 'Booted' 'Encendido')        $(if ($os) { $os.LastBootUpTime } else { '?' })
    Show (T 'Logged on' 'Sesion de')     $(if ($user) { $user } else { T 'nobody' 'nadie' })
    Show (T 'Hardware' 'Equipo')      "$($hardware.manufacturer) $($hardware.model) - S/N $($hardware.serial)"
    $cpuTemperature = $hardware.cpu_package_temperature_c
    Show (T 'CPU temperature' 'Temperatura CPU') $(if ($null -ne $cpuTemperature) {
        '{0:0.0} {1}C' -f $cpuTemperature, [char]0xB0
    } else { T 'Unavailable' 'No disponible' })
    if ($diskInfo) { Show (T 'Disk C:' 'Disco C:') "$($diskInfo.free_gb) GB free of $($diskInfo.total_gb) GB" $(if ($diskInfo.free_gb -lt 10) { 'Yellow' } else { 'Green' }) }
    if ($null -ne $clock.offset_s) {
        $c = if ([Math]::Abs($clock.offset_s) -le 0.5) { 'Green' } elseif ([Math]::Abs($clock.offset_s) -le 2) { 'Yellow' } else { 'Red' }
        Show (T 'Clock offset' 'Desfase reloj') "$($clock.offset_s) s ($($clock.server)), service $($clock.service), $($clock.timezone)" $c
    } else { Show (T 'Clock offset' 'Desfase reloj') 'unknown - no time server answered' 'Red' }
    foreach ($n in $network) {
        $mode = if ($n.dhcp) { 'DHCP' } else { 'static' }
        Show "Net $($n.name)" "$($n.status) $($n.ip) $mode gw $($n.gateway) dns $($n.dns -join ',') mac $($n.mac)" $(if ($n.status -eq 'Up') { 'Green' } else { 'DarkGray' })
    }
    foreach ($a in $apps) {
        $txt = if (-not $a.installed) { T 'NOT installed' 'NO instalada' } elseif ($a.running) { (T 'running  ' 'abierta  ') + $a.version } else { (T 'installed, not running  ' 'instalada, cerrada  ') + $a.version }
        $col = if (-not $a.installed) { 'Red' } elseif ($a.running) { 'Green' } elseif ($a.autostart -and $user) { 'Red' } else { 'Gray' }
        Show "App $($a.name)" $txt $col
    }
    foreach ($t in $tasks) { Show 'Task' "$($t.name): $($t.state), last result $($t.last_result)" $(if ($t.last_result -eq 0 -or $null -eq $t.last_result) { 'Gray' } else { 'Yellow' }) }
    Show 'Focusrite' $(if ($focusrite.Count) { $focusrite -join ', ' } else { T 'not connected' 'no conectada' })
    if ($audio.default_recording) { Show (T 'Microphone' 'Micro') $audio.default_recording }
    if ($audio.default_playback) { Show (T 'Speakers' 'Salida') $audio.default_playback }
    if ($obs) {
        $mi = $obs.mic
        $txt = if ($obs.state -ne 'ok') { "$($obs.state) $($obs.error)" }
            elseif (-not $mi -or -not $mi.exists) { T "no '$($mi.name)' source" "no hay fuente '$($mi.name)'" }
            else { '{0}, {1}, peak {2} dB, filters: {3}' -f $(if ($mi.muted) { T 'MUTED' 'SILENCIADO' } else { 'on' }), $mi.monitor, $mi.peak_db, ((@($mi.filters) | ForEach-Object { $_.name + $(if ($_.enabled) { '' } else { ' (off)' }) }) -join ', ') }
        $col = if ($obs.state -eq 'ok' -and $mi.exists -and -not $mi.muted -and $mi.monitor -ne 'OBS_MONITORING_TYPE_NONE') { 'Green' } else { 'Yellow' }
        Show 'OBS Mic Dealer' $txt $col
    }
    if ($backup) { Show (T 'Config backup' 'Copia config') $(if ($backup.error) { "ERROR: $($backup.error)" } elseif ($backup.sent_at) { "$($backup.sent_at) ($($backup.files) files, $($backup.size) bytes)" } else { T 'not yet' 'todavia no' }) $(if ($backup.error) { 'Yellow' } else { 'Gray' }) }
    if ($remote) { Show 'RustDesk' "service $($remote.rustdesk_service) ($($remote.rustdesk_start)), port $($remote.port) $(if ($remote.listening) { 'listening' } else { 'NOT listening' })" $(if ($remote.listening) { 'Green' } else { 'Yellow' }) }
    foreach ($w in $Warnings) { Write-Host "  [WARN] $w" -ForegroundColor Yellow }
    Write-Host ''
}

if ($NoSend) { return }
$keyFile = Join-Path $Here 'status.key'
if (-not (Test-Path -LiteralPath $keyFile)) {
    if ($Print) { Write-Host '  (not sent: this PC is not registered in the status panel)' -ForegroundColor DarkGray }
    return
}
$log = Join-Path $Here 'status.log'
function Send-Report($key) {
    $json = $status | ConvertTo-Json -Depth 6 -Compress
    $body = [Text.Encoding]::UTF8.GetBytes($json)
    return (Invoke-RestMethod -Uri $PanelUrl -Method Post -Headers @{ 'x-kerma-key' = $key } -Body $body -ContentType 'application/json; charset=utf-8' -TimeoutSec 20 -UseBasicParsing)
}
try {
    $key = (Get-Content -LiteralPath $keyFile -Raw).Trim()
    $resp = Send-Report $key
    if ($Print) { Write-Host '  Sent to the status panel.' -ForegroundColor Green }
    # Ordenes del panel (vuelven en la respuesta). Solo acciones conocidas:
    # el repositorio es publico y nada de aqui ejecuta texto que venga de fuera.
    $done = @()
    foreach ($c in @($resp.commands | Where-Object { $_ })) {
        switch ([string]$c.action) {
            'watch_pause' {
                $w = Get-Safe { Get-Content -LiteralPath $WatchFile -Raw | ConvertFrom-Json }
                if (-not $w) { $w = [pscustomobject]@{ pausedUntil = $null; restarts = @() } }
                $w.pausedUntil = (Get-Date).ToUniversalTime().AddHours(2).ToString('o')
                Get-Safe { $w | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $WatchFile -Encoding UTF8 } | Out-Null
                $status.watchdog_paused_until = $w.pausedUntil
                $done += [ordered]@{ action = 'watch_pause'; id = [string]$c.id; at = (Get-Date).ToUniversalTime().ToString('o'); ok = $true }
            }
            'watch_resume' {
                $w = Get-Safe { Get-Content -LiteralPath $WatchFile -Raw | ConvertFrom-Json }
                if ($w) { $w.pausedUntil = $null; Get-Safe { $w | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $WatchFile -Encoding UTF8 } | Out-Null }
                $status.watchdog_paused_until = $null
                $done += [ordered]@{ action = 'watch_resume'; id = [string]$c.id; at = (Get-Date).ToUniversalTime().ToString('o'); ok = $true }
            }
            'scarlett_reset' {
                $r = [ordered]@{ action = 'scarlett_reset'; id = [string]$c.id; at = (Get-Date).ToUniversalTime().ToString('o'); ok = $false; msg = 'este PC no tiene el reinicio de la Scarlett (pasa el setup)' }
                if (Get-Command Invoke-KsScarlettReset -ErrorAction SilentlyContinue) {
                    $x = Invoke-KsScarlettReset 'panel' ([string]$c.at)
                    $r.ok = [bool]($x.ok -or $x.skipped); $r.msg = [string]$x.msg
                }
                $done += $r
                try { $status.scarlett = Get-KsScarlettInfo } catch { }
            }
            'timesync' {
                $r = Invoke-TimeFix 'panel'
                $r.id = [string]$c.id
                $done += $r
                $m = Measure-Clock
                if ($m) { $status.clock.offset_s = $m.Offset; $status.clock.server = $m.Server }
            }
        }
    }
    if ($done.Count) {
        # last_command es la ultima sincronizacion del reloj (lo que ensena el panel)
        $sync = @($done | Where-Object { $_.action -eq 'timesync' })
        if ($sync.Count) { $status.last_command = $sync[-1] }
        $status.collected_at = (Get-Date).ToUniversalTime().ToString('o')
        $state = Join-Path $Here 'last_command.json'
        if ($sync.Count) { try { $sync[-1] | ConvertTo-Json -Compress | Set-Content -LiteralPath $state -Encoding UTF8 } catch { } }
        $resp = Send-Report $key
    }
} catch {
    Add-Content -LiteralPath $log -Value ('{0}  send failed: {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $_.Exception.Message)
    try {
        $lines = @(Get-Content -LiteralPath $log)
        if ($lines.Count -gt 300) { $lines | Select-Object -Last 200 | Set-Content -LiteralPath $log }
    } catch { }
    if ($Print) { Write-Host "  Could not send to the status panel: $($_.Exception.Message)" -ForegroundColor Yellow }
    exit 1
}
