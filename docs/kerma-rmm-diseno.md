# Kerma RMM: administracion de dispositivos propia, basada en las funciones de NinjaOne

Estado: **diseno acordado para empezar**. Sustituye y amplia `plan-actualizacion-remota-total.md`: aquel plan decia *que* queremos poder hacer sin correr Setup; este dice *como se organiza el sistema* tomando como modelo las funciones de NinjaOne.
Decision tomada: **lo construimos nosotros**. Alcance inicial: Sandbox 01. `main` no se toca hasta que cada fase este probada.

## 1. Principios

1. **El PC siempre pregunta, nunca se le empuja.** Los PCs estan en la LAN del casino y no se pueden alcanzar desde fuera. Hoy ya hay un latido cada 5 minutos (`/api/status`); las ordenes viajan en la respuesta. Se mantiene ese modelo (igual que el agente de NinjaOne).
2. **Transporte y autorizacion separados.** El panel y Netlify solo *transportan*. Todo lo que ejecuta codigo o cambia software va **firmado fuera de Netlify** (clave del administrador) y el PC lo verifica. Si alguien compromete el panel, no puede ejecutar nada en las mesas. Es una mejora sobre un RMM en la nube, donde el proveedor puede ejecutar cualquier cosa.
3. **Todo es idempotente y reversible.** Cada accion detecta su estado, aplica, verifica y sabe volver atras.
4. **Estado deseado, no solo acciones.** Un PC pertenece a grupos y recibe politicas; el agente reconcilia.
5. **Nunca se pierde el acceso remoto.** Red y RustDesk solo con "confirmar o revertir".

## 2. Funciones de NinjaOne y su equivalente en Kerma

| Funcion de NinjaOne | Que hace | Equivalente Kerma | Estado hoy |
| --- | --- | --- | --- |
| **Agente ligero** | Latido, recibe y ejecuta trabajos, se actualiza solo | `Kerma-Status.ps1` (latido) + actualizador firmado | Latido y actualizador existen; **falta autoactualizacion con vuelta atras** |
| **Organizaciones / ubicaciones / grupos** | Agrupar dispositivos | `Group` del inventario (Table PCs, Supervisor...) + etiquetas | Solo informativo |
| **Politicas por rol** | Lo que lleva cada tipo de equipo | `perfiles.psd1` | Existe, pero solo lo aplica Setup |
| **Campos personalizados** | Datos por dispositivo | `inventario.psd1` (`Games`, `Without`, `NoRemote`, `Scanner`...) | Existe; **falta editarlo desde el panel** |
| **Biblioteca de scripts** | Scripts reutilizables con parametros y "ejecutar como" | Secciones de Setup | **Falta convertirlas en acciones con `-Plan`/`-Apply`** |
| **Tareas programadas** | Ejecutar a una hora o cada cierto tiempo | Tareas de Windows (a mano) | **Falta un planificador central** |
| **Condiciones y automatizaciones** | Si ocurre X, lanzar Y o alertar | Panel: alertas por Telegram/Slack; vigilante de apps | Parcial |
| **Despliegue de software** | Instalar, actualizar, borrar | `programas.psd1` (solo con Setup) | **Falta motor remoto** |
| **Gestion de parches** | Politica de Windows Update | `04-WindowsUpdate` | **Falta aplicarlo remoto** |
| **Acceso remoto** | Control del equipo | RustDesk | Existe; se mantiene |
| **Alertas y tickets** | Avisar de problemas | Alertas del panel | Existe |
| **Registro de actividad / auditoria** | Quien hizo que y cuando | Logs subidos al panel, `updater.log` | **Falta auditoria central por accion** |
| **Roles y permisos de tecnicos** | Quien puede hacer que | Inicio de sesion con Google (@kermagames.com) y PIN | **Faltan roles** |
| **API y webhooks** | Integraciones | `/api/*` y `/api/inventory` | Parcial |
| **Informes** | Salud de la flota | Panel de estado | Parcial |
| **Copias de seguridad de config** | Recuperar un equipo | Copia de tareas y archivos del recolector | Parcial |

