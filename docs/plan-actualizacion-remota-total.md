# Plan: que un cambio publicado se aplique solo en el PC (sin correr el script)

Estado: **propuesta para decidir**, nada de esto esta implementado. Alcance inicial: solo Sandbox 01 (`SBX01`).
Rama de trabajo: `codex/sandbox-integrated-test`. `main` no se toca hasta que una fase este probada.

## 1. Objetivo

Hoy el actualizador firmado solo aplica cuatro cosas de datos (fondo, botones de Stream Deck, puente Datalogic, colector). Todo lo demas exige correr Setup en el PC.

El objetivo es que **lo que hace Setup se pueda ejecutar solo cuando se publica un cambio**, incluyendo:

- **Cambios de condiciones**, por ejemplo "Sandbox ahora si lleva HDMI Mirror" (hoy es `Without = @('HdmiMirror')` en `inventario.psd1`).
- **Instalar, actualizar y borrar software** (HDMI Mirror, OBS, Stream Deck, Chrome, plugins, Dealer App...).
- **Ajustes de Setup**: arranque de apps, audio, barra de tareas, configuracion de programas, fondo, panel.

## 2. Punto de partida (lo que ya existe)

- Actualizador SYSTEM cada 10 minutos con manifiesto firmado (RSA-SHA256), componentes en lista cerrada, tareas de usuario que aplican con copia y rollback.
- Setup ya es en gran parte **idempotente y declarativo**: `perfiles.psd1`, `inventario.psd1` y `programas.psd1` describen que lleva cada PC. Tiene `-Unattended`, `-Check` (solo informa) y `-ValidateConfig` (muestra el plan).
- `programas.psd1` ya sabe instalar desde cuatro origenes: `winget`, `github` (assets de release), `bitfocus` y `url`.
- Kerma Clean ya tiene una lista de lo que puede retirar y comprobaciones de rutas y tareas.
- El panel recibe el estado y los logs de cada PC.

## 3. Idea central

Pasar de "firmar acciones concretas" a **firmar un estado deseado** y dejar que el PC lo reconcilie:

1. Se firma un paquete **fijado a un commit** (codigo de Setup + configuracion) con su SHA-256.
2. El actualizador lo descarga, lo verifica, lo deja en una carpeta protegida (SYSTEM/Administradores) y compara **estado deseado contra estado real**.
3. Ejecuta solo las diferencias, con las mismas funciones que Setup, en modo sin preguntas y con rollback.
4. Informa el resultado al panel.

Asi "HDMI Mirror ahora si" es un cambio en el inventario del paquete, y el PC lo instala, configura su arranque y se lo espera el panel, sin correr nada a mano.

## 4. Cambio de modelo de confianza (hay que decidirlo)

Hoy la firma autoriza **datos**. Con este plan autorizaria **ejecutar codigo y instalar programas como SYSTEM**. Es el salto de riesgo mas grande: una clave de firma comprometida seria control total de los PCs.

Medidas propuestas:

- **Niveles de firma con claves distintas.** Nivel 1 (datos: fondo, botones), nivel 2 (software y configuracion), nivel 3 (red, RustDesk, firewall, cuentas). El PC confia en cada certificado solo para su nivel.
- **Clave en hardware** (YubiKey o llave de la Mac con Touch ID) para los niveles 2 y 3, en lugar de un archivo `.key` con contrasena.
- **Doble aprobacion** en el nivel 3.
- Todo apuntado a **commit completo y hash**, nunca a una rama (ya se hace en Datalogic).
- **Caducidad** y **numero de secuencia creciente** en el manifiesto, para que una aprobacion vieja no se pueda reutilizar.
- **Lista de lo que nunca se toca en remoto** sin nivel 3: IP/red, RustDesk, firewall, cuentas y reinicios.

## 5. Piezas tecnicas a construir

### 5.1 Autoactualizacion del actualizador (requisito previo)
Hoy sus scripts solo cambian con Setup, que es la limitacion mas incomoda. Hace falta un esquema A/B: la version nueva se prepara al lado, se activa, y un vigilante vuelve a la anterior si no informa bien en unos minutos. Sin esto, cualquier error en el actualizador dejaria el PC sin forma de recibir arreglos.

### 5.2 Manifiesto v3
- Dirigido por PC (`SBX01`) o grupo, con anillos de despliegue.
- Numero de secuencia, caducidad y nivel de firma.
- Un campo `freeze` (congelar) para parar todo desde el origen.
- Enlazado por **contenido** y no solo por version (cierra la limitacion actual: mismo numero de version con contenido distinto).

### 5.3 Motor de reconciliacion
- Una funcion `Invoke-Reconcile` con dos modos: `-Plan` (calcula, no cambia) y `-Apply`.
- Cada seccion de Setup se expone como **accion idempotente** con: deteccion del estado actual, aplicacion, verificacion, y rollback.
- Contexto de ejecucion correcto: lo de maquina va como SYSTEM; lo que necesita al usuario operador (escritorio, Stream Deck, arranque del usuario) va por tarea de usuario, como ya hacemos.

### 5.4 Ciclo de vida del software
Ampliar el catalogo de `programas.psd1`:
- **Instalar y actualizar.** Version fijada, URL de instalador, SHA-256 y huella del certificado Authenticode esperado, argumentos silenciosos y regla de deteccion.
- **Borrar.** Regla de desinstalacion (clave de registro o producto) con la misma lista cerrada que usa Kerma Clean.
- `winget` no es fiable como SYSTEM: para el modo remoto se prefieren instaladores con hash. Los que hoy usan `winget` (Chrome, OBS, Stream Deck, Companion, Deskflow) se migran a URL + hash.
- Los instaladores grandes no caben bien en `raw` de GitHub: se hospedan como assets de release o en un almacen propio, siempre con hash.

