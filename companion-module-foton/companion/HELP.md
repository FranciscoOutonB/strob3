## Foton

Controla [Foton](https://github.com/francisco-outon/foton) (control DMX para macOS) desde Companion y Stream Deck, con feedback en vivo.

### Configuración
1. En Foton abre **Control remoto** (barra superior) y activa **Recibir OSC**. Anota el puerto (8000 por defecto) y la IP del Mac.
2. En Companion agrega una conexión **Foton** con esa IP y puerto.
3. El estado pasa a OK en cuanto Foton responde.

### Acciones
GO, Atrás, Off (de la lista seleccionada o de un executor), Ir a cue (admite decimales), nivel de executor, Clear, Tap tempo, BPM, Grand master, Blackout, Highlight, aplicar preset, seleccionar grupo **Flash/Swap de executor**, **Strobe/Chase en tempo**, **Blinder**, **Apagar FX** y **Comando**: cualquier línea de comandos de Foton (`1 thru 4 at 50`, `group 2 preset 4.1`, `goto cue 3 seq 2`…).

### Feedbacks
Blackout, Highlight, Strobe, Chase, Blinder, programmer con valores, executor reproduciendo, executor en una cue concreta, lista seleccionada.

### Variables
`show`, `bpm`, `master`, `blackout`, `highlight`, `strobe`, `chase`, `blinder`, `programmer`, `selected_list`, `executors` y por cada executor `exec_N_name`, `exec_N_cue`, `exec_N_cuename`, `exec_N_level`, `exec_N_active`.

### Presets
Reproducción (GO, Atrás, Off, Clear, Tap, Blackout, Highlight), Executors 1–8 con nombre y cue actual, presets de color 4.1–4.4, y FX en vivo (Strobe, Blinder y Chase mientras se mantiene, flash de executors 1–8).
