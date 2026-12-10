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
$userIdentity = "$env:USERDOMAIN\$env:USERNAME"
$userSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $userSid
$principal = New-ScheduledTaskPrincipal -UserId $userSid -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet `
    -MultipleInstances IgnoreNew `
    -RestartCount 3 `
    -RestartInterval (New-TimeSpan -Minutes 1) `
    -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -StartWhenAvailable

Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description "Types Matrix120 card reads into the active application for the signed-in user." -Force | Out-Null
Start-ScheduledTask -TaskName $taskName
$taskState = (Get-ScheduledTask -TaskName $taskName).State
Write-Host "Task installed for $userIdentity on $PortName. The no-console launcher starts PowerShell without creating a console window. Start requested; Task Scheduler may take a moment to launch it."
Write-Host "Task Scheduler state reported now: $taskState (this does not confirm the serial connection)."
Write-Host "Task: $taskName"
