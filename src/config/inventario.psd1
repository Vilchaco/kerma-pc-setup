# =====================================================================
#  Kerma PC Setup - INVENTARIO: un bloque por PC
# ---------------------------------------------------------------------
#  Key          clave corta y unica (nombre del fondo de pantalla, del
#               panel y del modo desatendido: -PC BJ01)
#  Group        apartado del menu y del panel
#  Label        nombre que ven los tecnicos
#  Profile      perfil de config\perfiles.psd1 (Table, Supervisor, Office, MCR)
#  Hostname     nombre de equipo estandar
#  Username     usuario de Windows estandar
#  FullName     nombre completo de la cuenta (y del fondo si no hay plantilla)
#  Game         perfil de Stream Deck: assets\streamdeck\<Game>.streamDeckProfile
#               (y ordenes de Kerma Remote y texto del fondo de ese juego)
#  Games        (opcional) varios juegos en un PC (Sandbox del training room):
#               instala el perfil de Stream Deck de cada uno y junta sus
#               ordenes de Kerma Remote. Game queda para el fondo y el panel.
#  Adapter      (opcional) 'Wi-Fi' = la IP fija va en el adaptador Wi-Fi
#  Scanner      $true = la mesa usa el scanner de cartas (se configura su arranque)
#  IP           IP fija de respaldo. La buena vive en el repositorio de David
#               (ver ajustes.psd1, RustDesk.PeersUrl) y gana sobre esta.
#  Atem         (opcional) IP del ATEM de la mesa, solo informativa: el setup la ensena,
#               pero en el aparato se pone con ATEM Setup por USB
#  DavidName    nombre del PC en la lista de David, si no coincide con Key
#  WallpaperText (opcional) nombre de la tarjeta del fondo; | = dos lineas.
#  Without      (opcional) programas, apps de arranque o iconos del perfil que
#               este PC NO lleva, p. ej. @('HdmiMirror') en Craps (prompters)
#               Si falta: Label.
# =====================================================================
@{
    PCs = @(
        @{ Key = 'RL01';    Group = 'Table PCs';      Label = 'Roulette 01';            Profile = 'Table';      Hostname = 'KG-TBL-RL-01';    Username = 'kg-tbl-rl-01';    FullName = 'Roulette Table 01';      Game = 'roulette';            Scanner = $false; IP = '192.168.0.156' }
        @{ Key = 'BJ01';    Group = 'Table PCs';      Label = 'Blackjack 01';           Profile = 'Table';      Hostname = 'KG-TBL-BJ-01';    Username = 'kg-tbl-bj-01';    FullName = 'Blackjack Table 01';     Game = 'blackjack';           Scanner = $true;  IP = '192.168.0.151' }
        @{ Key = 'BJ02';    Group = 'Table PCs';      Label = 'Blackjack 02';           Profile = 'Table';      Hostname = 'KG-TBL-BJ-02';    Username = 'kg-tbl-bj-02';    FullName = 'Blackjack Table 02';     Game = 'blackjack';           Scanner = $true;  IP = '192.168.0.152' }
        @{ Key = 'BJ03';    Group = 'Table PCs';      Label = 'Blackjack 03';           Profile = 'Table';      Hostname = 'KG-TBL-BJ-03';    Username = 'kg-tbl-bj-03';    FullName = 'Blackjack Table 03';     Game = 'blackjack';           Scanner = $true;  IP = '192.168.0.153' }
        @{ Key = 'BJ04';    Group = 'Table PCs';      Label = 'Blackjack 04';           Profile = 'Table';      Hostname = 'KG-TBL-BJ-04';    Username = 'kg-tbl-bj-04';    FullName = 'Blackjack Table 04';     Game = 'blackjack';           Scanner = $true;  IP = '192.168.0.154' }
        # BJ05 a BJ10: IPs de PC y ATEM aprobadas por Fran (28-dic). Mismo final: PC .157 = ATEM .57
        @{ Key = 'BJ05';    Group = 'Table PCs';      Label = 'Blackjack 05';           Profile = 'Table';      Hostname = 'KG-TBL-BJ-05';    Username = 'kg-tbl-bj-05';    FullName = 'Blackjack Table 05';     Game = 'blackjack';           Scanner = $true;  IP = '192.168.0.157'; Atem = '192.168.0.57' }
        @{ Key = 'BJ06';    Group = 'Table PCs';      Label = 'Blackjack 06';           Profile = 'Table';      Hostname = 'KG-TBL-BJ-06';    Username = 'kg-tbl-bj-06';    FullName = 'Blackjack Table 06';     Game = 'blackjack';           Scanner = $true;  IP = '192.168.0.158'; Atem = '192.168.0.58' }
        @{ Key = 'BJ07';    Group = 'Table PCs';      Label = 'Blackjack 07';           Profile = 'Table';      Hostname = 'KG-TBL-BJ-07';    Username = 'kg-tbl-bj-07';    FullName = 'Blackjack Table 07';     Game = 'blackjack';           Scanner = $true;  IP = '192.168.0.159'; Atem = '192.168.0.59' }
        @{ Key = 'BJ08';    Group = 'Table PCs';      Label = 'Blackjack 08';           Profile = 'Table';      Hostname = 'KG-TBL-BJ-08';    Username = 'kg-tbl-bj-08';    FullName = 'Blackjack Table 08';     Game = 'blackjack';           Scanner = $true;  IP = '192.168.0.160'; Atem = '192.168.0.60' }
        @{ Key = 'BJ09';    Group = 'Table PCs';      Label = 'Blackjack 09';           Profile = 'Table';      Hostname = 'KG-TBL-BJ-09';    Username = 'kg-tbl-bj-09';    FullName = 'Blackjack Table 09';     Game = 'blackjack';           Scanner = $true;  IP = '192.168.0.161'; Atem = '192.168.0.61' }
        @{ Key = 'BJ10';    Group = 'Table PCs';      Label = 'Blackjack 10';           Profile = 'Table';      Hostname = 'KG-TBL-BJ-10';    Username = 'kg-tbl-bj-10';    FullName = 'Blackjack Table 10';     Game = 'blackjack';           Scanner = $true;  IP = '192.168.0.162'; Atem = '192.168.0.62' }
        # antes Blackjack Unlimited 01 (BJUNL01, KG-TBL-BJUNL-01): pasa a Baccarat (Fran, 2-nov)
        @{ Key = 'BAC01';   Group = 'Table PCs';      Label = 'Baccarat 01';            Profile = 'Table';      Hostname = 'KG-TBL-BAC-01';   Username = 'kg-tbl-bac-01';   FullName = 'Baccarat Table 01';      Game = 'baccarat';            Scanner = $true;  IP = '192.168.0.155'; DavidName = 'BJ UNL 01' }
        # Sandbox del training room: todas las mesas en un PC para practicar, por Wi-Fi (Fran, 11-nov).
        # El perfil de baccarat es hoy una copia exacta del de Blackjack: se instala una sola vez.
        @{ Key = 'SBX01';   Group = 'Table PCs';      Label = 'Sandbox 01';             Profile = 'Table';      Hostname = 'KG-TBL-SBX-01';   Username = 'kg-tbl-sbx-01';   FullName = 'Sandbox Table 01';       Game = 'sandbox';             Scanner = $true;  IP = '192.168.0.202'; Games = @('blackjack', 'roulette', 'craps', 'baccarat'); Adapter = 'Wi-Fi' }
        @{ Key = 'CR01';    Group = 'Table PCs';      Label = 'Craps 01';               Profile = 'Table';      Hostname = 'KG-TBL-CR-01';    Username = 'kg-tbl-cr-01';    FullName = 'Craps Table 01';         Game = 'craps';               Scanner = $false; IP = '192.168.0.150'; DavidName = 'CRAPS 01'; Without = @('HdmiMirror') }
        @{ Key = 'SUP01';   Group = 'Supervisor PCs'; Label = 'Supervisor 01';          Profile = 'Supervisor'; Hostname = 'KG-SUP-01';       Username = 'kg-sup-01';       FullName = 'Supervisor 01';          Game = '';                    Scanner = $false; IP = '192.168.0.200' }
        @{ Key = 'MCR';     Group = 'Control room';   Label = 'Master Control Room';    Profile = 'MCR';        Hostname = 'KG-MCR-01';       Username = 'kg-mcr-01';       FullName = 'Master Control Room';    Game = '';                    Scanner = $false; IP = '192.168.0.101' }
        @{ Key = 'HECTOR';  Group = 'Office PCs';     Label = 'Hector office PC';       Profile = 'Office';     Hostname = 'KG-OFC-HECTOR';   Username = 'kg-ofc-hector';   FullName = 'Hector Office PC';       Game = '';                    Scanner = $false; IP = '' }
    )
}
