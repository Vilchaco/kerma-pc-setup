# =====================================================================
#  Apply-SandboxStreamDeck.ps1 - mueve botones del perfil "Sandbox" del Stream Deck
#  en la sesion del usuario. Lo registra Register-SandboxComponentUpdater.ps1 como
#  tarea de usuario. El updater SYSTEM deja el cambio ya verificado en
#  C:\ProgramData\Kerma\streamdeck\layout.json:
#     {"version":"X.Y.Z","profile":"Sandbox","moves":[{"from":"0,1","to":"0,0"}, ...]}
#  Cada movimiento cambia la posicion (columna,fila) de un boton; no toca su accion
#  ni su imagen. Es idempotente: si ya esta movido o no hay nada que mover, no hace nada
#  (y no cierra la app). Si hay que cambiar algo: copia de seguridad del perfil, cierra
#  la app de Stream Deck, edita, y la vuelve a abrir si estaba abierta.
#  Log: %LOCALAPPDATA%\Kerma\streamdeck-apply.log. Nunca falla ruidosamente (exit 0).
# =====================================================================
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$data      = Join-Path $env:ProgramData 'Kerma'
$dir       = Join-Path $data 'streamdeck'
$layoutFile = Join-Path $dir 'layout.json'
$localDir  = Join-Path $env:LOCALAPPDATA 'Kerma'
$log       = Join-Path $localDir 'streamdeck-apply.log'
$sdExe     = 'C:\Program Files\Elgato\StreamDeck\StreamDeck.exe'
$profilesRoot = Join-Path $env:APPDATA 'Elgato\StreamDeck\ProfilesV3'
$script:writeRights = [Security.AccessControl.FileSystemRights]::WriteData -bor [Security.AccessControl.FileSystemRights]::AppendData -bor [Security.AccessControl.FileSystemRights]::WriteAttributes -bor [Security.AccessControl.FileSystemRights]::WriteExtendedAttributes -bor [Security.AccessControl.FileSystemRights]::CreateFiles -bor [Security.AccessControl.FileSystemRights]::CreateDirectories -bor [Security.AccessControl.FileSystemRights]::Delete -bor [Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles -bor [Security.AccessControl.FileSystemRights]::ChangePermissions -bor [Security.AccessControl.FileSystemRights]::TakeOwnership
$script:trustedSids = @('S-1-5-18', 'S-1-5-32-544')
try { $script:trustedSids += @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | ForEach-Object { $_.SID.Value }) } catch { }

function Read-Utf8([string]$path) { return [IO.File]::ReadAllText($path, (New-Object Text.UTF8Encoding $false)) }
function Write-ApplyLog([string]$message) {
    try {
        if (-not (Test-Path -LiteralPath $localDir)) { New-Item -ItemType Directory -Path $localDir -Force | Out-Null }
        Add-Content -LiteralPath $log -Value ('{0:u} {1}' -f (Get-Date), $message) -Encoding UTF8
    } catch { }
}

# Mismas reglas que el updater SYSTEM: sin reparse points, dueno de confianza y sin escritura para grupos sin confianza.
function Assert-TrustedPath([string]$path, [bool]$directory) {
    $item = Get-Item -LiteralPath $path -Force
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or ($directory -and -not $item.PSIsContainer) -or (-not $directory -and $item.PSIsContainer)) { throw ('Unsafe path: ' + $path) }
    $acl = Get-Acl -LiteralPath $path
    $owner = (New-Object Security.Principal.NTAccount($acl.Owner)).Translate([Security.Principal.SecurityIdentifier]).Value
    if ($script:trustedSids -notcontains $owner) { throw ('Untrusted owner on: ' + $path) }
    foreach ($rule in $acl.Access) {
        if ($rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow) { continue }
        $sid = $rule.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value
        if ($script:trustedSids -notcontains $sid -and ([Security.AccessControl.FileSystemRights]$rule.FileSystemRights -band $script:writeRights)) { throw ('Untrusted write permission on: ' + $path) }
    }
}

