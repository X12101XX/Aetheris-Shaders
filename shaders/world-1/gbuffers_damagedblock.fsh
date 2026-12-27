#version 330 compatibility
/* RENDERTARGETS: 0 */
// ==============================================================================
// Aetheris Shaders — Block Breaking Crack Overlay FSH
// Writes ONLY colortex0 (multiplicative crack overlay) so colortex1/2/3 stay intact!
// ==============================================================================

#include "/lib/util/math.glsl"

uniform sampler2D gtexture;
uniform float alphaTestRef;

in vec2 texcoord;
in vec4 glcolor;

layout(location = 0) out vec4 outAlbedo;

void main() {
    vec4 tex = texture(gtexture, texcoord) * glcolor;
    if (tex.a < max(alphaTestRef, 0.1)) {
        discard;
    }

    // Minecraft crumbling uses DST_COLOR / SRC_COLOR blend (2 * src * dst).
    // In sRGB space, (2 * tex * dst_srgb)^2.2 = (2 * tex)^2.2 * dst_lin, so
    // src = 0.5 * (2 * tex)^2.2 keeps neutral 0.5 pixels at exactly 0.5 (1.0x dst).
    vec3 crackLin = min(0.5 * safePow(max(tex.rgb * 2.0, vec3(0.0)), vec3(2.2)), vec3(1.5));
    outAlbedo = vec4(crackLin, tex.a);
}
