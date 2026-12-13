# App de iPad en la App Store: qué falta

Revisión del 13 dic 2026. Los arreglos de código ya están hechos: el build de Release compila con LinkKit, el manifiesto de privacidad, la declaración de cifrado, la pantalla «Acerca de» y el show demo al primer arranque. Lo que sigue depende de Apple, de tu cuenta o de una decisión tuya.

## A. Código

- [x] **Ableton Link con LinkKit** (SDK de Ableton para iOS, licencia propia de Ableton, sin regalías):
  - Se instala con `./scripts/linkkit.sh` en `Vendor/LinkKit`. No va en git porque la licencia no deja redistribuir el SDK.
  - En Ajustes → Sincronía, la fila «Ableton Link» muestra su estado y abre el panel de LinkKit, como piden sus guías de UI.
  - LinkKit muestra sus propias notificaciones dentro de la app («1 Link»).
  - Link se desactiva al pasar a segundo plano y se reactiva al volver.
  - La fase «LinkKit y licencias» copia `LinkKitResources.bundle` a la app, y en Release **falla** si el binario trae la Link GPL (`abl_link`).
- [x] `PrivacyInfo.xcprivacy`:
  - sin tracking y sin datos recolectados;
  - UserDefaults con el motivo `CA92.1`;
  - tiempo desde el arranque con el motivo `35F9.1` (`systemUptime` y `mach_absolute_time`).
- [x] `ITSAppUsesNonExemptEncryption = NO` en el Info.plist.
- [x] Pantalla **«Acerca de»** (Ajustes → al final): versión, licencia GPL, privacidad, aviso de fotosensibilidad y marcas.
- [x] **Funciona sin equipo:** una instalación nueva arranca en «Show en esta iPad» con el show demo (`Show.demo()`, el mismo de la Mac).
- [ ] **URL del código fuente** en `AboutView.sourceURL` (hoy está en `nil` y no se muestra el enlace). Depende de D6, el nombre del repositorio. La GPL exige ofrecer el código, así que tiene que estar antes de subir.
- [ ] **Entitlement de multicast** (`com.apple.developer.networking.multicast`). Es lo más urgente porque **Apple tiene que aprobarlo** y tarda de días a semanas. Ahora lo necesitan dos cosas:
  - el Art-Net por broadcast y el sACN multicast;
  - **Ableton Link**, que descubre a las otras apps por multicast.

  Se pide en developer.apple.com/contact/request/networking-multicast, como consola DMX que usa Art-Net, sACN y Ableton Link. Cuando lo aprueben hay que agregar `FotonRemote.entitlements` con la clave y `CODE_SIGN_ENTITLEMENTS`. El simulador no lo necesita, por eso ahí Link ya funciona.

## B. Decisiones

- [ ] **Bundle id** (D2 del plan). Hoy es `com.fran.fotonremote`, y no se puede cambiar después de la primera subida.
- [ ] **Solo iPad o universal.** Hoy está en `TARGETED_DEVICE_FAMILY = 1,2`, que exige capturas de iPhone y que Apple la revise también en iPhone. Para solo iPad: `2`.
- [ ] `UIRequiresFullScreen = YES` está obsoleto en iPadOS 26. Sigue funcionando, pero conviene probar la app en ventanas de tamaño libre.
- [ ] Nombres de terceros en la UI: el preset «APC mini mk2» debería decir «Compatible con Akai APC mini mk2».
- [ ] Una instalación nueva tiene «Mandar DMX» encendido por broadcast. Hay que decidir si el demo debe arrancar con la salida apagada, para no mandar DMX a una red ajena sin que el usuario lo pida.

## C. Ableton Link antes de cada versión

- [ ] Pasar el **plan de pruebas de Ableton** (ableton.github.io/link → Test plan) contra LinkHut, que viene en el zip de LinkKit:
  - tempo;
  - fase y compás;
  - entrada y salida de peers;
  - segundo plano.
- [ ] Usar una versión **estable** de LinkKit. Hoy es la 4.1.3; la 5.0 está en beta.
- [ ] Si la descripción de la tienda menciona Link, seguir la guía de promoción, que viene como `Ableton_Link_Promotion.pdf` en el zip de LinkKit. El nombre va completo, «Ableton Link», y para la insignia se usa la de los assets.
- [ ] Opcional: pedir que STROB3 aparezca en ableton.com/link escribiendo a link-devs@ableton.com. Hay que mandar un ícono JPEG de al menos 400×400, una descripción de hasta 200 caracteres y el enlace a la tienda.

## D. Fuera del código (cuenta de Apple y App Store Connect)

- [ ] Apple Developer Program (99 USD al año) y aceptar los acuerdos. Para una app gratis no hace falta cuenta bancaria.
- [ ] App ID con el bundle id definitivo y el capability de multicast cuando lo aprueben. Firma automática con tu equipo en `FotonRemote/Local.xcconfig`.
- [ ] Registro en App Store Connect:
  - Nombre (verificar que «STROB3» esté libre), subtítulo, descripción, palabras clave y categoría (Música o Productividad).
  - En la descripción, aclarar que la app corre shows sola, controla la app de Mac y se sincroniza con Ableton Link.
  - Incluir el aviso de fotosensibilidad.
- [ ] **URL de política de privacidad** (obligatoria) y **URL de soporte**. Pueden estar en GitHub Pages. La política es el mismo texto de «Acerca de → Privacidad».
- [ ] Etiqueta de privacidad: «No se recolectan datos».
- [ ] Cumplimiento de exportación: «No usa cifrado». Ya está declarado en el Info.plist.
- [ ] Clasificación de edad: 4+.
- [ ] Capturas de iPad de 13" (2064×2752 o 2752×2064), más las de iPhone de 6,9" si la app queda universal. El show demo sirve para tomarlas.
- [ ] Notas para la revisión:
  - qué es una consola DMX;
  - que la app abre sola con el show demo y no necesita equipo;
  - un enlace a un video con equipo real.
- [ ] Subir con Xcode → Organizer y probar primero en TestFlight interno.

## Ya está bien

- Deployment target iOS 17, launch screen y las 4 orientaciones de iPad.
- Ícono `STROB3.icon` compilado en `Assets.car` y acento ámbar.
- Textos de permisos:
  - `NSLocalNetworkUsageDescription`;
  - `NSBonjourServices` (`_foton-osc._udp`);
  - `NSMicrophoneUsageDescription` (el micrófono se usa para el audio reactivo).
- `NSAllowsLocalNetworking`, archivos compartidos y tipo de documento del show.
- No hay SDKs de tracking ni descarga de código ejecutable. El único SDK de terceros es LinkKit.
- En el iPad no aparecen Pioneer, CDJ ni rekordbox.
