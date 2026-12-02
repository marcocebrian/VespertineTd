//
// Vespertine: the Vinyl style's turntables in 3D, from any camera. A deck (plinth, platter, mat, drive, controls) is a
// distance field, marched and lit once into a few textures whenever the camera, the deck or the window changes; each
// frame then lights only what moves (the record, the strobe dots, the ring of light), lays the tonearm's shadow over
// what the key light reaches, and draws the arm itself (VisualizerVinylShaders), hidden where the deck is nearer.
//
// `core` is in the same shared dialect as VisualizerVinylShaders' (it reads as GLSL ES 3.0 too: see
// scripts/turntable-preview). Deck space: record units, the spindle at x = y = 0, z up, the plinth's top at z = 0; the
// record's top is `recordZ` above it, which is z = 0 of the record space the cameras and the arm use.
// SPDX-License-Identifier: GPL-3.0-or-later
//

enum VisualizerDeckShaders {
    static var source: String { core + metalPasses }

    // MARK: The shared core

    static let core = #"""
// ---- Turntables -----------------------------------------------------------------------------------------------------

#define VD_FLOOR 0.0
#define VD_PLINTH 1.0
#define VD_PLATTER 2.0
#define VD_MAT 3.0
#define VD_RECORD 4.0
#define VD_CHROME 5.0
#define VD_BASE 6.0
#define VD_CONTROL 7.0
#define VD_RUBBER 8.0
#define VD_BELT 9.0
#define VD_GLASS 10.0
#define VD_PLATE 11.0
#define VD_WOOD 12.0
#define VD_LED 13.0
#define VD_KNOB 14.0
#define VD_STROBE_LAMP 15.0
#define VD_TARGET_LAMP 16.0
#define VD_SLOT 17.0
#define VD_STAND 18.0
#define VD_SLEEVE 19.0
#define VD_LED_R 1.0
#define VD_REC_T (1.5 * VY_MM)
#define VD_PULLEY float2(-0.98, 0.72)
#define VD_POD float2(-1.24, 0.66)
#define VD_PULLEY_R 0.062
#define VD_STROBE_AT float2(-0.99, -0.72)

/// A deck's measures (deck space). Mirrors `TurntableDeck`.
struct VdDeck {
    float model;          // 0 Vespertine, 1 Studio, 2 Walnut, 3 Acrylic, 4 Console
    float recordZ;        // the record's top above the plinth's
    float2 plMin;
    float2 plMax;
    float plH;
    float plE;
    float feetH;
    float platR;
    float platZ0;
    float platTop;
    float matR;
    float matT;
    float2 pivot;         // the tonearm's pivot: its armboard goes round it
    float stand;          // the album's cover on its stand beside the deck: 0 not there, 1 in place (it slides in)
};

VY_FN VyHit vdHit(VyHit r, float d, float id) {
    if (d < r.d) { r.d = d; r.id = id; }
    return r;
}

/// A cylinder standing on z0, up to z1, at `at`.
VY_FN float vdPost(float3 p, float2 at, float rad, float z0, float z1, float round) {
    return vyCylZ(p - float3(at, (z0 + z1) * 0.5), rad, (z1 - z0) * 0.5, round);
}

VY_FN float vdTorus(float3 p, float R, float r) { return length(float2(length(p.xy) - R, p.z)) - r; }

VY_FN float vdSegment(float2 p, float2 a, float2 b) {
    float2 pa = p - a, ba = b - a;
    float h = saturate(dot(pa, ba) / dot(ba, ba));
    return length(pa - ba * h);
}

/// A belt's two straight runs between the platter (radius r1 at the spindle) and a pulley (r2 at c2).
VY_FN float vdBeltRuns(float2 p, float2 c2, float r1, float r2) {
    float dist = length(c2);
    float2 u = c2 / dist;
    float a = acos(clamp((r1 - r2) / dist, -1.0, 1.0));
    float2 n1 = vyRot(u, a), n2 = vyRot(u, -a);
    return min(vdSegment(p, n1 * r1, c2 + n1 * r2), vdSegment(p, n2 * r1, c2 + n2 * r2));
}

// ---- The cover on its stand -----------------------------------------------------------------------------------------
// In the angled views the album's sleeve stands to the deck's left on a stand that goes with the deck: a graphite
// ledge (Vespertine), a black wire rack (Studio), a slotted walnut block (Walnut), a clear acrylic L (Acrylic), a
// teak easel (Radiogram). Mirrors `TurntableDeck.coverStand` (VisualizerTurntables.swift).

#define VD_SLEEVE_HALF 0.883
#define VD_SLEEVE_T 0.0086
#define VD_STAND_LEAN 0.26

/// Where the sleeve stands (deck space): the middle of its bottom edge on the floor (`base`, z the floor's), the
/// directions across it, toward whoever looks at it (level), up it (leaning back) and out of its face; its middle.
struct VdStand {
    float3 base;
    float3 across;
    float3 toward;
    float3 up;
    float3 face;
    float3 centre;
    float ledge;
};

VY_FN float vdStandLedge(int m) {
    return m == 4 ? 0.30 : m == 3 ? 0.026 : m == 2 ? 0.035 : 0.05;
}

VY_FN VdStand vdStandFrame(VdDeck d) {
    VdStand st;
    int m = int(d.model + 0.5);
    float floorZ = -d.plH - d.feetH;
    float slide = 1.0 - saturate(d.stand);
    st.base = float3(d.plMin.x - 0.98 - slide * 3.4, d.plMax.y - 0.78, floorZ);
    float2 f = normalize(float2(-0.12, -0.99));
    st.across = float3(-f.y, f.x, 0.0);
    st.toward = float3(f, 0.0);
    st.up = float3(-f * sin(VD_STAND_LEAN), cos(VD_STAND_LEAN));
    st.face = cross(st.across, st.up);
    st.ledge = vdStandLedge(m);
    st.centre = st.base + float3(0.0, 0.0, st.ledge) + st.up * VD_SLEEVE_HALF + st.face * VD_SLEEVE_T;
    return st;
}

/// The stand and the sleeve on it (deck space). `noGlass`: without the acrylic stand's panes.
VY_FN VyHit vdStandMap(float3 p, VdDeck d, bool noGlass, VyHit r) {
    VdStand st = vdStandFrame(d);
    int m = int(d.model + 0.5);
    // The sleeve's own frame (x across, y up it, z out of its face, from its middle), and the stand's on the floor
    // (x across, y toward the viewer, z up).
    float3 w = p - st.centre;
    float3 s = float3(dot(w, st.across), dot(w, st.up), dot(w, st.face));
    float3 b = p - st.base;
    float3 q = float3(dot(b, st.across), dot(b, st.toward), b.z);
    r = vdHit(r, vyBox(s, float3(VD_SLEEVE_HALF, VD_SLEEVE_HALF, VD_SLEEVE_T), 0.004), VD_SLEEVE);
    float hh = VD_SLEEVE_HALF;
    if (m == 0) {
        // A graphite ledge: a low slab, a lip in front, a slim back plate the sleeve leans on.
        r = vdHit(r, vyBox(q - float3(0.0, -0.06, 0.022), float3(0.66, 0.16, 0.022), 0.018), VD_STAND);
        r = vdHit(r, vyBox(q - float3(0.0, 0.045, 0.075), float3(0.66, 0.011, 0.031), 0.008), VD_STAND);
        r = vdHit(r, vyBox(s - float3(0.0, -hh + 0.55, -VD_SLEEVE_T - 0.014), float3(0.20, 0.55, 0.012), 0.01), VD_STAND);
    } else if (m == 1) {
        // A black wire rack: two runners on the floor, a front rail, two uprights behind the sleeve.
        for (int i = 0; i < 2; i++) {
            float x = i == 0 ? -0.42 : 0.42;
            r = vdHit(r, vyCapsule(q, float3(x, -0.62, 0.009), float3(x, 0.05, 0.009), 0.009), VD_STAND);
            r = vdHit(r, vyCapsule(q, float3(x, 0.05, 0.009), float3(x, 0.05, 0.08), 0.008), VD_STAND);
            r = vdHit(r, vyCapsule(s, float3(x, -hh - 0.08, -VD_SLEEVE_T - 0.01), float3(x, 0.30, -VD_SLEEVE_T - 0.01), 0.008),
                      VD_STAND);
        }
        r = vdHit(r, vyCapsule(q, float3(-0.42, 0.05, 0.08), float3(0.42, 0.05, 0.08), 0.008), VD_STAND);
        r = vdHit(r, vyCapsule(q, float3(-0.42, -0.62, 0.009), float3(0.42, -0.62, 0.009), 0.008), VD_STAND);
    } else if (m == 2) {
        // A walnut block, the sleeve standing in a slot cut in it.
        r = vdHit(r, vyBox(q - float3(0.0, -0.03, 0.06), float3(0.52, 0.12, 0.06), 0.012), VD_STAND);
    } else if (m == 3) {
        // A clear acrylic L: a foot, a lip, a pane behind.
        if (!noGlass) {
            r = vdHit(r, vyBox(q - float3(0.0, -0.20, 0.011), float3(0.62, 0.27, 0.011), 0.004), VD_GLASS);
            r = vdHit(r, vyBox(q - float3(0.0, 0.05, 0.045), float3(0.62, 0.008, 0.035), 0.004), VD_GLASS);
            r = vdHit(r, vyBox(s - float3(0.0, -0.18, -VD_SLEEVE_T - 0.012), float3(0.62, 0.66, 0.009), 0.004), VD_GLASS);
        }
    } else {
        // A teak easel: two legs splayed in front, one behind, a ledge across them the sleeve rests on.
        float3 apex = st.centre + st.up * (hh + 0.12) - st.face * 0.05;
        for (int i = 0; i < 2; i++) {
            float x = i == 0 ? -1.0 : 1.0;
            float3 foot = st.base + st.across * (x * 0.62) + st.toward * 0.02;
            r = vdHit(r, vyCapsule(p, foot, apex + st.across * (x * 0.07), 0.02), VD_STAND);
        }
        r = vdHit(r, vyCapsule(p, st.base - st.toward * 0.95, apex - st.face * 0.03, 0.018), VD_STAND);
        r = vdHit(r, vyBox(s - float3(0.0, -hh - 0.02, 0.01), float3(0.78, 0.022, 0.045), 0.01), VD_STAND);
    }
    return r;
}

/// Where a ray from `ro` along `rd` (deck space) is behind the stand's reach, so the march takes it in.
struct VdBounds {
    float3 lo;
    float3 hi;
};

VY_FN VdBounds vdBounds(VdDeck d) {
    VdBounds b;
    float floorZ = -d.plH - d.feetH;
    b.lo = float3(d.plMin - 0.5, floorZ - 0.01);
    b.hi = float3(d.plMax + 0.5, d.recordZ + 0.2);
    if (d.stand > 0.001) {
        VdStand st = vdStandFrame(d);
        b.lo = min(b.lo, float3(st.base.xy - 1.25, floorZ - 0.01));
        b.hi = max(b.hi, float3(st.base.xy + 1.25, floorZ + 2.15));
    }
    return b;
}

/// The deck's distance field (deck space) and which surface is nearest. `noGlass`: as if the acrylic weren't there
/// (to see through it, and for shadows, which it hardly casts).
VY_FN VyHit vdMap(float3 p, VdDeck d, bool noGlass) {
    VyHit r;
    r.d = 1e5;
    r.id = VD_FLOOR;
    int m = int(d.model + 0.5);
    float2 c = (d.plMin + d.plMax) * 0.5, hs = (d.plMax - d.plMin) * 0.5;
    float floorZ = -d.plH - d.feetH;

    // The plinth.
    if (m == 4) {
        // A teak cabinet whose top stands 9 mm above the deck plate set into it.
        float cab = vyBox(p - float3(c, (0.05 - d.plH) * 0.5), float3(hs, (0.05 + d.plH) * 0.5), d.plE);
        cab = max(cab, -vyBox(p - float3(c, 0.10), float3(hs - 0.09, 0.12), 0.012));
        r = vdHit(r, cab, VD_WOOD);
        r = vdHit(r, vyBox(p - float3(c, -0.02), float3(hs - 0.09, 0.02), 0.004), VD_PLATE);
    } else if (m == 3) {
        if (!noGlass) r = vdHit(r, vyBox(p - float3(c, -d.plH * 0.5), float3(hs, d.plH * 0.5), d.plE), VD_GLASS);
    } else {
        float pl = vyBox(p - float3(c, -d.plH * 0.5), float3(hs, d.plH * 0.5), d.plE);
        if (m == 0) {
            // The groove the ring of light sits in.
            pl = max(pl, -vdTorus(p, VD_LED_R, 0.014));
            r = vdHit(r, vdTorus(p + float3(0.0, 0.0, 0.008), VD_LED_R, 0.008), VD_LED);
        }
        if (m == 1) pl = max(pl, -vyBox(p - float3(1.30, -0.52, 0.0), float3(0.016, 0.40, 0.03), 0.006));
        r = vdHit(r, pl, VD_PLINTH);
    }

    // Feet: rubber, or chrome cones under the acrylic.
    float2 fq = abs(p.xy - c) - (hs - float2(0.24, 0.22));
    r = vdHit(r, vdPost(float3(fq, p.z), float2(0.0), m == 3 ? 0.055 : 0.11, floorZ, -d.plH + 0.01, 0.015),
              m == 3 ? VD_CHROME : VD_RUBBER);

    // The platter, its mat, the record and the spindle.
    float platter = vdPost(p, float2(0.0), d.platR, d.platZ0, d.platTop, 0.006);
    if (m == 3) {
        if (!noGlass) r = vdHit(r, platter, VD_GLASS);
        r = vdHit(r, vdPost(p, float2(0.0), 0.10, 0.0, d.platZ0 + 0.001, 0.004), VD_CHROME);
    } else {
        r = vdHit(r, platter, VD_PLATTER);
    }
    if (m == 4) r = vdHit(r, vdTorus(p - float3(0.0, 0.0, d.platTop - 0.004), d.platR - 0.004, 0.008), VD_CHROME);
    if (d.matT > 0.0) r = vdHit(r, vdPost(p, float2(0.0), d.matR, d.platTop - 0.001, d.platTop + d.matT, 0.003), VD_MAT);
    r = vdHit(r, vdPost(p, float2(0.0), VY_RECORD_R, d.recordZ - VD_REC_T, d.recordZ, 0.0035), VD_RECORD);
    r = vdHit(r, vdPost(p, float2(0.0), VY_SPINDLE_R, d.recordZ - 0.01, d.recordZ + 0.075, VY_SPINDLE_R * 0.45), VD_CHROME);
    if (m == 3) {
        // The record clamp.
        r = vdHit(r, vdPost(p, float2(0.0), 0.15, d.recordZ, d.recordZ + 0.07, 0.012), VD_CHROME);
        r = vdHit(r, vdPost(p, float2(0.0), 0.11, d.recordZ + 0.06, d.recordZ + 0.10, 0.02), VD_CHROME);
    }

    // Belt drives: the pulley in the plinth's corner, or a motor pod standing beside it.
    if (m == 2) {
        r = vdHit(r, vdPost(p, VD_PULLEY, VD_PULLEY_R, 0.0, 0.17, 0.008), VD_CHROME);
        r = vdHit(r, vdPost(p, VD_PULLEY, 0.11, 0.0, 0.025, 0.006), VD_BASE);
        float run = vdBeltRuns(p.xy, VD_PULLEY, d.platR, VD_PULLEY_R);
        r = vdHit(r, max(run - 0.004, abs(p.z - 0.13) - 0.011), VD_BELT);
    } else if (m == 3) {
        r = vdHit(r, vdPost(p, VD_POD, 0.17, floorZ, 0.06, 0.03), VD_CHROME);
        r = vdHit(r, vdPost(p, VD_POD, VD_PULLEY_R, 0.06, 0.16, 0.008), VD_CHROME);
        float run = vdBeltRuns(p.xy, VD_POD, d.platR, VD_PULLEY_R);
        r = vdHit(r, max(run - 0.004, abs(p.z - 0.12) - 0.011), VD_BELT);
    }

    // The armboard round the tonearm's pivot (the arm, its pillar and its rest are the tonearm's own), its
    // anti-skate dial and cue lever.
    if (m == 1) {
        r = vdHit(r, vdPost(p, d.pivot, 0.25, 0.0, 0.022, 0.008), VD_BASE);
        r = vdHit(r, vdPost(p, d.pivot, 0.14, 0.0, 0.06, 0.006), VD_CHROME);
    } else if (m == 3) {
        r = vdHit(r, vdPost(p, d.pivot, 0.24, 0.0, 0.03, 0.01), VD_CHROME);
    } else if (m == 2) {
        r = vdHit(r, vdPost(p, d.pivot, 0.16, 0.0, 0.012, 0.004), VD_CHROME);
    } else {
        r = vdHit(r, vdPost(p, d.pivot, 0.15, 0.0, 0.012, 0.005), VD_BASE);
    }
    r = vdHit(r, vdPost(p, d.pivot + float2(-0.16, 0.12), 0.042, 0.0, 0.045, 0.01), VD_KNOB);

    // Controls.
    if (m == 0) {
        r = vdHit(r, vdPost(p, float2(1.38, -0.86), 0.075, 0.0, 0.035, 0.01), VD_CHROME);
    } else if (m == 1) {
        r = vdHit(r, vyBox(p - float3(-0.84, -0.94, 0.008), float3(0.11, 0.07, 0.014), 0.012), VD_CONTROL);
        r = vdHit(r, vdPost(p, float2(-0.56, -0.99), 0.034, 0.0, 0.014, 0.005), VD_CONTROL);
        r = vdHit(r, vdPost(p, float2(-0.44, -0.99), 0.034, 0.0, 0.014, 0.005), VD_CONTROL);
        r = vdHit(r, vdPost(p, VD_STROBE_AT, 0.05, 0.0, 0.05, 0.012), VD_STROBE_LAMP);
        r = vdHit(r, vdPost(p, float2(-0.96, 0.84), 0.022, 0.0, 0.11, 0.006), VD_BASE);
        r = vdHit(r, length(p - float3(-0.96, 0.84, 0.12)) - 0.032, VD_TARGET_LAMP);
        r = vdHit(r, vyBox(p - float3(1.30, -0.52, 0.02), float3(0.075, 0.034, 0.024), 0.01), VD_KNOB);
    } else if (m == 2) {
        r = vdHit(r, vyBox(p - float3(-0.98, -0.86, 0.008), float3(0.06, 0.035, 0.012), 0.008), VD_CHROME);
    } else if (m == 4) {
        r = vdHit(r, vdPost(p, float2(-0.96, -0.88), 0.10, 0.0, 0.03, 0.012), VD_CHROME);
        r = vdHit(r, vdPost(p, float2(-0.96, -0.88), 0.06, 0.0, 0.075, 0.015), VD_KNOB);
        r = vdHit(r, vyBox(p - float3(-0.96, -0.88, 0.078), float3(0.012, 0.055, 0.006), 0.004), VD_KNOB);
    }
    if (d.stand > 0.001) r = vdStandMap(p, d, noGlass, r);
    return r;
}

VY_FN float3 vdNormal(float3 p, VdDeck d) {
    float e = 0.0005;
    float2 k = float2(1.0, -1.0);
    return normalize(k.xyy * vdMap(p + k.xyy * e, d, false).d + k.yyx * vdMap(p + k.yyx * e, d, false).d
                   + k.yxy * vdMap(p + k.yxy * e, d, false).d + k.xxx * vdMap(p + k.xxx * e, d, false).d);
}

/// The key light's visibility at `p` past the deck itself (soft, as a large softbox gives). Acrylic is left out.
VY_FN float vdShadow(float3 p, float3 L, VdDeck dk) {
    // The cover's stand shades the floor and itself, not the deck: its long shadow across the record would hide it.
    VdDeck d = dk;
    if (d.stand > 0.001 && p.z > -d.plH - d.feetH + 0.02) {
        VdStand st = vdStandFrame(d);
        if (length(p.xy - st.base.xy) > 1.3) d.stand = 0.0;
    }
    float vis = 1.0, t = 0.004;
    for (int i = 0; i < 48; i++) {
        float h = vdMap(p + L * t, d, true).d;
        vis = min(vis, 9.0 * h / t);
        t += clamp(h, 0.004, 0.15);
        if (vis < 0.002 || t > 3.0) break;
    }
    vis = saturate(vis);
    return vis * vis * (3.0 - 2.0 * vis);
}

/// How open the surface at `p` is to the room (1: wide open).
VY_FN float vdOcclusion(float3 p, float3 n, VdDeck d) {
    float o = 0.0, s = 1.0;
    for (int i = 1; i <= 5; i++) {
        float h = 0.004 + 0.006 * float(i * i);
        o += (h - vdMap(p + n * h, d, false).d) * s;
        s *= 0.62;
    }
    return saturate(1.0 - o * 3.2);
}

VY_FN float vdFbm(float2 p) {
    float s = 0.0, a = 0.5;
    for (int i = 0; i < 4; i++) { s += a * vyNoise(p); p = p * 2.03 + 17.1; a *= 0.5; }
    return s;
}

/// Wood: growth rings along x that wander, fine pores streaking along them, the colour drifting board to board.
VY_FN float3 vdWood(float3 p, float3 dark, float3 light, float scale) {
    float2 w = float2(p.x, p.y + p.z * 0.7) * scale;
    float warp = vdFbm(w * float2(0.35, 1.1)) * 0.9 + vdFbm(w * float2(1.6, 4.0)) * 0.15;
    float ring = fract((w.y + warp) * 11.0);
    float late = smoothstep(0.0, 0.22, ring) * smoothstep(1.0, 0.5, ring);
    float pores = vdFbm(float2(w.x * 50.0, w.y * 700.0));
    return mix(dark, light, 0.5 * late + 0.5 * pores) * (0.82 + 0.36 * vdFbm(w * float2(0.7, 2.5) + 3.1));
}

/// Machined metal turned about the spindle (a platter's top): its fine circular tool marks catch each light along
/// a radius, as the grooves do.
VY_FN float3 vdTurned(float3 p, float3 n, float3 V, float3 metal, float vis) {
    float r = max(length(p.xy), 1e-4);
    float3 T = normalize(float3(-p.y, p.x, 0.0) / r + float3(1e-6, 0.0, 0.0));
    float3 B = float3(p.xy / r, 0.0);
    float3 col = float3(0.0);
    for (int i = 0; i < VY_LIGHTS; i++) {
        VyLight l = vyLight(i);
        float g = vyGrooveSpec(l.dir, l.size, V, T, B, 0.55, 0.25, 0.30, 0.0);
        col += l.colour * (i == 0 ? vis : 1.0) * (g * 2.2 + 0.20 * max(dot(n, l.dir), 0.0) / VY_PI);
    }
    col += vyEnv(reflect(-V, n), 0.25) * 0.40;
    return col * metal * (0.94 + 0.06 * vyNoise1(r * 4000.0));
}

/// A deck surface lit (what doesn't move: everything but the record, the strobe dots and the lights). `vis`: the
/// key light's visibility; `ao`: how open it is.
VY_FN float3 vdSurface(float id, float3 p, float3 n, float3 V, VdDeck d, float vis, float ao) {
    int m = int(d.model + 0.5);
    float3 col = float3(0.0);
    if (id == VD_PLINTH) {
        if (m == 0) {
            float grain = vyNoise(p.xy * 900.0);
            col = vyShade(n, V, float3(0.030, 0.031, 0.034) * (0.9 + 0.2 * grain), float3(0.05), 0.46, vis);
        } else if (m == 1) {
            float3 ink = float3(0.020, 0.020, 0.021) * (0.92 + 0.16 * vyNoise(p.xy * 700.0));
            // The pitch scale printed beside the fader.
            if (n.z > 0.9 && abs(p.x - 1.215) < 0.02 && abs(p.y + 0.52) < 0.38) {
                float tick = 1.0 - smoothstep(0.0025, 0.004, abs(fract((p.y + 0.52) / 0.08 + 0.5) - 0.5) * 0.08);
                ink = mix(ink, float3(0.55), tick * (abs(p.y + 0.52) < 0.01 ? 1.0 : 0.6));
            }
            col = vyShade(n, V, ink, float3(0.045), 0.55, vis);
        } else {
            col = vyShade(n, V, vdWood(p, float3(0.05, 0.026, 0.014), float3(0.17, 0.088, 0.045), 1.0), float3(0.04), 0.30, vis);
        }
    } else if (id == VD_WOOD) {
        col = vyShade(n, V, vdWood(p, float3(0.13, 0.055, 0.02), float3(0.30, 0.14, 0.055), 1.3), float3(0.04), 0.34, vis);
    } else if (id == VD_PLATE) {
        float brush = vyNoise(float2(p.x * 4.0, p.y * 900.0));
        col = vyShade(n, V, float3(0.0), float3(0.80, 0.70, 0.52) * (0.92 + 0.1 * brush), 0.26 + 0.1 * brush, vis);
    } else if (id == VD_PLATTER) {
        if (m == 4) {
            col = vyShade(n, V, float3(0.03, 0.03, 0.033), float3(0.05), 0.40, vis);
        } else if (n.z > 0.7) {
            col = vdTurned(p, n, V, float3(0.90, 0.905, 0.91), vis);
        } else {
            float lines = vyNoise1(p.z * 1600.0);
            col = vyShade(n, V, float3(0.0), float3(0.90, 0.905, 0.91), 0.18 + 0.12 * lines, vis);
        }
    } else if (id == VD_MAT) {
        if (m == 4) {
            // Ribbed rubber: the ribs tilt the surface in and out.
            float rr = length(p.xy);
            float3 nr = normalize(float3(p.xy / max(rr, 1e-4) * 0.35 * sin(rr * 260.0), 1.0));
            col = vyShade(n.z > 0.7 ? nr : n, V, float3(0.014), float3(0.04), 0.55, vis);
        } else {
            float fuzz = vyNoise(p.xy * 500.0);
            float3 felt = (m == 2 ? float3(0.05, 0.05, 0.055) : float3(0.018)) * (0.8 + 0.4 * fuzz);
            col = vyShade(n, V, felt, float3(0.02), 0.9, vis);
        }
    } else if (id == VD_CHROME) {
        col = vyShade(n, V, float3(0.0), float3(0.95, 0.95, 0.96), 0.07, vis);
    } else if (id == VD_BASE) {
        col = vyShade(n, V, float3(0.01), float3(0.06, 0.06, 0.065), 0.35, vis);
    } else if (id == VD_CONTROL) {
        col = vyShade(n, V, float3(0.0), float3(0.85, 0.85, 0.86), 0.28, vis);
    } else if (id == VD_RUBBER) {
        col = vyShade(n, V, float3(0.015), float3(0.03), 0.8, vis);
    } else if (id == VD_BELT) {
        col = vyShade(n, V, float3(0.012), float3(0.04), 0.35, vis);
    } else if (id == VD_KNOB) {
        col = vyShade(n, V, float3(0.02), float3(0.045), 0.3, vis);
    } else if (id == VD_STROBE_LAMP) {
        col = vyShade(n, V, float3(0.05, 0.02, 0.01), float3(0.04), 0.2, vis);
    } else if (id == VD_TARGET_LAMP) {
        col = vyShade(n, V, float3(0.05), float3(0.04), 0.2, vis) + float3(1.0, 0.92, 0.8) * 1.4;
    } else if (id == VD_STAND) {
        if (m == 0) {
            float grain = vyNoise(p.xy * 900.0 + p.z * 300.0);
            col = vyShade(n, V, float3(0.030, 0.031, 0.034) * (0.9 + 0.2 * grain), float3(0.05), 0.40, vis);
        } else if (m == 1) {
            col = vyShade(n, V, float3(0.012, 0.012, 0.013), float3(0.04), 0.42, vis);
        } else if (m == 2) {
            col = vyShade(n, V, vdWood(p * float3(1.0, 1.0, 0.4), float3(0.05, 0.026, 0.014), float3(0.17, 0.088, 0.045), 1.6),
                          float3(0.04), 0.30, vis);
        } else {
            col = vyShade(n, V, vdWood(p.yzx, float3(0.13, 0.055, 0.02), float3(0.30, 0.14, 0.055), 2.2), float3(0.04), 0.34, vis);
        }
    } else if (id == VD_RECORD) {
        // The record's rim (its top is lit with the record, each frame).
        col = vyShade(n, V, float3(0.010), float3(0.045), 0.25, vis);
    }
    return col * (0.3 + 0.7 * ao);
}

/// Whether a surface is lit each frame rather than kept.
VY_FN bool vdMoving(float id) { return id == VD_RECORD || id == VD_LED || id == VD_STROBE_LAMP || id == VD_SLEEVE; }

VY_FN float vdLuma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

/// The deck seen along a ray, as kept between frames.
struct VdTrace {
    float3 colour;    // lit (linear); for a surface lit each frame: its key light's visibility, its openness, 0
    float t;          // how far along the ray (-1: nothing at all)
    float3 n;
    float id;
    float keyShare;   // how much of `colour` is the key light's (the arm's shadow takes that away)
};

/// The ray's span through the box from `lo` to `hi`.
VY_FN float2 vdBox(float3 ro, float3 rd, float3 lo, float3 hi) {
    float3 inv = 1.0 / rd;
    float3 t0 = (lo - ro) * inv, t1 = (hi - ro) * inv;
    float3 a = min(t0, t1), b = max(t0, t1);
    return float2(max(max(a.x, a.y), max(a.z, 0.0)), min(min(b.x, b.y), b.z));
}

VY_FN float vdMarch(float3 ro, float3 rd, float t, float t1, float pix, VdDeck d, bool noGlass) {
    for (int i = 0; i < 160; i++) {
        float h = vdMap(ro + rd * t, d, noGlass).d;
        if (h < 0.0002 + t * pix * 0.5) return t;
        t += h * 0.92;
        if (t > t1) break;
    }
    return -1.0;
}

/// The floor the deck stands on: dark, its own soft shadow, darker still right under the plinth.
VY_FN float3 vdFloor(float3 p, float3 V, VdDeck d) {
    float vis = vdShadow(p + float3(0.0, 0.0, 0.002), vyLight(0).dir, d);
    float2 c = (d.plMin + d.plMax) * 0.5, hs = (d.plMax - d.plMin) * 0.5;
    float2 q = abs(p.xy - c) - hs;
    float box = length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0);
    float contact = mix(0.25, 1.0, smoothstep(-0.05, 0.45, box));
    float3 albedo = float3(0.030, 0.028, 0.027) * (0.9 + 0.2 * vdFbm(p.xy * 3.0));
    return vyShade(float3(0.0, 0.0, 1.0), V, albedo, float3(0.03), 0.6, vis) * contact;
}

