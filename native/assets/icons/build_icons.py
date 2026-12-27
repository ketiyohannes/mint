"""Writes `ui/widgets/icon_shapes.blood`: mint's 69 Phosphor icons as filled triangles.

Each icon is the Phosphor glyph the Electron app draws (`src/renderer/src/components/Icon.tsx`):
regular weight, `stop` and `play` filled. Its outline (a 256-unit square) is flattened, rounded to
whole units and cut into triangles (ear clipping with holes, after mapbox/earcut). A triangle edge
that is not on the outline is marked sharp, so only the outline is antialiased.

Run from `native/`: python3 -I assets/icons/build_icons.py <mint repo>
"""
import math
import re
import sys
from pathlib import Path

from fontTools.pens.basePen import BasePen
from fontTools.svgLib.path import parse_path

SHARP_AB, SHARP_BC, SHARP_CA = 1, 2, 4
FILLED = {"stop", "play"}


class Flatten(BasePen):
    """Collects closed contours of points, flattening curves into short segments."""

    def __init__(self):
        super().__init__(None)
        self.contours = []
        self.cur = []

    def _moveTo(self, p):
        self._flush()
        self.cur = [p]

    def _lineTo(self, p):
        self.cur.append(p)

    def _curveToOne(self, p1, p2, p3):
        p0 = self.cur[-1]
        n = segments(p0, p1, p2, p3)
        for k in range(1, n + 1):
            t = k / n
            mt = 1 - t
            x = mt**3 * p0[0] + 3 * mt * mt * t * p1[0] + 3 * mt * t * t * p2[0] + t**3 * p3[0]
            y = mt**3 * p0[1] + 3 * mt * mt * t * p1[1] + 3 * mt * t * t * p2[1] + t**3 * p3[1]
            self.cur.append((x, y))

    def _qCurveToOne(self, p1, p2):
        p0 = self.cur[-1]
        n = segments(p0, p1, p2)
        for k in range(1, n + 1):
            t = k / n
            mt = 1 - t
            self.cur.append((mt * mt * p0[0] + 2 * mt * t * p1[0] + t * t * p2[0], mt * mt * p0[1] + 2 * mt * t * p1[1] + t * t * p2[1]))

    def _closePath(self):
        self._flush()

    _endPath = _closePath

    def _flush(self):
        if len(self.cur) >= 3:
            self.contours.append(self.cur)
        self.cur = []


def segments(*pts):
    length = sum(math.dist(pts[i], pts[i + 1]) for i in range(len(pts) - 1))
    return max(2, min(24, math.ceil(length / 7)))


def clean(points):
    """Whole units, no repeats, no points on a straight run."""
    q = []
    for x, y in points:
        p = (min(255, max(0, round(x))), min(255, max(0, round(y))))
        if not q or q[-1] != p:
            q.append(p)
    while len(q) > 1 and q[0] == q[-1]:
        q.pop()
    changed = True
    while changed and len(q) >= 3:
        changed = False
        for i in range(len(q)):
            a, b, c = q[i - 1], q[i], q[(i + 1) % len(q)]
            if cross(a, b, c) == 0:
                q.pop(i)
                changed = True
                break
    return q if len(q) >= 3 and abs(area(q)) > 0 else []


def cross(a, b, c):
    return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])


def area(ring):
    return sum(ring[i - 1][0] * ring[i][1] - ring[i][0] * ring[i - 1][1] for i in range(len(ring))) / 2


def inside(pt, ring):
    x, y = pt
    hit = False
    for i in range(len(ring)):
        (x1, y1), (x2, y2) = ring[i - 1], ring[i]
        if (y1 > y) != (y2 > y) and x < (x2 - x1) * (y - y1) / (y2 - y1) + x1:
            hit = not hit
    return hit


def within(ring, outer):
    """Whether `ring` lies inside `outer`. Rings of a glyph never cross, so their vertices settle
    it; a point inside `ring` could fall in a shape nested in it instead."""
    return sum(1 for p in ring if inside(p, outer)) * 2 > len(ring)


# ---- earcut (after mapbox/earcut, ISC), without the z-order index ----


class Node:
    __slots__ = ("i", "x", "y", "prev", "next", "steiner")

    def __init__(self, i, x, y):
        self.i, self.x, self.y = i, x, y
        self.prev = self.next = None
        self.steiner = False