## 3. Arquitectura objetivo

```
   Administrador (Mac)                Panel / API (Netlify + Blobs)                 PC (agente)
   ------------------                 -----------------------------                 -----------
   firma politicas y trabajos  --->   almacena, programa, muestra      <--- latido cada 5 min
   (clave fuera del panel)            auditoria, roles, anillos         ---> trabajos pendientes
                                                                        <--- resultados por accion
                                                                         verifica firma, ejecuta,
                                                                         comprueba salud, revierte
```

- **Dispositivo.** Identidad propia con clave por PC (ya existe la clave de escritura), nombre, grupos, etiquetas y campos.
- **Politica.** Documento firmado con el estado deseado de un grupo: apps y versiones, arranque, ajustes, ventanas de mantenimiento.
- **Trabajo.** Accion unica (instalar, desinstalar, ejecutar script de la biblioteca) con parametros, destino, programacion y caducidad. Va firmado.
- **Resultado.** El agente informa de cada accion con estado, duracion, hash aplicado y registro. El panel lo guarda como auditoria.
- **Biblioteca.** Scripts y catalogo de software versionados e inmutables (por commit y hash).

## 4. Niveles de firma

| Nivel | Que cubre | Ejemplos |
| --- | --- | --- |
| 1 | Datos | Fondo, botones de Stream Deck |
| 2 | Software y configuracion | Instalar y actualizar programas, arranque, audio, barra de tareas |
| 3 | Red y acceso | IP, firewall, RustDesk, cuentas |

El PC confia en un certificado distinto por nivel. Los niveles 2 y 3 deberian firmarse con clave en hardware. Caducidad y numero de secuencia en todo.

## 5. Hitos

**H0: Nucleo del agente.** *Requisito de todo lo demas.*
- Autoactualizacion A/B del actualizador con vigilante.
- Manifiesto v3 (por PC o grupo, secuencia, caducidad, nivel, hash del contenido).
- Resultado por accion al panel, con auditoria.
- Cerrar los dos puntos abiertos: contenido distinto con misma version, y Stream Deck que da el visto bueno antes de estar listo.
- *Prueba:* actualizar el propio agente, provocar un fallo y ver la vuelta atras.

**H1: Dispositivos, grupos y campos desde el panel.**
- Ver y editar grupos, etiquetas y campos (`Games`, `Without`, `NoRemote`...) en el panel, con rol de tecnico.
- El PC recibe su configuracion firmada y regenera `pc.json`, tareas de arranque y expectativas del panel.
- *Prueba:* poner y quitar HDMI Mirror en Sandbox desde el panel; el PC y las alertas siguen el cambio.

**H2: Motor de software.**
- Catalogo con version, URL, SHA-256, firma del fabricante, reglas de deteccion y borrado.
- Instalar, actualizar y desinstalar con rollback. Migrar a URL con hash lo que hoy va por `winget`.
- *Prueba:* instalar, actualizar, borrar y recuperar HDMI Mirror.

**H3: Biblioteca de acciones.**
- Cada seccion de Setup como accion con `-Plan` y `-Apply`, parametros y "ejecutar como" (SYSTEM o usuario operador).
- *Prueba:* una segunda pasada no cambia nada; `-Plan` no toca nada.

**H4: Programacion, condiciones y mantenimiento.**
- Planificador central, ventanas de mantenimiento, y condiciones que lanzan acciones.
- Comprobacion de salud tras aplicar y rollback automatico.

**H5: Roles, anillos y escala.**
- Roles de tecnicos, anillos de despliegue (piloto, grupo, todos), "confirmar o revertir" para red y RustDesk, congelar la flota.
- Primera mesa de produccion como piloto.

## 6. Primer paso concreto (H0)

1. **Especificacion** de los esquemas: manifiesto v3, trabajo, resultado y politica.
2. **Servidor:** endpoints nuevos en `netlify/functions` para cola de trabajos, resultados y auditoria, con pruebas ejecutables en el entorno de desarrollo (aqui si hay Node).
3. **Agente:** autoactualizacion A/B y envio de resultados desde `SandboxComponentUpdater.ps1` (se valida en Sandbox 01; aqui no hay PowerShell).
4. **Pruebas:** verificacion de firma, caducidad, repeticion y destino equivocado, en el servidor y en el PC.

