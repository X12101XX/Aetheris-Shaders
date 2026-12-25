#version 330 compatibility
/* RENDERTARGETS: 0,3 */
// ==============================================================================
// Aetheris Shaders — Spectral Glowing Entities Outline FSH
// ==============================================================================

#include "/lib/util/math.glsl"

uniform sampler2D gtexture;
uniform float alphaTestRef;

in vec2 texcoord;
in vec4 glcolor;

layout(location = 0) out vec4 outAlbedo;
layout(location = 1) out vec4 outPBR;

void main() {
    vec4 color = texture(gtexture, texcoord) * glcolor;
    if (color.a < max(alphaTestRef, 0.1)) discard;

    outAlbedo = vec4(srgbToLinear(color.rgb), color.a);
    outPBR    = vec4(0.2, 0.04, 0.0, 0.9);
}
