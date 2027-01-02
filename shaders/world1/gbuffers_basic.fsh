#version 330 compatibility
/* RENDERTARGETS: 13 */
// ==============================================================================
// Aetheris Shaders — Basic Untextured Geometry & Electric HDR Lightning Bolt FSH
// Vanilla RenderType.lightning() renders untextured translucent bluish-white quads
// here — we boost it into blazing electric blue-white plasma HDR so it triggers
// lush multi-scale bloom & anamorphic cinema shimmer during thunderstorms!
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

uniform vec4 lightningBoltPosition;
uniform float frameTimeCounter;

in vec4 glcolor;
in vec3 feetPosOut;
flat in float vEntId;

layout(location = 0) out vec4 outColor;

void main() {
    if (glcolor.a < 0.01) discard;

#ifdef LIGHTNING_EFFECTS
    int entId = int(floor(vEntId + 0.5));
    // Detect vanilla Lightning Bolt either via entity.103 OR Iris lightningBoltPosition proximity
    bool nearBolt = (lightningBoltPosition.w > 0.5)
                 && (length(feetPosOut.xz - lightningBoltPosition.xz) < 18.0)
                 && (glcolor.b >= glcolor.r * 0.90)
                 && (glcolor.b > 0.30);
    if (entId == 103 || nearBolt) {
        // Electric plasma core: incandescent white-blue center + violet-cyan ionized corona
        float crackle = 0.86 + 0.24 * sin(frameTimeCounter * 46.0 + feetPosOut.y * 2.4);
        float coreFrac = smoothstep(0.12, 0.52, glcolor.a);
        vec3 outerCorona = vec3(3.2, 5.4, 12.5);
        vec3 innerPlasma = vec3(11.5, 13.8, 19.5);
        vec3 boltHDR = mix(outerCorona, innerPlasma, coreFrac) * crackle * EMISSIVE_INTENSITY;
        outColor = vec4(boltHDR, saturate(glcolor.a * 1.85));
        return;
    }
#endif

    outColor = vec4(srgbToLinear(glcolor.rgb), glcolor.a);
}
