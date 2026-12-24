"""Keramik, the robot: builds the 3D model, an editable Blender file and the meshes the app shows.

    Blender -b --python design/robot/build_robot.py -- [--export] [--blend] [--render DIR] [--icon FILE] [--size N] [--samples N]

  --export  writes vendor/keramik-3d/keramik-body.js (what the Mac app loads)
  --blend   writes design/robot/keramik.blend
  --render  writes pictures of a few poses into DIR
  --icon    writes the robot for the app icon (transparent) to FILE; make_icon.py puts it on its background

Every part is described by a distance field, so neighbours are cut with the same even gap and nothing runs
into anything else. Units are the app's: x to the viewer's right, y up, z to the front, the head's centre is 0.
"""
import base64
import json
import math
import pathlib
import sys

import bpy
import numpy as np
import openvdb

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent
GAP = 2.6                    # between head, body, feet and arms

# ------------------------------------------------------------------------------------------ distance fields


def hyp(*v):
    return np.sqrt(sum(a * a for a in v))


def smax(a, b, k):           # intersection with a rounded edge
    h = np.maximum(k - np.abs(a - b), 0) / k
    return np.maximum(a, b) + h * h * k / 4


def smin(a, b, k):
    return -smax(-a, -b, k)


def slab(flat, depth, r):    # an outline (2D distance) given thickness, edges rounded by r
    u, v = flat + r, depth + r
    return hyp(np.maximum(u, 0), np.maximum(v, 0)) + np.minimum(np.maximum(u, v), 0) - r


def rbox2(u, v, hu, hv, r):  # rounded rectangle; r may differ from point to point
    a, b = np.abs(u) - hu + r, np.abs(v) - hv + r
    return hyp(np.maximum(a, 0), np.maximum(b, 0)) + np.minimum(np.maximum(a, b), 0) - r


HEAD_L, HEAD_R, FRONT, BACK = 30.0, 58.0, 28.0, 28.0


def head(x, y, z):           # the capsule, softer at the back
    flat = hyp(np.maximum(np.abs(x) - HEAD_L, 0), y) - HEAD_R
    return np.where(z > 0, slab(flat, z - FRONT, 12.0), slab(flat, -z - BACK, 25.0))


BELLY = (0.0, -92.0)         # the round hatch
HATCH_R = 16.4


def half_width(y):
    return 45.5 + (np.clip(-61 - y, 0, 63)) * 3.0 / 63


def body(x, y, z):           # without the hatch
    k = 48.5 / half_width(y)
    r = np.where(y > -92.5, 17.0, 21.0)
    flat = rbox2(x * k, y + 92.5, 48.5, 31.5, r) / k
    bulge = 1 + 0.11 * np.exp(-(x / 34) ** 2 - ((y + 95) / 27) ** 2)
    zz = np.where(z > 0, z / bulge, z)
    return slab(flat, np.abs(zz) - 24.5, 16.0)


def hatch_hole(x, y, z):
    return np.maximum(hyp(x - BELLY[0], y - BELLY[1]) - HATCH_R, 17.0 - z)


def torso(x, y, z):
    return smax(body(x, y, z), -hatch_hole(x, y, z), 2.2)


def lid(x, y, z):
    disc = hyp(x - BELLY[0], y - BELLY[1]) - (HATCH_R - 1.5)
    return smax(smax(body(x, y, z), disc, 2.0), 23.0 - z, 1.0)


def foot(x, y, z):           # the right one
    flat = rbox2(x, y + 132.5, 49.5, 21.5, 11.0)
    zc = np.where(z > 0, z - 29.0, -z - 24.0)
    d = slab(flat, zc, 13.0)
    d = smax(d, 1.4 - x, 5.0)
    arch = (hyp(x / 12.5, (y + 155) / 19.0) - 1) * 12.0
    d = smax(d, -arch, 4.5)
    return smax(d, GAP - body(x, y, z), 5.0)


def pad(x, y, z, hx, hy, hz, round_out, round_edge):   # a cushion, flat in x
    return slab(rbox2(z, y, hz, hy, round_out), np.abs(x) - hx, round_edge)


