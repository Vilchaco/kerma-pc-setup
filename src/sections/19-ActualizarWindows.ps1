# =====================================================================
#  ACTUALIZAR WINDOWS durante el setup (Fran, 29-dic-2026)
#    PC nuevo          todos los parches (seguridad y calidad)
#    PC ya montado     solo los criticos, los de seguridad y Defender
#  Nunca drivers, versiones nuevas de Windows ni vistas previas. Despues,
#  Windows Update se queda como diga el perfil (en las mesas, manual).
#
#  Va al final, antes de la comprobacion: deja un reinicio pendiente, y
#  con el la herramienta de Dell no instala drivers.
# =====================================================================

$WuMark = 'C:\KermaSetup\windows-actualizado.txt'
$WuTodo = 'C:\KermaSetup\windows-actualizar-pendiente.txt'   # el primer montaje no acabo: la proxima pasada repite con todos

# Lanza el instalador en otro proceso y va contando lo que hace. $null = sigue tras el tiempo maximo.
function Invoke-WindowsUpdateWorker([string]$scope, [int]$minutes) {
    $log = 'C:\KermaSetup\logs\windows-update-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss')
    New-Item -ItemType Directory -Path (Split-Path -Path $log) -Force | Out-Null
    $worker = Join-Path $Root 'updates\Kerma-WindowsUpdate.ps1'
    $p = Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -PassThru -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$worker`" -Scope $scope -Log `"$log`""
    $null = $p.Handle
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $seen = 0; $done = $null
    while ($true) {
        $ended = $p.HasExited
        $lines = @(if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -Encoding UTF8 -ErrorAction SilentlyContinue })
        for (; $seen -lt $lines.Count; $seen++) {
            $l = [string]$lines[$seen]
            if     ($l -match '^FOUND (\d+)')     { Write-Host ((L '  Updates to install: {0}' '  Actualizaciones por instalar: {0}') -f $Matches[1]) }
            elseif ($l -match '^START (\S+) (.*)') { Write-Host ('  [{0}] {1}  ({2:hh\:mm\:ss})' -f $Matches[1], $Matches[2], $clock.Elapsed) }
            elseif ($l -match '^FAIL (.*)')       { Write-Warn ((L 'Not installed: {0}' 'No se instaló: {0}') -f $Matches[1]) }
            elseif ($l -match '^ERROR (.*)')      { Write-Warn ((L 'Windows Update: {0}' 'Windows Update: {0}') -f $Matches[1]) }
            elseif ($l -match '^DONE (\d+) (\d+) (True|False)( REBOOTFIRST)?') {
                $done = @{ Ok = [int]$Matches[1]; Fail = [int]$Matches[2]; Reboot = ($Matches[3] -eq 'True'); RebootFirst = [bool]$Matches[4] }
            }
        }
        if ($ended) { break }
        if ($clock.Elapsed.TotalMinutes -ge $minutes) { return $null }
        Start-Sleep -Seconds 3
    }
    if (-not $done) { return @{ Ok = 0; Fail = 1; Reboot = $false; RebootFirst = $false; Broken = $true } }
    return $done
}

function Invoke-WindowsPatches($pc) {
    Write-Section (L 'INSTALL WINDOWS UPDATES' 'INSTALAR ACTUALIZACIONES DE WINDOWS')
    $all = -not (Test-Path -LiteralPath $WuMark) -and ($script:FirstSetup -or (Test-Path -LiteralPath $WuTodo))
    if ($all) { Write-Host (L '  New PC: all the security and quality updates. It can take a long time.' '  PC nuevo: todos los parches de seguridad y calidad. Puede tardar bastante.') }
    else      { Write-Host (L '  PC already set up: only critical and security updates.' '  PC ya montado: solo los parches críticos y de seguridad.') }
    Write-Note (L '  Never drivers or a new Windows version.' '  Nunca drivers ni una versión nueva de Windows.')
    if ($all) {
        New-Item -ItemType Directory -Path (Split-Path -Path $WuTodo) -Force | Out-Null
        Set-Content -LiteralPath $WuTodo -Value (Get-Date -Format s) -Encoding ASCII
    }
    if (-not (Ask-YesNo (L '  Install them now?' '  ¿Instalarlas ahora?') $true)) { Write-Skip (L 'Windows not updated.' 'Windows sin actualizar.'); return }

    # con el servicio desactivado (opcion 2 de Windows Update) no se puede: se activa solo para esto
    $svc = Get-Service -Name wuauserv -ErrorAction SilentlyContinue
    $wasDisabled = $svc -and $svc.StartType -eq 'Disabled'
    if ($wasDisabled) { Set-Service -Name wuauserv -StartupType Manual }
    $r = $null; $running = $false
    try {
        $r = Invoke-WindowsUpdateWorker $(if ($all) { 'All' } else { 'Critical' }) $(if ($all) { 120 } else { 60 })
        $running = ($null -eq $r)
    } finally {
        if ($wasDisabled -and -not $running) {
            Stop-Service -Name wuauserv -Force -ErrorAction SilentlyContinue
            Set-Service -Name wuauserv -StartupType Disabled
        }
    }

    if ($running) {
        $State.UpdatesRunning = $true
        Write-Warn (L 'Windows is still installing updates in the background. Wait before restarting, then run the script again.' 'Windows sigue instalando actualizaciones en segundo plano. Espera antes de reiniciar y después vuelve a pasar el script.')
        Add-Change (L 'Windows updates: not finished, run the script again' 'Actualizaciones de Windows: sin terminar, vuelve a pasar el script')
        return
    }
    if ($r.Reboot) { $State.NeedsRestart = $true }
    if ($r.RebootFirst) {
        Write-Warn (L 'Windows had a restart pending: NOT updated. Restart and run the script again.' 'Windows tenía un reinicio pendiente: SIN actualizar. Reinicia y vuelve a pasar el script.')
        Add-Change (L 'Windows updates: restart and run the script again' 'Actualizaciones de Windows: reinicia y vuelve a pasar el script')
        return
    }
    if ($r.Ok) { Write-Ok ((L '{0} updates installed.' '{0} actualizaciones instaladas.') -f $r.Ok); Add-Change ((L 'Windows updates installed: {0}' 'Actualizaciones de Windows instaladas: {0}') -f $r.Ok) }
    if ($r.Broken) { Add-Change (L 'Windows updates: could not be checked' 'Actualizaciones de Windows: no se pudieron comprobar') }
    elseif ($r.Fail) { Add-Change ((L 'Windows updates that failed: {0}' 'Actualizaciones de Windows con fallo: {0}') -f $r.Fail) }
    elseif (-not $r.Ok) { Write-Ok (L 'Windows is up to date.' 'Windows está al día.') }
    if ($r.Reboot) { Write-Note (L '  They finish installing after the restart. More may show up then: run the script again to get them.' '  Terminan de instalarse al reiniciar. Puede que entonces salgan más: vuelve a pasar el script para ponerlas.') }
    if ($all -and -not $r.Fail) {
        Set-Content -LiteralPath $WuMark -Value (Get-Date -Format s) -Encoding ASCII
        Remove-FileQuiet $WuTodo
    }
}
