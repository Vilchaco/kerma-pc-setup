# =====================================================================
#  Installs Windows updates with the Windows Update Agent API. Launched by
#  sections\19-ActualizarWindows.ps1 in its own process, so a stuck update
#  can not freeze the setup. ASCII only.
#
#  -Scope All       every quality update (first setup of a PC)
#  -Scope Critical  security, critical and Defender ones (PC already in use)
#  Never: drivers, feature upgrades (a new Windows version), previews and
#  optional updates.
#
#  Log lines:  FOUND n | START i/n title | OK title | FAIL code title |
#              ERROR text | DONE ok fail reboot pending
# =====================================================================
param([ValidateSet('All', 'Critical')][string]$Scope = 'Critical', [Parameter(Mandatory = $true)][string]$Log, [switch]$ListOnly)
$ErrorActionPreference = 'Stop'

function Out-Log([string]$t) { [IO.File]::AppendAllText($Log, $t + "`r`n", (New-Object Text.UTF8Encoding($false))) }

$Upgrades = '3689bdc8-b205-4af4-8d4a-a63924c5e9d5'
$Urgent   = @('0fa1201d-4330-4fa8-8ae9-b877473b6441',   # Security Updates
              'e6cf1350-c01b-414d-a61f-263d14d133b4',   # Critical Updates
              'e0789628-ce08-4437-be74-2495b842f43b')   # Definition Updates (Defender)

function Test-Wanted($u) {
    if ($u.Type -ne 1 -or $u.BrowseOnly -or $u.IsHidden) { return $false }       # 1 = software, 2 = driver
    if ($u.InstallationBehavior.CanRequestUserInput) { return $false }
    if ($u.Title -match '(?i)\bpreview\b|feature update|vista previa|actualizaci.n de caracter.sticas') { return $false }
    $ids = @($u.Categories | ForEach-Object { ([string]$_.CategoryID).ToLowerInvariant() })
    if ($ids -contains $Upgrades) { return $false }
    if ($Scope -eq 'All') { return $true }
    if (@('Critical', 'Important') -contains [string]$u.MsrcSeverity) { return $true }
    return [bool]@($ids | Where-Object { $Urgent -contains $_ }).Count
}

$ok = 0; $fail = 0; $reboot = $false; $tried = @{}
try {
    $session = New-Object -ComObject Microsoft.Update.Session
    $session.ClientApplicationID = 'Kerma PC Setup'
    $installer = $session.CreateUpdateInstaller()
    for ($i = 0; $i -lt 20 -and $installer.IsBusy; $i++) { Start-Sleep -Seconds 15 }
    if ($installer.RebootRequiredBeforeInstallation) { Out-Log 'DONE 0 0 True REBOOTFIRST'; exit 0 }

    # a second round: some updates only show up once the first ones are in
    for ($round = 1; $round -le 2; $round++) {
        $found = $session.CreateUpdateSearcher().Search('IsInstalled=0 and IsHidden=0')
        $list = @($found.Updates | Where-Object { (Test-Wanted $_) -and -not $tried.ContainsKey([string]$_.Identity.UpdateID) })
        if ($round -eq 1 -or $list.Count) { Out-Log "FOUND $($list.Count)" }
        if ($ListOnly) { foreach ($u in $list) { Out-Log "LIST $($u.Title)" }; break }
        if (-not $list.Count) { break }
        $n = 0
        foreach ($u in $list) {
            $n++
            $tried[[string]$u.Identity.UpdateID] = $true
            Out-Log "START $n/$($list.Count) $($u.Title)"
            try {
                if (-not $u.EulaAccepted) { $u.AcceptEula() }
                $one = New-Object -ComObject Microsoft.Update.UpdateColl
                [void]$one.Add($u)
                if (-not $u.IsDownloaded) {
                    $dl = $session.CreateUpdateDownloader(); $dl.Updates = $one
                    $d = $dl.Download()
                    if (@(2, 3) -notcontains [int]$d.ResultCode) { throw ('download 0x{0:X8}' -f $d.HResult) }
                }
                $installer = $session.CreateUpdateInstaller(); $installer.Updates = $one
                $r = $installer.Install()
                if ($r.RebootRequired) { $reboot = $true }
                # 2 = succeeded, 3 = succeeded with errors
                if (@(2, 3) -contains [int]$r.ResultCode) { $ok++; Out-Log "OK $($u.Title)" }
                else { $fail++; Out-Log ('FAIL 0x{0:X8} {1}' -f $r.GetUpdateResult(0).HResult, $u.Title) }
            } catch { $fail++; Out-Log "FAIL $(($_.Exception.Message -replace '\s+', ' ').Trim()) | $($u.Title)" }
        }
    }
    Out-Log "DONE $ok $fail $reboot"
    exit 0
} catch {
    Out-Log "ERROR $(($_.Exception.Message -replace '\s+', ' ').Trim())"
    exit 1
}