POD_H, HAND_Y = 18.0, -26.0


def pod(x, y, z):            # the arm; the hand hangs below it with a small gap
    return pad(x, y, z, 8.8, POD_H, 12.6, 12.4, 8.4)


def hand(x, y, z):
    d = pad(x, y + 0.5, z, 7.8, 11.5, 10.4, 10.2, 7.6)
    a = np.array([0.0, 1.0, 7.0]); b = np.array([-0.5, -5.0, 15.0]); ab = b - a
    t = np.clip(((x - a[0]) * ab[0] + (y - a[1]) * ab[1] + (z - a[2]) * ab[2]) / ab.dot(ab), 0, 1)
    thumb = hyp(x - a[0] - ab[0] * t, y - a[1] - ab[1] * t, z - a[2] - ab[2] * t) - 4.0
    return smax(smin(d, thumb, 2.0), 1.5 - pod(x, y + HAND_Y, z), 1.6)   # cups the arm's end


def ear(x, y, z):            # the right one, follows the head's curve
    d = pad(x - 89.0, y, z - 2.0, 6.0, 14.0, 11.5, 9.5, 4.8)
    return smax(d, 1.6 - head(x, y, z), 2.0)


# ------------------------------------------------------------------------------------------ meshes

def gradient(f, p, e=0.3):
    x, y, z = p.T
    g = np.stack([f(x + e, y, z) - f(x - e, y, z), f(x, y + e, z) - f(x, y - e, z), f(x, y, z + e) - f(x, y, z - e)], 1)
    return g / (2 * e)


def settle(f, p, steps=3):   # puts every point exactly on the surface
    for _ in range(steps):
        g = gradient(f, p)
        p = p - (f(*p.T) / np.maximum((g * g).sum(1), 1e-6))[:, None] * g
    return p


def unit(v):
    return v / np.maximum(np.linalg.norm(v, axis=1), 1e-9)[:, None]


def mesh_of(f, lo, hi, voxel, keep):
    lo = np.array(lo, float) - 3 * voxel
    n = np.ceil((np.array(hi, float) + 3 * voxel - lo) / voxel).astype(int) + 1
    ax = [lo[i] + voxel * np.arange(n[i]) for i in range(3)]
    field = f(*np.meshgrid(*ax, indexing='ij')).astype(np.float32) / voxel
    grid = openvdb.FloatGrid(4.0)
    grid.copyFromArray(np.clip(field, -4, 4))
    pts, tris, quads = grid.convertToPolygons(0.0, 0.0)
    pts = settle(f, np.asarray(pts, float) * voxel + lo)
    me = bpy.data.meshes.new('tmp')
    me.from_pydata(pts.tolist(), [], [list(t) for t in tris] + [list(q) for q in quads])
    ob = bpy.data.objects.new('tmp', me)
    bpy.context.scene.collection.objects.link(ob)
    m = ob.modifiers.new('d', 'DECIMATE'); m.ratio = min(1.0, keep / max(1, len(me.polygons) * 2)); m.use_collapse_triangulate = True
    dg = bpy.context.evaluated_depsgraph_get()
    out = ob.evaluated_get(dg).to_mesh()
    p = np.empty(len(out.vertices) * 3); out.vertices.foreach_get('co', p); p = settle(f, p.reshape(-1, 3))
    out.calc_loop_triangles()
    t = np.empty(len(out.loop_triangles) * 3, int); out.loop_triangles.foreach_get('vertices', t); t = t.reshape(-1, 3)
    bpy.data.objects.remove(ob); bpy.data.meshes.remove(me)
    nrm = unit(gradient(f, p))
    face = np.cross(p[t[:, 1]] - p[t[:, 0]], p[t[:, 2]] - p[t[:, 0]])
    flip = (face * nrm[t].sum(1)).sum(1) < 0
    t[flip] = t[flip][:, ::-1]
    return p, nrm, t


PILL_N = 128


