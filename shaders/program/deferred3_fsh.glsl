// ==============================================================================
// Aetheris Shaders — Deferred Pass 3 FSH
// C1-Windowed Near-Field Indirect Colored Bounce GI (SSGI) + Hybrid World-Space
// Ray-Traced Reflections (Shadow Volume RT) + Optional SSR Fast-Path Acceleration
// + Exact True-Albedo PBR Fresnel & Sky/Cavern IBL + colortex7 Translucent Clear
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/lighting/pbr.glsl"
#include "/lib/water/water.glsl"
#ifndef DIMENSION_NETHER
#include "/lib/atmosphere/clouds.glsl"
#include "/lib/lighting/raytrace.glsl"
#endif

uniform sampler2D colortex0; // Fully lit HDR scene (incl. 3D colored lights) from deferred2
uniform sampler2D colortex1; // Encoded view surface & geometric normals
uniform sampler2D colortex2; // blockLight, skyLight, matId/255, vanillaAO
uniform sampler2D colortex3; // smoothness, f0, poroSSS, emission
uniform sampler2D colortex6; // True linear albedo RGB + combinedAO A from deferred2
uniform sampler2D depthtex0;
#ifndef DIMENSION_NETHER
uniform sampler2D shadowtex1;
uniform sampler2D shadowcolor0;
uniform sampler2D shadowcolor1;
#endif

uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
#ifndef DIMENSION_NETHER
uniform mat4 shadowModelView;
uniform mat4 shadowModelViewInverse;
uniform mat4 shadowProjection;
uniform mat4 shadowProjectionInverse;
#endif

uniform vec3 cameraPosition;
uniform vec3 sunPosition;
uniform vec3 moonPosition;
uniform vec3 shadowLightPosition;
uniform vec3 fogColor;
uniform float frameTimeCounter;
uniform float rainStrength;
uniform float thunderStrength;
uniform float viewWidth;
uniform float viewHeight;
uniform int frameCounter;
uniform int moonPhase;

in vec2 texcoord;

layout(location = 0) out vec4 outColor;
layout(location = 1) out vec4 outClearTrans;

// ------------------------------------------------------------------------------
// Near-Field Indirect Colored Diffuse Bounce GI (non-emissive sunlit/lit surfaces)
// Uses C1-continuous radial disk & 3D distance windows so bounce GI glides
// smoothly to zero without any outer search-radius ring or cutoff!
// ------------------------------------------------------------------------------
void evaluateScreenSpaceBounceGI(
    vec2 uv,
    vec3 viewPos,
    vec3 viewN,
    MaterialPBR mat,
    float combinedAO,
    float dither,
    inout vec3 color
) {
#ifdef RT_GI
    float dist = max(-viewPos.z, 0.25);
    if (dist > 64.0) return;

    float distFade = 1.0 - smoothstep(40.0, 64.0, dist);
    float aspect = viewHeight / max(viewWidth, 1.0);
    float projR = clamp(6.0 * gbufferProjection[1][1] / dist, 0.035, 0.28);
    vec2 radiusUV = vec2(projR * aspect, projR);

    const int GI_TAPS = 10;
    const float MAX_D2 = 36.0;
    float rot = dither * TAU;

    vec3  bounceAccum = vec3(0.0);
    float bounceW     = 0.0;

    for (int i = 0; i < GI_TAPS; i++) {
        vec2 disk = vogelDiskSample(i, GI_TAPS, rot);
        float rNorm = length(disk);
        vec2 sampleUV = uv + disk * (0.18 + 0.82 * rNorm) * radiusUV;
        if (sampleUV.x < 0.003 || sampleUV.x > 0.997 || sampleUV.y < 0.003 || sampleUV.y > 0.997) {
            continue;
        }

        float td = texture(depthtex0, sampleUV).r;
        if (td >= 0.9998 || isHandDepth(td)) continue;

        vec4 tapML  = texture(colortex2, sampleUV);
        int  tapMat = int(floor(tapML.b * 255.0 + 0.5));
        float tapEmit = texture(colortex3, sampleUV).a;
        bool isEmitter = (tapEmit > 0.08)
            || (tapMat == MAT_FIRE) || (tapMat == MAT_SOUL_FIRE) || (tapMat == MAT_LAVA)
            || (tapMat == MAT_EMISSIVE_WARM) || (tapMat == MAT_EMISSIVE_COOL)
            || (tapMat == MAT_EMISSIVE_MAGIC) || (tapMat == MAT_NETHER_VEINS)
            || (tapMat == MAT_LIGHTNING);
        // Direct colored emitters are already evaluated in Pass 1+2 without noise or borders!
        if (isEmitter) continue;

        vec3 tapView = screenToView(vec3(sampleUV, td), gbufferProjectionInverse);
        vec3 toTap   = tapView - viewPos;
        float d2     = dot(toTap, toTap);
        if (d2 < 0.08 || d2 >= MAX_D2) continue;

        vec3 dirToTap = toTap * inversesqrt(d2);
        float cosRecv = dot(viewN, dirToTap);
        if (cosRecv <= 0.02) continue;

        vec3 tapRad = max(texture(colortex0, sampleUV).rgb, vec3(0.0));
        if (maxOf(tapRad) < 0.14) continue;

        vec3 tapN = decodeNormal(texture(colortex1, sampleUV).zw);
        float cosEmit = max(dot(tapN, -dirToTap), 0.0);
        if (cosEmit <= 0.02) continue;

        // Smooth C1 radial & 3D distance windows vanish cleanly at outer boundaries
        float wDisk = sq(1.0 - rNorm * rNorm);
        float w3D   = sq(1.0 - d2 / MAX_D2);
        vec3 safeBounce = min(tapRad, vec3(3.2));
        float bL = luminance(safeBounce);
        vec3 vividBounce = max(mix(vec3(bL), safeBounce, 1.34), vec3(0.0));
        float geom = (cosRecv * cosEmit * wDisk * w3D) / (d2 + 0.85);
        bounceAccum += vividBounce * geom;
        bounceW += wDisk;
    }

    if (bounceW > 0.002) {
        vec3 kD = (1.0 - mat.metallic * 0.85) * mat.albedo * INV_PI;
        float giAO = mix(0.42, 1.0, combinedAO);
        vec3 nearBounce = (bounceAccum / max(bounceW, 0.35)) * (2.85 * float(RT_GI_STRENGTH) * distFade);
        nearBounce = min(nearBounce, vec3(2.2));
        color += kD * nearBounce * giAO;
    }
#endif
}