def earcut(data, holes):
    n = len(data)
    outer_len = holes[0] if holes else n
    outer = linked_list(data, 0, outer_len, True)
    tris = []
    if outer is None or outer.next is outer.prev:
        return tris
    if holes:
        outer = eliminate_holes(data, holes, outer)
    earcut_linked(outer, tris, 0)
    return tris


def linked_list(data, start, end, clockwise):
    last = None
    ring = data[start:end]
    if clockwise == (signed_area(ring) > 0):
        for i in range(start, end):
            last = insert_node(i, data[i][0], data[i][1], last)
    else:
        for i in range(end - 1, start - 1, -1):
            last = insert_node(i, data[i][0], data[i][1], last)
    if last and equals(last, last.next):
        remove_node(last)
        last = last.next
    return last


def signed_area(ring):
    s = 0
    j = len(ring) - 1
    for i in range(len(ring)):
        s += (ring[j][0] - ring[i][0]) * (ring[i][1] + ring[j][1])
        j = i
    return s


def filter_points(start, end=None):
    if start is None:
        return start
    if end is None:
        end = start
    p = start
    while True:
        again = False
        if not p.steiner and (equals(p, p.next) or tri_area(p.prev, p, p.next) == 0):
            remove_node(p)
            p = end = p.prev
            if p is p.next:
                break
            again = True
        else:
            p = p.next
        if not again and p is end:
            break
    return end


def earcut_linked(ear, tris, pass_):
    if ear is None:
        return
    stop = ear
    while ear.prev is not ear.next:
        prev, nxt = ear.prev, ear.next
        if is_ear(ear):
            tris.append((prev.i, ear.i, nxt.i))
            remove_node(ear)
            ear = nxt.next
            stop = nxt.next
            continue
        ear = nxt
        if ear is stop:
            if pass_ == 0:
                earcut_linked(filter_points(ear), tris, 1)
            elif pass_ == 1:
                ear = cure_local_intersections(filter_points(ear), tris)
                earcut_linked(ear, tris, 2)
            elif pass_ == 2:
                split_earcut(ear, tris)
            break


def is_ear(ear):
    a, b, c = ear.prev, ear, ear.next
    if tri_area(a, b, c) >= 0:
        return False
    p = c.next
    while p is not a:
        if point_in_triangle(a.x, a.y, b.x, b.y, c.x, c.y, p.x, p.y) and tri_area(p.prev, p, p.next) >= 0:
            return False
        p = p.next
    return True


def cure_local_intersections(start, tris):
    p = start
    while True:
        a, b = p.prev, p.next.next
        if not equals(a, b) and intersects(a, p, p.next, b) and locally_inside(a, b) and locally_inside(b, a):
            tris.append((a.i, p.i, b.i))
            remove_node(p)
            remove_node(p.next)
            p = start = b
        p = p.next
        if p is start:
            break
    return filter_points(p)


def split_earcut(start, tris):
    a = start
    while True:
        b = a.next.next
        while b is not a.prev:
            if a.i != b.i and is_valid_diagonal(a, b):
                c = split_polygon(a, b)
                a = filter_points(a, a.next)
                c = filter_points(c, c.next)
                earcut_linked(a, tris, 0)
                earcut_linked(c, tris, 0)
                return
            b = b.next
        a = a.next
        if a is start:
            break


def eliminate_holes(data, holes, outer):
    queue = []
    for k, start in enumerate(holes):
        end = holes[k + 1] if k + 1 < len(holes) else len(data)
        lst = linked_list(data, start, end, False)
        if lst is lst.next:
            lst.steiner = True
        queue.append(get_leftmost(lst))
    queue.sort(key=lambda n: (n.x, n.y))
    for h in queue:
        outer = eliminate_hole(h, outer)
    return outer


def eliminate_hole(hole, outer):
    bridge = find_hole_bridge(hole, outer)
    if bridge is None:
        return outer
    bridge_reverse = split_polygon(bridge, hole)
    filter_points(bridge_reverse, bridge_reverse.next)
    return filter_points(bridge, bridge.next)


