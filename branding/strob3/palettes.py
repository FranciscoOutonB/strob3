"""Hoja de paletas para STROB3: logotipo + ícono + muestras por paleta."""
import gen
U = gen.U
P = [
 ("1 · Cian (actual)",        "#0B0B0F", "#00A8E8", "#00A8E8", "#B6B6B6", ["#00A8E8", "#B6B6B6", "#0B0B0F"]),
 ("2 · Familia CMY",          "#0B0B0F", "#00A8E8", "#FFE100", "#0B0B0F", ["#00A8E8", "#D60084", "#FFE100", "#0B0B0F"]),
 ("3 · Flash blanco",         "#000000", "#FFFFFF", "#FFFFFF", "#000000", ["#FFFFFF", "#000000", "#FFE100"]),
 ("4 · Xenón ámbar",          "#0E0B07", "#FFB000", "#FFB000", "#0E0B07", ["#FFB000", "#FF6A00", "#0E0B07"]),
 ("5 · UV",                   "#09060F", "#8B3DFF", "#8B3DFF", "#E6D8FF", ["#8B3DFF", "#E6D8FF", "#09060F"]),
 ("6 · Tally rojo",           "#0F0A0A", "#FF2E2E", "#FF2E2E", "#0F0A0A", ["#FF2E2E", "#E8E3E3", "#0F0A0A"]),
 ("7 · Fósforo",              "#06110A", "#3DFF8F", "#06110A", "#3DFF8F", ["#3DFF8F", "#1C6B3F", "#06110A"]),
 ("8 · Papel",                "#F2F0EA", "#0B0B0F", "#0B0B0F", "#00A8E8", ["#0B0B0F", "#00A8E8", "#F2F0EA"]),
]
d, w, h = gen.wordmark(["S", "T", "R", "O", "B", "3"])
ROW = h + 2.4 * U
ICON = h + 1.2 * U
LEFT = 8.0 * U
W = LEFT + w + 1.6 * U + ICON + 1.0 * U + 4 * 2.2 * U + U
H = len(P) * ROW
out = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W:.0f} {H:.0f}"><rect width="{W:.0f}" height="{H:.0f}" fill="#1A1A20"/>']
for i, (name, bg, fg, ibg, ifg, sw) in enumerate(P):
    y = i * ROW
    out.append(f'<rect x="0" y="{y:.0f}" width="{W:.0f}" height="{ROW-6:.0f}" fill="{bg}"/>')
    tc = "#0B0B0F" if bg in ("#F2F0EA",) else "#9A9AA6"
    out.append(f'<text x="{0.6*U:.0f}" y="{y+ROW/2:.0f}" font-family="Helvetica" font-size="44" fill="{tc}">{name}</text>')
    out.append(f'<g transform="translate({LEFT:.0f},{y+1.2*U:.0f})"><path fill="{fg}" d="{d}"/></g>')
    ix = LEFT + w + 1.6 * U; iy = y + 0.6 * U
    k = ICON / (8 * U)
    s_path = gen.glyph_path(gen.GLYPHS["S"], 1.5 * U, 1 * U)
    out.append(f'<g transform="translate({ix:.0f},{iy:.0f}) scale({k:.4f})"><rect width="{8*U:.0f}" height="{8*U:.0f}" rx="{1.8*U:.0f}" fill="{ibg}" stroke="#ffffff22" stroke-width="4"/><path fill="{ifg}" d="{s_path}"/></g>')
    sx = ix + ICON + 1.0 * U
    for j, c in enumerate(sw):
        cx = sx + j * 2.2 * U
        out.append(f'<rect x="{cx:.0f}" y="{y+1.2*U:.0f}" width="{1.8*U:.0f}" height="{1.8*U:.0f}" rx="14" fill="{c}" stroke="#ffffff33" stroke-width="3"/>')
        out.append(f'<text x="{cx:.0f}" y="{y+3.9*U:.0f}" font-family="Menlo" font-size="26" fill="{tc}">{c}</text>')
out.append("</svg>")
open("strob3-paletas.svg", "w").write("".join(out))
print(W, H)
