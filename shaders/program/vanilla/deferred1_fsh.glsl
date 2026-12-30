// Minimal vanilla-like lighting for Nether & End: preserves vanilla directional face shading,
// emissive mob eyes/beacons, night vision & darkness without heavy Overworld shader passes.
#include "/lib/settings.glsl"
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
uniform mat4 gbufferProjectionInverse;
uniform vec3 fogColor;
uniform float nightVision;
uniform float darknessFactor;

in vec2 texcoord;

layout(location = 0) out vec4 outColor;
layout(location = 1) out vec4 outNormals;
layout(location = 2) out vec4 outPBR;

void main() {
    float depth = texture(depthtex0, texcoord).r;

    vec4 matLight = texture(colortex2, texcoord);
    int matId = int(round(matLight.b * 255.0));
    if (depth >= 0.9999 && matId != MAT_BEACON) {
        // Preserve the End skybox. If the renderer skips that draw, use
        // world-direction noise so the void still has stationary detail.
        vec3 sky = texture(colortex0, texcoord).rgb;
        if (matId != MAT_SKY) {
            vec3 ray = screenToView(vec3(texcoord, 1.0), gbufferProjectionInverse);
            vec3 dir = viewDirToWorld(safeNormalize(ray), gbufferModelViewInverse);
            float dust = valueNoise3D(dir * 175.0);
            float stars = smoothstep(0.87, 1.0, valueNoise3D(dir * 290.0));
            sky = srgbToLinear(max(fogColor, vec3(0.0))) * 0.65
                + vec3(0.009, 0.004, 0.016) * (0.35 + dust) + vec3(0.19, 0.16, 0.25) * stars;
        }
        outColor = vec4(sky * (1.0 - darknessFactor * 0.75), 1.0);
    } else {
        vec3 albedo = max(texture(colortex0, texcoord).rgb, vec3(0.0));
        vec4 normData = texture(colortex1, texcoord);
        float emission = saturate(texture(colortex3, texcoord).a);
        float blockLight = saturate(matLight.r);

        // Reconstruct Minecraft's vanilla directional face shading (oldLighting = false globally):
        // top = 1.0, north/south (Z) = 0.8, east/west (X) = 0.6, bottom = 0.5
        vec3 worldN = viewDirToWorld(decodeNormal(normData.xy), gbufferModelViewInverse);
        float yShade = worldN.y >= 0.0 ? 1.0 : 0.5;
        float dirShade = worldN.x * worldN.x * 0.6 + worldN.y * worldN.y * yShade + worldN.z * worldN.z * 0.8;

        // Approximate Minecraft's vanilla lightmap falloff: 0.8^(15 - level)
        float bCurve = blockLight > 0.001 ? pow(0.8, 15.0 * (1.0 - blockLight)) : 0.0;
        vec3 ambient = vec3(0.94, 0.86, 1.08) * VANILLA_AMBIENT * END_BRIGHTNESS;
        vec3 light = ambient * mix(0.55, 1.0, dirShade) + bCurve * vec3(1.0, 0.92, 0.80) * dirShade;
        light = mix(light, vec3(1.0), emission);

        vec3 lit = albedo * light;
        // A small violet fill keeps detail in very dark obsidian and dragon texels.
        lit += vec3(0.0016, 0.0011, 0.0025) * (1.0 - emission) * dirShade * END_BRIGHTNESS;
        if (nightVision > 0.001) {
            lit = max(lit, albedo * mix(0.45, 0.85, dirShade) * nightVision);
        }
        lit *= (1.0 - darknessFactor * 0.75);

        outColor = vec4(min(max(lit, vec3(0.0)), vec3(1.0)), 1.0);
    }

    outNormals = vec4(0.5, 0.5, 0.5, 0.5);
    outPBR     = vec4(0.1, 0.04, 0.1, 0.0);
}
