import os, sys
sys.path.insert(0, '.')
from gen import wordmark, glyph_path, GLYPHS, U
out = sys.argv[1]; os.makedirs(out, exist_ok=True)
L = ["S","T","R","O","B","3"]
d, w, h = wordmark(L)
# Paleta Xenón ámbar
AMBER, ORANGE, INK = "#FFB000", "#FF6A00", "#0E0B07"
def wm(color, bg=None, pad=U):
    rect = f'<rect x="{-pad:.1f}" y="{-pad:.1f}" width="{w+2*pad:.1f}" height="{h+2*pad:.1f}" fill="{bg}"/>' if bg else ""
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{-pad:.1f} {-pad:.1f} {w+2*pad:.1f} {h+2*pad:.1f}">'
            f'{rect}<path fill="{color}" d="{d}"/></svg>')
def icon(bg, fg):
    # same framing as the R3NE icon: one glyph, 5x6 cells, centred on a full-bleed square
    S = 512; cell = 66.0
    k = cell / U
    gw, gh = 5 * cell, 6 * cell
    ox, oy = (S - gw) / 2 / k, (S - gh) / 2 / k
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {S} {S}"><rect width="{S}" height="{S}" fill="{bg}"/>'
            f'<g transform="scale({k:.4f})"><path fill="{fg}" d="{glyph_path(GLYPHS["S"], ox, oy)}"/></g></svg>')
files = {
    "strob3-wordmark-amber.svg": wm(AMBER),
    "strob3-wordmark-amber-on-ink.svg": wm(AMBER, INK),
    "strob3-wordmark-orange.svg": wm(ORANGE),
    "strob3-wordmark-black.svg": wm(INK),
    "strob3-wordmark-white-on-black.svg": wm("#FFFFFF", INK),
    "strob3-icon-amber.svg": icon(AMBER, INK),
    "strob3-icon-ink.svg": icon(INK, AMBER),
}
for n, s in files.items():
    open(os.path.join(out, n), "w").write(s)
# presentation sheet: plain groups (nested <svg> renders badly in some viewers)
W, H = 1600, 1800
k = 1400 / (w + 2*U)          # wordmark scale
bh = (h + 2*U) * k
def band(y, bg, color):
    return (f'<rect x="0" y="{y:.1f}" width="{W}" height="{bh+60:.1f}" fill="{bg}"/>'
            f'<g transform="translate({100+U*k:.1f},{y+30+U*k:.1f}) scale({k:.4f})"><path fill="{color}" d="{d}"/></g>')
def icon_g(x, y, size, bg, fg):
    cell = size * 66 / 512; kk = cell / U
    ox = (size - 5*cell) / 2 / kk; oy = (size - 6*cell) / 2 / kk
    r = size * 0.0
    return (f'<rect x="{x}" y="{y}" width="{size}" height="{size}" fill="{bg}"/>'
            f'<g transform="translate({x},{y}) scale({kk:.4f})"><path fill="{fg}" d="{glyph_path(GLYPHS["S"], ox, oy)}"/></g>')
y = 0
parts = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}"><rect width="{W}" height="{H}" fill="#F4F4F6"/>']
for bg, col in [(INK, AMBER), ("#FFFFFF", INK), (INK, "#FFFFFF"), (AMBER, INK)]:
    parts.append(band(y, bg, col)); y += bh + 60
iy = y + 60
parts += [icon_g(100, iy, 260, AMBER, INK), icon_g(400, iy, 260, INK, AMBER), icon_g(700, iy, 260, ORANGE, INK)]
parts.append('</svg>')
open(os.path.join(out, "strob3-sheet.svg"), "w").write("".join(parts))
print("sheet height used", iy + 260)
