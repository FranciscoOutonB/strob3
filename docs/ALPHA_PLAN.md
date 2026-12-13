# Plan crítico: STROB3 0.1.0-alpha.1 (código abierto)

Barrido del 13 dic 2026: código (motor, app, servidores de red), build y apertura del repo, y usabilidad (revisando el código SwiftUI; falta probarlo en pantalla).

**Estado de partida.** `swift build` funciona en un clon limpio, los 265 tests pasan, la app de iPad compila en el simulador y los 3 tests de Companion pasan. El historial no tiene secretos ni binarios grandes. La arquitectura de salida está bien: el pump repite el último frame y no espera al engine. Lo que falta para salir en alpha no es funcionalidad. Son tres cosas:

1. Robustez ante la red: hoy un paquete basta para tumbar la consola.
2. La licencia.
3. Que un desconocido llegue a la primera luz sin ayuda.

---

## 0. Decisiones tuyas (bloquean el resto)

| # | Decisión | Opciones | Recomendación |
|---|----------|----------|---------------|
| D1 | **Licencia** | **Decidido: GPLv3 o posterior + CLA**, con doble licencia para publicar la app de iPad en la App Store (con LinkKit, el SDK de Ableton para iOS). | — |
| D2 | **Bundle id / dominio** | mantener `com.fran.foton*` · migrar (p. ej. `app.strob3.*`) | Migrar **antes** del alpha. Después rompe ajustes, autoguardado y el tipo de archivo `com.fran.foton.show`. Hay que escribir una migración de prefs una sola vez. |
| D3 | **Nombre "Foton" en protocolos** | dejar · renombrar | Renombrar a STROB3 en el alpha (anuncio DJ Link, fuente MIDI, OSC `/foton/…` con alias, `.foton.json`, carpeta de Application Support), con compatibilidad de lectura. Ahora es barato; con usuarios, no. |
| D4 | **Email en el historial** | publicar tal cual · reescribir con `git filter-repo --mailmap` | Reescribir antes del primer push, solo si no quieres publicar el gmail. Aparece en 12 commits y en `companion/manifest.json`. |
| D5 | **Firma de la versión de Mac** | ad-hoc + instrucciones `xattr` · Developer ID + notarización | Para el alpha basta ad-hoc con instrucciones. Notarizar en la beta. |
| D6 | **Nombre del repo en GitHub** | — | Hace falta para las URLs de `companion/manifest.json`, `HELP.md` y el README. |

---

## 1. Bloqueantes (P0): no se publica sin esto

### Seguridad y crashes por red
Hoy cualquier equipo de la red del venue puede tumbar o controlar la consola.

- [x] **NaN/inf por OSC → trap en el engine.**
  - Un `/foton/master nan` llega a `UInt32(NaN)` en `DMXRenderer.byte(of:)` (`FotonCore/DMXRenderer.swift:104`).
  - BPM o speed en NaN hace trap en `Phaser.swift:124` y en `LiveFX.swift:118/126/157`.
  - Con inf o 1e30, `Int($0)` hace trap en `RemoteControl.swift:186/209/237`.
  - **Arreglo:** `guard isFinite` en `OSCArgument.number` y en `setBPM`; que `byte(of:)` trate lo no finito como 0. Agregar tests.
- [x] **DBServerHost reserva hasta 8 GB y abre un hilo por conexión**, según lo que mande el cliente (`DBServer.swift:95,98`, `DBServerHost.swift:75,100,131`). **Arreglo:** tope de 4 MB por campo y máximo de conexiones.
- [x] **DesignServer** (`Foton/DesignServer.swift`), en 127.0.0.1:47811. *Hecho: parseo seguro, rechazo de navegadores (`Origin`, `Content-Type`, `Host`) y clave en `X-Design-Token` (archivo 0600 en Application Support/Foton/design-token que lee `foton-design`). Sigue encendido siempre: con la clave ya no hace falta apagarlo.*
  - Un `Content-Length:` vacío o negativo hace crash (`:41-46`).
  - Arranca siempre, sin token y sin revisar `Origin`/`Host`. Cualquier página web abierta en esa Mac puede borrar luminarias o leer archivos (`import_library`).
  - **Arreglo:** parseo seguro; encenderlo solo a pedido; token en un archivo 0600 que lea `foton-design`; rechazar peticiones con `Origin` o con un `Host` distinto de localhost.
- [x] **Web remote y OSC abiertos a toda la LAN sin autenticación.**
  - El web remote acepta acciones por GET, así que una `<img>` basta para un CSRF.
  - OSC se anuncia por Bonjour.
  - Los suscriptores OSC crecen sin límite.
  - **Arreglo mínimo para el alpha:** PIN de emparejamiento (QR) en el web remote y acciones por POST; lista de IPs permitidas o clave en OSC; tope de 32 suscriptores; aviso en la UI cuando estén abiertos.
  - *Hecho: web remote con clave de 10 caracteres en el enlace (QR en Ajustes, botón «Nueva»), acciones solo por POST, espera de 2 s tras 5 claves malas; el iPad recibe la clave por OSC. OSC: equipos nuevos quedan en espera hasta aprobarlos en Ajustes (este Mac siempre puede), tope de 32 suscriptores y 8 pendientes, y Bonjour anuncia «STROB3 · XXXX» en vez del nombre del equipo.*

