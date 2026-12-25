// Minimal vanilla-like lighting for Nether & End: preserves vanilla directional face shading,
// emissive mob eyes/beacons, night vision & darkness without heavy Overworld shader passes.
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"

#ifndef VANILLA_AMBIENT
#define VANILLA_AMBIENT 0.06
#endif

uniform sampler2D colortex0;
uniform sampler2D colortex1;
uniform sampler2D colortex2;
uniform sampler2D colortex3;
uniform sampler2D depthtex0;
uniform mat4 gbufferModelViewInverse;
uniform vec3 fogColor;
uniform float nightVision;
uniform float darknessFactor;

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
        vec4 normData = texture(colortex1, texcoord);
        vec4 matLight = texture(colortex2, texcoord);
        float emission = saturate(texture(colortex3, texcoord).a);
        float blockLight = saturate(matLight.r);

        // Reconstruct Minecraft's vanilla directional face shading (oldLighting = false globally):
        // top = 1.0, north/south (Z) = 0.8, east/west (X) = 0.6, bottom = 0.5
        vec3 worldN = viewDirToWorld(decodeNormal(normData.xy), gbufferModelViewInverse);
        float yShade = worldN.y >= 0.0 ? 1.0 : 0.5;
        float dirShade = worldN.x * worldN.x * 0.6 + worldN.y * worldN.y * yShade + worldN.z * worldN.z * 0.8;

        // Approximate Minecraft's vanilla lightmap falloff: 0.8^(15 - level)
        float bCurve = blockLight > 0.001 ? pow(0.8, 15.0 * (1.0 - blockLight)) : 0.0;
        vec3 light = (vec3(VANILLA_AMBIENT) + bCurve * vec3(1.0, 0.92, 0.80)) * dirShade;
        light = mix(light, vec3(1.0), emission);

        vec3 lit = albedo * light;
        if (nightVision > 0.001) {
            lit = max(lit, albedo * mix(0.45, 0.85, dirShade) * nightVision);
        }
        lit *= (1.0 - darknessFactor * 0.75);

        outColor = vec4(min(max(lit, vec3(0.0)), vec3(1.0)), 1.0);
    }

    outNormals = vec4(0.5, 0.5, 0.5, 0.5);
    outPBR     = vec4(0.1, 0.04, 0.1, 0.0);
}
