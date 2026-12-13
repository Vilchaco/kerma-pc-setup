[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$data = Join-Path $env:ProgramData 'Kerma'
$stageDir = Join-Path $data 'datalogic-update'
$stageFile = Join-Path $stageDir 'Matrix120-Keyboard-Wedge.ps1'
$requestFile = Join-Path $stageDir 'staged.json'
$operatorName = 'kg-tbl-sbx-01'
$taskName = 'Datalogic Matrix120 Keyboard Wedge'
$expectedComputer = 'KG-TBL-SBX-01'

function Assert-NoRedirect([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw ('Redirected path is not allowed: ' + $Path) }
}
function Assert-TrustedReadable([string]$Path, [bool]$Directory) {
    Assert-NoRedirect $Path
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($Directory -ne [bool]$item.PSIsContainer) { throw ('Unexpected path type: ' + $Path) }
    $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    $sidType = [Security.Principal.SecurityIdentifier]
    $trusted = @('S-1-5-18', 'S-1-5-32-544')
    $owner = $acl.GetOwner($sidType).Value
    if ($trusted -notcontains $owner) { throw ('Untrusted owner: ' + $Path) }
    $write = [Security.AccessControl.FileSystemRights]::WriteData -bor [Security.AccessControl.FileSystemRights]::AppendData -bor [Security.AccessControl.FileSystemRights]::WriteAttributes -bor [Security.AccessControl.FileSystemRights]::WriteExtendedAttributes -bor [Security.AccessControl.FileSystemRights]::CreateFiles -bor [Security.AccessControl.FileSystemRights]::CreateDirectories -bor [Security.AccessControl.FileSystemRights]::Delete -bor [Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles -bor [Security.AccessControl.FileSystemRights]::ChangePermissions -bor [Security.AccessControl.FileSystemRights]::TakeOwnership
    foreach ($rule in $acl.GetAccessRules($true, $true, $sidType)) {
        if ($rule.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
            -not ($rule.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) -and
            $trusted -notcontains $rule.IdentityReference.Value -and ($rule.FileSystemRights -band $write)) {
            throw ('Untrusted write access: ' + $Path)
        }
    }
}
function Test-CommandLineHasPath([string]$CommandLine, [string]$Path) {
    # The no-console launcher doubles every backslash in the arguments (C:\\Users\\...), so compare with them collapsed.
    if (-not $CommandLine) { return $false }
    return $CommandLine.Replace('\\', '\').IndexOf($Path, [StringComparison]::OrdinalIgnoreCase) -ge 0
}
function Get-TaskOperatorSid([string]$Identity, [string]$Computer) {
    if ($Identity -match '^S-\d-') { return $Identity }
    if ($Identity -notmatch '\\') { $Identity = "$Computer\$Identity" }
    try { return (New-Object Security.Principal.NTAccount($Identity)).Translate([Security.Principal.SecurityIdentifier]).Value }
    catch { return $null }
}
function Get-NewReadyProcess([string]$LogPath, [long]$Offset, [string]$ScriptPath, [string]$OperatorSid, [int]$SessionId, [datetime]$StartedAt) {
    if (-not (Test-Path -LiteralPath $LogPath -PathType Leaf)) { return $null }
    $item = Get-Item -LiteralPath $LogPath -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint -or $item.Length -lt $Offset) { throw 'Bridge log changed unexpectedly while verifying startup.' }
    if ($item.Length -le $Offset) { return $null }
    $stream = [IO.File]::Open($LogPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        [void]$stream.Seek($Offset, [IO.SeekOrigin]::Begin)
        $reader = New-Object IO.StreamReader($stream, [Text.Encoding]::UTF8, $true, 1024, $true)
        try { $tail = $reader.ReadToEnd() } finally { $reader.Dispose() }
    } finally { $stream.Dispose() }
    $pattern = '(?m)^(?<time>\d{4}-\d\d-\d\d \d\d:\d\d:\d\d) STARTED: COM3 at 460800 baud; duplicate lock enabled\. PID=(?<pid>\d+) Instance=(?<instance>[A-Fa-f0-9-]{36})\s*$'
    foreach ($match in [regex]::Matches($tail, $pattern)) {
        $stamp = [datetime]::ParseExact($match.Groups['time'].Value, 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
        if ($stamp -lt $StartedAt.AddSeconds(-2)) { continue }
        $bridgePid = [int]$match.Groups['pid'].Value
        $process = Get-CimInstance Win32_Process -Filter ('ProcessId = ' + $bridgePid) -ErrorAction SilentlyContinue
        if (-not $process -or $process.ExecutablePath -ine (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -or
            $process.SessionId -ne $SessionId -or -not (Test-CommandLineHasPath $process.CommandLine $ScriptPath)) { continue }
        $owner = Invoke-CimMethod -InputObject $process -MethodName GetOwnerSid -ErrorAction SilentlyContinue
        if (-not $owner -or $owner.ReturnValue -ne 0 -or $owner.Sid -cne $OperatorSid) { continue }
        return [pscustomobject]@{ ProcessId = $bridgePid; Instance = $match.Groups['instance'].Value }
    }
    # Compatibility check for the previously installed bridge during rollback.
    $legacyPattern = '(?m)^(?<time>\d{4}-\d\d-\d\d \d\d:\d\d:\d\d) STARTED: COM3 at 460800 baud; duplicate lock enabled\.\s*$'
    foreach ($match in [regex]::Matches($tail, $legacyPattern)) {
        $stamp = [datetime]::ParseExact($match.Groups['time'].Value, 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
        if ($stamp -ge $StartedAt.AddSeconds(-2)) { return [pscustomobject]@{ ProcessId = $null; Instance = 'legacy-started' } }
    }
    return $null
}
function Wait-BridgeReady([string]$LogPath, [long]$Offset, [string]$ScriptPath, [string]$OperatorSid, [int]$SessionId, [datetime]$StartedAt) {
    $deadline = (Get-Date).AddSeconds(35)
    while ((Get-Date) -lt $deadline) {
        $task = Get-ScheduledTask -TaskPath '\' -TaskName $taskName -ErrorAction SilentlyContinue
        if ($task -and $task.State -eq 'Running') {
            $ready = Get-NewReadyProcess $LogPath $Offset $ScriptPath $OperatorSid $SessionId $StartedAt
            if ($ready) { return $ready }
        }
        Start-Sleep -Milliseconds 500
    }
    return $null
}

if ($env:COMPUTERNAME -cne $expectedComputer) { throw 'This apply helper is restricted to Sandbox 01.' }
$operator = Get-LocalUser -Name $operatorName -ErrorAction Stop
$operatorSid = $operator.SID.Value
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$sessionId = (Get-Process -Id $PID -ErrorAction Stop).SessionId
if ($identity.User.Value -cne $operatorSid -or $sessionId -le 0) { throw 'Run this helper in the interactive Sandbox operator session.' }
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run this helper unelevated. It does not request elevation or change task permissions.' }
Assert-TrustedReadable $data $true
Assert-TrustedReadable $stageDir $true
Assert-TrustedReadable $stageFile $false
Assert-TrustedReadable $requestFile $false
$request = Get-Content -LiteralPath $requestFile -Raw -ErrorAction Stop | ConvertFrom-Json
if ($request.component -cne 'datalogic-bridge' -or $request.filename -cne 'Matrix120-Keyboard-Wedge.ps1' -or
    $request.version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+$' -or $request.sha256 -notmatch '^[A-Fa-f0-9]{64}$' -or
    $request.token -notmatch '^[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}$') { throw 'The staged Datalogic approval is invalid.' }
$stagedHash = (Get-FileHash -LiteralPath $stageFile -Algorithm SHA256 -ErrorAction Stop).Hash
if ($stagedHash -cne $request.sha256.ToUpperInvariant()) { throw 'The staged Datalogic bridge hash does not match its approved request.' }
$stagedText = [IO.File]::ReadAllText($stageFile)
if ($stagedText -notmatch '460800' -or $stagedText -notmatch '750' -or $stagedText -notmatch 'COM3') { throw 'The staged bridge does not preserve COM3/460800/750 settings.' }

$targetDirectory = Join-Path $env:LOCALAPPDATA 'Kerma\Datalogic v2'
$target = Join-Path $targetDirectory 'Matrix120-Keyboard-Wedge.ps1'
$backup = Join-Path $targetDirectory 'Matrix120-Keyboard-Wedge.ps1.previous'
$launcher = Join-Path $targetDirectory 'Datalogic-Launcher.exe'
$log = Join-Path $targetDirectory 'Matrix120-Keyboard-Wedge.log'
foreach ($path in @($targetDirectory, $target, $launcher)) { Assert-NoRedirect $path }
$task = Get-ScheduledTask -TaskPath '\' -TaskName $taskName -ErrorAction Stop
$taskSid = Get-TaskOperatorSid ([string]$task.Principal.UserId) $env:COMPUTERNAME
if ($taskSid -cne $operatorSid -or $task.Principal.LogonType -ne 'Interactive' -or $task.Principal.RunLevel -ne 'Limited' -or
    @($task.Triggers).Count -ne 1 -or [string]$task.Triggers[0].CimClass.CimClassName -notmatch 'LogonTrigger') {
    throw 'The scanner task is not configured for the interactive operator at Limited run level.'
}
if (-not $task.Settings.Enabled) { throw 'The scanner task is disabled; update is deferred and its disabled state is preserved.' }
$action = @($task.Actions)
if ($action.Count -ne 1 -or [string]$action[0].Execute -ine $launcher -or
    [string]$action[0].Arguments -notlike ('*' + $target + '*') -or [string]$action[0].Arguments -notlike '*COM3*460800*750*') {
    throw 'The scanner task action differs from the expected launcher and serial settings.'
}

# Si esta misma version aprobada ya esta instalada no hay nada que confirmar ni que reiniciar.
if ((Test-Path -LiteralPath $target -PathType Leaf) -and (Get-FileHash -LiteralPath $target -Algorithm SHA256 -ErrorAction Stop).Hash -ceq $request.sha256.ToUpperInvariant()) {
    Write-Host 'This exact approved bridge is already installed; the scanner was not touched. This check did not verify a live COM3 connection.'
    exit 0
}
$phrase = 'APPLY DATALOGIC {0} SBX01' -f $request.version
Write-Host ('Approved bridge: version {0}, SHA-256 {1}' -f $request.version, $request.sha256)
Write-Host 'Applying this update briefly stops and restarts the scanner. Run only between practice sessions.' -ForegroundColor Yellow
if ((Read-Host ('Type exactly: ' + $phrase)) -cne $phrase) { Write-Host 'Update deferred; scanner task was not changed.'; exit 2 }
# Re-read the protected staging pair after confirmation so an approval swap cannot race the prompt.
$requestNow = Get-Content -LiteralPath $requestFile -Raw -ErrorAction Stop | ConvertFrom-Json
if ($requestNow.token -cne $request.token -or $requestNow.version -cne $request.version -or $requestNow.sha256 -cne $request.sha256 -or
    (Get-FileHash -LiteralPath $stageFile -Algorithm SHA256 -ErrorAction Stop).Hash -cne $request.sha256.ToUpperInvariant()) {
    throw 'The staged approval changed during confirmation; no update was applied.'
}
$tokens = $null; $parseErrors = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($stageFile, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw 'The staged bridge failed PowerShell syntax validation.' }

if (Test-Path -LiteralPath $log -PathType Leaf) { Assert-NoRedirect $log }
$logOffset = if (Test-Path -LiteralPath $log -PathType Leaf) { (Get-Item -LiteralPath $log -Force).Length } else { 0 }
$hadTarget = Test-Path -LiteralPath $target -PathType Leaf
if (-not $hadTarget) { throw 'The installed Datalogic bridge is missing; refusing replacement.' }
$oldHash = (Get-FileHash -LiteralPath $target -Algorithm SHA256 -ErrorAction Stop).Hash
if ($oldHash -ceq $request.sha256.ToUpperInvariant()) { Write-Host 'This exact approved bridge is already installed; this check did not verify a live COM3 connection.'; exit 0 }
$applyMutex = New-Object System.Threading.Mutex($false, 'Global\Kerma-Sandbox-Datalogic-Apply')
if (-not $applyMutex.WaitOne(0)) { $applyMutex.Dispose(); throw 'Another Datalogic apply helper is already running.' }
$preserveRunBackup = $false
$taskEnabled = [bool]$task.Settings.Enabled
$wasRunning = $task.State -eq 'Running'
$runId = [guid]::NewGuid().ToString('N')
$runBackup = Join-Path $targetDirectory ('Matrix120-Keyboard-Wedge.rollback-' + $runId + '.ps1')
$replaced = $false
$stoppedByThisRun = $false
$temp = $null
$restoreTemp = $null
try {
    if ($wasRunning) {
        Stop-ScheduledTask -TaskPath '\' -TaskName $taskName -ErrorAction Stop
        $stoppedByThisRun = $true
    }
    $deadline = (Get-Date).AddSeconds(15)
    do {
        Start-Sleep -Milliseconds 300
        $task = Get-ScheduledTask -TaskPath '\' -TaskName $taskName -ErrorAction Stop
    } while ($task.State -in @('Running', 'Queued') -and (Get-Date) -lt $deadline)
    if ($task.State -in @('Running', 'Queued')) { throw 'Scanner did not stop cleanly; staged update remains pending.' }
    $scriptProcesses = @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {
        $_.Name -ieq 'powershell.exe' -and (Test-CommandLineHasPath $_.CommandLine $target)
    })
    if ($scriptProcesses.Count) {
        # The bridge is still alive and can keep reading COM3. Leave that instance alone.
        $stoppedByThisRun = $false
        throw 'A Matrix120 bridge process remains after the task stopped; refusing to replace its script.'
    }

    $temp = Join-Path $targetDirectory ('Matrix120-' + [guid]::NewGuid().ToString('N') + '.tmp')
    [IO.File]::Copy($stageFile, $temp)
    if ((Get-FileHash -LiteralPath $temp -Algorithm SHA256).Hash -cne $request.sha256.ToUpperInvariant()) { throw 'Temporary bridge copy failed integrity verification.' }
    [IO.File]::Replace($temp, $target, $runBackup)
    $replaced = $true
    if (Test-Path -LiteralPath $backup) { Remove-Item -LiteralPath $backup -Force }
    [IO.File]::Copy($runBackup, $backup, $true)
    $startedAt = Get-Date
    if ($taskEnabled) { Start-ScheduledTask -TaskPath '\' -TaskName $taskName -ErrorAction Stop }
    $ready = if ($taskEnabled) { Wait-BridgeReady $log $logOffset $target $operatorSid $sessionId $startedAt } else { $null }
    if (-not $ready) { throw 'No fresh bridge instance confirmed COM3 open within 35 seconds.' }
    if ((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -cne $request.sha256.ToUpperInvariant()) { throw 'Installed bridge changed during startup verification.' }
    Write-Host ('Installed and verified Datalogic bridge {0}; fresh process {1} opened COM3 at 460800 baud.' -f $request.version, $ready.ProcessId) -ForegroundColor Green
} catch {
    $failure = $_.Exception.Message
    try {
        if ($replaced) {
            Stop-ScheduledTask -TaskPath '\' -TaskName $taskName -ErrorAction SilentlyContinue
            for ($attempt = 0; $attempt -lt 30; $attempt++) {
                $task = Get-ScheduledTask -TaskPath '\' -TaskName $taskName -ErrorAction SilentlyContinue
                if (-not $task -or $task.State -notin @('Running', 'Queued')) { break }
                Start-Sleep -Milliseconds 300
            }
        }
        if ($replaced -and (Test-Path -LiteralPath $runBackup -PathType Leaf)) {
            $restoreTemp = Join-Path $targetDirectory ('Matrix120-rollback-' + [guid]::NewGuid().ToString('N') + '.tmp')
            [IO.File]::Copy($runBackup, $restoreTemp)
            [IO.File]::Replace($restoreTemp, $target, [NullString]::Value)
        }
        if ($taskEnabled -and ($stoppedByThisRun -or $replaced)) {
            $rollbackStarted = Get-Date
            $rollbackOffset = if (Test-Path -LiteralPath $log -PathType Leaf) { (Get-Item -LiteralPath $log -Force).Length } else { 0 }
            Start-ScheduledTask -TaskPath '\' -TaskName $taskName -ErrorAction Stop
            $rollbackReady = Wait-BridgeReady $log $rollbackOffset $target $operatorSid $sessionId $rollbackStarted
            if (-not $rollbackReady) { throw 'The old bridge file was restored, but its COM3 startup could not be confirmed.' }
        }
    } catch {
        $preserveRunBackup = $true
        throw ('Datalogic update failed ({0}); rollback also failed ({1}). Recovery copy retained at {2}.' -f $failure, $_.Exception.Message, $runBackup)
    }
    throw ('Datalogic update failed and the previous bridge was restored: ' + $failure)
} finally {
    if ($temp -and (Test-Path -LiteralPath $temp)) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    if ($restoreTemp -and (Test-Path -LiteralPath $restoreTemp)) { Remove-Item -LiteralPath $restoreTemp -Force -ErrorAction SilentlyContinue }
    if (-not $preserveRunBackup -and $runBackup -and (Test-Path -LiteralPath $runBackup)) { Remove-Item -LiteralPath $runBackup -Force -ErrorAction SilentlyContinue }
    if ($applyMutex) {
        try { $applyMutex.ReleaseMutex() } catch { }
        $applyMutex.Dispose()
    }
}
