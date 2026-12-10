# =====================================================================
#  CONFIGURACION DE PROGRAMAS desde assets\: HDMI Mirror, OBS (escenas,
#  perfil, tema Kerma), plugins VST3 y perfil de Stream Deck del juego
# =====================================================================

# Pone [Appearance] Theme=<id> en el user.ini de OBS (OBS 31+ guarda ahi
# el tema), sin tocar ninguna otra linea. Devuelve $true si lo puso.
function Set-ObsTheme([string]$obsDir, [string]$themeId) {
    $userIni   = Join-Path $obsDir 'user.ini'
    $globalIni = Join-Path $obsDir 'global.ini'
    if (-not (Test-Path -LiteralPath $userIni) -and (Test-Path -LiteralPath $globalIni)) {
        # OBS anterior a 31 lo guardaba todo en global.ini y lo copia a user.ini
        # en su primer arranque tras actualizar; si user.ini ya existe en ese
        # momento la copia falla con un cuadro de error. Asi que user.ini solo
        # se crea cuando esa copia ya se hizo o no hace falta.
        $g = Get-Content -LiteralPath $globalIni -ErrorAction SilentlyContinue
        $last = 0L
        $m = $g | Select-String -Pattern '^\s*LastVersion\s*=\s*(\d+)' | Select-Object -First 1
        if ($m) { $last = [long]$m.Matches[0].Groups[1].Value }
        $migrated = [bool]($g | Select-String -Pattern '^\s*Pre31Migrated\s*=\s*true' -Quiet)
        if ($last -gt 0 -and $last -lt (31L * 16777216) -and -not $migrated) { return $false }
    }
    $lines = @()
    $bom = $true
    $nl = "`r`n"
    if (Test-Path -LiteralPath $userIni) {
        $bytes = [IO.File]::ReadAllBytes($userIni)
        $bom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        $text = [Text.Encoding]::UTF8.GetString($bytes)
        if ($bom) { $text = $text.Substring(1) }
        if ($text -notmatch "`r`n") { $nl = "`n" }
        $lines = @($text -split "`r?`n")
        if ($lines.Count -gt 0 -and $lines[-1] -eq '') { $lines = @($lines[0..($lines.Count - 2)]) }
    }
    $out = New-Object System.Collections.Generic.List[string]
    $inSection = $false; $done = $false
    foreach ($l in $lines) {
        if ($l -match '^\s*\[(.+)\]\s*$') {
            if ($inSection -and -not $done) { $out.Add("Theme=$themeId"); $done = $true }
            $inSection = ($Matches[1] -eq 'Appearance')
        } elseif ($inSection -and $l -match '^\s*Theme\s*=') {
            if (-not $done) { $out.Add("Theme=$themeId"); $done = $true }
            continue
        }
        $out.Add($l)
    }
    if (-not $done) {
        if ($inSection) { $out.Add("Theme=$themeId") }
        else {
            if ($out.Count -gt 0 -and $out[$out.Count - 1] -ne '') { $out.Add('') }
            $out.Add('[Appearance]'); $out.Add("Theme=$themeId")
        }
    }
    [IO.File]::WriteAllText($userIni, (($out -join $nl) + $nl), (New-Object System.Text.UTF8Encoding($bom)))
    return $true
}

# Servidor WebSocket de OBS (obs-websocket, incluido en OBS 28+): encendido, puerto 4455 y con
# contraseña propia de cada PC. Si ya tenia una se respeta (la Dealer App ya la tiene puesta);
# si no, se crea. Se escribe en plugin_config\obs-websocket\config.json con OBS cerrado.
# Devuelve @{ Port; Password; New }.
function Set-ObsWebSocket([string]$obsDir) {
    $dir = Join-Path $obsDir 'plugin_config\obs-websocket'
    $file = Join-Path $dir 'config.json'
    $cfg = $null
    if (Test-Path -LiteralPath $file) { try { $cfg = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json } catch { $cfg = $null } }
    $pass = if ($cfg -and [string]$cfg.server_password) { [string]$cfg.server_password } else { '' }
    $port = if ($cfg -and [int]$cfg.server_port -gt 0) { [int]$cfg.server_port } else { 4455 }
    $new = -not $pass
    if ($new) {
        # 16 letras y numeros, sin los que se confunden al copiarla a mano (0/O, 1/l/I)
        $chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'.ToCharArray()
        $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
        $bytes = New-Object byte[] 16
        $rng.GetBytes($bytes)
        $pass = -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
    }
    $out = [ordered]@{ alerts_enabled = $false; auth_required = $true; first_load = $false; server_enabled = $true; server_password = $pass; server_port = $port }
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    [IO.File]::WriteAllText($file, (ConvertTo-Json -InputObject $out), (New-Object Text.UTF8Encoding $false))
    return @{ Port = $port; Password = $pass; New = $new }
}

# Nombre del perfil dentro de un .streamDeckProfile (zip: Profiles\<UUID>.sdProfile\manifest.json)
function Get-StreamDeckProfileName([string]$file) {
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($file)
        try {
            $e = $zip.Entries | Where-Object { $_.FullName -match '^Profiles/[^/]+\.sdProfile/manifest\.json$' } | Select-Object -First 1
            if (-not $e) { return '' }
            $r = New-Object IO.StreamReader($e.Open())
            try { return [string]($r.ReadToEnd() | ConvertFrom-Json).Name } finally { $r.Dispose() }
        } finally { $zip.Dispose() }
    } catch { return '' }
}
# Carpetas de los perfiles de la app de Stream Deck de este usuario que se llaman asi.
# Solo el primer nivel (<UUID>.sdProfile\manifest.json): las paginas de dentro
# (carpeta del PIN) tienen su propio manifest y no cuentan.
function Get-StreamDeckProfileDirs([string]$name) {
    $dirs = @()
    foreach ($v in @('ProfilesV3', 'ProfilesV2')) {
        $root = Join-Path $env:APPDATA "Elgato\StreamDeck\$v"
        if (-not (Test-Path -LiteralPath $root)) { continue }
        foreach ($d in @(Get-ChildItem -LiteralPath $root -Directory -Filter '*.sdProfile' -ErrorAction SilentlyContinue)) {
            $m = Join-Path $d.FullName 'manifest.json'
            if (-not (Test-Path -LiteralPath $m)) { continue }
            try { if ((Get-Content -LiteralPath $m -Raw | ConvertFrom-Json).Name -eq $name) { $dirs += $d.FullName } } catch { }
        }
    }
    return $dirs
}

