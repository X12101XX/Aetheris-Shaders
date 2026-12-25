// Minimal vanilla-like entity G-buffer writer (no entity glow / hurt flash boost).
#include "/lib/util/math.glsl"

uniform sampler2D gtexture;
uniform vec4 entityColor;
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
    vec4 tex = texture(gtexture, texcoord) * glcolor;
    if (tex.a < max(alphaTestRef, 0.02)) discard;

    tex.rgb = mix(tex.rgb, entityColor.rgb, entityColor.a);

    vec3 n = safeNormalize(viewNormal);
    outAlbedo   = vec4(srgbToLinear(tex.rgb), tex.a);
    outNormals  = vec4(encodeNormal(n), encodeNormal(n));
    outMatLight = vec4(lmcoord.x, lmcoord.y, 0.0, 1.0);
    outPBR      = vec4(0.1, 0.04, 0.1, 0.0);
}
