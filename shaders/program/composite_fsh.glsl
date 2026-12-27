// ==============================================================================
// Aetheris Shaders — Composite Pass 0 FSH
// Biome-Specific Physical Water (Beer-Lambert, Refraction, Hybrid RT+SSR, Delicate
// Shoreline Contact, Snell's Window) + Translucent Ice, Stained Glass, Slime & Portals
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/lighting/pbr.glsl"
#include "/lib/lighting/voxel.glsl"
#include "/lib/water/water.glsl"
#ifndef DIMENSION_NETHER
#include "/lib/atmosphere/clouds.glsl"
#include "/lib/lighting/raytrace.glsl"
#endif

uniform sampler2D colortex0;
uniform sampler2D colortex5;
uniform sampler2D colortex6;
uniform sampler2D colortex7;
uniform sampler2D depthtex0;
uniform sampler2D depthtex1;
uniform sampler3D voxelAlbedoTex;
uniform sampler3D voxelEmitTex;
uniform sampler3D voxelIrradATex;
uniform sampler3D voxelIrradBTex;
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
uniform int frameCounter;
uniform int moonPhase;
uniform int isEyeInWater;

in vec2 texcoord;

layout(location = 0) out vec4 outColor;

// Quick dithered single-tap shadow check with smooth shadowDistance fade
float sampleWaterShadow(vec3 feetPos, vec3 geoN, float dither) {
#ifdef DIMENSION_NETHER
    return 0.0;
#else
    float distSq = dot(feetPos.xz, feetPos.xz);
    float fadeStart = shadowDistance * 0.82;
    float distFade = 1.0 - smoothstep(fadeStart * fadeStart, shadowDistance * shadowDistance, distSq);
    if (distFade <= 0.001) return 1.0;

    float distortFactor = 1.0;
    vec3 sc = feetToShadowScreen(feetPos + geoN * 0.14, shadowModelView, shadowProjection, distortFactor);
    if (sc.x <= 0.002 || sc.x >= 0.998 || sc.y <= 0.002 || sc.y >= 0.998 || sc.z <= 0.0001 || sc.z >= 0.9999) {
        return 1.0;
    }
    float invRes = 1.0 / float(shadowMapResolution);
    vec2 jitter = vogelDiskSample(0, 4, dither * TAU) * (invRes * 0.9 / max(distortFactor, 0.20));
    float d = texture(shadowtex1, clamp(sc.xy + jitter, vec2(0.001), vec2(0.999))).r;
    float lit = sc.z - 0.00045 * max(distortFactor, 0.15) <= d ? 1.0 : 0.0;
    return mix(1.0, lit, distFade);
#endif
}

