# Cambios

## Sin publicar (rama `alpha-0.1`, posterior a `bc46912`)

Reestructuración del motor de reproducción y de la salida DMX. Mac e iPad comparten ahora las mismas reglas de reproducción, el mismo reloj y el mismo despachador de comandos. Los detalles de arquitectura están en [docs/PLAYBACK.md](docs/PLAYBACK.md).

### Arquitectura del paquete

- Dos módulos nuevos de SwiftPM:
  - `FotonTiming` contiene `ShowClock`, `Tempo`, `BeatDivision` y `FrameMeter`.
  - `FotonOutput` contiene `DMXOutput`, `UDPSender`, `EnttecProOutput` y `OutputPump`.
- `FotonCore` depende de los dos y los reexporta con `@_exported` ([Modules.swift](Sources/FotonCore/Modules.swift)). Las apps y los clientes de SwiftPM no tienen que cambiar sus `import`.
- `OutputPump` sale de `LightEngine.swift`. `BeatDivision.swift`, `Tempo.swift` y `DMXOutput.swift` salen de `FotonCore`.

### Reproducción compartida (Mac e iPad)

- **`PlaybackEngine`** ([PlaybackEngine.swift](Sources/FotonCore/PlaybackEngine.swift)) resuelve GO, Back, Off y el disparo directo (tracking, prioridades, marcadores y phasers). Construye el `EngineInput` con `snapshot(...)`. Antes esta lógica estaba copiada en `ShowController` y en `ShowRunner`.
- **`HeldControls`** guarda Flash, Swap y los presets mantenidos. Solo suelta los ejecutores que arrancó ese mismo Flash.
- **`MarkerFade`** fija los extremos del fade de marcadores en tiempo absoluto. El motor interpola en su propia cola aunque la interfaz no publique. El host refleja la posición con `advanceMarkers`.
- **Documento y estado en vivo** ([PlaybackState.swift](Sources/FotonCore/PlaybackState.swift)):
  - `document` es lo que se guarda.
  - `show` es el documento con los cambios temporales de la reproducción encima: marcadores, phasers y tempo externo.
  - Por eso guardar a mitad de un fade o mientras se sigue a Link/MIDI/DJ Link ya no escribe el estado de la reproducción en el archivo.
  - Las ediciones manuales durante un fade se transfieren al documento, comparando por identificador.
  - Arrastrar un marcador durante un fade toma solo ese marcador; los demás siguen su trayectoria.
- El tempo externo (Link, MIDI clock, DJ Link) usa `followTempo` y ya no marca el show como modificado. Tap y el BPM manual sí editan el documento.
- `ShowRunner` (iPad) cumple `ConsoleTarget`. `ShowHost.showData()` exporta `runner.document`.

### Comandos de consola

- **`ConsoleCommand`** ([ConsoleCommand.swift](Sources/FotonCore/ConsoleCommand.swift)) reemplaza a `RemoteAction`, que queda como alias para no romper OSC, MIDI, Companion, el control web y el gamepad.
- **`ConsoleTarget.dispatch`** es un único despachador para Mac (`ShowController`) e iPad (`ShowRunner`). Valida los valores no finitos, el rango 0…1 y los números de ejecutor, grupo y preset fuera de rango.
- `execute(_:on:)` permite que los botones locales usen el `UUID` de la lista, que no cambia al reordenarlas.
- **`setParameter`** unifica los parámetros de la selección:
  - El remoto usa el ángulo de la primera cabeza y conserva el otro eje en la posición visible.
  - La P1-M recorre el rango propio de cada luminaria (`perFixtureRange`).
  - Admite `raw:<canal>`.
- **`ConsoleCommand.Design`** ejecuta las operaciones de diseño (MCP y CLI `foton-design`) sobre una copia. Solo se guarda una edición válida, y las consultas no crean pasos de deshacer ni reescriben el archivo.
- Los menús, la barra espacial, `LiveControls`, la P1-M y los servicios remotos usan `perform(...)`.
- La línea de comandos y la grabación de presets siguen solo en Mac. En el iPad local son no-ops.

### Historial y autoguardado (Mac)

- **`ShowHistory`** ([ShowHistory.swift](Sources/FotonCore/ShowHistory.swift)):
  - Deshacer y rehacer incluyen el programmer, con un límite de 200 pasos.
  - Las ediciones continuas se agrupan en ventanas de 0.5 s.
  - Los cambios que solo tocan el programmer no cambian la revisión del archivo.
  - "Cambios sin guardar" ahora se basa en revisiones: deshacer hasta lo guardado lo quita y borra el autoguardado.
