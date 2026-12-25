#version 330 compatibility
/* RENDERTARGETS: 0 */
// ==============================================================================
// Aetheris Shaders — Dedicated Lightning Bolt FSH (Blazing Electric Plasma + Bloom)
// Runs in the forward translucent HDR pass AFTER deferred2 with additive blending
// (blend.gbuffers_lightning = SRC_ALPHA ONE ZERO ONE) so Minecraft's 4 nested
// lightning bolt shells stack into an incandescent white-hot plasma core wrapped
// in an electric sapphire-violet corona that blasts cleanly into 3-scale HDR Bloom!
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

uniform float frameTimeCounter;
uniform vec3 cameraPosition;

in vec4 glcolor;
in vec3 feetPosOut;

layout(location = 0) out vec4 outColor;

void main() {
    if (glcolor.a < 0.005) discard;

#ifdef LIGHTNING_EFFECTS
    vec3 wp = mod(feetPosOut + cameraPosition, 128.0);
    float t = mod(frameTimeCounter, 3600.0);

    // High-frequency turbulent electric arc discharge along the bolt column
    float arc1 = valueNoise3D(wp * vec3(1.8, 0.75, 1.8) + vec3(0.0, -t * 22.0, 0.0));
    float arc2 = valueNoise3D(wp * vec3(4.2, 2.2, 4.2) + vec3(t * 9.0, -t * 36.0, -t * 7.0));
    float crackle = 0.78 + 0.44 * (arc1 * 0.6 + arc2 * 0.4);

    // Reconstruct quad normal cleanly from world-space derivatives (safe for POSITION_COLOR format!)
    vec3 dpdx = dFdx(feetPosOut);
    vec3 dpdy = dFdy(feetPosOut);
    vec3 quadN = safeNormalize(cross(dpdx, dpdy));
    vec3 viewDir = safeNormalize(-feetPosOut);
    float facing = abs(dot(quadN, viewDir));
    float coreFactor = smoothstep(0.12, 0.85, max(facing, glcolor.a * 1.45));

    vec3 coronaCol = vec3(2.8, 5.4, 15.5);   // Electric ionized sapphire-violet aura
    vec3 midPlasma = vec3(7.2, 10.8, 22.0);  // Luminous sky-cyan plasma discharge
    vec3 coreWhite = vec3(16.5, 19.5, 28.0); // Star-white incandescent core

    vec3 boltCol = mix(coronaCol, midPlasma, smoothstep(0.05, 0.55, coreFactor));
    boltCol = mix(boltCol, coreWhite, smoothstep(0.50, 0.95, coreFactor));
    boltCol *= crackle * EMISSIVE_INTENSITY;

    // Preserve natural layered alpha for additive stacking across the 4 vanilla shells
    float energyAlpha = clamp(glcolor.a * 1.35, 0.18, 0.95);
    outColor = vec4(max(boltCol, vec3(0.0)), energyAlpha);
#else
    outColor = vec4(srgbToLinear(glcolor.rgb) * 1.8, glcolor.a);
#endif
}
