# =====================================================================
#  Kerma PC Setup - PROGRAMAS: que se instala, que arranca y que se quita
# =====================================================================
@{
    # -----------------------------------------------------------------
    #  Packages: programas que el script instala (el orden lo da el perfil)
    #  Source 'winget' : Id = paquete de winget (winget search <nombre>)
    #  Source 'bitfocus': Product / Target de la API de descargas de Bitfocus (.exe NSIS)
    #  Source 'url'    : Url (+ Referer) del instalador del fabricante, Args, CheckReg =
    #                    nombre en Programas de Windows (comodines), TimeoutMin
    #  Source 'github' : Repo = owner/name de un repositorio PUBLICO,
    #                    Asset = regex del archivo de la release. .msi =
    #                    instalacion silenciosa; .zip = se extrae en
    #                    InstallTo (y se actualiza si hay version nueva).
    #  Check           : archivo que existe una vez instalado
    #  Override        : (winget) argumentos del instalador en lugar de los
    #                    del paquete, si los suyos no son del todo silenciosos
    #  Restart         : $true = pide reiniciar al final si se instala
    #  FallbackMsi     : (winget) .msi oficial por si winget falla
    #  Tag             : (github) version fija en vez de la ultima (no se actualiza)
    #  NoUpdate        : $true = si ya esta instalado no se busca version nueva
    #                    (al repasar un PC el resto se actualiza: winget upgrade,
    #                    o la release nueva de GitHub / Bitfocus; 'url' es version fija)
    #  Process         : proceso(s) que se cierran antes de instalar / actualizar
    #  ProcessDir      : y tambien todo lo que corre desde esas carpetas o tiene algo suyo
    #  ProcessModules    cargado, o una DLL con ese nombre (OBS: navegador interno, captura
    #                    de juego dentro de la Dealer App, camara virtual en otras apps)
    #  InUseFiles      : archivos que el instalador comprueba antes de negarse por "en uso":
    #                    se cierra lo que los tenga abiertos (Restart Manager de Windows)
    #  File / FileAs   : (github .zip) copiar solo ese archivo del zip (regex sobre su
    #                    ruta dentro del zip) a InstallTo con el nombre FileAs
    # -----------------------------------------------------------------
    Packages = @{
        Chrome     = @{ Name = 'Google Chrome'; Source = 'winget'; Id = 'Google.Chrome.EXE';    Check = 'C:\Program Files\Google\Chrome\Application\chrome.exe'; NoUpdate = $true   # se actualiza solo (Google Update)
                        FallbackMsi = 'https://dl.google.com/dl/chrome/install/googlechromestandaloneenterprise64.msi' }
        RustDesk   = @{ Name = 'RustDesk';      Source = 'github'; Repo = 'rustdesk/rustdesk';  Asset = '^rustdesk-[0-9.]+-x86_64\.msi$';  Check = 'C:\Program Files\RustDesk\rustdesk.exe'
                        NoUpdate = $true }   # actualizarlo corta la conexion de RustDesk y reinstala su servicio: a mano
        StreamDeck = @{ Name = 'Stream Deck';   Source = 'winget'; Id = 'Elgato.StreamDeck';    Check = 'C:\Program Files\Elgato\StreamDeck\StreamDeck.exe'; Process = 'StreamDeck' }
        # HDMI Mirror guarda hdmimirror.config.json junto a su exe: la carpeta debe ser escribible
        HdmiMirror = @{ Name = 'HDMI Mirror';   Source = 'github'; Repo = 'Vilchaco/kerma-hdmi-mirror'; Asset = '^HdmiMirror-v[0-9.]+\.zip$'
                        InstallTo = 'C:\Kerma'; Check = 'C:\Kerma\HdmiMirror\HdmiMirror.exe'; Process = 'HdmiMirror'; UserWritable = 'C:\Kerma\HdmiMirror' }
        OBS        = @{ Name = 'OBS Studio';    Source = 'winget'; Id = 'OBSProject.OBSStudio'; Check = 'C:\Program Files\obs-studio\bin\64bit\obs64.exe'; Process = 'obs64'
                        ProcessDir = @('C:\Program Files\obs-studio', '%ProgramData%\obs-studio-hook'); ProcessModules = @('graphics-hook*.dll', 'obs-virtualcam-module*.dll')
                        # los archivos que el instalador de OBS mira antes de negarse por "en uso" (mp-installer.nsi de obsproject/bouf)
                        InUseFiles = @('%ProgramFiles%\obs-studio\bin\64bit\avutil-57.dll', '%ProgramFiles%\obs-studio\bin\64bit\swscale-6.dll',
                            '%ProgramFiles%\obs-studio\core\win-capture\data\graphics-hook32.dll', '%ProgramFiles%\obs-studio\core\win-capture\data\graphics-hook64.dll',
                            '%ProgramFiles%\obs-studio\core\win-dshow\data\obs-virtualcam-module32.dll', '%ProgramFiles%\obs-studio\core\win-dshow\data\obs-virtualcam-module64.dll',
                            '%ProgramFiles%\obs-studio\data\obs-plugins\win-capture\graphics-hook32.dll', '%ProgramFiles%\obs-studio\data\obs-plugins\win-capture\graphics-hook64.dll',
                            '%ProgramFiles%\obs-studio\data\obs-plugins\win-dshow\obs-virtualcam-module32.dll', '%ProgramFiles%\obs-studio\data\obs-plugins\win-dshow\obs-virtualcam-module64.dll',
                            '%ProgramData%\obs-studio-hook\graphics-hook32.dll', '%ProgramData%\obs-studio-hook\graphics-hook64.dll') }
        # atkAudio: VST3 dentro de OBS (gratis, AGPL). El zip de la release trae un zip por
        # plataforma; el portable de Windows se extrae en la carpeta de OBS.
        AtkAudio   = @{ Name = 'atkAudio (VST3 in OBS)'; Source = 'github'; Repo = 'atkAudio/PluginForObsRelease'; Asset = '^atkAudio-PluginForObs\.zip$'
                        Inner = '^portable-atkaudio-pluginforobs-[0-9.]+-Windows\.zip$'; InstallTo = 'C:\ProgramData\obs-studio'
                        Check = 'C:\ProgramData\obs-studio\plugins\atkaudio-pluginforobs\atkaudio-pluginforobs.dll'; Process = 'obs64'; Requires = 'OBS'
                        # hasta la 0.36.5 iba dentro de Program Files\obs-studio: se quita al instalar la nueva
                        Legacy = @('C:\Program Files\obs-studio\obs-plugins\64bit\atkaudio-pluginforobs*',
                                   'C:\Program Files\obs-studio\data\obs-plugins\atkaudio-pluginforobs',
                                   'C:\Program Files\obs-studio\plugins\atkaudio-pluginforobs') }
        # Alt Denoiser: cancelacion de ruido (DeepFilterNet) que usa el filtro atkAudio de OBS.
        # Sin licencia publicada: no se sube al repositorio, se baja de su release. Version fija:
        # la que se probo en BJ01; el filtro de OBS lo busca en VST3\Alt-Denoiser.vst3 (un archivo).
        AltDenoiser = @{ Name = 'Alt Denoiser (VST3)'; Source = 'github'; Repo = 'Altinus/Alt-Denoiser'; Tag = 'v1.0.1'; Asset = '^Alt-Denoiser-windows\.zip$'
                        File = 'VST3[\\/]Alt Denoiser\.vst3[\\/]Contents[\\/]x86_64-win[\\/]Alt Denoiser\.vst3$'; FileAs = 'Alt-Denoiser.vst3'
                        InstallTo = 'C:\Program Files\Common Files\VST3'; Check = 'C:\Program Files\Common Files\VST3\Alt-Denoiser.vst3'; Process = 'obs64'; Requires = 'AtkAudio' }
        Companion  = @{ Name = 'Bitfocus Companion'; Source = 'winget'; Id = 'Bitfocus.Companion'; Check = 'C:\Program Files\Companion\Companion.exe' }
        # Companion Satellite: no esta en winget y su GitHub no trae binarios; sale de la API
        # de descargas de Bitfocus (instalador NSIS, para todo el equipo)
        CompanionSatellite = @{ Name = 'Companion Satellite'; Source = 'bitfocus'; Product = 'companion-satellite'; Target = 'win-x64'
                        Check = 'C:\Program Files\Companion Satellite\Companion Satellite.exe'; Process = 'Companion Satellite' }
        # iVMS-4200 (Hikvision): ver y gestionar las camaras de la red (MCR). No esta en winget;
        # la web de Hikvision solo deja descargar con cabeceras de navegador (Referer). Su
        # instalador es propio: se intenta en silencio (/silent) y, si abre ventana, se termina a mano.
        IVMS4200   = @{ Name = 'iVMS-4200 (camaras Hikvision)'; Source = 'url'
                        Url = 'https://www.hikvision.com/content/dam/hikvision/en/support/download/vms/ivms4200-series/software-download/v3-14-1-4/iVMS-4200V3.14.1.4_E.exe'
                        Referer = 'https://www.hikvision.com/en/support/download/software/ivms4200-series/'
                        Args = '/silent'; CheckReg = 'iVMS-4200*'; TimeoutMin = 20 }
        Deskflow   = @{ Name = 'Deskflow';      Source = 'winget'; Id = 'Deskflow.Deskflow';    Check = 'C:\Program Files\Deskflow\deskflow.exe' }
        # Id sale de ajustes.psd1; en las mesas se instala aunque la Focusrite no este conectada.
        # Su paquete de winget solo pasa /silent y el instalador (Inno) pregunta si reiniciar: se
        # sustituye por el modo totalmente silencioso y el script reinicia al final.
        Focusrite  = @{ Name = 'Focusrite Control 2 (Scarlett)'; Source = 'winget'; Id = ''; Check = ''; Override = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-'; Restart = $true; Process = 'Focusrite Control 2' }
    }

    # -----------------------------------------------------------------
    #  Pins: iconos de la barra de tareas (el perfil elige cuales y el orden)
    #  AppId  id de Windows (Explorador)
    #  Exe    programa; se usa su acceso directo del menu Inicio y, si no
    #         tiene, se crea uno (Inicio > Kerma)
    #  Lnk    nombre del acceso directo del menu Inicio si no hay Exe fijo
    #  Si el programa no esta instalado, el icono no se pone.
    # -----------------------------------------------------------------
    Pins = @{
        Explorer   = @{ Name = 'Explorador';          AppId = 'Microsoft.Windows.Explorer' }
        Chrome     = @{ Name = 'Google Chrome';       Exe = 'C:\Program Files\Google\Chrome\Application\chrome.exe'; Lnk = 'Google Chrome' }
        RustDesk   = @{ Name = 'RustDesk';            Exe = 'C:\Program Files\RustDesk\rustdesk.exe';                   Lnk = 'RustDesk' }
        OBS        = @{ Name = 'OBS Studio';          Exe = 'C:\Program Files\obs-studio\bin\64bit\obs64.exe';        Lnk = 'OBS Studio*' }
        StreamDeck = @{ Name = 'Stream Deck';         Exe = 'C:\Program Files\Elgato\StreamDeck\StreamDeck.exe';       Lnk = '*Stream Deck' }
        HdmiMirror = @{ Name = 'HDMI Mirror';         Exe = 'C:\Kerma\HdmiMirror\HdmiMirror.exe';                       Lnk = '' }
        IVMS4200   = @{ Name = 'iVMS-4200';           Exe = '';                                                           Lnk = 'iVMS-4200*' }
        Focusrite  = @{ Name = 'Focusrite Control 2'; Exe = '';                                                           Lnk = 'Focusrite Control 2' }
    }

    # -----------------------------------------------------------------
    #  Apps: arranque al iniciar sesion (una tarea programada por app)
    #  Path       sugerencia (admite %LOCALAPPDATA%...); si no vale, el script pide el programa
    #             (y la recuerda en app-paths.json)
    #  SelfStarts el programa ya arranca solo: no se crea tarea
    #             (Stream Deck NO: su propio inicio no es fiable en un PC
    #             nuevo y tiene que estar abierta para recibir los botones)
    #  Replaces   app antigua cuya tarea se elimina
    #  Expect     nombre de archivo obligatorio: una ruta guardada con otro nombre
    #             no vale (evita poner el .bat del scanner como Dealer App)
    #  FocusLast  cuando han abierto las demas apps del PC, se le da el foco
    #             (Dealer App: el cuadro del PIN queda listo para escribir)
    #  ShowAfter  segundos tras abrirla para abrirla otra vez: las apps que
    #             arrancan escondidas en la bandeja (Stream Deck) muestran
    #             asi su ventana
    #  WaitSerial espera a que abra el puerto COM que lleva el .bat (Card Scanner)
    #  PreLaunch  lineas del .bat antes de abrir la app. Van LITERALES:
    #             %APPDATA% lo resuelve cmd del usuario al iniciar sesion.
    # -----------------------------------------------------------------
    Apps = @{
        Scanner    = @{ Name = 'Card Scanner'; Id = '01_scanner';    Path = '';                                                 Expect = 'Start-Matrix120-Keyboard.bat'; Delay = 10; Maximize = $false; WaitSerial = $true }
        StreamDeck = @{ Name = 'StreamDeck';   Id = '02_streamdeck'; Path = 'C:\Program Files\Elgato\StreamDeck\StreamDeck.exe';  Delay = 15; Maximize = $false; ShowAfter = 20 }
        DealerApp  = @{ Name = 'Dealer App';   Id = '03_dealerapp';  Path = '%LOCALAPPDATA%\Dealer Control\dealer-control.exe'; Expect = 'dealer-control.exe'; Delay = 30; Maximize = $true; FocusLast = $true }
        HdmiMirror = @{ Name = 'HDMI Mirror';  Id = '04_hdmimirror'; Path = 'C:\Kerma\HdmiMirror\HdmiMirror.exe';               Delay = 8;  Maximize = $false; Replaces = 'Mirror App' }
        # OBS: si se cerro mal (fallo, corte de luz, reinicio forzado) deja
        # %APPDATA%\obs-studio\.sentinel\run_* y el siguiente arranque se para en el
        # aviso "Iniciar normalmente / Modo seguro". El autoarranque borra esa marca
        # antes, como hace OBS al cerrarse bien. Abierto a mano, OBS sigue ofreciendo
        # el modo seguro. (--disable-shutdown-check existia hasta OBS 31.) No usar
        # --multi en su lugar: tambien quita el aviso de "OBS ya esta abierto".
        # SingleInstance: si ya esta abierto, la tarea no abre otro (dos OBS = audio doble).
        OBS        = @{ Name = 'OBS';          Id = '05_obs';        Path = 'C:\Program Files\obs-studio\bin\64bit\obs64.exe'; Delay = 12; Maximize = $false
                        Args = '--disable-updater'; SingleInstance = $true
                        PreLaunch = @('del /q "%APPDATA%\obs-studio\.sentinel\run_*" >nul 2>&1') }
        Cameras    = @{ Name = 'Cameras';      Id = '02_cameras';    Path = '';                                                 Delay = 25; Maximize = $true }
        # Deskflow: ya no se usa (fue una prueba en el PC de Hector)
        Deskflow   = @{ Name = 'Deskflow';     Id = '01_deskflow';   Path = 'C:\Program Files\Deskflow\deskflow.exe';          Delay = 10; Maximize = $false }
        Companion  = @{ Name = 'Companion';    Id = '06_companion';  Path = 'C:\Program Files\Companion\Companion.exe';         Delay = 10; Maximize = $false }
        CompanionSatellite = @{ Name = 'Companion Satellite'; Id = '07_satellite'; Path = 'C:\Program Files\Companion Satellite\Companion Satellite.exe'; Delay = 10; Maximize = $false }
    }

    # -----------------------------------------------------------------
    #  Apps preinstaladas de la Tienda que se quitan (* = comodin).
    #  NeverRemove siempre gana. App Installer (= winget) no se quita nunca.
    # -----------------------------------------------------------------
    RemoveApps = @(
        'Microsoft.MicrosoftOfficeHub', 'Microsoft.Office.OneNote', 'Microsoft.OutlookForWindows',
        'microsoft.windowscommunicationsapps', 'MicrosoftTeams', 'MSTeams', 'Microsoft.SkypeApp', 'Microsoft.People',
        'Microsoft.MicrosoftSolitaireCollection', 'Microsoft.GamingApp', 'Microsoft.XboxApp', 'Microsoft.Edge.GameAssist',
        'Microsoft.BingNews', 'Microsoft.BingWeather', 'Microsoft.BingSearch', 'Microsoft.GetHelp', 'Microsoft.Getstarted',
        'Microsoft.WindowsFeedbackHub', 'Microsoft.WindowsMaps', 'Microsoft.ZuneVideo', 'Microsoft.ZuneMusic',
        'Microsoft.YourPhone', 'Microsoft.Todos', 'Microsoft.PowerAutomateDesktop', 'MicrosoftCorporationII.MicrosoftFamily',
        'MicrosoftCorporationII.QuickAssist', 'Microsoft.549981C3F5F10', 'Clipchamp.Clipchamp', 'Microsoft.Windows.DevHome',
        'Microsoft.Copilot', 'Microsoft.Microsoft3DViewer', 'Microsoft.MixedReality.Portal', 'Microsoft.Wallet',
        'king.com.*', 'SpotifyAB.*', 'Disney.*', '*TikTok*', 'Facebook.*', '*Instagram*', 'AmazonVideo.*', '*LinkedIn*', '*Netflix*'
    )
    NeverRemove = @(
        'Microsoft.DesktopAppInstaller', 'Microsoft.WindowsStore', 'Microsoft.StorePurchaseApp', 'Microsoft.WindowsCalculator',
        'Microsoft.Windows.Photos', 'Microsoft.WindowsNotepad', 'Microsoft.Paint', 'Microsoft.ScreenSketch', 'Microsoft.WindowsTerminal',
        'Microsoft.VCLibs.*', 'Microsoft.UI.Xaml.*', 'Microsoft.NET.Native.*', 'Microsoft.WindowsAppRuntime.*', 'Microsoft.SecHealthUI',
        'Microsoft.Windows.ShellExperienceHost', 'Microsoft.Windows.StartMenuExperienceHost', 'Microsoft.XboxGamingOverlay',
        'Microsoft.XboxIdentityProvider', 'Microsoft.Xbox.TCUI', 'Microsoft.MicrosoftStickyNotes', 'Microsoft.WindowsAlarms',
        'Microsoft.WindowsSoundRecorder', 'Microsoft.WindowsCamera'
    )

    # -----------------------------------------------------------------
    #  PCs Dell (sections\18-Dell.ps1): se quita todo programa de Dell menos
    #  DellKeep (Watchdog Timer es un driver). Trusted Device, que avisa si
    #  alguien manipula la BIOS, tambien se quita (Fran, 28-dic-2026).
    # -----------------------------------------------------------------
    DellKeep      = @('Dell Watchdog Timer*')
    DellStoreApps = @('Dell.*', 'DellInc.*', 'DellOptimizer')
}