- **`ShowAutosave`** ([ShowAutosave.swift](Sources/FotonCore/ShowAutosave.swift)):
  - Codifica fuera del hilo principal, con una sola captura pendiente.
  - Escribe a un archivo temporal y lo renombra.
  - Si falla la escritura, se conserva el archivo anterior y aparece una banda roja en la ventana.
  - Si la recuperación al abrir no se puede leer, se mueve a `Recuperación-<uuid>.foton.json`. Si tampoco se puede mover, el autoguardado se suspende para proteger el original.
- El historial de comandos se limita a 200 entradas.
- La apertura usa `ShowFile.decode` y el guardado escribe `document`.

### Salida DMX

- **`OutputPump`**:
  - Registra cada envío como `sent`, `repeated`, `dropped` o `failed` (`OutputStatistics`).
  - Mide la cadencia y el jitter con `FrameMeter`.
  - `onError` está protegido por un lock.
  - La salida puede probarse con un `FrameOutput` simulado.
- **`DMXOutput`**:
  - Si falla la apertura de UDP o de la interfaz, reintenta al cabo de 1 s y mientras tanto sigue atendiendo USB.
  - Cambiar de interfaz adelanta el reintento.
  - Si el envío devuelve `ENETDOWN`, `EADDRNOTAVAIL`, `ENXIO`, `EBADF` o `ENOTSOCK`, el socket se reabre en el siguiente cuadro.
  - `EAGAIN` y `ENOBUFS` cuentan como descarte, no como error.
  - `UDPSender` ahora comprueba el resultado de `setsockopt` al fijar la interfaz.
  - USB activo sin dispositivo elegido muestra un error.
- **`LightEngine`**:
  - Usa `OSAllocatedUnfairLock` y `ShowClock` (monotónico) en lugar de `Date`.
  - `step()` se serializa en la cola del motor.
  - Expone `performance` (Hz, render medio y pico, carga).

### Rendimiento

- `DMXRenderer` escribe en el universo dentro del diccionario, sin copiar 512 bytes por luminaria. Precalcula `hasMasterDimmer` y `hasCellDimmer` en `FixtureMode`.
- `Mixer` y `Composer` evitan el trabajo cuando no hay playbacks o el programmer está vacío.
- `selectedFixtures` usa un índice cuando hay más de cuatro.
- El visualizador 3D (`Stage3DView` y `PrevisDelta`) solo actualiza lo que cambió: montaje, orientación, apariencia o selección. Además:
  - Se guía por `outputRevision` en lugar de comparar todos los fixtures.
  - Libera de la caché los modelos del venue que ya no se usan.
  - `PlanSpacing` detecta etiquetas encimadas con una rejilla en lugar de comparar todas contra todas.
- Mediciones locales del 15-dic-2026:
  - Motor con 1,000 spots: mediana de 0.92 ms.
  - Previs con 1,000 cabezas: de 15 a 1.05 ms con 1 cambio, y de 20 a 6.2 ms con 1,000 cambios.

### Reloj

- `ShowClock` es el origen común del host y del motor. `ShowClock.elapsed` limita a 2 s la extrapolación del motor y también el avance del reloj del host.
- **Cambio de comportamiento:** el host antes limitaba el salto a 0.25 s. Ahora, tras un bloqueo de la interfaz de hasta 2 s, los efectos continúan en la fase que ya calculaba el motor en lugar de retroceder.

### Interfaz

- **Monitor de rendimiento** en Mac, en la barra en vivo y en Ajustes › Salida DMX: motor (Hz, media, pico, carga) y salida (Hz, jitter, enviados, repetidos, descartados, errores).
- **iPad:** nueva sección «Rendimiento en vivo» en Ajustes. Reemplaza la fila «Frames enviados».
- **Mac:** banda roja con el error de autoguardado.

### Pruebas y herramientas

- **Suites nuevas:**
  - `ConsoleCommandTests`
  - `FrameMeterTests`
  - `LiveRecoveryTests`
  - `OutputLoadTests`: carga con `FOTON_LOAD_TEST=1` y soak con `FOTON_SOAK_SECONDS`.
  - `PlaybackEngineTests`, que incluye `PlaybackIntegrationTests`.
  - `PlaybackStateTests`
  - `PrevisTests`
  - `RenderParityTests`
- `scripts/previs_bench.sh` y `scripts/PrevisBench.swift` miden la sincronización del visualizador con 1,000 cabezas.
- Documentación:
  - Nuevo [docs/PLAYBACK.md](docs/PLAYBACK.md).
  - README con los módulos nuevos.
  - ALPHA_PLAN marca como hecha la tarea de los locks.

### Verificación (21-dic-2026)

- `swift build`: OK.
- `swift test`: 321 pruebas en 73 suites, todas pasan. Antes eran 285.
- Proyecto de Xcode del iPad (`FotonRemote`) para el simulador: BUILD SUCCEEDED.
