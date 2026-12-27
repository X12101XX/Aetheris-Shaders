#version 330 compatibility
/* RENDERTARGETS: 0,3 */
// ==============================================================================
// Aetheris Shaders — Beacon Beam FSH (Radiant HDR Beam)
// ==============================================================================

#include "/lib/util/math.glsl"

uniform sampler2D gtexture;

in vec2 texcoord;
in vec4 glcolor;

layout(location = 0) out vec4 outAlbedo;
layout(location = 1) out vec4 outPBR;

void main() {
    vec4 color = texture(gtexture, texcoord) * glcolor;
    if (color.a < 0.02) discard;

    vec3 lin = srgbToLinear(color.rgb);
    float l = luminance(lin);
    vec3 vivid = max(mix(vec3(l), lin, 1.24), vec3(0.0));
    // Calibrated against deferred1 emissive curve so stained-glass beacon beams stay richly colored & bloom cleanly
    outAlbedo = vec4(vivid * 1.15, color.a);
    outPBR    = vec4(0.2, 0.04, 0.0, 0.48 * saturate(color.a));
}
