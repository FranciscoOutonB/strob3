# Reproducción y salida DMX

En macOS, `ShowController` recibe los controles del operador. En iPad, cuando el show corre localmente, `ShowHost` delega en `ShowRunner`. Ambos usan las mismas reglas en [PlaybackEngine](../Sources/FotonCore/PlaybackEngine.swift).

| Componente | Responsabilidad |
| --- | --- |
| `HeldControls` | Recuerda qué botones siguen pulsados y qué ejecutores arrancó Flash para soltarlos al terminar. |
| `PlaybackEngine.perform` | Resuelve GO, Back, Off y disparo directo, incluyendo tracking, prioridades, marcadores y phasers. |
| `PlaybackEngine.snapshot` | Combina el show, los ejecutores y los controles en un valor de tipo `EngineInput`. |
| `LightEngine` | Calcula la mezcla, los efectos, el movimiento espacial y los universos DMX en su propia cola. |
| `OutputPump` | Envía el último cuadro publicado a 40 Hz en otra cola. Si el cálculo se retrasa, repite el cuadro. |

## Comandos de consola

[ConsoleCommand](../Sources/FotonCore/ConsoleCommand.swift) define los controles en vivo. `RemoteAction` sigue siendo un alias compatible con OSC, MIDI, Companion, el control web y el gamepad. Mac y iPad ejecutan los comandos en el hilo del host, sin añadir una cola entre el fader y el siguiente cuadro.

- Usa `perform(.go(list: nil))` para la lista seleccionada. Los números de ejecutor empiezan en 1. Si el operador indica un número que no existe, el comando se ignora.
- Para botones asociados directamente a una lista, usa `execute(.go, on: id)`. El identificador permanece estable al reordenar listas.
- Los controles de posición remotos usan el ángulo del primer cabezal y mantienen el otro eje en la posición visible. Cada fader de la P1-M recorre el rango propio de cada luminaria.
- La línea de comandos y la grabación de presets siguen disponibles en Mac. El iPad en modo remoto delega esas operaciones en Mac.
- MCP y la CLI de diseño usan `ConsoleCommand.Design` sobre una copia. El host recibe un documento para guardar solo cuando termina una edición válida. Las consultas conservan el historial y el archivo.

Para comprobar la equivalencia entre superficies simuladas ejecuta `swift test --filter ConsoleCommandTests`.

## Documento y estado en vivo

En Mac y iPad, `document` contiene los datos que se escriben al archivo. La propiedad `show` presenta esos datos con los cambios temporales de [PlaybackState](../Sources/FotonCore/PlaybackState.swift). El formato JSON sigue siendo el de `Show`.

| Acción | Efecto al guardar |
| --- | --- |
| GO, Back u Off | Se conservan las posiciones y los estados iniciales de los phasers del documento. |
| Guardar a mitad de un fade | El archivo conserva la programación del cue. La reproducción continúa. |
| Arrastrar un marcador durante un fade | El operador toma el control de ese marcador. Se guarda la posición editada y los demás siguen su trayectoria. |
| Cambiar el nombre de un phaser activo | Se guarda el nombre. El cue sigue controlando su reproducción. |
| Seguir el tempo de Link, MIDI o DJ Link | El tempo externo solo afecta a la sesión. Tap y el ajuste manual sí editan el BPM del documento. |
| Store Cue en Mac | Captura del estado en vivo los cambios de marcadores y phasers que corresponden a esa lista. |

El guardado, la recuperación automática de Mac, la descarga web y la exportación del iPad usan el documento. Para editar desde un control, usa `show` o `liveEdit` en Mac y `ShowRunner.edit` en iPad. El motor compara los valores visibles por identificador para conservar las ediciones aunque se reordenen elementos.

En Mac, [ShowHistory](../Sources/FotonCore/ShowHistory.swift) incluye el programmer en deshacer y rehacer. Los cambios exclusivos del programmer mantienen la revisión del archivo. Guardar crea un límite entre ediciones consecutivas y deshacer hasta esa revisión elimina el indicador de cambios pendientes.

## Tiempo y continuidad

El host y el motor comparten el mismo origen monotónico de `ShowClock`. Cuando la interfaz tarda en publicar, el motor extrapola los segundos y beats de efectos hasta dos segundos. El host aplica el mismo límite al retomar el reloj. Los fades de cues y marcadores usan el tiempo absoluto del show. El motor calcula la interpolación a partir de los extremos originales y el host refleja la posición en la vista en vivo para editar y grabar cues.