def pill_ring(inset, z):     # the head's outline, moved inwards; matching points on every ring
    r = HEAD_R - inset
    a = []
    for i in range(PILL_N):
        q = 4.0 * i / PILL_N
        side, u = int(q), q - int(q)
        if side == 0: a.append((HEAD_L + r * math.cos(-math.pi / 2 + math.pi * u), r * math.sin(-math.pi / 2 + math.pi * u)))
        elif side == 1: a.append((HEAD_L - 2 * HEAD_L * u, r))
        elif side == 2: a.append((-HEAD_L + r * math.cos(math.pi / 2 + math.pi * u), r * math.sin(math.pi / 2 + math.pi * u)))
        else: a.append((-HEAD_L + 2 * HEAD_L * u, -r))
    a = np.array(a)
    return np.column_stack([a, np.full(len(a), z)])


def loft(profile, close=(True, True)):
    """Rings of the head's outline, from front to back. Normals come from the profile, so shading stays clean."""
    prof = np.array(profile, float)
    rings = [pill_ring(s, z) for s, z in prof]
    base = pill_ring(0, 0)
    out2 = base - np.where(np.abs(base) > 0, 0, 0)
    cx = np.clip(base[:, 0], -HEAD_L, HEAD_L)
    out2 = np.column_stack([base[:, 0] - cx, base[:, 1]]); out2 /= np.linalg.norm(out2, axis=1)[:, None]
    pts, nrm, tri = [], [], []
    seg = np.diff(prof, axis=0)
    sn = np.column_stack([-seg[:, 1], -seg[:, 0]])                     # (outward, front) per profile piece
    sn /= np.maximum(np.linalg.norm(sn, axis=1), 1e-9)[:, None]
    ln = np.linalg.norm(seg, axis=1)
    for i, ring in enumerate(rings):
        w = np.zeros(2)
        if i > 0: w += sn[i - 1] / max(ln[i - 1], 0.15)
        if i < len(rings) - 1: w += sn[i] / max(ln[i], 0.15)
        w /= max(np.linalg.norm(w), 1e-9)
        pts.append(ring); nrm.append(np.column_stack([out2 * w[0], np.full(len(ring), w[1])]))
    N = PILL_N
    for i in range(len(rings) - 1):
        a = np.arange(N) + i * N; b = np.roll(np.arange(N), -1) + i * N
        tri += [np.column_stack([a, a + N, b]), np.column_stack([b, a + N, b + N])]
    pts, nrm = np.vstack(pts), np.vstack(nrm)
    for end, on in enumerate(close):
        if not on: continue
        first = 0 if end == 0 else (len(rings) - 1) * N
        i = len(pts)
        pts = np.vstack([pts, [[0, 0, prof[0 if end == 0 else -1][1]]]]); nrm = np.vstack([nrm, [[0, 0, 1 if end == 0 else -1]]])
        a = np.arange(N) + first; b = np.roll(np.arange(N), -1) + first
        tri.append(np.column_stack([np.full(N, i), a, b]) if end == 0 else np.column_stack([np.full(N, i), b, a]))
    t = np.vstack(tri)
    face = np.cross(pts[t[:, 1]] - pts[t[:, 0]], pts[t[:, 2]] - pts[t[:, 0]])
    flip = (face * nrm[t].sum(1)).sum(1) < 0
    t[flip] = t[flip][:, ::-1]
    return pts, nrm, t


SCREEN_IN = 12.4             # how far the glass sits inside the head's outline


def arc(s0, z0, ds, dz, a0, a1, n):
    return [(s0 + ds * math.cos(a), z0 + dz * math.sin(a)) for a in np.linspace(a0, a1, n)]


