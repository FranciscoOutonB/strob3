# Pro DJ Link: compatibilidad y límites

Reglas para que Foton y Foton Decks se mantengan del lado seguro al hablar con equipos Pioneer DJ / AlphaTheta. Esto no es asesoría legal; antes de vender, valídalo con un abogado de propiedad intelectual.

## Qué hacemos y por qué es aceptable

- **Implementamos el protocolo de red por interoperabilidad.** El formato de los paquetes (anuncios, estado, beats, posición, dbserver) se tomó de documentación pública de ingeniería inversa. No copiamos código de terceros: Beat Link, dysentery y Crate Digger (licencia EPL) sirvieron solo como referencia del protocolo.
- **Leemos archivos sin cifrar del USB del DJ** (`export.pdb`, `ANLZ*.DAT/.EXT`), por dbserver o por NFS, igual que lo hace la CDJ.
- **Nos anunciamos con nombre propio.** Foton es "Foton" (dispositivo 7). Foton Decks anuncia "Foton Deck" y "Foton Mixer", nunca un modelo de Pioneer.

## Lo que no hacemos

1. **No desciframos bases de datos de rekordbox.** Esto incluye `master.db` (rekordbox 6/7) y `exportLibrary.db` ("Device Library Plus"), que están cifradas con SQLCipher. Saltarse ese cifrado podría contar como elusión de una medida tecnológica de protección, y esas leyes tienen menos excepciones. Si un equipo nuevo solo trae ese formato, se consulta a un abogado antes de escribir una línea.
2. **No analizamos binarios de rekordbox ni el firmware de los equipos.** La licencia de rekordbox lo prohíbe. Solo usamos lo que se ve en la red y en los archivos del USB.
3. **No usamos logos ni nombres de modelo de Pioneer como nombre de producto.** "Compatible con Pro DJ Link / CDJ" está bien. "Virtual CDJ" o "CDJ-3000" como nombre propio no.
4. **No suplantamos players por defecto.** "Hacerse pasar por un player" (pedir metadata con el número de otro player real) viene apagado. Solo se activa a mano en el panel Pro DJ Link.
5. **No escribimos en el USB ni en los equipos.** Solo leemos.

## Aviso que debe aparecer

En la app (Acerca de, panel Pro DJ Link), en la tienda y en el sitio:

> Compatible con Pro DJ Link. No afiliado ni respaldado por AlphaTheta/Pioneer DJ. Pioneer DJ, CDJ, DJM, rekordbox y PRO DJ LINK son marcas de sus respectivos dueños y se mencionan solo para indicar compatibilidad.

El texto vive en `ProDJLinkNotice` (`Sources/FotonCore/DJLink.swift`).

## Ableton Link

Link (tempo y compás compartidos con Live, Resolume, R3NE…) usa el SDK oficial de Ableton, que es **GPLv2+**. Foton es de código cerrado, así que:

- El SDK no entra en git (`Vendor/AbletonLink/`, solo el `module.modulemap` está versionado).
- `Package.swift` compila Link solo si encuentra `Vendor/AbletonLink/libabl_link.a`. Se pone con `./scripts/ableton_link.sh` y se quita con `./scripts/ableton_link.sh --off`.
- Una build con Link es **solo para uso local**. `./scripts/bundle.sh` avisa cuando la incluye.
- Para distribuir Foton con Link hay que pedir la licencia propietaria de Ableton (link-devs@ableton.com) y seguir sus reglas de nombre y logo. Sin ella, se distribuye sin Link (el panel ofrece MIDI clock).