# Id del Stream Deck conectado a este PC, sacado de los perfiles que ya tiene la app
# ("@(1)[4057/128/A00SA...]"). Vacio si la app aun no lo ha visto.
# Todas las carpetas de perfil de la app de Stream Deck de este usuario
function Get-StreamDeckAllProfileDirs {
    $root = Join-Path $env:APPDATA 'Elgato\StreamDeck\ProfilesV3'
    return @(Get-ChildItem -LiteralPath $root -Directory -Filter '*.sdProfile' -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
}
function Get-StreamDeckDirName([string]$dir) {
    try { return [string](Get-Content -LiteralPath (Join-Path $dir 'manifest.json') -Raw | ConvertFrom-Json).Name } catch { return (Split-Path -Path $dir -Leaf) }
}

# Stream Deck que ya conoce la app (sacado de sus perfiles): { UUID; Model }. Mejor el del
# modelo pedido; si no hay, otro de 15 teclas (MK.2, original...) y se le adapta el perfil.
function Get-StreamDeckDevice([string]$model) {
    $root = Join-Path $env:APPDATA 'Elgato\StreamDeck\ProfilesV3'
    $found = @()
    foreach ($d in @(Get-ChildItem -LiteralPath $root -Directory -Filter '*.sdProfile' -ErrorAction SilentlyContinue)) {
        try {
            $m = Get-Content -LiteralPath (Join-Path $d.FullName 'manifest.json') -Raw | ConvertFrom-Json
            if ($m.Device -and [string]$m.Device.UUID) { $found += @{ UUID = [string]$m.Device.UUID; Model = [string]$m.Device.Model } }
        } catch { }
    }
    $same = @($found | Where-Object { -not $model -or $_.Model -eq $model })
    if ($same.Count) { return $same[0] }
    $fifteen = @($found | Where-Object { $_.Model -match '^20G[AB]' })
    if ($fifteen.Count) { return $fifteen[0] }
    return $null
}
# Modelos que la app tiene vistos (para el aviso cuando no se encuentra el aparato)
function Get-StreamDeckSeenModels {
    $root = Join-Path $env:APPDATA 'Elgato\StreamDeck\ProfilesV3'
    $models = @()
    foreach ($d in @(Get-ChildItem -LiteralPath $root -Directory -Filter '*.sdProfile' -ErrorAction SilentlyContinue)) {
        try { $m = Get-Content -LiteralPath (Join-Path $d.FullName 'manifest.json') -Raw | ConvertFrom-Json; if ($m.Device) { $models += ('{0}{1}' -f $m.Device.Model, $(if ([string]$m.Device.UUID) { '' } else { ' (sin aparato)' })) } } catch { }
    }
    return @($models | Select-Object -Unique)
}
# Espera (como mucho $secs) a que la app vea el Stream Deck; la abre si esta cerrada.
function Wait-StreamDeckDevice([string]$model, [string]$exe, [int]$secs = 60) {
    $d = Get-StreamDeckDevice $model
    if ($d) { return $d }
    Write-Host ((L '  Waiting for the Stream Deck app to see the device (up to {0} s)...' '  Esperando a que la app de Stream Deck vea el aparato (como mucho {0} s)...') -f $secs)
    if (-not (Get-Process -Name 'StreamDeck' -ErrorAction SilentlyContinue)) { Start-StreamDeckApp $exe }
    for ($i = 0; $i -lt ($secs / 2) -and -not $d; $i++) { Start-Sleep -Seconds 2; $d = Get-StreamDeckDevice $model }
    return $d
}

# Abre la app de Stream Deck como el usuario (no elevada)
function Start-StreamDeckApp([string]$exe) { Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$exe`"" }

# Instala el perfil sin que la app pregunte: con la app cerrada, copia la carpeta
# <UUID>.sdProfile del .streamDeckProfile (un zip) en ProfilesV3 y le pone el id
# del Stream Deck de este PC. En un PC nuevo abre antes la app una vez para que
# cree su carpeta y reconozca el aparato. $false = no se pudo (sin Stream Deck).
function Install-StreamDeckProfileDirect([string]$file, [string]$exe, [string]$target, [hashtable]$sandbox = $null) {
    $tmp = Get-KermaTemp ('sdprofile-' + [IO.Path]::GetFileNameWithoutExtension($file))
    try {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::ExtractToDirectory($file, $tmp)
        $src = Get-ChildItem -LiteralPath (Join-Path $tmp 'Profiles') -Directory -Filter '*.sdProfile' | Select-Object -First 1
        if (-not $src) { return $false }
        $manifest = Join-Path $src.FullName 'manifest.json'
        $model = [string]((Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json).Device.Model)

        # app recien instalada: que arranque una vez y vea el Stream Deck
        $device = Wait-StreamDeckDevice $model $exe
        if (-not $device) { return $false }
        $dev = $device.UUID

        Get-Process -Name 'StreamDeck' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 3
        $text = [IO.File]::ReadAllText($manifest)
        $text = [regex]::Replace($text, '("Device"\s*:\s*\{[^}]*?"UUID"\s*:\s*")[^"]*(")', [Text.RegularExpressions.MatchEvaluator] { param($m) $m.Groups[1].Value + $dev + $m.Groups[2].Value })
        if ($device.Model -and $device.Model -ne $model) {
            # otro modelo de 15 teclas: el perfil se pone a nombre de ese aparato
            $dm = $device.Model
            $text = [regex]::Replace($text, '("Device"\s*:\s*\{[^}]*?"Model"\s*:\s*")[^"]*(")', [Text.RegularExpressions.MatchEvaluator] { param($m) $m.Groups[1].Value + $dm + $m.Groups[2].Value })
        }
        [IO.File]::WriteAllText($manifest, $text, (New-Object Text.UTF8Encoding $false))
        if ($sandbox) { Set-StreamDeckSandboxKeys $src.FullName $dev $sandbox }
        # en la carpeta del perfil que ya usa el Stream Deck: la app recuerda el perfil
        # elegido por esa carpeta, asi que el aparato sigue mostrandolo (BJ01)
        $dst = if ($target) { $target } else { Join-Path $env:APPDATA "Elgato\StreamDeck\ProfilesV3\$($src.Name)" }
        if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Recurse -Force }
        Copy-Item -LiteralPath $src.FullName -Destination $dst -Recurse -Force
        Start-StreamDeckApp $exe
        return $true
    } catch {
        Write-Warn ((L 'Stream Deck (direct install): {0}' 'Stream Deck (instalación directa): {0}') -f $_.Exception.Message)
        return $false
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

# Modelo (Device.Model) de un .streamDeckProfile
function Get-StreamDeckProfileModel([string]$file) {
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($file)
        try {
            $e = $zip.Entries | Where-Object { $_.FullName -match '^Profiles/[^/]+\.sdProfile/manifest\.json$' } | Select-Object -First 1
            $r = New-Object IO.StreamReader($e.Open())
            try { return [string]($r.ReadToEnd() | ConvertFrom-Json).Device.Model } finally { $r.Dispose() }
        } finally { $zip.Dispose() }
    } catch { return '' }
}

# Carpeta <UUID>.sdProfile que trae un .streamDeckProfile
function Get-StreamDeckProfileFolder([string]$file) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($file)
    try {
        foreach ($e in $zip.Entries) { if ($e.FullName -match '^Profiles/([^/]+\.sdProfile)/manifest\.json$') { return $Matches[1] } }
        return ''
    } finally { $zip.Dispose() }
}

# Sandbox: las teclas de la pantalla principal llevan "KERMA:<juego>" en ProfileUUID; aqui se
# cambia por la carpeta real del perfil de ese juego y DeviceUUID por el Stream Deck del PC.
# En los perfiles de juego ($s.Menu) la tecla 4,0 (EMERGENCY) pasa a ser JUEGOS, que vuelve
# a la pantalla principal. Los perfiles de las mesas no se tocan: solo esta copia.
function Set-StreamDeckSandboxKeys([string]$dir, [string]$dev, [hashtable]$s) {
    $utf8 = New-Object Text.UTF8Encoding $false
    foreach ($m in @(Get-ChildItem -LiteralPath $dir -Recurse -Filter 'manifest.json')) {
        $t = [IO.File]::ReadAllText($m.FullName)
        $n = [regex]::Replace($t, '"ProfileUUID"\s*:\s*"KERMA:([a-z0-9_-]+)"', [Text.RegularExpressions.MatchEvaluator] {
            param($x) $u = $s.Map[$x.Groups[1].Value]; if ($u) { '"ProfileUUID":"' + $u + '"' } else { $x.Value } })
        $n = [regex]::Replace($n, '"DeviceUUID"\s*:\s*""', ('"DeviceUUID":"' + $dev + '"'))
        if ($n -ne $t) { [IO.File]::WriteAllText($m.FullName, $n, $utf8) }
    }
    if (-not $s.Menu) { return }
    $root = Get-Content -LiteralPath (Join-Path $dir 'manifest.json') -Raw | ConvertFrom-Json
    $pageDir = Join-Path $dir ('Profiles\' + ([string]$root.Pages.Current).ToUpper())
    $pageFile = Join-Path $pageDir 'manifest.json'
    $page = Get-Content -LiteralPath $pageFile -Raw | ConvertFrom-Json
    $img = 'KERMAMENU0000000000000000Z'
    New-Item -ItemType Directory -Path (Join-Path $pageDir 'Images') -Force | Out-Null
    Copy-Item -LiteralPath $s.Png -Destination (Join-Path $pageDir "Images\$img.png") -Force
    $rot = 'com.elgato.streamdeck.profile.rotate'
    $key = ('{"ActionID":"' + [guid]::NewGuid() + '","LinkedTitle":true,"Name":"Switch Profile","Plugin":{"Name":"Switch Profile","UUID":"' + $rot +
        '","Version":"1.0"},"Resources":null,"Settings":{"DeviceUUID":"' + $dev + '","ProfileUUID":"' + $s.Menu +
        '"},"State":0,"States":[{"FontFamily":"","FontSize":12,"FontStyle":"","FontUnderline":false,"Image":"Images/' + $img +
        '.png","OutlineThickness":2,"ShowTitle":false,"Title":"JUEGOS","TitleAlignment":"bottom","TitleColor":"#ffffff"}],"UUID":"' + $rot + '"}') | ConvertFrom-Json
    $ctl = @($page.Controllers)[0]
    if ($null -eq $ctl.Actions) { $ctl.Actions = New-Object PSObject }
    $ctl.Actions | Add-Member -NotePropertyName '4,0' -NotePropertyValue $key -Force
    [IO.File]::WriteAllText($pageFile, (ConvertTo-Json -InputObject $page -Depth 30 -Compress), $utf8)
}

# Varios juegos en un PC (Sandbox del training room): un perfil de Stream Deck por juego,
# cada uno en su carpeta, mas la pantalla principal (sandbox.streamDeckProfile) que cambia
# entre ellos; en cada juego, JUEGOS (en lugar de EMERGENCY) vuelve a ella.
# Los perfiles con el mismo nombre (dos juegos con el mismo perfil) se instalan una vez.
# Los de otros nombres se quitan, como en las mesas; el primero va donde estaba el
# "Default Profile", que es el que muestra el aparato.
function Install-StreamDeckSet($pc, [string]$exe, [string]$assets, [string]$stamp) {
    $set = @(); $names = @(); $gameName = @{}
    # pantalla principal (assets\streamdeck\sandbox.streamDeckProfile + sandbox-menu.png): va la primera
    $menuFile = Join-Path $assets "streamdeck\$($pc.Game).streamDeckProfile"
    $menuPng = Join-Path $assets "streamdeck\$($pc.Game)-menu.png"
    $hasMenu = (@($pc.Games) -notcontains $pc.Game) -and (Test-Path -LiteralPath $menuFile) -and (Test-Path -LiteralPath $menuPng)
    if ($hasMenu) {
        $n = Get-StreamDeckProfileName $menuFile
        if ($n) {
            $names += $n
            $set += @{ Game = ''; File = $menuFile; Name = $n; Hash = 'menu1-' + (Get-FileHash -LiteralPath $menuFile -Algorithm SHA256).Hash + '-' + (Get-FileHash -LiteralPath $menuPng -Algorithm SHA256).Hash }
        } else { $hasMenu = $false }
    }
    foreach ($g in @($pc.Games)) {
        $f = Join-Path $assets "streamdeck\$g.streamDeckProfile"
        if (-not (Test-Path -LiteralPath $f)) {
            Write-Skip ((L 'Stream Deck: no saved profile (assets\streamdeck\{0}.streamDeckProfile).' 'Stream Deck: no hay perfil guardado (assets\streamdeck\{0}.streamDeckProfile).') -f $g)
            continue
        }
        $n = Get-StreamDeckProfileName $f
        if ($n) { $gameName[$g] = $n }
        if (-not $n -or $names -contains $n) { continue }
        $names += $n
        $set += @{ Game = $g; File = $f; Name = $n; Hash = (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash }
    }
    if (-not $set.Count) { return }
    $hash = ($set | ForEach-Object { $_.Hash }) -join '+'
    $hashFile = Join-Path (Initialize-KermaDataDir) "streamdeck-$($pc.Game).sha256"
    $oldHash = if (Test-Path -LiteralPath $hashFile) { (Get-Content -LiteralPath $hashFile -Raw).Trim() } else { '' }
    $missing = @($set | Where-Object { -not @(Get-StreamDeckProfileDirs $_.Name).Count })
    $defaults = @(Get-StreamDeckProfileDirs 'Default Profile')
    $others = @(Get-StreamDeckAllProfileDirs | Where-Object { $names -notcontains (Get-StreamDeckDirName $_) -and $defaults -notcontains $_ })
    if (-not $missing.Count -and $oldHash -eq $hash -and -not $defaults.Count -and -not $others.Count) {
        Write-Ok ((L 'Stream Deck: profiles {0} are already the current ones.' 'Stream Deck: los perfiles {0} ya son los actuales.') -f ($names -join ', '))
        return
    }
    # el aparato, una vez y avisando (antes cada perfil esperaba 60 s en silencio y parecia colgado)
    $model = [string](Get-StreamDeckProfileModel $set[0].File)
    if (-not (Wait-StreamDeckDevice $model $exe)) {
        $seen = @(Get-StreamDeckSeenModels)
        Write-Warn (L 'Stream Deck: the app does not see the device, profiles NOT installed.' 'Stream Deck: la app no ve el aparato; NO se instalan los perfiles.')
        Write-Note (L '  Plug in the Stream Deck, check that it shows in the Stream Deck app, then run the setup again.' '  Conecta el Stream Deck, comprueba que sale en la app de Stream Deck y vuelve a pasar el setup.')
        Write-Note ((L '  Models in the app: {0} (expected {1}).' '  Modelos en la app: {0} (se espera {1}).') -f $(if ($seen.Count) { $seen -join ', ' } else { '-' }), $model)
        return
    }
    $all = @(Get-StreamDeckAllProfileDirs)
    if ($all.Count) {
        Get-Process -Name 'StreamDeck' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 3
        $bak = "C:\KermaSetup\backup\streamdeck-$stamp"
        New-Item -ItemType Directory -Path $bak -Force | Out-Null
        foreach ($d in $all) { Copy-Item -LiteralPath $d -Destination $bak -Recurse -Force }
        Write-Ok ((L 'Stream Deck: previous profiles saved in {0}.' 'Stream Deck: perfiles anteriores guardados en {0}.') -f $bak)
    }
    if ($others.Count) {
        $otherNames = @($others | ForEach-Object { Get-StreamDeckDirName $_ })
        foreach ($d in $others) { Remove-Item -LiteralPath $d -Recurse -Force }
        Write-Note ((L '  Other Stream Deck profiles removed (copy kept): {0}' '  Otros perfiles de Stream Deck quitados (con copia): {0}') -f ($otherNames -join ', '))
    }
    # primero, donde va cada uno: las teclas de cambio de perfil necesitan el UUID de su carpeta
    $byName = @{}
    for ($i = 0; $i -lt $set.Count; $i++) {
        $one = $set[$i]
        $existing = @(Get-StreamDeckProfileDirs $one.Name)
        $one.Target = if ($i -eq 0 -and $defaults.Count) { $defaults[0] } elseif ($existing.Count) { $existing[0] } else { '' }
        # copias repetidas con ese nombre: fuera, que quede una
        foreach ($d in @($existing | Where-Object { $_ -ne $one.Target })) { Remove-Item -LiteralPath $d -Recurse -Force }
        $folder = if ($one.Target) { Split-Path -Path $one.Target -Leaf } else { Get-StreamDeckProfileFolder $one.File }
        $byName[$one.Name] = $folder -replace '\.sdProfile$', ''
    }
    $map = @{}
    foreach ($g in $gameName.Keys) { if ($byName[$gameName[$g]]) { $map[$g] = $byName[$gameName[$g]] } }
    $failed = @()
    for ($i = 0; $i -lt $set.Count; $i++) {
        $one = $set[$i]
        $sb = $null
        if ($hasMenu) { $sb = @{ Map = $map; Png = $menuPng; Menu = $(if ($i -eq 0) { '' } else { $byName[$set[0].Name] }) } }
        if (Install-StreamDeckProfileDirect $one.File $exe ([string]$one.Target) $sb) {
            Write-Ok ((L "Stream Deck: profile '{0}' installed." "Stream Deck: perfil '{0}' instalado.") -f $one.Name)
        } else { $failed += $one }
    }
    if (-not $failed.Count) {
        Set-Content -LiteralPath $hashFile -Value $hash -Encoding Ascii
        if ($hasMenu) {
            Write-Note (L '  On the Stream Deck, select the game profile after opening the game. JUEGOS (top right) returns to Sandbox.' '  En el Stream Deck, elige el perfil después de abrir el juego. JUEGOS (arriba a la derecha) vuelve a Sandbox.')
        } else {
            Write-Note (L '  The Stream Deck shows one profile at a time: to practise another table, pick its profile in the Stream Deck app.' '  El Stream Deck muestra un perfil cada vez: para practicar otra mesa, elige su perfil en la app de Stream Deck.')
        }
        Add-Change ((L 'Settings: Stream Deck profiles {0}' 'Configuración: perfiles de Stream Deck {0}') -f ($names -join ', '))
        return
    }
    if ($hasMenu) {
        # con pantalla principal no vale importar a mano: sus teclas se completan al instalar
        Write-Warn ((L 'Stream Deck: profiles {0} could not be installed; plug in the Stream Deck and run the setup again.' 'Stream Deck: no se pudieron instalar los perfiles {0}; conecta el Stream Deck y vuelve a pasar el setup.') -f (($failed | ForEach-Object { $_.Name }) -join ', '))
        return
    }
    # sin Stream Deck conectado no se puede directo: se abren los archivos y la app pregunta
    Write-Note (L '  Could not install directly (is the Stream Deck plugged in?): the app will ask to import each one - accept.' '  No se pudo instalar directamente (¿está conectado el Stream Deck?): la app preguntará si importar cada uno; acepta.')
    foreach ($one in $failed) {
        Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$($one.File)`""
        Start-Sleep -Seconds 5
    }
    Write-Warn ((L 'Stream Deck: check that the app has the profiles {0}; run the setup again to confirm.' 'Stream Deck: comprueba que la app tiene los perfiles {0}; vuelve a pasar el setup para confirmarlo.') -f (($failed | ForEach-Object { $_.Name }) -join ', '))
}