def head_shell():
    p = [(20.0, 23.2), (SCREEN_IN + 0.6, 23.2), (SCREEN_IN + 0.1, 23.5), (SCREEN_IN, 24.2), (SCREEN_IN, 26.4)]
    p += arc(SCREEN_IN - 1.4, 26.4, 1.4, 1.6, 0.25, math.pi / 2, 5)                 # lip around the glass
    p += arc(SCREEN_IN - 1.6, 13.0, -(SCREEN_IN - 1.6), 15.0, math.pi / 2, 0.0, 16)[1:]   # soft front edge
    p += [(0, 8), (0, 0), (0, -9.4)]
    p += [(0.25, -10.1), (1.7, -10.5), (1.9, -11.0), (1.7, -11.5), (0.25, -11.9)]    # the seam
    p += [(0, -12.6)]
    p += arc(36.0, -12.6, -36.0, -16.0, 0.0, math.pi / 2, 22)[1:]
    p += [(46.0, -28.7), (54.0, -28.75)]
    return loft(p, (True, True))


def glass_z(inset):          # a shallow lens
    u = np.clip((inset - SCREEN_IN) / 34.0, 0, 1)
    return 24.7 + 2.5 * (1 - (1 - u) ** 2)


def screen():
    s = [SCREEN_IN + 0.35, SCREEN_IN + 0.9, SCREEN_IN + 2.5, 18, 22, 27, 33, 40, 48, 55]
    p = [(s[0], 23.9)] + [(v, float(glass_z(v))) for v in s[1:]]
    pts, nrm, t = loft(p[::-1], (True, False))
    return pts, nrm, t


def parts():
    out = {}
    out['head'] = head_shell()
    out['screen'] = screen()
    out['torso'] = mesh_of(torso, (-52, -126, -28), (52, -59, 30), 1.0, 6500)
    out['lid'] = mesh_of(lid, (-17, -109, 21), (17, -75, 30), 0.6, 1200)
    out['foot'] = mesh_of(foot, (0, -156, -26), (51, -108, 31), 1.0, 3400)
    out['pod'] = mesh_of(pod, (-9, -18, -13), (9, 18, 13), 0.7, 1500)
    out['hand'] = mesh_of(hand, (-9, -13, -11), (9, 12, 20), 0.6, 1700)
    out['ear'] = mesh_of(ear, (78, -16, -11), (97, 16, 15), 0.7, 1200)
    return out


# ------------------------------------------------------------------------------------------ export

NEAR = {'torso': (head, foot), 'foot': (body,), 'head': (body,)}   # who throws a soft shadow on whom


def shade(name, p):          # 255 in the open, darker close to a neighbour, so the gaps read on any background
    c = np.ones(len(p))
    for f in NEAR.get(name, ()):
        x = np.abs(p[:, 0]) if f is foot else p[:, 0]
        c *= 1 - 0.62 * np.exp(-np.maximum(f(x, p[:, 1], p[:, 2]) - GAP, 0) / 5.5)
    return np.round(c * 255)


def pack(a, kind):
    return base64.b64encode(np.ascontiguousarray(a).astype(kind).tobytes()).decode()


