// Minimal vanilla-like forward lighting for particles & translucent held items.
#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

uniform sampler2D gtexture;
uniform float alphaTestRef;

in vec2 texcoord;
in vec2 lmcoord;
in vec4 glcolor;

layout(location = 0) out vec4 outColor;

void main() {
    vec4 tex = texture(gtexture, texcoord) * glcolor;
    if (tex.a < max(alphaTestRef, 0.01)) discard;

    vec3 albedo = srgbToLinear(tex.rgb);
    float blockLight = saturate(lmcoord.x);
    float bCurve = blockLight > 0.001 ? pow(0.8, 15.0 * (1.0 - blockLight)) : 0.0;
    vec3 lit = albedo * (vec3(0.22, 0.20, 0.25) + bCurve * vec3(1.0, 0.92, 0.82));
#ifdef TRANSLUCENT_HAND
    outHandMaterial = vec4(lmcoord, float(MAT_HAND_TRANSLUCENT) / 255.0, 1.0);
#endif
    outColor = vec4(max(lit, vec3(0.0)), tex.a);
}