/// What a static surface looks like lit, and the key light's share of it.
VY_FN float4 vdLit(float id, float3 p, float3 n, float3 V, VdDeck d, float vis, float ao) {
    float3 lit = vdSurface(id, p, n, V, d, vis, ao);
    float3 dark = vdSurface(id, p, n, V, d, 0.0, ao);
    return float4(lit, saturate(1.0 - vdLuma(dark) / max(vdLuma(lit), 1e-5)));
}

/// The deck along a ray from `ro` (record space) in direction `rd`; `pix`: a pixel's angle (radians).
VY_FN VdTrace vdTrace(float3 ro, float3 rd, float pix, VdDeck d) {
    VdTrace o;
    o.colour = float3(0.0);
    o.t = -1.0;
    o.n = float3(0.0, 0.0, 1.0);
    o.id = VD_FLOOR;
    o.keyShare = 0.0;
    float3 lift = float3(0.0, 0.0, d.recordZ);
    float3 dro = ro + lift;                                   // the ray in deck space
    float floorZ = -d.plH - d.feetH;
    VdBounds bounds = vdBounds(d);
    float2 span = vdBox(dro, rd, bounds.lo, bounds.hi);
    float t = span.x < span.y ? vdMarch(dro, rd, span.x, span.y, pix, d, false) : -1.0;
    float3 V = -rd;
    float3 L = vyLight(0).dir;
    if (t < 0.0) {
        float tf = rd.z < -1e-4 ? (floorZ - dro.z) / rd.z : -1.0;
        if (tf > 0.0) {
            o.t = tf;
            o.colour = vdFloor(dro + rd * tf, V, d);
        }
        return o;
    }
    float3 p = dro + rd * t;
    float3 n = vdNormal(p, d);
    float vis = vdShadow(p + n * 0.003, L, d);
    float ao = vdOcclusion(p, n, d);
    float id = vdMap(p, d, false).id;
    o.t = t;
    o.n = n;
    o.id = id;
    if (id == VD_GLASS) {
        // Acrylic: what it reflects, the light its edges catch, and what's behind it, smoked.
        float F = 0.04 + 0.96 * pow(1.0 - max(dot(n, V), 0.0), 5.0);
        float3 refl = vyEnv(reflect(rd, n), 0.03) * F;
        float3 rd2 = refract(rd, n, 1.0 / 1.49);
        float3 p2 = p + rd2 * 0.004;
        float2 span2 = vdBox(p2, rd2, bounds.lo, bounds.hi);
        float t2 = vdMarch(p2, rd2, 0.0, span2.y, pix, d, true);
        float3 behind;
        if (t2 > 0.0) {
            float3 q = p2 + rd2 * t2;
            float3 n2 = vdNormal(q, d);
            float id2 = vdMap(q, d, true).id;
            // (The sleeve seen through the acrylic: its card, plainly lit; its face is drawn each frame.)
            behind = id2 == VD_SLEEVE ? vyShade(n2, -rd2, float3(0.20), float3(0.04), 0.5, 1.0)
                   : vdSurface(id2 == VD_RECORD ? VD_RECORD : id2, q, n2, -rd2, d, vdShadow(q + n2 * 0.003, L, d), 1.0);
        } else {
            float tf = rd2.z < -1e-4 ? (floorZ - p2.z) / rd2.z : -1.0;
            behind = tf > 0.0 ? vdFloor(p2 + rd2 * tf, -rd2, d) : float3(0.01);
        }
        float edge = 1.0 - abs(n.z);
        o.colour = behind * float3(0.32, 0.33, 0.36) * (1.0 - F) + refl
                 + float3(0.7, 0.75, 0.85) * edge * 0.08 * (0.5 + 0.5 * vis) + float3(0.9, 0.95, 1.0) * pow(edge, 6.0) * 0.06;
        o.keyShare = 0.2 * vis;
        return o;
    }
    if (vdMoving(id) && !(id == VD_RECORD && n.z < 0.7)) {
        o.colour = float3(vis, ao, 0.0);
        return o;
    }
    float4 lit = vdLit(id, p, n, V, d, vis, ao);
    o.colour = lit.rgb;
    o.keyShare = lit.a;
    return o;
}

