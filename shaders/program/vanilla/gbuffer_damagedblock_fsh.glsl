// Minimal block-breaking crack overlay for Nether / End (writes ONLY colortex0 so normals/light stay intact).
#include "/lib/util/math.glsl"

uniform sampler2D gtexture;
uniform float alphaTestRef;

in vec2 texcoord;
in vec4 glcolor;

layout(location = 0) out vec4 outAlbedo;

void main() {
    vec4 tex = texture(gtexture, texcoord) * glcolor;
    if (tex.a < max(alphaTestRef, 0.1)) discard;

    // Minecraft crumbling blends as 2 * src * dst: 0.5 * (2 * sRGB)^2.2 preserves neutral 0.5 pixels in linear space.
    vec3 crackLin = min(0.5 * safePow(max(tex.rgb * 2.0, vec3(0.0)), vec3(2.2)), vec3(1.5));
    outAlbedo = vec4(crackLin, tex.a);
}
