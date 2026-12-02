# The turntable preview's scene (see render.js): python3 cfg.py [key=value …] > scene.json
# Keys: model (0 Vespertine, 1 Studio, 2 Walnut, 3 Acrylic, 4 Console), view (0 top, 1 three-quarter, 2 eye level,
# 3 stylus), progress (0…1 through the side; -1 parked), angle, lift (mm), width, height, stand (0…1: the cover on its
# stand beside the deck, in the angled views), rays (a kept pixel's, 1/2/4) and keep (the kept picture's size against
# the window's: 1 now; the app before kept at most 2.4 million pixels, a single ray each). Mirrors
# VisualizerTurntables.swift's models and cameras.
# SPDX-License-Identifier: GPL-3.0-or-later
import json, math, sys
MM = 0.86 / 150
args = dict(a.split('=') for a in sys.argv[1:])
model = int(args.get('model', 0)); view = int(args.get('view', 0))
W = int(args.get('width', 1440)); H = int(args.get('height', 900))
# plMin, plMax, plH, edge, feet, platR, platZ0, platTop, matR, matT, pivot, length, tube, finish, cartridge, weight, head
M = [
    ((-1.16, -1.12), (1.62, 1.12), 0.26, 0.05, 0.05, 0.95, 0.012, 0.15, 0.90, 0.006, (1.08, 0.565), 230, 0, 0, (0.55, 0.04, 0.03), 0, 0),
    ((-1.10, -1.12), (1.50, 0.98), 0.30, 0.025, 0.07, 0.94, 0.012, 0.15, 0.875, 0.010, (1.02, 0.66), 230, 1, 0, (0.02, 0.02, 0.02), 1, 0),
    ((-1.18, -1.02), (1.54, 1.02), 0.34, 0.02, 0.06, 0.88, 0.04, 0.25, 0.865, 0.014, (1.04, 0.62), 227, 0, 1, (0.20, 0.10, 0.05), 0, 2),
    ((-1.00, -1.00), (1.56, 1.00), 0.12, 0.012, 0.12, 0.87, 0.03, 0.25, 0.0, 0.0, (1.12, 0.66), 242, 0, 0, (0.55, 0.07, 0.06), 2, 2),
    ((-1.24, -1.14), (1.60, 1.14), 0.40, 0.03, 0.04, 0.90, 0.012, 0.12, 0.885, 0.016, (1.06, 0.62), 227, 2, 2, (0.55, 0.52, 0.46), 0, 1),
][model]
plMin, plMax, plH, edge, feet, platR, platZ0, platTop, matR, matT, P, L, tube, finish, cart, weight, head = M
recZ = platTop + matT + 1.5 * MM
stand = float(args.get('stand', 0))
cfg = dict(width=W, height=H, tint=[0.012, 0.012, 0.013, 1.0], misc=[0.5, 0.8, stand, 0],
           keep=[float(args.get('rays', 4)), float(args.get('keep', 1)), 0, 0])
e = stand * stand * (3 - 2 * stand)
outer, inner = 146 * MM, 70 * MM
songs = [5.2, 4.1, 6.3, 3.8, 4.4]
tot = sum(songs); gaps = []; acc = 0
for dd in songs[:-1]:
    acc += dd; gaps.append(outer - (outer - inner) * acc / tot)
cfg['gaps'] = gaps
angle = float(args.get('angle', 0.6)); progress = float(args.get('progress', 0.37)); lift = float(args.get('lift', 0))
cfg['rec0'] = [angle, outer, inner, 3.7]; cfg['rec1'] = [len(gaps), 0.3, 0.15 * MM, 0.0006]
rest = -math.pi / 2 - 0.03
def yaw_for(r):
    D = math.hypot(*P); l = L * MM
    phi0 = math.atan2(-P[1], -P[0]); d = math.acos((D * D + l * l - r * r) / (2 * D * l))
    return phi0 + d
yaw = rest if progress < 0 else yaw_for(outer - (outer - inner) * progress)
if progress < 0: lift = 0
cfg['arm0'] = [P[0], P[1], L, math.radians(22)]; cfg['arm1'] = [21.0, 30.0 if model == 0 else recZ / MM, tube, finish]
cfg['arm2'] = [*cart, rest]; cfg['arm3'] = [weight, head, 0, 0]; cfg['pose'] = [yaw, lift, 1.0, 0.0]
cfg['deck0'] = [model, recZ, plH, edge]; cfg['deck1'] = [*plMin, *plMax]
cfg['deck2'] = [platR, platZ0, platTop, feet]; cfg['deck3'] = [matR, matT, *P]

# The camera (VinylCamera.view).
aspect = W / H
c = ((plMin[0] + plMax[0]) / 2 - 0.7 * e, (plMin[1] + plMax[1]) / 2 + 0.15 * e)
half = ((plMax[0] - plMin[0]) / 2 + 0.16 + 0.4 * e, (plMax[1] - plMin[1]) / 2 + 0.16 + 0.15 * e)
stylus = (P[0] + L * MM * math.cos(yaw), P[1] + L * MM * math.sin(yaw), lift * MM)
if view == 0:
    m = 0.08
    lo = (plMin[0] - m, plMin[1] - m); hi = (plMax[0] + m, plMax[1] + m)
    unit = min(W * 0.96 / (hi[0] - lo[0]), H * 0.96 / (hi[1] - lo[1]))
    cx = W / 2 - (lo[0] + hi[0]) / 2 * unit; cy = H / 2 + (lo[1] + hi[1]) / 2 * unit
    dist = 30.0
    cam = dict(target=((W / 2 - cx) / unit, (cy - H / 2) / unit, 0), az=-math.pi / 2, el=math.pi / 2, dist=dist,
               fov=2 * math.atan(H / 2 / unit / dist))
elif view == 1:
    fov = math.radians(30); radius = math.hypot(*half) * 0.92
    fit = min(fov, 2 * math.atan(math.tan(fov / 2) * aspect))
    cam = dict(target=(c[0] + 0.05, c[1] - 0.05, -recZ - 0.05 + 0.1 * e), az=-2.05, el=0.62 - 0.08 * e,
               dist=radius / math.sin(fit / 2), fov=fov)
elif view == 2:
    fit = min(1.25, max(0.7, aspect / 1.6))
    cam = dict(target=(0.25 - 0.75 * e, 0.05 * e, 0.05 + 0.42 * e), az=-1.35 - 0.1 * e, el=0.16 + 0.02 * e,
               dist=(4.6 + 2.9 * e) / fit, fov=math.radians(26))
else:
    cam = dict(target=(stylus[0] - 0.05, stylus[1], stylus[2] + 0.035), az=-2.45, el=0.20, dist=0.85, fov=math.radians(30))
ce = math.cos(cam['el'])
dr = (math.cos(cam['az']) * ce, math.sin(cam['az']) * ce, math.sin(cam['el']))
pos = [cam['target'][i] + dr[i] * cam['dist'] for i in range(3)]
fwd = [-x for x in dr]
right = [-math.sin(cam['az']), math.cos(cam['az']), 0.0]
up = [right[1] * fwd[2] - right[2] * fwd[1], right[2] * fwd[0] - right[0] * fwd[2], right[0] * fwd[1] - right[1] * fwd[0]]
cfg['cam0'] = [*pos, math.tan(cam['fov'] / 2)]; cfg['cam1'] = [*fwd, 0]; cfg['cam2'] = [*right, 0]; cfg['cam3'] = [*up, 0]
print(json.dumps(cfg))