# Vuelve a comprobar el contenido aunque el updater ya lo valido (defensa en profundidad)
function Read-Layout {
    $layout = Read-Utf8 $layoutFile | ConvertFrom-Json
    if ([string]$layout.profile -cne 'Sandbox') { throw 'Layout profile is not Sandbox.' }
    $moves = @($layout.moves)
    if ($moves.Count -lt 1 -or $moves.Count -gt 15) { throw 'Layout has an unsupported number of moves.' }
    $froms = @(); $tos = @()
    foreach ($m in $moves) {
        if ([string]$m.from -notmatch '^[0-4],[0-2]\z' -or [string]$m.to -notmatch '^[0-4],[0-2]\z' -or [string]$m.from -ceq [string]$m.to) { throw 'Layout has an invalid position.' }
        $froms += [string]$m.from; $tos += [string]$m.to
    }
    if (@($froms | Select-Object -Unique).Count -ne $froms.Count -or @($tos | Select-Object -Unique).Count -ne $tos.Count) { throw 'Layout has repeated positions.' }
    foreach ($t in $tos) { if ($froms -contains $t) { throw 'Layout chains moves.' } }
    return $moves
}

# Carpetas <UUID>.sdProfile de primer nivel que se llaman "Sandbox"
function Get-SandboxProfileDirs {
    $found = @()
    if (-not (Test-Path -LiteralPath $profilesRoot)) { return $found }
    foreach ($d in @(Get-ChildItem -LiteralPath $profilesRoot -Directory -Filter '*.sdProfile' -ErrorAction SilentlyContinue)) {
        $m = Join-Path $d.FullName 'manifest.json'
        if (-not (Test-Path -LiteralPath $m -PathType Leaf)) { continue }
        try { if ([string](Read-Utf8 $m | ConvertFrom-Json).Name -ceq 'Sandbox') { $found += $d.FullName } } catch { }
    }
    return $found
}

function Get-PageManifestPath([string]$profileDir) {
    $root = Read-Utf8 (Join-Path $profileDir 'manifest.json') | ConvertFrom-Json
    $current = ([string]$root.Pages.Current).ToUpper()
    if ($current -notmatch '^[0-9A-F-]{36}\z') { throw 'Unexpected current page id.' }
    $page = Join-Path $profileDir ('Profiles\' + $current + '\manifest.json')
    if (-not (Test-Path -LiteralPath $page -PathType Leaf)) { throw 'Current page manifest not found.' }
    return $page
}

# La Dealer App debe quedar maximizada y con el foco sobre todas las ventanas (al reabrir Stream Deck lo roba)
function Set-DealerAppForeground {
    $deadline = (Get-Date).AddSeconds(45)
    while ((Get-Date) -lt $deadline -and -not (Get-Process -Name 'StreamDeck' -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 })) { Start-Sleep -Seconds 1 }
    Start-Sleep -Seconds 4
    $dealer = Get-Process -Name 'dealer-control' -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
    if (-not $dealer) { Write-ApplyLog 'Dealer App is not running; focus not restored.'; return }
    Add-Type -Namespace K -Name W -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int c);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(System.IntPtr h);
