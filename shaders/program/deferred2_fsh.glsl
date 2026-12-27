// ==============================================================================
// Aetheris Shaders — Deferred Pass 2 FSH
// Hybrid World-Space Ray-Traced Reflections (Shadow Volume RT) + Optional SSR
// Fast-Path Acceleration + Short-Range Screen-Space Color Bounce + Sky/Cloud IBL
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/atmosphere/clouds.glsl"
#include "/lib/lighting/pbr.glsl"
#include "/lib/water/water.glsl"
#include "/lib/lighting/raytrace.glsl"

uniform sampler2D colortex0;
uniform sampler2D colortex1;
uniform sampler2D colortex2;
uniform sampler2D colortex3;
uniform sampler2D depthtex0;
uniform sampler2D shadowtex1;
uniform sampler2D shadowcolor0;
uniform sampler2D shadowcolor1;

uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform mat4 shadowModelView;
uniform mat4 shadowModelViewInverse;
uniform mat4 shadowProjection;
uniform mat4 shadowProjectionInverse;

uniform vec3 cameraPosition;
uniform vec3 sunPosition;
uniform vec3 moonPosition;
uniform vec3 shadowLightPosition;
uniform vec3 fogColor;
uniform float frameTimeCounter;
uniform float rainStrength;
uniform float thunderStrength;
uniform int frameCounter;
uniform int moonPhase;

in vec2 texcoord;

layout(location = 0) out vec4 outColor;

