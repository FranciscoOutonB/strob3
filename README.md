# Foton

Control DMX para macOS en Swift/SwiftUI: patch de luminarias, librerías de perfiles y control espacial en 3D.

## Ejecutar

```bash
swift run Foton          # desarrollo
./scripts/bundle.sh      # crea build/Foton.app (necesario para el permiso de Red local de macOS)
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

## Estructura

- `Sources/FotonCore`: modelo, render DMX, protocolos, importador OFL y geometría (sin UI, con tests).
- `Sources/Foton`: app SwiftUI + SceneKit.

Ejes del mundo: X a la derecha, Y hacia arriba, Z hacia el público. Una rotación de 0 significa que la luminaria está colgada con el haz hacia abajo en tilt 0; para una en el piso usa roll Z = 180°.
