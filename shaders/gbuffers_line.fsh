#version 330 compatibility
/* RENDERTARGETS: 0 */
// ==============================================================================
// Aetheris Shaders — Block Selection Outline & Lines FSH
// ==============================================================================

#include "/lib/util/math.glsl"

in vec4 glcolor;

layout(location = 0) out vec4 outColor;

void main() {
    if (glcolor.a < 0.01) discard;
    outColor = vec4(srgbToLinear(glcolor.rgb), glcolor.a);
}
