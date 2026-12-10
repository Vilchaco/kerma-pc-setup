param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("Start", "Stop", "Uninstall")]
    [string]$Action
)

$ErrorActionPreference = "Stop"
$taskName = "Datalogic Matrix120 Keyboard Wedge"

switch ($Action) {
    "Start" { Start-ScheduledTask -TaskName $taskName }
    "Stop" { Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue }
    "Uninstall" {
        Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    }
}
Write-Host "$Action completed for task '$taskName'."
