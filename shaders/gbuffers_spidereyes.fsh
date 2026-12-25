#version 330 compatibility
/* RENDERTARGETS: 0,3 */
// ==============================================================================
// Aetheris Shaders — Glowing Mob Eyes FSH (Triggers vibrant HDR bloom)
// ==============================================================================

#include "/lib/util/math.glsl"

uniform sampler2D gtexture;

in vec2 texcoord;
in vec4 glcolor;

layout(location = 0) out vec4 outAlbedo;
layout(location = 1) out vec4 outPBR;

void main() {
    vec4 color = texture(gtexture, texcoord) * glcolor;
    // Vanilla spider/enderman/phantom eye textures use opaque black (0,0,0,1) around the eyes!
    // Discard dark mask pixels so ONLY the actual glowing eyes emit & bloom
    if (maxOf(color.rgb) * color.a < 0.04) discard;

    vec3 lin = srgbToLinear(color.rgb);
    float l = luminance(lin);
    vec3 vivid = max(mix(vec3(l), lin, 1.38), vec3(0.0));
    // Modest HDR boost only: deferred1's emissive curve (4.8x + 5.6x^2) already adds ~13x at emission 1.
    // Keeping emission around 0.38 lands glowing eyes at ~3-4x HDR instead of ~58x white-out.
    outAlbedo = vec4(vivid * 1.35, color.a);
    outPBR    = vec4(0.15, 0.04, 0.0, 0.38);
}