/// What's kept of one pixel of the deck, from a few rays through it (so its edges are smooth, at any size): the
/// still surfaces lit and averaged, how much of the pixel is a surface lit each frame (the record, the lights, the
/// sleeve) and how that one's lit, and how much is the room; and one surface's place to stand for the pixel (one
/// lit each frame if any is in it).
struct VdKept {
    float3 colour;        // the still surfaces, lit, each weighted by its share of the pixel
    float keyShare;       // how much of that is the key light's (the arm's shadow takes that away)
    float movingVis;      // the surface lit each frame: its key light's visibility and its openness
    float movingOpen;
    float moving;         // its share of the pixel
    float room;           // the room's share (nothing there, or the floor fading into it)
    float floorShare;     // the floor's and nothing's (the sleeve from above lies there)
    float3 n;             // the surface that stands for the pixel
    float t;
    float id;
};

/// Sample `i` of `count` (1, 2 or 4) through a pixel, from its middle (a rotated grid: edges at any angle are
/// smoothed evenly).
VY_FN float2 vdSubsample(int i, int count) {
    if (count == 2) return i == 0 ? float2(0.25, 0.25) : float2(-0.25, -0.25);
    if (count >= 4) {
        if (i == 0) return float2(0.125, 0.375);
        if (i == 1) return float2(0.375, -0.125);
        if (i == 2) return float2(-0.125, -0.375);
        return float2(-0.375, 0.125);
    }
    return float2(0.0);
}