def find_hole_bridge(hole, outer):
    p = outer
    hx, hy = hole.x, hole.y
    qx = -math.inf
    m = None
    while True:
        if hy <= p.y and hy >= p.next.y and p.next.y != p.y:
            x = p.x + (hy - p.y) * (p.next.x - p.x) / (p.next.y - p.y)
            if hx >= x > qx:
                qx = x
                m = p if p.x < p.next.x else p.next
                if x == hx:
                    return m
        p = p.next
        if p is outer:
            break
    if m is None:
        return None
    stop = m
    mx, my = m.x, m.y
    tan_min = math.inf
    p = m
    while True:
        if hx >= p.x >= mx and hx != p.x and point_in_triangle(hx if hy < my else qx, hy, mx, my, qx if hy < my else hx, hy, p.x, p.y):
            tan = abs(hy - p.y) / (hx - p.x)
            if locally_inside(p, hole) and (tan < tan_min or (tan == tan_min and (p.x > m.x or (p.x == m.x and sector_contains(m, p))))):
                m = p
                tan_min = tan
        p = p.next
        if p is stop:
            break
    return m


def sector_contains(m, p):
    return tri_area(m.prev, m, p.prev) < 0 and tri_area(p.next, m, m.next) < 0


def get_leftmost(start):
    p = left = start
    while True:
        if p.x < left.x or (p.x == left.x and p.y < left.y):
            left = p
        p = p.next
        if p is start:
            break
    return left


def point_in_triangle(ax, ay, bx, by, cx, cy, px, py):
    return (cx - px) * (ay - py) >= (ax - px) * (cy - py) and (ax - px) * (by - py) >= (bx - px) * (ay - py) and (bx - px) * (cy - py) >= (cx - px) * (by - py)


def is_valid_diagonal(a, b):
    return (
        a.next.i != b.i
        and a.prev.i != b.i
        and not intersects_polygon(a, b)
        and (locally_inside(a, b) and locally_inside(b, a) and middle_inside(a, b) and (tri_area(a.prev, a, b.prev) or tri_area(a, b.prev, b)) or (equals(a, b) and tri_area(a.prev, a, a.next) > 0 and tri_area(b.prev, b, b.next) > 0))
    )


def tri_area(p, q, r):
    return (q.y - p.y) * (r.x - q.x) - (q.x - p.x) * (r.y - q.y)


def equals(a, b):
    return a.x == b.x and a.y == b.y


def intersects(p1, q1, p2, q2):
    o1 = sign(tri_area(p1, q1, p2))
    o2 = sign(tri_area(p1, q1, q2))
    o3 = sign(tri_area(p2, q2, p1))
    o4 = sign(tri_area(p2, q2, q1))
    if o1 != o2 and o3 != o4:
        return True
    if o1 == 0 and on_segment(p1, p2, q1):
        return True
    if o2 == 0 and on_segment(p1, q2, q1):
        return True
    if o3 == 0 and on_segment(p2, p1, q2):
        return True
    if o4 == 0 and on_segment(p2, q1, q2):
        return True
    return False


def on_segment(p, q, r):
    return min(p.x, r.x) <= q.x <= max(p.x, r.x) and min(p.y, r.y) <= q.y <= max(p.y, r.y)


def sign(v):
    return (v > 0) - (v < 0)


def intersects_polygon(a, b):
    p = a
    while True:
        if p.i != a.i and p.next.i != a.i and p.i != b.i and p.next.i != b.i and intersects(p, p.next, a, b):
            return True
        p = p.next
        if p is a:
            break
    return False


def locally_inside(a, b):
    if tri_area(a.prev, a, a.next) < 0:
        return tri_area(a, b, a.next) >= 0 and tri_area(a, a.prev, b) >= 0
    return tri_area(a, b, a.prev) < 0 or tri_area(a, a.next, b) < 0


def middle_inside(a, b):
    p = a
    inside_ = False
    px, py = (a.x + b.x) / 2, (a.y + b.y) / 2
    while True:
        if ((p.y > py) != (p.next.y > py)) and p.next.y != p.y and px < (p.next.x - p.x) * (py - p.y) / (p.next.y - p.y) + p.x:
            inside_ = not inside_
        p = p.next
        if p is a:
            break
    return inside_


def split_polygon(a, b):
    a2 = Node(a.i, a.x, a.y)
    b2 = Node(b.i, b.x, b.y)
    an, bp = a.next, b.prev
    a.next = b
    b.prev = a
    a2.next = an
    an.prev = a2
    b2.next = a2
    a2.prev = b2
    bp.next = b2
    b2.prev = bp
    return b2


def insert_node(i, x, y, last):
    p = Node(i, x, y)
    if last is None:
        p.prev = p.next = p
    else:
        p.next = last.next
        p.prev = last
        last.next.prev = p
        last.next = p
    return p


