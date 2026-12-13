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
#  Exit 0 applied/already applied, 2 pending, 1 failed. See streamdeck-apply.log.
# =====================================================================
[CmdletBinding()]
param([Parameter(Mandatory)][string]$OperatorSid)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$data      = Join-Path $env:ProgramData 'Kerma'
$dir       = Join-Path $data 'streamdeck'
$layoutFile = Join-Path $dir 'layout.json'
$localDir  = Join-Path $env:LOCALAPPDATA 'Kerma'
$log       = Join-Path $localDir 'streamdeck-apply.log'
$sdExe     = 'C:\Program Files\Elgato\StreamDeck\StreamDeck.exe'
$profilesRoot = Join-Path $env:APPDATA 'Elgato\StreamDeck\ProfilesV3'
$script:profileValidated = $false
$script:request = $null
$script:sessionId = (Get-Process -Id $PID).SessionId
$script:writeRights = [Security.AccessControl.FileSystemRights]::WriteData -bor [Security.AccessControl.FileSystemRights]::AppendData -bor [Security.AccessControl.FileSystemRights]::WriteAttributes -bor [Security.AccessControl.FileSystemRights]::WriteExtendedAttributes -bor [Security.AccessControl.FileSystemRights]::CreateFiles -bor [Security.AccessControl.FileSystemRights]::CreateDirectories -bor [Security.AccessControl.FileSystemRights]::Delete -bor [Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles -bor [Security.AccessControl.FileSystemRights]::ChangePermissions -bor [Security.AccessControl.FileSystemRights]::TakeOwnership
$script:trustedSids = @('S-1-5-18', 'S-1-5-32-544')
try { $script:trustedSids += @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | ForEach-Object { $_.SID.Value }) } catch { }

function Read-Utf8([string]$path) { return [IO.File]::ReadAllText($path, (New-Object Text.UTF8Encoding $false)) }
function Write-ApplyLog([string]$message) {
    if (-not $script:profileValidated) { return }
    try {
        if (Test-Path -LiteralPath $localDir) { Assert-RealPath $localDir }
        if (Test-Path -LiteralPath $log) { Assert-RealPath $log }
        if (-not (Test-Path -LiteralPath $localDir)) { New-Item -ItemType Directory -Path $localDir -Force | Out-Null }
        Add-Content -LiteralPath $log -Value ('{0:u} {1}' -f (Get-Date), $message) -Encoding UTF8
    } catch { }
}

# Mismas reglas que el updater SYSTEM: sin reparse points, dueno de confianza y sin escritura para grupos sin confianza.
function Assert-TrustedPath([string]$path, [bool]$directory, [switch]$AllowWindowsInstaller) {
    $owners = $script:trustedSids
    if ($AllowWindowsInstaller) { $owners += 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464' }
    $item = Get-Item -LiteralPath $path -Force
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or ($directory -and -not $item.PSIsContainer) -or (-not $directory -and $item.PSIsContainer)) { throw ('Unsafe path: ' + $path) }
    try {
        $acl = Get-Acl -LiteralPath $path -ErrorAction Stop
        $sidType = [Security.Principal.SecurityIdentifier]
        $owner = $acl.GetOwner($sidType).Value
        $rules = $acl.GetAccessRules($true, $true, $sidType)
    } catch {
        throw ('Could not verify permissions on {0}: {1}' -f $path, $_.Exception.Message)
    }
    if ($owners -notcontains $owner) { throw ('Untrusted owner on {0}: {1}' -f $path, $owner) }
    foreach ($rule in $rules) {
        if ($rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow -or
            ($rule.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) -or
            -not ([Security.AccessControl.FileSystemRights]$rule.FileSystemRights -band $script:writeRights)) { continue }
        $sid = $rule.IdentityReference.Value
        if ($owners -notcontains $sid) { throw ('Untrusted write permission on {0}: {1}' -f $path, $sid) }
    }
}

