// ==============================================================================
// Aetheris Shaders — Textured / Particles Forward HDR FSH
// Uses 3D Voxel Colored Probe (no hardcoded warm-yellow blocklight!)
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/lighting/voxel.glsl"

uniform sampler2D gtexture;
uniform sampler3D voxelEmitTex;
uniform sampler3D voxelIrradATex;
uniform sampler3D voxelIrradBTex;

uniform mat4 gbufferModelViewInverse;
uniform vec3 cameraPosition;
uniform vec3 sunPosition;
uniform vec3 moonPosition;
uniform vec3 shadowLightPosition;
uniform vec3 fogColor;
uniform float rainStrength;
uniform float thunderStrength;
uniform float alphaTestRef;
uniform int frameCounter;

in vec2 texcoord;
in vec2 lmcoord;
in vec4 glcolor;
in vec3 feetPosOut;

layout(location = 0) out vec4 outColor;

void main() {
    vec4 tex = texture(gtexture, texcoord) * glcolor;
    if (tex.a < max(alphaTestRef, 0.01)) {
        discard;
    }

#ifdef DIMENSION_END
    vec3 endLightView = dot(shadowLightPosition, shadowLightPosition) > 0.01 ? shadowLightPosition : sunPosition;
    vec3 sunDir  = viewDirToWorld(safeNormalize(endLightView), gbufferModelViewInverse);
#else
    vec3 sunDir  = viewDirToWorld(safeNormalize(sunPosition), gbufferModelViewInverse);
#endif
    vec3 moonDir = viewDirToWorld(safeNormalize(moonPosition), gbufferModelViewInverse);
    AtmosphereParams atm = computeAtmosphereParams(sunDir, moonDir, rainStrength, thunderStrength);
    atm = applyNetherBiomeMood(atm, fogColor);

    vec3 albedo = srgbToLinear(tex.rgb);
    float lum = luminance(tex.rgb);
    float maxC = maxOf(tex.rgb);
    float sat = (maxC - minOf(tex.rgb)) / max(maxC, 1e-4);

    // Sample true 3D ray-traced colored light at particle world position
    vec3 voxelProbe = ((frameCounter & 1) == 0)
        ? sampleVoxelColoredProbe(voxelEmitTex, voxelIrradATex, feetPosOut, cameraPosition)
        : sampleVoxelColoredProbe(voxelEmitTex, voxelIrradBTex, feetPosOut, cameraPosition);

#ifdef DIMENSION_END
    vec3 lighting = (atm.ambientSky * 0.95 + atm.directColor * 0.45) * INV_PI
                  + voxelProbe * 0.85
                  + vec3(0.008, 0.012, 0.020) * float(END_BRIGHTNESS);
#elif defined(DIMENSION_NETHER)
    float isDarkSmoke = (1.0 - smoothstep(0.10, 0.30, sat)) * (1.0 - smoothstep(0.16, 0.46, lum));
    albedo = mix(albedo, max(albedo, vec3(0.09, 0.09, 0.11)), isDarkSmoke * 0.72);
    vec3 netherAmb = mix(atm.ambientGround, atm.ambientSky, 0.55) + atm.netherKeyCol * 0.22;
    vec3 ashAmb = mix(netherAmb, vec3(luminance(netherAmb)) * vec3(0.92, 0.96, 1.06), isDarkSmoke * 0.65);
    vec3 lighting = ashAmb * (INV_PI * 0.85)
                  + voxelProbe * 0.92
                  + vec3(0.006) * float(NETHER_BRIGHTNESS);
#else
    float skyLight = safePow(lmcoord.y, 1.35);
    vec3 lighting = (atm.ambientSky * 0.95 + atm.directColor * 0.36) * (skyLight * INV_PI)
                  + voxelProbe * 0.90
                  + vec3(0.005);
#endif

    float emScale = 0.65 + 0.35 * EMISSIVE_INTENSITY;
#ifdef FIRE_EFFECTS
    float glowScale = 1.85;
#else
    float glowScale = 1.25;
#endif
    float glowMask = smoothstep(0.36, 0.90, lum) * smoothstep(0.20, 0.65, sat);
    float selfGlow = glowMask * emScale * glowScale;
#ifdef DIMENSION_NETHER
#ifdef NETHER_BIOLUMINESCENCE
    float sporeSparkle = smoothstep(0.24, 0.68, maxC) * smoothstep(0.28, 0.70, sat) * (1.0 - isDarkSmoke);
    selfGlow = max(selfGlow, sporeSparkle * emScale * 1.65);
#endif
#endif

    vec3 finalCol = albedo * lighting * mix(1.0, 0.35, glowMask) + albedo * selfGlow;
    outColor = vec4(max(finalCol, vec3(0.0)), tex.a);
}