/// The ray through point `px` of a picture `size` pixels big (y down), from a camera looking along `fw` with `rt`
/// right and `up` up, tan(fov / 2) `th`.
VY_FN float3 vdRayDir(float2 px, float2 size, float3 fw, float3 rt, float3 up, float th) {
    float2 s = float2(2.0 * px.x - size.x, size.y - 2.0 * px.y) / size.y;
    return normalize(fw + (s.x * rt + s.y * up) * th);
}

/// The pixel at `px` (its middle) of a picture `size` pixels big, from `count` rays.
VY_FN VdKept vdKeep(float2 px, float2 size, float3 ro, float3 fw, float3 rt, float3 up, float th, int count, VdDeck d) {
    VdKept k;
    k.colour = float3(0.0);
    k.keyShare = 0.0;
    k.movingVis = 0.0;
    k.movingOpen = 0.0;
    k.moving = 0.0;
    k.room = 0.0;
    k.floorShare = 0.0;
    k.n = float3(0.0, 0.0, 1.0);
    k.t = -1.0;
    k.id = VD_FLOOR;
    float pix = 2.0 * th / size.y;
    float each = 1.0 / float(count);
    float still = 0.0;
    bool chosen = false, chosenMoving = false;
    float2 mid = (d.plMin + d.plMax) * 0.5;
    for (int i = 0; i < count; i++) {
        float3 rd = vdRayDir(px + vdSubsample(i, count), size, fw, rt, up, th);
        VdTrace tr = vdTrace(ro, rd, pix, d);
        bool moving = tr.t > 0.0 && vdMoving(tr.id) && !(tr.id == VD_RECORD && tr.n.z < 0.7);
        if (moving) {
            k.movingVis += tr.colour.x * each;
            k.movingOpen += tr.colour.y * each;
            k.moving += each;
            if (!chosenMoving) { k.n = tr.n; k.t = tr.t; k.id = tr.id; chosen = true; chosenMoving = true; }
        } else {
            if (tr.t < 0.0) {
                k.room += each;
                k.floorShare += each;
            } else if (tr.id == VD_FLOOR) {
                float3 fp = ro + rd * tr.t;
                float fade = exp(-max(length(fp.xy - mid) - 1.6, 0.0) * 0.9);
                k.colour += tr.colour * fade * each;
                k.room += (1.0 - fade) * each;
                k.floorShare += each;
            } else {
                k.colour += tr.colour * each;
                k.keyShare += tr.keyShare;
                still += 1.0;
            }
            if (!chosen) { k.n = tr.n; k.t = tr.t; k.id = tr.id; chosen = true; }
        }
    }
    k.keyShare = still > 0.0 ? k.keyShare / still : 0.0;
    if (k.moving > 0.0) {
        k.movingVis /= k.moving;
        k.movingOpen /= k.moving;
    }
    return k;
}

