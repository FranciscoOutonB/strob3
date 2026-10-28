# companion-module-foton

Módulo de [Bitfocus Companion](https://bitfocus.io/companion) para Foton. Ver `companion/HELP.md` para el uso.

## Desarrollo

Requiere Node 22+ y Companion 4 con la API de módulos 2.x.

```bash
npm install
npm test                 # tests de OSC y estado
npm run package          # genera el .tgz para instalar en Companion
```

Para probarlo sin empaquetar: en Companion activa **Developer modules** y apunta la carpeta de módulos de desarrollo al directorio que contiene esta carpeta.

## Protocolo

Comandos (Companion → Foton) por OSC bajo `/foton/...`; Foton responde a cada cliente con `/foton/state/...`. El módulo envía `/foton/subscribe` cada 10 s para seguir recibiendo estado.