void main() {
    mat4 shadowView = stableShadowView(shadowModelView, shadowProjection, cameraPosition,
                                       float(shadowMapResolution));
    mat4 shadowInv = stableShadowInverse(shadowModelView, shadowView, shadowModelViewInverse);
    vec4 scene = texture(colortex0, texcoord);
    vec3 color = scene.rgb;
    float depth = texture(depthtex0, texcoord).r;
    vec4 normEnc = texture(colortex1, texcoord);

    // Precompute normal derivatives in uniform control flow (before any early return)
    vec3 viewN    = decodeNormal(normEnc.xy);
    vec3 viewGeoN = decodeNormal(normEnc.zw);
    vec3 worldN    = viewDirToWorld(viewN, gbufferModelViewInverse);
    vec3 worldGeoN = viewDirToWorld(viewGeoN, gbufferModelViewInverse);
    vec3 dNdx = dFdx(worldN);
    vec3 dNdy = dFdy(worldN);
    float normalVar = dot(dNdx, dNdx) + dot(dNdy, dNdy);

    // Skip sky and first-person hand (strict HAND_DEPTH_THRESHOLD = 0.565!)
    if (depth >= 0.9999 || isHandDepth(depth)) {
        outColor = scene;
        return;
    }

    vec4 matLight = texture(colortex2, texcoord);
    int  matId    = int(floor(matLight.b * 255.0 + 0.5));
    if (matId == MAT_HAND || matId == MAT_FIRE || matId == MAT_SOUL_FIRE || matId == MAT_LIGHTNING) {
        outColor = scene;
        return;
    }

    vec4 pbrRaw = texture(colortex3, texcoord);
    float smoothness = pbrRaw.r;
    float blockLight = matLight.r;
    float skyLight   = matLight.g;

    vec2 jitterUV = rasterJitterUV(frameCounter, textureSize(depthtex0, 0));
    vec3 viewPos = screenToView(vec3(texcoord - jitterUV, depth), gbufferProjectionInverse);
    vec3 feetPos = viewToFeet(viewPos, gbufferModelViewInverse);
    float viewDist = length(feetPos);
    vec3 viewDir = safeNormalize(viewPos);

    // Distance-damped specular roughness prevents distant terrain reflection shimmer from the sky
    float baseRoughness = clamp(sq(1.0 - smoothness), 0.015, 1.0);
    float roughness = applySpecularAAFromVariance(baseRoughness, normalVar, viewDist);
    float effSmooth = saturate(1.0 - sqrt(roughness));

    // Fast skip for matte/rough surfaces (only runs reflection rays on glossy/wet/metal/obsidian blocks)
    if (effSmooth < 0.36 || (matId == MAT_SNOW && effSmooth <= 0.41)) {
        outColor = scene;
        return;
    }

    vec3 viewRefl  = reflect(viewDir, viewN);
    vec3 worldRefl = viewDirToWorld(viewRefl, gbufferModelViewInverse);
    // Guard against bump-mapped reflection rays dipping below the geometric surface plane (prevents self-hits!)
    float reflAboveGeo = dot(worldRefl, worldGeoN);
    if (reflAboveGeo < 0.03) {
        worldRefl = safeNormalize(worldRefl + worldGeoN * (0.03 - reflAboveGeo));
        viewRefl  = worldDirToView(worldRefl, gbufferModelView);
    }

    float NdotV = max(dot(viewN, -viewDir), 0.001);
    float maxCol = maxOf(color);
    vec3 chromTint = color / max(maxCol, 0.004);
    vec3 metalTint = mix(vec3(0.55), clamp(chromTint, vec3(0.08), vec3(1.0)), smoothstep(0.004, 0.08, maxCol));
    vec3 safeTint  = (pbrRaw.g >= (229.5 / 255.0))
        ? metalTint * mix(0.45, 0.96, effSmooth)
        : clamp(color / max(maxCol, 1.0), vec3(0.04), vec3(1.0));
    MaterialPBR mat = unpackMaterial(safeTint, pbrRaw, matId);
    vec3 F0 = computeF0(mat);
    vec3 fresnel = fresnelSchlickRoughness(NdotV, F0, roughness);

    // Smoothly ramp reflections from semi-gloss stone to mirror puddles & metals
    float reflWeight = smoothstep(0.36, 0.82, effSmooth);
    float ssrWeight = screenReflectionWeight(viewDist);

    // --------------------------------------------------------------------------
    // Hybrid Ray-Traced Reflection Architecture:
    // 1) Optional SSR fast-path (SSR_REFLECTIONS) captures crisp on-screen detail & emissives
    // 2) World-Space 3D Ray-Traced Reflections (RT_REFLECTIONS) trace off-screen walls,
    //    trees, mountains & rooms via the 3D Shadow Volume — fixing screen-edge holes
    //    and weird sky-leaks on Obsidian & polished blocks!
    // 3) Analytic Sky + 3D Volumetric/Planar Clouds IBL for open-sky rays (indoor-gated!)
    // --------------------------------------------------------------------------
    vec4 ssr = vec4(0.0);
#ifdef SSR_REFLECTIONS
    if (ssrWeight > 0.0) {
        ssr = traceSSR(colortex0, depthtex0, colortex2, viewPos, viewGeoN, viewRefl, gbufferProjection, gbufferProjectionInverse, jitterUV);
        ssr.a *= ssrWeight;
    }
#endif

    vec3 envFallback = vec3(0.0);
    if (ssr.a < 0.995) {
#ifdef DIMENSION_END
        vec3 endShadowVec = dot(shadowLightPosition, shadowLightPosition) > 0.01 ? shadowLightPosition : sunPosition;
        vec3 sunDir  = viewDirToWorld(safeNormalize(endShadowVec), gbufferModelViewInverse);
#else
        vec3 sunDir  = viewDirToWorld(safeNormalize(sunPosition), gbufferModelViewInverse);
#endif
        vec3 moonDir = viewDirToWorld(safeNormalize(moonPosition), gbufferModelViewInverse);
        AtmosphereParams atm = computeAtmosphereParams(sunDir, moonDir, rainStrength, thunderStrength);
        atm = applyNetherBiomeMood(atm, fogColor);

        // Step 2: World-Space 3D Shadow-Volume Ray Tracing (off-screen & behind-camera geometry!)
        vec4 worldRT = vec4(0.0);
#ifdef RT_REFLECTIONS
        worldRT = traceWorldShadowReflection(
            shadowtex1, shadowcolor0, shadowcolor1,
            feetPos, worldGeoN, worldRefl, atm,
            shadowView, shadowProjection, shadowProjectionInverse, shadowInv, viewDist
        );
#endif

        // Step 3: Analytical Sky + Cloud IBL strictly gated by skyLight so indoor Obsidian stays natural!
        vec3 skyFallback = vec3(0.0);
        if (worldRT.a < 0.995) {
#ifdef DIMENSION_NETHER
            vec3 netherSky = computeSkyColor(worldRefl, atm, frameTimeCounter, moonPhase, false);
            float reflUp = worldRefl.y * 0.5 + 0.5;
            vec3 cavernAmbRad = mix(atm.ambientGround * 0.55, atm.ambientSky * 0.48, smoothstep(0.18, 0.82, reflUp)) * INV_PI;
            skyFallback = max(netherSky, cavernAmbRad) * (0.72 + 0.28 * blockLight)
                        + vec3(1.0, 0.55, 0.20) * safePow(blockLight, 2.0) * 0.45;
#elif defined(DIMENSION_END)
            vec3 endSky = min(computeSkyColor(worldRefl, atm, frameTimeCounter, moonPhase, effSmooth > 0.62), vec3(2.2));
            float reflUp = worldRefl.y * 0.5 + 0.5;
            vec3 endBounce = mix(atm.ambientGround * 0.52, atm.ambientSky * 0.64, reflUp) * INV_PI;
            skyFallback = max(endSky, endBounce) + vec3(1.0, 0.66, 0.38) * safePow(blockLight, 2.1) * 0.36;
#else
            // Smooth indoor sky occlusion: blocks in enclosed caves/rooms never reflect bright blue sky!
            float skyVis = safePow(saturate(skyLight), 1.95);
            // Grazing downward reflection rays on vertical walls (like Obsidian portals!) see ground bounce, not sky
            float upMask = smoothstep(-0.18, 0.22, worldRefl.y);
            bool showCelestials = effSmooth > 0.88;
            vec3 skyRefl = computeSkyColor(worldRefl, atm, frameTimeCounter, moonPhase, showCelestials);
            if (ssrWeight > 0.0 && worldRefl.y > 0.015 && skyVis > 0.08 && effSmooth > 0.65) {
                vec3 worldPos = feetPos + cameraPosition;
                vec4 reflClouds = renderFastCloudReflection(worldRefl, worldPos, atm, frameTimeCounter) * ssrWeight;
                skyRefl = skyRefl * (1.0 - reflClouds.a) + reflClouds.rgb;
            }
            // Roughness-aware horizon softening: semi-glossy Obsidian gets soft ambient sheen instead of sharp blue sky
            vec3 softSky = mix(atm.ambientSky * INV_PI * 1.15, skyRefl, smoothstep(0.45, 0.90, effSmooth));
            vec3 groundBounce = atm.ambientGround * INV_PI * mix(0.42, 0.92, skyVis);
            skyFallback = mix(groundBounce, softSky * skyVis + groundBounce * (1.0 - skyVis), upMask)
                        + vec3(1.0, 0.58, 0.22) * safePow(blockLight, 2.0) * 0.38 * (1.0 - skyVis * 0.55);
#endif
        }

        envFallback = mix(skyFallback, worldRT.rgb, worldRT.a);
    }

    vec3 reflRadiance = mix(envFallback, ssr.rgb, ssr.a);
    // Physically modulate reflection intensity by smoothness & protect dark obsidian depth
    reflRadiance *= mix(0.46, 1.0, effSmooth);
    if (matId == MAT_POLISHED && pbrRaw.g < (229.5 / 255.0)) {
        // Keep polished stone & Obsidian rich and grounded rather than washed out
        reflRadiance *= 0.82;
    }

    float emitProtect = 1.0 - saturate(mat.emission) * 0.88;
    float mirrorBoost = mix(0.84, 0.98, smoothstep(0.82, 0.96, effSmooth));
    vec3 finalCol = mix(color, reflRadiance, saturate(fresnel * reflWeight * mirrorBoost * emitProtect));
    outColor = vec4(max(finalCol, vec3(0.0)), scene.a);
}