[DllImport("user32.dll")] public static extern bool SetWindowPos(System.IntPtr h, System.IntPtr a, int x, int y, int cx, int cy, uint f);
[DllImport("user32.dll")] public static extern bool BringWindowToTop(System.IntPtr h);
[DllImport("user32.dll")] public static extern System.IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr h, out uint p);
[DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool x);
[DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
[DllImport("user32.dll")] public static extern void keybd_event(byte v, byte s, uint f, System.UIntPtr e);
'@
    $focused = $false
    for ($try = 1; $try -le 8; $try++) {
        # la ventana de Stream Deck (se muestra sola unos segundos despues de abrirse) se minimiza; la app sigue en marcha
        foreach ($sd in @(Get-Process -Name 'StreamDeck' -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 })) { [void][K.W]::ShowWindow($sd.MainWindowHandle, 6) }
        # consolas abiertas (PowerShell, cmd, Terminal) no deben quedar sobre la Dealer App: se minimizan, no se cierran
        foreach ($con in @(Get-Process -Name 'powershell','pwsh','cmd','WindowsTerminal' -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 })) { [void][K.W]::ShowWindow($con.MainWindowHandle, 6) }
        Start-Sleep -Milliseconds 500
        $dealer = Get-Process -Name 'dealer-control' -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
        if ($dealer) {
            $h = $dealer.MainWindowHandle
            $fp = [uint32]0
            $ft = [K.W]::GetWindowThreadProcessId([K.W]::GetForegroundWindow(), [ref]$fp)
            $me = [K.W]::GetCurrentThreadId()
            $at = ($ft -ne 0 -and $ft -ne $me) -and [K.W]::AttachThreadInput($me, $ft, $true)
            [void][K.W]::ShowWindow($h, 3)
            [void][K.W]::SetWindowPos($h, [IntPtr](-1), 0, 0, 0, 0, 0x0003)
            [void][K.W]::SetWindowPos($h, [IntPtr](-2), 0, 0, 0, 0, 0x0003)
            [void][K.W]::BringWindowToTop($h); [void][K.W]::SetForegroundWindow($h)
            if ($at) { [void][K.W]::AttachThreadInput($me, $ft, $false) }
            Start-Sleep -Milliseconds 300
            if ([K.W]::GetForegroundWindow() -ne $h) { [K.W]::keybd_event(0x12, 0, 0, [System.UIntPtr]::Zero); [void][K.W]::SetForegroundWindow($h); [K.W]::keybd_event(0x12, 0, 2, [System.UIntPtr]::Zero) }
            $focused = ([K.W]::GetForegroundWindow() -eq $h)
        }
        if ($try -lt 8) { Start-Sleep -Seconds 6 }
    }
    $other = ''
    if (-not $focused) {
        try {
            $fpid = [uint32]0
            [void][K.W]::GetWindowThreadProcessId([K.W]::GetForegroundWindow(), [ref]$fpid)
            $fproc = Get-Process -Id $fpid -ErrorAction Stop
            $other = ' (foreground: ' + $fproc.ProcessName + ' - ' + $fproc.MainWindowTitle + ')'
        } catch { }
    }
    $now = if ($focused) { 'focused' } else { 'could not be focused' + $other }
    Write-ApplyLog ('Dealer App ' + $now + ' after Stream Deck restart.')
}