### Parsers de archivos y del USB del DJ
- [x] `SongStructure.swift:90`: trap con un PSSI corto. Hay que validar `b.count > 0x12`.
- [x] `RekordboxPDB.swift:103`: `page * pageSize` desborda. Acotar `pageSize` a 64 KB o menos.
- [x] `GDTFImporter.swift:225,255`: trap con offsets ≤ 0 o con 9 o más offsets. Validar el rango 1…512 y 4 bytes como máximo.
- [x] Zip bomb en `ZipArchive.inflate` (`GDTFImporter.swift:58`) y `Data(capacity:)` controlado por el player (`PlayerNFS.swift:89`). Topes: 50 MB para el zip y 256 MB para el PDB.
- [x] `Show.nextFreeAddress` (`Show.swift:130`) hace trap con una dirección > 512 que venga de un JSON.

### Licencia y repo
- [x] `LICENSE` con el texto oficial de la GPLv3 (o posterior), más `NOTICE`, `CLA.md`, `CONTRIBUTING.md` y `SECURITY.md`.
- [x] `LEGAL.md`: licencia, doble licencia para la App Store (iPad con LinkKit), marca fuera de la GPL; `ableton_link.sh` sin "código cerrado".
- [x] `NOTICE` con Ableton Link (GPLv2+, asio/Boost) y las referencias de protocolo.
- [x] `companion-module-foton/LICENSE` (MIT).
- [ ] **Commitear `branding/strob3/App.xcassets/`.** Hoy no está trackeado, así que `bundle.sh` falla en un clon limpio y el pbxproj modificado de la app de iPad apunta a esa carpeta.
- [x] Datos personales: quitada la ruta y el nombre del show real de los tests (queda `FOTON_TEST_SHOW`); `.mcp.json.example` con ruta relativa (`.mcp.json` pasa a `.gitignore`: al commitear, `git rm --cached .mcp.json`); `ableton_link.sh` pide la carpeta o `ABLETON_LINK_DIR` y explica cómo compilar el SDK.
- [x] Team ID y bundle id de iPad fuera del pbxproj: `Base.xcconfig` + `Local.xcconfig` ignorado (con `.example`).
- [ ] Commitear el trabajo pendiente (renombre a STROB3, acento, arreglo de los menús, rebrand de iPad). Hoy son 28 archivos modificados que no pasaron por un clon limpio.

### Usabilidad que deja atascado al probador
- [x] **Error de red legible.** Hoy el probador ve "No route to host" en el tooltip de un punto de 8 px (`DMXOutput.swift:364`, `ContentView.swift:166`). Traducir EHOSTUNREACH/EPERM a "macOS bloqueó la Red local" y mostrarlo como banner con botón "Abrir Ajustes". De paso, corregir el `errno` que se lee después del bucle.
- [x] **Camino a la primera luz.**
  - Banner "Show de ejemplo · salida apagada → Configurar salida".
  - `ContentUnavailableView` en el patch vacío.
  - Que la configuración de salida advierta cuando la interfaz es "Automática" con broadcast 255.255.255.255 en Wi-Fi.

---

## 2. Alta prioridad (P1): para el alpha, si cabe

- [x] **Socket DMX no bloqueante** (`DMXOutput.swift:211`): `O_NONBLOCK`, y ante EAGAIN/ENOBUFS se descarta el frame. Es la regla de que la salida nunca espera.
- [ ] **Carrera en `MIDISyncGenerator`** (`SyncService.swift:188-245`): proteger las variables con un lock o atómicos, y no girar cada 1 ms cuando MTC y clock están apagados.
- [ ] **`schemaVersion` en el show JSON** (`Show.swift:186`). Abrir un show más nuevo con una versión vieja hoy pierde campos en silencio.
- [ ] **Confirmaciones.**
  - ⌘Q y ⌘W con la salida activa o en modo Show.
  - `confirmationDialog` al borrar configuraciones de salida y mapeos MIDI, que viven en UserDefaults y no tienen deshacer.
- [ ] **Atajos de un solo ⌘ peligrosos** (⌘B blackout, ⌘K, ⌘R, ⌘G en `FotonApp.swift`): revisarlos, y bloquear las ediciones en modo Show.
- [ ] **Barra de estado:** blackout (badge rojo), remotos activos, DJ Link y los errores de puerto (DesignServer falla en silencio, `DesignServer.swift:18`).
- [ ] **Menús con `.fixedSize()`** (mismo bug de macOS 26 que el de DJ Link): `ContentView.swift:165`, `RemoteControlView.swift:80,85`, `PhaserPanel.swift:23,29`, y los menús de orden de Pattern y Follow.
- [x] **Bonjour publica el nombre del equipo** ("MacBook de …", `RemoteServices.swift:53`). Usar "STROB3-xxxx".
- [ ] **Higiene del repo:**
  - `README.md` en inglés (con una versión en español aparte): requisitos, instalación, quitar la cuarentena, cómo activar Link y la nota de marca, porque el logo STROB3 queda fuera de la licencia de código.
  - `CONTRIBUTING.md`, `SECURITY.md` (que liste los puertos: OSC 8000, 47811, web remote, 1051, 12523), `CODE_OF_CONDUCT.md` y `CHANGELOG.md`.