Mantén el envío independiente del render y de SwiftUI. En particular, evita esperar un cuadro nuevo o ejecutar trabajo de interfaz dentro de la cola de salida.

## Monitor de rendimiento

En Mac abre el monitor DMX o los ajustes de Salida DMX. En iPad abre Ajustes con un show local y busca «Rendimiento en vivo».

[FrameMeter](../Sources/FotonTiming/FrameMeter.swift) acumula muestras en ventanas de aproximadamente un segundo. Cada cola mantiene su propio medidor. Las vistas leen los resultados dos veces por segundo. Una ventana con dos segundos de antigüedad deja de mostrarse.

| Lectura | Interpretación |
| --- | --- |
| Motor | Frecuencia de cálculo de cuadros, incluso con la salida desactivada. |
| Render medio y pico | Tiempo desde el inicio del cálculo hasta publicar el cuadro para la salida. |
| Carga | Tiempo medio de render dividido entre el presupuesto por cuadro. A 40 Hz, 5 ms representan el 20 % de los 25 ms disponibles. Puede superar el 100 %. Es independiente del porcentaje de CPU del sistema. |
| Salida DMX | Envíos locales completos por segundo, incluidas las repeticiones. Sin salida activa se elimina la muestra anterior. |
| Jitter máximo | Mayor desviación absoluta del intervalo entre inicios de envíos exitosos respecto al periodo objetivo. Con menos de dos envíos no hay intervalo que medir. |

Un pico de render por encima de 25 ms puede coincidir con repeticiones aun si la frecuencia de salida se mantiene estable. Un intervalo de 50 ms entre envíos a 40 Hz representa 25 ms de jitter. La medición local no incluye la latencia hasta el receptor.

## Lectura de los contadores

Cada envío abarca todos los universos y salidas solicitadas en ese ciclo. Un envío completo indica que el sistema local aceptó todas las escrituras. La recepción en una luminaria requiere una comprobación aparte.

- **Enviados** incluye los cuadros repetidos. Con la salida desactivada el contador se detiene.
- **Repetidos** cuenta reenvíos de la misma publicación. Dos cuadros recién renderizados con bytes iguales cuentan como publicaciones diferentes.
- **Descartados por congestión** registra ciclos con un búfer UDP lleno.
- **Con error** incluye fallos de interfaz, destino o USB. Si un ciclo tiene congestión y error, se registra como error.

Para probar la continuidad con una salida simulada, ejecuta `swift test --filter PlaybackIntegrationTests`. Para comprobar la cadencia real, mide los paquetes en un receptor externo durante una edición continua y con el visualizador 3D activo.

## Prueba de carga sin hardware

Ejecuta esta prueba por separado, con la Mac en reposo para reducir el ruido de otras tareas.

```sh
FOTON_LOAD_TEST=1 swift test -c release --filter OutputLoadTests
```

[OutputLoadTests](../Tests/FotonCoreTests/OutputLoadTests.swift) crea cabezas Spot de 16 canales con dos phasers activos, de intensidad y movimiento. No hay cues activos, programmer, render 3D ni tráfico de red. Para cada tamaño del rig se descartan diez cuadros de calentamiento y se miden 200 llamadas síncronas a `LightEngine.step()`. El tiempo incluye la entrega a la cola del motor y la publicación del resultado. El p95 es el tiempo que no superó el 95 % de los cuadros.

Medición local del 15 de diciembre de 2026 en Release. Cada columna corresponde a una corrida. Los tiempos pueden variar con la carga del sistema.

| Spots | Universos | Mediana anterior | Mediana optimizada | p95 anterior | p95 optimizado |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 100 | 4 | 0.126 ms | 0.095 ms | 0.185 ms | 0.229 ms |
| 500 | 16 | 0.666 ms | 0.477 ms | 0.861 ms | 0.886 ms |
| 1,000 | 32 | 1.461 ms | 0.918 ms | 2.288 ms | 1.253 ms |

Ningún cuadro medido superó los 25 ms. La mediana bajó en los tres tamaños, aunque el p95 subió ligeramente en los dos menores.

