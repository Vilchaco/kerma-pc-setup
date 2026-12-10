# Sandbox component cleanup

The cleanup pilot is available only on Sandbox 01 (`SBX01`). Setup copies a separate elevated, interactive PowerShell entry point to `C:\ProgramData\Kerma\clean\Kerma-Clean.ps1`. It never runs cleanup as part of normal setup, updates, scheduled tasks, or dashboard actions.

Configure the password once from an elevated PowerShell console on Sandbox 01:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ProgramData\Kerma\clean\Kerma-Clean.ps1" -SetPassword
```

Then run cleanup manually:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ProgramData\Kerma\clean\Kerma-Clean.ps1"
```

The password is entered through a masked prompt, must be at least 12 characters, and is stored only as a salted PBKDF2-SHA256 verifier under an Administrators/SYSTEM-only ACL. Cleanup shows the exact plan and requires typing `CLEAN SBX01`. It accepts only the real machine name, local protected Sandbox identity, an elevated interactive console, and protected non-reparse paths.

Only explicitly allowlisted WinGet packages freshly installed through Kerma Setup as a machine install can be removed. The ownership ledger is written only when WinGet confirmed the package was absent before install, the machine-scope install succeeded without upgrade, exactly one new matching uninstall registration appeared, and WinGet lists the machine package afterward. Pre-existing installs, updates, ambiguous registrations, non-machine installs, and packages installed before this pilot are skipped. Before uninstalling, the tool matches the recorded uninstall identity and machine scope again; it retains each ledger entry until WinGet returns the exact not-found code and the recorded registration is gone. Partial failure stops with a nonzero result and can be retried.

The tool may also remove the exact `Kerma - Status` scheduled task only if it has one PowerShell action with the expected collector path. It archives the collector script first. It retains panel keys, status history/logs, Setup logs, configuration, backups, RustDesk, Kerma Remote, the Scarlett agent, user data, network/firewall settings, and unrelated scheduled tasks. This pilot does not attempt a general rollback or uninstall software without fresh ownership proof.
