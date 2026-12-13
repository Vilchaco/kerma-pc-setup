# Actualizador por componentes de Sandbox

El piloto se limita a SBX01 (KG-TBL-SBX-01) y al componente Kerma-Status.ps1. Revisa una aprobación cada 10 minutos y al iniciar Windows. Cuando deja una plantilla de fondo nueva, avisa a la tarea del fondo para aplicarla al momento (si nadie ha iniciado sesión, se aplica en el siguiente inicio de sesión). Solo sustituye el recolector del panel; no corre las fases de Setup ni ejecuta instaladores de programas o drivers. La versión completa publicada en GitHub no se aprueba automáticamente para el piloto.

## Crear y enrolar la clave una sola vez

Un administrador genera una clave RSA de firma en el equipo de mantenimiento. La clave privada permanece en el almacén de certificados de ese usuario y se mantiene bajo custodia. Nunca se publica ni se copia a las mesas.

~~~powershell
$cert = New-SelfSignedCertificate -Subject 'CN=Kerma Sandbox Component Approval' -CertStoreLocation 'Cert:\CurrentUser\My' -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 -KeyUsage DigitalSignature -NotAfter (Get-Date).AddYears(5)
Export-Certificate -Cert $cert -FilePath .\Kerma-Sandbox-Approval.cer
$cert.Thumbprint
~~~

El actualizador está fijado a la rama de pruebas `codex/sandbox-integrated-test`; solo un manifiesto publicado en esa rama puede aprobar el componente. No se consulta `main`.

Después de instalar Setup en Sandbox 01, copia solo el .cer público al equipo y ejecuta PowerShell como administrador:

~~~powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File 'C:\ProgramData\Kerma\component-updater\Register-SandboxComponentUpdater.ps1' -PublicCertificatePath 'C:\KermaSetup\Kerma-Sandbox-Approval.cer'
~~~

El enrolamiento valida la identidad SBX01, restringe la carpeta del actualizador a SYSTEM y Administradores y registra la tarea Kerma - Sandbox Component Update. La tarea vuelve a comprobar la identidad y los permisos antes de leer la aprobación. Para migrar una PC ya enrolada, actualiza Setup para que copie las versiones nuevas de `SandboxComponentUpdater.ps1` y `Register-SandboxComponentUpdater.ps1`, conserva el mismo certificado público y vuelve a ejecutar el comando de enrolamiento anterior. El registrador reemplaza `trust.json` con la URL fijada a la rama de pruebas y vuelve a registrar la tarea. No hace falta crear otra clave ni exportar de nuevo el certificado.

## Aprobar una versión

La publicación estable de una release no autoriza por sí misma el piloto. En el repositorio de mantenimiento, después de validar la release publicada, firma el manifiesto con la clave privada:

~~~powershell
.\tools\New-SandboxComponentApproval.ps1 -Version 5.24.3 -CertificateThumbprint '<huella del certificado de firma>'
~~~

Sin `-Components` el script genera el manifiesto schema 1 de siempre (solo el recolector `Kerma-Status.ps1`), con el mismo formato que ya consume el actualizador.

Para aprobar varios componentes tipados de la misma release, usa `-Components` con uno o dos de estos valores, sin repetirlos:

~~~powershell
.\tools\New-SandboxComponentApproval.ps1 -Version 5.24.3 -CertificateThumbprint '<huella del certificado de firma>' -Components status-collector,wallpaper-template
~~~

- `status-collector`: recolector del panel. Incluye `collectorSha256`, el SHA-256 de `Kerma_PC_Setup/Kerma-Status.ps1` dentro del ZIP.
- `wallpaper-template`: plantilla de fondo. Incluye `entry` (`Kerma_PC_Setup/assets/wallpaper/base.jpg`) y `entrySha256`, el SHA-256 del contenido de esa entrada del ZIP.

Ambos componentes salen de la misma release y comparten `assetName`, `assetUrl` y `zipSha256`. El manifiesto schema 2 tiene la forma `{"schema":2,"components":[...]}`. Solo acepta esos dos tipos; no admite comandos libres. Publica un schema 2 solo cuando el actualizador instalado en las PCs ya lo verifique, porque el verificador actual solo acepta schema 1.

Revisa updates/sandbox/approved.json y approved.sig y publícalos en `codex/sandbox-integrated-test` para la prueba. El push a esa rama publica la aprobación central para la mesa enrolada. El script de firma descarga la release exacta, comprueba que sea estable, valida la versión incluida en el paquete y calcula los SHA-256 del ZIP completo y del recolector. La firma RSA-SHA256 cubre la versión, el asset, ambos hashes y la URL exacta de la release.

El verificador rechaza cualquier firma, huella, URL, identidad, versión o hash que no coincida. Extrae una sola ruta fija del ZIP, valida la sintaxis y ejecuta el modo -Print -NoSend antes de sustituir el archivo. El cambio es atómico y guarda una copia anterior. La versión aplicada se registra después del reemplazo, de modo que la siguiente revisión puede terminar una actualización interrumpida.

La clave privada debe mantenerse fuera del repositorio y de las PCs Sandbox. Para rotarla, enrola un certificado público nuevo en la PC y cambia la firma central bajo revisión administrativa.