### 5.5 Seguridad operativa
- **Ventana de mantenimiento.** Nada que cierre apps mientras la mesa juega: se comprueba el estado de la Dealer App y se aplaza.
- **Despliegue por anillos.** Una mesa piloto, luego un grupo, luego todas, solo si el informe anterior fue correcto.
- **Comprobacion de salud tras aplicar** (apps abiertas, escaner leyendo, panel en verde) con rollback automatico.
- **Confirmar o revertir** en cambios que puedan cortar el acceso (red, RustDesk): se revierten solos si el PC no vuelve a informar en unos minutos.
- **Registro de cada accion** en el panel, con el resultado y el hash del estado aplicado.

## 6. Que acciones entran y en que nivel

| Area (seccion de Setup) | Remoto automatico | Nivel de firma |
| --- | --- | --- |
| Fondo, botones de Stream Deck, puente Datalogic | Ya existe | 1 |
| Arranque de apps (`11-Autoarranque`), `Without`, `Apps` | Si | 2 |
| Instalar, actualizar y borrar programas (`07-Programas`) | Si, catalogo cerrado con hash | 2 |
| Configuracion de programas (`10-ConfigProgramas`: OBS, HDMI Mirror, Stream Deck) | Si | 2 |
| Audio (`09-Audio`), barra de tareas (`15-BarraTareas`), panel (`13-Panel`) | Si | 2 |
| Kerma Remote (`16-KermaRemote`) | Si, con su clave por canal propio | 2 |
| Windows Update, limpieza (`04`, `06`) | Si con cuidado | 2 |
| Hora (`01-Hora`) | Si | 2 |
| Red, IP, identidad, firewall (`02`, `03`) | Solo con confirmar-o-revertir | 3 |
| RustDesk (`08-RustDesk`) | Solo con confirmar-o-revertir | 3 |
| Kerma Clean (`18-SandboxClean`) | No: manual y con contrasena | n/a |
| BIOS y Wake-on-LAN | No: fuera del alcance | n/a |

## 7. Fases

**Fase 0: requisitos (sin capacidad nueva).**
- Autoactualizacion A/B del actualizador con vigilante.
- Manifiesto v3 (dirigido, secuencia, caducidad, hash de contenido).
- Cerrar los dos puntos abiertos: contenido distinto con la misma version, y Stream Deck que da el visto bueno antes de estar listo.
- Informe de resultados por accion al panel.
- *Prueba:* actualizar el propio actualizador, provocar un fallo y ver el rollback.

**Fase 1: condiciones declarativas.**
- El paquete firmado trae `inventario`/`perfiles`; el PC regenera `pc.json`, las tareas de arranque y las expectativas del panel sin Setup.
- *Prueba:* quitar y poner `HdmiMirror` en Sandbox y ver que el panel y las tareas siguen el cambio.

**Fase 2: software.**
- Catalogo con URL, hash, firma Authenticode y reglas de deteccion y borrado.
- Instalar, actualizar y desinstalar con rollback (guardar el instalador y la configuracion anterior).
- *Prueba:* instalar HDMI Mirror en Sandbox, actualizarlo, borrarlo y recuperar la version anterior.

**Fase 3: resto de secciones de Setup.**
- Audio, barra de tareas, configuracion de programas y panel como acciones idempotentes con `-Plan` y `-Apply`.
- *Prueba:* `-Plan` no cambia nada y `-Apply` converge; una segunda pasada no hace nada.

**Fase 4: operacion.**
- Ventanas de mantenimiento, anillos, comprobacion de salud y rollback automatico.
- Nivel 3 (red, RustDesk) con confirmar-o-revertir.
- Primera mesa de produccion como piloto antes de ampliar.

## 8. Criterios de aceptacion globales

1. Un cambio de condiciones publicado se aplica solo, y el panel queda en `Bien` sin alertas.
2. Una segunda pasada sin cambios no toca nada.
3. Un fallo a medias vuelve al estado anterior y lo informa.
4. Una aprobacion caducada, repetida, de otro PC o con hash distinto se rechaza.
5. Nada cierra apps mientras hay una mesa en juego.
6. La sesion remota (RustDesk) nunca se pierde por una actualizacion.

## 9. Decisiones que hay que tomar

1. **Modelo de confianza.** Aceptar que la firma autorice instalar software y ejecutar codigo como SYSTEM, con claves por nivel y la del nivel 2/3 en hardware.
2. **Red, IP y RustDesk.** Excluirlos del remoto o permitirlos solo con confirmar-o-revertir.
3. **Cuando se puede aplicar.** Ventana de mantenimiento fija, o solo cuando la mesa esta cerrada.
4. **Donde se alojan los instaladores.** Assets de release o un almacen propio, siempre con hash.
5. **Orden.** Se propone: Fase 0, Fase 1 con el ejemplo de HDMI Mirror, y luego Fase 2.

## 10. Riesgos

- Una clave comprometida con alcance amplio es el peor caso; por eso los niveles y el hardware.
- Un error en el actualizador puede dejar un PC sin actualizaciones; por eso la Fase 0.
- Una instalacion que cierre apps en pleno juego; por eso las ventanas de mantenimiento.
- Todo el codigo es de Windows PowerShell 5.1 y no hay forma de ejecutarlo en el entorno de desarrollo: cada fase se valida en Sandbox 01 antes de avanzar.
