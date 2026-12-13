"""STROB3 wordmark in the R3NE grid language: 5x6 cells per letter, 4-connected cells merge,
diagonal neighbours stay apart, every corner rounded with radius u/2."""
import sys

U = 55.9
R = U / 2

GLYPHS = {
    "S": ["#.###", "#...#", "###..", "..###", "#...#", "###.#"],
    "T": ["##.##", "..#..", "..#..", "..#..", "..#..", "..#.."],
    "T2": ["#####", "..#..", "..#..", "..#..", "..#..", "..#.."],
    "R": ["####.", "#...#", "#...#", "####.", "#..#.", "#...#"],
    "O": ["####.", "#..##", "#...#", "#.#.#", "##..#", ".####"],
    "B": ["####.", "#...#", "####.", "#...#", "#...#", "####."],
    "3": ["##.##", "....#", ".###.", "....#", "#...#", ".###."],
}


def outline(cells):
    """Boundary loops of a set of (col,row) cells, clockwise on screen (y down)."""
    edges = {}
    def add(a, b):
        edges.setdefault(a, []).append(b)
    for (c, r) in cells:
        if (c, r - 1) not in cells: add((c, r), (c + 1, r))
        if (c + 1, r) not in cells: add((c + 1, r), (c + 1, r + 1))
        if (c, r + 1) not in cells: add((c + 1, r + 1), (c, r + 1))
        if (c - 1, r) not in cells: add((c, r + 1), (c, r))
    loops = []
    while any(edges.values()):
        start = next(k for k, v in edges.items() if v)
        a = start
        b = edges[a].pop(0)
        loop = [a]
        prev = a
        cur = b
        while cur != start or len(loop) < 2:
            loop.append(cur)
            outs = edges[cur]
            d_in = (cur[0] - prev[0], cur[1] - prev[1])
            # At a pinch (two cells touching diagonally) take the right turn: keeps them apart.
            def turn(n):
                d = (n[0] - cur[0], n[1] - cur[1])
                return d_in[0] * d[1] - d_in[1] * d[0]
            outs.sort(key=turn, reverse=True)
            nxt = outs.pop(0)
            prev, cur = cur, nxt
            if cur == start:
                break
        # drop collinear points
        pts = []
        n = len(loop)
        for i in range(n):
            p0, p1, p2 = loop[i - 1], loop[i], loop[(i + 1) % n]
            d1 = (p1[0] - p0[0], p1[1] - p0[1]); d2 = (p2[0] - p1[0], p2[1] - p1[1])
            if d1[0] * d2[1] - d1[1] * d2[0] != 0:
                pts.append(p1)
        loops.append(pts)
    return loops


def unit(v):
    l = abs(v[0]) + abs(v[1])
    return (v[0] / l, v[1] / l)


def path_for(loop, ox, oy):
    n = len(loop)
    P = [(ox + x * U, oy + y * U) for (x, y) in loop]
    out = []
    for i in range(n):
        p0, p1, p2 = P[i - 1], P[i], P[(i + 1) % n]
        di = unit((p1[0] - p0[0], p1[1] - p0[1]))
        do = unit((p2[0] - p1[0], p2[1] - p1[1]))
        a = (p1[0] - di[0] * R, p1[1] - di[1] * R)
        b = (p1[0] + do[0] * R, p1[1] + do[1] * R)
        sweep = 1 if di[0] * do[1] - di[1] * do[0] > 0 else 0
        out.append(("L" if out else "M") + f"{a[0]:.1f},{a[1]:.1f}")
        out.append(f"A{R:.2f},{R:.2f} 0 0 {sweep} {b[0]:.1f},{b[1]:.1f}")
    return "".join(out) + "Z"


def glyph_path(rows, ox, oy):
    cells = {(c, r) for r, row in enumerate(rows) for c, ch in enumerate(row) if ch == "#"}
    return "".join(path_for(l, ox, oy) for l in outline(cells))


def profile(rows, side):
    """Per row: leftmost / rightmost filled column, or None."""
    out = []
    for row in rows:
        idx = [i for i, ch in enumerate(row) if ch == "#"]
        out.append((min(idx) if side == "left" else max(idx)) if idx else None)
    return out


def optical_gap(a, b, target=0.9, cap=2.6, minimum=1.0):
    """Box gap (in cells) between glyphs a and b so the average air between them is `target`.
    Air per row = empty cells to the right of a + gap + empty cells to the left of b, capped so
    open rows (like a T or the 3's notch) don't push letters together too much."""
    ra, lb = profile(GLYPHS[a], "right"), profile(GLYPHS[b], "left")
    base = []
    for r, l in zip(ra, lb):
        ea = 4 - r if r is not None else 5
        eb = l if l is not None else 5
        base.append(ea + eb)
    def air(g):
        return sum(min(x + g, cap) for x in base) / len(base)
    g = 0.0
    while air(g) < target and g < 3:
        g += 0.01
    # Also look one row up and down: a diagonal touch between letters reads as a join.
    near = []
    for i, r in enumerate(ra):
        for j in (i - 1, i, i + 1):
            if r is not None and 0 <= j < len(lb) and lb[j] is not None:
                near.append((4 - r) + lb[j])
    closest = min(near) + g
    if closest < minimum:
        g += minimum - closest
    return g


def wordmark(letters, gap=None):
    x = 0.0
    paths = []
    for i, g in enumerate(letters):
        paths.append(glyph_path(GLYPHS[g], x, 0))
        if i + 1 < len(letters):
            sp = optical_gap(g, letters[i + 1]) if gap is None else gap
            x += (5 + sp) * U
    width = x + 5 * U
    return "".join(paths), width, 6 * U


if __name__ == "__main__":
    letters = sys.argv[1].split(",")
    color = sys.argv[2]
    d, w, h = wordmark(letters)
    pad = U
    print(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{-pad:.1f} {-pad:.1f} {w + 2 * pad:.1f} {h + 2 * pad:.1f}">'
          f'<path fill="{color}" d="{d}"/></svg>')
