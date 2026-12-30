// Keep luminous mobs and End crystals visible independently of the lightmap.
#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

uniform sampler2D gtexture;
uniform int entityId;
uniform vec4 entityColor;
uniform float alphaTestRef;

in vec2 texcoord;
in vec2 lmcoord;
in vec4 glcolor;
in vec3 viewNormal;
#ifndef END_GLOWING
flat in int entityFireMaterial;
#endif

layout(location = 0) out vec4 outAlbedo;
layout(location = 1) out vec4 outNormals;
layout(location = 2) out vec4 outMatLight;
layout(location = 3) out vec4 outPBR;

void main() {
    vec4 tex = texture(gtexture, texcoord) * glcolor;
    if (tex.a < max(alphaTestRef, 0.02)) discard;

    float emission = 0.0;
    if (entityId == 101) emission = smoothstep(0.22, 0.72, maxOf(tex.rgb));
    if (entityId == 102 || entityId == 103) emission = 1.0;
#ifdef END_GLOWING
    emission = 1.0;
#else
    if (entityFireMaterial != 0) emission = 1.0;
#endif
    tex.rgb = mix(tex.rgb, entityColor.rgb, entityColor.a);

    vec3 n = safeNormalize(viewNormal);
    outAlbedo   = vec4(srgbToLinear(tex.rgb), tex.a);
    outNormals  = vec4(encodeNormal(n), encodeNormal(n));
    outMatLight = vec4(lmcoord.x, lmcoord.y, float(MAT_ENTITY) / 255.0, 1.0);
    outPBR      = vec4(0.1, 0.04, 0.1, emission);
}
