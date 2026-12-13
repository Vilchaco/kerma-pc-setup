# Resumen de trabajo: Sandbox 01 (12 de diciembre de 2026)

Rama de trabajo: `codex/sandbox-integrated-test`. `main` y la versión general `v5.24.2` no se tocaron. No se creó ninguna release ni tag.
PC de prueba: Sandbox 01 (`KG-TBL-SBX-01`, clave `SBX01`).

## Objetivo

Probar un mecanismo de **actualización automática firmada** para Sandbox 01. Los cambios se publican en la rama, se firman en el Mac y el PC los aplica solo en pocos minutos, sin pasar Setup.

## 1. Actualizador de componentes aprobados

- El manifiesto `updates/sandbox/approved.json` y su firma `approved.sig` (RSA-SHA256) los descarga una tarea de SYSTEM.
- La firma se verifica **antes** de leer el manifiesto, y nada del manifiesto se ejecuta.
- Esquema 2 con componentes tipados. Tipos permitidos:
  - `status-collector` (release).
  - `wallpaper-template` (release).
  - `wallpaper-branch-template` (imagen desde la rama, con SHA-256 firmado).
  - `streamdeck-sandbox-layout` (solo datos: movimientos de botones).
- La tarea `Kerma - Sandbox Component Update` revisa **cada 10 minutos** (antes cada hora) y lanza directamente la tarea de usuario correspondiente.
- Latencia medida: unos 6–7 minutos entre publicar y ver el cambio aplicado (incluye ~5 min de caché de GitHub).
- Los firmadores están en `tools/sign-sandbox-branch-wallpaper.sh` y `tools/sign-sandbox-streamdeck-layout.sh` (Mac, OpenSSL).
- El PC debe estar inscrito con el certificado de mantenimiento (huella `C23E96CC…`).

## 2. Fondo de pantalla

- Componente de fondo desde la rama, sin release.
- Pruebas realizadas: fondo con texto "WALLPAPER TEST", luego "AUTO UPDATE TEST", y restauración de la imagen original. Todas verificadas en el PC.
- Corregido el permiso de los archivos de la carpeta intermedia (`icacls /reset`), que impedía leerlos al usuario.
- La tarea de usuario se lanza con `conhost.exe --headless`, así que no aparecen ventanas parpadeando.
- La IP de la tarjeta del fondo ya no sale la del Ethernet desconectado: solo se consideran adaptadores activos (en el aplicador y en `Get-PrimaryIPv4` de Setup).

## 3. Stream Deck

- Nuevo componente `streamdeck-sandbox-layout`: mueve botones del perfil `Sandbox` entre posiciones, con validación estricta (perfil fijo, columnas 0–4, filas 0–2, sin duplicados ni cadenas).
- Aplicador `Apply-SandboxStreamDeck.ps1`:
  - Copia de seguridad en `%LOCALAPPDATA%\Kerma\streamdeck-backup\<fecha>`.
  - Cierra Stream Deck, edita el perfil con escritura atómica y lo reabre.
  - Si algo falla, restaura solo las páginas modificadas.
- La tarea de usuario va en `RunLevel Highest`, porque Stream Deck arranca elevado y una tarea limitada no podía cerrarlo.
- Después de aplicar, la Dealer App se deja **maximizada, con foco y siempre encima**:
  - Se minimizan Stream Deck y las consolas abiertas.
  - Se reasserta el foco varias veces durante ~45 s.
  - Si el foco falla, el log indica qué ventana lo tiene.
- Corregidos dos fallos de Windows PowerShell 5.1: `[IO.File]::Replace` con `$null` ("The path is not of a legal form"), tanto en el aplicador como en el actualizador. Ahora usan un archivo de respaldo real o `[NullString]::Value`.
- **Pruebas en el PC:** layout 5.24.7 (subir iconos de juego), 5.24.8 (rollback), 5.24.9 a 5.24.12 (pruebas de foco). La última funciona: cierre y reapertura automáticos, Dealer App encima de todo.

### Rollback

