// Minimal vanilla-like alpha blending for water, glass, ice & portals.
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"

uniform sampler2D colortex0;
uniform sampler2D colortex5;
uniform sampler2D colortex7;
uniform sampler2D colortex13;
uniform sampler2D colortex2;
uniform mat4 gbufferProjection;
uniform sampler2D depthtex1;

in vec2 texcoord;

layout(location = 0) out vec4 outColor;

void resolveTranslucency() {
    vec3 bg = texture(colortex0, texcoord).rgb;
    vec4 transData = texture(colortex7, texcoord);

    if (transData.a <= 0.0) {
        outColor = vec4(bg, 1.0);
        return;
    }

    float frontDepth = viewToScreen(vec3(0.0, 0.0, -transData.a), gbufferProjection).z;
    float backDepth  = texture(depthtex1, texcoord).r;
    if (materialAt(colortex2, texcoord) == MAT_HAND || frontDepth >= backDepth - 1e-6) {
        outColor = vec4(bg, 1.0);
        return;
    }

    vec4 transAlbedo = texture(colortex5, texcoord);
    float blockLight = saturate(transData.r);
    float bCurve = blockLight > 0.001 ? pow(0.8, 15.0 * (1.0 - blockLight)) : 0.0;
    vec3 litTint = transAlbedo.rgb * (vec3(0.22, 0.20, 0.25) + bCurve * vec3(1.0, 0.93, 0.83));

    // transData.b == 1 marks water (alpha already ~0.62); others use texture alpha
    float alpha = saturate(transAlbedo.a);
    vec3 col = mix(bg, litTint, alpha);
    outColor = vec4(max(col, vec3(0.0)), 1.0);
}

void main() {
    resolveTranslucency();
    vec4 overlay = texelFetch(colortex13, ivec2(gl_FragCoord.xy), 0);
    outColor.rgb = outColor.rgb * (1.0 - saturate(overlay.a)) + overlay.rgb;
}
