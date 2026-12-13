# =====================================================================
#  Apply-SandboxWallpaper.ps1 - fondo de Sandbox 01 en la sesion del usuario.
#
#  Lo registra Register-SandboxComponentUpdater.ps1 como tarea del USUARIO
#  (al iniciar sesion y cada hora). El updater SYSTEM deja la plantilla
#  verificada en wallpaper\wallpaper-base.jpg. Si su SHA-256
#  no coincide con el guardado en %LOCALAPPDATA%\Kerma\wallpaper-applied.sha256,
#  dibuja el fondo con New-KermaWallpaper (la misma funcion de 12-Fondo.ps1)
#  y lo aplica con SystemParametersInfo. Si coincide, no hace nada.
#
#  Junto a este script (los deja Install-SandboxComponentUpdater en
#  C:\ProgramData\Kerma\wallpaper):
#    Fondo-Dibujo.ps1          copia de src\sections\12-Fondo.ps1 (solo define funciones)
#    fonts\Orbitron-Black.ttf  fuentes que lee Get-WallpaperFonts
#    fonts\Sora-Regular.ttf
#    wallpaper-card.json       {"name": "...", "tag": "...", "color": "#RRGGBB"}
#
#  Exit 0 applied/already applied, 2 pending, 1 failed. See wallpaper-apply.log.
# =====================================================================
[CmdletBinding()]
param([Parameter(Mandatory)][string]$OperatorSid)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$data     = Join-Path $env:ProgramData 'Kerma'
$base     = Join-Path $data 'wallpaper'
$staged   = Join-Path $base 'wallpaper-base.jpg'
$cardFile = Join-Path $base 'wallpaper-card.json'
$localDir = Join-Path $env:LOCALAPPDATA 'Kerma'
$log      = Join-Path $localDir 'wallpaper-apply.log'
$hashFile = Join-Path $localDir 'wallpaper-applied.sha256'
$out      = Join-Path $localDir 'wallpaper.jpg'
$script:request = $null
$script:writeRights = [Security.AccessControl.FileSystemRights]::WriteData -bor [Security.AccessControl.FileSystemRights]::AppendData -bor [Security.AccessControl.FileSystemRights]::WriteAttributes -bor [Security.AccessControl.FileSystemRights]::WriteExtendedAttributes -bor [Security.AccessControl.FileSystemRights]::CreateFiles -bor [Security.AccessControl.FileSystemRights]::CreateDirectories -bor [Security.AccessControl.FileSystemRights]::Delete -bor [Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles -bor [Security.AccessControl.FileSystemRights]::ChangePermissions -bor [Security.AccessControl.FileSystemRights]::TakeOwnership
$script:trustedSids = @('S-1-5-18', 'S-1-5-32-544')
try { $script:trustedSids += @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | ForEach-Object { $_.SID.Value }) } catch { }

function Write-ApplyLog([string]$message) {
    try {
        if (-not (Test-Path -LiteralPath $localDir)) { New-Item -ItemType Directory -Path $localDir -Force | Out-Null }
        Add-Content -LiteralPath $log -Value ('{0:u} {1}' -f (Get-Date), $message) -Encoding UTF8
    } catch { }
}

# Get-WallpaperFonts busca las fuentes en (Get-AssetsDir)\fonts. En el PC no hay
# carpeta assets del repositorio: las fuentes van en wallpaper\fonts.
function Get-AssetsDir { return $base }

# Mismas reglas que el updater SYSTEM: sin reparse points, dueno de confianza y
# sin permisos de escritura para grupos sin confianza.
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