- [ ] **CI** en GitHub Actions (macos-latest): `swift build`, `swift test` y `npm test` de Companion.
- [ ] **Versión única `0.1.0-alpha.1`:**
  - Hoy está en 0.1 en Mac, 1.0 en iPad y 0.1.0 en Companion.
  - Agregar `CFBundleVersion`.
  - Crear el tag de git.
- [ ] **Release:** zip o DMG de `STROB3.app` + `STROB3 Decks.app` sin Link (o con Link si D1 = GPL), adjunto al release de GitHub.

## 3. Media (P2): durante el alpha

- [ ] **Localización:** String Catalog (`Localizable.xcstrings`) para Mac e iPad. Los textos armados a mano (p. ej. `SideDrawer.title`) se pasan a `LocalizedStringResource`. Unificar los términos mezclados ("Clear programmer", "Highlight", "Venue"…).
- [ ] **Servidores HTTP fuera del hilo principal**, con timeout de 5 s y tope de conexiones (`WebRemote.swift:21,29`, `DesignServer.swift:20`).
- [ ] **Autoguardado y snapshots de deshacer:** codificar en una cola de fondo (`ShowController.swift:66,2560,2582,2694`).
- [ ] **DJ Link:** sacar el I/O bloqueante de `Task.detached` y pasarlo a una cola propia, y poner un LRU en `metadataCache` (`DJLinkService.swift:216-247`).
- [x] **Bucles con conteos no confiables:** `DBServer.swift:225` y `RekordboxANLZ.swift:42`. Validar 1…6 en el paquete de posición (`DJLink.swift:345`).
- [ ] **Locks:** cambiar `os_unfair_lock` guardado en un `var` por `OSAllocatedUnfairLock` (`LightEngine.swift:56,152`), y proteger `OutputPump.onError`.
- [ ] **Force unwraps:**
  - `OFLBrowser.swift:53/61/90`: un fabricante con espacios hace crash.
  - `RemoteControlView.swift:114`: IPv6.
  - `DemoShow.swift:81-108`.
- [ ] **Tests:** NaN/inf en OSC y en el renderer; fuzz básico (bytes aleatorios y truncados) de `DJLink.parse`, `DBMessage.read`, `SongStructure`, `RekordboxPDB`, `ANLZ`, `ZipArchive` y `GDTFImporter`; y un test de que `OutputPump` sigue enviando sin engine.
- [ ] **Accesibilidad:** `accessibilityLabel` en unos 33 botones de solo ícono; estado que no dependa solo del color (conflictos de patch, puntos de estado); Dynamic Type en iPad.
- [ ] **Ayuda dentro de la app:** documentar los gestos con ⌥ (paneles, piso 3D, rotación) y ⌘L. Una hoja de atajos en el menú Ayuda.
- [ ] **Ventana mínima de 1200×720:** probar en un MacBook Air de 13" con el cajón abierto.

## 4. Después del alpha (P3)

- **Partir `ShowController`** (2.739 líneas) en `ShowDocument` (archivos, autoguardado, deshacer), `Exporters` y `CommandExecutor`. Es la principal barrera para contribuir. Se hace con tests verdes antes y después, no en el alpha.
- **Deshacer** con diffs en lugar de copiar el `Show` entero en cada edición.
- **Firma Developer ID, notarización y Sparkle** para actualizaciones.
- **Licencia propietaria de Ableton Link**, si D1 = MIT/Apache.

---

## Orden de trabajo propuesto

1. Decisiones D1–D6.
2. Ramas en paralelo:
   - a) crashes de red y parsers, con sus tests;
   - b) autenticación de DesignServer, web remote y OSC;
   - c) licencia, LEGAL, NOTICE, datos personales y xcconfig;
   - d) usabilidad P0: error de red legible y primera luz.
3. Commitear el trabajo pendiente y el xcassets; clon limpio → `swift build && swift test && ./scripts/bundle.sh`.
4. P1 (barra de estado, confirmaciones, `.fixedSize`, README en inglés, CI, versión).
5. Prueba real en la Mac del venue: clon limpio en otro usuario de macOS, primera luz por Art-Net y sACN, CDJ reales y remoto de iPad.
6. Si hace falta reescribir el historial (D4), hacerlo ahora. Después, primer push, tag `v0.1.0-alpha.1` y release.

**Estimación aproximada:** P0 lleva 2–3 días; P1, 2–3 días más.
