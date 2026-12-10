# Stream Deck

Un perfil por juego para el Stream Deck del dealer (MK.2 de 15 teclas). Se generan con `~/Kerma/streamdeck/build_dealer_profiles.py`. Diseño cerrado con los supervisores el 14-oct-2026.

| Archivo | Nombre en la app | Mesas |
|---|---|---|
| `craps.streamDeckProfile` | Craps | Craps |
| `roulette.streamDeckProfile` | Roulette | Ruleta |
| `blackjack.streamDeckProfile` | Blackjack | Blackjack 01 a 04 (SHUFFLE, CHANGE SHOE y BURN HAND en la primera columna) |
| `baccarat.streamDeckProfile` | Baccarat | Baccarat (lo de Blackjack, con CHANGE SHOE, + SUBMIT en 3,2, que pulsa Enter: envía la mano) |

**Sandbox 01** (training room) instala el perfil «Sandbox» y una copia de cada perfil de juego. Para iniciar sesión, abre **SIGN**, introduce el PIN y pulsa **ENTRAR** (`{SIGN_IN}`). Cuando aparezca el selector de Dealer Control, pulsa **VOLVER** en el Deck. Usa **IZQUIERDA**, **DERECHA** y **CONFIRMAR** (solo Enter) para elegir el juego.

Cuando Dealer Control abra el juego, elige su perfil manualmente en el Deck: **BJ / UNL** para Blackjack o Blackjack Unlimited, **BACC** para Baccarat, **RL** para Ruleta y **CRAPS** para Craps. **JUEGOS** (arriba a la derecha) devuelve el Deck a Sandbox. Usa **‹ Games** en Dealer Control para volver a su selector.

Durante la instalación, Setup enlaza los marcadores `KERMA:<juego>` a los perfiles del dispositivo y pone **JUEGOS** en la tecla 4,0 de las copias de Sandbox. Los archivos de los perfiles de mesa se conservan. La huella del conjunto se guarda en `streamdeck-sandbox.sha256`.

Las teclas pegan el comando en la Dealer App sin Enter, salvo ENTRAR (`{SIGN_IN}`, en el teclado del PIN), que pulsa Enter después, y SUBMIT de Baccarat, que solo pulsa Enter. En la última columna van siempre EMERGENCY, PIT MANAGER y SIGN, que abre el teclado del PIN.

El script abre el perfil con la app de Stream Deck, que lo importa. Guarda la huella del perfil importado en `C:\ProgramData\Kerma\streamdeck-<juego>.sha256`:

- Si el perfil del repositorio no ha cambiado, no hace nada (volver a importarlo crearía "Craps 2").
- Si ha cambiado, cierra la app de Stream Deck, guarda el perfil que tenía la app con ese nombre en `C:\KermaSetup\backup\streamdeck-<fecha>\`, lo borra e importa el nuevo.

Si después el Stream Deck muestra otro perfil, elígelo en la app.

El control de la mesa (pausar, reanudar, cámaras...) no va aquí: va en los Stream Deck de los supervisores, con Companion y Kerma Remote.
