# The Vinyl preview's scene (see render.js): python3 cfg.py [key=value …] > scene.json
# Keys: progress (0…1 through the side), angle (the record's turn), style (0 straight, 1 S, 2 J), finish (0 aluminium,
# 1 black, 2 gold), weight (0 drum, 1 DJ, 2 ball), head (0 standard, 1 wide, 2 integrated), ring (1 light ring, 0 none), lift (mm), wear (0…1), yaw (radians, instead of progress), width, height, cx, cy, unit.
# SPDX-License-Identifier: GPL-3.0-or-later
import json, math, sys
MM = 0.86/150
P = (1.08, 0.565); L = 230.0
cfg = dict(width=1600, height=1000, cx=0.42, cy=0.5, unit=0.47,
           tint=[0.012, 0.012, 0.013, 1.0], deck=[0.4, 0.0, 1.0, 0.0])
outer, inner = 146*MM, 70*MM
songs = [5.2, 4.1, 6.3, 3.8, 4.4]
tot = sum(songs); gaps = []; acc = 0
for d in songs[:-1]:
    acc += d; gaps.append(outer - (outer-inner)*acc/tot)
cfg['gaps'] = gaps
angle = 0.6; progress = 0.37
args = dict(a.split('=') for a in sys.argv[1:])
progress = float(args.get('progress', progress)); angle = float(args.get('angle', angle))
style = float(args.get('style', 0)); finish = float(args.get('finish', 0)); lift = float(args.get('lift', 0)); wear=float(args.get('wear',0.3))
cfg['rec0'] = [angle, outer, inner, 3.7]; cfg['rec1'] = [len(gaps), wear, 0.15*MM, 0.0006]
def yaw_for(r):
    D = math.hypot(*P); l = L*MM
    phi0 = math.atan2(-P[1], -P[0]); d = math.acos((D*D + l*l - r*r)/(2*D*l))
    return phi0 + d
r = outer - (outer-inner)*progress
yaw = float(args['yaw']) if 'yaw' in args else yaw_for(r)
rest = -math.pi/2 - 0.03
cfg['arm0'] = [P[0], P[1], L, math.radians(22)]; cfg['arm1'] = [21.0, 30.0, style, finish]
cfg['deck'][3] = 1.0 - float(args.get('ring', 1)); cfg['arm2'] = [0.55, 0.04, 0.03, rest]; cfg['arm3'] = [float(args.get('weight', 0)), float(args.get('head', 0)), 0.0, 0.0]; cfg['pose'] = [yaw, lift, 1.0, 0.0]
for k in ('width','height'):
    if k in args: cfg[k] = int(args[k])
for k in ('cx','cy','unit'):
    if k in args: cfg[k] = float(args[k])
print(json.dumps(cfg))
