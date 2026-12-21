# STROB3

<img src="branding/strob3/strob3-wordmark-amber.svg" alt="STROB3" width="360">

> Antes se llamaba Foton: el código (módulos `Foton`, `FotonCore`…) y los bundle ids conservan ese nombre.

Control DMX para macOS en Swift/SwiftUI: patch de luminarias, librerías de perfiles y control espacial en 3D.

## Ejecutar

```bash
swift run Foton          # desarrollo
./scripts/bundle.sh      # crea build/STROB3.app (necesario para el permiso de Red local de macOS)
swift test               # pruebas del núcleo
```

También puedes abrir `Package.swift` en Xcode.

## Qué hace

- **Salida DMX** por Art-Net (broadcast o unicast) y sACN/E1.31 (multicast o unicast), a 40 Hz, con varios universos.
- **Librerías**: perfiles genéricos incluidos + importación de JSON de [Open Fixture Library](https://open-fixture-library.org) (descarga el formato "OFL JSON" de cada luminaria). Detecta pan/tilt, 16 bit, color, shutter, ruedas de gobo/color con sus nombres.
- **Patch**: dirección automática, detección de solapes, varios modos por luminaria.
- **Control espacial**: cada luminaria tiene posición y rotación de montaje en metros/grados. Las cabezas móviles calculan pan/tilt para apuntar a un punto 3D (eligiendo la solución más cercana para no dar vueltas). "Seguir" las mantiene apuntadas; los efectos círculo/ocho/barrido mueven el objetivo y todas lo siguen en el espacio.
- **Vistas**: planta interactiva (arrastra el objetivo o mueve luminarias), visualizador 3D con haces (⌥clic en el piso mueve el objetivo) y monitor DMX.
- Shows guardados como JSON (⌘S / ⌘O).

## Pro DJ Link

Foton sigue a las CDJs por Pro DJ Link (BPM, beats, frases, metadata y waveform). Para probar sin equipos, `./scripts/bundle.sh decks` crea **STROB3 Decks.app**, players virtuales que hablan el mismo protocolo.

Compatible con Pro DJ Link. No afiliado ni respaldado por AlphaTheta/Pioneer DJ. Qué hacemos y qué no con el protocolo: [LEGAL.md](LEGAL.md).

## Licencia

STROB3 es software libre bajo la **GPLv3 o posterior** ([LICENSE](LICENSE), avisos de terceros en [NOTICE](NOTICE)). Para contribuir hay que firmar una vez el [CLA](CLA.md): ver [CONTRIBUTING.md](CONTRIBUTING.md). El nombre y el logo de STROB3 no entran en la licencia. Fallas de seguridad: [SECURITY.md](SECURITY.md).

## Estructura

- `Sources/FotonCore`: modelo, reproducción, render DMX, comandos, importadores y geometría. Mantiene disponibles los tipos de los dos módulos siguientes.
- `Sources/FotonTiming`: reloj monotónico, tempo, divisiones musicales y medición del rendimiento.
- `Sources/FotonOutput`: envío independiente por Art-Net, sACN y USB, con estadísticas de transmisión.
- `Sources/Foton`: app SwiftUI + SceneKit.
- `Sources/FotonDecks`: players virtuales de Pro DJ Link para pruebas.
- `Sources/FotonDesign`: `foton-design`, CLI y servidor MCP para diseñar el rig.
- `FotonRemote/`: app de iPad (proyecto de Xcode) para controlar Foton por OSC o ejecutar un show local. Ver [FotonRemote/README.md](FotonRemote/README.md).

Consulta la [arquitectura de reproducción y salida DMX](docs/PLAYBACK.md) para seguir el recorrido de un cue y entender los contadores de salida.

Ejes del mundo: X a la derecha, Y hacia arriba, Z hacia el público. Una rotación de 0 significa que la luminaria está colgada con el haz hacia abajo en tilt 0; para una en el piso usa roll Z = 180°.