## Plantilla de fondo desde la rama de pruebas (sin release)

El componente `wallpaper-branch-template` lee `assets/wallpaper/base.jpg` directamente de la rama `codex/sandbox-integrated-test` (URL fija en raw.githubusercontent.com). No necesita release ni tag: la firma cubre el SHA-256 exacto del archivo y el actualizador rechaza cualquier imagen distinta, además de comprobar que sea un JPEG de 1920x1080 y de máximo 25 MB.

Para firmar desde el Mac (con la misma clave de siempre):

~~~bash
bash tools/sign-sandbox-branch-wallpaper.sh 5.24.4 /tmp/kerma-pilot-approval
~~~

Después copia `approved.json` y `approved.sig` a `updates/sandbox/` y publícalos en la rama de pruebas. Cambiar la imagen en la rama sin volver a firmar no tiene efecto: el hash firmado ya no coincide.

## Cambiar la posición de botones del Stream Deck (perfil Sandbox)

El componente `streamdeck-sandbox-layout` solo lleva datos: el perfil (fijo, `Sandbox`) y una lista de movimientos `col,fila>col,fila` (columnas 0 a 4, filas 0 a 2). No acepta comandos, no cambia la acción ni la imagen de ningún botón, y rechaza movimientos repetidos o encadenados.

El actualizador verifica la firma y deja el cambio en `C:\ProgramData\Kerma\streamdeck\layout.json` (solo escribible por SYSTEM y Administradores) y avisa a la tarea `Kerma - Sandbox Stream Deck`, que corre en la sesión del usuario. Esa tarea edita el perfil ya instalado (`%APPDATA%\Elgato\StreamDeck\ProfilesV3`), así que conserva los enlaces que Setup hizo a los perfiles de cada juego. Es idempotente: si los botones ya están en su sitio no hace nada y no cierra la app. Si hay que cambiar algo, copia el perfil a `%LOCALAPPDATA%\Kerma\streamdeck-backup\<fecha>`, cierra la app de Stream Deck, edita, y la vuelve a abrir si estaba abierta. Si algo falla, restaura la copia. Registro: `%LOCALAPPDATA%\Kerma\streamdeck-apply.log`.

Para firmar desde el Mac (sin movimientos, sube una fila los cuatro iconos de juego):

~~~bash
bash tools/sign-sandbox-streamdeck-layout.sh 5.24.7 /tmp/kerma-pilot-approval ~/Kerma-Sandbox-Firma/Kerma-Sandbox-Approval.key ~/Kerma-Sandbox-Firma/Kerma-Sandbox-Approval-Mantenimiento.cer
~~~

Para que Setup y el actualizador no se contradigan, `assets/streamdeck/sandbox.streamDeckProfile` debe llevar la misma disposición que se aprueba.

### Estado y recuperación de los componentes de escritorio

`installed-wallpaper.json` y `installed-streamdeck.json` conservan la última versión aprobada y su SHA-256. Los dos orígenes del fondo comparten este registro. Para volver a un fondo o a una distribución anterior, firma el contenido con una versión superior. Una aprobación antigua o el mismo número con contenido distinto se rechazan.

Para migrar Sandbox 01, actualiza juntos los dos scripts de `component-updater` y los aplicadores de `wallpaper` y `streamdeck`; conserva los certificados, el contenido staged y los registros existentes. Vuelve a ejecutar el registrador con el mismo `.cer` público antes de iniciar el actualizador. El registro vincula ambas tareas a la cuenta local `kg-tbl-sbx-01`. La tarea de Stream Deck conserva ejecución elevada para poder cerrar su instancia elevada en esa misma sesión. Verifica que Stream Deck se ejecuta desde `C:\Program Files\Elgato\StreamDeck\StreamDeck.exe`.

El registro de cada componente de escritorio muestra `pending` al dejar el cambio en espera, `applied` al leer una confirmación del aplicador para esa versión y hash, o `failed` si el aplicador informa un fallo o la tarea está ausente o deshabilitada. El actualizador reintenta una entrega pendiente aunque la aprobación no cambie. Si no hay sesión iniciada, la tarea puede aplicar el cambio en el siguiente inicio de sesión. Los registros del aplicador permanecen en `%LOCALAPPDATA%\Kerma`.

El aplicador de Stream Deck toma la única página de menú declarada en el perfil Sandbox y comprueba la identidad de la acción antes de moverla. En el firmador puedes indicar el ID de una acción con `origen>destino@ActionID`. Inclúyelo cuando la acción ya esté en el destino y el nuevo aplicador aún no haya registrado ese movimiento. Si faltan ambos botones o el destino contiene otra acción, el aplicador falla sin editar el perfil.

En una ejecución de Setup sobre Sandbox 01 ya enrolada, la fase del panel conserva la huella y pausa las tareas inactivas antes de copiar los scripts coordinados. Si hay una tarea en curso, Setup registra el fallo de esa sección y continúa con las demás. El registrador prepara las nuevas tareas deshabilitadas y solo las habilita después de preparar los archivos de confianza y confirmación. Si el registro falla, restaura las definiciones y los archivos anteriores. Los perfiles, las aprobaciones publicadas y el estado de los componentes quedan en su sitio.
