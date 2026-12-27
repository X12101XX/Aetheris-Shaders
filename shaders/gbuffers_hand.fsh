#version 330 compatibility
/* RENDERTARGETS: 0,1,2,3 */
// ==============================================================================
// Aetheris Shaders — First-Person Hand G-Buffer FSH
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

uniform sampler2D gtexture;
uniform float alphaTestRef;
uniform int heldBlockLightValue;
uniform int heldBlockLightValue2;

in vec2 texcoord;
in vec2 lmcoord;
in vec4 glcolor;
in vec3 viewNormal;

layout(location = 0) out vec4 outAlbedo;
layout(location = 1) out vec4 outNormals;
layout(location = 2) out vec4 outMatLight;
layout(location = 3) out vec4 outPBR;

void main() {
    vec4 texSample = texture(gtexture, texcoord);
    // Keep alpha pure from texture under separateAo = true (glcolor.a may carry AO)
    if (texSample.a < max(alphaTestRef, 0.1)) {
        discard;
    }

    vec3 rgb = texSample.rgb * glcolor.rgb;
    vec3 albedoLinear = srgbToLinear(rgb);
    vec3 geoN = safeNormalize(viewNormal);

    // Subtle self-glow only on genuinely luminous/colorful held light sources (torches, lanterns, glowstone),
    // never on neutral grey iron tools (like Flint & Steel) when holding a light in the other hand
    float maxC = maxOf(rgb);
    float sat  = (maxC - minOf(rgb)) / max(maxC, 1e-4);
    float heldLight = float(max(heldBlockLightValue, heldBlockLightValue2)) / 15.0;
    float brightEnergy = max(luminance(rgb), maxC * 0.78);
    float colorOrCore = max(smoothstep(0.18, 0.45, sat), smoothstep(0.86, 0.98, luminance(rgb)));
    float emission = heldLight > 0.05 ? smoothstep(0.52, 0.88, brightEnergy) * colorOrCore * heldLight * 0.42 : 0.0;

    outAlbedo   = vec4(albedoLinear, 1.0);
    outNormals  = vec4(encodeNormal(geoN), encodeNormal(geoN));
    outMatLight = vec4(lmcoord.x, lmcoord.y, float(MAT_HAND) / 255.0, 1.0);
    outPBR      = vec4(0.32, 0.05, 0.08, emission);
}
