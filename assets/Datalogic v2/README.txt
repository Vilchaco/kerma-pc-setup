DATALOGIC MATRIX 120 — TECLADO EN SEGUNDO PLANO (v2)
====================================================

INSTALAR
1. Copie o actualice esta carpeta completa en una ubicación permanente de la PC, reemplazando los archivos de la versión anterior.
2. Cierre cualquier consola antigua del puente. Cierre también DL.CODE, la página HTML del Matrix120 y cualquier programa que use el puerto serie.
3. Haga doble clic en Instalar-Datalogic-Background.bat para instalar o actualizar la tarea con COM3. El instalador detiene la tarea anterior, genera el lanzador sin consola y vuelve a registrar e iniciar la tarea del usuario actual.
   La ventana del instalador muestra el resultado y espera una tecla. Si aparece ERROR, lea el mensaje mostrado y confirme que tiene permisos para registrar una tarea de Windows.
4. Para elegir COM4, abra PowerShell en esta carpeta y ejecute:
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Install-Datalogic-Background.ps1
   Use el comando anterior con `-PortName COM4` al final para seleccionar COM4.
5. La tarea queda vinculada a este mismo usuario y vuelve a iniciarse al iniciar sesión. El lanzador usa una aplicación Windows sin consola para iniciar PowerShell oculto; al detener la tarea, también termina el proceso hijo.

PROBAR
1. Abra Bloc de notas, Excel, Dealer App u otro campo de texto y déjelo activo.
2. Presente una tarjeta al lector. El código debe escribirse en el campo activo y terminar con Enter.
3. Cierre la ventana del instalador y la ventana de Windows Terminal desde donde se ejecutó la versión anterior. Con Bloc de notas aún activo, vuelva a escanear: el código debe seguir escribiéndose.
4. Una misma tarjeta no se repite mientras permanece frente al lector. Al retirarla, el puente se rearma tras 750 ms sin lectura válida.
5. El registro Matrix120-Keyboard-Wedge.log muestra inicio, lecturas, duplicados y errores; Datalogic-Launcher.log registra errores al iniciar PowerShell.

DETENER O DESINSTALAR
- Para detener temporalmente: powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Manage-Datalogic-Background.ps1 -Action Stop
- Para volver a iniciar: powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Manage-Datalogic-Background.ps1 -Action Start
- Para quitar la tarea de inicio: powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Manage-Datalogic-Background.ps1 -Action Uninstall
- También puede cerrar sesión para detener la sesión interactiva. Cerrar la ventana de una consola ya no es necesario.

NOTAS
- El envío de teclas ocurre en la sesión del usuario que inició sesión; la PC debe permanecer con ese usuario conectado.
- Si el puente no inicia, revise el archivo de registro y confirme que COM3/COM4 esté libre. La tarea reintenta hasta 3 veces, con un minuto entre reintentos.
- Conexión: 460800 baudios, 8-N-1, sin control de flujo. Solo se permite COM3 o COM4 en el instalador.

ACTUALIZACION APROBADA (Sandbox 01)
- El verificador automático solo descarga y prepara el bridge aprobado; no detiene ni inicia la tarea Datalogic.
- Cuando no haya una práctica en curso, ejecute PowerShell como el usuario operador, sin "Ejecutar como administrador":
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:ProgramData\Kerma\datalogic-update\Apply-SandboxDatalogicBridge.ps1"
- Confirme la versión y SHA-256 y escriba la frase exacta que muestre el helper. El helper valida la tarea interactiva Limited y comprueba una línea STARTED nueva de un proceso PowerShell de la sesión del operador; esa señal se escribe solo después de abrir COM3.
- Si la tarea está deshabilitada, la confirmación no coincide o no se puede verificar COM3, el cambio queda diferido o se revierte al bridge anterior. Nunca se aplica automáticamente durante la práctica.
- El firmador de macOS `tools/sign-sandbox-datalogic-bridge.sh` crea un manifiesto SOLO para Datalogic; conserve/mezcle los otros componentes aprobados antes de publicar `approved.json` y firme el SHA de un commit completo, no una rama mutable.
