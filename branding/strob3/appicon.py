"""Ícono de app STROB3 en paleta Xenón ámbar (macOS con margen + iOS a sangre)."""
import gen
AMBER_HI, AMBER, AMBER_LO, INK = "#FFC53A", "#FFB000", "#F29A00", "#0E0B07"
S = gen.GLYPHS["S"]

def svg(full_bleed):
    W = 1024
    if full_bleed:
        x0, size, rx = 0, 1024, 0
    else:  # plantilla macOS: cuadro de 824 con margen de 100 y radio ~185
        x0, size, rx = 100, 824, 185
    cell = size * 0.58 / 6
    k = cell / gen.U
    gw, gh = 5 * cell, 6 * cell
    ox = x0 + (size - gw) / 2
    oy = x0 + (size - gh) / 2
    path = gen.glyph_path(S, 0, 0)
    shadow = "" if full_bleed else (
        f'<rect x="{x0}" y="{x0+12}" width="{size}" height="{size}" rx="{rx}" fill="#000" opacity=".28" filter="url(#b)"/>')
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {W}">
<defs>
 <linearGradient id="g" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{AMBER_HI}"/><stop offset=".55" stop-color="{AMBER}"/><stop offset="1" stop-color="{AMBER_LO}"/></linearGradient>
 <radialGradient id="glow" cx=".5" cy=".38" r=".6"><stop offset="0" stop-color="#FFF3C4" stop-opacity=".55"/><stop offset="1" stop-color="#FFF3C4" stop-opacity="0"/></radialGradient>
 <filter id="b" x="-10%" y="-10%" width="120%" height="120%"><feGaussianBlur stdDeviation="14"/></filter>
</defs>
{shadow}
<rect x="{x0}" y="{x0}" width="{size}" height="{size}" rx="{rx}" fill="url(#g)"/>
<rect x="{x0}" y="{x0}" width="{size}" height="{size}" rx="{rx}" fill="url(#glow)"/>
<g transform="translate({ox:.2f},{oy:.2f}) scale({k:.5f})"><path fill="{INK}" d="{path}"/></g>
</svg>'''

open("appicon/strob3-appicon-macos.svg", "w").write(svg(False))
open("appicon/strob3-appicon-ios.svg", "w").write(svg(True))
