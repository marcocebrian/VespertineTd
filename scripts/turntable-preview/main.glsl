// The turntable preview's picture: what vz_deck_trace keeps and vz_vinyl_deck draws over it, in one pass (no sleeve,
// no music; the ring of light shows a fixed level).
// SPDX-License-Identifier: GPL-3.0-or-later
uniform vec2 uSize;
uniform vec4 uCam0, uCam1, uCam2, uCam3;
uniform vec4 uDeck0, uDeck1, uDeck2, uDeck3;
uniform vec4 uRec0, uRec1, uTint;
uniform vec4 uGaps[8];
uniform vec4 uArm0, uArm1, uArm2, uPose, uArm3;
uniform vec4 uMisc;  // led level, strobe lamp, unused, unused
out vec4 outColour;

void main() {
    vec2 px = vec2(gl_FragCoord.x, uSize.y - gl_FragCoord.y);
    vec2 uv = px / uSize;
    vec2 s = vec2(2.0 * px.x - uSize.x, uSize.y - 2.0 * px.y) / uSize.y;
    vec3 ro = uCam0.xyz;
    vec3 rd = normalize(uCam1.xyz + (s.x * uCam2.xyz + s.y * uCam3.xyz) * uCam0.w);
    float pix = 2.0 * uCam0.w / uSize.y;
    VdDeck d;
    d.model = uDeck0.x; d.recordZ = uDeck0.y; d.plH = uDeck0.z; d.plE = uDeck0.w;
    d.plMin = uDeck1.xy; d.plMax = uDeck1.zw;
    d.platR = uDeck2.x; d.platZ0 = uDeck2.y; d.platTop = uDeck2.z; d.feetH = uDeck2.w;
    d.matR = uDeck3.x; d.matT = uDeck3.y; d.pivot = uDeck3.zw;
    VyRecord rec;
    rec.angle = uRec0.x; rec.outer = uRec0.y; rec.inner = uRec0.z; rec.seed = uRec0.w;
    for (int i = 0; i < 8; i++) rec.gaps[i] = uGaps[i];
    rec.gapCount = uRec1.x; rec.wear = uRec1.y; rec.eccentric = uRec1.z; rec.warp = uRec1.w;
    rec.tint = uTint.rgb; rec.hasArt = uTint.w;
    VyArm arm;
    arm.pivot = uArm0.xy; arm.length = uArm0.z; arm.offset = uArm0.w;
    arm.height = uArm1.x; arm.base = uArm1.y; arm.style = uArm1.z; arm.finish = uArm1.w;
    arm.cartridge = uArm2.rgb; arm.restYaw = uArm2.w;
    arm.weight = uArm3.x; arm.head = uArm3.y;
    VyArmPose pose; pose.yaw = uPose.x; pose.lift = uPose.y;
    bool showArm = uPose.z > 0.5;
    int model = int(d.model + 0.5);

    VdTrace tr = vdTrace(ro, rd, pix, d);
    float t = tr.t, id = tr.id;
    vec3 n = tr.n;
    vec3 room = vec3(0.006, 0.006, 0.007) * (1.15 - 0.6 * length(uv - vec2(0.35, 0.3)));
    vec3 col = room;
    float level = uMisc.x;
    if (t > 0.0) {
        vec3 p = ro + rd * t;
        vec3 dp = p + vec3(0.0, 0.0, d.recordZ);
        if (id == VD_FLOOR) {
            float fade = exp(-max(length(dp.xy - (d.plMin + d.plMax) * 0.5) - 1.6, 0.0) * 0.9);
            col = mix(room, tr.colour, fade);
        } else if (id == VD_RECORD) {
            float tp = rd.z < -1e-5 ? -ro.z / rd.z : t;
            vec3 q = ro + rd * tp;
            float vis = tr.colour.r * (showArm ? vyArmShadow(q, arm, pose) : 1.0);
            float aa = pix * tp / max(-rd.z, 0.2);
            VySurface sf = vyRecordSurface(q.xy, aa, -rd, rec, vis);
            col = sf.colour * (0.3 + 0.7 * tr.colour.g);
        } else if (id == VD_LED) {
            float lv = level * (0.5 + 0.5 * sin(atan(dp.x, dp.y) * 3.0));
            col = vyLinear(mix(vec3(0.35, 0.25, 0.75), vec3(0.95, 0.7, 0.4), lv)) * (0.12 + 2.2 * lv);
        } else if (id == VD_STROBE_LAMP) {
            vec3 shell = vyShade(n, -rd, vec3(0.05, 0.02, 0.01), vec3(0.04), 0.2, tr.colour.r);
            col = shell + vec3(1.0, 0.36, 0.07) * 1.6 * uMisc.y;
        } else {
            col = tr.colour;
            if (showArm) col *= 1.0 - tr.keyShare * (1.0 - vyArmShadow(p, arm, pose));
            if (id == VD_PLATTER && model <= 1 && abs(n.z) < 0.5) {
                float dots = vdStrobeDots(dp, rec.angle, d);
                col = mix(col, col * 0.25, dots * 0.7);
                if (model == 1) {
                    float near = exp(-pow(length(dp.xy - VD_STROBE_AT) / 0.45, 2.0));
                    col += dots * near * vec3(1.0, 0.36, 0.07) * 1.6 * uMisc.y;
                }
            }
        }
        if (model == 0) {
            float dr = length(vec2(length(dp.xy) - VD_LED_R, dp.z + 0.008));
            float lv = level * (0.5 + 0.5 * sin(atan(dp.x, dp.y) * 3.0));
            col += vyLinear(mix(vec3(0.35, 0.25, 0.75), vec3(0.95, 0.7, 0.4), lv)) * (0.02 + 0.9 * lv)
                 * (exp(-dr / 0.045) * 0.5 + exp(-dr / 0.012) * 0.6);
        }
    }
    if (showArm) {
        vec4 b = vyArmBounds(arm, pose);
        float top = (arm.height + 30.0) * VY_MM, bottom = -arm.base * VY_MM;
        vec2 span = vdBox(ro, rd, vec3(b.xy - b.zw, bottom), vec3(b.xy + b.zw, top));
        if (span.x < span.y && (t < 0.0 || span.x < t)) {
            float tEntry = max(span.x - 0.002, 0.0);
            VyArmSample a = vyArmRay(ro + rd * tEntry, rd, pix * (tEntry + 0.1), arm, pose);
            float ta = dot(a.point - ro, rd);
            if (a.coverage > 0.0 && (t < 0.0 || ta < t)) col = mix(col, a.colour, a.coverage);
        }
    }
    col *= 1.0 - 0.30 * pow(length(uv - 0.5) * 1.25, 2.5);
    outColour = vec4(vyToneMap(col * 1.15), 1.0);
}