def remove_node(p):
    p.next.prev = p.prev
    p.prev.next = p.next


# ---- per icon ----


def triangles(d):
    pen = Flatten()
    parse_path(d, pen)
    rings = [r for r in (clean(c) for c in pen.contours) if r]
    depth = [sum(1 for j, o in enumerate(rings) if j != i and within(rings[i], o)) for i in range(len(rings))]
    out = []
    for i, ring in enumerate(rings):
        if depth[i] % 2:
            continue
        holes = [j for j in range(len(rings)) if depth[j] == depth[i] + 1 and within(rings[j], ring)]
        data = list(ring)
        starts = []
        for j in holes:
            starts.append(len(data))
            data.extend(rings[j])
        bounds = [(0, len(ring))] + [(starts[k], starts[k + 1] if k + 1 < len(starts) else len(data)) for k in range(len(starts))]
        nxt = {}
        for s, e in bounds:
            for k in range(s, e):
                nxt[k] = s if k + 1 == e else k + 1
        outline = lambda a, b: nxt[a] == b or nxt[b] == a
        for a, b, c in earcut(data, starts):
            pa, pb, pc = data[a], data[b], data[c]
            if cross(pa, pb, pc) == 0:
                continue
            flags = (0 if outline(a, b) else SHARP_AB) | (0 if outline(b, c) else SHARP_BC) | (0 if outline(c, a) else SHARP_CA)
            out.append((pa, pb, pc, flags))
    return out


def main():
    repo = Path(sys.argv[1])
    icon_src = (repo / "src/renderer/src/components/Icon.tsx").read_text()
    defs = repo / "node_modules/@phosphor-icons/react/dist/defs"
    pairs = re.findall(r"^\s+(\w+): (\w+)Icon,?$", icon_src, re.M)
    assert len(pairs) == 69, len(pairs)
    blob = bytearray()
    starts = []
    for name, comp in pairs:
        js = (defs / f"{comp}.es.js").read_text()
        weight = "fill" if name in FILLED else "regular"
        frag = js[js.index(f'"{weight}"') :]
        d = re.search(r'd: "([^"]+)"', frag).group(1)
        tris = triangles(d)
        starts.append(len(blob) // 7)
        for pa, pb, pc, flags in tris:
            blob.extend([pa[0], pa[1], pb[0], pb[1], pc[0], pc[1], flags])
        print(f"{name}: {len(tris)}", file=sys.stderr)
    starts.append(len(blob) // 7)
    names = [n for n, _ in pairs]
    lines = [
        "namespace mint.ui",
        "",
        "// Written by `assets/icons/build_icons.py` from the Phosphor glyphs the Electron app draws; do",
        "// not edit by hand. Each triangle is seven bytes: three corners as (x, y) in a 256-unit square,",
        "// then which edges are inside the shape (1: first, 2: second, 4: third), drawn sharp.",
        "",
        "/// mint's icons, by the names `src/renderer/src/components/Icon.tsx` gives them.",
        "@derive(std.Eq, Copy, Show)",
        "pub enum IconName {",
    ]
    lines += [f"    {n[0].upper() + n[1:]}," for n in names]
    lines += ["}", "", "/// Every icon, in the order of `ICON_START`; for the tests' icon sheet.", "priv fn all_icons() -> Vec<IconName> {", "    ["]
    lines += [f"        .{n[0].upper() + n[1:]}," for n in names]
    lines += ["    ]", "}", "", "/// The icon's index in `ICON_START`.", "pub fn IconName.index(n: IconName) -> u64 {", "    match n {"]
    lines += [f"        .{n[0].upper() + n[1:]} => {i}," for i, n in enumerate(names)]
    lines += ["    }", "}", ""]
    lines.append(f"/// Where each icon's triangles start in `ICON_TRIS`, counted in triangles; the last entry is the total.")
    lines.append(f"pub const ICON_START: [u32; {len(starts)}] = [{', '.join(str(s) for s in starts)}]")
    lines.append("")
    lines.append(f"pub const ICON_TRIS: [u8; {len(blob)}] = b\"{''.join(f'\\x{b:02x}' for b in blob)}\"")
    out = Path(__file__).resolve().parents[2] / "ui/widgets/icon_shapes.blood"
    out.write_text("\n".join(lines) + "\n")
    print(f"{len(starts) - 1} icons, {starts[-1]} triangles, {len(blob)} bytes", file=sys.stderr)


if __name__ == "__main__":
    main()
