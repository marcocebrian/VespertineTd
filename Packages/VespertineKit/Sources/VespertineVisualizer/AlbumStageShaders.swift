//
// Vespertine: the album stage's shaders. Sleeves, jewel cases, compact discs and records as meshes, lit by the same
// studio as the Vinyl style (its softboxes, its tone curve, and for a record its very grooves: `vyRecordSurface`
// from VisualizerVinylShaders' shared core), standing on a floor that reflects them.
// SPDX-License-Identifier: GPL-3.0-or-later
//

enum AlbumStageShaders {
    static var source: String { prelude + VisualizerVinylShaders.core + stage }

    /// The shared core's Metal half, with this library's own sampler (covers are seen at slants: anisotropic).
    static let prelude = #"""
#include <metal_stdlib>
using namespace metal;

constexpr sampler asSampler(filter::linear, mip_filter::linear, max_anisotropy(8), address::clamp_to_edge);

#define VY_FN static inline
#define VY_ART_PARAM , texture2d<float> art
#define VY_ART_ARG , art
#define VY_ART(uv) art.sample(asSampler, uv)

"""#

    static let stage = #"""

// Materials (ASDraw.size.w).
#define AS_COVER 0
#define AS_CASE 1
#define AS_DISC 2
#define AS_RECORD 3
#define AS_FLOOR 4
#define AS_SHADOW 5
#define AS_WOOD 6
#define AS_BACKDROP 7

/// Mirrors `AlbumStageFrameUniforms`.
struct ASFrame {
    float4x4 viewProj;
    float4 eye;        // the eye; w: seconds
    float4 view;       // the picture's width and height (px); z, w: where the chosen album is on the floor (x, z)
    float4 backdrop;   // the room's colour (as displayed); w: how much the floor reflects
    float4 glow;       // the chosen cover's colour (as displayed); w: how much of it lights the room
};

/// Mirrors `AlbumStageDrawUniforms`.
struct ASDraw {
    float4x4 model;    // the unit mesh to the stage
    float4 ax;         // the object's own axes, in the stage's space
    float4 ay;
    float4 az;
    float4 size;       // the object's size; w: its material
    float4 p;          // focus, dim, the album's own number, how far it has turned (radians)
    float4 tint;       // the cover's colour (linear); w: how much of its picture is in (0…1)
    float4 tint2;      // the cover's second colour (linear); w: it has a spine picture
    float4 q;          // drawn in the floor's mirror (0/1), the material's own, the shadow's half width and half depth
};

/// The start of `VyU` (VisualizerVinylShaders): the record alone.
struct ASRecord {
    float4 rec0;
    float4 rec1;
    float4 tint;
    float4 gaps[8];
};

struct ASVertex {
    float3 position [[attribute(0)]];
    float3 normal [[attribute(1)]];
    float2 uv [[attribute(2)]];
};

struct ASOut {
    float4 position [[position]];
    float3 world;
    float3 local;
    float3 onormal [[flat]];
};

vertex ASOut as_vertex(ASVertex in [[stage_in]], constant ASFrame &f [[buffer(1)]], constant ASDraw &d [[buffer(2)]]) {
    ASOut o;
    o.local = in.position * d.size.xyz;
    o.onormal = in.normal;
    if (d.size.w > 6.5) {
        // The backdrop: the whole picture, behind everything.
        o.position = float4(in.position.x * 2.0, in.position.z * 2.0, 0.99999, 1.0);
        o.world = float3(0.0);
        return o;
    }
    float4 w = d.model * float4(in.position, 1.0);
    if (d.q.x > 0.5) w.y = -w.y;
    o.world = w.xyz;
    o.position = f.viewProj * w;
    return o;
}

/// The room behind everything: its colour, warmed towards the chosen cover's behind the middle of the stage.
static float3 asBackdrop(float2 uv, constant ASFrame &f) {
    float2 p = (uv - float2(0.5, 0.44)) * float2(f.view.x / max(f.view.y, 1.0), 1.0);
    float glow = exp(-dot(p, p) * 2.0);
    float3 c = mix(f.backdrop.rgb, f.glow.rgb, f.glow.w * glow);
    // A little darker into the corners, as a lit room is.
    float2 e = uv - 0.5;
    return c * (1.0 - 0.10 * dot(e, e) * 2.0);
}

static float3 asSpectrum(float t) {
    return saturate(float3(abs(t * 6.0 - 3.0) - 1.0, 2.0 - abs(t * 6.0 - 2.0), 2.0 - abs(t * 6.0 - 4.0)));
}

/// The cover's picture (linear), or until it arrives (and for an album with none) a card in its colours.
static float3 asCover(float2 uv, constant ASDraw &d, texture2d<float> art, float blur) {
    float2 c = uv - 0.5;
    float r = length(c);
    float3 card = mix(d.tint.rgb, d.tint2.rgb, saturate(uv.y * 1.1 - 0.05));
    // A record's rings, faintly, and a label: this is music with no picture.
    float rings = 0.5 + 0.5 * sin(r * 260.0);
    card *= 1.0 - 0.10 * rings * smoothstep(0.13, 0.15, r) * (1.0 - smoothstep(0.38, 0.40, r));
    card = mix(card, d.tint2.rgb * 1.5 + 0.02, (1.0 - smoothstep(0.118, 0.125, r)) * 0.8);
    card *= 1.0 - 0.9 * (1.0 - smoothstep(0.010, 0.014, r));
    if (d.tint.w < 0.001) return card;
    float3 picture = vyLinear(art.sample(asSampler, uv, bias(blur)).rgb);
    return mix(card, picture, d.tint.w);
}

static float3 asPlastic(float3 n, float3 V, float rough) {
    return vyShade(n, V, float3(0.0), float3(0.05), rough, 1.0);
}

fragment float4 as_fragment(ASOut in [[stage_in]], constant ASFrame &f [[buffer(1)]], constant ASDraw &d [[buffer(2)]],
                            constant ASRecord &rv [[buffer(3)]],
                            texture2d<float> art [[texture(0)]], texture2d<float> spine [[texture(1)]]) {
    int material = int(d.size.w + 0.5);
    float2 px = in.position.xy;
    float3 bg = asBackdrop(px / f.view.xy, f);
    float grain = (vyHash(px) - 0.5) / 255.0;
    if (material == AS_BACKDROP) return float4(bg + grain, 1.0);

    // An object in the floor's mirror is the object itself, seen by an eye as far under the floor as the real one
    // is over it.
    bool mirrored = d.q.x > 0.5;
    float3 world = in.world;
    float3 eye = f.eye.xyz;
    if (mirrored) { world.y = -world.y; eye.y = -eye.y; }
    float3 V = normalize(eye - world);
    float3 ax = d.ax.xyz, ay = d.ay.xyz, az = d.az.xyz;
    float3 on = in.onormal;
    float3 lp = in.local;
    float3 n = normalize(ax * on.x + ay * on.y + az * on.z);
    float blur = mirrored ? 1.0 + world.y * 3.5 : 0.0;
    float dim = d.p.y;

    if (material == AS_FLOOR) {
        // Dark and polished: the room's colour, a pool of light where the chosen album stands, and what the
        // softboxes leave on it. Far away it is the room again.
        float3 sheen = vyToneMap(asPlastic(float3(0.0, 1.0, 0.0), V, 0.30)) * 0.5;
        float2 from = world.xz - f.view.zw;
        float pool = exp(-dot(from, from) / 5.0);
        float3 c = bg + sheen + mix(float3(0.035), f.glow.rgb * 0.10, 0.5) * pool * d.p.x;
        float far = smoothstep(4.0, 13.0, length(world - float3(f.view.z, 0.0, f.view.w)));
        return float4(mix(c, bg, far) + grain, 1.0);
    }

    if (material == AS_SHADOW) {
        // Where a thing stands on the floor: dark and sharp under its edge, soft further out.
        float2 away = max(abs(lp.xz) - d.q.zw, float2(0.0));
        float dd = length(away);
        float s = 0.55 * exp(-dd * dd / 0.0035) + 0.26 * exp(-dd / 0.15);
        return float4(float3(0.0), saturate(s) * (1.0 - dim) * d.p.x);
    }

    float3 col = float3(0.0);

    if (material == AS_COVER) {
        float2 uv = float2(0.5 + lp.x / d.size.x, 0.5 - lp.y / d.size.y);
        if (on.z > 0.5) {
            float3 c = asCover(uv, d, art, blur);
            // Printed card: its tooth, and (a record's sleeve) the ring the record inside has worn into it.
            c *= 0.975 + 0.025 * vyNoise(lp.xy * 800.0);
            float sleeve = d.q.y;
            float ring = 1.0 - smoothstep(0.0, 0.022, abs(length(lp.xy) - 0.455));
            c = mix(c, c * 1.06 + 0.012, ring * 0.35 * sleeve);
            float3 nn = normalize(n + (ax * (vyNoise(lp.xy * 260.0) - 0.5) + ay * (vyNoise(lp.xy * 260.0 + 9.0) - 0.5)) * 0.035);
            col = vyShade(nn, V, c, float3(0.04), 0.44, 1.0);
            // Its edges, scuffed pale.
            float edge = min(d.size.x * 0.5 - abs(lp.x), d.size.y * 0.5 - abs(lp.y));
            col = mix(col, col * 0.7 + 0.05, (1.0 - smoothstep(0.0, 0.004, edge)) * 0.6);
        } else if (on.z < -0.5) {
            // The back: the cover's colours, and the songs' names too small to read.
            float3 c = mix(d.tint2.rgb, d.tint.rgb, saturate(uv.y)) * 0.55 + 0.01;
            float row = fract(uv.y * 34.0);
            float line = step(0.18, uv.x) * step(uv.x, 0.18 + 0.5 * vyHash1(floor(uv.y * 34.0) + d.p.z * 40.0))
                       * step(0.22, uv.y) * step(uv.y, 0.72) * step(0.35, row) * step(row, 0.6);
            c = mix(c, c * 0.45, line * 0.7);
            col = vyShade(n, V, c, float3(0.04), 0.5, 1.0);
        } else {
            // The card's edge.
            float3 c = float3(0.30, 0.285, 0.26) * (0.8 + 0.2 * vyNoise(lp.xy * 500.0 + lp.z * 900.0));
            col = vyShade(n, V, c, float3(0.04), 0.6, 1.0);
        }
    } else if (material == AS_CASE) {
        float w = d.size.x, h = d.size.y, dep = d.size.z;
        if (on.z > 0.5) {
            float x = lp.x + w * 0.5;              // from the hinge's side
            float y = lp.y;
            const float hinge = 0.108;
            float3 under;
            float2 buv = float2((x - hinge - 0.004) / (w - hinge - 0.016), 0.5 - y / (h - 0.020));
            if (x < hinge) {
                // The tray's black edge, behind the lid's clear ribs.
                float rib = sin(x * VY_TAU / 0.0068);
                float3 nr = normalize(n + ax * rib * 0.5);
                under = vyShade(nr, V, float3(0.010), float3(0.05), 0.20, 1.0);
            } else if (buv.x > 0.0 && buv.x < 1.0 && buv.y > 0.0 && buv.y < 1.0) {
                float3 c = asCover(buv, d, art, blur);
                under = vyShade(n, V, c, float3(0.03), 0.5, 1.0) * 0.95;
                // The booklet lies a little under the lid: its edges are in the lid's shadow.
                float e = min(min(buv.x, 1.0 - buv.x), min(buv.y, 1.0 - buv.y));
                under *= 0.80 + 0.20 * smoothstep(0.0, 0.014, e);
            } else {
                under = float3(0.004);
            }
            // The lid: clear, hard, and never quite without hairlines.
            float2 across = float2(lp.x * 0.83 + lp.y * 0.55, lp.y * 0.83 - lp.x * 0.55);
            float hair = pow(vyNoise(float2(across.x * 420.0, across.y * 7.0) + d.p.z * 31.0), 16.0);
            col = under + asPlastic(n, V, 0.045) * (1.0 + 1.5 * hair);
            // Its polished edge, and the half-moon tabs that hold the booklet at the top and the bottom.
            float border = min(min(x, w - x), h * 0.5 - abs(y));
            col += float3(0.05) * (1.0 - smoothstep(0.0, 0.005, border));
            float2 tab = float2(abs(x - hinge - (w - hinge) * 0.5) - (w - hinge) * 0.27, h * 0.5 - abs(y)) / float2(0.024, 0.017);
            col += float3(0.022) * (1.0 - smoothstep(0.8, 1.0, length(tab)));
        } else if (on.x < -0.5) {
            // The spine: the tray card's edge, read through the case.
            float2 suv = float2(0.5 + lp.z / dep, 0.5 - lp.y / h);
            float3 c = d.tint2.w > 0.5 ? vyLinear(spine.sample(asSampler, suv, bias(blur)).rgb)
                                       : mix(d.tint.rgb, d.tint2.rgb, 0.5) * 0.4;
            // The case's own plastic above and below the card.
            float ends = smoothstep(0.012, 0.016, min(suv.y, 1.0 - suv.y));
            c = mix(float3(0.012), c, ends);
            col = vyShade(n, V, c, float3(0.03), 0.5, 1.0) * 0.95 + asPlastic(n, V, 0.06);
        } else if (on.z < -0.5) {
            // The back: the tray card.
            float2 uv = float2(0.5 - lp.x / w, 0.5 - lp.y / h);
            float3 c = mix(d.tint2.rgb, d.tint.rgb, saturate(uv.y)) * 0.5 + 0.008;
            float row = fract(uv.y * 30.0);
            float line = step(0.14, uv.x) * step(uv.x, 0.14 + 0.5 * vyHash1(floor(uv.y * 30.0) + d.p.z * 40.0))
                       * step(0.2, uv.y) * step(uv.y, 0.7) * step(0.35, row) * step(row, 0.6);
            c = mix(c, c * 0.45, line * 0.7);
            col = vyShade(n, V, c, float3(0.03), 0.5, 1.0) * 0.95 + asPlastic(n, V, 0.05);
        } else {
            // Its other edges: clear plastic, the seam between lid and tray, the booklet's paper inside.
            float zz = lp.z / dep;
            float3 c = float3(0.035);
            c = mix(c, float3(0.0), 1.0 - smoothstep(0.0, 0.035, abs(zz - 0.16)));
            c = mix(c, float3(0.42), (1.0 - smoothstep(0.0, 0.05, abs(zz - 0.33))) * 0.6);
            c = mix(c, float3(0.004), 1.0 - smoothstep(0.0, 0.12, abs(zz + 0.22)));
            col = vyShade(n, V, c, float3(0.05), 0.10, 1.0);
        }
    } else if (material == AS_DISC) {
        // A compact disc, its printed side forward: aluminium under clear plastic, its track a grating that
        // throws a streak of light through the middle and a rainbow each side of it.
        float R = d.size.x * 0.5;
        float rr = length(lp.xy);
        float r = rr / R;
        if (r < 0.125) discard_fragment();
        float2 dir = lp.xy / max(rr, 1e-5);
        bool printed = dot(az, V) > 0.0;
        if (!printed) n = -n;
        float3 T = normalize(ax * -dir.y + ay * dir.x);
        float3 B = normalize(ax * dir.x + ay * dir.y);
        float3 metal = vyEnv(reflect(-V, n), 0.22) * 0.9;
        float3 rainbow = float3(0.0);
        for (int i = 0; i < VY_LIGHTS; i++) {
            VyLight l = vyLight(i);
            float3 H = normalize(l.dir + V);
            float ht = dot(H, T);
            float nl = max(dot(n, l.dir), 0.0);
            metal += l.colour * nl * exp(-ht * ht / 0.012) * pow(max(dot(n, H), 0.0), 3.0) * 0.45;
            float order = abs(dot(l.dir + V, B)) * 3.4;
            float band = smoothstep(0.12, 0.5, order) * (1.0 - smoothstep(2.3, 3.1, order));
            rainbow += asSpectrum(fract(order)) * l.colour * nl * band * exp(-ht * ht / 0.22) * 0.11;
        }
        float3 c = metal + rainbow * (printed ? 1.0 : 1.7);
        if (printed) {
            float2 sp = vyRot(lp.xy, d.p.w);
            float2 uv = float2(0.5 + sp.x / (2.0 * R), 0.5 - sp.y / (2.0 * R));
            float3 ink = vyShade(n, V, asCover(uv, d, art, blur), float3(0.04), 0.40, 1.0);
            float inked = smoothstep(0.335, 0.345, r) * (1.0 - smoothstep(0.970, 0.978, r));
            c = mix(c, ink + c * 0.10, inked);
        }
        // The clear middle with its stacking ring, and the clear rim.
        float hub = 1.0 - smoothstep(0.186, 0.194, r);
        c = mix(c, float3(0.03) + asPlastic(n, V, 0.06), hub);
        c *= 1.0 - 0.4 * (1.0 - smoothstep(0.0, 0.006, abs(r - 0.160)));
        c = mix(c, float3(0.05) + asPlastic(n, V, 0.08), smoothstep(0.984, 0.994, r) * 0.7);
        col = c;
    } else if (material == AS_RECORD) {
        // The Vinyl style's own record, from whichever side it is seen.
        float R = d.size.x * 0.5;
        float2 q = lp.xy / R * VY_RECORD_R;
        float aa = max(length(dfdx(q)), length(dfdy(q)));
        float3 Vl = normalize(float3(dot(V, ax), dot(V, ay), dot(V, az)));
        if (Vl.z < 0.0) { Vl.z = -Vl.z; Vl.x = -Vl.x; q.x = -q.x; }
        Vl.z = max(Vl.z, 0.05);
        VyRecord rec;
        rec.angle = d.p.w; rec.outer = rv.rec0.y; rec.inner = rv.rec0.z; rec.seed = rv.rec0.w;
        for (int i = 0; i < 8; i++) rec.gaps[i] = rv.gaps[i];
        rec.gapCount = rv.rec1.x; rec.wear = rv.rec1.y; rec.eccentric = rv.rec1.z; rec.warp = rv.rec1.w;
        rec.tint = rv.tint.rgb; rec.hasArt = d.tint.w > 0.5 ? 1.0 : 0.0;
        VySurface s = vyRecordSurface(q, aa, normalize(Vl), rec, 1.0, art);
        col = s.colour;
    } else {
        // Wood: its grain runs along the piece's longest side.
        float3 sz = d.size.xyz;
        float2 g;
        if (sz.x >= sz.y && sz.x >= sz.z) g = float2(lp.x, abs(on.y) > 0.5 ? lp.z : lp.y);
        else if (sz.z >= sz.y) g = float2(lp.z, abs(on.y) > 0.5 ? lp.x : lp.y);
        else g = float2(lp.y, abs(on.z) > 0.5 ? lp.x : lp.z);
        g += d.p.z * 13.0;
        float wander = vyNoise(float2(g.x * 1.3, g.y * 6.0));
        float rings = 0.5 + 0.5 * sin(g.y * 58.0 + wander * 6.0 + vyNoise(float2(g.x * 0.5, 3.0)) * 9.0);
        float pores = vyNoise(float2(g.x * 16.0, g.y * 460.0));
        float3 c = mix(d.tint.rgb, d.tint2.rgb, saturate(rings * 0.6 + pores * 0.3));
        col = vyShade(n, V, c, float3(0.04), 0.5, 1.0) * d.q.y;
    }

    // Further from the front: first in less light, then gone into the room.
    float3 shown = mix(vyToneMap(col * 1.15 * (1.0 - 0.5 * smoothstep(0.0, 0.35, dim))), bg, smoothstep(0.45, 1.0, dim));
    float alpha = 1.0;
    if (mirrored) alpha = f.backdrop.w * exp(-world.y * 2.6) * (1.0 - smoothstep(0.2, 0.9, dim));
    return float4(shown + grain, alpha);
}

"""#
}
