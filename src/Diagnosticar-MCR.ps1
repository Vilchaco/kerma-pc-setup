$ErrorActionPreference = 'Stop'
$server = '192.168.3.254'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
. (Join-Path $PSScriptRoot 'lib\ScarlettMcrHttp.ps1')
$tcp = [Net.Sockets.TcpClient]::new()
try {
    $connection = $tcp.ConnectAsync($server, 443)
    if (-not $connection.Wait(4000) -or -not $tcp.Connected) { throw 'Tiempo agotado / Timed out' }
    Write-Host "TCP ${server}:443 accesible / reachable" -ForegroundColor Green
} catch {
    Write-Host "TCP ${server}:443 no accesible / unreachable: $($_.Exception.GetBaseException().Message)" -ForegroundColor Red
    exit 1
} finally { $tcp.Dispose() }
try {
    $response = Invoke-ScarlettMcrRequest -Route 'auto-enroll' -TimeoutMs 8000
    if ($response.Code -eq 400) {
        Write-Host 'HTTPS verificado con huella SHA-256. MCR devolvio HTTP 400 sin credenciales. / HTTPS pin verified. MCR returned HTTP 400 without credentials.' -ForegroundColor Green
        exit 0
    }
    Write-Host "HTTPS verificado. MCR devolvio HTTP $($response.Code). / HTTPS pin verified. MCR returned HTTP $($response.Code)." -ForegroundColor Yellow
    exit 1
} catch {
    $exception = $_.Exception
    while ($exception) {
        if ($exception -is [Net.WebException]) { Write-Host "Estado / Status: $($exception.Status)" }
        Write-Host $exception.Message -ForegroundColor Red
        $exception = $exception.InnerException
    }
    exit 1
}