Siempre disponible de dos formas:
1. Firmar el layout inverso (por ejemplo `"0,0>0,1 1,0>1,1 2,0>2,1 3,0>3,1"`), y se aplica igual que cualquier otro.
2. Restaurar a mano la copia de `%LOCALAPPDATA%\Kerma\streamdeck-backup\`.

## 4. Alertas del panel de estado

Alertas iniciales en la tarjeta de Sandbox 01:

| Alerta | Causa | Solución |
| --- | --- | --- |
| Kerma Remote no instalada | El perfil de mesa la espera | Sandbox no la usa: marca `NoRemote = $true` en `inventario.psd1` y `Get-RemoteCommands` la ignora |
| `NoRemote` no tenía efecto | `Config.ps1` no copiaba el campo al registro del PC | Añadido `NoRemote = [bool]$row.NoRemote` |
| HDMI Mirror (3 alertas) | Sandbox no tiene prompter | `Without = @('HdmiMirror')` en Sandbox 01 |
| Card Scanner sin tarea | El recolector solo enviaba tareas `Kerma - *` o `* Startup` | Se añade `Datalogic Matrix120 Keyboard Wedge` a las tareas informadas (`Kerma-Status.ps1`) |
| Card Scanner "cerrada" | `13-Panel.ps1` buscaba la tarea con `-TaskPath '\\'` y nunca la encontraba | Corregido a `'\'` |

Resultado: la tarjeta de Sandbox 01 queda en **"Bien"**, sin alertas.

## 5. Commits principales

Fondo y actualizador:
- `1bdd0ef` componente de fondo desde la rama.
- `2bcfc7b` reseteo de ACL.
- `e6a4026`, `ea1cb54` corrección de IP.
- `58688fb` sondeo cada 10 minutos.
- `108236f` tarea de fondo sin ventana.

Stream Deck:
- `a6e0821` firmador y documentación.
- `ad5ccc2` componente y aplicador.
- `cc18293` corrección de `File.Replace` en el aplicador.
- `b0e3f9d` corrección en el actualizador.
- `dacd423` tarea elevada.
- `c946477` log del cierre y reintento con `taskkill`.
- `39cd826`, `5d9e8f3`, `c4d6b5e`, `6323994`, `0aa3f34` foco de la Dealer App.

Alertas del panel:
- `9af07a5` `NoRemote`.
- `862f1e1` sin HDMI Mirror.
- `dccb9bc` tarea del escáner en el recolector.
- `024e608` `NoRemote` en `Config.ps1`.
- `256d4e7` `TaskPath` del escáner.

Aprobaciones firmadas del Stream Deck: 5.24.7, 5.24.8, 5.24.9, 5.24.10, 5.24.11 y 5.24.12.

## 6. Cómo se usa (referencia rápida)

1. En el Mac, desde `/tmp/kerma-sign`:
   `bash sign-sandbox-streamdeck-layout.sh <versión> <carpeta> <clave> <cert> ["col,fila>col,fila ..."]`
2. Copiar `approved.json` y `approved.sig` a `updates/sandbox/` en la rama y publicar.
3. En unos 10 minutos el PC lo aplica. Para forzarlo:
   `Start-ScheduledTask 'Kerma - Sandbox Component Update'`
4. Logs en el PC:
   - `C:\ProgramData\Kerma\component-updater\updater.log`
   - `%LOCALAPPDATA%\Kerma\streamdeck-apply.log`
   - `%LOCALAPPDATA%\Kerma\wallpaper-apply.log`

## 7. Pendiente

- `Kerma-Clean.ps1` aún no conoce las tareas `Kerma - Sandbox Wallpaper` y `Kerma - Sandbox Stream Deck`, ni las carpetas `ProgramData\Kerma\wallpaper` y `streamdeck`.
- Dejar la Dealer App siempre encima también en cada arranque de la mesa, no solo tras una actualización de layout.
- Antes de producción:
  - Ventana horaria de mantenimiento para el cierre de apps.
  - Despliegue por fases, empezando por una mesa piloto.
  - Ampliar el layout a otros perfiles además de `Sandbox`.
- El código de PowerShell no se pudo ejecutar en el entorno de desarrollo (no hay PowerShell): se validó leyéndolo y probándolo en Sandbox 01.
