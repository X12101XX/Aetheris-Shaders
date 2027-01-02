// ==============================================================================
// Aetheris Shaders — Translucent First-Person Hand Forward HDR FSH
// Uses 3D Voxel Colored Probe at camera position (no warm-yellow hardcode!)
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
uniform float frameTimeCounter;
uniform float rainStrength;
uniform float thunderStrength;
uniform int frameCounter;
#ifdef HANDHELD_LIGHT
uniform int heldItemId;
uniform int heldItemId2;
uniform int heldBlockLightValue;
uniform int heldBlockLightValue2;
#endif

in vec2 texcoord;
in vec2 lmcoord;
in vec4 glcolor;
in vec3 viewNormal;

layout(location = 0) out vec4 outColor;
layout(location = 1) out vec4 outHandMaterial;

void main() {
    vec4 texSample = texture(gtexture, texcoord);
    if (texSample.a < 0.02) discard;
    vec3 texRgb = texSample.rgb * glcolor.rgb;
    float alpha = texSample.a;

#ifdef DIMENSION_END
    vec3 endLightView = dot(shadowLightPosition, shadowLightPosition) > 0.01 ? shadowLightPosition : sunPosition;
    vec3 sunDir  = viewDirToWorld(safeNormalize(endLightView), gbufferModelViewInverse);
#else
    vec3 sunDir  = viewDirToWorld(safeNormalize(sunPosition), gbufferModelViewInverse);
#endif
    vec3 moonDir = viewDirToWorld(safeNormalize(moonPosition), gbufferModelViewInverse);
    AtmosphereParams atm = computeAtmosphereParams(sunDir, moonDir, rainStrength, thunderStrength);
    atm = applyNetherBiomeMood(atm, fogColor);

    vec3 vN = safeNormalize(viewNormal);
    vec3 worldN = viewDirToWorld(vN, gbufferModelViewInverse);
    float hemiUp = worldN.y * 0.5 + 0.5;
    vec3 hemi = mix(atm.ambientGround, atm.ambientSky, hemiUp);
    vec3 albedo = srgbToLinear(texRgb);

    vec3 voxelProbe = ((frameCounter & 1) == 0)
        ? sampleVoxelColoredProbe(voxelEmitTex, voxelIrradATex, vec3(0.0), cameraPosition)
        : sampleVoxelColoredProbe(voxelEmitTex, voxelIrradBTex, vec3(0.0), cameraPosition);
#ifdef HANDHELD_LIGHT
    voxelProbe += heldLightColor(heldItemId, heldBlockLightValue, heldItemId2, heldBlockLightValue2)
                * (float(max(heldBlockLightValue, heldBlockLightValue2)) / 15.0 * 0.55 * INV_PI);
#endif

#ifdef DIMENSION_NETHER
    float ndKey = saturate(dot(worldN, atm.lightDir) * 0.65 + 0.35);
    float ndRim = saturate(dot(worldN, safeNormalize(vec3(-0.62, 0.36, -0.70))) * 0.65 + 0.35);
    vec3 lighting = (hemi * 0.52 + atm.netherKeyCol * 0.36 * ndKey + atm.netherRimCol * 0.18 * ndRim) * INV_PI
                  + voxelProbe * 0.85
                  + vec3(0.008) * float(NETHER_BRIGHTNESS);
    vec3 rimEnv = mix(atm.netherRimCol, atm.netherKeyCol, 0.5) * 0.25 + voxelProbe * 0.18;
#elif defined(DIMENSION_END)
    float ndl = saturate(dot(worldN, atm.lightDir) * 0.75 + 0.25);
    vec3 lighting = (hemi * 1.10 + atm.directColor * ndl * 0.78) * INV_PI
                  + voxelProbe * 0.85
                  + vec3(0.010, 0.015, 0.024) * float(END_BRIGHTNESS);
    vec3 rimEnv = atm.ambientSky * 0.52;
#ifdef END_BLACKHOLE
    vec3 bhDir = getEndBlackHoleDir(frameTimeCounter);
    float bhAlign = saturate(dot(worldN, bhDir) * 0.5 + 0.5);
    vec3 bhRimCol = mix(vec3(0.32, 0.48, 0.68), vec3(0.95, 0.84, 0.66), safePow(bhAlign, 2.2));
    rimEnv += bhRimCol * bhAlign * float(END_BRIGHTNESS) * 0.34;
#endif
#else
    float skyVis = safePow(lmcoord.y, 1.35);
    float ndl = saturate(dot(worldN, atm.lightDir));
    vec3 lighting = (hemi + atm.directColor * ndl * 0.78) * (skyVis * INV_PI)
                  + voxelProbe * 0.88
                  + vec3(0.006);
    vec3 rimEnv = atm.ambientSky * skyVis * 0.42 + voxelProbe * 0.15;
#endif

    float fresnel = 0.05 + 0.95 * pow5(saturate(1.0 - abs(vN.z)));
    vec3 finalCol = albedo * lighting + rimEnv * fresnel * 0.55;

    outHandMaterial = vec4(lmcoord, float(MAT_HAND_TRANSLUCENT) / 255.0, 1.0);
    outColor = vec4(max(finalCol, vec3(0.0)), alpha);
}