/// The sleeve's card where the stand holds it: the cover on its face (or the theme's colours without one), plain
/// card behind and on its edges. `sq`: across and up its face from its middle (record units).
VY_FN float3 vdSleeveCard(float2 sq, float front, float hasArt, float3 a, float3 b VY_ART_PARAM) {
    float3 c = float3(0.30, 0.29, 0.27);
    if (front > 0.5) {
        float2 uv = float2(sq.x, -sq.y) / (2.0 * VD_SLEEVE_HALF) + 0.5;
        c = hasArt > 0.5 ? vyLinear(VY_ART(uv).rgb) : vyLinear(mix(a, b, saturate(uv.y)) * 0.85);
        // The card's tooth, and a faint ring where the record inside has rubbed it.
        float r = length(sq);
        c *= 1.0 + 0.10 * (1.0 - smoothstep(0.0, 0.035, abs(r - 0.82))) * smoothstep(0.75, 0.9, r / 0.86);
        c *= 0.96 + 0.04 * vyNoise(sq * 900.0);
    }
    return c;
}

/// The platter's strobe dots (Vespertine and Studio) where they are this frame: 0 between them, 1 on one. `angle`:
/// how far the platter has turned (radians, anticlockwise); `p` in deck space, on the platter's side.
VY_FN float vdStrobeDots(float3 p, float angle, VdDeck d) {
    float2 rq = vyRot(p.xy, -angle);
    float around = atan2(rq.y, rq.x) / VY_TAU + 0.5;
    float h = (p.z - d.platZ0) / (d.platTop - d.platZ0);
    float dots = 0.0;
    for (int row = 0; row < 4; row++) {
        float count = 180.0 + float(row) * 3.0;
        float cell = fract(around * count) - 0.5;
        float2 dq = float2(cell * VY_TAU * d.platR / count, (h - 0.2 - float(row) * 0.2) * (d.platTop - d.platZ0));
        dots = max(dots, 1.0 - smoothstep(0.0035, 0.0055, length(dq)));
    }
    return dots;
}