void main() {
    outClearTrans = vec4(0.0);
#ifndef DIMENSION_NETHER
    mat4 shadowView = stableShadowView(shadowModelView, shadowProjection, cameraPosition,
                                       float(shadowMapResolution));
    mat4 shadowInv = stableShadowInverse(shadowModelView, shadowView, shadowModelViewInverse);
#endif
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
    if (matId == MAT_HAND || matId == MAT_FIRE || matId == MAT_SOUL_FIRE || matId == MAT_LAVA || matId == MAT_LIGHTNING) {
        outColor = scene;
        return;
    }

    vec4 pbrRaw = texture(colortex3, texcoord);
    vec4 albAO  = texture(colortex6, texcoord);
    vec3 trueAlbedo = max(albAO.rgb, vec3(0.0));
    float combinedAO = saturate(albAO.a);

    float smoothness = pbrRaw.r;
    float blockLight = matLight.r;
    float skyLight   = matLight.g;

    vec2 jitterUV = rasterJitterUV(frameCounter, textureSize(depthtex0, 0));
    vec3 viewPos = screenToView(vec3(texcoord - jitterUV, depth), gbufferProjectionInverse);
    vec3 feetPos = viewToFeet(viewPos, gbufferModelViewInverse);
    float viewDist = length(feetPos);
    vec3 viewDir = safeNormalize(viewPos);

    // Distance-damped specular roughness prevents distant terrain reflection shimmer
    float baseRoughness = clamp(sq(1.0 - smoothness), 0.015, 1.0);
    float roughness = applySpecularAAFromVariance(baseRoughness, normalVar, viewDist);
    float effSmooth = saturate(1.0 - sqrt(roughness));

    MaterialPBR mat = unpackMaterial(trueAlbedo, pbrRaw, matId);
    vec3 F0 = computeF0(mat);
    float dither = ignTemporal(gl_FragCoord.xy, frameCounter);

    // --------------------------------------------------------------------------
    // 1. Smooth Near-Field Indirect Colored Diffuse Bounce GI (Non-Emissive Blocks)
    // --------------------------------------------------------------------------
    if (mat.emission < 0.35) {
        evaluateScreenSpaceBounceGI(texcoord, viewPos, viewN, mat, combinedAO, dither, color);
    }

    // Fast skip reflections for matte/rough surfaces (only trace rays on glossy/wet/metal/obsidian blocks)
    if (effSmooth < 0.36 || (matId == MAT_SNOW && effSmooth <= 0.41)) {
        outColor = vec4(max(color, vec3(0.0)), scene.a);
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
    vec3 fresnel = fresnelSchlickRoughness(NdotV, F0, roughness);

    // Smoothly ramp reflections from semi-gloss stone to mirror puddles & metals
    float reflWeight = smoothstep(0.36, 0.82, effSmooth);
    float ssrWeight = screenReflectionWeight(viewDist);

    // --------------------------------------------------------------------------
    // 2. Hybrid Ray-Traced Reflection Architecture:
    //    1) Optional SSR fast-path (SSR_REFLECTIONS) captures crisp on-screen detail & colored lights
    //    2) World-Space 3D Ray-Traced Reflections (RT_REFLECTIONS) trace off-screen walls,
    //       trees, mountains & rooms via the 3D Shadow Volume
    //    3) Analytical Sky + Cloud / Cavern IBL strictly gated by skyLight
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
#ifndef DIMENSION_NETHER
#ifdef RT_REFLECTIONS
        worldRT = traceWorldShadowReflection(
            shadowtex1, shadowcolor0, shadowcolor1,
            feetPos, worldGeoN, worldRefl, atm,
            shadowView, shadowProjection, shadowProjectionInverse, shadowInv, viewDist
        );
#endif
#endif

        // Step 3: Analytical Sky + Cloud IBL strictly gated by skyLight so indoor Obsidian stays grounded!
        vec3 skyFallback = vec3(0.0);
        if (worldRT.a < 0.995) {
#ifdef DIMENSION_NETHER
            vec3 worldPos = feetPos + cameraPosition;
            float lavaProx = exp(-max(worldPos.y - 31.0, 0.0) * 0.034) * smoothstep(130.0, 118.0, worldPos.y);
            vec3 netherSky = computeSkyColor(worldRefl, atm, frameTimeCounter, moonPhase, effSmooth > 0.72);
            float reflUp = smoothstep(-0.35, 0.45, worldRefl.y);
            vec3 lavaSeaRefl = atm.netherLavaGlow * (0.08 + 0.28 * lavaProx) + atm.ambientGround * 0.14 * INV_PI;
            vec3 upperCavern = max(netherSky, atm.ambientSky * 0.30 * INV_PI);
            vec3 blTint = mix(vec3(1.0, 0.56, 0.20), vec3(0.56, 0.84, 1.05), atm.netherSoulWeight * 0.18);
            skyFallback = mix(lavaSeaRefl, upperCavern, reflUp) * (0.72 + 0.28 * blockLight)
                        + blTint * safePow(blockLight, 2.0) * 0.45;
#elif defined(DIMENSION_END)
            vec3 endSky = min(computeSkyColor(worldRefl, atm, frameTimeCounter, moonPhase, effSmooth > 0.62), vec3(2.2));
            float reflUp = worldRefl.y * 0.5 + 0.5;
            vec3 endBounce = mix(atm.ambientGround * 0.46, atm.ambientSky * 0.58, reflUp) * INV_PI;
            skyFallback = max(endSky, endBounce) + vec3(1.0, 0.66, 0.38) * safePow(blockLight, 2.1) * 0.36;
#else
            // Smooth indoor sky occlusion: blocks in enclosed caves/rooms never reflect bright blue sky!
            float skyVis = safePow(saturate(skyLight), 1.95);
            float upMask = smoothstep(-0.18, 0.22, worldRefl.y);
            bool showCelestials = effSmooth > 0.88;
            vec3 skyRefl = computeSkyColor(worldRefl, atm, frameTimeCounter, moonPhase, showCelestials);
            if (ssrWeight > 0.0 && worldRefl.y > 0.015 && skyVis > 0.08 && effSmooth > 0.65) {
                vec3 worldPos = feetPos + cameraPosition;
                vec4 reflClouds = renderFastCloudReflection(worldRefl, worldPos, atm, frameTimeCounter) * ssrWeight;
                skyRefl = skyRefl * (1.0 - reflClouds.a) + reflClouds.rgb;
            }
            vec3 softSky = mix(atm.ambientSky * INV_PI * 1.10, skyRefl, smoothstep(0.45, 0.90, effSmooth));
            vec3 groundBounce = atm.ambientGround * INV_PI * mix(0.26, 0.85, skyVis);
            skyFallback = mix(groundBounce, softSky * skyVis + groundBounce * (1.0 - skyVis), upMask)
                        + vec3(1.0, 0.58, 0.22) * safePow(blockLight, 2.0) * 0.38 * (1.0 - skyVis * 0.55);
#endif
        }

        envFallback = mix(skyFallback, worldRT.rgb, worldRT.a);
    }

    vec3 reflRadiance = mix(envFallback, ssr.rgb, ssr.a);
    // Physically modulate reflection intensity by smoothness; crisp RT/SSR reflections shine cleanly in darker scenes
    reflRadiance *= mix(0.54, 1.0, effSmooth);
    if (matId == MAT_POLISHED && pbrRaw.g < (229.5 / 255.0)) {
        reflRadiance *= 0.88;
    }

    float emitProtect = 1.0 - saturate(mat.emission) * 0.88;
    float mirrorBoost = mix(0.88, 0.99, smoothstep(0.82, 0.96, effSmooth));
    vec3 finalCol = mix(color, reflRadiance, saturate(fresnel * reflWeight * mirrorBoost * emitProtect));
    outColor = vec4(max(finalCol, vec3(0.0)), scene.a);
}
