# Contribuir a STROB3 / Contributing

¡Gracias por ayudar! *Thanks for helping! An English summary follows each section.*

## Antes de empezar

- Para errores, abre un issue con: versión de macOS, qué hiciste, qué esperabas y qué pasó. Si puedes, adjunta
  el show (`.foton.json`) o un perfil que lo reproduzca.
- Para funciones grandes, abre un issue antes de programar, así acordamos el enfoque.
- Fallas de seguridad (alguien en la red controla o tumba la consola): no abras un issue público, sigue
  [SECURITY.md](SECURITY.md).

*Bugs: open an issue with macOS version, steps and a show file if possible. Discuss big features in an issue
first. Security issues: see SECURITY.md, not a public issue.*

## Compilar y probar

```bash
swift build
swift test
./scripts/bundle.sh   # build/STROB3.app (necesario para el permiso de Red local)
```

Requiere macOS 14+ y Xcode con Swift 6. La app de iPad está en `FotonRemote/` (copia
`Local.xcconfig.example` a `Local.xcconfig` para firmar con tu equipo). Ableton Link es opcional:
`./scripts/ableton_link.sh <carpeta>`.

*Requires macOS 14+ and Xcode with Swift 6. The iPad app lives in FotonRemote/.*

## Reglas del código

- La salida DMX nunca espera: si un frame no está listo, se repite el anterior o se salta. Nada en el hilo de
  salida puede bloquear.
- Todo lo que llega de la red, de un USB o de un archivo se trata como no confiable: valida tamaños y conteos,
  y agrega un caso a `Tests/FotonCoreTests/MalformedInputTests.swift`.
- La lógica va en `FotonCore` con tests; la UI (`Sources/Foton`) solo la presenta.
- Respeta [LEGAL.md](LEGAL.md): nada de descifrar bases de rekordbox ni desensamblar firmware, y no usar nombres
  de modelo de Pioneer como nombre de producto.
- `swift test` debe pasar antes de abrir el pull request.

*DMX output never waits. Treat network/USB/file input as untrusted and add a malformed-input test. Logic goes in
FotonCore with tests. Follow LEGAL.md. `swift test` must pass.*

## Licencia y CLA

STROB3 es GPLv3 o posterior. Para aceptar tu contribución necesitamos que firmes una vez el
[acuerdo de contribución](CLA.md) (CLA): comenta en tu primer pull request la frase que indica el documento.
El CLA permite al autor publicar también versiones con otros términos, como la app de iPad en la App Store;
todo lo que aportes seguirá disponible como software libre.

*STROB3 is GPL-3.0-or-later. Sign the CLA once by commenting on your first pull request. It lets the
maintainer also publish builds under other terms (the App Store iPad app); your work always stays free
software.*
