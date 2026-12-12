# Kerma PC Setup

[![Lint](https://github.com/Vilchaco/kerma-pc-setup/actions/workflows/lint.yml/badge.svg)](https://github.com/Vilchaco/kerma-pc-setup/actions/workflows/lint.yml)
[![Última versión](https://img.shields.io/badge/descargar-%C3%BAltima%20versi%C3%B3n-2ea44f)](https://github.com/Vilchaco/kerma-pc-setup/releases/latest)

Script para dejar listo un PC del casino de Kerma Games en unos minutos: mesas de juego, PC de supervisores y PC del despacho. Pregunta paso a paso, valida cada dato y deja un registro de todo lo que cambia.

## Instalar en un PC nuevo con una línea

1. Conecta el PC a internet.
2. Abre **PowerShell**: clic derecho en el botón de Inicio y **Terminal** o **Windows PowerShell**.
3. Escribe esta línea y pulsa Enter:

```powershell
irm https://kermasetup.netlify.app | iex
```

`kermasetup.netlify.app` solo redirige a [bootstrap.ps1](bootstrap.ps1) en `main`, así que nunca hay que volver a desplegarlo. La línea larga equivalente es:

```powershell
irm https://raw.githubusercontent.com/Vilchaco/kerma-pc-setup/main/bootstrap.ps1 | iex
```

Desde **CMD** la línea es esta:

```bat
powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol='Tls12'; irm https://kermasetup.netlify.app | iex"
```

El script se descarga en `C:\KermaSetup\app`, pide permisos de administrador y empieza. Responde a cada sección y reinicia al final.

> **Seguridad.** Esa línea ejecuta como administrador lo que haya en este repositorio. Cualquiera con permiso de escritura en él decide lo que se instala en los PCs de la empresa. Revisa con cuidado quién tiene ese permiso.

## Acceso remoto con RustDesk

Los PCs se conectan entre sí con RustDesk por **IP directa** dentro de la red de la oficina, en el puerto 21118, sin pasar por servidores externos. La configuración es el trabajo de David, [Kerma RustDesk](https://github.com/restidavid/kerma-rust), copiado en `src/rustdesk` con la versión anotada en `VERSION.txt`.

| Tipo de PC | Modo | Qué hace |
|---|---|---|
| Mesas y oficina | CLIENT | Acepta conexiones con la contraseña común, sin que nadie acepte en pantalla. |
| Supervisores | MASTER | Lleva en Favoritos la lista de equipos y tiene la contraseña guardada para conectarse. |
| Master Control Room | MASTER | Igual que los supervisores: los técnicos entran a las mesas desde aquí. |

> **La contraseña común es la única llave de las mesas.** Con ella, cualquiera dentro de la red puede tomar el control de una mesa en juego sin aviso previo. Usa una contraseña larga, que la conozcan pocas personas, y cámbiala cuando alguien deje el equipo. Para cambiarla, vuelve a pasar el script con la nueva contraseña en todos los PCs.

La lista de equipos del MASTER se mantiene en el repositorio de David, en `Equipos.ejemplo.csv`. El script la lee al configurar cada MASTER, así que basta con actualizarla allí y volver a pasar el script en los MASTER. Para eso su repositorio tiene que ser público: solo contiene nombres e IPs, sin contraseñas. Mientras sea privado, el script usa las IPs de `src/config/inventario.psd1`, más `ExtraPeers` de `src/config/ajustes.psd1`.

## Card Scanner Datalogic Matrix 120

En las PCs con Card Scanner, **Arranque de apps** instala Datalogic v2 para **COM3** en la carpeta local del operador y crea la tarea **Datalogic Matrix120 Keyboard Wedge**. Ejecuta Setup desde esa cuenta y cierra cualquier puente anterior, DL.CODE u otra aplicación que use el puerto serie. La tarea se ejecuta en la sesión del operador y usa el lanzador sin consola.

Para verificarlo, reinicia en mantenimiento, inicia sesión con la cuenta operadora y escanea en el Bloc de notas. Debe aparecer el código seguido de Enter. Si el lector no responde, consulta **%LOCALAPPDATA%\Kerma\Datalogic v2\Matrix120-Keyboard-Wedge.log**.

## Panel de estado

Abre **[kermasetup.netlify.app/estado](https://kermasetup.netlify.app/estado)** desde cualquier navegador e introduce el PIN del panel. El PIN lo tiene quien mantiene el script, y se cambia en Netlify, en la variable `STATUS_PIN` del sitio `kermasetup`.

Cada PC registrado envía su estado cada 5 minutos: hora, apps, disco, red, equipo y tareas. Un PC que deja de reportar está apagado o sin red. Al configurar un PC, la sección *Panel de estado* pide el PIN una sola vez y lo cambia por una clave propia del PC. El PIN no se guarda en el PC.

El panel muestra la última lectura de **CPU Package** en la tarjeta de la PC. En **Resumen → Equipo** muestra el máximo observado y el promedio de las últimas 24 horas. Ambos se calculan con una lectura válida por intervalo de cinco minutos.

Al configurar el panel de estado en una PC de mesa o con el perfil MCR, Setup instala **PawnIO 2.2.0** y **LibreHardwareMonitor v0.9.6** para .NET Framework. Usa las descargas oficiales con versiones y SHA-256 fijos, conserva un PawnIO compatible ya instalado y usa el instalador silencioso sin reiniciar por su cuenta. Si el instalador requiere reiniciar, Setup lo indica al final. La biblioteca queda en `C:\Program Files\Kerma-LibreHardwareMonitor-0.9.6` y la lee `Kerma - Status` como `SYSTEM`. BJ03 conserva compatibilidad con su carpeta piloto. Si el proveedor falla o el sensor no está disponible, la PC sigue reportando los demás datos. [PawnIO](https://github.com/namazso/PawnIO.Setup/releases/tag/2.2.0) · [LibreHardwareMonitor](https://github.com/LibreHardwareMonitor/LibreHardwareMonitor/releases/tag/v0.9.6)

Telegram usa **CPU Package**. Por defecto, envía un aviso cuando dos reportes válidos, separados por al menos cinco minutos, alcanzan 85 °C o más. El umbral se configura con `ALERT_CPU_TEMP_C` en Netlify. La recuperación requiere una lectura válida al menos 5 °C por debajo del umbral.

Para ver lo mismo en el propio PC, sin enviar nada y sin cambiar nada:

```bat
Kerma-PCSetup.bat -Check
```

## Registrar Scarlett en Kerma MCR

En modo Automático, las mesas requieren Ethernet conectado para asignar la IP fija. Las mesas marcadas como `Wi-Fi` en el inventario, como Sandbox 01, conservan esa selección. Setup incluye Focusrite Control 2 en los programas del perfil de mesa aunque la interfaz USB todavía esté desconectada.

El nombre que eliges al inicio determina la clave de Setup que se envía a MCR. Por ejemplo, **Blackjack 04** envía **`BJ04`**. Guarda esa clave exacta y la IP reservada en **Scarlett → Alta automática** del MCR interno. Para una PC nueva, la aprobación por huella sigue disponible en MCR mientras Setup consulta en modo Automático.

El perfil de mesa instala el agente Scarlett para que arranque con Windows, incluso antes de iniciar sesión. En el MCR de la red interna, un administrador guarda una asignación en **Scarlett → Alta automática** con la mesa del catálogo, la clave de Setup y la IP reservada del PC. Al ejecutar Setup en esa PC, una instalación con el token Scarlett existente se confirma automáticamente.

En una PC nueva o de reemplazo, Setup muestra una huella. El administrador actualiza las solicitudes en el mismo diálogo, compara la huella y aprueba. En modo Manual, al aparecer la huella puedes esperar hasta 90 segundos o continuar con el alta pendiente. En Automático, Setup consulta la aprobación durante un máximo de 90 segundos. Si Setup ya continuó, vuelve a ejecutar el paso de Scarlett después de aprobar. Para usar una invitación explícita como alternativa, proporciona el código mediante la variable de entorno `KERMA_MCR_SCARLETT_INVITATION` del proceso que ejecuta Setup.

En Setup interactivo para una mesa, elige **Instalar / actualizar** u **Omitir** en **Antes de empezar** en modo Automático o en **Configuración** en modo Manual. Con `-Unattended`, Setup instala o actualiza el agente directamente. Si el agente ya tiene una ficha local y conserva la misma clave e IP del perfil, Setup actualiza el agente, comprueba su respuesta local y conserva el registro sin contactar a MCR. Si cambia la clave o la IP, actualiza primero la asignación en MCR. Con una invitación explícita, Setup vuelve a solicitar el alta.

Setup y `Diagnosticar-MCR.bat` validan la vigencia, el nombre y la huella SHA-256 exacta del certificado presentado por `https://192.168.3.254` en las solicitudes de alta de Scarlett. La confianza se limita a esas solicitudes. Al renovar el certificado de MCR, actualiza la huella en `src/lib/ScarlettMcrHttp.ps1` y distribuye el paquete actualizado.

Ejecuta `Diagnosticar-MCR.bat` desde el paquete extraído para verificar TLS. La prueba sin credenciales debe recibir HTTP `400`. Si instalaste el certificado de la versión piloto en **Equipo local**, revisa si otros clientes internos dependen de él y retira únicamente esa entrada de **Raíz** con `certlm.msc` una vez migrados. La huella que muestra Windows para identificar la entrada es `5B95F638AE8FFA80E781299A6DFEAE483E1ECE1D`.

La regla del agente acepta conexiones al puerto TCP 8765 desde `192.168.3.254`. El botón de reinicio de MCR, Companion y el panel de Setup usan la misma rutina local.

## Pasos manuales en la BIOS

El script no puede cambiar la BIOS. Hazlo una vez en cada PC:

- **Encendido tras un corte de luz.** Suele llamarse *Restore on AC Power Loss* o *AC Recovery*. Ponlo en *Power On*, para que el PC arranque solo cuando vuelve la luz.
- **Encendido por red.** Suele llamarse *Wake on LAN* o *Power On by PCI-E*. Actívalo si queréis encender los PCs a distancia. El script ya lo deja preparado en Windows.

## Descargar el zip

También puedes descargar la **[última versión](https://github.com/Vilchaco/kerma-pc-setup/releases/latest)** a mano. El zip está en el apartado **Assets** de la release. Las notas de cada versión están en [CHANGELOG.md](CHANGELOG.md).

## Uso con el zip

1. Copia el zip al PC con Windows, por ejemplo con un USB.
2. Clic derecho en el zip, **Propiedades**, marca **Desbloquear** y acepta. Sin esto Windows puede bloquear el script por venir de internet.
3. Clic derecho en el zip y **Extraer todo**. No lo ejecutes desde dentro del zip, porque así no puede recordar las rutas de las apps.
4. Doble clic en `Kerma-PCSetup.bat`. Acepta el aviso de permisos de administrador.

## Al empezar: idioma, modo y PC

El script pregunta tres cosas:

1. **Idioma:** español o English.
2. **Modo:**
   - **Automático.** Aplica el perfil del PC sin preguntar. Al principio pide solo lo que no puede saber: la contraseña de RustDesk, el PIN del panel, la IP si no la conoce y dónde están los programas que no instala, como la Dealer App o el scanner. Después puedes dejar el PC trabajando y volver al final para reiniciar.
   - **Manual.** Pregunta en cada sección. El valor que se ofrece por defecto es el del perfil.
   - **Revisión.** Muestra el estado del PC y no cambia nada.
3. **Qué PC es,** de la lista del inventario. Para un equipo que no está en la lista, como el de la Office Manager, elige **Otro PC**: el script pide su nombre y su tipo, y propone el resto.

En modo Manual, la sección del fondo deja escribir el nombre que aparece en la imagen. Con `|` se parte en dos líneas.

El script trabaja por fases y termina con una comprobación del estado real del PC y un resumen de lo que ha cambiado:

| Fase | Contenido |
|---|---|
| 0. Comprobaciones | Permisos, internet y lista de IPs de David |
| 1. Sistema base | Hora, nombres, inicio de sesión, red, Windows Update |
| 2. Limpieza y ajustes | Ajustes del PC, apps preinstaladas |
| 3. Programas | Instalar y actualizar |
| 4. Configuración | RustDesk, audio, programas, arranque de apps, fondo |
| 5. Vigilancia | Panel de estado |
| 6. Final | Comprobación, resumen y reinicio |

Si una sección falla, lo avisa en rojo, lo anota en el resumen y sigue con la siguiente.

Lleva la carpeta extraída en el USB de mesa en mesa. Las rutas de las apps que elijas en la primera se ofrecen solas en las siguientes.

## Qué hace

| Sección | Qué hace |
|---|---|
| Elegir PC | Define el nombre, el usuario y las apps de ese equipo. |
| Fecha y hora | Pone la hora de Monterrey y mantiene el reloj sincronizado con internet: cada hora, al encender y una vez al día. Las cuentas atrás de la Dealer App dependen de ello. |
| Renombrar | Cambia el nombre del equipo, el usuario y el nombre completo al estándar. Es opcional. |
| Login | Quita la contraseña para que arranque directo al escritorio tras un apagón, o guarda la contraseña para el auto-login. |
| Windows Update | Solo manual, desactivado del todo, o restaurar las actualizaciones automáticas. |
| Red | Muestra los adaptadores y pone una IP fija o vuelve a DHCP. Solo hay que teclear la IP. |
| Ajustes del PC | Pantalla siempre encendida, sin suspensión, USB sin ahorro de energía, sin notificaciones ni salvapantallas. Barra de tareas sin búsqueda, Vista de tareas, Widgets ni Reanudar. Red con encendido remoto y sin ahorro de energía. |
| Quitar apps preinstaladas | Quita Solitario, Xbox, Teams, apps de Bing, Candy Crush y similares, Microsoft 365 de prueba y OneDrive, en todos los tipos de PC. |
| Instalar programas | Instala los programas de ese tipo de PC y, si ya están, los actualiza cuando hay versión nueva (winget, GitHub o Bitfocus). Chrome se actualiza solo; RustDesk, Alt Denoiser e iVMS-4200 se quedan en su versión. |
| Acceso remoto | Configura RustDesk por IP directa: CLIENT en mesas, MASTER en supervisores. |
| Configuración de programas | Aplica la configuración guardada de HDMI Mirror, OBS y Stream Deck, y el tema Kerma de OBS. El perfil de Stream Deck se sustituye si cambia en el repositorio (con copia del anterior en `C:\KermaSetup\backup`). |
| Kerma Remote | En las mesas: recibe en el puerto 10010 las órdenes del Companion central (servidor 192.168.3.254), al que van los Stream Deck de los supervisores, y las pega en la Dealer App. Solo acepta las órdenes de la lista de su juego, solo desde el servidor y con la clave común, que el setup toma del panel. |
| Companion Satellite | En los PCs de supervisor: conecta su Stream Deck al Companion central (192.168.3.254, puerto 16622). En el Companion central, en *Surfaces*, a cada Stream Deck nuevo hay que ponerle la página 5 (SUPERVISOR) como página de inicio. |
| Autoarranque | Crea una tarea por app para que se abra al iniciar sesión, con su retardo y maximizada si se quiere. OBS arranca sin el aviso de modo seguro aunque se haya cerrado mal, y sin el aviso de actualizaciones. En las mesas, la Dealer App se abre la última, tras la pantalla «PREPARING THE TABLE», cuando las demás apps están listas. |
| Audio | Quita los sonidos de Windows y pone la Scarlett como micrófono y salida predeterminados. |
| Fondo de pantalla | El mismo fondo de Kerma en todos los PCs, con una tarjeta: tipo de PC en su color, nombre, IP y nombre de equipo. |
| Panel de estado | Registra el PC en el panel web y envía su estado cada 5 minutos. |
| Resumen | Lista todo lo que ha cambiado y ofrece reiniciar. |

## Tipos de PC

| Tipo | PCs | Comportamiento |
|---|---|---|
| Mesa | Ruleta, Blackjack, Baccarat, Craps | Sin contraseña y actualizaciones manuales. Instala Chrome, RustDesk, Stream Deck, HDMI Mirror, OBS, atkAudio y Alt Denoiser, con el perfil de Stream Deck de su juego y Kerma Remote. Configura el autoarranque de Dealer App y, en blackjack, del Card Scanner, que se instalan a mano. **Sandbox 01** (training room, Wi-Fi) es una mesa con todos los juegos: lleva los perfiles de Stream Deck de todas las mesas, con una pantalla principal para elegir la mesa, y todas sus órdenes de Kerma Remote. |
| Supervisor | Supervisor 01 y 02 | Recomienda mantener la contraseña y las actualizaciones automáticas. Instala Chrome, RustDesk y Companion Satellite, que arranca con Windows y conecta su Stream Deck al Companion central. Sin la app de Stream Deck de Elgato. IPs 192.168.0.200 y .202. |
| Oficina | PC de Hector | Igual que una mesa, pero instala Chrome y RustDesk, y su app de inicio es el programa de cámaras. |

En cualquier PC con una Focusrite conectada se instala también Focusrite Control 2.

## Programas

| Programa | De dónde sale |
|---|---|
| Google Chrome | winget, `Google.Chrome` |
| RustDesk | Última release de [rustdesk/rustdesk](https://github.com/rustdesk/rustdesk) |
| Stream Deck | winget, `Elgato.StreamDeck` |
| HDMI Mirror | Última release de [Vilchaco/kerma-hdmi-mirror](https://github.com/Vilchaco/kerma-hdmi-mirror) |
| OBS Studio | winget, `OBSProject.OBSStudio` |
| atkAudio, VST3 en OBS | Última release de [atkAudio/PluginForObsRelease](https://github.com/atkAudio/PluginForObsRelease), versión portátil |
| Focusrite Control 2 | winget, `FocusriteAudioEngineeringLtd.FocusriteControl2`. Para las Scarlett Solo de tercera generación. |
| Plugins VST3 | Carpeta [assets/vst3](assets/vst3/README.md) |

Si WinGet falla al descargar el runtime x86 de Visual C++ que requiere Focusrite (código `0x8A150110`), Setup valida e instala el redistribuible oficial de Microsoft y vuelve a intentar Focusrite. En PCs sin salida al dominio de Microsoft, se puede preparar el instalador oficial x86 y definir `KERMA_VCREDIST_X86_PATH` con su ruta antes de ejecutar Setup. El archivo se copia a una carpeta temporal protegida y se valida firma y versión de Microsoft antes de ejecutarlo. No se busca automáticamente en Documentos ni dentro del paquete. Si el runtime pide reiniciar, Focusrite queda aplazado hasta la siguiente ejecución después del reinicio.

Los programas de cada tipo de PC están en `src/config/perfiles.psd1`.

## Desde la línea de comandos

Abre una consola en la carpeta del script:

```bat
Kerma-PCSetup.bat -Lang es -Mode Auto -PC BJ01
Kerma-PCSetup.bat -PC BJ01 -Unattended -RustDeskPassword ... -PanelPin ... -Restart
Kerma-PCSetup.bat -Check
Kerma-PCSetup.bat -ValidateConfig
```

- `-Lang` y `-Mode` saltan los menús de idioma y de modo. `-PC` salta el de elegir PC.
- `-Unattended` no pregunta nada. Las contraseñas van como parámetros y la red solo se configura si se conoce la IP.
- `-Check` es el modo revisión.
- `-ValidateConfig` comprueba la configuración y muestra el plan de cada PC. GitHub lo ejecuta en cada cambio.

## Configuración

No hace falta tocar código. Todo está en `src/config`:

| Archivo | Qué contiene |
|---|---|
| `inventario.psd1` | Cada PC: clave, grupo, nombre, perfil, nombre de equipo y de usuario, juego, si usa scanner e IP de respaldo. **Para añadir un PC, copia un bloque y cambia sus datos.** |
| `perfiles.psd1` | Qué se hace en cada tipo de PC: inicio de sesión, Windows Update, ajustes, limpieza, programas, modo de RustDesk, apps que arrancan, fondo y panel. |
| `programas.psd1` | De dónde sale cada programa, cómo arranca cada app y qué apps preinstaladas se quitan. |
| `ajustes.psd1` | Hora, valores de red, RustDesk, audio, panel y tema de OBS. |

La configuración de los propios programas, como escenas de OBS, perfiles de Stream Deck o fondos, va en la carpeta [assets](assets/README.md).

El código está en `src/Kerma-PCSetup.ps1`, que organiza las fases, en `src/sections`, una sección por archivo, y en `src/lib`, las funciones comunes. Los scripts con tildes se guardan como UTF-8 con BOM, para que Windows PowerShell 5.1 los lea bien. La comprobación de GitHub rechaza tildes sin BOM.

## Qué deja en cada PC

| Ruta o elemento | Para qué |
|---|---|
| `C:\KermaSetup\app\<versión>\` | El script descargado con la línea de instalación. |
| `C:\KermaSetup\downloads\` | Los instaladores descargados. |
| `C:\Kerma\HdmiMirror\` | HDMI Mirror y su configuración. |
| `C:\KermaStartup\<equipo>\` | Un pequeño `.bat` por app con su retardo de arranque. En `startup\`, la pantalla de arranque de la mesa (script, logo, fuentes y `startup.json` con las apps a esperar). |
| Tareas `<equipo> - <App> Startup` | Abren cada app al iniciar sesión. |
| Tarea `Kerma - Time Sync` | Sincroniza la hora al encender y cada día. |
| `C:\ProgramData\Kerma\` | El script de sincronización de hora y su registro. También `Kerma-ScarlettReset.ps1`, que reinicia la Scarlett desde el panel y desde Companion, con su registro `scarlett.log` y el último resultado en `scarlett-last.json`. |
| `C:\KermaSetup\logs\` | Registro completo de cada ejecución del setup. |
| `app-paths.json` junto al script | Rutas de las apps recordadas para las siguientes mesas. |

## Si algo falla

- El script muestra los errores en rojo con el mensaje de Windows y sigue con las demás secciones.
- Abre una incidencia en **[Issues](https://github.com/Vilchaco/kerma-pc-setup/issues/new/choose)** con el formulario *Problema con el script* y pega el log más reciente de `C:\KermaSetup\logs`.

## Mantenimiento

Cómo publicar una versión nueva: [docs/PUBLICAR.md](docs/PUBLICAR.md).