function Invoke-ProgramSettings($pc) {
    Write-Section (L 'PROGRAM SETTINGS  (HDMI Mirror, OBS, VST3, Stream Deck)' 'CONFIGURACIÓN DE PROGRAMAS  (HDMI Mirror, OBS, VST3, Stream Deck)')
    $assets = Get-AssetsDir
    if (-not $assets) { Write-Skip (L 'No assets folder next to the script.' 'No hay carpeta assets junto al script.'); return }
    if (-not (Ask-YesNo (L '  Apply the saved settings for this PC?' '  ¿Aplicar la configuración guardada de este PC?') ([bool]$Prof.ProgramSettings))) { Write-Skip (L 'Program settings left unchanged.' 'Configuración de programas sin cambios.'); return }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

    # ---- HDMI Mirror: assets\hdmi-mirror\<clave>.json (o default.json)
    $hmExe = $Packages['HdmiMirror'].Check
    $hmSrc = @((Join-Path $assets "hdmi-mirror\$($pc.Key).json"), (Join-Path $assets 'hdmi-mirror\default.json')) |
        Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    Write-Host ''
    $hmUsed = @($pc.Without) -notcontains 'HdmiMirror'
    if (-not $hmUsed) {
        Write-Skip (L 'HDMI Mirror: this PC does not use it.' 'HDMI Mirror: este PC no lo usa.')
    } elseif (-not (Test-Path -LiteralPath $hmExe)) {
        Write-Skip (L 'HDMI Mirror: not installed on this PC.' 'HDMI Mirror: no está instalado en este PC.')
    } elseif (-not $hmSrc) {
        Write-Skip ((L 'HDMI Mirror: no saved config (assets\hdmi-mirror\{0}.json).' 'HDMI Mirror: no hay configuración guardada (assets\hdmi-mirror\{0}.json).') -f $pc.Key)
    } else {
        $dst = Join-Path (Split-Path -Path $hmExe -Parent) 'hdmimirror.config.json'
        $go = $true
        if (Test-Path -LiteralPath $dst) {
            Write-Note (L '  HDMI Mirror already has a config on this PC (it may have been adjusted by hand).' '  HDMI Mirror ya tiene configuración en este PC (puede estar ajustada a mano).')
            $go = Ask-YesNo (L '  Replace it with the saved one? (a backup is kept)' '  ¿Sustituirla por la guardada? (se guarda copia)') $false
            if ($go) { Copy-Item -LiteralPath $dst -Destination "$dst.bak-$stamp" -Force }
        }
        if ($go) {
            Get-Process -Name 'HdmiMirror' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
            Copy-Item -LiteralPath $hmSrc -Destination $dst -Force
            Write-Ok ((L 'HDMI Mirror: config applied from {0}.' 'HDMI Mirror: configuración aplicada desde {0}.') -f (Split-Path -Path $hmSrc -Leaf))
            Add-Change ((L 'Settings: HDMI Mirror {0}' 'Configuración: HDMI Mirror {0}') -f (Split-Path -Path $hmSrc -Leaf))
        } else { Write-Skip (L 'HDMI Mirror: config kept.' 'HDMI Mirror: se conserva su configuración.') }
    }
    # siempre: "Iniciar el espejo al abrir la app" marcado (IniciarAlAbrir), con o sin
    # configuracion guardada: el arranque de la mesa solo abre HdmiMirror.exe
    if ($hmUsed -and (Test-Path -LiteralPath $hmExe)) {
        try {
            $cfgFile = Join-Path (Split-Path -Path $hmExe -Parent) 'hdmimirror.config.json'
            $j = if (Test-Path -LiteralPath $cfgFile) { Get-Content -LiteralPath $cfgFile -Raw | ConvertFrom-Json } else { [pscustomobject]@{} }
            if ($j.IniciarAlAbrir -ne $true) {
                $running = [bool](Get-Process -Name 'HdmiMirror' -ErrorAction SilentlyContinue)
                # cerrada: al salir guarda su configuracion y pisaria el cambio
                Get-Process -Name 'HdmiMirror' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
                Start-Sleep -Seconds 1
                if ($j.PSObject.Properties['IniciarAlAbrir']) { $j.IniciarAlAbrir = $true } else { $j | Add-Member -NotePropertyName 'IniciarAlAbrir' -NotePropertyValue $true }
                [IO.File]::WriteAllText($cfgFile, ($j | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding $false))
                if ($running) { Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$hmExe`"" }
                Write-Ok (L "HDMI Mirror: 'Start the mirror when the app opens' turned on." "HDMI Mirror: 'Iniciar el espejo al abrir la app' marcado.")
                Add-Change (L 'Settings: HDMI Mirror starts the mirror when it opens' 'Configuración: HDMI Mirror inicia el espejo al abrirse')
            } else {
                Write-Ok (L "HDMI Mirror: 'Start the mirror when the app opens' already on." "HDMI Mirror: 'Iniciar el espejo al abrir la app' ya estaba marcado.")
            }
        } catch { Write-Warn ((L 'HDMI Mirror settings: {0}' 'Ajustes de HDMI Mirror: {0}') -f $_.Exception.Message) }
    }

    # ---- OBS: assets\obs\ se copia en %APPDATA%\obs-studio\ (escenas, perfiles, global.ini, temas)
    Write-Host ''
    $obsSrc = Join-Path $assets 'obs'
    # service.json guarda la clave de emision: nunca sale del repositorio (publico)
    $obsFiles = @(Get-ChildItem -LiteralPath $obsSrc -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'README.md' -and $_.Name -ne 'service.json' })
    if (-not (Test-Path -LiteralPath $Packages['OBS'].Check)) {
        Write-Skip (L 'OBS: not installed on this PC.' 'OBS: no está instalado en este PC.')
    } elseif ($obsFiles.Count -eq 0) {
        Write-Skip (L 'OBS: no saved scenes / profile in assets\obs.' 'OBS: no hay escenas ni perfil guardados en assets\obs.')
    } else {
        $obsDst = Join-Path $env:APPDATA 'obs-studio'
        if (Get-Process -Name 'obs64' -ErrorAction SilentlyContinue) {
            Write-Note (L '  OBS is open. It must be closed so it does not overwrite the copied files.' '  OBS está abierto. Hay que cerrarlo para que no pise los archivos copiados.')
            if (Ask-YesNo (L '  Close OBS now?' '  ¿Cerrar OBS ahora?') $true) { Get-Process -Name 'obs64' | Stop-Process -Force; Start-Sleep -Seconds 2 }
        }
        if (Get-Process -Name 'obs64' -ErrorAction SilentlyContinue) {
            Write-Skip (L 'OBS: still open - settings not copied.' 'OBS: sigue abierto, no se copió la configuración.')
        } else {
            if (Test-Path -LiteralPath $obsDst) { Copy-Item -LiteralPath $obsDst -Destination "$obsDst.bak-$stamp" -Recurse -Force }
            foreach ($f in $obsFiles) {
                $rel = $f.FullName.Substring($obsSrc.Length).TrimStart('\')
                $to = Join-Path $obsDst $rel
                New-Item -ItemType Directory -Path (Split-Path -Path $to -Parent) -Force | Out-Null
                Copy-Item -LiteralPath $f.FullName -Destination $to -Force
            }
            # dispositivos de audio: el id de un micro / salida concreto solo existe en el PC
            # donde se eligio. "default" = el predeterminado de Windows (la Scarlett en las mesas)
            foreach ($f in $obsFiles) {
                $to = Join-Path $obsDst ($f.FullName.Substring($obsSrc.Length).TrimStart('\'))
                if ($f.Extension -eq '.json' -and $f.FullName -match '\\scenes\\') {
                    $t = [IO.File]::ReadAllText($to)
                    $n = [regex]::Replace($t, '"device_id"\s*:\s*"[^"]*"', '"device_id": "default"')
                    if ($n -ne $t) { [IO.File]::WriteAllText($to, $n, (New-Object Text.UTF8Encoding $false)) }
                } elseif ($f.Name -eq 'basic.ini') {
                    $t = [IO.File]::ReadAllText($to)
                    $n = [regex]::Replace([regex]::Replace($t, '(?m)^MonitoringDeviceId=[^\r\n]*', 'MonitoringDeviceId=default'), '(?m)^MonitoringDeviceName=[^\r\n]*', 'MonitoringDeviceName=Default')
                    if ($n -ne $t) { [IO.File]::WriteAllText($to, $n, (New-Object Text.UTF8Encoding $true)) }
                }
            }
            Write-Ok ((L 'OBS: {0} settings files copied to {1} (backup: obs-studio.bak-{2}).' 'OBS: {0} archivos de configuración copiados a {1} (copia: obs-studio.bak-{2}).') -f $obsFiles.Count, $obsDst, $stamp)
            Add-Change (L 'Settings: OBS scenes / profile / theme' 'Configuración: escenas, perfil y tema de OBS')
            # aspecto Kerma: themes\Kerma.ovt ya esta copiado; dejarlo elegido
            if (Test-Path -LiteralPath (Join-Path $obsDst "themes\$ObsThemeFile")) {
                if (Ask-YesNo (L '  Use the Kerma theme (colors) in OBS?' '  ¿Usar el tema Kerma (colores) en OBS?') $true) {
                    try {
                        if (Set-ObsTheme $obsDst $ObsThemeId) {
                            Write-Ok (L 'OBS: Kerma theme selected.' 'OBS: tema Kerma elegido.')
                            Add-Change (L 'Settings: OBS Kerma theme' 'Configuración: tema Kerma en OBS')
                        } else {
                            Write-Warn (L 'OBS: settings from an older OBS not migrated yet. Open OBS once, close it and run this again (or pick Settings > Appearance > Kerma).' 'OBS: la configuración de un OBS anterior aún no se migró. Abre OBS una vez, ciérralo y vuelve a pasar esto (o elige Ajustes > Apariencia > Kerma).')
                        }
                    } catch { Write-Fail ((L 'OBS theme: {0}' 'Tema de OBS: {0}') -f $_.Exception.Message) }
                } else { Write-Skip (L 'OBS: theme left as it was (Kerma is in Settings > Appearance).' 'OBS: tema sin cambios (Kerma está en Ajustes > Apariencia).') }
            }
            # WebSocket: la Dealer App lee el nivel de "Mic Dealer" para avisar al dealer si habla fuerte
            try {
                $ws = Set-ObsWebSocket $obsDst
                Write-Ok ((L 'OBS: WebSocket on (port {0}, with password).' 'OBS: WebSocket activado (puerto {0}, con contraseña).') -f $ws.Port)
                Write-Note ((L '  Password for the Dealer App: {0}{1}' '  Contraseña para la Dealer App: {0}{1}') -f $ws.Password, $(if ($ws.New) { (L '  (new)' '  (nueva)') } else { (L '  (the one it already had)' '  (la que ya tenía)') }))
                Write-Note (L '  Also in OBS: Tools > WebSocket Server Settings > Show Connect Info.' '  También en OBS: Herramientas > Ajustes del servidor WebSocket > Mostrar información de conexión.')
                if ($ws.New) { Add-Change (L 'Settings: OBS WebSocket (new password: put it in the Dealer App)' 'Configuración: WebSocket de OBS (contraseña nueva: ponla en la Dealer App)') }
            } catch { Write-Fail ((L 'OBS WebSocket: {0}' 'WebSocket de OBS: {0}') -f $_.Exception.Message) }
        }
    }

    # ---- plugins VST3: assets\vst3\* -> C:\Program Files\Common Files\VST3
    Write-Host ''
    $vstItems = @(Get-ChildItem -LiteralPath (Join-Path $assets 'vst3') -ErrorAction SilentlyContinue | Where-Object { $_.Name -like '*.vst3' })
    if ($vstItems.Count -eq 0) {
        Write-Skip (L 'VST3: no plugins in assets\vst3.' 'VST3: no hay plugins en assets\vst3.')
    } else {
        $vstDst = Join-Path $env:CommonProgramFiles 'VST3'
        New-Item -ItemType Directory -Path $vstDst -Force | Out-Null
        if (Get-Process -Name 'obs64' -ErrorAction SilentlyContinue) { Write-Note (L '  OBS is open: restart it to load new VST3 plugins.' '  OBS está abierto: reinícialo para cargar los VST3 nuevos.') }
        foreach ($v in $vstItems) { Copy-Item -LiteralPath $v.FullName -Destination $vstDst -Recurse -Force }
        $names = @($vstItems | ForEach-Object { $_.Name }) -join ', '
        Write-Ok ((L 'VST3: {0} copied to {1}.' 'VST3: {0} copiados a {1}.') -f $names, $vstDst)
        Add-Change "VST3: $names"
    }

    # ---- Stream Deck: assets\streamdeck\<juego>.streamDeckProfile
    Write-Host ''
    $sdExe = $Packages['StreamDeck'].Check
    $sdProfile = if ($pc.Game) { Join-Path $assets "streamdeck\$($pc.Game).streamDeckProfile" } else { '' }
    if (-not (Test-Path -LiteralPath $sdExe)) {
        Write-Skip (L 'Stream Deck: not installed on this PC.' 'Stream Deck: no está instalado en este PC.')
    } elseif (@($pc.Games).Count -gt 1) {
        Install-StreamDeckSet $pc $sdExe $assets $stamp
    } elseif (-not $pc.Game) {
        Write-Skip (L 'Stream Deck: no game set for this PC.' 'Stream Deck: este PC no tiene juego asignado.')
    } elseif (-not (Test-Path -LiteralPath $sdProfile)) {
        Write-Skip ((L 'Stream Deck: no saved profile (assets\streamdeck\{0}.streamDeckProfile).' 'Stream Deck: no hay perfil guardado (assets\streamdeck\{0}.streamDeckProfile).') -f $pc.Game)
    } else {
        # Se sustituye por huella: si el perfil del repositorio cambia, el de la app se
        # cambia (con copia); si no, no se toca. Volver a importar el mismo crearia "Craps 2".
        $sdName  = Get-StreamDeckProfileName $sdProfile
        $hash    = (Get-FileHash -LiteralPath $sdProfile -Algorithm SHA256).Hash
        $hashFile = Join-Path (Initialize-KermaDataDir) "streamdeck-$($pc.Game).sha256"
        $oldHash = if (Test-Path -LiteralPath $hashFile) { (Get-Content -LiteralPath $hashFile -Raw).Trim() } else { '' }
        # @(...) por fuera: un "if" con un solo resultado lo devuelve suelto (texto), y [0] seria la "C"
        $existing = @(if ($sdName) { Get-StreamDeckProfileDirs $sdName })
        # "Default Profile" es el que muestra el Stream Deck si no se elige otro: mientras
        # exista, el perfil de la mesa se escribe encima de el (decision de Fran, BJ01)
        $defaults = @(Get-StreamDeckProfileDirs 'Default Profile')
        # En una mesa el Stream Deck solo lleva el perfil de su juego: cualquier otro (p. ej.
        # el Craps viejo con otro nombre en CR01) puede ser el que muestra el aparato.
        $others = @(Get-StreamDeckAllProfileDirs | Where-Object { $existing -notcontains $_ -and $defaults -notcontains $_ })
        if ($existing.Count -and $oldHash -eq $hash -and $defaults.Count -eq 0 -and $others.Count -eq 0) {
            Write-Ok ((L "Stream Deck: profile '{0}' is already the current one." "Stream Deck: el perfil '{0}' ya es el actual.") -f $sdName)
        } else {
            $go = $true
            if ($existing.Count) {
                Write-Note ((L "  The Stream Deck app has an older '{0}' profile: it is replaced (a copy is kept)." "  La app de Stream Deck tiene otro perfil '{0}': se sustituye (se guarda copia).") -f $sdName)
                $go = Ask-YesNo (L '  Replace it with the new one?' '  ¿Sustituirlo por el nuevo?') $true
            }
            if ($go) {
                # Destino: la carpeta del "Default Profile" (el que muestra el Stream Deck) o,
                # si ya no hay (se piso en otra pasada), la del perfil con este nombre. Se
                # reutiliza la carpeta para que el aparato lo siga mostrando.
                # si no hay ninguno de esos, se pisa otro perfil (asi la app no se queda sin el
                # id del aparato, que se saca de los perfiles que tiene)
                $target = if ($defaults.Count) { $defaults[0] } elseif ($existing.Count) { $existing[0] } elseif ($others.Count) { $others[0] } else { '' }
                $others = @($others | Where-Object { $_ -ne $target })
                $otherNames = @($others | ForEach-Object { Get-StreamDeckDirName $_ })
                $touch = @($existing) + @($target) + @($others) | Where-Object { $_ } | Select-Object -Unique
                if ($touch.Count) {
                    Get-Process -Name 'StreamDeck' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
                    Start-Sleep -Seconds 3
                    $bak = "C:\KermaSetup\backup\streamdeck-$stamp"
                    New-Item -ItemType Directory -Path $bak -Force | Out-Null
                    foreach ($d in $touch) { Copy-Item -LiteralPath $d -Destination $bak -Recurse -Force }
                    # las demas copias con ese nombre sobran: el Stream Deck queda en una sola
                    foreach ($d in @($existing | Where-Object { $_ -ne $target })) { Remove-Item -LiteralPath $d -Recurse -Force }
                    # los perfiles de otros nombres tambien se quitan: la app vuelve al de la mesa
                    foreach ($d in $others) { Remove-Item -LiteralPath $d -Recurse -Force }
                    if ($others.Count) { Write-Note ((L '  Other Stream Deck profiles removed (copy kept): {0}' '  Otros perfiles de Stream Deck quitados (con copia): {0}') -f ($otherNames -join ', ')) }
                    Write-Ok ((L 'Stream Deck: previous profile saved in {0}.' 'Stream Deck: perfil anterior guardado en {0}.') -f $bak)
                }
                # 1) directo, sin preguntas: el perfil se copia en la carpeta de la app con el
                #    Stream Deck de este PC; 2) si no se puede, se abre el archivo y la app pregunta
                $direct = Install-StreamDeckProfileDirect $sdProfile $sdExe ([string]$target)
                if ($direct) {
                    Set-Content -LiteralPath $hashFile -Value $hash -Encoding Ascii
                    Write-Ok ((L "Stream Deck: profile '{0}' installed in the Stream Deck app." "Stream Deck: perfil '{0}' instalado en la app de Stream Deck.") -f $sdName)
                    Write-Note (L '  If the Stream Deck shows another profile, pick it in the app (once).' '  Si el Stream Deck muestra otro perfil, elígelo en la app (una vez).')
                    Add-Change ((L 'Settings: Stream Deck profile {0}' 'Configuración: perfil de Stream Deck {0}') -f $pc.Game)
                } else {
                    Write-Note (L '  Could not install it directly (is the Stream Deck plugged in?): the app will ask to import it - accept.' '  No se pudo instalar directamente (¿está conectado el Stream Deck?): la app preguntará si importarlo; acepta.')
                    # explorer.exe: SIN permisos de administrador; abierto desde este PowerShell
                    # elevado, la app del usuario no recibe el perfil (BJ01)
                    Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$sdProfile`""
                    $seen = @()
                    for ($i = 0; $i -lt 30 -and $seen.Count -eq 0; $i++) { Start-Sleep -Seconds 2; if ($sdName) { $seen = @(Get-StreamDeckProfileDirs $sdName) } }
                    if ($seen.Count -or -not $sdName) {
                        Set-Content -LiteralPath $hashFile -Value $hash -Encoding Ascii
                        Write-Ok ((L "Stream Deck: profile '{0}' imported into the Stream Deck app." "Stream Deck: perfil '{0}' importado en la app de Stream Deck.") -f $sdName)
                        Add-Change ((L 'Settings: Stream Deck profile {0}' 'Configuración: perfil de Stream Deck {0}') -f $pc.Game)
                    } else {
                        Write-Warn ((L "Stream Deck: the app did not save the '{0}' profile within 60 s. If it is asking to import it, accept; if not, double-click {1}" "Stream Deck: la app no guardó el perfil '{0}' en 60 s. Si está preguntando si importarlo, acepta; si no, haz doble clic en {1}") -f $sdName, $sdProfile)
                    }
                }
            } else { Write-Skip (L 'Stream Deck: profile kept.' 'Stream Deck: se conserva el perfil.') }
        }
    }
}
