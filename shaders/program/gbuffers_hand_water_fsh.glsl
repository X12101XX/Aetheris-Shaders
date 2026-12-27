// ==============================================================================
// Aetheris Shaders — Translucent First-Person Hand Forward HDR FSH
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/atmosphere/sky.glsl"

uniform sampler2D gtexture;
uniform mat4 gbufferModelViewInverse;
uniform vec3 sunPosition;
uniform vec3 moonPosition;
uniform vec3 shadowLightPosition;
uniform vec3 fogColor;
uniform float rainStrength;
uniform float thunderStrength;

in vec2 texcoord;
in vec2 lmcoord;
in vec4 glcolor;
in vec3 viewNormal;

layout(location = 0) out vec4 outColor;

void main() {
    vec4 texSample = texture(gtexture, texcoord);
    // With separateAo = true, glcolor.a holds vanilla AO rather than translucency — keep texSample.a pure!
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
    float blockLight = safePow(lmcoord.x, 2.0);

#ifdef DIMENSION_NETHER
    vec3 warmTorch = mix(vec3(1.0, 0.72, 0.42), vec3(1.0, 0.54, 0.20), clamp(BLOCKLIGHT_WARMTH * 0.65, 0.0, 1.0));
    vec3 torchCol = mix(warmTorch, vec3(0.58, 0.88, 1.12), atm.netherSoulWeight * 0.16) * 2.2;
    float ndKey = saturate(dot(worldN, atm.lightDir) * 0.65 + 0.35);
    float ndRim = saturate(dot(worldN, safeNormalize(vec3(-0.62, 0.36, -0.70))) * 0.65 + 0.35);
    vec3 lighting = (hemi * 0.78 + atm.netherKeyCol * 0.68 * ndKey + atm.netherRimCol * 0.32 * ndRim) * INV_PI
                  + torchCol * blockLight
                  + vec3(0.020) * float(NETHER_BRIGHTNESS);
    vec3 rimEnv = mix(atm.netherRimCol, atm.netherKeyCol, 0.5) * 0.28 + atm.netherLavaGlow * 0.14;
#elif defined(DIMENSION_END)
    vec3 torchCol = mix(vec3(1.0, 0.90, 0.80), vec3(0.96, 0.74, 0.58), clamp(BLOCKLIGHT_WARMTH * 0.50, 0.0, 1.0)) * 2.2;
    float ndl = saturate(dot(worldN, atm.lightDir) * 0.75 + 0.25);
    vec3 lighting = (hemi * 1.10 + atm.directColor * ndl * 0.78) * INV_PI
                  + torchCol * blockLight
                  + vec3(0.035) * float(END_BRIGHTNESS);
    vec3 rimEnv = atm.ambientSky * 0.52;
#ifdef END_BLACKHOLE
    rimEnv += vec3(0.54, 0.44, 0.76) * saturate(dot(worldN, getEndBlackHoleDir()) * 0.5 + 0.5) * float(END_BRIGHTNESS) * 0.35;
#endif
#else
    vec3 torchCol = mix(vec3(1.0, 0.72, 0.42), vec3(1.0, 0.54, 0.20), clamp(BLOCKLIGHT_WARMTH * 0.65, 0.0, 1.0)) * 2.2;
    float skyVis = safePow(lmcoord.y, 1.35);
    float ndl = saturate(dot(worldN, atm.lightDir));
    vec3 lighting = (hemi + atm.directColor * ndl * 0.78) * (skyVis * INV_PI)
                  + torchCol * blockLight
                  + vec3(0.020);
    vec3 rimEnv = atm.ambientSky * skyVis * 0.42 + vec3(0.03);
#endif

    // Subtle crystalline Fresnel rim highlight for held glass, ice & slime blocks
    float fresnel = 0.05 + 0.95 * pow5(saturate(1.0 - abs(vN.z)));
    vec3 finalCol = albedo * lighting + rimEnv * fresnel * 0.55;

    outColor = vec4(max(finalCol, vec3(0.0)), alpha);
}
