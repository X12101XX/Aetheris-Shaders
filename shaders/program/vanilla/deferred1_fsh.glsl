// Minimal vanilla-like lighting for Nether & End: no shadows, sky effects, PBR, fog rays or emissive glow.
#include "/lib/util/math.glsl"

#ifndef VANILLA_AMBIENT
#define VANILLA_AMBIENT 0.06
#endif

uniform sampler2D colortex0;
uniform sampler2D colortex2;
uniform sampler2D depthtex0;
uniform vec3 fogColor;

in vec2 texcoord;

layout(location = 0) out vec4 outColor;
layout(location = 1) out vec4 outNormals;
layout(location = 2) out vec4 outPBR;

void main() {
    float depth = texture(depthtex0, texcoord).r;

    if (depth >= 0.9999) {
        // Vanilla Nether / End sky is simply the biome fog / void colour.
        outColor = vec4(srgbToLinear(max(fogColor, vec3(0.0))), 1.0);
    } else {
        vec3 albedo = max(texture(colortex0, texcoord).rgb, vec3(0.0));
        vec4 matLight = texture(colortex2, texcoord);
        float blockLight = saturate(matLight.r);

        // Approximate Minecraft's vanilla lightmap falloff: 0.8^(15 - level)
        float bCurve = blockLight > 0.001 ? pow(0.8, 15.0 * (1.0 - blockLight)) : 0.0;
        vec3 light = vec3(VANILLA_AMBIENT) + bCurve * vec3(1.0, 0.92, 0.80);

        outColor = vec4(min(albedo * light, vec3(1.0)), 1.0);
    }

    outNormals = vec4(0.5, 0.5, 0.5, 0.5);
    outPBR     = vec4(0.1, 0.04, 0.1, 0.0);
}
