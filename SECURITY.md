# Seguridad / Security

STROB3 controla luces en eventos en vivo y abre servicios en la red local. Una falla que permita a alguien de la
red tumbar la consola, controlar el show sin permiso o leer archivos es grave.

**Reporta en privado:** en GitHub, pestaña *Security* → *Report a vulnerability*. No abras un issue público.
Respondemos en cuanto podamos y te avisamos cuando haya arreglo.

*Report privately through GitHub's "Report a vulnerability" (Security tab), not a public issue.*

## Servicios que abre STROB3

| Servicio | Puerto | Quién llega | Protección |
|---|---|---|---|
| OSC (control remoto, iPad, Companion) | UDP 8000 (configurable), anunciado por Bonjour | red local | los equipos nuevos esperan aprobación en Ajustes; este Mac siempre puede |
| Control web | TCP 8080 (configurable), apagado por defecto | red local | clave en el enlace; acciones solo por POST |
| API de diseño (`foton-design`, MCP) | TCP 47811, solo 127.0.0.1 | este Mac | clave en un archivo 0600; rechaza navegadores |
| dbserver (Pro DJ Link, metadata para CDJ) | TCP 1051 y 12523 | red local | solo lectura de la librería; tamaños y conexiones con tope |
| Art-Net / sACN / Pro DJ Link | UDP 6454, 5568, 50000–50002 | red local | salida y escucha de protocolos de show |

Recomendación para shows: usa una red de luces separada de la red pública del venue.