def export(ps):
    data = {}
    for name, (p, n, t) in ps.items():
        assert len(p) < 65536, name
        data[name] = {'p': pack(np.round(p * 100), '<i2'), 'n': pack(np.round(n * 127), 'i1'), 'i': pack(t, '<u2')}
        if name in NEAR: data[name]['c'] = pack(shade(name, p), 'u1')
    dst = ROOT / 'vendor/keramik-3d/keramik-body.js'
    dst.write_text('/* Keramik\'s parts. Made by design/robot/build_robot.py, do not edit by hand.\n'
                   '   p: positions (int16, 1/100 unit), n: normals (int8), i: triangles (uint16), c: soft shadow (uint8), all base64. */\n'
                   'window.KA_PARTS = ' + json.dumps(data, separators=(',', ':')) + ';\n')
    print('EXPORT', dst, dst.stat().st_size // 1024, 'KB', {k: len(v[0]) for k, v in ps.items()})


# ------------------------------------------------------------------------------------------ Blender scene

S = 0.01


def to_blender(p):           # app (x, y up, z front) -> Blender (x, y back, z up)
    p = np.asarray(p, float)
    return np.stack([p[..., 0], -p[..., 2], p[..., 1]], -1)


def material(name, color, rough=0.3, coat=0.0, emit=None, strength=0.0, metal=0.0):
    m = bpy.data.materials.new(name); m.use_nodes = True
    b = m.node_tree.nodes['Principled BSDF']
    b.inputs['Base Color'].default_value = (*color, 1)
    b.inputs['Roughness'].default_value = rough
    b.inputs['Metallic'].default_value = metal
    b.inputs['Coat Weight'].default_value = coat
    b.inputs['Coat Roughness'].default_value = 0.06
    if emit:
        b.inputs['Emission Color'].default_value = (*emit, 1); b.inputs['Emission Strength'].default_value = strength
    return m


def add(name, geo, mat, origin=(0, 0, 0), parent=None, mirror=False):
    p, n, t = geo
    p, n = p.copy(), n.copy()
    if mirror: p[:, 0] *= -1; n[:, 0] *= -1; t = t[:, ::-1]
    o = np.array(origin, float)
    me = bpy.data.meshes.new(name)
    me.from_pydata((to_blender(p - o) * S).tolist(), [], t.tolist())
    me.polygons.foreach_set('use_smooth', [True] * len(me.polygons))
    me.normals_split_custom_set_from_vertices(to_blender(n).tolist())
    me.materials.append(mat)
    ob = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(ob)
    ob.location = to_blender(o) * S
    if parent: ob.parent = parent; ob.matrix_parent_inverse = parent.matrix_world.inverted()
    return ob


def empty(name, at, parent=None):
    e = bpy.data.objects.new(name, None); e.empty_display_size = 0.12
    bpy.context.scene.collection.objects.link(e)
    e.location = to_blender(np.array(at, float)) * S
    bpy.context.view_layer.update()
    if parent: e.parent = parent; e.matrix_parent_inverse = parent.matrix_world.inverted()
    return e


def flat_shape(points, z_of, lift):   # a drawing on the glass
    p = np.array(points, float); c = p.mean(0)
    rings = [c + (p - c) * k for k in (1, 0.75, 0.5, 0.25)]
    pts = np.vstack(rings + [c[None]]); n = len(p); tri = []
    for r in range(3):
        for i in range(n):
            a, b = r * n + i, r * n + (i + 1) % n
            tri += [(a, b, a + n), (b, b + n, a + n)]
    for i in range(n): tri.append((3 * n + i, 3 * n + (i + 1) % n, 4 * n))
    z = z_of(pts[:, 0], pts[:, 1]) + lift
    pts = np.column_stack([pts, z])
    return pts, np.tile([0, 0, 1.0], (len(pts), 1)), np.array(tri)


def smile():
    x = np.linspace(-9.5, 9.5, 33); u = 1 - (x / 9.5) ** 2
    up, lo = -27.5 - 4.6 * u, -28.3 - 8.4 * u ** 0.85
    pts = np.column_stack([np.r_[x, x], np.r_[up, lo]]); n = len(x)
    tri = [t for i in range(n - 1) for t in ((i, n + i, i + 1), (i + 1, n + i, n + i + 1))]
    return np.column_stack([pts, glass_at(*pts.T) + 0.25]), np.tile([0, 0, 1.0], (2 * n, 1)), np.array(tri)


def glass_at(x, y):
    return glass_z(HEAD_R - hyp(np.maximum(np.abs(x) - HEAD_L, 0), y))


def torus(center, r, tube, n=96, m=12):
    pts, nrm, tri = [], [], []
    for i in range(n):
        a = 2 * math.pi * i / n
        x, y = center[0] + r * math.cos(a), center[1] + r * math.sin(a)
        for j in range(m):
            b = 2 * math.pi * j / m
            d = np.array([math.cos(a) * math.cos(b), math.sin(a) * math.cos(b), math.sin(b)])
            pts.append(np.array([x, y, center[2]]) + d * tube); nrm.append(d)
            k, l = ((i + 1) % n) * m, (j + 1) % m
            tri += [(i * m + j, k + j, k + l), (i * m + j, k + l, i * m + l)]
    return np.array(pts), np.array(nrm), np.array(tri)


def side_strip(sign=1):      # the light between arm and body
    pts, n = [], 40
    for i in range(n):
        a = 2 * math.pi * i / n
        cy = 9.0 * (1 if math.sin(a) >= 0 else -1)
        y, z = -88 + cy + 2.4 * math.sin(a), 2.4 * math.cos(a)
        pts.append((y, z))
    p = np.array([[float(half_width(np.array(y))) + 0.25, y, z] for y, z in pts] + [[float(half_width(np.array(-88.0))) + 0.25, -88, 0]])
    p[:, 0] *= sign
    t = np.array([(n, i, (i + 1) % n) for i in range(n)])
    nrm = np.tile([sign, 0.0, 0.0], (len(p), 1))
    return p, nrm, t


def build_scene(ps):
    for o in list(bpy.data.objects): bpy.data.objects.remove(o)
    ceramic = material('Keramik', (0.86, 0.86, 0.845), 0.28, 0.8)
    inner = material('Innen', (0.02, 0.022, 0.026), 0.6)
    glass = material('Glas', (0.006, 0.007, 0.009), 0.08, 1.0)
    face = material('Gesicht', (1, 1, 1), 0.5, emit=(0.86, 0.92, 1.0), strength=5.0)
    light = material('Licht', (0.1, 0.5, 0.9), 0.4, emit=(0.13, 0.62, 1.0), strength=3.2)
    portal_mat = material('Portal', (0.0, 0.05, 0.12), 0.3, emit=(0.02, 0.3, 0.85), strength=1.6)
    rig = {}
    rig['all'] = empty('Keramik (alles)', (0, -154, 0))
    rig['body'] = empty('Körper', (0, -126, 0), rig['all'])
    rig['head'] = empty('Kopf', (0, -58, 0), rig['body'])
    h = [add('Kopfschale', ps['head'], ceramic, parent=rig['head']), add('Display', ps['screen'], glass, parent=rig['head'])]
    h += [add('Ohr rechts', ps['ear'], ceramic, (91, 0, 2), rig['head']), add('Ohr links', ps['ear'], ceramic, (-91, 0, 2), rig['head'], True)]
    k = 0.97
    ell = lambda cx: [(cx + 10.4 * math.cos(a), 1.5 + 15.6 * math.sin(a)) for a in np.linspace(0, 2 * math.pi, 48, endpoint=False)]
    for s, name in ((-1, 'Auge links'), (1, 'Auge rechts')): add(name, flat_shape(ell(20 * s), glass_at, 0.25), face, parent=rig['head'])
    add('Mund', smile(), face, parent=rig['head'])
    add('Körperschale', ps['torso'], ceramic, parent=rig['body'])
    rig['lid'] = empty('Luke (Scharnier)', (-HATCH_R + 1, BELLY[1], 28), rig['body'])
    add('Lukendeckel', ps['lid'], ceramic, parent=rig['lid'])
    add('Lichtring', torus((BELLY[0], BELLY[1], 23.4), HATCH_R - 0.5, 0.8), light, parent=rig['body'])
    portal = [(BELLY[0] + (HATCH_R + 1) * math.cos(a), BELLY[1] + (HATCH_R + 1) * math.sin(a)) for a in np.linspace(0, 2 * math.pi, 48, endpoint=False)]
    add('Portal', flat_shape(portal, lambda x, y: np.full(len(x), 17.0), 0.3), portal_mat, parent=rig['body'])
    for r_ in (4.0, 8.0, 12.0): add('Portalring %d' % r_, torus((BELLY[0], BELLY[1], 17.6), r_, 0.35), light, parent=rig['body'])
    for s, side in ((1, 'rechts'), (-1, 'links')):
        add('Fuß ' + side, ps['foot'], ceramic, (24 * s, -154, 0), rig['all'], s < 0)
        add('Seitenlicht ' + side, side_strip(s), light, parent=rig['body'])
        a = empty('Arm ' + side, (0, 0, 0), rig['body'])
        add('Armschale ' + side, ps['pod'], ceramic, parent=a, mirror=s < 0)
        hp, hn, ht = ps['hand']
        add('Hand ' + side, (hp + [0, HAND_Y, 0], hn, ht), ceramic, parent=a, mirror=s < 0)
        rig['arm' + side[0]] = a
    # the light that comes out of the gaps
    disc = lambda y, r, z: (np.array([[r * math.cos(a), y, z * math.sin(a)] for a in np.linspace(0, 2 * math.pi, 64, endpoint=False)] + [[0, y, 0]]),
                            np.tile([0, 1.0, 0], (65, 1)), np.array([(64, (i + 1) % 64, i) for i in range(64)]))
    add('Halslicht', disc(-60.4, 25, 10), light, parent=rig['body'])
    return rig


def arm_pose(rig, side, hand_at, out, fwd, twist=0.0):
    """Same rule as in the app: the hand goes to a point, the rigid arm points there from below or from the side."""
    s = 1 if side == 'r' else -1
    from mathutils import Matrix, Vector
    q = Matrix.Rotation(-s * out, 4, 'Y') @ Matrix.Rotation(-fwd, 4, 'X') @ Matrix.Rotation(s * twist, 4, 'Z')
    d = q @ Vector((0, 0, HAND_Y * S))
    at = Vector(to_blender(np.array(hand_at, float)) * S) - d
    e = rig['arm' + side]
    e.matrix_world = rig['body'].matrix_world @ Matrix.Translation(-Vector(to_blender(np.array([0, -126, 0.0])) * S)) @ Matrix.Translation(at) @ q


REST = (59.8, -108.0, 0.0)
POSES = {
    'stehen': {'r': (REST, 0.03, 0.0), 'l': ((-REST[0], *REST[1:]), 0.03, 0.0), 'head': (0.0, 0.0, 0.0)},
    'winken': {'r': ((104, -48, 14), 2.35, 0.12, 1.35), 'l': ((-REST[0], *REST[1:]), 0.03, 0.0), 'head': (0.02, 0.16, 0.05)},
    'luke': {'r': ((34, -90, 56), -0.75, 0.75, -0.6), 'l': ((-64, -106, 6), 0.14, 0.15), 'head': (0.12, 0.05, 0.0), 'lid': 1.9},
}


def pose(rig, name):
    p = POSES[name]
    pitch, yaw, roll = p['head']
    rig['head'].rotation_euler = (pitch, roll, yaw)
    lift = max(0.0, abs(pitch) * 14 + abs(roll) * 26 - 0.6)
    rig['head'].location.z = rig['head'].get('z0', rig['head'].location.z)
    rig['head']['z0'] = rig['head'].location.z; rig['head'].location.z += lift * S
    rig['lid'].rotation_euler = (0, 0, -p.get('lid', 0.0))
    bpy.context.view_layer.update()
    for side in 'rl': arm_pose(rig, side, *p[side])
    bpy.context.view_layer.update()


def studio(size, samples, transparent=False):
    sc = bpy.context.scene
    sc.render.engine = 'CYCLES'; sc.cycles.samples = samples; sc.cycles.use_denoising = True
    try:
        pr = bpy.context.preferences.addons['cycles'].preferences
        pr.compute_device_type = 'METAL'; pr.get_devices()
        for d in pr.devices: d.use = d.type == 'METAL'
        sc.cycles.device = 'GPU'
    except Exception as e:
        print('GPU', e)
    sc.render.resolution_x = size; sc.render.resolution_y = int(size * 1.12)
    sc.view_settings.view_transform = 'AgX'; sc.view_settings.look = 'AgX - Medium High Contrast'; sc.view_settings.exposure = 0.55
    sc.render.film_transparent = transparent
    w = bpy.data.worlds.new('w'); sc.world = w; w.use_nodes = True
    w.node_tree.nodes['Background'].inputs[0].default_value = (0.55, 0.62, 0.74, 1); w.node_tree.nodes['Background'].inputs[1].default_value = 0.35
    if not transparent:
        fl = bpy.data.meshes.new('Boden')
        pts, fac = [], []
        prof = [(-14, 0), (2.4, 0)] + [(2.4 + 3 * math.sin(a), 3 - 3 * math.cos(a)) for a in np.linspace(0.1, math.pi / 2, 14)] + [(5.4, 14)]
        for x in (-16, 16): pts += [(x, y, z - 1.54) for y, z in prof]
        n = len(prof); fac = [(i, i + 1, i + 1 + n, i + n) for i in range(n - 1)]
        fl.from_pydata(pts, [], fac); fl.polygons.foreach_set('use_smooth', [True] * len(fl.polygons))
        fl.materials.append(material('Boden', (0.17, 0.21, 0.28), 0.55))
        sc.collection.objects.link(bpy.data.objects.new('Boden', fl))

    def area(name, loc, size_, power, color=(1, 1, 1)):
        l = bpy.data.lights.new(name, 'AREA'); l.energy = power; l.size = size_; l.color = color
        o = bpy.data.objects.new(name, l); sc.collection.objects.link(o); o.location = loc
        from mathutils import Vector
        o.rotation_euler = (Vector((0, 0, -0.4)) - o.location).to_track_quat('-Z', 'Y').to_euler()
    area('Hauptlicht', (-3.6, -4.6, 4.2), 3.2, 330)
    area('Füllung', (4.6, -3.6, 1.2), 3.0, 90, (0.8, 0.88, 1))
    area('Kante', (2.6, 3.4, 3.4), 2.0, 330, (0.72, 0.84, 1))
    cam = bpy.data.cameras.new('Kamera'); cam.lens = 85
    c = bpy.data.objects.new('Kamera', cam); sc.collection.objects.link(c); sc.camera = c
    return c


def aim(cam, az, el, dist, target=(0, 0, -0.5)):
    from mathutils import Vector
    t = Vector(target)
    cam.location = t + Vector((math.sin(az) * math.cos(el), -math.cos(az) * math.cos(el), math.sin(el))) * dist
    cam.rotation_euler = (t - cam.location).to_track_quat('-Z', 'Y').to_euler()


def main():
    a = sys.argv[sys.argv.index('--') + 1:] if '--' in sys.argv else []
    opt = lambda k, d=None: a[a.index(k) + 1] if k in a else d
    for o in list(bpy.data.objects): bpy.data.objects.remove(o)
    ps = parts()
    if '--export' in a: export(ps)
    if '--icon' in a:
        rig = build_scene(ps); cam = studio(1024, 160, True)
        sc = bpy.context.scene; sc.render.resolution_y = 1024; sc.render.image_settings.color_mode = 'RGBA'; sc.view_settings.exposure = 0.95
        pose(rig, 'stehen'); rig['head'].rotation_euler = (0.03, -0.05, 0.0); bpy.context.view_layer.update()
        aim(cam, 0.2, 0.05, 7.0, (0.0, 0, -0.3))
        sc.render.filepath = str(pathlib.Path(opt('--icon')).resolve()); bpy.ops.render.render(write_still=True)
    elif '--blend' in a or '--render' in a:
        rig = build_scene(ps)
        cam = studio(int(opt('--size', 900)), int(opt('--samples', 96)))
        pose(rig, 'stehen'); aim(cam, 0.42, 0.10, 8.2)
        if '--blend' in a:
            bpy.context.preferences.filepaths.save_version = 0
            bpy.ops.wm.save_as_mainfile(filepath=str(HERE / 'keramik.blend'), compress=True)
        if '--render' in a:
            out = pathlib.Path(opt('--render')); out.mkdir(parents=True, exist_ok=True)
            views = [('stehen', 0.0, 0.03), ('stehen', 0.62, 0.10), ('winken', -0.35, 0.08), ('luke', 0.45, 0.12), ('stehen', 1.57, 0.03), ('stehen', 2.6, 0.12)]
            pick = opt('--views')
            for i, (nm, az, el) in enumerate(views):
                if pick and str(i) not in pick.split(','): continue
                pose(rig, nm); aim(cam, az, el, 8.2)
                bpy.context.scene.render.filepath = str(out / f'{i}-{nm}.png'); bpy.ops.render.render(write_still=True)


main()