La segunda parte usa el temporizador real de salida y un receptor en memoria que arma paquetes Art-Net. Durante un segundo el motor deja de publicar por completo. Después el motor vuelve a calcular durante cinco segundos sin nuevas entradas del host. En la corrida optimizada se contaron 241 envíos, incluidos 40 repetidos, a 40.00 Hz con un intervalo máximo de 25.933 ms. La prueba falla si no se repite el último cuadro, si el dimmer no cambia al reanudar, si hay errores, si la media baja de 38 Hz o si un intervalo alcanza 100 ms. Estos umbrales detectan pausas importantes y no garantizan la cadencia de una red física.

## Prueba del visualizador de Mac

Ejecuta `./scripts/previs_bench.sh` en macOS con el sistema de compilación de Xcode para SwiftPM. El script crea una escena de 1,000 cabezas móviles con el coordinador de producción y un controlador simulado. No abre un show ni activa las salidas. Mide 31 sincronizaciones por escenario y comprueba la longitud del haz, la selección, el blackout, el movimiento independiente del marcador y la eliminación de nodos después de reordenarlos.

En la comparación local del 15 de diciembre de 2026, con el coordinador compilado con `-O` y FotonCore en Debug, se obtuvo lo siguiente.

| Cambios de inclinación por cuadro | Mediana anterior | Mediana con actualización selectiva |
| ---: | ---: | ---: |
| 1 de 1,000 | 14.99 ms | 1.05 ms |
| 1,000 de 1,000 | 20.29 ms | 6.23 ms |

La prueba mide el tiempo de CPU para sincronizar nodos de SceneKit en memoria. La creación de la escena, la presentación en pantalla, el trabajo de GPU y la transmisión DMX quedan fuera de esa medición. Cada cámara conserva su propia referencia del último cuadro. Cambiar la calidad descarta esa referencia y reconstruye los nodos.

## Fase 7 · Estabilidad en vivo

Si falla la apertura de UDP o la selección de interfaz, STROB3 reintenta al cabo de un segundo y sigue atendiendo USB. Cambiar de interfaz adelanta el reintento al siguiente cuadro. Si un envío informa que cayó la red o perdió su dirección local, la salida termina de procesar los demás universos y vuelve a abrir el socket en el próximo cuadro. La congestión transitoria cuenta como descarte. Los envíos se contabilizan localmente y no confirman recepción en el nodo.

El autoguardado conserva como máximo una captura pendiente además de la que se está codificando. Si falla la escritura, se mantiene el archivo anterior y aparece un aviso hasta que se guarde correctamente o se descarte. Si la recuperación al abrir falla, STROB3 indica la ruta de la copia preservada. Si tampoco se puede mover, protege el original y suspende el autoguardado durante esa sesión. En ese caso guarda manualmente el show. El historial de comandos conserva las últimas 200 entradas y cada vista 3D libera de su caché los modelos que ya no utiliza el recinto.

### Prueba sostenida

Ejecuta en macOS con el equipo despierto. La duración mínima es de 30 segundos. Sin la variable de entorno, Swift omite esta prueba. Para una jornada de ocho horas usa 28800 segundos.

```sh
FOTON_SOAK_SECONDS=120 swift test -c release --filter OutputSoakTests
```

El motor y la salida usan temporizadores independientes a 40 Hz. El receptor en memoria arma paquetes Art-Net de 32 universos para 1,000 spots. Cada 30 segundos el host deja de publicar por cinco segundos. Por cada 400 intentos se simulan cinco errores consecutivos y un descarte por congestión. Se mide la separación entre intentos, incluidos los fallidos. La prueba exige al menos 38 Hz, intervalos inferiores a 100 ms, recuperación de errores y un aumento final de memoria residente del proceso inferior a 64 MiB respecto a la primera muestra a los cinco segundos. El pico se estima con muestras cada cinco segundos.

En la corrida local de 120 segundos del 15 de diciembre de 2026 hubo 4,801 intentos a 40.00 Hz, con una separación máxima de 28.16 ms. Se completaron 4,729 envíos, incluidos seis repetidos. Se registraron los 60 fallos, los 12 descartes y las 12 recuperaciones previstos. La memoria residente pasó de 44 a 45 MiB y el máximo muestreado fue de 45 MiB. La prueba cubre motor y salida simulada. Falta validar una jornada completa con la interfaz gráfica, el visualizador y los equipos de red y USB reales.
