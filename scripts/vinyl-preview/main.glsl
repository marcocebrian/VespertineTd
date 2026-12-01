// The Vinyl preview's top-down picture: as vz_vinyl draws it, less the sleeve and the music.
// SPDX-License-Identifier: GPL-3.0-or-later
uniform vec2 uSize;
uniform vec2 uCentre;
uniform float uUnit;
uniform vec4 uRec0, uRec1, uTint;
uniform vec4 uGaps[8];
uniform vec4 uArm0, uArm1, uArm2, uPose, uArm3;
uniform vec4 uDeck;  // led level, pulse, strobe, unused
out vec4 outColour;

void main() {
    vec2 px = vec2(gl_FragCoord.x, uSize.y - gl_FragCoord.y);
    vec2 uv = px / uSize;
    vec2 q = (px - uCentre) / uUnit; q.y = -q.y;
    float aa = 1.0 / uUnit;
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
    float r = length(q);
    vec3 V = vec3(0.0, 0.0, 1.0);
    float surfaceZ = r < VY_RECORD_R ? 0.0 : r < 0.95 ? -1.8 * VY_MM : -arm.base * VY_MM;
    float vis = showArm ? vyArmShadow(vec3(q, surfaceZ), arm, pose) : 1.0;
    VyDeck deck;
    deck.plinth = vec3(0.018, 0.016, 0.017);
    deck.glow = vec3(0.004, 0.003, 0.006);
    float theta = atan(q.x, q.y);
    float spec = uDeck.x * (0.5 + 0.5 * sin(theta * 3.0)) ;
    deck.led = vyLinear(mix(vec3(0.35, 0.25, 0.75), vec3(0.95, 0.7, 0.4), spec));
    deck.ledLevel = spec; deck.pulse = uDeck.y; deck.strobe = uDeck.z; deck.ring = 1.0 - uDeck.w;
    vec3 col = vyDeckTopDown(q, aa, uv, vis, rec, deck);
    VySurface s = vyRecordSurface(q, aa, V, rec, vis);
    col = mix(col, s.colour, s.coverage);
    if (showArm) {
        vec4 b = vyArmBounds(arm, pose);
        if (!vyOutside(q - b.xy, b.zw)) {
            VyArmSample a = vyArmRay(vec3(q, (arm.height + 40.0) * VY_MM), vec3(0.0, 0.0, -1.0), aa, arm, pose);
            col = mix(col, a.colour, a.coverage);
        }
    }
    col *= 1.0 - 0.30 * pow(length(uv - 0.5) * 1.25, 2.5);
    outColour = vec4(vyToneMap(col * 1.15), 1.0);
}
