# Sandbox component cleanup

The cleanup pilot is restricted to Sandbox 01 (`SBX01`) and is always started manually from an elevated PowerShell console. Setup copies the tool to `C:\ProgramData\Kerma\clean\Kerma-Clean.ps1`; it never runs as part of setup, updates, scheduled tasks, or the dashboard.

Configure a password once:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ProgramData\Kerma\clean\Kerma-Clean.ps1" -SetPassword
```

Run cleanup:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ProgramData\Kerma\clean\Kerma-Clean.ps1"
```

The masked password must be at least 12 characters and is stored as a salted PBKDF2-SHA256 verifier under an Administrators/SYSTEM-only ACL. Schema 1 credentials from older releases must be replaced by running `Kerma-Clean.ps1 -SetPassword` once; cleanup refuses to verify or use them. A valid schema 2 password cannot be overwritten by `-SetPassword`. The tool checks the machine name, protected local SBX01 identity, elevation, interactive console, and protected control files. It displays a concrete plan, requires `CLEAN SBX01`, for recognized WinGet applications without an install ledger it additionally requires `QUITAR APPS SBX01`. PawnIO is reported separately and is removed with the vendor uninstaller. Those entries are labeled `[sin registro de instalación de Kerma Setup]`; only exact allowlisted machine-scope package IDs are eligible. RustDesk and Dealer App are excluded.

The plan can remove exact known Kerma components when their expected locations/actions are present: Kerma Remote, the Scarlett reset agent task/helpers, status collection registration/key and collector, time sync task/helper, temperature provider folder, HDMI Mirror only when its Kerma marker is present, the OBS plugin folders, Datalogic bridge, specific Sandbox startup tasks/files other than Dealer App, and the allowlisted WinGet apps. Recursive paths are rejected if they contain reparse points. Tasks are matched by exact task name and expected action path before removal. Apps are checked again against WinGet and their uninstall registration before and after uninstallation. Partial failures return a nonzero exit and leave control credentials/evidence so cleanup can be retried.

RustDesk, Dealer App files/task, network adapter/IP configuration, firewall rules, Sandbox identity, cleanup password, and cleanup logs/backups are preserved. No broad Windows settings rollback is attempted because the setup does not keep a complete trusted before-state for those settings. This tool also does not remove Windows inbox apps, shared runtimes, user-created data, unknown software, or unrecognized component paths. PawnIO is reported as requiring a separate manual vendor uninstall. The cleanup does not execute its uninstaller because the setup has not validated its reboot behavior or ownership on shared PCs; cleanup reports this as incomplete until it is handled manually. The status panel's remote record is not deleted from the server; removing the local status key only stops future authenticated reports.

## Update Sandbox 01 while connected remotely

For an interactive setup run that must preserve the current remote session, use `-KeepRemoteAccess` explicitly:

```powershell
.\Kerma-PCSetup.bat -PC SBX01 -Lang es -Mode Manual -KeepRemoteAccess
```

This option is restricted to an explicit `SBX01` selection in Manual mode. It leaves the network adapter/IP, IP Tracker firewall rule, network and power tuning, computer/account rename, automatic-login changes, and RustDesk installation/configuration untouched. It also excludes RustDesk from the program install/update list and suppresses the final restart; reboot manually only after the remote work is finished. Other selected setup components still run and may change software or user settings, so review each manual prompt. The option does not make a remote session immune to power, Windows Update, or other external interruptions. Without the switch, Setup follows its normal profile behavior.

To check targets without removing anything, run the same script with `-Preview`. Preview still verifies the password and the Sandbox 01 identity. The plan includes both Sandbox user tasks and the matching `C:\ProgramData\Kerma\wallpaper` and `streamdeck` staging folders. Removal stops the tasks first and keeps a staging folder if a related task still exists. The operator's profile data and backups stay in place.

Cleanup exits with code 2 when only manual PawnIO removal remains. Code 1 indicates an error or a retryable incomplete item. The console and log identify manual work separately.
