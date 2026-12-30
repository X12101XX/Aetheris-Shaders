// Minimal vanilla-like translucent G-buffer writer (no waves, no PBR water shading).
#include "/lib/util/math.glsl"

uniform sampler2D gtexture;

in vec2 texcoord;
in vec2 lmcoord;
in vec4 glcolor;
in vec3 viewNormal;
flat in float vIsWater;

layout(location = 0) out vec4 outTransAlbedo;
layout(location = 1) out vec4 outTransNormals;
layout(location = 2) out vec4 outTransData;

void main() {
    vec4 tex = texture(gtexture, texcoord);
    bool isWater = vIsWater > 0.5;
    if (!isWater && tex.a < 0.02) discard;

    vec3 tint = srgbToLinear(tex.rgb * glcolor.rgb);
    vec3 n = safeNormalize(viewNormal);
    float opacity = isWater ? 0.62 : tex.a;

    outTransAlbedo  = vec4(tint, opacity);
    outTransNormals = vec4(encodeNormal(n), encodeNormal(n));
    outTransData    = vec4(lmcoord.x, lmcoord.y, vIsWater, 1.0 / gl_FragCoord.w);
}