void main() {
    vec3 bgColor   = texture(colortex0, texcoord).rgb;
    vec4 transData = texture(colortex7, texcoord);

    // No translucent geometry at this pixel -> pass straight through
    if (transData.a < 0.5) {
        outColor = vec4(bgColor, 1.0);
        return;
    }

    float frontDepth = texture(depthtex0, texcoord).r;
    float backDepth  = texture(depthtex1, texcoord).r;
    // Never composite translucent world geometry over first-person hand!
    if (isHandDepth(frontDepth) || frontDepth >= backDepth - 1e-6) {
        outColor = vec4(bgColor, 1.0);
        return;
    }

    vec4 transAlbedo = texture(colortex5, texcoord);
    vec4 transNorms  = texture(colortex6, texcoord);

    float skyLight   = transData.g;
    int   matId      = int(floor(transData.b * 255.0 + 0.5));

    vec3 frontView = screenToView(vec3(texcoord, frontDepth), gbufferProjectionInverse);
    vec3 backView  = screenToView(vec3(texcoord, backDepth), gbufferProjectionInverse);
    vec3 frontFeet = viewToFeet(frontView, gbufferModelViewInverse);
    vec3 backFeet  = viewToFeet(backView, gbufferModelViewInverse);
    vec3 worldPos  = frontFeet + cameraPosition;
    float viewDist = length(frontFeet);

    vec3 voxelProbe = ((frameCounter & 1) == 0)
        ? sampleVoxelColoredProbe(voxelEmitTex, voxelIrradATex, frontFeet, cameraPosition)
        : sampleVoxelColoredProbe(voxelEmitTex, voxelIrradBTex, frontFeet, cameraPosition);

    vec3 viewSurfN  = decodeNormal(transNorms.xy);
    vec3 viewGeoN   = decodeNormal(transNorms.zw);
    vec3 worldSurfN = viewDirToWorld(viewSurfN, gbufferModelViewInverse);
    vec3 worldGeoN  = viewDirToWorld(viewGeoN, gbufferModelViewInverse);

    vec3 viewDir  = safeNormalize(frontView);
    vec3 worldV   = safeNormalize(-frontFeet);
    float dither  = ignTemporal(gl_FragCoord.xy, frameCounter);

#ifdef DIMENSION_END
    vec3 endShadowVec = dot(shadowLightPosition, shadowLightPosition) > 0.01 ? shadowLightPosition : sunPosition;
    vec3 sunDir  = viewDirToWorld(safeNormalize(endShadowVec), gbufferModelViewInverse);
#else
    vec3 sunDir  = viewDirToWorld(safeNormalize(sunPosition), gbufferModelViewInverse);
#endif
    vec3 moonDir = viewDirToWorld(safeNormalize(moonPosition), gbufferModelViewInverse);
    AtmosphereParams atm = computeAtmosphereParams(sunDir, moonDir, rainStrength, thunderStrength);
    atm = applyNetherBiomeMood(atm, fogColor);

    float shadowVis = sampleWaterShadow(frontFeet, worldGeoN, dither);

#ifdef DIMENSION_NETHER
    float skyVis    = 1.0;
    float directVis = 0.0;
    float ambScale  = INV_PI * 1.05;
#elif defined(DIMENSION_END)
    float skyVis    = 1.0;
    float directVis = 1.0;
    float ambScale  = INV_PI * 1.25;
#else
    float skyVis    = safePow(skyLight, 1.4);
    float directVis = skyVis;
    float ambScale  = 1.0;
#endif

    // --------------------------------------------------------------------------
    // 1. Physical Biome-Aware Water Shading (Beer-Lambert + Refraction + Hybrid RT/SSR)
    // --------------------------------------------------------------------------
    if (matId == MAT_WATER) {
        // Support both two-sided top water quads (+Y) and explicit underside quads (-Y) when submerged!
        bool fromBelow = (isEyeInWater == 1) && (abs(worldGeoN.y) > 0.5) && (frontFeet.y > 0.0);
        bool flipN     = dot(worldGeoN, worldV) < 0.0;
        vec3 N     = flipN ? -worldSurfN : worldSurfN;
        vec3 vN    = flipN ? -viewSurfN  : viewSurfN;
        vec3 wGeoN = flipN ? -worldGeoN  : worldGeoN;
        vec3 vGeoN = flipN ? -viewGeoN   : viewGeoN;

        float waterThickness = (backDepth >= 0.9998)
            ? 32.0
            : max(length(backFeet - frontFeet), 0.02);
        float verticalDepth = (backDepth >= 0.9998)
            ? 32.0
            : max(frontFeet.y - backFeet.y, 0.0);

        // Screen-space underwater refraction (guarded against shoreline/hand/sky/non-water bleed)
        vec2 refractUV = texcoord;
#ifdef WATER_REFRACTION
        vec2 waveDelta = (vN - vGeoN).xy;
        float viewLen = max(length(frontView) * 0.08, 1.0);
        float refractScale = fromBelow
            ? clamp(0.018 / viewLen, 0.002, 0.022)
            : clamp(waterThickness * 0.022, 0.0, 0.030) / viewLen;
        vec2 candidateUV = clamp(texcoord + waveDelta * refractScale * 3.2, vec2(0.002), vec2(0.998));
        float candBackDepth = texture(depthtex1, candidateUV).r;
        if (fromBelow) {
            if (candBackDepth > frontDepth + 0.0001 && !isHandDepth(candBackDepth)) {
                refractUV = candidateUV;
            }
        } else {
            vec4 candTrans = texture(colortex7, candidateUV);
            int candMatId = int(floor(candTrans.b * 255.0 + 0.5));
            if (candBackDepth > frontDepth + 0.0001 && candBackDepth < 0.9998 && !isHandDepth(candBackDepth)
                && candTrans.a > 0.5 && candMatId == MAT_WATER) {
                refractUV = candidateUV;
                vec3 refrBackView = screenToView(vec3(refractUV, candBackDepth), gbufferProjectionInverse);
                waterThickness = max(length(refrBackView - frontView), 0.02);
            }
        }
#endif
        vec3 refractedBg = texture(colortex0, refractUV).rgb;

        // Biome-specific absorption, scattering & wave-crest subsurface color!
        vec3 absorption, scatterCol, crestTint;
        float biomeFoamScale;
        getBiomeWaterOpticalProps(transAlbedo.rgb, absorption, scatterCol, crestTint, biomeFoamScale);

        vec3 hemiWaterAmb = mix(atm.ambientGround, atm.ambientSky, 0.72) * ambScale;
        vec3 waterLight = (hemiWaterAmb * 0.88 + atm.directColor * (0.28 + 0.72 * shadowVis) * 0.42 * directVis) * skyVis
                        + voxelProbe * 0.85
                        + vec3(0.008, 0.015, 0.022);

        vec3 bodyColor;
        if (fromBelow) {
            bodyColor = refractedBg;
        } else {
            vec3 transmittance = exp(-absorption * waterThickness);
            bodyColor = refractedBg * transmittance + scatterCol * waterLight * (1.0 - transmittance);

            // Sunlit biome-tinted wave-crest subsurface glow
            float crestSSS = safePow(saturate(dot(worldV, -atm.lightDir)), 4.5) * saturate(1.0 - N.y + 0.12) * 2.2;
            crestSSS += safePow(saturate(dot(N, atm.lightDir)), 2.0) * 0.18;
            bodyColor += crestTint * atm.directColor * shadowVis * directVis * crestSSS * (1.0 - exp(-waterThickness * 0.8)) * 0.35;
        }

        // Hybrid Ray-Traced Reflections: optional fast SSR -> World-Space Shadow-Volume RT -> Sky + Dual-Layer Clouds
        vec3 viewRefl  = reflect(viewDir, vN);
        vec3 worldRefl = viewDirToWorld(viewRefl, gbufferModelViewInverse);

        vec4 ssr = vec4(0.0);
#ifdef SSR_REFLECTIONS
        ssr = traceSSR(colortex0, depthtex1, frontView, vGeoN, viewRefl, gbufferProjection, gbufferProjectionInverse, dither);
#endif

        vec3 reflection;
        if (fromBelow) {
            reflection = mix(scatterCol * waterLight * 1.15, ssr.rgb, ssr.a * 0.75);
        } else {
            vec3 envRefl = vec3(0.0);
            if (ssr.a < 0.995) {
                vec4 voxelRT = vec4(0.0);
#ifdef RT_REFLECTIONS
                vec3 vOrigin = feetToVoxelPos(frontFeet, cameraPosition) + wGeoN * 0.12;
                if (inVoxelBounds(ivec3(floor(vOrigin)))) {
                    voxelRT = ((frameCounter & 1) == 0)
                        ? traceVoxelReflectionRay(voxelAlbedoTex, voxelEmitTex, voxelIrradATex, vOrigin, worldRefl, 40)
                        : traceVoxelReflectionRay(voxelAlbedoTex, voxelEmitTex, voxelIrradBTex, vOrigin, worldRefl, 40);
                }
#endif
                vec4 worldRT = vec4(0.0);
                if (voxelRT.a < 0.995) {
#ifndef DIMENSION_NETHER
#ifdef RT_REFLECTIONS
                    worldRT = traceWorldShadowReflection(
                        shadowtex1, shadowcolor0, shadowcolor1,
                        frontFeet, wGeoN, worldRefl, atm,
                        shadowModelView, shadowProjection, shadowProjectionInverse, shadowModelViewInverse, dither
                    );
#endif
#endif
                }
                vec3 skyRefl = vec3(0.0);
                if (voxelRT.a < 0.995 && worldRT.a < 0.995) {
                    skyRefl = computeSkyColor(worldRefl, atm, frameTimeCounter, moonPhase, true) * skyVis;
#ifndef DIMENSION_NETHER
                    if (worldRefl.y > 0.015 && skyVis > 0.08) {
                        vec4 reflClouds = renderFastCloudReflection(worldRefl, worldPos, atm, frameTimeCounter);
                        skyRefl = skyRefl * (1.0 - reflClouds.a) + reflClouds.rgb * skyVis;
                    }
#endif
                    skyRefl += atm.ambientGround * 0.08 * (1.0 - skyVis) + voxelProbe * 0.12 * (1.0 - skyVis * 0.7);
                }
                vec3 farRefl = mix(skyRefl, worldRT.rgb, worldRT.a);
                envRefl = mix(farRefl, voxelRT.rgb, voxelRT.a);
            }
            reflection = mix(envRefl, ssr.rgb, ssr.a);
        }

        // Exact Schlick Fresnel (F0 = 0.02 for water; total internal reflection outside Snell's window!)
        float NdotV = max(dot(N, worldV), 0.001);
        float fresnel = 0.02 + 0.98 * pow5(saturate(1.0 - NdotV));
        if (fromBelow) {
            fresnel = mix(fresnel, 0.96, smoothstep(0.72, 0.56, NdotV));
        }

        // Distance-anti-aliased Dual-Lobe GGX Sun/Moon Glitter (zero high-altitude sparkle shimmer!)
        vec3 H = safeNormalize(worldV + atm.lightDir);
        float NdotH = max(dot(N, H), 0.0);
        float NdotL = max(dot(N, atm.lightDir), 0.0);
        float farRough = smoothstep(24.0, 140.0, viewDist) * 0.085;
        float sharpSparkle = distributionGGX(NdotH, 0.024 + farRough) * 0.26;
        float broadSheen   = distributionGGX(NdotH, 0.090 + farRough * 0.8) * 0.14;
        float sunSpec = (sharpSparkle + broadSheen) * fresnel * NdotL;
        vec3 glitter = atm.directColor * min(sunSpec, 18.0) * shadowVis * directVis * (fromBelow ? 0.0 : 1.0);

        if (!fromBelow && maxOf(voxelProbe) > 0.01) {
            float waveFacet = safePow(saturate(1.0 - abs(dot(N, worldV) - 0.35)), 4.0) * saturate(1.0 - N.y + 0.12) * 3.0;
            glitter += voxelProbe * waveFacet * fresnel * 0.72;
        }

        vec3 waterCol = mix(bodyColor, reflection, saturate(fresnel)) + glitter;

        // Delicate Broken-Up Lacy Shoreline Contact (strictly on top water faces, never underside!)
#ifdef WATER_FOAM
        if (!fromBelow && worldGeoN.y > 0.5) {
            float contactDepth = min(waterThickness, max(verticalDepth, 0.02) * 1.35);
            if (contactDepth < 0.18) {
                float f1 = valueNoise2D(worldPos.xz * 7.5 + vec2(frameTimeCounter * 0.38, -frameTimeCounter * 0.28));
                float f2 = valueNoise2D(worldPos.xz * 18.0 - vec2(frameTimeCounter * 0.56, frameTimeCounter * 0.42));
                // Ridged cellular froth pattern: mostly clear water with wispy broken micro-bubbles
                float lace = (1.0 - abs(f1 * 2.0 - 1.0)) * 0.55 + f2 * 0.45;
                float edgeBand = smoothstep(0.16, 0.02, contactDepth) * smoothstep(0.0, 0.025, contactDepth);
                float foamMask = edgeBand * smoothstep(0.60, 0.86, lace);
                float weatherBoost = mix(0.22, 0.38, rainStrength) * biomeFoamScale;
                vec3 foamLight = (hemiWaterAmb * 0.88 + atm.directColor * shadowVis * 0.32 * directVis) * skyVis
                               + voxelProbe * 0.75
                               + vec3(0.012);
                // Water-tinted translucent meniscus froth instead of chalky opaque white!
                vec3 foamCol = mix(scatterCol * 2.2 + vec3(0.55), vec3(0.84, 0.92, 0.96), 0.62) * foamLight;
                waterCol = mix(waterCol, foamCol, foamMask * weatherBoost);
            }
        }
#endif

        outColor = vec4(max(waterCol, vec3(0.0)), 1.0);
        return;
    }

    // --------------------------------------------------------------------------
    // 2. Translucent Stained Glass, Ice, Slime & Nether Portal
    // --------------------------------------------------------------------------
    bool flipTransN = dot(worldSurfN, worldV) < 0.0;
    vec3 N     = flipTransN ? -worldSurfN : worldSurfN;
    vec3 vN    = worldDirToView(N, gbufferModelView);
    vec3 wGeoN = (dot(worldGeoN, worldV) < 0.0) ? -worldGeoN : worldGeoN;
    vec3 vGeoN = worldDirToView(wGeoN, gbufferModelView);

    float opacity = saturate(transAlbedo.a);
    vec3 tint = transAlbedo.rgb;

    vec3 transmitted = bgColor * mix(vec3(1.0), tint * 1.18, clamp(opacity * 1.15, 0.15, 0.92));

    vec3 hemiAmb = mix(atm.ambientGround, atm.ambientSky, N.y * 0.5 + 0.5) * ambScale;
#ifdef DIMENSION_NETHER
    vec3 surfLight = hemiAmb * 0.65
                   + atm.netherKeyCol * saturate(dot(N, atm.lightDir) * 0.70 + 0.30) * (INV_PI * 0.35)
                   + voxelProbe * 0.95
                   + vec3(0.008) * float(NETHER_BRIGHTNESS);
#else
    vec3 surfLight = hemiAmb * skyVis
                   + atm.directColor * saturate(dot(N, atm.lightDir)) * shadowVis * directVis * 0.55
                   + voxelProbe * 0.95
                   + vec3(0.006);
#endif

    vec3 surfaceCol = tint * surfLight;

    if (matId == MAT_ICE || matId == MAT_SLIME) {
#ifdef DIMENSION_NETHER
        float sss = 0.24 + 0.32 * saturate(dot(N, atm.lightDir) * 0.5 + 0.5);
        surfaceCol += tint * (atm.netherKeyCol * 0.28 + atm.netherLavaGlow * 0.12) * sss * INV_PI;
#else
        float sss = safePow(saturate(dot(worldV, -atm.lightDir)), 3.0) * 0.45 + 0.18;
        surfaceCol += tint * atm.directColor * shadowVis * directVis * sss * 0.45;
#endif
    }

    // Deep Swirling Multi-Octave Dimensional Nether Portal Vortex
    bool isPortal = (matId == MAT_EMISSIVE_MAGIC);
    if (isPortal) {
        vec2 pUV = (abs(worldGeoN.x) > 0.5 ? worldPos.zy : worldPos.xy) * 0.85;
        float pt = mod(frameTimeCounter, 3600.0) * 0.75;
        float warp1 = fbm2D(pUV * 1.45 + vec2(pt * 0.45, -pt * 0.65), 3);
        float warp2 = fbm2D(pUV * 2.75 + vec2(warp1 * 1.35 - pt * 0.55, warp1 * 1.15 + pt * 0.40), 3);
        float ribbon = safePow(saturate(1.0 - abs(warp2 * 2.0 - 1.0)), 2.8);
        float energy = smoothstep(0.28, 0.86, warp1 * 0.55 + warp2 * 0.45);
        float pulse  = 0.88 + 0.14 * sin(pt * 3.8 + warp1 * 6.0);

        vec2 pRefract = clamp(texcoord + vec2(warp1 - 0.5, warp2 - 0.5) * 0.018, vec2(0.002), vec2(0.998));
        float pBackD = texture(depthtex1, pRefract).r;
        if (pBackD > frontDepth + 0.0001 && !isHandDepth(pBackD)) {
            transmitted = texture(colortex0, pRefract).rgb * vec3(0.72, 0.42, 0.95);
        }

        vec3 deepVoid   = vec3(0.055, 0.008, 0.16);
        vec3 vortexGlow = mix(vec3(0.42, 0.06, 0.88), vec3(1.15, 0.22, 1.35), energy);
        vec3 plasmaCore = vec3(1.45, 0.52, 1.75) * ribbon;
        vec3 portalCol  = mix(deepVoid, vortexGlow, energy * 0.82) + plasmaCore * 1.35;
        float texDetail = mix(0.65, 1.35, saturate(maxOf(tint) * 1.2));
        surfaceCol = portalCol * texDetail * pulse * (1.85 * EMISSIVE_INTENSITY);
    }

    float NdotV = max(dot(N, worldV), 0.001);
    float f0 = (matId == MAT_GLASS) ? 0.065 : 0.045;
    float fresnel = f0 + (1.0 - f0) * pow5(saturate(1.0 - NdotV));

    vec3 viewRefl  = reflect(viewDir, vN);
    vec3 worldRefl = viewDirToWorld(viewRefl, gbufferModelViewInverse);
    vec4 ssr = vec4(0.0);
#ifdef SSR_REFLECTIONS
    ssr = traceSSR(colortex0, depthtex1, frontView, vGeoN, viewRefl, gbufferProjection, gbufferProjectionInverse, dither);
#endif

    vec3 envRefl = vec3(0.0);
    if (ssr.a < 0.995) {
        vec4 voxelRT = vec4(0.0);
#ifdef RT_REFLECTIONS
        vec3 vOrigin = feetToVoxelPos(frontFeet, cameraPosition) + wGeoN * 0.12;
        if (inVoxelBounds(ivec3(floor(vOrigin)))) {
            voxelRT = ((frameCounter & 1) == 0)
                ? traceVoxelReflectionRay(voxelAlbedoTex, voxelEmitTex, voxelIrradATex, vOrigin, worldRefl, 40)
                : traceVoxelReflectionRay(voxelAlbedoTex, voxelEmitTex, voxelIrradBTex, vOrigin, worldRefl, 40);
        }
#endif
        vec4 worldRT = vec4(0.0);
        if (voxelRT.a < 0.995) {
#ifndef DIMENSION_NETHER
#ifdef RT_REFLECTIONS
            worldRT = traceWorldShadowReflection(
                shadowtex1, shadowcolor0, shadowcolor1,
                frontFeet, wGeoN, worldRefl, atm,
                shadowModelView, shadowProjection, shadowProjectionInverse, shadowModelViewInverse, dither
            );
#endif
#endif
        }
        vec3 skyRefl = vec3(0.0);
        if (voxelRT.a < 0.995 && worldRT.a < 0.995) {
#ifdef DIMENSION_NETHER
            float lavaProx = exp(-max(worldPos.y - 31.0, 0.0) * 0.028) * smoothstep(130.0, 118.0, worldPos.y);
            vec3 nSky = computeSkyColor(worldRefl, atm, frameTimeCounter, moonPhase, true);
            vec3 lavaRefl = atm.netherLavaGlow * (0.06 + 0.18 * lavaProx);
            skyRefl = mix(lavaRefl, max(nSky, atm.ambientSky * 0.20 * INV_PI), smoothstep(-0.35, 0.40, worldRefl.y))
                    + voxelProbe * 0.14;
#else
            skyRefl = computeSkyColor(worldRefl, atm, frameTimeCounter, moonPhase, false) * skyVis
                    + atm.ambientGround * 0.08 * (1.0 - skyVis)
                    + voxelProbe * 0.12 * (1.0 - skyVis * 0.6);
#endif
        }
        vec3 farRefl = mix(skyRefl, worldRT.rgb, worldRT.a);
        envRefl = mix(farRefl, voxelRT.rgb, voxelRT.a);
    }
    vec3 refl = mix(envRefl, ssr.rgb, ssr.a);

    vec3 H = safeNormalize(worldV + atm.lightDir);
    float spec = distributionGGX(max(dot(N, H), 0.0), 0.06) * fresnel * max(dot(N, atm.lightDir), 0.0);
#ifdef DIMENSION_NETHER
    vec3 specCol = atm.netherKeyCol * min(spec, 5.0) * 0.42;
#else
    vec3 specCol = atm.directColor * min(spec, 12.0) * shadowVis * directVis;
#endif

    vec3 baseBlend = mix(transmitted, surfaceCol, isPortal ? max(opacity, 0.78) : opacity * 0.85);
    vec3 finalCol = mix(baseBlend, refl, saturate(fresnel * (isPortal ? 0.16 : 0.72))) + specCol;

    outColor = vec4(max(finalCol, vec3(0.0)), 1.0);
}