"""#

    // MARK: The Metal passes

    static let metalPasses = #"""

/// Mirrors `VinylDeckUniforms` (VisualizerDeckRenderer.swift).
struct VdU {
    float4 cam0;     // position (record space), tan(fov / 2)
    float4 cam1;     // forward
    float4 cam2;     // right
    float4 cam3;     // up
    float4 deck0;    // model, record height, plinth height, plinth edge
    float4 deck1;    // plinth min xy, max xy
    float4 deck2;    // platter radius, bottom, top, feet
    float4 deck3;    // mat radius, thickness, pivot xy
    float4 view0;    // kept picture's width, height, its pixels per window pixel, view (0 top … 3 stylus)
    float4 view1;    // strobe lamp 0…1, sleeve shown 0/1, the arm's shadow kept in texture 10 (1) or not (0), unused
    float4 view2;    // the cover's stand 0…1, rays per kept pixel, unused, unused
};

static VdDeck vdDeckFrom(constant VdU &w) {
    VdDeck d;
    d.model = w.deck0.x; d.recordZ = w.deck0.y; d.plH = w.deck0.z; d.plE = w.deck0.w;
    d.plMin = w.deck1.xy; d.plMax = w.deck1.zw;
    d.platR = w.deck2.x; d.platZ0 = w.deck2.y; d.platTop = w.deck2.z; d.feetH = w.deck2.w;
    d.matR = w.deck3.x; d.matT = w.deck3.y; d.pivot = w.deck3.zw;
    d.stand = w.view2.x;
    return d;
}