# IPv4 de la salida principal, solo de adaptadores conectados (un cable desconectado conserva su IP fija y su ruta)
function Get-CurrentIPv4 {
    try {
        $up = @(Get-NetAdapter -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' } | ForEach-Object { $_.ifIndex })
        $route = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop | Where-Object { $up -contains $_.InterfaceIndex } |
            Sort-Object -Property { $_.RouteMetric + $_.InterfaceMetric } | Select-Object -First 1
        if (-not $route) { return '' }
        return [string](Get-NetIPAddress -InterfaceIndex $route.InterfaceIndex -AddressFamily IPv4 -ErrorAction Stop | Select-Object -First 1).IPAddress
    } catch { return '' }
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
function Invoke-WallpaperSync {
    $current = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    if ($env:COMPUTERNAME -ne 'KG-TBL-SBX-01' -or $current -ne $OperatorSid -or (Get-Process -Id $PID).SessionId -le 0) {
        throw 'Wallpaper must run in the Sandbox operator session.'
    }
    $pcFile = Join-Path $data 'pc.json'
    Assert-TrustedPath $data $true
    Assert-TrustedPath $pcFile $false
    $pc = Get-Content -LiteralPath $pcFile -Raw | ConvertFrom-Json
    if ($pc.key -cne 'SBX01' -or $pc.game -cne 'sandbox' -or $pc.profile -cne 'Table') { throw 'Sandbox identity is invalid.' }
    Assert-TrustedPath $base $true
    $script:request = Read-ApplyRequest $base
    if (-not $script:request -or -not (Test-Path -LiteralPath $staged -PathType Leaf)) { return 2 }
    Assert-TrustedPath $staged $false

    New-Item -ItemType Directory -Path $localDir -Force | Out-Null
    $work = Join-Path $localDir ('base-' + [guid]::NewGuid() + '.jpg')
    $rendered = Join-Path $localDir ('wallpaper-' + [guid]::NewGuid() + '.jpg')
    try {
        # Se trabaja con una copia: SYSTEM puede reemplazar el original en medio
        Copy-Item -LiteralPath $staged -Destination $work -Force
        $hash = (Get-FileHash -LiteralPath $work -Algorithm SHA256).Hash
        if ($hash -ne $script:request.sha256) { return 2 }
        $saved = ''
        if (Test-Path -LiteralPath $hashFile -PathType Leaf) { $saved = ([IO.File]::ReadAllText($hashFile)).Trim() }
        if ($saved -eq $hash -and (Test-Path -LiteralPath $out -PathType Leaf)) { return 0 }

        Add-Type -AssemblyName System.Drawing
        $img = [System.Drawing.Image]::FromFile($work)
        $img.Dispose()

        $fonts = Join-Path $base 'fonts'
        Assert-TrustedPath $fonts $true
        foreach ($f in @('Orbitron-Black.ttf', 'Sora-Regular.ttf')) {
            Assert-TrustedPath (Join-Path $fonts $f) $false
        }
        $draw = Join-Path $base 'Fondo-Dibujo.ps1'
        Assert-TrustedPath $draw $false
        Assert-TrustedPath $cardFile $false
        . $draw
        $card = Get-Content -LiteralPath $cardFile -Raw | ConvertFrom-Json
        $name = [string]$card.name
        if (-not $name) { $name = [string]$pc.label }
        $tag = [string]$card.tag
        $color = [string]$card.color
        if ($color -notmatch '^#[0-9A-Fa-f]{6}$') { $color = '#EA7F2B' }
        $ip = Get-CurrentIPv4
        if (-not $ip) { Write-ApplyLog 'No IPv4 yet; the next run retries.'; return 2 }

        New-KermaWallpaper $work $name $tag $color $ip $env:COMPUTERNAME $rendered
        Move-Item -LiteralPath $rendered -Destination $out -Force

        # Relleno, como Invoke-Wallpaper de 12-Fondo.ps1
        $desk = 'HKCU:\Control Panel\Desktop'
        Set-ItemProperty -Path $desk -Name WallpaperStyle -Value '10' -Type String
        Set-ItemProperty -Path $desk -Name TileWallpaper -Value '0' -Type String
        if (-not ('KermaWallpaperApi' -as [type])) {
            Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
public static class KermaWallpaperApi {
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool SystemParametersInfo(int action, int param, string value, int flags);
}
'@
        }
        # SPI_SETDESKWALLPAPER = 20, SPIF_UPDATEINIFILE | SPIF_SENDCHANGE = 3
        if (-not [KermaWallpaperApi]::SystemParametersInfo(20, 0, $out, 3)) { throw 'Windows did not accept the wallpaper.' }

        # Solo se guarda el hash cuando ya esta aplicado: si algo falla, se reintenta
        Set-Content -LiteralPath $hashFile -Value $hash -Encoding ASCII
        Write-ApplyLog ('Wallpaper applied: name={0} ip={1} host={2} template={3}' -f $name, $ip, $env:COMPUTERNAME, $hash.Substring(0, 12))
        return 0
    } finally {
        foreach ($p in @($work, $rendered)) { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue } }
    }
}

try {
    $code = Invoke-WallpaperSync
    Write-ApplyReceipt $base $code
    exit $code
} catch {
    Write-ApplyLog ('Wallpaper not applied: ' + $_.Exception.Message)
    try { Write-ApplyReceipt $base 1 } catch { }
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
