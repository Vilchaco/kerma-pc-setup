param(
    [ValidateSet("COM3", "COM4")]
    [string]$PortName = "COM3"
)

$ErrorActionPreference = "Stop"
$taskName = "Datalogic Matrix120 Keyboard Wedge"
$bridgePath = Join-Path $PSScriptRoot "Matrix120-Keyboard-Wedge.ps1"
$launcherSource = Join-Path $PSScriptRoot "Datalogic-Launcher.cs"
$launcherPath = Join-Path $PSScriptRoot "Datalogic-Launcher.exe"
$powershell = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"

# Stop an existing task before replacing its launcher executable.
$existingTask = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
if ($existingTask) {
    Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    for ($attempt = 0; $attempt -lt 15; $attempt++) {
        Start-Sleep -Seconds 1
        $existingTask = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
        if (-not $existingTask -or $existingTask.State -ne "Running") { break }
    }
    if ($existingTask -and $existingTask.State -eq "Running") {
        throw "The existing task is still running. Stop it in Task Scheduler and run this installer again."
    }
}

if (-not (Test-Path -LiteralPath $launcherSource)) { throw "Launcher source is missing: $launcherSource" }
$launcherCode = Get-Content -LiteralPath $launcherSource -Raw
$stagedLauncher = Join-Path $PSScriptRoot ('Datalogic-Launcher-' + [guid]::NewGuid() + '.exe')
try {
    Add-Type -TypeDefinition $launcherCode -OutputType WindowsApplication -OutputAssembly $stagedLauncher -ErrorAction Stop
    if (Test-Path -LiteralPath $launcherPath) {
        [IO.File]::Replace($stagedLauncher, $launcherPath, [NullString]::Value)
    } else {
        [IO.File]::Move($stagedLauncher, $launcherPath)
    }
} finally {
    if (Test-Path -LiteralPath $stagedLauncher) { Remove-Item -LiteralPath $stagedLauncher -Force }
}

$arguments = "`"$powershell`" `"$bridgePath`" `"$PortName`" 460800 750"

$action = New-ScheduledTaskAction -Execute $launcherPath -Argument $arguments -WorkingDirectory $PSScriptRoot
$windowsIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
$userSid = $windowsIdentity.User
$userIdentity = [string]$windowsIdentity.Name
if ([string]::IsNullOrWhiteSpace($userIdentity) -or $userIdentity -notmatch '\\') {
    try { $userIdentity = $userSid.Translate([Security.Principal.NTAccount]).Value }
    catch { throw "Could not resolve the current interactive Windows account for the scheduled task: $($_.Exception.Message)" }
}
if ([string]::IsNullOrWhiteSpace($userIdentity) -or $userIdentity -notmatch '\\') {
    throw "The current Windows account did not resolve to a domain-qualified identity; refusing to register a task for an ambiguous account."
}
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $userIdentity
$principal = New-ScheduledTaskPrincipal -UserId $userIdentity -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet `
    -MultipleInstances IgnoreNew `
    -RestartCount 3 `
    -RestartInterval (New-TimeSpan -Minutes 1) `
    -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -StartWhenAvailable

Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description "Types Matrix120 card reads into the active application for the signed-in user." -Force | Out-Null
$registeredTask = Get-ScheduledTask -TaskName $taskName -ErrorAction Stop
$registeredPrincipal = [string]$registeredTask.Principal.UserId
function Get-DatalogicAccountSid([string]$accountName) {
    try { return (New-Object Security.Principal.NTAccount($accountName)).Translate([Security.Principal.SecurityIdentifier]).Value }
    catch { return $null }
}
function Resolve-DatalogicTaskIdentitySid([string]$candidate, [string]$authority, [string]$operatorName) {
    if ([string]::IsNullOrWhiteSpace($candidate)) { return $null }
    if ($candidate -match '^S-\d-') { return $candidate }
    if ($candidate -notmatch '\\') {
        if ($candidate -ine $operatorName) { return $null }
        $candidate = "$authority\$candidate"
    }
    return Get-DatalogicAccountSid $candidate
}
$identitySeparator = $userIdentity.IndexOf('\')
$expectedAuthority = $userIdentity.Substring(0, $identitySeparator)
$expectedOperatorName = $userIdentity.Substring($identitySeparator + 1)
$registeredSid = Resolve-DatalogicTaskIdentitySid $registeredPrincipal $expectedAuthority $expectedOperatorName
$registeredTriggers = @($registeredTask.Triggers)
$registeredTriggerUser = if ($registeredTriggers.Count -eq 1) { [string]$registeredTriggers[0].UserId } else { '' }
$registeredTriggerType = if ($registeredTriggers.Count -eq 1) { [string]$registeredTriggers[0].CimClass.CimClassName } else { '' }
$registeredTriggerSid = Resolve-DatalogicTaskIdentitySid $registeredTriggerUser $expectedAuthority $expectedOperatorName
if ($registeredSid -cne $userSid.Value -or $registeredTask.Principal.LogonType -ne 'Interactive' -or
    $registeredTriggers.Count -ne 1 -or $registeredTriggerType -notmatch 'LogonTrigger' -or $registeredTriggerSid -cne $userSid.Value) {
    throw "Task Scheduler registered '$taskName' with an unexpected identity or trigger. Expected interactive '$userIdentity' ($($userSid.Value)); actual principal='$registeredPrincipal', logonType='$($registeredTask.Principal.LogonType)', triggerType='$registeredTriggerType', triggerUser='$registeredTriggerUser'."
}
Start-ScheduledTask -TaskName $taskName
$taskState = (Get-ScheduledTask -TaskName $taskName -ErrorAction Stop).State
Write-Host "Task installed for $userIdentity on $PortName. The no-console launcher starts PowerShell without creating a console window. Start requested; Task Scheduler may take a moment to launch it."
Write-Host "Task Scheduler state reported now: $taskState (this does not confirm the serial connection)."
Write-Host "Task: $taskName"