/// The ray through a point of a picture `size` pixels big (y down).
static float3 vdRay(float2 px, float2 size, constant VdU &w) {
    return vdRayDir(px, size, w.cam1.xyz, w.cam2.xyz, w.cam3.xyz, w.cam0.w);
}

/// The kept picture: four textures a pixel (see `VdKept`).
struct VdGBuffer {
    float4 colour [[color(0)]];   // the still surfaces lit, weighted by their share; a: the key light's share
    float depth [[color(1)]];     // along the ray (record space) to the surface that stands for the pixel; -1: nothing
    float4 normal [[color(2)]];   // its normal, and in w its id plus half the floor's share (the share's 0…1)
    float4 aux [[color(3)]];      // the moving surface's visibility and openness, its share, the room's share
};

fragment VdGBuffer vz_deck_trace(VOut in [[stage_in]], constant VdU &w [[buffer(5)]]) {
    float2 size = w.view0.xy;
    VdKept k = vdKeep(in.position.xy, size, w.cam0.xyz, w.cam1.xyz, w.cam2.xyz, w.cam3.xyz, w.cam0.w,
                      int(w.view2.y + 0.5), vdDeckFrom(w));
    VdGBuffer g;
    g.colour = float4(k.colour, k.keyShare);
    g.depth = k.t;
    g.normal = float4(k.n, k.id + 0.5 * saturate(k.floorShare));
    g.aux = float4(k.movingVis, k.movingOpen, k.moving, saturate(k.room));
    return g;
}

/// A kept pixel's id and the floor's share of it, from its normal texture's w.
static float vdKeptId(float w) { return floor(w + 0.001); }
static float vdKeptFloor(float w) { return saturate((w - floor(w + 0.001)) * 2.0); }

/// Where the kept picture's ray meets the deck (record space), at a point of the window (0…1); the record's top
/// exactly. `ok`: something's there that the arm's shadow can fall on.
static float3 vdSurfacePoint(float2 uv, constant VdU &w, texture2d<float> gDepth, texture2d<float> gNormal, thread bool &ok) {
    float2 gsize = w.view0.xy;
    uint2 gp = uint2(min(uv * gsize, gsize - 1.0));
    float t = gDepth.read(gp).r;
    float id = vdKeptId(gNormal.read(gp).w);
    float3 ro = w.cam0.xyz;
    float3 rd = vdRay(uv * gsize, gsize, w);
    ok = t > 0.0 && id != VD_FLOOR;
    if (id == VD_RECORD && rd.z < -1e-5) t = -ro.z / rd.z;
    return ro + rd * t;
}

/// The key light's visibility past the tonearm on what the camera sees, kept until the arm or the camera moves.
fragment float4 vz_deck_shadow(VOut in [[stage_in]], constant VyU &v [[buffer(4)]], constant VdU &w [[buffer(5)]],
                               texture2d<float> gDepth [[texture(7)]], texture2d<float> gNormal [[texture(8)]]) {
    bool ok;
    float3 p = vdSurfacePoint(in.uv, w, gDepth, gNormal, ok);
    if (!ok) return float4(1.0);
    VyArmPose pose;
    pose.yaw = v.pose.x;
    pose.lift = v.pose.y;
    return float4(vyArmShadow(p, vyArmFrom(v), pose), 0.0, 0.0, 1.0);
}