function Invoke-LayoutSync {
    $pcFile = Join-Path $data 'pc.json'
    if (-not (Test-Path -LiteralPath $pcFile -PathType Leaf)) { return }
    if ([string](Read-Utf8 $pcFile | ConvertFrom-Json).key -cne 'SBX01') { return }
    if (-not (Test-Path -LiteralPath $layoutFile -PathType Leaf)) { return }   # el updater todavia no dejo el cambio
    Assert-TrustedPath $dir $true
    Assert-TrustedPath $layoutFile $false
    $moves = Read-Layout
    $profiles = @(Get-SandboxProfileDirs)
    if (-not $profiles.Count) { Write-ApplyLog 'Sandbox Stream Deck profile not found yet; the next run retries.'; return }

    # 1) que hay que cambiar en cada perfil (sin tocar nada todavia)
    $plan = @()
    foreach ($p in $profiles) {
        $pageFile = Get-PageManifestPath $p
        $page = Read-Utf8 $pageFile | ConvertFrom-Json
        $ctl = @($page.Controllers)[0]
        if ($null -eq $ctl -or $null -eq $ctl.Actions) { throw 'The profile page has no actions.' }
        $names = @($ctl.Actions.PSObject.Properties | ForEach-Object { $_.Name })
        $todo = @()
        foreach ($m in $moves) {
            $hasFrom = $names -contains [string]$m.from
            $hasTo = $names -contains [string]$m.to
            if ($hasFrom -and -not $hasTo) { $todo += $m }
            elseif ($hasFrom -and $hasTo) { throw ('Destination {0} is occupied; nothing was changed.' -f $m.to) }
            # sin origen: ya movido (o nunca existio): nada que hacer
        }
        if ($todo.Count) { $plan += [pscustomobject]@{ Profile = $p; PageFile = $pageFile; Moves = $todo } }
    }
    if (-not $plan.Count) { return }

    # 2) copia de seguridad, cerrar la app, editar, volver a abrirla
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backup = Join-Path $localDir ('streamdeck-backup\' + $stamp)
    New-Item -ItemType Directory -Path $backup -Force | Out-Null
    foreach ($item in $plan) { Copy-Item -LiteralPath $item.Profile -Destination $backup -Recurse -Force }
    $running = @(Get-Process -Name 'StreamDeck' -ErrorAction SilentlyContinue)
    $wasRunning = [bool]$running.Count
    $exePath = $sdExe
    foreach ($proc in $running) { try { if ($proc.Path) { $exePath = [string]$proc.Path; break } } catch { } }
    $utf8 = New-Object Text.UTF8Encoding $false
    $count = 0
    try {
        if ($wasRunning) {
            $elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
            Write-ApplyLog ('Closing Stream Deck: user {0}, elevated {1}, pid(s) {2}' -f [Environment]::UserName, $elevated, (($running | ForEach-Object { $_.Id }) -join ','))
            try { $running | Stop-Process -Force -ErrorAction Stop } catch { Write-ApplyLog ('Stop-Process: ' + $_.Exception.Message) }
            if (Get-Process -Name 'StreamDeck' -ErrorAction SilentlyContinue) {
                foreach ($proc in $running) { try { $null = & (Join-Path $env:SystemRoot 'System32\taskkill.exe') /F /T /PID $proc.Id 2>&1 } catch { } }
            }
            for ($i = 0; $i -lt 15 -and (Get-Process -Name 'StreamDeck' -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Seconds 1 }
            if (Get-Process -Name 'StreamDeck' -ErrorAction SilentlyContinue) { throw 'The Stream Deck app did not close; nothing was changed.' }
            Start-Sleep -Seconds 2
        }
        foreach ($item in $plan) {
            $page = Read-Utf8 $item.PageFile | ConvertFrom-Json
            $ctl = @($page.Controllers)[0]
            foreach ($m in $item.Moves) {
                $action = $ctl.Actions.($m.from)
                $ctl.Actions.PSObject.Properties.Remove([string]$m.from)
                $ctl.Actions | Add-Member -NotePropertyName ([string]$m.to) -NotePropertyValue $action -Force
                $count++
            }
            $tmpFile = $item.PageFile + '.kerma-tmp'
            [IO.File]::WriteAllText($tmpFile, (ConvertTo-Json -InputObject $page -Depth 30 -Compress), $utf8)
            $oldFile = $item.PageFile + '.kerma-old'
            [IO.File]::Replace($tmpFile, $item.PageFile, $oldFile)
            Remove-Item -LiteralPath $oldFile -Force -ErrorAction SilentlyContinue
        }
        Write-ApplyLog ('Stream Deck layout applied: {0} move(s); backup in {1}' -f $count, $backup)
    } catch {
        # algo fallo a medias: solo se vuelve a poner cada pagina modificada, desde la copia (sin borrar el perfil)
        foreach ($item in $plan) {
            try {
                $relative = $item.PageFile.Substring($item.Profile.Length).TrimStart('\')
                $saved = Join-Path (Join-Path $backup (Split-Path -Path $item.Profile -Leaf)) $relative
                Copy-Item -LiteralPath $saved -Destination $item.PageFile -Force -ErrorAction Stop
            } catch { Write-ApplyLog ('Restore failed for {0}: {1}' -f $item.PageFile, $_.Exception.Message) }
            Remove-Item -LiteralPath ($item.PageFile + '.kerma-tmp') -Force -ErrorAction SilentlyContinue
        }
        throw
    } finally {
        if ($wasRunning -and (Test-Path -LiteralPath $exePath)) { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $exePath + '"') }
        if ($wasRunning) { try { Set-DealerAppForeground } catch { Write-ApplyLog ('Dealer App focus: ' + $_.Exception.Message) } }
    }
}

try {
    Invoke-LayoutSync
} catch {
    Write-ApplyLog ('Stream Deck layout not applied: ' + $_.Exception.Message)
}
exit 0
