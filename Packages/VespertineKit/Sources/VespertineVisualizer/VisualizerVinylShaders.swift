//
// Vespertine: the Vinyl style's record, label, spindle and tonearm, lit as a photograph would be: grooves that catch
// a softbox the way real ones do (light runs along a groove and scatters across it), a tonearm modelled in 3D and
// marched as a distance field, soft shadows, and a filmic tone curve.
//
// `core` is written in the subset of the Metal Shading Language that also reads as GLSL ES 3.0 behind a few macros
// (see `metalPrelude`, and scripts/vinyl-preview for the browser preview that uses it): no address spaces, no
// references, floats written with a point, structs filled field by field. Everything in it is a function of the
// record's own space (record units, the record's radius 0.86, y up, z up off the record's top surface, the spindle at
// 0), so a camera can call it from any view: top-down passes a vertical ray, an angled view a slanted one.
// SPDX-License-Identifier: GPL-3.0-or-later
//

enum VisualizerVinylShaders {
    /// Metal's half of the shared dialect.
    static let metalPrelude = #"""

#define VY_FN static inline
#define VY_ART_PARAM , texture2d<float> art
#define VY_ART_ARG , art
#define VY_ART(uv) art.sample(linearClamp, uv)

"""#

    static var source: String { metalPrelude + core + metalStyle }

    // MARK: The shared core

    static let core = #"""
// ---- Units, noise, small helpers ------------------------------------------------------------------------------------

#define VY_PI 3.14159265
#define VY_TAU 6.2831853
#define VY_MM 0.0057333333          // record units per millimetre: a 12-inch LP's radius (150 mm) is 0.86

VY_FN float vyHash(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

VY_FN float vyHash1(float x) { return fract(sin(x * 91.3458) * 47453.5453); }

VY_FN float vyNoise1(float x) {
    float i = floor(x), f = fract(x);
    return mix(vyHash1(i), vyHash1(i + 1.0), f * f * (3.0 - 2.0 * f));
}

VY_FN float vyNoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    float2 w = f * f * (3.0 - 2.0 * f);
    return mix(mix(vyHash(i), vyHash(i + float2(1.0, 0.0)), w.x),
               mix(vyHash(i + float2(0.0, 1.0)), vyHash(i + float2(1.0, 1.0)), w.x), w.y);
}

VY_FN float2 vyRot(float2 p, float a) {
    float c = cos(a), s = sin(a);
    return float2(c * p.x - s * p.y, s * p.x + c * p.y);
}

/// Whether `d` is outside a box of half-size `half` about the origin.
VY_FN bool vyOutside(float2 d, float2 halfSize) { return abs(d.x) > halfSize.x || abs(d.y) > halfSize.y; }

VY_FN float vyGauss(float x, float s) { return exp(-0.5 * x * x / (s * s)) / (s * 2.5066283); }

VY_FN float3 vyLinear(float3 c) { return pow(max(c, float3(0.0)), float3(2.2)); }

/// A filmic curve (an ACES fit) and the display's encoding.
VY_FN float3 vyToneMap(float3 c) {
    c = max(c, float3(0.0));
    c = (c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14);
    return pow(saturate(c), float3(1.0 / 2.2));
}

// ---- The studio ------------------------------------------------------------------------------------------------------
// A dark room, a large warm softbox high on the upper left (the key) and a smaller cool one low on the right (the
// fill). Reflections see their panels; diffuse and the grooves see them as lights with a size.

struct VyLight {
    float3 dir;      // toward the light
    float3 colour;   // its irradiance on a surface facing it
    float2 size;     // the panel's angular half-size (radians): along the horizon, and up
};

VY_FN VyLight vyLight(int i) {
    VyLight l;
    if (i == 0) {
        l.dir = normalize(float3(-0.62, 0.55, 0.78));
        l.colour = float3(1.00, 0.93, 0.84) * 2.6;
        l.size = float2(0.30, 0.20);
    } else {
        l.dir = normalize(float3(0.80, -0.30, 0.52));
        l.colour = float3(0.62, 0.74, 1.00) * 0.55;
        l.size = float2(0.16, 0.10);
    }
    return l;
}
#define VY_LIGHTS 2

/// What a mirror sees in direction `R`, blurred by `rough` (radians).
VY_FN float3 vyEnv(float3 R, float rough) {
    float up = saturate(R.z);
    float3 c = mix(float3(0.030, 0.027, 0.025), float3(0.010, 0.010, 0.012), up);
    c += float3(0.020, 0.018, 0.016) * (1.0 - smoothstep(0.0, 0.35, abs(R.z)));   // the room's walls, faintly lit
    for (int i = 0; i < VY_LIGHTS; i++) {
        VyLight l = vyLight(i);
        float3 side = normalize(cross(l.dir, float3(0.0, 0.0, 1.0)));
        float3 lift = cross(side, l.dir);
        float facing = dot(R, l.dir);
        if (facing <= 0.0) continue;
        float2 a = float2(dot(R, side), dot(R, lift)) / facing;            // angular offset from the panel's middle
        float w = rough + 0.015;
        float2 inside = (float2(1.0) - smoothstep(l.size - w, l.size + w, abs(a)));
        // The panel's light spread over a blurred area keeps its total.
        float spread = (l.size.x * l.size.y) / ((l.size.x + rough) * (l.size.y + rough));
        // A panel is a touch brighter in its middle than at its edges, as a real diffuser is.
        float hot = 0.85 + 0.15 * (1.0 - dot(a / l.size, a / l.size) * 0.5);
        c += l.colour * 1.6 * inside.x * inside.y * spread * hot;
    }
    return c;
}

/// Lights an ordinary (isotropic) surface: a little diffuse, a GGX highlight widened by each light's size, and
/// what it reflects. `vis` is the key light's visibility (its shadows).
VY_FN float3 vyShade(float3 n, float3 V, float3 albedo, float3 F0, float rough, float vis) {
    float3 col = float3(0.0);
    float NV = max(dot(n, V), 0.02);
    for (int i = 0; i < VY_LIGHTS; i++) {
        VyLight l = vyLight(i);
        float shadow = i == 0 ? vis : 1.0;
        float NL = max(dot(n, l.dir), 0.0);
        float3 H = normalize(l.dir + V);
        float a = rough * rough;
        float a2 = saturate(a + 0.5 * (l.size.x + l.size.y) * 0.5);
        float NH = max(dot(n, H), 0.0);
        float dd = NH * NH * (a2 * a2 - 1.0) + 1.0;
        float D = a2 * a2 / (VY_PI * dd * dd);
        float3 F = F0 + (float3(1.0) - F0) * pow(1.0 - max(dot(V, H), 0.0), 5.0);
        float k = a2 * 0.5;
        float G = 1.0 / ((NL * (1.0 - k) + k) * (NV * (1.0 - k) + k));
        col += (albedo / VY_PI + F * D * G * 0.25) * l.colour * NL * shadow;
    }
    float3 R = reflect(-V, n);
    float3 Fe = F0 + (float3(1.0) - F0) * pow(1.0 - NV, 5.0) * (1.0 - rough);
    col += vyEnv(R, rough * 0.8) * Fe * (1.0 - 0.5 * rough);
    col += albedo * float3(0.040, 0.038, 0.036);            // the room's soft light
    return col;
}

// ---- The record ------------------------------------------------------------------------------------------------------

/// The record on the platter: where its grooves are and what's cut in them.
struct VyRecord {
    float angle;          // how far it has turned (radians, clockwise from above, as a platter turns)
    float outer;          // where the music starts (record units)
    float inner;          // where the music ends: the lead-out follows
    float seed;           // per album: dust, scratches, the music's texture
    float4 gaps[8];       // where one song ends and the next starts (up to 32; 0 is none)
    float gapCount;
    float wear;           // 0 (new) to 1 (well played): dust and hairlines
    float eccentric;      // how far the spiral's centre is off the spindle's (record units)
    float warp;           // how far the record rises and falls as it turns (record units)
    float hasArt;
    float3 tint;          // the vinyl's colour (linear): near black for black vinyl
};

#define VY_RECORD_R (150.0 * VY_MM)
#define VY_LABEL_R (50.0 * VY_MM)
#define VY_SPINDLE_R (3.6 * VY_MM)

VY_FN float vyGap(VyRecord rec, int i) {
    float4 g = rec.gaps[i / 4];
    int j = i - (i / 4) * 4;
    return j == 0 ? g.x : j == 1 ? g.y : j == 2 ? g.z : g.w;
}

/// One light off grooves running along `T`, scattered across them (`B`, outward) by their walls' slopes: a mirror
/// along the groove, so the light lies along a radius of the record, through its centre, as it does on a real one.
/// `land`: the share that's flat between grooves; `wall`/`wallSpread`: the walls' slope and how much the music
/// varies it; `tilt`: the surface's own tilt across the groove (the record's warp).
VY_FN float vyGrooveSpec(float3 L, float2 size, float3 V, float3 T, float3 B, float land, float wall,
                         float wallSpread, float tilt) {
    float3 H = normalize(L + V);
    float ht = dot(H, T);
    float phi = atan2(dot(H, B), H.z) - tilt;
    float s = 0.5 * (size.x + size.y);
    float sT = 0.010 + 0.40 * s;                     // along the groove: only the light's size spreads it
    float sL = 0.025 + 0.55 * s;
    float sW = wallSpread + 0.45 * s;
    float p = land * vyGauss(phi, sL)
            + (1.0 - land) * 0.5 * (vyGauss(phi - wall, sW) + vyGauss(phi + wall, sW))
            + (1.0 - land) * 0.04;                   // the groove's rounded bottom and the stylus's polish: a little of everything
    float F = 0.04 + 0.96 * pow(1.0 - saturate(dot(V, H)), 5.0);
    return F * vyGauss(ht, sT) * p / (4.0 * max(V.z, 0.25)) * 7.0;
}

/// The music cut at radius `r` (mm), in the song `song` of the side: how much of the surface is the flat land
/// between grooves, and how widely the walls slope (louder passages: closer, more swinging grooves).
VY_FN float2 vyMusic(VyRecord rec, float rmm, float song, float footprint) {
    float base = 0.35 + 0.45 * vyHash1(song * 7.31 + rec.seed);              // the song's loudness
    float slow = vyNoise1(rmm * 0.55 + song * 17.0 + rec.seed * 3.0);       // passages, a millimetre or two wide
    float mid = vyNoise1(rmm * 3.1 + song * 5.0);                            // phrases
    float fine = vyNoise1(rmm * 11.0 + rec.seed);                            // the grooves themselves
    float fineVis = saturate(1.0 - footprint * 6.0);                         // too fine for the pixels: their average
    float loud = saturate(base * 0.75 + 0.30 * (slow - 0.5) + 0.12 * (mid - 0.5) * saturate(1.0 - footprint * 1.5)
                          + 0.10 * (fine - 0.5) * fineVis);
    return float2(mix(0.62, 0.10, loud), mix(0.10, 0.36, loud));
}

/// A wide-pitched spiral (lead-in, the bands between songs, lead-out): a single groove every `pitch` mm, drawn as a
/// fine line when the pixels can show it and as its share of the surface when not.
VY_FN float vySpiral(float rmm, float turn, float pitch, float footprint) {
    float x = (rmm + pitch * turn) / pitch;
    float w = 0.12 / pitch;                                           // the groove is about 0.12 mm wide
    float d = abs(fract(x) - 0.5) * 2.0;                              // 1 on the groove
    float aa = footprint / pitch * 2.0;
    return mix(smoothstep(1.0 - w - aa, 1.0 - w * 0.3 + aa, d), w, saturate(aa * 1.5 - 0.5));
}

struct VySurface {
    float3 colour;    // linear, lit
    float coverage;
};

/// The record's top, lit: grooves, the smooth bands, the edge, the dead wax and the label (with the album cover),
/// and the spindle through it. `q`: the point (record units, from the spindle); `aa`: a pixel's size there;
/// `V`: toward the eye; `vis`: the key light's visibility there (the tonearm's shadow).
VY_FN VySurface vyRecordSurface(float2 q, float aa, float3 V, VyRecord rec, float vis VY_ART_PARAM) {
    VySurface s;
    s.colour = float3(0.0);
    float r = length(q);
    s.coverage = 1.0 - smoothstep(VY_RECORD_R - aa, VY_RECORD_R + aa, r);
    if (s.coverage <= 0.0) return s;
    float2 rq = vyRot(q, rec.angle);                          // the record's own frame (it turns clockwise)
    float rmm = r / VY_MM;
    float footprint = aa / VY_MM;                             // mm per pixel, about
    float turn = atan2(rq.y, rq.x) / VY_TAU;                  // 0…1 around, turning with the record
    // The spiral is cut about a centre a hair off the spindle's: its rings sway as the record turns.
    float2 gq = rq - float2(rec.eccentric, 0.0);
    float gmm = length(gq) / VY_MM;
    float3 Tdir = normalize(float3(-q.y, q.x, 0.0) + float3(1e-6, 0.0, 0.0));
    float3 Bdir = float3(q / max(r, 1e-5), 0.0);
    // The record's warp: a slow rise and fall twice a turn, so the light's streaks breathe as it spins.
    float tilt = rec.warp * (r / VY_RECORD_R) * sin(2.0 * VY_TAU * turn + rec.seed) * 40.0;

    float outerMM = rec.outer / VY_MM, innerMM = rec.inner / VY_MM;
    float labelMM = VY_LABEL_R / VY_MM;
    // Zones, outside in: the rolled edge, the smooth lip, the lead-in, the music (with bands between songs), the
    // lead-out, the locked groove, the dead wax, the label.
    float land = 1.0, wall = 0.785, spread = 0.12, gloss = 0.03;
    float lines = 0.0;
    float song = 0.0;
    float bump = 0.0;          // a slope across the surface (radians, outward up), where it steps or rolls
    if (rmm > 148.6) {
        float e = saturate((rmm - 148.6) / 1.4);
        bump = -asin(saturate(e * 0.98)) * 1.1;                // the edge rolls over
        gloss = 0.05;
    } else if (rmm > outerMM + 1.6) {
        bump = -0.18 * (1.0 - smoothstep(0.0, 0.5, abs(rmm - (outerMM + 1.9))));   // the lip's shoulder
    } else if (rmm > outerMM) {
        lines = vySpiral(gmm, turn, 0.9, footprint);           // the lead-in
        land = 0.92;
    } else if (rmm > innerMM) {
        // Music, and the bands between songs.
        land = 0.0;
        float band = 0.0;
        song = 0.0;
        for (int i = 0; i < 32; i++) {
            if (float(i) >= rec.gapCount) break;
            float g = vyGap(rec, i) / VY_MM;
            if (rmm < g) song += 1.0;
            band = max(band, 1.0 - smoothstep(0.45, 0.65, abs(gmm - g)));
        }
        float2 m = vyMusic(rec, gmm, song, footprint);
        land = mix(m.x, 0.92, band);
        spread = mix(m.y, 0.10, band);
        lines = band * vySpiral(gmm, turn, 0.55, footprint);
        // At the music's edges the cutter starts and stops: a soft ramp, not a line.
        land = mix(land, 0.92, 1.0 - smoothstep(0.0, 0.4, min(outerMM - rmm, rmm - innerMM)));
    } else if (rmm > 54.2) {
        lines = vySpiral(gmm, turn, 4.0, footprint);           // the lead-out: a few wide turns
        land = 0.95;
    } else if (rmm > 52.6) {
        lines = 1.0 - smoothstep(0.05, 0.12 + footprint, abs(gmm - 53.4));   // the locked groove
        land = 0.97;
    } else if (rmm > labelMM) {
        bump = 0.22 * (1.0 - smoothstep(0.0, 0.35, abs(rmm - 51.6)));        // the label area's raised step
        land = 1.0;
    }
    land = mix(land, 0.25, lines);
    spread = mix(spread, 0.30, lines);

    float3 vinyl = rec.tint;
    float3 col = vinyl * 0.02;
    if (rmm > labelMM) {
        for (int i = 0; i < VY_LIGHTS; i++) {
            VyLight l = vyLight(i);
            float shadow = i == 0 ? vis : 1.0;
            float spec = vyGrooveSpec(l.dir, l.size, V, Tdir, Bdir, land, wall, spread, tilt + bump);
            float diffuse = max(l.dir.z, 0.0) / VY_PI;
            col += l.colour * shadow * (spec + vinyl * diffuse);
        }
        // What the flat land mirrors: the dark room overhead, and a panel where the angles meet.
        float3 n = normalize(float3(Bdir.xy * sin(tilt + bump), cos(tilt + bump)));
        float3 R = reflect(-V, n);
        float NV = max(dot(n, V), 0.05);
        float F = 0.045 + 0.955 * pow(1.0 - NV, 5.0);
        col += vyEnv(R, gloss + (1.0 - land) * 0.25) * F * (0.35 + 0.65 * land);
        col += vinyl * float3(0.03);

        // Dust (a speck or two in each square of a few mm, turning with the record), and hairline scratches that show
        // only where they catch the light.
        float cell = 2.6 * VY_MM;
        float2 dc = floor(rq / cell);
        float h = vyHash(dc + rec.seed);
        if (h > 1.0 - 0.025 * (0.3 + rec.wear)) {
            float2 at = (dc + float2(vyHash(dc + 3.1), vyHash(dc + 7.7))) * cell;
            float size = (0.05 + 0.10 * vyHash(dc + 1.3)) * VY_MM;
            float rad = max(size, aa * 0.7);
            float d = length(rq - at);
            float speck = exp(-d * d / (rad * rad)) * (size * size) / (rad * rad);
            col += speck * (float3(0.55, 0.53, 0.50) * 0.35 + 0.10 * vyLight(0).colour * vis);
        }
        for (int k = 0; k < 4; k++) {
            float fk = float(k);
            if (fk >= 1.0 + 3.0 * rec.wear) break;
            float2 c = float2(vyHash1(rec.seed + fk * 3.7) - 0.5, vyHash1(rec.seed + fk * 5.3) - 0.5) * 1.2;
            float rr = length(c) + 0.25 + 0.3 * vyHash1(fk + rec.seed * 1.7);
            float2 dv = rq - c;
            float d = abs(length(dv) - rr);
            if (d > aa * 3.0) continue;
            float along = atan2(dv.y, dv.x) - atan2(-c.y, -c.x);
            float arc = 1.0 - smoothstep(0.08, 0.16, abs(sin(along * 0.5)));
            if (arc <= 0.0) continue;
            float line = (1.0 - smoothstep(0.0, aa * 1.2, d)) * arc;
            float3 st = normalize(float3(vyRot(float2(-dv.y, dv.x) / max(length(dv), 1e-5), -rec.angle), 0.0));
            float3 sb = normalize(float3(vyRot(dv / max(length(dv), 1e-5), -rec.angle), 0.0));
            float glint = vyGrooveSpec(vyLight(0).dir, vyLight(0).size * 0.4, V, st, sb, 0.0, 0.6, 0.35, 0.0);
            col += line * glint * vyLight(0).colour * vis * 1.2 * (0.3 + 0.7 * rec.wear);
        }
    }

    // The label: printed paper, the album's cover on it, a satin sheen, the stamper's ring pressed into it.
    if (r < VY_LABEL_R + aa) {
        float lc = 1.0 - smoothstep(VY_LABEL_R - aa, VY_LABEL_R + aa, r);
        float3 paper;
        if (rec.hasArt > 0.5) {
            float2 auv = float2(rq.x, -rq.y) / (2.0 * VY_LABEL_R) + 0.5;
            paper = vyLinear(VY_ART(auv).rgb);
        } else {
            float2 lq = rq / VY_LABEL_R;
            paper = mix(float3(0.42, 0.06, 0.05), float3(0.55, 0.09, 0.06), saturate(0.5 + 0.5 * lq.y));
            paper *= 1.0 - 0.25 * (1.0 - smoothstep(0.004, 0.012, abs(length(lq) - 0.86)));
        }
        float fibre = vyNoise(rq / VY_MM * 3.0) * 0.5 + vyNoise(rq / VY_MM * 11.0) * 0.5;
        paper *= 0.93 + 0.07 * fibre;
        float lmm = rmm;
        float ring = 1.0 - smoothstep(0.0, 0.35, abs(lmm - 34.0));        // the stamper's ring
        float edge = 1.0 - smoothstep(0.0, 0.6, labelMM - lmm);           // the paper's edge, pressed down
        float slope = 0.10 * ring - 0.20 * edge;
        float3 n = normalize(float3(Bdir.xy * sin(slope) + (float2(vyNoise(rq / VY_MM * 6.0), vyNoise(rq / VY_MM * 6.0 + 9.0)) - 0.5) * 0.03,
                                    1.0));
        float3 lab = vyShade(n, V, paper, float3(0.035), 0.42, vis);
        col = mix(col, lab, lc);
    }

    // The spindle hole's shadow ring, and the spindle: polished steel, domed on top.
    float hole = 1.0 - smoothstep(VY_SPINDLE_R, VY_SPINDLE_R + 0.25 * VY_MM + aa, r);
    col *= 1.0 - 0.8 * hole;
    if (r < VY_SPINDLE_R + aa) {
        float sc = 1.0 - smoothstep(VY_SPINDLE_R - aa, VY_SPINDLE_R + aa, r);
        float x = saturate(r / VY_SPINDLE_R);
        float3 n = normalize(float3(q / max(r, 1e-6) * x * 1.2, sqrt(max(1.0 - x * x, 0.0)) + 0.2));
        float3 steel = vyShade(n, V, float3(0.0), float3(0.62, 0.62, 0.64), 0.12, 1.0);
        col = mix(col, steel, sc);
    }
    // The spindle's own shadow on the label (it stands 14 mm up).
    float2 sh = q - vyLight(0).dir.xy / vyLight(0).dir.z * (7.0 * VY_MM);
    float sd = length(sh) - VY_SPINDLE_R;
    float sv = smoothstep(-1.5 * VY_MM, 4.0 * VY_MM, sd);
    if (r > VY_SPINDLE_R) col *= mix(0.55, 1.0, sv);
    s.colour = col;
    return s;
}

// ---- The tonearm -----------------------------------------------------------------------------------------------------
// Modelled in millimetres, about its pivot; drawn in the record's space. A model of turntable fills `VyArm`; the
// motion (where it points, how high it's lifted) is `VyArmPose`, from TonearmKinematics in Swift.

struct VyArm {
    float2 pivot;         // the pivot's place (record units, from the spindle)
    float length;         // effective length: pivot to stylus (mm)
    float offset;         // the headshell's offset angle (radians; clockwise from above: toward the spindle, for an arm on the right)
    float height;         // the bearing's height above the record's top (mm)
    float base;           // how far below the record's top the plinth is (mm)
    float style;          // 0 straight, 1 S-shaped, 2 J-shaped
    float finish;         // 0 polished aluminium, 1 satin black, 2 champagne gold
    float3 cartridge;     // the cartridge body's colour (linear)
    float restYaw;        // where its rest holds it (radians)
    float weight;         // the counterweight: 0 a knurled drum, 1 a DJ deck's black drum, 2 a unipivot's ball
    float head;           // the headshell: 0 standard, 1 wide (a console's), 2 integrated (no collar)
};

struct VyArmPose {
    float yaw;            // the pivot-to-stylus line's direction (radians, anticlockwise from +x)
    float lift;           // the stylus's height above the record (mm)
};

struct VyHit {
    float d;
    float id;             // 0 tube, 1 headshell, 2 cartridge, 3 stylus, 4 counterweight, 5 bearing and base, 6 rest, 7 trim
};

VY_FN float vyBox(float3 p, float3 b, float rad) {
    float3 q = abs(p) - b + rad;
    return length(max(q, float3(0.0))) + min(max(q.x, max(q.y, q.z)), 0.0) - rad;
}

VY_FN float vyCapsule(float3 p, float3 a, float3 b, float rad) {
    float3 pa = p - a, ba = b - a;
    float h = saturate(dot(pa, ba) / dot(ba, ba));
    return length(pa - ba * h) - rad;
}

/// A cylinder along z, centred at the origin.
VY_FN float vyCylZ(float3 p, float rad, float halfH, float round) {
    float2 d = float2(length(p.xy), abs(p.z)) - float2(rad - round, halfH - round);
    return min(max(d.x, d.y), 0.0) + length(max(d, float2(0.0))) - round;
}

/// The distance to a quadratic Bézier in the plane (Inigo Quilez's closed form).
VY_FN float vyBezier(float2 pos, float2 A, float2 B, float2 C) {
    float2 a = B - A;
    float2 b = A - 2.0 * B + C;
    float2 c = a * 2.0;
    float2 d = A - pos;
    float kk = 1.0 / max(dot(b, b), 1e-6);
    float kx = kk * dot(a, b);
    float ky = kk * (2.0 * dot(a, a) + dot(d, b)) / 3.0;
    float kz = kk * dot(d, a);
    float res;
    float p = ky - kx * kx;
    float p3 = p * p * p;
    float q = kx * (2.0 * kx * kx - 3.0 * ky) + kz;
    float h = q * q + 4.0 * p3;
    if (h >= 0.0) {
        h = sqrt(h);
        float2 x = (float2(h, -h) - q) / 2.0;
        float2 uv = sign(x) * pow(abs(x), float2(1.0 / 3.0));
        float t = saturate(uv.x + uv.y - kx);
        float2 e = d + (c + b * t) * t;
        res = dot(e, e);
    } else {
        float z = sqrt(-p);
        float v = acos(clamp(q / (p * z * 2.0), -1.0, 1.0)) / 3.0;
        float m = cos(v);
        float n = sin(v) * 1.732050808;
        float2 t = saturate(float2(m + m, -n - m) * z - kx);
        float2 e1 = d + (c + b * t.x) * t.x;
        float2 e2 = d + (c + b * t.y) * t.y;
        res = min(dot(e1, e1), dot(e2, e2));
    }
    return sqrt(res);
}

/// Where the headshell meets the tube (arm frame, mm), and the headshell's direction.
VY_FN float4 vyHeadshell(VyArm arm) {
    float2 dh = float2(cos(arm.offset), -sin(arm.offset));
    float2 joint = float2(arm.length, 0.0) - dh * 44.0;
    return float4(joint, dh);
}

/// A point of the record's space into the arm's own frame (mm): origin at the bearing, x toward the stylus, z up,
/// turned with the arm, and lifted with it as far as `pitchOn` says (0 for the bearing's yoke, which only turns).
VY_FN float3 vyArmFrame(float3 p, VyArm arm, VyArmPose pose, float pitchOn) {
    float3 a = float3((p.xy - arm.pivot) / VY_MM, p.z / VY_MM - arm.height);
    a.xy = vyRot(a.xy, -pose.yaw);
    float pitch = asin(clamp(pose.lift / arm.length, -0.3, 0.3)) * pitchOn;
    float c = cos(pitch), s = sin(pitch);
    return float3(a.x * c + a.z * s, a.y, -a.x * s + a.z * c);
}

/// A cheap hull round the whole arm (record units): never more than the true distance, so far from the arm the
/// field answers from it alone.
VY_FN float vyArmHull(float3 p, VyArm arm, VyArmPose pose) {
    float3 w = float3((p.xy - arm.pivot) / VY_MM, p.z / VY_MM);
    float2 dir = float2(cos(pose.yaw), sin(pose.yaw));
    float3 back = float3(-dir * 82.0, arm.height);
    float3 tip = float3(dir * (arm.length + 6.0), 10.0 + pose.lift);
    float d = vyCapsule(w, back, tip, 34.0);
    d = min(d, vyCapsule(w, float3(0.0, 0.0, -arm.base), float3(0.0, 0.0, arm.height), 31.0));
    float2 restAt = float2(cos(arm.restYaw), sin(arm.restYaw)) * arm.length * 0.62;
    d = min(d, vyCapsule(w, float3(restAt, -arm.base), float3(restAt, arm.height), 13.0));
    float2 restDir = float2(cos(arm.restYaw), sin(arm.restYaw));
    float2 leverAt = restAt + vyRot(float2(-8.0, 21.0), arm.restYaw);
    d = min(d, vyCapsule(w, float3(leverAt, -arm.base), float3(leverAt + restDir * 18.0, arm.height), 14.0));
    return d * VY_MM;
}

/// The tonearm's distance field (record units), and which part is nearest. Further than `far` from the arm's hull,
/// the hull's distance stands in for it.
VY_FN VyHit vyArmSDFFar(float3 p, VyArm arm, VyArmPose pose, float far) {
    float hull = vyArmHull(p, arm, pose);
    if (hull > far) {
        VyHit far;
        far.d = hull;
        far.id = 0.0;
        return far;
    }
    float3 a = vyArmFrame(p, arm, pose, 1.0);     // the moving arm
    float3 y = vyArmFrame(p, arm, pose, 0.0);     // turned, not lifted: the bearing's yoke
    float3 w = float3((p.xy - arm.pivot) / VY_MM, p.z / VY_MM - arm.height);    // fixed: base and rest
    float4 hs = vyHeadshell(arm);
    float2 J = hs.xy, dh = hs.zw;
    float2 dirJ = normalize(J);
    VyHit h;

    // The tube: straight to the headshell; S-shaped (two curves); or J-shaped (straight, curving at the end).
    float tubeR = 4.1;
    float d2;
    if (arm.style < 0.5) {
        float2 pa = a.xy, ba = J;
        float t = saturate(dot(pa, ba) / dot(ba, ba));
        d2 = length(pa - ba * t);
    } else if (arm.style < 1.5) {
        float L = length(J);
        float2 c1 = vyRot(dirJ, 0.42) * L * 0.36;
        float2 c2 = J - dh * L * 0.36;
        float2 m = (c1 + c2) * 0.5;
        d2 = min(vyBezier(a.xy, float2(0.0), c1, m), vyBezier(a.xy, m, c2, J));
    } else {
        // One long curve: straight from the bearing, bending only as it nears the headshell.
        float L = length(J);
        float2 c = J - dh * L * 0.22;            // the bend's control: where the straight part and the headshell's line meet
        float2 k = c - normalize(c) * L * 0.22;  // where the straight part ends
        float t = saturate(dot(a.xy, k) / dot(k, k));
        d2 = min(length(a.xy - k * t), vyBezier(a.xy, k, c, J));
    }
    // The tube tapers slightly toward the headshell.
    float taper = tubeR - 0.8 * saturate(dot(a.xy, J) / dot(J, J));
    float tube = length(float2(d2, a.z)) - taper;
    // Its rear stub, through the bearing to the counterweight.
    float stub = vyCapsule(a, float3(0.0), float3(-dirJ * 62.0, 0.0), 3.6);
    h.d = min(tube, stub); h.id = 0.0;

    // The collar where the headshell plugs in.
    float3 hq = float3(vyRot(a.xy - J, -atan2(dh.y, dh.x)), a.z);       // headshell frame: x along it, from the joint
    if (arm.head < 1.5) {
        float collar = vyCapsule(hq, float3(-8.0, 0.0, 0.0), float3(2.0, 0.0, 0.0), 5.0)
                     + 0.35 * (1.0 - smoothstep(0.3, 0.8, abs(hq.x + 3.0)));      // a groove round its locking ring
        if (collar < h.d) { h.d = collar; h.id = 7.0; }
    }
    // The headshell: a plate with a raised spine, a finger lift curling up and out at its front.
    // The plate widens from the collar to the cartridge, its front rounded.
    // A console's is wider and squarer; an integrated one runs straight on from the tube.
    float wide = arm.head > 0.5 && arm.head < 1.5 ? 1.0 : 0.0;
    float halfW = mix(7.0, 10.0 + 3.0 * wide, saturate((hq.x - 4.0) / mix(26.0, 12.0, wide)));
    if (arm.head > 1.5) halfW = mix(4.2, 9.5, saturate((hq.x + 2.0) / 30.0));
    float2 pd = float2(abs(hq.x - 26.0) - 23.0, abs(hq.y) - halfW);
    float plate2 = min(max(pd.x, pd.y), 0.0) + length(max(pd, float2(0.0))) ;
    plate2 = max(plate2, length(float2(max(hq.x - 37.0, 0.0), hq.y)) - mix(12.5, 30.0, wide));
    float2 pe = float2(plate2 + 1.0, abs(hq.z + 3.4) - 1.1);
    float plate = min(max(pe.x, pe.y), 0.0) + length(max(pe, float2(0.0))) - 1.0;
    float spine = vyBox(hq - float3(12.0, 0.0, -1.6), float3(12.0, 2.4, 1.6), 1.4);
    float3 lq = hq - float3(46.0, 9.0, -2.6);
    float lift = vyCapsule(lq, float3(0.0), float3(7.0, 14.0 + 4.0 * wide, 9.0), 1.3 + 0.4 * wide);
    float head = min(min(plate, spine), lift);
    if (head < h.d) { h.d = head; h.id = 1.0; }
    // The cartridge, under the headshell: its stylus sits at the arm's effective length.
    float3 sq = float3(vyRot(a.xy - float2(arm.length, 0.0), -atan2(dh.y, dh.x)), a.z + arm.height);   // from the stylus tip
    float body = vyBox(sq - float3(-10.0, 0.0, 10.0), float3(12.0, 7.4, 6.0), 1.6);
    float bodyTop = vyBox(sq - float3(-11.0, 0.0, 16.4), float3(13.0, 7.8, 0.8), 0.5);
    float cart = min(body, bodyTop);
    if (cart < h.d) { h.d = cart; h.id = 2.0; }
    float cant = vyCapsule(sq, float3(0.0, 0.0, 0.25), float3(-5.5, 0.0, 3.8), 0.35);
    float guard = vyBox(sq - float3(-2.6, 0.0, 4.6), float3(3.0, 4.0, 1.0), 0.6);
    float stylus = min(cant, guard);
    if (stylus < h.d) { h.d = stylus; h.id = 3.0; }

    // The counterweight: a knurled drum on the stub, and its locking ring.
    float3 cq = float3(vyRot(a.xy, -atan2(-dirJ.y, -dirJ.x)), a.z);       // x along the stub, backward
    float cw;
    if (arm.weight < 1.5) {
        // A drum (a DJ deck's bigger, with a scale ring at its front), and its locking ring.
        float dj = arm.weight > 0.5 ? 1.0 : 0.0;
        float rad = 14.0 + 3.0 * dj, half_ = 11.5 + 3.5 * dj, at = 46.0 + 2.0 * dj;
        float2 dd = float2(length(cq.yz) - rad, abs(cq.x - at) - half_);
        float drum = length(max(dd, float2(0.0))) - 1.6 + min(max(dd.x, dd.y), 0.0);
        float ring = max(length(cq.yz) - 12.0 - 2.5 * dj, abs(cq.x - (at - half_ - 4.0)) - 2.2);
        cw = min(drum, ring);
    } else {
        // A unipivot's ball, hung a little low on its stub.
        cw = length(cq - float3(42.0, 0.0, -3.0)) - 15.0;
    }
    if (cw < h.d) { h.d = cw; h.id = 4.0; }

    // The bearing: a yoke that turns with the arm, a pillar, a wide collar on the plinth.
    float3 yq = y;
    float yoke = vyBox(yq - float3(0.0, 0.0, -1.0), float3(9.0, 12.0, 8.0), 3.0);
    float axle = vyCapsule(yq, float3(0.0, -14.5, 0.0), float3(0.0, 14.5, 0.0), 2.4);
    float pillar = vyCylZ(w - float3(0.0, 0.0, -0.5 * (arm.height + arm.base) - 4.0), 11.0, 0.5 * (arm.height + arm.base) - 4.0, 1.0);
    float collarB = vyCylZ(w - float3(0.0, 0.0, -arm.height - arm.base + 3.0), 27.0, 3.0, 1.5);
    float bearing = min(min(yoke, axle), min(pillar, collarB));
    if (bearing < h.d) { h.d = bearing; h.id = 5.0; }

    // The rest: a post and a cradle under the tube where it lies when parked.
    float2 restAt = float2(cos(arm.restYaw), sin(arm.restYaw)) * arm.length * 0.62;
    float3 rq = w - float3(restAt, 0.0);
    float postH = 0.5 * (arm.height + arm.base - 6.0);
    float post = vyCylZ(rq - float3(0.0, 0.0, -arm.height - arm.base + postH), 3.2, postH, 0.8);
    float3 rr = float3(vyRot(rq.xy, -arm.restYaw), rq.z);
    // The cradle: a rubber-lined saddle the tube lies in, with a prong either side.
    float cradle = min(vyCapsule(rr, float3(-3.0, -6.6, -5.6), float3(-3.0, -6.6, 1.5), 1.5),
                       vyCapsule(rr, float3(-3.0, 6.6, -5.6), float3(-3.0, 6.6, 1.5), 1.5));
    cradle = min(cradle, vyBox(rr - float3(-3.0, 0.0, -6.0), float3(2.4, 7.8, 1.8), 1.0));
    // The cue lever beside it, its handle raised while the arm is lifted.
    float3 cq2 = rr - float3(-8.0, 21.0, 0.0);
    float housingTop = -10.0;
    float housing = vyCylZ(cq2 - float3(0.0, 0.0, 0.5 * (housingTop - arm.height - arm.base)), 5.5,
                           0.5 * (housingTop + arm.height + arm.base), 1.2);
    float up = saturate(pose.lift / 6.0);
    float lever = vyCapsule(cq2, float3(0.0, 0.0, housingTop + 1.0), float3(20.0, 3.0, housingTop + 1.0 + 7.0 * up), 1.8);
    float rest = min(min(post, cradle), min(housing, lever));
    if (rest < h.d) { h.d = rest; h.id = 6.0; }

    h.d *= VY_MM;
    return h;
}

VY_FN VyHit vyArmSDF(float3 p, VyArm arm, VyArmPose pose) { return vyArmSDFFar(p, arm, pose, 4.0 * VY_MM); }

/// A box in the record's plane (record units) that holds the whole arm and its rest: centre, half-size (xy), and
/// the top of it (z), for a camera's bounds test.
VY_FN float4 vyArmBounds(VyArm arm, VyArmPose pose) {
    float2 dir = float2(cos(pose.yaw), sin(pose.yaw));
    float2 stylus = arm.pivot + dir * arm.length * VY_MM;
    float2 back = arm.pivot - dir * 75.0 * VY_MM;
    float2 rest = arm.pivot + float2(cos(arm.restYaw), sin(arm.restYaw)) * arm.length * 0.62 * VY_MM;
    float2 lo = min(min(stylus, back), min(rest, arm.pivot)) - 34.0 * VY_MM;
    float2 hi = max(max(stylus, back), max(rest, arm.pivot)) + 34.0 * VY_MM;
    return float4((lo + hi) * 0.5, (hi - lo) * 0.5);
}

/// How much of the key light reaches `p` past the tonearm (1: all), soft as a large softbox makes it.
VY_FN float vyArmShadow(float3 p, VyArm arm, VyArmPose pose) {
    float3 L = vyLight(0).dir;
    float4 b = vyArmBounds(arm, pose);
    // Past where any of the arm's shadow can fall: lit.
    float reach = (arm.height + 26.0) * VY_MM / L.z;
    float2 c = b.xy - L.xy * reach * 0.5;
    if (vyOutside(p.xy - c, b.zw + abs(L.xy) * reach * 0.5 + 0.04)) return 1.0;
    float vis = 1.0;
    float t = 0.4 * VY_MM;
    float top = (arm.height + 26.0) * VY_MM;
    for (int i = 0; i < 40; i++) {
        float3 x = p + L * t;
        if (x.z > top) break;
        // Near enough to darken (within the penumbra's width), the true field; further, the hull's is enough.
        float d = vyArmSDFFar(x, arm, pose, max(4.0 * VY_MM, t * 0.32)).d;
        vis = min(vis, 0.5 + 0.5 * d / (t * 0.30));    // the softbox's angular size sets the penumbra
        if (vis < 0.0) break;
        t += clamp(d, 0.4 * VY_MM, 8.0 * VY_MM);
    }
    vis = saturate(vis);
    return vis * vis * (3.0 - 2.0 * vis);
}

/// The tonearm lit at a point on it, with normal `n`.
VY_FN float3 vyArmShade(float3 p, float3 n, float3 V, float id, VyArm arm, VyArmPose pose) {
    float3 metal = arm.finish < 0.5 ? float3(0.90, 0.90, 0.91) : arm.finish < 1.5 ? float3(0.045, 0.045, 0.05) : float3(0.86, 0.70, 0.46);
    float metalRough = arm.finish < 0.5 ? 0.16 : arm.finish < 1.5 ? 0.38 : 0.20;
    // A cheap occlusion from the field itself.
    float occ = 1.0;
    for (int i = 1; i <= 3; i++) {
        float h = float(i) * 2.5 * VY_MM;
        occ -= (h - vyArmSDF(p + n * h, arm, pose).d) / h * 0.12;
    }
    occ = saturate(occ);
    float3 col;
    if (id < 0.5) {
        // Tube: drawn aluminium, its fine lengthwise lines softening the highlight across it.
        col = vyShade(n, V, arm.finish > 0.5 && arm.finish < 1.5 ? float3(0.02) : float3(0.0),
                      arm.finish > 0.5 && arm.finish < 1.5 ? float3(0.05) : metal, metalRough, 1.0);
    } else if (id < 1.5) {
        col = vyShade(n, V, float3(0.015), float3(0.045), 0.34, 1.0);         // headshell: black anodised
    } else if (id < 2.5) {
        col = vyShade(n, V, arm.cartridge, float3(0.04), 0.30, 1.0);          // cartridge body: moulded plastic
    } else if (id < 3.5) {
        col = vyShade(n, V, float3(0.02), float3(0.95, 0.80, 0.50), 0.20, 1.0);   // cantilever and guard
    } else if (id < 4.5) {
        float knurl = 0.5 + 0.5 * sin(atan2(n.y, n.x) * 90.0);
        if (arm.weight > 0.5 && arm.weight < 1.5) {
            col = vyShade(n, V, float3(0.014), float3(0.045), 0.32 + 0.1 * knurl, 1.0);     // DJ: black, knurled
        } else if (arm.weight > 1.5) {
            col = vyShade(n, V, float3(0.0), float3(0.80, 0.80, 0.82), 0.06, 1.0);           // the ball: polished
        } else {
            col = vyShade(n, V, float3(0.0), float3(0.70, 0.70, 0.72), 0.22 + 0.12 * knurl, 1.0);
        }
    } else if (id < 5.5) {
        col = vyShade(n, V, float3(0.012), float3(0.05), 0.30, 1.0);          // bearing and base: satin black
    } else if (id < 6.5) {
        col = vyShade(n, V, float3(0.012), float3(0.05), 0.35, 1.0);          // rest
    } else {
        col = vyShade(n, V, float3(0.0), float3(0.92, 0.92, 0.93), 0.08, 1.0); // polished collar
    }
    return col * (0.35 + 0.65 * occ);
}

VY_FN float3 vyArmNormal(float3 p, VyArm arm, VyArmPose pose) {
    float e = 0.15 * VY_MM;
    float2 k = float2(1.0, -1.0);
    return normalize(k.xyy * vyArmSDF(p + k.xyy * e, arm, pose).d + k.yyx * vyArmSDF(p + k.yyx * e, arm, pose).d
                   + k.yxy * vyArmSDF(p + k.yxy * e, arm, pose).d + k.xxx * vyArmSDF(p + k.xxx * e, arm, pose).d);
}

struct VyArmSample {
    float3 colour;
    float coverage;
    float3 point;
};

/// The tonearm seen along a ray (record units). `aa`: a pixel's size at the arm, for its edges.
VY_FN VyArmSample vyArmRay(float3 ro, float3 rd, float aa, VyArm arm, VyArmPose pose) {
    VyArmSample s;
    s.colour = float3(0.0);
    s.coverage = 0.0;
    s.point = ro;
    float4 b = vyArmBounds(arm, pose);
    // Into the arm's box (its top 30 mm above the bearing, its bottom the plinth).
    float top = (arm.height + 30.0) * VY_MM, bottom = -arm.base * VY_MM;
    float t0 = rd.z < 0.0 ? (top - ro.z) / rd.z : 0.0;
    float t1 = rd.z < 0.0 ? (bottom - ro.z) / rd.z : 1e3;
    t0 = max(t0, 0.0);
    float t = t0;
    float best = 1e9, bestT = t0;
    for (int i = 0; i < 72; i++) {
        float3 x = ro + rd * t;
        if (t > t1) break;
        if (vyOutside(x.xy - b.xy, b.zw)) {
            // Outside the box: step to where the ray could enter it.
            t += 6.0 * VY_MM;
            continue;
        }
        float d = vyArmSDF(x, arm, pose).d;
        if (d < best) { best = d; bestT = t; }
        if (d < aa * 0.05) break;
        t += max(d * 0.9, aa * 0.05);
    }
    if (best > aa) return s;
    float3 x = ro + rd * bestT;
    VyHit hit = vyArmSDF(x, arm, pose);
    float3 n = vyArmNormal(x, arm, pose);
    s.colour = vyArmShade(x, n, -rd, hit.id, arm, pose);
    s.coverage = 1.0 - smoothstep(0.0, aa, best);       // a ray that grazes the edge: partly covered
    s.point = x;
    return s;
}


// ---- A plain deck, from above ---------------------------------------------------------------------------------------
// The Vinyl style's own deck until a model of turntable draws one: a dark plinth, a ring of light round the platter
// that the music lights, and a lathe-turned platter with its strobe dots and a rubber mat.

struct VyDeck {
    float3 plinth;      // the plinth's colour (linear)
    float3 glow;        // a faint light from under the platter (linear)
    float3 led;         // the light ring's colour here (linear)
    float ledLevel;     // how brightly the music lights it here, 0…1
    float pulse;        // the beat, 0…1
    float strobe;       // the platter's speed, 0…1: the strobe lamp lights when it turns
    float ring;         // the light ring shown, 0…1
};

VY_FN float3 vyDeckTopDown(float2 q, float aa, float2 uv, float vis, VyRecord rec, VyDeck deck) {
    const float3 V = float3(0.0, 0.0, 1.0);
    float r = length(q);
    float theta = atan2(q.x, q.y);
    float2 pq = q / VY_MM;
    float3 plinthN = normalize(float3((float2(vyNoise(pq * 1.7), vyNoise(pq * 1.7 + 4.0)) - 0.5) * 0.02, 1.0));
    float3 col = vyShade(plinthN, V, deck.plinth, float3(0.035), 0.55, vis);
    col *= 1.15 - 0.55 * length(uv - float2(0.3, 0.2));
    col += deck.glow * exp(-r * 1.2);

    float platterR = 0.95, ledR = 0.985;
    float ledBand = exp(-pow((r - ledR) / 0.008, 2.0));
    float ledGlow = exp(-abs(r - ledR) / (0.030 + 0.05 * deck.ledLevel));
    col += deck.ring * deck.led * (ledBand * (0.10 + 1.4 * deck.ledLevel) + ledGlow * (0.03 + 0.5 * deck.ledLevel) * (0.7 + 0.6 * deck.pulse));

    if (r < platterR + aa) {
        float edge = 1.0 - smoothstep(platterR - aa, platterR + aa, r);
        float bevel = smoothstep(0.925, 0.935, r);
        float slope = -0.55 * bevel;
        float3 T = normalize(float3(-q.y, q.x, 0.0) + float3(1e-6, 0.0, 0.0));
        float3 B = float3(q / max(r, 1e-5), 0.0);
        float3 metal = float3(0.0);
        for (int i = 0; i < VY_LIGHTS; i++) {
            VyLight l = vyLight(i);
            float g = vyGrooveSpec(l.dir, l.size, V, T, B, 0.55, 0.25, 0.30, slope);
            metal += l.colour * (i == 0 ? vis : 1.0) * (g * 2.5 + 0.22 * max(l.dir.z, 0.0) / VY_PI);
        }
        float3 n = normalize(float3(B.xy * sin(slope), cos(slope)));
        metal += vyEnv(reflect(-V, n), 0.25) * 0.45;
        metal *= 0.92 + 0.08 * vyNoise1(r * 4000.0);
        float spinTheta = theta - rec.angle;
        float dots = 0.0;
        for (int row = 0; row < 2; row++) {
            float rr = 0.938 + float(row) * 0.007;
            float count = 180.0 + float(row) * 4.0;
            float cell = fract(spinTheta / VY_TAU * count);
            float2 dq = float2((cell - 0.5) * VY_TAU * rr / count, r - rr);
            dots = max(dots, 1.0 - smoothstep(0.0018, 0.0018 + aa, length(dq)));
        }
        float lamp = exp(-pow((theta - 2.3) / 0.30, 2.0)) * smoothstep(0.0, 0.1, deck.strobe);
        metal = mix(metal, metal * 0.25, dots) + dots * lamp * float3(1.0, 0.32, 0.05) * 0.7;
        // The mat, inside the bevel: dark rubber, finely ribbed.
        float matC = 1.0 - smoothstep(0.92 - aa, 0.92 + aa, r);
        float3 matN = normalize(float3(B.xy * 0.15 * sin(r / VY_MM * 4.0), 1.0));
        float3 mat = vyShade(matN, V, float3(0.012), float3(0.03), 0.65, vis);
        col = mix(col, mix(metal, mat, matC), edge);
        // The record's shadow on the mat: soft, away from the key light.
        float rs = length(q + vyLight(0).dir.xy * 0.004);
        col *= 1.0 - 0.6 * (1.0 - smoothstep(VY_RECORD_R - 0.004, VY_RECORD_R + 0.020, rs)) * edge;
    }
    return col;
}

"""#

    // MARK: The Metal style

    /// The top-down Vinyl style: the plinth, the light ring and the platter around the shared record and arm.
    static let metalStyle = #"""

/// Mirrors `VinylUniforms` (VisualizerVinyl.swift).
struct VyU {
    float4 rec0;       // angle, outer, inner, seed
    float4 rec1;       // gap count, wear, eccentric, warp
    float4 tint;       // vinyl colour (linear), has art
    float4 gaps[8];
    float4 arm0;       // pivot x, pivot y, length (mm), offset
    float4 arm1;       // height, base, style, finish
    float4 arm2;       // cartridge rgb, rest yaw
    float4 pose;       // yaw, lift, arm shown, the key light's shadow cached in texture 9 (1) or not (0)
    float4 arm3;       // counterweight, headshell, unused, unused
};

static VyRecord vyRecordFrom(constant VyU &v) {
    VyRecord r;
    r.angle = v.rec0.x; r.outer = v.rec0.y; r.inner = v.rec0.z; r.seed = v.rec0.w;
    for (int i = 0; i < 8; i++) r.gaps[i] = v.gaps[i];
    r.gapCount = v.rec1.x; r.wear = v.rec1.y; r.eccentric = v.rec1.z; r.warp = v.rec1.w;
    r.tint = v.tint.rgb; r.hasArt = v.tint.w;
    return r;
}

static VyArm vyArmFrom(constant VyU &v) {
    VyArm a;
    a.pivot = v.arm0.xy; a.length = v.arm0.z; a.offset = v.arm0.w;
    a.height = v.arm1.x; a.base = v.arm1.y; a.style = v.arm1.z; a.finish = v.arm1.w;
    a.cartridge = v.arm2.rgb; a.restYaw = v.arm2.w;
    a.weight = v.arm3.x; a.head = v.arm3.y;
    return a;
}

static float vyCircular(constant float *fine, int count, float angle) {
    float a = fract(angle / VY_TAU);
    float m = a < 0.5 ? a * 2.0 : (1.0 - a) * 2.0;
    float f = m * float(count - 1);
    int i = int(f);
    return mix(fine[i], fine[min(i + 1, count - 1)], f - float(i));
}

struct VySleeve {
    float coverage;
    float3 colour;
    float shadow;
};

static VySleeve vySleeve(float2 q, float aa, float centreX, float tilt, bool hasArt, constant U &u, texture2d<float> art) {
    const float halfSize = 0.883;
    const float2 shadowAt = float2(0.008, -0.035);
    VySleeve s = {0, float3(0), 0};
    float2 w = q - float2(centreX, 0);
    if (any(abs(w - shadowAt) > halfSize * (cos(tilt) + abs(sin(tilt))) + 0.14)) return s;
    float2 sq = vyRot(w, -tilt);
    float2 dq = abs(sq) - float2(halfSize) + 0.017;
    float d = length(max(dq, 0.0)) + min(max(dq.x, dq.y), 0.0) - 0.017;
    s.coverage = 1 - smoothstep(-aa, aa, d);
    float2 ds = abs(vyRot(w - shadowAt, -tilt)) - float2(halfSize) + 0.03;
    float sd = length(max(ds, 0.0)) + min(max(ds.x, ds.y), 0.0) - 0.03;
    s.shadow = (1 - smoothstep(-0.06, 0.10, sd)) * 0.55;
    float2 lq = sq / halfSize;
    float3 c;
    if (hasArt) {
        c = vyLinear(art.sample(linearClamp, float2(sq.x, -sq.y) / (2 * halfSize) + 0.5).rgb);
    } else {
        c = vyLinear(mix(u.stops[1].rgb, u.stops[2].rgb, saturate(0.5 + 0.5 * lq.y)) * 0.85);
    }
    // Ring wear, where the record inside has rubbed the card; the card's tooth; its edge catching the light.
    c *= 1 + 0.12 * (1 - smoothstep(0.0, 0.035, abs(length(sq) - 0.82))) * smoothstep(0.75, 0.9, length(sq) / 0.86);
    c *= 0.96 + 0.04 * vyNoise(sq * 900.0);
    float3 n = normalize(float3((float2(vyNoise(sq * 300.0), vyNoise(sq * 300.0 + 7.0)) - 0.5) * 0.04, 1.0));
    float3 lit = vyShade(n, float3(0, 0, 1), c, float3(0.04), 0.55, 1.0);
    lit = mix(lit, lit * 0.6 + 0.10, (1 - smoothstep(0.0, 0.006, -d)) * 0.5);
    s.colour = lit;
    return s;
}

/// How high the surface under the arm is at radius `r`: the record's top, the platter's, or the plinth.
static float vySurfaceZ(float r, VyArm arm) {
    return r < VY_RECORD_R ? 0.0 : r < 0.95 ? -1.8 * VY_MM : -arm.base * VY_MM;
}

/// The key light's visibility past the tonearm, for `vz_vinyl` to read back (drawn at half size, when the arm moves).
fragment float4 vz_vinyl_shadow(VOut in [[stage_in]], constant U &u [[buffer(0)]], constant VyU &v [[buffer(4)]]) {
    float2 q = (in.uv * u.a.xy - u.g.xy) / max(u.g.z, 1.0);
    q.y = -q.y;
    VyArm arm = vyArmFrom(v);
    VyArmPose pose;
    pose.yaw = v.pose.x;
    pose.lift = v.pose.y;
    return float4(vyArmShadow(float3(q, vySurfaceZ(length(q), arm)), arm, pose), 0, 0, 1);
}

fragment float4 vz_vinyl(VOut in [[stage_in]], constant U &u [[buffer(0)]], constant float *fine [[buffer(3)]],
                         constant VyU &v [[buffer(4)]],
                         texture2d<float> art [[texture(2)]], texture2d<float> overlay [[texture(0)]],
                         texture2d<float> shadows [[texture(9)]]) {
    // g: the record's centre (px, y down), px per unit; h: the sleeve's centre (x, record units), in front 0 or 1,
    // opacity 0…1, its turn (radians, anticlockwise)
    float2 size = u.a.xy;
    float unit = max(u.g.z, 1.0);
    bool showArm = v.pose.z > 0.5;
    float2 centre = u.g.xy;
    float2 px = in.uv * size;
    float2 q = (px - centre) / unit;
    q.y = -q.y;
    float r = length(q);
    float theta = atan2(q.x, q.y);                 // 0 at the top, clockwise
    float aa = 1.0 / unit;
    int fineCount = int(u.d.y);
    float bass = u.b.x, pulse = u.b.w;
    float signal = u.e.w;
    const float3 V = float3(0, 0, 1);
    VyRecord rec = vyRecordFrom(v);
    VyArm arm = vyArmFrom(v);
    VyArmPose pose;
    pose.yaw = v.pose.x;
    pose.lift = v.pose.y;

    // The tonearm's shadow where the key light meets this point (on the record, the platter or the plinth).
    // Drawn again only when the arm moves (`vz_vinyl_shadow`), as it seldom does by much.
    float vis = !showArm ? 1.0 : v.pose.w > 0.5 ? shadows.sample(linearClamp, in.uv).r
                                               : vyArmShadow(float3(q, vySurfaceZ(r, arm)), arm, pose);

    VyDeck deck;
    deck.plinth = mix(float3(0.016, 0.015, 0.016), vyLinear(u.stops[0].rgb) * 0.6, 0.5);
    deck.glow = vyLinear(u.stops[1].rgb) * 0.02 * (0.6 + 0.8 * bass) * u.k.x;
    float spec = vyCircular(fine, fineCount, theta) * signal;
    deck.led = vyLinear(ramp(u, 0.45 + 0.55 * spec));
    deck.ledLevel = spec;
    deck.pulse = pulse;
    deck.strobe = u.f.y;
    deck.ring = u.k.x;
    float3 col = vyDeckTopDown(q, aa, in.uv, vis, rec, deck);

    // The sleeve behind the record.
    float sleeveOpacity = u.h.z, sleeveFront = u.h.y;
    VySleeve sl = {0, float3(0), 0};
    if (sleeveOpacity > 0.001) {
        sl = vySleeve(q, aa * 1.5, u.h.x, u.h.w, rec.hasArt > 0.5, u, art);
        float behind = sleeveOpacity * (1 - sleeveFront);
        if (behind > 0) {
            col *= 1 - sl.shadow * behind;
            col = mix(col, sl.colour * 0.92, sl.coverage * behind);
            float recordShadow = 1 - smoothstep(VY_RECORD_R - 0.02, VY_RECORD_R + 0.09, length(q - float2(0.004, -0.022)));
            col *= 1 - 0.5 * recordShadow * sl.coverage * behind;
        }
    }

    // The record.
    VySurface s = vyRecordSurface(q, aa, V, rec, vis, art);
    col = mix(col, s.colour, s.coverage);

    // The sleeve in front.
    float inFront = sleeveOpacity * sleeveFront;
    if (inFront > 0.001) {
        col *= 1 - sl.shadow * inFront;
        col = mix(col, sl.colour, sl.coverage * inFront);
    }

    // The tonearm, seen from straight above.
    if (showArm) {
        float4 b = vyArmBounds(arm, pose);
        if (all(abs(q - b.xy) < b.zw)) {
            VyArmSample a = vyArmRay(float3(q, (arm.height + 40.0) * VY_MM), float3(0, 0, -1), aa, arm, pose);
            col = mix(col, a.colour, a.coverage);
        }
    }

    // A breath of the theme's light on a beat, a vignette, the film curve.
    col += vyLinear(u.stops[2].rgb) * pulse * 0.010 * signal * u.k.x;
    col *= 1 - 0.30 * pow(length(in.uv - 0.5) * 1.25, 2.5);
    float3 display = vyToneMap(col * 1.15);
    float4 ov = overlay.sample(linearClamp, in.uv);
    return float4(display * (1 - ov.a) + ov.rgb + (vyHash(px) - 0.5) / 255.0, 1);
}

"""#
}