fragment float4 vz_vinyl_deck(VOut in [[stage_in]], constant U &u [[buffer(0)]], constant float *fine [[buffer(3)]],
                              constant VyU &v [[buffer(4)]], constant VdU &w [[buffer(5)]],
                              texture2d<float> overlay [[texture(0)]], texture2d<float> art [[texture(2)]],
                              texture2d<float> gColour [[texture(6)]], texture2d<float> gDepth [[texture(7)]],
                              texture2d<float> gNormal [[texture(8)]], texture2d<float> armShadow [[texture(10)]],
                              texture2d<float> gAux [[texture(11)]]) {
    float2 size = u.a.xy;
    float2 px = in.uv * size;
    float3 ro = w.cam0.xyz;
    float3 rd = vdRay(px, size, w);
    float pix = 2.0 * w.cam0.w / size.y;
    float2 uv = in.uv;
    float2 gsize = w.view0.xy;
    // The kept picture, smoothly between its pixels when it's coarser than the window (its still surfaces and the
    // shares are weighted, so they blend as a finer picture would).
    float4 g0 = gColour.sample(linearClamp, uv);
    float4 ax = gAux.sample(linearClamp, uv);
    // The pixel that stands for this point: the nearest, or of the four round it the one most covered by what's lit
    // each frame, if any is.
    float2 gpos = uv * gsize - 0.5;
    uint2 nearest = uint2(clamp(floor(uv * gsize), float2(0.0), gsize - 1.0));
    uint2 gp = nearest;
    if (ax.z > 0.002) {
        float best = -1.0;
        for (int j = 0; j < 4; j++) {
            uint2 c = uint2(clamp(floor(gpos) + float2(float(j & 1), float(j >> 1)), float2(0.0), gsize - 1.0));
            float m = gAux.read(c).z;
            if (m > best) { best = m; gp = c; }
        }
    }
    float t = gDepth.read(gp).r;
    float4 g2 = gNormal.read(gp);
    float id = vdKeptId(g2.w);
    float floorShare = vdKeptFloor(gNormal.read(nearest).w);
    float3 n = g2.xyz;
    VdDeck d = vdDeckFrom(w);
    VyRecord rec = vyRecordFrom(v);
    VyArm arm = vyArmFrom(v);
    VyArmPose pose;
    pose.yaw = v.pose.x;
    pose.lift = v.pose.y;
    bool showArm = v.pose.z > 0.5;
    bool keptShadow = w.view1.z > 0.5;
    int model = int(d.model + 0.5);
    float signal = u.e.w, pulse = u.b.w;
    float ring = u.k.x;                                      // the ring of light: on 1, off 0

    // The room behind: the theme's darkest colour, faintly.
    float3 room = mix(float3(0.006, 0.006, 0.007), vyLinear(u.stops[0].rgb) * 0.5, 0.5)
                * (1.15 - 0.6 * length(uv - float2(0.35, 0.3)));
    // What stands still, under the arm's shadow, and the room where it shows.
    float3 still = g0.rgb;
    if (t > 0.0) {
        float3 p = ro + rd * t;                              // record space
        float3 dp = p + float3(0.0, 0.0, d.recordZ);         // deck space
        if (showArm && g0.a > 0.0) {
            float vis = keptShadow ? armShadow.sample(linearClamp, uv).r : vyArmShadow(p, arm, pose);
            still *= 1.0 - g0.a * (1.0 - vis);
        }
        if (id == VD_PLATTER && model <= 1 && abs(n.z) < 0.5) {
            float dots = vdStrobeDots(dp, rec.angle, d);
            still = mix(still, still * 0.25, dots * 0.7);
            if (model == 1) {
                float near = exp(-pow(length(dp.xy - VD_STROBE_AT) / 0.45, 2.0));
                still += dots * near * float3(1.0, 0.36, 0.07) * 1.6 * w.view1.x;
            }
        }
    }
    float3 col = still + room * ax.w;

    // What's lit each frame, over its share of the pixel.
    if (ax.z > 0.0 && t > 0.0) {
        float3 p = ro + rd * t;
        float3 dp = p + float3(0.0, 0.0, d.recordZ);
        float vis = ax.x, open = ax.y;
        float3 moving = float3(0.0);
        if (id == VD_RECORD) {
            // Its top, exactly where the ray meets it (the kept picture may be coarser than the window).
            float tp = rd.z < -1e-5 ? -ro.z / rd.z : t;
            float3 q = ro + rd * tp;
            float armVis = !showArm ? 1.0 : keptShadow ? armShadow.sample(linearClamp, uv).r : vyArmShadow(q, arm, pose);
            float aa = pix * tp / max(-rd.z, 0.2);
            VySurface s = vyRecordSurface(q.xy, aa, -rd, rec, vis * armVis, art);
            moving = s.colour * (0.3 + 0.7 * open);
        } else if (id == VD_LED) {
            // Unlit with the ring switched off: a frosted diffuser in its groove.
            float level = vyCircular(fine, int(u.d.y), atan2(dp.x, dp.y)) * signal;
            moving = mix(vyShade(n, -rd, float3(0.05), float3(0.04), 0.35, vis) * (0.3 + 0.7 * open),
                         vyLinear(ramp(u, 0.45 + 0.55 * level)) * (0.12 + 2.2 * level), ring);
        } else if (id == VD_STROBE_LAMP) {
            float3 shell = vyShade(n, -rd, float3(0.05, 0.02, 0.01), float3(0.04), 0.2, vis);
            moving = shell + float3(1.0, 0.36, 0.07) * 1.6 * w.view1.x;
        } else if (id == VD_SLEEVE) {
            // The sleeve on its stand: its face where the ray meets it exactly, the cover on it.
            VdStand st = vdStandFrame(d);
            float3 lift = float3(0.0, 0.0, d.recordZ);
            float facing = dot(n, st.face);
            float3 plane = st.centre + st.face * (facing > 0.0 ? VD_SLEEVE_T : -VD_SLEEVE_T);
            float denom = dot(rd, st.face);
            float3 hit = dp;
            if (abs(facing) > 0.8 && abs(denom) > 1e-4) hit = ro + lift + rd * (dot(plane - ro - lift, st.face) / denom);
            float2 sq = float2(dot(hit - st.centre, st.across), dot(hit - st.centre, st.up));
            float front = facing > 0.8 ? 1.0 : 0.0;
            float3 c = vdSleeveCard(sq, front, rec.hasArt, u.stops[1].rgb, u.stops[2].rgb, art);
            float3 sn = abs(facing) > 0.8 ? st.face * sign(facing) : n;
            // (Lit as a product shot would be: the softbox's spill on its face, which the key light only grazes.)
            moving = (vyShade(sn, -rd, c, float3(0.045), front > 0.5 ? 0.38 : 0.6, vis) + c * 0.32) * (0.3 + 0.7 * open);
        }
        col += moving * ax.z;
    }
    if (t > 0.0 && model == 0 && ring > 0.0) {
        // The ring of light on what's near it.
        float3 dp = ro + rd * t + float3(0.0, 0.0, d.recordZ);
        float dr = length(float2(length(dp.xy) - VD_LED_R, dp.z + 0.008));
        float level = vyCircular(fine, int(u.d.y), atan2(dp.x, dp.y)) * signal;
        col += vyLinear(ramp(u, 0.45 + 0.55 * level)) * (0.02 + 0.9 * level)
             * (exp(-dr / 0.045) * 0.5 + exp(-dr / 0.012) * 0.6) * (0.7 + 0.6 * pulse) * ring * (1.0 - ax.w);
    }

    // From above, the album's sleeve: on the table beside the deck, or laid over it.
    float sleeveOpacity = u.h.z * w.view1.y, sleeveFront = u.h.y;
    if (sleeveOpacity > 0.001 && rd.z < -1e-4) {
        float2 q = (ro + rd * (-ro.z / rd.z)).xy;
        VySleeve sl = vySleeve(q, pix * 30.0 * 1.5, u.h.x, u.h.w, rec.hasArt > 0.5, u, art);
        float behind = sleeveOpacity * (1.0 - sleeveFront) * floorShare;
        float front = sleeveOpacity * sleeveFront;
        float a = behind + front;
        if (a > 0.0) {
            col *= 1.0 - sl.shadow * a;
            col = mix(col, sl.colour, sl.coverage * a);
        }
    }

    // The tonearm, where the deck isn't nearer.
    if (showArm) {
        float tDeck = id == VD_RECORD && rd.z < -1e-5 ? -ro.z / rd.z : t;
        float4 b = vyArmBounds(arm, pose);
        float top = (arm.height + 30.0) * VY_MM, bottom = -arm.base * VY_MM;
        float2 span = vdBox(ro, rd, float3(b.xy - b.zw, bottom), float3(b.xy + b.zw, top));
        if (span.x < span.y && (tDeck < 0.0 || span.x < tDeck)) {
            float3 entry = ro + rd * max(span.x - 0.002, 0.0);
            float tEntry = max(span.x - 0.002, 0.0);
            VyArmSample a = vyArmRay(entry, rd, pix * (tEntry + 0.1), arm, pose);
            float ta = dot(a.point - ro, rd);
            if (a.coverage > 0.0 && (tDeck < 0.0 || ta < tDeck)) col = mix(col, a.colour, a.coverage);
        }
    }

    col += vyLinear(u.stops[2].rgb) * pulse * 0.010 * signal * ring;
    col *= 1.0 - 0.30 * pow(length(uv - 0.5) * 1.25, 2.5);
    float3 display = vyToneMap(col * 1.15);
    float4 ov = overlay.sample(linearClamp, in.uv);
    return float4(display * (1.0 - ov.a) + ov.rgb + (vyHash(px) - 0.5) / 255.0, 1.0);
}

"""#
}
