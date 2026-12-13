# Resumen de cambios: firmas múltiples, esquema RMM y entorno de pruebas

Rama: `codex/sandbox-integrated-test` (commits `909acb4` … `d71ff01`). `main` y `v5.24.2` no se tocaron.
Ver todo: `git diff 35ecc62..d71ff01`

**Estado de pruebas:** solo la parte de Node está probada (10 pruebas pasan con `npm test`). El PowerShell y lo de Netlify **no se han ejecutado**: hay que validarlos en Sandbox 01 y en el sitio de pruebas.

## 1. Firmas múltiples (`909acb4`)

| Ruta | Cambio |
| --- | --- |
| `src/tools/SandboxComponentUpdater.ps1` | Verifica varias firmas. Lee `approved.sigs`; si no existe usa `approved.sig`. Cuenta firmantes distintos y válidos entre `approval.cer` y `signers\<HUELLA>.cer`. Exige el umbral de `trust.json` por tipo de componente (nivel 1: fondo y Stream Deck; nivel 2: colector y Datalogic). Registra los firmantes en el log. |
| `src/tools/Add-SandboxApprovalSigner.ps1` | Nuevo. En el PC, como administrador: inscribe o retira firmantes y fija umbrales. |
| `src/tools/Register-SandboxComponentUpdater.ps1` | Al volver a registrar conserva los umbrales. |
| `tools/add-sandbox-approval-signature.sh` | Nuevo. Añade la firma de un administrador a un `approved.json` existente. |

- Umbral por defecto: 1. No cambia nada hasta que se suba.
- Zona delicada a revisar: en `SandboxComponentUpdater.ps1`, desde `$certPath = …` hasta `Approval verified; signers:`.
- Para probar: inscribir un segundo certificado de prueba, subir el umbral con `-Level1Threshold 2`, publicar con una firma (debe rechazarse) y luego con dos (debe aplicarse).

## 2. Esquema del RMM, hito H0 (`f8a1b4b`)

| Ruta | Cambio |
| --- | --- |
| `netlify/shared/rmm-schema.mjs` | Nuevo. Valida manifiesto v3 y resultado por acción. |
| `test/rmm-schema.test.mjs` | Nuevo. 10 pruebas. |
| `package.json` | Script `npm test`. |
| `docs/kerma-rmm-diseno.md` | Secciones 9 (firmas múltiples) y 10 (especificación v3). |

Reglas del manifiesto v3:
- `sequence` creciente (anti-repetición) y caducidad máxima de 30 días.
- Destino: exactamente uno de `pcs`, `group` o `ring`.
- El `level` debe coincidir con el calculado de las acciones; el nivel 3 exige `confirmWithinSeconds`.
- Toda descarga lleva `sha256` firmado y los assets de GitHub van fijados a un commit de 40 caracteres. Esto cierra el punto abierto "misma versión, contenido distinto".
- 1–10 acciones; tipos y campos desconocidos se rechazan.

## 3. Entorno de pruebas (`9477553`, `d71ff01`)

| Ruta | Cambio |
| --- | --- |
| `netlify/shared/environment.mjs` | Nuevo. Fuera de producción usa el almacén `kerma-status-test`. `KERMA_ENV=test` fuerza modo pruebas. Da la URL del propio sitio. |
| `netlify/shared/notify.mjs` | En modo pruebas no envía a Telegram ni Slack. |
| `netlify/functions/status.mjs`, `netlify/functions/alerts.mjs` | Usan el almacén según el entorno; los avisos enlazan al sitio actual. |
| `docs/kerma-rmm-diseno.md` | Sección 11. |

En producción no cambia nada (sin `KERMA_ENV` ni `CONTEXT` se trata como producción).

**Sitio de pruebas `kermamcr.netlify.app`** (pasos para quien administre ese sitio):
1. Enlazar este repositorio con la rama `codex/sandbox-integrated-test` como rama de producción.
2. Variables: `KERMA_ENV=test`, `STATUS_WRITE_KEY`, `STATUS_PIN`, `INVENTORY_KEY` con valores nuevos; **sin** `TELEGRAM_*` ni `SLACK_*`.
3. Si se usa login de Google, añadir la URL a los URI de redirección.

## Pendiente
- Actualizar `SandboxComponentUpdater.ps1` en Sandbox 01 antes de probar las firmas múltiples.
- `Kerma-Status.ps1` tiene la URL del panel fija (`$PanelUrl`, producción): hay que hacerla configurable (archivo en `ProgramData` solo escribible por administradores) y registrar Sandbox 01 en `kermamcr` con su PIN. Mientras tanto Sandbox 01 reporta a producción.
- Siguiente en H0: endpoints de cola, resultados y auditoría en Netlify; el agente que verifica `schema:3`, guarda la última secuencia por PC y envía resultados; autoactualización A/B; punto abierto de Stream Deck.
- Fase 2 de firmas: `keyring` firmado por raíz, revocación, nivel 3 con hardware, auditoría en el panel.
