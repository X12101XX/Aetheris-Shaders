// Minimal vanilla-like opaque terrain G-buffer writer (no PBR, plasma fire, bump or AO shaders).
#include "/lib/lighting/pbr.glsl"

flat in int terrainMaterial;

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
    vec4 tex = texture(gtexture, texcoord) * vec4(glcolor.rgb, 1.0);
    if (tex.a < max(alphaTestRef, 0.1)) discard;

    vec3 n = safeNormalize(viewNormal);
    float emission = generateAutoPBR(tex.rgb, terrainMaterial).a;
    if (terrainMaterial == MAT_LAVA) emission = 1.0;
    // separateAo = true stores vanilla smooth-lighting AO in glcolor.a
    vec3 albedo = srgbToLinear(tex.rgb) * mix(0.55, 1.0, max(glcolor.a, emission));

    outAlbedo   = vec4(albedo, 1.0);
    outNormals  = vec4(encodeNormal(n), encodeNormal(n));
    outMatLight = vec4(lmcoord.x, lmcoord.y, float(terrainMaterial) / 255.0, glcolor.a);
    outPBR      = vec4(0.1, 0.04, 0.1, emission);
}
