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

## Licencia de STROB3

- El código es **GPLv3 o posterior** ([LICENSE](LICENSE), [NOTICE](NOTICE)). El módulo de Companion es MIT.
- **Doble licencia.** El autor es dueño del copyright y, con el [CLA](CLA.md) que firma cada contribuidor, puede
  publicar el mismo código también con otros términos. Así sale la app de iPad en la App Store, cuyos términos
  no son compatibles con la GPL. Terceros pueden compilar y repartir la app de iPad bajo la GPL, pero no
  publicarla en la App Store.
- Sin CLA firmado no se acepta ningún cambio: un solo parche sin CLA en el código que usa el iPad bloquea la
  versión de la App Store.
- **Marca.** El nombre y el logo de STROB3 (`branding/`) no entran en la GPL. Un fork debe usar otro nombre y logo.

## Ableton Link

Link (tempo y compás compartidos con Live, Resolume, R3NE…) usa el SDK oficial de Ableton, que es **GPLv2 o
posterior**, compatible con la GPLv3 de STROB3:

- El SDK no está en git (`Vendor/AbletonLink/`, solo se versiona `module.modulemap`). Se instala con
  `./scripts/ableton_link.sh <carpeta>` y se quita con `--off`. `Package.swift` lo compila solo si encuentra
  `Vendor/AbletonLink/libabl_link.a`.
- **Mac (GitHub):** las builds con Link se pueden distribuir bajo la GPL. `bundle.sh` copia dentro de la app el
  LICENSE de STROB3, el NOTICE y el LICENSE.md de Link. Cada release debe apuntar al código fuente exacto (tag de git).
- **iPad:** usa **LinkKit**, el SDK de Ableton para iOS, bajo la *Ableton Link SDK License* (no GPL). Esa licencia
  permite publicar en la App Store, gratis y sin regalías, pero prohíbe redistribuir el SDK y cobrar Link como compra
  dentro de la app. Por eso LinkKit tampoco está en git: `./scripts/linkkit.sh` lo baja a `Vendor/LinkKit/`. El
  build de Release falla si el binario trae la Link GPL (`abl_link`). Reglas de Ableton que cumple la app: panel de
  ajustes de LinkKit (fila «Ableton Link» con su estado), notificaciones de LinkKit, Link inactivo en segundo plano y
  plan de pruebas de Ableton antes de cada versión (ver `docs/APP_STORE.md`).
- Sin Link, el panel ofrece MIDI clock.

*Esto no es asesoría legal: valida la doble licencia y el CLA con un abogado antes del primer contribuidor externo.*
