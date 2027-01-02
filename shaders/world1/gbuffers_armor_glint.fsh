#version 330 compatibility
/* RENDERTARGETS: 0,3 */
// ==============================================================================
// Aetheris Shaders — Enchanted Armor Glint FSH (Additive shimmer + subtle HDR glow)
// ==============================================================================

#include "/lib/util/math.glsl"

uniform sampler2D gtexture;

in vec2 texcoord;
in vec4 glcolor;

layout(location = 0) out vec4 outAlbedo;
layout(location = 1) out vec4 outPBR;

void main() {
    vec4 color = texture(gtexture, texcoord) * glcolor;
    vec3 glint = srgbToLinear(color.rgb) * vec3(0.75, 0.42, 1.25) * 0.55;
    outAlbedo = vec4(glint, color.a);
    outPBR    = vec4(0.0, 0.0, 0.0, luminance(glint) * 0.55);
}