## 7. Decisiones asumidas (se pueden cambiar)

- Firma por niveles; nivel 2 y 3 con clave en hardware cuando se llegue a ellos.
- Red, IP y RustDesk quedan fuera hasta H5, y entonces solo con confirmar o revertir.
- Nada que cierre apps mientras hay una mesa en juego.
- Los instaladores grandes van en assets de release o almacen propio, siempre con hash.

## 8. Riesgos

- Una clave de firma comprometida con alcance amplio es el peor caso: por eso los niveles y el hardware.
- Un error en el agente puede dejar un PC sin actualizaciones: por eso H0 va primero.
- Todo el codigo de PC es Windows PowerShell 5.1 y no se puede ejecutar en el entorno de desarrollo: cada hito se valida en Sandbox 01 antes de avanzar.
- El panel pasa a ser un sistema con mas poder (roles, auditoria, trabajos): hay que protegerlo igual que si fuera produccion.

## 9. Firmas múltiples y keyring (varios administradores)

**Objetivo:** que varios administradores puedan publicar actualizaciones sin depender de una sola persona ni de un solo portátil, manteniendo la seguridad.

**Modelo**
1. Cada administrador tiene su propia clave; solo se comparte el certificado público. Preferible en hardware (YubiKey); en el primer paso, clave cifrada con contraseña.
2. El PC confía en una lista de firmantes (`keyring`) y no en un único certificado. Fase 2: el keyring va firmado por una clave raíz fuera de línea con custodia 2 de 3.
3. Umbral de firmas por nivel: N1 datos = 1; N2 software/configuración = 2 firmantes distintos; N3 red/RustDesk/cuentas y cambios del keyring = 2 con hardware y ventana de mantenimiento.
4. Los certificados caducan (~90 días) y habrá lista de revocación firmada comprobada en cada latido (fase 2).
5. Proponer ≠ firmar: la firma solo se hace sobre un commit revisado por otra persona (protección de rama + revisión obligatoria).
6. Transparencia: el PC registra qué firmantes validaron cada aprobación; el panel la muestra y avisa de cada publicación (fase 2).

**Implementado (fase 1, Sandbox 01)**
- `approved.sigs` junto a `approved.json`: `{"signatures":[{"keyId":"<huella>","sig":"<base64>"}]}`. Si no existe, el PC usa el `approved.sig` anterior atribuido al certificado principal (compatibilidad).
- El actualizador cuenta firmantes **distintos y válidos** entre los inscritos (`approval.cer` + `signers\<HUELLA>.cer`), ignorando firmas desconocidas o inválidas y certificados caducados.
- `trust.json` admite `thresholds` (`"1"` datos: wallpaper y Stream Deck; `"2"` software: colector y Datalogic). Por defecto 1, así que no cambia nada hasta que se suba el umbral.
- El umbral exigido es el mayor de los componentes del manifiesto.
- `src/tools/Add-SandboxApprovalSigner.ps1` (admin, en el PC): inscribe o retira firmantes y fija umbrales (no permite un umbral mayor que los firmantes inscritos). Re-ejecutar Register conserva los umbrales.
- `tools/add-sandbox-approval-signature.sh`: añade la firma de un admin a un `approved.json` existente sin regenerarlo; el siguiente admin ejecuta el mismo script con su clave.

**Pendiente (fase 2):** keyring firmado por raíz, revocación y caducidad gestionada, niveles N3, auditoría en el panel, comprobación automática commit firmado = commit revisado.

## 10. Especificación H0: manifiesto v3 y resultado

Código de referencia: `netlify/shared/rmm-schema.mjs`; pruebas: `npm test` (`test/rmm-schema.test.mjs`). El agente PowerShell implementará las mismas reglas.