# Reject redirects in each path segment and in the profile's registry-derived location.
function Assert-RealPath([string]$path) {
    for ($part = $path; $part; $part = Split-Path -Path $part -Parent) {
        $item = Get-Item -LiteralPath $part -Force -ErrorAction Stop
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw ('Redirected path: ' + $part) }
    }
}
function Assert-OperatorSession {
    $operator = (Get-LocalUser -Name 'kg-tbl-sbx-01' -ErrorAction Stop).SID.Value
    $current = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    if ($env:COMPUTERNAME -ne 'KG-TBL-SBX-01' -or $OperatorSid -ne $operator -or $current -ne $operator -or $script:sessionId -le 0) {
        throw 'Stream Deck task must run in the Sandbox operator session.'
    }
    $registry = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\' + $operator
    $profile = [Environment]::ExpandEnvironmentVariables([string](Get-ItemProperty -LiteralPath $registry).ProfileImagePath)
    if ($env:LOCALAPPDATA -ine (Join-Path $profile 'AppData\Local') -or $env:APPDATA -ine (Join-Path $profile 'AppData\Roaming')) {
        throw 'Redirected operator AppData is unsupported.'
    }
    Assert-RealPath $env:LOCALAPPDATA
    Assert-RealPath $env:APPDATA
    if (Test-Path -LiteralPath $localDir) { Assert-RealPath $localDir }
    $script:profileValidated = $true
}
function Get-VerifiedSessionProcess([string]$name, [string]$expectedPath) {
    foreach ($process in @(Get-Process -Name $name -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $script:sessionId })) {
        if ($process.HasExited) { continue }
        if ([string]$process.Path -ine $expectedPath) { throw ('Unexpected process image for ' + $name) }
        $instance = Get-CimInstance Win32_Process -Filter ('ProcessId = ' + $process.Id)
        if (-not $instance) { continue }
        $owner = Invoke-CimMethod -InputObject $instance -MethodName GetOwnerSid
        if ($instance.ExecutablePath -ine $expectedPath -or $instance.SessionId -ne $script:sessionId -or
            $owner.ReturnValue -ne 0 -or $owner.Sid -ne $OperatorSid) { throw ('Unverified process identity for ' + $name) }
        $process
    }
}
# Vuelve a comprobar el contenido aunque el updater ya lo valido (defensa en profundidad)
function Read-Layout([string]$LayoutText) {
    $layout = ConvertFrom-Json $LayoutText
    if ([string]$layout.profile -cne 'Sandbox') { throw 'Layout profile is not Sandbox.' }
    $moves = @($layout.moves)
    if ($moves.Count -lt 1 -or $moves.Count -gt 15) { throw 'Layout has an unsupported number of moves.' }
    $froms = @(); $tos = @()
    foreach ($m in $moves) {
        if ([string]$m.from -notmatch '^[0-4],[0-2]\z' -or [string]$m.to -notmatch '^[0-4],[0-2]\z' -or [string]$m.from -ceq [string]$m.to) { throw 'Layout has an invalid position.' }
        if ($m.PSObject.Properties['actionId'] -and [string]$m.actionId -notmatch '^[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}\z') { throw 'Invalid actionId.' }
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
    Assert-RealPath $profilesRoot
    foreach ($d in @(Get-ChildItem -LiteralPath $profilesRoot -Directory -Filter '*.sdProfile')) {
        if ($d.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw ('Redirected Stream Deck profile: ' + $d.FullName) }
        $m = Join-Path $d.FullName 'manifest.json'
        if (-not (Test-Path -LiteralPath $m -PathType Leaf)) { continue }
        Assert-RealPath $m
        if ([string](Read-Utf8 $m | ConvertFrom-Json).Name -ceq 'Sandbox') { $found += $d.FullName }
    }
    return $found
}

function Get-PageManifestPath([string]$profileDir) {
    $root = Read-Utf8 (Join-Path $profileDir 'manifest.json') | ConvertFrom-Json
    # The Sandbox package declares one top-level menu page. Pages.Current is
    # mutable while the operator navigates, and may point inside the SIGN folder.
    $pages = @($root.Pages.Pages | Where-Object { $_ })
    if ($pages.Count -ne 1 -or [string]$pages[0] -notmatch '^[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\z') {
        throw 'Sandbox must declare exactly one unambiguous menu page.'
    }
    $page = Join-Path $profileDir ('Profiles\' + $pages[0] + '\manifest.json')
    Assert-RealPath $page
    return $page
}

# La Dealer App debe quedar maximizada y con el foco sobre todas las ventanas (al reabrir Stream Deck lo roba)
function Set-DealerAppForeground {
    $dealerExe = Join-Path $env:LOCALAPPDATA 'Dealer Control\dealer-control.exe'
    if (-not (Test-Path -LiteralPath $dealerExe -PathType Leaf)) { return }
    Assert-RealPath $dealerExe
    $deadline = (Get-Date).AddSeconds(45)
    while ((Get-Date) -lt $deadline -and -not (Get-VerifiedSessionProcess 'StreamDeck' $sdExe | Where-Object { $_.MainWindowHandle -ne 0 })) { Start-Sleep -Seconds 1 }
    Start-Sleep -Seconds 4
    $dealer = Get-VerifiedSessionProcess 'dealer-control' $dealerExe | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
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
        foreach ($sd in @(Get-VerifiedSessionProcess 'StreamDeck' $sdExe | Where-Object { $_.MainWindowHandle -ne 0 })) { [void][K.W]::ShowWindow($sd.MainWindowHandle, 6) }
        Start-Sleep -Milliseconds 500
        $dealer = Get-VerifiedSessionProcess 'dealer-control' $dealerExe | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
        if ($dealer) {
            $h = $dealer.MainWindowHandle
            $fp = [uint32]0
            $ft = [K.W]::GetWindowThreadProcessId([K.W]::GetForegroundWindow(), [ref]$fp)
            $me = [K.W]::GetCurrentThreadId()
            $at = ($ft -ne 0 -and $ft -ne $me) -and [K.W]::AttachThreadInput($me, $ft, $true)
            [void][K.W]::ShowWindow($h, 3)
            [void][K.W]::SetWindowPos($h, [IntPtr](-1), 0, 0, 0, 0, 0x0003)   # HWND_TOPMOST: se queda por encima de todo (la app no tiene dialogos)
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

function Read-ApplyRequest([string]$directory) {
    $requestFile = Join-Path $directory 'apply-request.json'
    if (-not (Test-Path -LiteralPath $requestFile -PathType Leaf)) { return }
    Assert-TrustedPath $requestFile $false
    $request = Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
    if ($request.version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+$' -or $request.sha256 -notmatch '^[A-Fa-f0-9]{64}$' -or
        $request.token -notmatch '^[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}\z') {
        throw 'Invalid operator apply request.'
    }
    return $request
}
function Write-ApplyReceipt([string]$directory, [int]$code) {
    if (-not $script:request) { return }
    $receipt = Join-Path $directory 'apply-result.json'
    $item = Get-Item -LiteralPath $receipt -Force
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Invalid operator receipt path.' }
    $phase = if ($code -eq 0) { 'applied' } elseif ($code -eq 2) { 'pending' } else { 'failed' }
    $json = [ordered]@{ version = $script:request.version; sha256 = $script:request.sha256; token = $script:request.token; phase = $phase } |
        ConvertTo-Json -Compress
    [IO.File]::WriteAllText($receipt, $json, [Text.Encoding]::ASCII)
}
function Get-ActionIdentity($action) {
    $id = [string]$action.ActionID
    if ($id -notmatch '^[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}\z') { throw 'The Stream Deck action has no valid ActionID.' }
    return $id
}
function Invoke-LayoutSync {
    Assert-OperatorSession
    Assert-TrustedPath $data $true
    $pcFile = Join-Path $data 'pc.json'
    Assert-TrustedPath $pcFile $false
    $pc = Read-Utf8 $pcFile | ConvertFrom-Json
    if ($pc.key -cne 'SBX01' -or $pc.game -cne 'sandbox' -or $pc.profile -cne 'Table') { throw 'Sandbox identity is invalid.' }
    Assert-TrustedPath $dir $true
    $script:request = Read-ApplyRequest $dir
    if (-not $script:request -or -not (Test-Path -LiteralPath $layoutFile -PathType Leaf)) { return 2 }
    Assert-TrustedPath $layoutFile $false
    $layoutText = Read-Utf8 $layoutFile
    $moves = @(Read-Layout $layoutText)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $layoutHash = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($layoutText)))).Replace('-', '') }
    finally { $sha.Dispose() }
    if ($layoutHash -ne $script:request.sha256) { return 2 }

    $profiles = @(Get-SandboxProfileDirs)
    if (-not $profiles.Count) {
        Write-ApplyLog 'Sandbox Stream Deck profile not found yet; the next run retries.'
        return 2
    }

    $journal = Join-Path $localDir ('streamdeck-' + $layoutHash + '.json')
    $known = @()
    if (Test-Path -LiteralPath $journal -PathType Leaf) {
        Assert-RealPath $journal
        $known = @((Read-Utf8 $journal | ConvertFrom-Json).moves)
    }
    $plan = @()
    $identities = @()
    foreach ($profileDir in $profiles) {
        $pageFile = Get-PageManifestPath $profileDir
        $page = Read-Utf8 $pageFile | ConvertFrom-Json
        $controller = @($page.Controllers)[0]
        if ($null -eq $controller -or $null -eq $controller.Actions) { throw 'The profile page has no actions.' }
        $todo = @()
        foreach ($move in $moves) {
            $from = $controller.Actions.PSObject.Properties.Item([string]$move.from)
            $to = $controller.Actions.PSObject.Properties.Item([string]$move.to)
            if ([bool]$from -eq [bool]$to) { throw ('Expected one action at {0} or {1}.' -f $move.from, $move.to) }

            $prior = @($known | Where-Object { $_.page -eq $pageFile -and $_.from -ceq $move.from -and $_.to -ceq $move.to })
            if ($prior.Count -gt 1) { throw 'Stream Deck journal contains a duplicated move.' }
            $expected = if ($move.actionId) { [string]$move.actionId } elseif ($prior.Count) { [string]$prior[0].actionId }
            $actual = if ($from) { Get-ActionIdentity $from.Value } else { Get-ActionIdentity $to.Value }
            if ($expected -and $actual -ine $expected) { throw ('ActionID mismatch for {0} -> {1}.' -f $move.from, $move.to) }
            if ($to -and -not $expected) { throw ('Cannot verify the existing destination at {0}; sign the move with its actionId.' -f $move.to) }
            $identities += [ordered]@{ page = $pageFile; from = [string]$move.from; to = [string]$move.to; actionId = $actual }
            if ($from) { $todo += [pscustomobject]@{ From = [string]$move.from; To = [string]$move.to; ActionId = $actual } }
        }
        if ($todo.Count) { $plan += [pscustomobject]@{ Profile = $profileDir; PageFile = $pageFile; Moves = $todo } }
    }
    if (-not $plan.Count) {
        Write-ApplyLog 'Stream Deck destination actions already verified.'
        return 0
    }

    Assert-RealPath $sdExe
    for ($path = $sdExe; $path -and (Split-Path -Path $path -Parent); $path = Split-Path -Path $path -Parent) {
        Assert-TrustedPath $path ($path -ne $sdExe) -AllowWindowsInstaller
    }
    $running = @(Get-VerifiedSessionProcess 'StreamDeck' $sdExe)
    $wasRunning = [bool]$running.Count
    $utf8 = New-Object Text.UTF8Encoding $false
    New-Item -ItemType Directory -Path $localDir -Force | Out-Null
    $journalTemp = Join-Path $localDir ([guid]::NewGuid().ToString() + '.tmp')
    try {
        [IO.File]::WriteAllText($journalTemp, (ConvertTo-Json @{ moves = $identities } -Depth 6 -Compress), $utf8)
        if (Test-Path -LiteralPath $journal) { [IO.File]::Replace($journalTemp, $journal, [NullString]::Value) }
        else { [IO.File]::Move($journalTemp, $journal) }
    } finally {
        Remove-Item -LiteralPath $journalTemp -Force -ErrorAction SilentlyContinue
    }

    $backupRoot = Join-Path $localDir 'streamdeck-backup'
    if (Test-Path -LiteralPath $backupRoot) { Assert-RealPath $backupRoot }
    $backup = Join-Path $backupRoot ((Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString())
    New-Item -ItemType Directory -Path $backup -Force | Out-Null
    $count = 0
    $edited = @()
    try {
        if ($wasRunning) {
            $running | Stop-Process -Force -ErrorAction Stop
            for ($i = 0; $i -lt 15 -and @(Get-VerifiedSessionProcess 'StreamDeck' $sdExe).Count; $i++) { Start-Sleep -Seconds 1 }
            if (@(Get-VerifiedSessionProcess 'StreamDeck' $sdExe).Count) { throw 'The Stream Deck app did not close; no profile was changed.' }
        }
        foreach ($item in $plan) {
            Assert-RealPath $item.PageFile
            $page = Read-Utf8 $item.PageFile | ConvertFrom-Json
            $controller = @($page.Controllers)[0]
            foreach ($move in $item.Moves) {
                $from = $controller.Actions.PSObject.Properties.Item($move.From)
                $to = $controller.Actions.PSObject.Properties.Item($move.To)
                if (-not $from -or $to -or (Get-ActionIdentity $from.Value) -ine $move.ActionId) {
                    throw 'The Stream Deck page changed while preparing the move.'
                }
                $action = $from.Value
                $controller.Actions.PSObject.Properties.Remove($move.From)
                $controller.Actions | Add-Member -NotePropertyName $move.To -NotePropertyValue $action
                $count++
            }
            $tmpFile = Join-Path (Split-Path -Parent $item.PageFile) ([guid]::NewGuid().ToString() + '.tmp')
            $profileBackup = Join-Path $backup (Split-Path -Leaf $item.Profile)
            New-Item -ItemType Directory -Path $profileBackup -Force | Out-Null
            $pageId = Split-Path -Leaf (Split-Path -Parent $item.PageFile)
            $saved = Join-Path $profileBackup ($pageId + '.json')
            try {
                [IO.File]::WriteAllText($tmpFile, (ConvertTo-Json -InputObject $page -Depth 100 -Compress), $utf8)
                [IO.File]::Replace($tmpFile, $item.PageFile, $saved)
                $edited += [pscustomobject]@{ PageFile = $item.PageFile; Backup = $saved }
            } finally {
                Remove-Item -LiteralPath $tmpFile -Force -ErrorAction SilentlyContinue
            }
        }
        Write-ApplyLog ('Stream Deck layout applied: {0} move(s); backup in {1}' -f $count, $backup)
    } catch {
        foreach ($item in $edited) {
            $restore = Join-Path (Split-Path -Parent $item.PageFile) ([guid]::NewGuid().ToString() + '.tmp')
            try {
                Assert-RealPath $item.PageFile
                Assert-RealPath $item.Backup
                Copy-Item -LiteralPath $item.Backup -Destination $restore
                [IO.File]::Replace($restore, $item.PageFile, [NullString]::Value)
            } catch {
                Write-ApplyLog ('Restore failed for {0}: {1}' -f $item.PageFile, $_.Exception.Message)
            } finally {
                Remove-Item -LiteralPath $restore -Force -ErrorAction SilentlyContinue
            }
        }
        throw
    } finally {
        if ($wasRunning -and -not @(Get-VerifiedSessionProcess 'StreamDeck' $sdExe).Count) {
            Assert-RealPath $sdExe
            Start-Process -FilePath $sdExe -WorkingDirectory (Split-Path -Parent $sdExe)
            try { Set-DealerAppForeground } catch { Write-ApplyLog ('Dealer App focus: ' + $_.Exception.Message) }
        }
    }
    return 0
}

try {
    $code = Invoke-LayoutSync
    Write-ApplyReceipt $dir $code
    exit $code
} catch {
    Write-ApplyLog ('Stream Deck layout not applied: ' + $_.Exception.Message)
    try { Write-ApplyReceipt $dir 1 } catch { }
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
