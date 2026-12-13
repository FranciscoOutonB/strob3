# Foton Remote (iPad)

Superficie de control táctil para Foton: executors (nivel, GO, atrás, flash, off), faders por luminaria,
planta táctil para seleccionar y control completo de la selección (dimmer, color, haz, posición con pad y espejos,
gobos y canales), pestaña de color (rueda, RGB, biblioteca, guardar preset; botones de color para las ruedas de color), grand master,
blackout, BPM y tap, master de velocidad, FX en vivo (strobe, blinder, chase), grupos y presets.
Tema oscuro, botones grandes y faders relativos (se agarran en cualquier punto, sin saltos).

## Uso

1. En Foton activa OSC (Ajustes → Control remoto; puerto 8000 por defecto). Foton se anuncia por
   Bonjour como `_foton-osc._udp`.
2. Abre Foton Remote en el iPad, en la misma red. Se conecta sola al primer Foton que encuentra;
   con el engrane puedes elegir otro o escribir IP y puerto a mano.
3. Si Foton deja de responder 3 s, la app lo marca y reintenta sola; al volver pide el estado completo.

FX: un toque los deja fijos (otro toque los apaga); mantener pulsado los hace momentáneos.

## Control de Xbox

Conecta un control de Xbox (Bluetooth o USB) a la iPad; funciona igual en Foton de la Mac (mismo `GamepadMapper`)
y en los dos modos de la app. La barra superior muestra el executor que manejan los botones.

- Sticks: pan/tilt de la selección (izquierdo grueso, derecho fino; LT/RT apretados = más preciso).
- Cruceta ← →: elige executor; ↑ ↓: su nivel (pasos de 10 %). A GO · B atrás · X flash (mientras se mantiene) · Y off.
- LB / RB: grupo anterior / siguiente. ≡: blackout. L3: home. R3: apuntar al marcador (Mac).
- Manteniendo ⧉: A tap · B FX off · X strobe · Y blinder (momentáneo) · ↑ ↓ grand master · ← → velocidad.

## Compilar

```bash
xcodebuild -project FotonRemote/FotonRemote.xcodeproj -scheme FotonRemote -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)' build
```

El proyecto depende del paquete local (`..`, producto `FotonCore`): la app usa el mismo protocolo OSC, color,
`Show`, Composer, `DMXRenderer`, `LightEngine`/`OutputPump` y `BandAnalyzer`/`AudioReactor` que Foton. Las pruebas
viven en `FotonCoreTests` (`swift test`). Ableton Link entra con LinkKit, el SDK de Ableton para iOS:
`./scripts/linkkit.sh` lo baja a `Vendor/LinkKit` (fuera de git, su licencia no deja redistribuirlo). Sin él, la app
compila sin Link. Ver `Base.xcconfig`, `LEGAL.md` y `docs/APP_STORE.md`.

## Show en esta iPad

En el engrane, «Show en esta iPad» hace que la iPad corra el show sola, sin la Mac:

- **Abrir show…**: el `.json` / `.foton` que guarda Foton (Archivos, iCloud Drive, AirDrop o «Abrir con» Foton).
  **Guardar** lo escribe en el mismo archivo con `ShowFile.encode` (lo mismo que guarda la Mac, sin perder nada);
  **Exportar…** lo manda a otro lado.
- **Recibir de Foton (Mac)**: con el control web de Foton encendido, descarga `GET http://<mac>:8080/api/show`.
- **Salida DMX**: Art-Net/sACN con el mismo render que Foton (`ShowRunner` + `LightEngine`), 40 Hz desde su
  propio hilo (`OutputPump` repite el último cuadro; nada de UI o red lo frena). Se elige la interfaz de la iPad y,
  si hace falta, otro destino. USB DMX no existe en iPad.
- **Audio reactivo**: micrófono o interfaz de audio (AVAudioEngine → `BandAnalyzer`) o R3NE Bands por OSC;
  mueve las reglas de audio del show igual que en Foton.

- **Phasers, Patrones y Patch** (pestañas que aparecen en este modo): crear y editar phasers y patrones de píxeles
  sobre la selección, y cambiar universo/dirección (con auto-patch y aviso de solapes). Va en vivo; «Guardar» lo
  escribe en el show y abre igual en la Mac.
- **MIDI** (engrane, en los dos modos): controladores USB, Bluetooth o de red, con los mapas de Foton (Estándar,
  APC mini mk2), aprender control por control y luces de feedback.

Toda la superficie (executors, faders, planta, color, FX, grupos, presets, BPM/tap) actúa sobre el show local
por `RemoteAction`, igual que en modo control remoto. Editar el show (guardar cues/presets) sigue siendo en la Mac.

## Protocolo

Envía los mensajes de `RemoteAction.oscMessage` (los mismos `/foton/...` de Companion) y además:

- `/foton/ping` → Foton responde `/foton/pong` (keep-alive; Foton olvida a un cliente tras 60 s sin mensajes).
- `/foton/speed f` (0…2) → master de velocidad.
- `/foton/fixture/N/level f` → intensidad de la luminaria número N en el programador, sin cambiar la selección.
- `/foton/fixture/N/select i` → selecciona la luminaria N (0 = sola, 1 = agregar/quitar); `/foton/selectnone`.
- `/foton/param s f` → control de la selección por id (`k:<canal>`, `pan`, `tilt`, `raw:<nombre>`), 0…1.
- `/foton/nudge f f` (grados, relativo, conserva el abanico), `/foton/position f f` (todas a ese punto), `/foton/mirror i i` (espejo pan, tilt).
- `/foton/color f f f i` (RGB 0…1, mezclar con blanco), `/foton/storepreset i` (guarda la selección en el pool de ese tipo; 4 = Color).

Feedback nuevo en `/foton/state` (se suma al existente, sin cambiar lo anterior):
`speed`, `exec/N/flash`, `groups`, `group/N/name|active`, `presets/F`, `preset/F/N/name|active`
(F = 1 Dimmer, 2 Posición, 3 Gobo, 4 Color, 5 Haz, 6 Control), `fixtures`,
`fixture/I/number|name|level|programmed|pos|selected|color` (por número; nivel de salida redondeado al 1 %),
`venue` (centro x/z, ancho, fondo), `sel/count|title|params`, `mirror`, `sel/color` (RGB visible de la selección), `sel/span` (pan y tilt de la cabeza más amplia), `sel/heads` (x, y, espejo por cabeza), `sel/param/I/id|label|group|value|display|programmed|steps|kind` (los pasos de una rueda de color llevan su color).

La interfaz se escala sola al tamaño del iPad; en el engrane se puede fijar el tamaño.

## Ruedas de color

Los botones salen de los slots del perfil. El importador GDTF separa los ChannelSets de las ruedas de color y de
gobos en pasos, con el color de cada slot. Los perfiles importados antes de este cambio no los tienen: vuelve a
importar el GDTF en Foton y cambia el tipo de esas luminarias (conserva el patch).
