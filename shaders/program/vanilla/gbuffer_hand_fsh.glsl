// Minimal vanilla-like first-person hand G-buffer writer for Nether / End.
// Writes all 4 G-buffer targets so deferred1 lights the hand accurately without double-darkening.
#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

uniform sampler2D gtexture;
uniform float alphaTestRef;

in vec2 texcoord;
in vec2 lmcoord;
in vec4 glcolor;
in vec3 viewNormal;

layout(location = 0) out vec4 outAlbedo;
layout(location = 1) out vec4 outNormals;
layout(location = 2) out vec4 outMatLight;
layout(location = 3) out vec4 outPBR;

void main() {
    vec4 tex = texture(gtexture, texcoord);
    if (tex.a < max(alphaTestRef, 0.1)) discard;

    vec3 n = safeNormalize(viewNormal);
    outAlbedo   = vec4(srgbToLinear(tex.rgb * glcolor.rgb), 1.0);
    outNormals  = vec4(encodeNormal(n), encodeNormal(n));
    outMatLight = vec4(lmcoord, float(MAT_HAND) / 255.0, 1.0);
    outPBR      = vec4(0.1, 0.04, 0.1, 0.0);
}