**Manifiesto v3** (bytes firmados; nada se valida antes de verificar las firmas):
`schema:3`, `id`, `sequence` (entero creciente: el PC rechaza `sequence` ≤ la última aplicada → anti-repetición), `issuedAt`, `expiresAt` (máx. 30 días; caducado = rechazado), `level` (debe coincidir con el nivel calculado de las acciones), `target` (exactamente uno de `pcs` | `group` | `ring`; destino equivocado = se ignora), `actions` (1–10).

**Acción:** `id`, `type`, `runAs` (`system` | `operator`), `params` (solo campos permitidos para ese tipo), `contentSha256` opcional, `dependsOn` opcional (solo acciones anteriores). Todo contenido descargable exige `assetUrl` https + `sha256` firmado, y los assets de `raw.githubusercontent.com` van fijados a un commit de 40 caracteres. Con esto se cierra el punto abierto "misma versión, contenido distinto": la identidad es el hash, no la versión.

**Tipos y nivel:** N1 `wallpaper-template`, `streamdeck-layout`; N2 `status-collector`, `datalogic-bridge`, `software-install`, `software-remove`, `setup-action`; N3 `network-change`, `remote-access-change` (exigen `confirmWithinSeconds`: confirmar o revertir). Un tipo desconocido se rechaza.

**Resultado por acción** (PC → panel): `pc`, `manifestId`, `sequence`, `signers` (huellas que firmaron), y por acción `id`, `status` (`applied` | `unchanged` | `failed` | `rolled-back` | `skipped` | `pending-confirm`), `durationMs`, `appliedSha256`, `message` (≤500). El panel lo guarda como auditoría.

**Siguiente en H0:** endpoints Netlify (cola, resultados, auditoría) sobre este esquema; en el agente, verificar `schema:3` con estas reglas, guardar `lastSequence` por PC y enviar resultados; después, autoactualización A/B.

## 11. Entorno de pruebas (sin tocar producción)

- **Código:** `netlify/shared/environment.mjs` usa `CONTEXT` de Netlify. En `production` (rama `main`) todo igual. En `branch-deploy` / `deploy-preview` se usa el almacén `kerma-status-test` (no `kerma-status`) y `notify` **no envía** a Telegram/Slack. Antes, un despliegue de rama habría escrito en el almacén real (Blobs es compartido por sitio).
- **Despliegue de pruebas:** la rama `codex/sandbox-integrated-test` se publica como branch deploy en `https://codex-sandbox-integrated-test--kermasetup.netlify.app` (hay que activarlo en Netlify: Site configuration → Build & deploy → Branches and deploy contexts → Let me add individual branches).
- **PCs de prueba:** solo Sandbox 01, apuntando a esa URL mediante `Panel.Base` (ajuste local, no en `main`) y su propia clave de escritura de pruebas. Producción no cambia.
- **Variables de entorno:** por contexto en Netlify (claves `STATUS_WRITE_KEY`, `STATUS_PIN` distintas para Deploy previews/Branch deploys). El login con Google necesita añadir la URL de pruebas a los URI de redirección autorizados.

**Sitio de pruebas propio: `kermamcr.netlify.app`.** Es otro sitio de Netlify con sus propios Blobs, variables y usuarios, así que no toca producción. Como su contexto también es `production`, ahí se define `KERMA_ENV=test` para desactivar avisos reales y marcar el almacén como de pruebas. Pasos: (1) enlazar este repositorio y la rama `codex/sandbox-integrated-test` como rama de producción de ese sitio; (2) variables `KERMA_ENV=test`, `STATUS_WRITE_KEY`, `STATUS_PIN`, `INVENTORY_KEY`, sin `TELEGRAM_*` ni `SLACK_*`; (3) URI de redirección de Google (si se usa login); (4) apuntar Sandbox 01: el colector `Kerma-Status.ps1` tiene la URL del panel fija (`$PanelUrl`) y hay que registrar el PC en el sitio de pruebas con su PIN. Cambio pendiente: hacer `$PanelUrl` configurable de forma segura (archivo bajo `ProgramData` con permisos de administrador).
