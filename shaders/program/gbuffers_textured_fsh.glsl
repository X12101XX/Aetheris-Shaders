// ==============================================================================
// Aetheris Shaders — Textured / Particles Forward HDR FSH
// Runs after deferred2: blends particles cleanly in linear HDR over the lit scene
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
uniform float alphaTestRef;

in vec2 texcoord;
in vec2 lmcoord;
in vec4 glcolor;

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
    float blockLight = safePow(lmcoord.x, 2.2);
    float lum = luminance(tex.rgb);
    float maxC = maxOf(tex.rgb);
    float sat = (maxC - minOf(tex.rgb)) / max(maxC, 1e-4);

#ifdef DIMENSION_END
    vec3 torchCol = mix(vec3(1.0, 0.90, 0.80), vec3(0.96, 0.74, 0.58), clamp(BLOCKLIGHT_WARMTH * 0.50, 0.0, 1.0)) * 2.5;
    // End has lmcoord.y == 0 everywhere; drive particle lighting directly from End atmosphere
    vec3 lighting = (atm.ambientSky * 0.95 + atm.directColor * 0.45) * INV_PI
                  + torchCol * blockLight
                  + vec3(0.03) * float(END_BRIGHTNESS);
#elif defined(DIMENSION_NETHER)
    vec3 warmTorch = mix(vec3(1.0, 0.72, 0.42), vec3(1.0, 0.54, 0.20), clamp(BLOCKLIGHT_WARMTH * 0.65, 0.0, 1.0));
    vec3 torchCol = mix(warmTorch, vec3(0.58, 0.88, 1.12), atm.netherSoulWeight * 0.16) * 2.5;
    // Keep dark smoke & basalt ash particles crisp atmospheric silver-ash (never muddy brown!)
    float isDarkSmoke = (1.0 - smoothstep(0.10, 0.30, sat)) * (1.0 - smoothstep(0.16, 0.46, lum));
    albedo = mix(albedo, max(albedo, vec3(0.11, 0.11, 0.13)), isDarkSmoke * 0.78);
    vec3 netherAmb = mix(atm.ambientGround, atm.ambientSky, 0.55) + atm.netherKeyCol * 0.28;
    vec3 ashAmb = mix(netherAmb, vec3(luminance(netherAmb)) * vec3(0.92, 0.96, 1.06), isDarkSmoke * 0.68);
    vec3 lighting = ashAmb * (INV_PI * 1.02)
                  + torchCol * blockLight
                  + vec3(0.020) * float(NETHER_BRIGHTNESS);
#else
    float skyLight = safePow(lmcoord.y, 1.35);
    vec3 torchCol = mix(vec3(1.0, 0.72, 0.42), vec3(1.0, 0.54, 0.20), clamp(BLOCKLIGHT_WARMTH * 0.65, 0.0, 1.0)) * 2.5;
    vec3 lighting = (atm.ambientSky * 0.95 + atm.directColor * 0.36) * (skyLight * INV_PI)
                  + torchCol * blockLight
                  + vec3(0.020);
#endif

    // Bright saturated particles (flames, embers, fireflies, dragon breath, portal wisps, spores) bloom vividly
#ifdef FIRE_EFFECTS
    float glowScale = 2.6;
#else
    float glowScale = 1.6;
#endif
    float selfGlow = smoothstep(0.40, 0.88, max(lum, maxC * 0.82)) * smoothstep(0.20, 0.65, sat) * EMISSIVE_INTENSITY * glowScale;
#ifdef DIMENSION_NETHER
#ifdef NETHER_BIOLUMINESCENCE
    // Dreamy bioluminescent sparkle on Nether Crimson/Warped spores, soul wisps & drifting embers
    float sporeSparkle = smoothstep(0.24, 0.68, maxC) * smoothstep(0.28, 0.70, sat) * (1.0 - isDarkSmoke);
    selfGlow = max(selfGlow, sporeSparkle * EMISSIVE_INTENSITY * 1.85);
#endif
#endif

    vec3 finalCol = albedo * lighting + albedo * selfGlow;
    outColor = vec4(max(finalCol, vec3(0.0)), tex.a);
}
