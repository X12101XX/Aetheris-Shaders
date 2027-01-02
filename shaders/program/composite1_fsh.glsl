// ==============================================================================
// Aetheris Shaders — Composite Pass 1 FSH
// Thermal Heat-Shimmer Refraction + Unified Single-Pass 3D Volumetric Fog &
// Crepuscular Godrays (Affine Shadow-Clip Raymarch, Hardware noisetex 3D Mist,
// Synchronized Cloud Shadows, Stained-Glass Beams & Lightning Flash) +
// Exact Analytical Height-Fog Fallback + Terrain-Occluded 3D Cloud Compositing!
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/util/hand.glsl"
#include "/lib/atmosphere/sky.glsl"
#if !defined(DIMENSION_NETHER) && !defined(DIMENSION_END)
#include "/lib/util/shadow_grid.glsl"
#include "/lib/atmosphere/clouds.glsl"
#endif

#ifndef AETHERIS_NOISETEX_UNIFORM
#define AETHERIS_NOISETEX_UNIFORM
uniform sampler2D noisetex;
#endif

uniform sampler2D colortex0;
uniform sampler2D colortex2;
uniform sampler2D colortex3;
uniform sampler2D depthtex0;
#if !defined(DIMENSION_NETHER) && !defined(DIMENSION_END)
uniform sampler2D shadowtex0;
uniform sampler2D shadowtex1;
uniform sampler2D shadowcolor0;
#endif

uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferModelViewInverse;
#if !defined(DIMENSION_NETHER) && !defined(DIMENSION_END)
uniform mat4 shadowModelView;
uniform mat4 shadowProjection;
#endif

uniform vec3 cameraPosition;
uniform vec3 sunPosition;
uniform vec3 moonPosition;
uniform vec3 shadowLightPosition;
uniform vec3 fogColor;
uniform vec4 lightningBoltPosition;
uniform float far;
uniform float viewWidth;
uniform float viewHeight;
uniform float rainStrength;
uniform float thunderStrength;
uniform float frameTimeCounter;
uniform float blindness;
uniform float darknessFactor;
uniform int frameCounter;
uniform int moonPhase;
uniform int isEyeInWater;
uniform ivec2 eyeBrightnessSmooth;

in vec2 texcoord;

layout(location = 0) out vec4 outColor;

// ------------------------------------------------------------------------------
// World-Space Convective Thermal Heat-Shimmer Refraction (Fire, Soul Fire & Lava)
// ------------------------------------------------------------------------------
#ifdef HEAT_DISTORTION
float sampleRisingHeat(vec2 uv, float centerDepth, bool isSky, float pixelY) {
    // Always include the source. Stratify the plume continuously over its
    // height so even a sub-stratum torch contributes between screen rows.
#ifdef TAA_ENABLED
    float jitter = ignTemporal(gl_FragCoord.xy, frameCounter);
#else
    float jitter = ign(gl_FragCoord.xy);
#endif
    float heat = 0.0;
    const int strata = 8;
    for (int i = 0; i <= strata; i++) {
        float h = (i == 0) ? 0.0 : (float(i - 1) + jitter) / float(strata);
        vec2 tapUV = uv - vec2(0.0, h * 48.0 * pixelY);
        if (tapUV.y < 0.0) break;
        int tapMat = materialAt(colortex2, tapUV);
        float srcHeat = 0.0;
        if (tapMat == MAT_FIRE || tapMat == MAT_SOUL_FIRE) {
            srcHeat = 1.0;
        } else if (tapMat == MAT_LAVA) {
            srcHeat = 0.62;
        } else if (tapMat == MAT_EMISSIVE_WARM) {
            float em = textureLod(colortex3, tapUV, 0.0).a;
            srcHeat = smoothstep(0.55, 0.92, em) * 0.68;
        }
        if (srcHeat <= 0.01) continue;
        float td = textureLod(depthtex0, tapUV, 0.0).r;
        if (td >= 0.9998 || (!isSky && td > centerDepth + 0.004)) continue;
        float tapDist = length(screenToView(vec3(tapUV, td), gbufferProjectionInverse));
        float nearMask = 1.0 - smoothstep(12.0, 34.0, tapDist);
        float plume = (0.85 + 0.15 * smoothstep(0.0, 0.30, h)) * (1.0 - smoothstep(0.42, 1.0, h));
        heat = max(heat, srcHeat * plume * nearMask);
    }
    return heat;
}
#endif

vec3 sampleHeatDistortedScene(vec2 uv, float centerDepth, bool isSky, bool isHand, out float playerVis) {
    vec4 scene = texture(colortex0, uv);
    playerVis = scene.a;
#ifndef HEAT_DISTORTION
    return scene.rgb;
#else
    vec3 baseCol = scene.rgb;
    if (isHand || isEyeInWater == 1 || isEyeInWater == 3) {
        return baseCol;
    }

    vec2 res = vec2(max(viewWidth, 1.0), max(viewHeight, 1.0));
    vec2 texel = 1.0 / res;
    float resScale = clamp(res.y / 1080.0, 0.65, 2.25);

    float heat = sampleRisingHeat(uv, centerDepth, isSky, resScale * texel.y);
    if (heat <= 0.01) return baseCol;

    vec2 waveCoord = uv * vec2(res.x / max(res.y, 1.0), 1.0) * 18.0;
    float t = frameTimeCounter * 5.2;
    float n = valueNoise2D(waveCoord * 0.65 - vec2(0.0, t * 0.42));
    vec2 offsetPx = vec2(
        sin(waveCoord.y * 1.45 - t + n * 4.2),
        cos(waveCoord.x * 1.15 - t * 0.82 + n * 3.5) * 0.65
    ) * (heat * 2.35 * resScale);

    vec2 shimmerUV = clamp(uv + offsetPx * texel, vec2(0.002), vec2(0.998));
    float shimmerDepth = texture(depthtex0, shimmerUV).r;
    if (isHandPixel(colortex2, shimmerUV) || (!isSky && shimmerDepth < centerDepth - 0.002)) {
        return baseCol;
    }

    vec3 refracted = texture(colortex0, shimmerUV).rgb;
    return mix(baseCol, refracted, saturate(heat * 0.92));
#endif
}

// ------------------------------------------------------------------------------
// Exact Closed-Form Piecewise Exponential Height-Fog Integral
// Integrates exp(-falloff * max(y(t) - refY, 0)) along t in [0, dist].
// Overflow-proof, symmetric, and accurate at every pitch angle (caves -> peaks).
// ------------------------------------------------------------------------------
float integrateHeightFog(float startY, float rayDirY, float dist, float refY, float falloff) {
    if (dist <= 1e-4) return 0.0;
    float yA = startY - refY;
    float yB = startY + rayDirY * dist - refY;
    if (yA <= 0.0 && yB <= 0.0) return dist;

    float lenBelow = 0.0;
    if (yA < 0.0 && yB > 0.0) {
        lenBelow = clamp((-yA) / max(rayDirY, 1e-5), 0.0, dist);
    } else if (yA > 0.0 && yB < 0.0) {
        float tCross = clamp((-yA) / min(rayDirY, -1e-5), 0.0, dist);
        lenBelow = dist - tCross;
    }

    float lenAbove = max(dist - lenBelow, 0.0);
    float hMin = max(min(yA, yB), 0.0);
    float hMax = max(max(yA, yB), 0.0);
    float dh   = falloff * (hMax - hMin);
    float aboveFactor = dh > 1e-4
        ? (1.0 - exp(-dh)) / dh
        : (1.0 - 0.5 * dh + dh * dh * 0.1666667);

    return lenBelow + lenAbove * exp(-falloff * hMin) * aboveFactor;
}

#if !defined(DIMENSION_NETHER) && !defined(DIMENSION_END)
// Distort pre-projected orthographic shadow-clip position into shadow screen UVZ
vec3 shadowClipToScreen(vec3 shadowClipPos) {
    float factor = getShadowDistortionFactor(shadowClipPos.xy);
    vec3 distorted = vec3(shadowClipPos.xy / max(factor, 1e-4), shadowClipPos.z * 0.5);
    return distorted * 0.5 + 0.5;
}

// The forward scattering lobe can outlive the shadow map behind a ridge.
// Cover the narrow aureole at any elevation and the wider glow at sunset.
// Use opaque depth so glass in front of the camera does not hide shafts.
float forwardSunVisibility(vec3 ray, AtmosphereParams atm) {
    float inner = mix(0.88, 0.975, smoothstep(0.15, 0.36, atm.sunDir.y));
    float forward = smoothstep(inner, 0.988, dot(ray, atm.sunDir));
    if (forward <= 0.0 || sunPosition.z >= -0.01 || atm.sunDir.y < 0.0) return 1.0;
    ivec2 size = textureSize(depthtex1, 0);
    vec2 uv = viewToScreen(sunPosition, gbufferProjection).xy + rasterJitterUV(frameCounter, size);
    vec2 edge = min(uv, 1.0 - uv);
    forward *= smoothstep(0.0, 0.04, min(edge.x, edge.y));
    if (forward <= 0.0) return 1.0;
    vec2 radius = 0.020 * vec2(gbufferProjection[0][0], gbufferProjection[1][1]);
    float blocked = 0.0;
    for (int i = 0; i < 9; ++i) {
        vec2 tap = uv + vogelDiskSample(i, 9, 0.35) * radius;
        ivec2 pixel = clamp(ivec2(tap * vec2(size)), ivec2(0), size - 1);
        if (texelFetch(depthtex1, pixel, 0).r < 0.99999) blocked += 1.0;
    }
    return 1.0 - forward * (blocked / 9.0);
}

// Volumetric samples have no receiver plane. Compare the same texel in
// both maps before accepting transmission through the nearest glass/water.
vec3 sampleVolumetricShadow(
    vec3 shadowClipPos,
    vec3 worldPos,
    float t,
    float outdoorFactor,
    AtmosphereParams atm,
    float time,
    bool underwaterMode,
    bool checkClouds
) {
    float coverage = 1.0 - smoothstep(shadowDistance * 0.82, shadowDistance * 0.92, t);
    if (coverage <= 0.0) return vec3(0.0);
    vec3 sc = shadowClipToScreen(shadowClipPos);
    if (any(lessThanEqual(sc, vec3(0.0))) || any(greaterThanEqual(sc, vec3(1.0)))) return vec3(0.0);

    ivec2 pixel = ivec2(sc.xy * vec2(textureSize(shadowtex0, 0)));
    float z = sc.z - 0.25 * abs(shadowProjection[2][2]) * 0.012;
    vec3 vis = vec3(1.0);
    if (z > texelFetch(shadowtex0, pixel, 0).r) {
        if (z > texelFetch(shadowtex1, pixel, 0).r) return vec3(0.0);
        vec4 scol = texelFetch(shadowcolor0, pixel, 0);
        vis = vec3(0.0);
        if (underwaterMode && scol.a < 0.12) vis = vec3(0.45, 0.88, 1.0);
#ifdef COLORED_SHADOWS
        else if (scol.a >= 0.12 && scol.a < 0.96) vis = srgbToLinear(scol.rgb) * 1.32;
#endif
    }
    if (checkClouds && outdoorFactor > 0.05 && maxOf(vis) > 0.05) {
        vis *= getFastCloudShadow(worldPos, atm.lightDir, time, atm.rainFactor);
    }
    return vis * coverage;
}

// ------------------------------------------------------------------------------
// Unified Single-Pass 3D Volumetric Fog + Integrated Crepuscular Godrays
// Replaces double shadow-map raymarching with a single physically-coupled pass:
//   - Affine shadow-clip stepping (zero mat4*vec4 inside loop)
//   - Hardware noisetex 3D animated valley, river & forest mist pockets
//   - Synchronized overhead cloud shadows & stained-glass colored shafts
//   - Exact closed-form height-fog extension beyond marchDist + horizon dissolve
// ------------------------------------------------------------------------------
void applyUnifiedVolumetricFog(
    inout vec3 color,
    out vec3 outGodrays,
    vec3 rayDirWorld,
    float maxDist,
    bool isSky,
    vec3 horizonFogCol,
    AtmosphereParams atm,
    float dither
) {
    outGodrays = vec3(0.0);
#ifndef VOLUMETRIC_FOG
    return;
#else
    if (FOG_DENSITY <= 0.001 || isEyeInWater != 0) return;
#ifndef VOLUMETRIC_LIGHT
    if (isSky) return;
#endif

    float eyeSky = float(eyeBrightnessSmooth.y) / 240.0;
    float outdoorFactor = smoothstep(0.05, 0.45, eyeSky);

    // Calibrated atmospheric extinction + golden-hour / rain / morning valley mist mood
    float weatherMood = max(atm.sunsetFactor * 0.92, max(atm.rainFactor * 0.76, atm.nightFactor * 0.42));
    float baseExtinct = mix(0.00135, 0.0036, atm.rainFactor) * mix(1.0, 1.38, atm.sunsetFactor) * FOG_DENSITY;
    float mistBoost   = mix(0.22, 0.90, weatherMood) * outdoorFactor * FOG_DENSITY;

    float marchDist = min(maxDist, min(far * 0.98, 220.0));
    if (marchDist <= 0.05) return;

    // Unified step budget scales smoothly with VL_SAMPLES when godrays are integrated into this pass
#ifdef VOLUMETRIC_LIGHT
    int fogSteps = clamp(VL_SAMPLES + 4, 10, 24);
#else
    int fogSteps = 14;
#endif
    // Short paths need fewer strata to maintain the same spatial density.
    fogSteps = min(fogSteps, 5 + int(maxDist * 0.30));
    float invFogSteps = 1.0 / float(fogSteps);

    // Precompute affine shadow-clip ray ONCE outside the loop (eliminates 2 mat4*vec4 per step!)
    mat4 shadowView = resolveStableShadowView(shadowModelView, shadowProjection, cameraPosition,
                                              float(shadowMapResolution));
    vec3 shadowClipOrigin = (shadowProjection * shadowView[3]).xyz;
    vec3 shadowClipDir    = mat3(shadowProjection) * (mat3(shadowView) * rayDirWorld);

    float cosTheta = dot(rayDirWorld, atm.lightDir);
    float miePhase = dualPhaseHG(cosTheta, 0.68, 0.14, 0.34);

#ifdef VOLUMETRIC_LIGHT
    float vlPhase    = dualPhaseHG(cosTheta, 0.74, 0.18, 0.28);
    float vlMood     = 1.0 + atm.sunsetFactor * 2.45 + atm.rainFactor * 0.80;
    float vlLimit    = min(maxDist, min(shadowDistance * 0.92, 148.0));
    float vlNearRamp = smoothstep(0.5, 4.0, vlLimit);
    float vlCaveGate = mix(0.08, 1.0, outdoorFactor);
    float vlBaseGain = vlPhase * vlMood * VL_STRENGTH * 0.00145 * vlCaveGate * vlNearRamp;
#endif

    vec3 caveFogCol  = vec3(0.008, 0.011, 0.020);
    vec3 baseFogTint = mix(caveFogCol, horizonFogCol, outdoorFactor);
    const float noiseRes = float(noiseTextureResolution);
    vec3 mistWind = vec3(frameTimeCounter * 0.14, 0.0, frameTimeCounter * 0.075);

    float transmittance = 1.0;
    vec3 inScatter = vec3(0.0);

    for (int i = 0; i < fogSteps; i++) {
        if (transmittance < 0.025) break;

        // Hybrid linear-quadratic strata: dense mid-range shadow coverage, exact sum(dt) == marchDist
        float f0 = float(i) * invFogSteps;
        float f1 = float(i + 1) * invFogSteps;
        float s0 = mix(f0, f0 * f0, 0.52);
        float s1 = mix(f1, f1 * f1, 0.52);
        float t0 = marchDist * s0;
        float t1 = marchDist * s1;
#ifdef VOLUMETRIC_LIGHT
        if (isSky && t0 >= vlLimit) break;
#endif
        float dt = t1 - t0;
        if (dt <= 1e-4) continue;
        float t = mix(t0, t1, dither);

        vec3 sampleFeet = rayDirWorld * t;
        vec3 wPos = cameraPosition + sampleFeet;

        // 1. Stratified atmospheric height density + gentle cavern depth ramp underground
        float hAboveSea   = max(wPos.y - 62.0, 0.0);
        float heightStrat = exp(-hAboveSea * 0.017);
        float caveRamp    = mix(smoothstep(6.0, 28.0, t), 1.0, outdoorFactor);
        float airDensity  = baseExtinct * mix(0.46, 1.0, outdoorFactor) * caveRamp * (0.40 + 0.60 * heightStrat);

        // 2. Hardware noisetex 3D animated valley, river & forest mist ribbons (y = 42..98)
        float valleyBand  = exp(-max(wPos.y - 64.0, 0.0) * 0.048) * smoothstep(40.0, 56.0, wPos.y);
        float mistDensity = 0.0;
        if (valleyBand > 0.015 && mistBoost > 0.02) {
            vec3 mp = wPos * vec3(0.024, 0.092, 0.024) + mistWind;
            float n1 = smoothTexNoise3D(noisetex, mp, noiseRes);
            float wisp = n1;
            if (t < 105.0) {
                float n2 = smoothTexNoise3D(noisetex, mp * 2.15 - vec3(frameTimeCounter * 0.08, 0.0, frameTimeCounter * 0.11), noiseRes);
                wisp = mix(n1, n2, 0.35 * (1.0 - smoothstep(45.0, 105.0, t)));
            }
            mistDensity = smoothstep(0.42, 0.86, wisp) * valleyBand * 0.0074 * mistBoost;
        }

        float stepDensity = airDensity + mistDensity;

        // 3. Per-step terrain shadow + stained-glass color + overhead cloud shadow
        // Preserve dramatic sunbeams pouring into cave entrances (eyeSky > 0.005) while skipping deep sealed caves
        vec3 rawSunVis = vec3(0.0);
        bool sampleShadow = (outdoorFactor > 0.04);
#ifdef VOLUMETRIC_LIGHT
        if (t0 < vlLimit && vlNearRamp > 0.001 && eyeSky > 0.005) {
            sampleShadow = true;
        }
#endif
        if (sampleShadow) {
            rawSunVis = sampleVolumetricShadow(
                shadowClipOrigin + shadowClipDir * t, wPos, t,
                outdoorFactor, atm, frameTimeCounter, false, true
            );
        }

        // 4. Physically-coupled integrated crepuscular light shafts (zero extra shadow taps!)
#ifdef VOLUMETRIC_LIGHT
        if (t0 < vlLimit && vlNearRamp > 0.001) {
            float vlDt = max(min(t1, vlLimit) - t0, 0.0);
            float vlHeight    = exp(-max(wPos.y - 66.0, 0.0) * 0.014);
            float vlDistAtten = exp(-t * 0.0105);
            // Sunbeams visibly illuminate drifting valley mist pockets
            float mistCatch = 1.0 + mistDensity * 48.0;
            outGodrays += transmittance * atm.directColor * rawSunVis * (vlBaseGain * vlHeight * vlDistAtten * mistCatch * vlDt);
        }
#endif

        if (stepDensity <= 1e-5) continue;

        // The sky already includes atmospheric colour. Keep exactly the same
        // extinction along its shafts without applying terrain fog twice.
        if (isSky) {
            transmittance *= exp(-stepDensity * dt);
            continue;
        }

        // 5. High-contrast warm sunlit Mie vs cool Rayleigh shadowed fog radiance
        vec3 altFogTint = mix(
            baseFogTint,
            mix(baseFogTint, atm.skyZenith * 1.15, 0.24),
            smoothstep(85.0, 195.0, wPos.y) * outdoorFactor
        );
        vec3 shadowedFog = altFogTint * mix(0.60, 0.82, atm.rainFactor);
        vec3 sunlitFog   = altFogTint * 1.06;
        vec3 stepScatter = mix(shadowedFog, sunlitFog, rawSunVis * outdoorFactor)
                         + atm.directColor * rawSunVis * miePhase * (0.16 + 0.30 * atm.sunsetFactor) * outdoorFactor
                         + atm.skySunsetTint * rawSunVis * 0.28 * outdoorFactor;

#ifdef LIGHTNING_EFFECTS
        // Localized electric sapphire volumetric halo tightly hugging the active lightning bolt
        if (lightningBoltPosition.w > 0.5 && outdoorFactor > 0.08) {
            vec2 toBoltXZ = lightningBoltPosition.xz - sampleFeet.xz;
            float bd2 = dot(toBoltXZ, toBoltXZ) + 95.0;
            stepScatter += vec3(0.28, 0.54, 1.35) * min(240.0 / bd2, 0.85) * outdoorFactor;
        }
#endif

        float stepTrans = exp(-stepDensity * dt);
        inScatter += transmittance * stepScatter * (1.0 - stepTrans);
        transmittance *= stepTrans;
    }

    if (isSky) return;

    // Beyond marchDist (ultra-far terrain near chunk render distance), exact analytical height-fog integral
    if (maxDist > marchDist) {
        float remDist = maxDist - marchDist;
        float startRemY = cameraPosition.y + rayDirWorld.y * marchDist;
        float heightInt = integrateHeightFog(startRemY, rayDirWorld.y, remDist, 62.0, 0.017);
        float effOptDepth = baseExtinct * mix(0.46, 1.0, outdoorFactor) * (0.40 * remDist + 0.60 * heightInt);
        float remTrans = exp(-effOptDepth);
        // No directional scattering beyond the last terrain shadow sample.
        inScatter += transmittance * baseFogTint * (1.0 - remTrans);
        transmittance *= remTrans;
    }

    color = color * transmittance + inScatter;

    // Match the sky along this ray at the render boundary.
    float borderFog = smoothstep(far * 0.64, far * 0.95, maxDist);
    color = mix(color, baseFogTint, borderFog);
#endif
}

// ------------------------------------------------------------------------------
// Standalone shafts for underwater views or disabled atmospheric fog.
// ------------------------------------------------------------------------------
vec3 computeVolumetricLight(
    vec3 rayDirWorld,
    float maxDist,
    AtmosphereParams atm,
    float dither
) {
#ifndef VOLUMETRIC_LIGHT
    return vec3(0.0);
#else
#ifdef DIMENSION_NETHER
    return vec3(0.0);
#else
    float marchLimit = min(maxDist, min(shadowDistance * 0.92, 148.0));
    float nearRamp = smoothstep(0.5, 4.0, marchLimit);
    if (nearRamp <= 0.001) return vec3(0.0);

    float cosTheta = dot(rayDirWorld, atm.lightDir);
    float phase = dualPhaseHG(cosTheta, 0.74, 0.18, 0.28);

    // Precompute affine shadow-clip ray ONCE outside the loop
    mat4 shadowView = resolveStableShadowView(shadowModelView, shadowProjection, cameraPosition,
                                              float(shadowMapResolution));
    vec3 shadowClipOrigin = (shadowProjection * shadowView[3]).xyz;
    vec3 shadowClipDir    = mat3(shadowProjection) * (mat3(shadowView) * rayDirWorld);

    float eyeSky = float(eyeBrightnessSmooth.y) / 240.0;
    float outdoorFactor = smoothstep(0.05, 0.45, eyeSky);
    bool underwater = (isEyeInWater == 1);

    int vlSamples = max(VL_SAMPLES, 1);
    float invSamples = 1.0 / float(vlSamples);
    vec3 scatterAccum = vec3(0.0);
    const float noiseRes = float(noiseTextureResolution);

    for (int i = 0; i < vlSamples; i++) {
        // Exact hybrid linear-quadratic interval weights: sum(localWeight) == 1.0 for every dither & VL_SAMPLES
        float f0 = float(i) * invSamples;
        float f1 = float(i + 1) * invSamples;
        float s0 = mix(f0, f0 * f0, 0.62);
        float s1 = mix(f1, f1 * f1, 0.62);
        float localWeight = s1 - s0;
        float dist = mix(s0, s1, dither) * marchLimit;

        vec3 sampleFeet = rayDirWorld * dist;
        vec3 wPos = cameraPosition + sampleFeet;

        vec3 stepVis = sampleVolumetricShadow(
            shadowClipOrigin + shadowClipDir * dist, wPos, dist,
            outdoorFactor, atm, frameTimeCounter, underwater, !underwater
        );

        float heightDensity = exp(-max(wPos.y - 66.0, 0.0) * 0.014);
        float distAtten = exp(-dist * 0.0105);

        if (underwater) {
            // Subtle animated underwater caustic shimmer along submerged turquoise sunbeams
            vec2 cUV = (wPos.xz - wPos.y * (atm.lightDir.xz / max(atm.lightDir.y, 0.25))) * 0.18
                     + vec2(frameTimeCounter * 0.22, -frameTimeCounter * 0.16);
            float shimmer = 0.72 + 0.56 * smoothTexNoise2D(noisetex, cUV, noiseRes);
            stepVis *= shimmer;
        }

        scatterAccum += stepVis * heightDensity * distAtten * localWeight;
    }

    float moodBoost = 1.0 + atm.sunsetFactor * 2.45 + atm.rainFactor * 0.80;
    vec3 vlColor = atm.directColor;
    if (underwater) {
        vlColor *= vec3(0.28, 0.82, 0.96) * 2.35;
        moodBoost = 1.75;
    }
    float caveGate = mix(0.08, 1.0, outdoorFactor);
    float gainPerBlock = underwater ? 0.185 / 90.0 : 0.00145;
    return scatterAccum * vlColor * phase * moodBoost * VL_STRENGTH
         * gainPerBlock * caveGate * nearRamp * marchLimit;
#endif
#endif
}
#endif // !DIMENSION_NETHER && !DIMENSION_END

#ifdef DIMENSION_NETHER
// ------------------------------------------------------------------------------
// Fantasy 3D Volumetric Nether Atmosphere & Stratified Cavern Mist
// Renders drifting 3D hardware-noisetex biome mist ribbons, glowing golden-amber
// molten vapor hovering above the Y=31 lava sea, bioluminescent spore/spirit
// veil pockets, seamless Nether Roof transition, and exact horizon dissolve!
// Falls back to fast closed-form analytical height-fog when NETHER_VOLUMETRIC_MIST is OFF.
// ------------------------------------------------------------------------------
void applyNetherVolumetricAtmosphere(
    inout vec3 color,
    vec3 rayDirWorld,
    float maxDist,
    vec3 horizonFogCol,
    vec3 exactSkyCol,
    AtmosphereParams atm,
    float dither
) {
    float effDensity = float(NETHER_FOG_DENSITY);
    if (effDensity <= 0.001) return;

    // Biome atmospheric weight: Basalt slightly smokier, Warped/Soul airy & ethereal
    float biomeDensMul = 1.0 + atm.netherBasaltWeight * 0.16 - (atm.netherWarpedWeight + atm.netherSoulWeight) * 0.06;
    float baseExtinct  = 0.0052 * effDensity * biomeDensMul;
    float borderFog    = smoothstep(far * 0.60, far * 0.94, maxDist);

#ifdef NETHER_VOLUMETRIC_MIST
    float marchDist = min(maxDist, min(far * 0.96, 175.0));
    if (marchDist <= 0.05) return;

    const int NETHER_STEPS = 14;
    const float INV_STEPS = 1.0 / float(NETHER_STEPS);
    const float noiseRes = float(noiseTextureResolution);
    float tAnim = mod(frameTimeCounter, 3600.0);
    // Negative Y drift makes buoyant volcanic mist & magical spore ribbons gently RISE upward!
    vec3 drift1 = vec3(tAnim * 0.14, -tAnim * 0.22, tAnim * 0.09);
    vec3 drift2 = vec3(-tAnim * 0.11, -tAnim * 0.34, tAnim * 0.15);

    // Subtle directional forward-glow toward cavern key direction adds painterly aerial depth
    float cosKey = dot(rayDirWorld, atm.lightDir);
    float keyPhase = dualPhaseHG(cosKey, 0.56, 0.12, 0.42);
    float lavaWarmScale = mix(1.0, 0.42, saturate(atm.netherSoulWeight * 0.85 + atm.netherWarpedWeight * 0.45));

    float transmittance = 1.0;
    vec3 inScatter = vec3(0.0);

    for (int i = 0; i < NETHER_STEPS; i++) {
        if (transmittance < 0.03) break;

        float f0 = float(i) * INV_STEPS;
        float f1 = float(i + 1) * INV_STEPS;
        float s0 = mix(f0, f0 * f0, 0.48);
        float s1 = mix(f1, f1 * f1, 0.48);
        float t0 = marchDist * s0;
        float t1 = marchDist * s1;
        float dt = t1 - t0;
        if (dt <= 1e-4) continue;
        float t = mix(t0, t1, dither);

        vec3 wPos = cameraPosition + rayDirWorld * t;

        // Vertical Nether strata: lava sea vapor (Y=24..52), open mid-cavern, subtle roof thinning (Y>126)
        float aboveRoof   = smoothstep(124.0, 136.0, wPos.y);
        float lavaBand    = exp(-abs(wPos.y - 33.0) * 0.080) * (1.0 - aboveRoof);
        float ceilingBand = smoothstep(92.0, 122.0, wPos.y) * (1.0 - aboveRoof);
        float roofThin    = mix(1.0, 0.46, aboveRoof);

        // 2-layer hardware 3D animated billowing mist ribbons
        vec3 mp1 = wPos * vec3(0.022, 0.048, 0.022) + drift1;
        float n1 = smoothTexNoise3D(noisetex, mp1, noiseRes);
        float wisp = n1;
        if (t < 96.0) {
            float n2 = smoothTexNoise3D(noisetex, wPos * vec3(0.052, 0.088, 0.052) + drift2, noiseRes);
            wisp = mix(n1, n2, 0.36 * smoothstep(96.0, 36.0, t));
        }

        // Near-distance ramp keeps immediate foreground crisp while mid/far caverns gain lush depth
        float nearRamp   = smoothstep(3.5, 18.0, t);
        float ribbonDens = smoothstep(0.36, 0.84, wisp) * (0.0046 + 0.0052 * lavaBand) * effDensity * biomeDensMul * nearRamp * roofThin;
        float baseDens   = baseExtinct * (0.72 + 0.38 * lavaBand + 0.16 * ceilingBand) * roofThin;
        float stepDens   = baseDens + ribbonDens;

        // Multi-layered painterly fantasy scatter tint (deepened for high-contrast volcanic silhouettes)
        vec3 stepCol = mix(atm.netherMistCol, horizonFogCol, 0.38) * 0.72;
        // Warm molten golden-amber vapor hovering above the lava sea
        stepCol += atm.netherLavaGlow * (0.16 * lavaBand * lavaWarmScale * (0.65 + 0.70 * wisp));
        // Soft directional cavern glow gives silhouettes depth
        stepCol += atm.netherKeyCol * (keyPhase * 0.10 * (0.45 + 0.55 * wisp) * (1.0 - aboveRoof * 0.5));
        // Subtle darker plum/indigo canopy depth near ceiling
        stepCol = mix(stepCol, atm.skyZenith * 0.95, ceilingBand * 0.42);

#ifdef NETHER_BIOLUMINESCENCE
        // Glowing fantasy mist crests (aqua-violet wisps in Warped, rose-gold in Crimson, spectral cyan in Soul)
        float crestGlow = smoothstep(0.60, 0.90, wisp) * nearRamp;
        vec3 veilTint = mix(atm.netherAuroraA, atm.netherAuroraB, smoothstep(42.0, 110.0, wPos.y));
        float veilStr = mix(0.08, 0.22, saturate(atm.netherWarpedWeight + atm.netherSoulWeight * 0.90 + atm.netherCrimsonWeight * 0.55));
        stepCol += veilTint * (crestGlow * veilStr);
#endif

        // Smooth transition on open Nether Roof
        stepCol = mix(stepCol, horizonFogCol, aboveRoof * 0.65);

        float stepTrans = exp(-stepDens * dt);
        inScatter += transmittance * stepCol * (1.0 - stepTrans);
        transmittance *= stepTrans;
    }

    // Exact analytical tail beyond marchDist
    if (maxDist > marchDist) {
        float remDist = maxDist - marchDist;
        float startY  = cameraPosition.y + rayDirWorld.y * marchDist;
        float hInt    = integrateHeightFog(startY, rayDirWorld.y, remDist, 32.0, 0.018);
        float remOpt  = baseExtinct * (0.62 * remDist + 0.38 * hInt);
        float remTrans = exp(-remOpt);
        inScatter += transmittance * horizonFogCol * (1.0 - remTrans);
        transmittance *= remTrans;
    }

    color = color * transmittance + inScatter;
    color = mix(color, exactSkyCol, borderFog);
#else
    // Fast closed-form analytical height-stratified Nether fog fallback (LOW preset)
    float lavaInt = integrateHeightFog(cameraPosition.y, rayDirWorld.y, maxDist, 32.0, 0.045);
    float optDepth = baseExtinct * (0.68 * maxDist + 0.52 * lavaInt);
    float expFog = 1.0 - exp(-optDepth);
    float lavaShare = saturate(lavaInt / max(maxDist, 1.0));
    float lavaWarmScale = mix(1.0, 0.42, saturate(atm.netherSoulWeight * 0.85 + atm.netherWarpedWeight * 0.45));
    vec3 analTint = mix(atm.netherMistCol, horizonFogCol, 0.50)
                  + atm.netherLavaGlow * (0.18 * lavaShare * lavaWarmScale);
    float totalFog = saturate(max(expFog, borderFog));
    color = mix(color, mix(analTint, exactSkyCol, borderFog), totalFog);
#endif
}
#endif // DIMENSION_NETHER

#ifdef DIMENSION_END
// ------------------------------------------------------------------------------
// Deep-Space Orbital Void Mist & Seamless Horizon Dissolve (Low-Purple Xuan-Cyan)
// Vacuum-clear foreground with delicate 3D drifting abyssal mist beneath floating
// island elevation (Y < 56) and seamless render-border dissolve into deep space.
// Falls back to fast closed-form analytical haze when END_VOID_MIST is OFF.
// ------------------------------------------------------------------------------
void applyEndVoidAtmosphere(
    inout vec3 color,
    vec3 rayDirWorld,
    float maxDist,
    vec3 horizonFogCol,
    vec3 exactSkyCol,
    AtmosphereParams atm,
    float dither
) {
    float effDensity = float(END_FOG_DENSITY);
    float borderFog  = smoothstep(far * 0.68, far * 0.96, maxDist);
    if (effDensity <= 0.001) {
        color = mix(color, exactSkyCol, borderFog);
        return;
    }

    float eb       = float(END_BRIGHTNESS);
    float cosKey   = dot(rayDirWorld, atm.lightDir);
    float starMie  = phaseHG(cosKey, 0.52);
    vec3  voidTint = mix(atm.fogColor, horizonFogCol, 0.45);
    vec3  scatterGlow = atm.directColor * (starMie * 0.014);
#ifdef END_SPACE_ATMOSPHERE
    float horizBelt = exp(-abs(rayDirWorld.y) * 6.2);
    scatterGlow += vec3(0.010, 0.016, 0.024) * horizBelt * eb;
#endif

    // Clean deep-space vacuum base extinction keeps foreground islands crisp & unwashed
    float baseExtinct = 0.00085 * effDensity;

#ifdef END_VOID_MIST
    float marchDist = min(maxDist, min(far * 0.96, 192.0));
    if (marchDist > 0.05) {
        const int END_STEPS = 10;
        const float INV_STEPS = 1.0 / float(END_STEPS);
        const float noiseRes = float(noiseTextureResolution);
        float tAnim = mod(frameTimeCounter, 3600.0);
        vec3 drift1 = vec3(tAnim * 0.06, -tAnim * 0.025, tAnim * 0.045);
        vec3 drift2 = vec3(-tAnim * 0.045, tAnim * 0.020, -tAnim * 0.065);

        float transmittance = 1.0;
        vec3 inScatter = vec3(0.0);

        for (int i = 0; i < END_STEPS; i++) {
            if (transmittance < 0.03) break;
            float f0 = float(i) * INV_STEPS;
            float f1 = float(i + 1) * INV_STEPS;
            float s0 = mix(f0, f0 * f0, 0.54);
            float s1 = mix(f1, f1 * f1, 0.54);
            float t0 = marchDist * s0;
            float t1 = marchDist * s1;
            float dt = t1 - t0;
            if (dt <= 1e-4) continue;
            float t = mix(t0, t1, dither);

            vec3 wPos = cameraPosition + rayDirWorld * t;
            float nearRamp   = smoothstep(14.0, 44.0, t);
            float abyssBand  = smoothstep(66.0, 26.0, wPos.y);
            float islandBand = exp(-abs(wPos.y - 52.0) * 0.055);

            float mistDens = 0.0;
            if (nearRamp > 0.01 && (abyssBand > 0.02 || islandBand > 0.05)) {
                vec3 mp1 = wPos * vec3(0.016, 0.042, 0.016) + drift1;
                float n1 = smoothTexNoise3D(noisetex, mp1, noiseRes);
                float wisp = n1;
                if (t < 110.0) {
                    float n2 = smoothTexNoise3D(noisetex, wPos * vec3(0.036, 0.072, 0.036) + drift2, noiseRes);
                    wisp = mix(n1, n2, 0.34 * smoothstep(110.0, 42.0, t));
                }
                mistDens = smoothstep(0.42, 0.88, wisp)
                         * (0.00095 * islandBand + 0.0028 * abyssBand)
                         * effDensity * nearRamp;
            }

            float stepDens = baseExtinct * (0.45 + 0.55 * nearRamp + 0.65 * abyssBand) + mistDens;
            vec3 stepCol = mix(voidTint, vec3(0.0022, 0.0052, 0.0105) * eb, abyssBand * 0.55)
                         + scatterGlow * (0.45 + 0.55 * islandBand);

            float stepTrans = exp(-stepDens * dt);
            inScatter += transmittance * stepCol * (1.0 - stepTrans);
            transmittance *= stepTrans;
        }

        if (maxDist > marchDist) {
            float remDist  = maxDist - marchDist;
            float startY   = cameraPosition.y + rayDirWorld.y * marchDist;
            float abyssInt = integrateHeightFog(startY, rayDirWorld.y, remDist, 54.0, 0.022);
            float remOpt   = baseExtinct * (0.55 * remDist + 0.45 * abyssInt);
            float remTrans = exp(-remOpt);
            inScatter += transmittance * (voidTint + scatterGlow * 0.35) * (1.0 - remTrans);
            transmittance *= remTrans;
        }

        color = color * transmittance + inScatter;
        color = mix(color, exactSkyCol, borderFog);
    } else {
        color = mix(color, exactSkyCol, borderFog);
    }
#else
    // Fast closed-form analytical deep-space void haze fallback (LOW preset)
    float abyssInt = integrateHeightFog(cameraPosition.y, rayDirWorld.y, maxDist, 54.0, 0.024);
    float optDepth = baseExtinct * (0.52 * maxDist + 0.65 * abyssInt);
    float expFog   = 1.0 - exp(-optDepth);
    vec3 analCol   = voidTint + scatterGlow * 0.40;
    float totalFog = saturate(max(expFog, borderFog));
    color = mix(color, mix(analCol, exactSkyCol, borderFog), totalFog);
#endif
}
#endif // DIMENSION_END

void main() {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    int material = materialAt(colortex2, pixel);
    bool isHand = material == MAT_HAND;
    bool translucentHand = material == MAT_HAND_TRANSLUCENT;
    float depth = translucentHand ? depthBehindHand(pixel) : texelFetch(depthtex0, pixel, 0).r;
    bool isSky = depth >= 0.9999;

    vec3 viewPos  = screenToView(vec3(texcoord, isSky ? 1.0 : depth), gbufferProjectionInverse);
    vec3 feetPos  = viewToFeet(viewPos, gbufferModelViewInverse);
    float dist    = isSky ? far : length(feetPos);
    vec3 worldDir = safeNormalize(feetPos);
    float dither  = ignTemporal(gl_FragCoord.xy, frameCounter);

    // Fetch HDR scene with convective thermal heat shimmer near fire/lava
    float playerVis;
    vec3 color = sampleHeatDistortedScene(texcoord, depth, isSky, isHand, playerVis);

#ifdef DIMENSION_END
    vec3 endLightView = dot(shadowLightPosition, shadowLightPosition) > 0.01 ? shadowLightPosition : sunPosition;
    vec3 sunDir  = viewDirToWorld(safeNormalize(endLightView), gbufferModelViewInverse);
#else
    vec3 sunDir  = viewDirToWorld(safeNormalize(sunPosition), gbufferModelViewInverse);
#endif
    vec3 moonDir = viewDirToWorld(safeNormalize(moonPosition), gbufferModelViewInverse);
    AtmosphereParams atm = computeAtmosphereParams(sunDir, moonDir, rainStrength, thunderStrength);
    atm = applyNetherBiomeMood(atm, fogColor);

#if !defined(DIMENSION_NETHER) && !defined(DIMENSION_END)
    vec3 fogGodrays = vec3(0.0);
    bool integratedVL = false;
    float sunVis = (!isSky && !isHand && isEyeInWater == 0) ? forwardSunVisibility(worldDir, atm) : 1.0;
    AtmosphereParams fogAtm = atm;
    fogAtm.directColor *= sunVis;
    fogAtm.skySunsetTint *= sunVis;
#endif

    // --------------------------------------------------------------------------
    // 1. Immersion Fluids (Underwater / Lava / Powder Snow) OR Atmospheric Fog
    // --------------------------------------------------------------------------
    if (!isHand) {
        if (isEyeInWater == 1) {
            float uwDist = isSky ? far : dist;
            vec3 uwAbsorb = vec3(0.13, 0.048, 0.028);
            vec3 uwTrans = exp(-uwAbsorb * uwDist);
            vec3 uwScatter = vec3(0.025, 0.19, 0.28) * (atm.ambientSky * 0.9 + atm.directColor * 0.25 + vec3(0.04));
            color = color * uwTrans + uwScatter * (1.0 - uwTrans);
        } else if (isEyeInWater == 2) {
            float lavaDist = isSky ? far : dist;
            float lavaFog = 1.0 - exp(-lavaDist * 0.72);
            color = mix(color, vec3(1.65, 0.34, 0.04), lavaFog);
        } else if (isEyeInWater == 3) {
            float snowDist = isSky ? far : dist;
            float snowFog = 1.0 - exp(-snowDist * 0.65);
            color = mix(color, vec3(0.68, 0.80, 0.94), snowFog);
        } else {
            vec3 horizonFogCol = vec3(0.0);
            if (!isSky) {
#ifdef DIMENSION_NETHER
                vec3 horizonDir = safeNormalize(vec3(worldDir.x, 0.0, worldDir.z));
                horizonFogCol = computeSkyColor(horizonDir, atm, frameTimeCounter, moonPhase, false);
                vec3 exactSkyCol = computeSkyColor(worldDir, atm, frameTimeCounter, moonPhase, false);
                applyNetherVolumetricAtmosphere(color, worldDir, dist, horizonFogCol, exactSkyCol, atm, dither);
#elif defined(DIMENSION_END)
                vec3 horizonDir = safeNormalize(vec3(worldDir.x, 0.0, worldDir.z));
                horizonFogCol = computeSkyColor(horizonDir, atm, frameTimeCounter, moonPhase, false);
                vec3 exactSkyCol = computeSkyColor(worldDir, atm, frameTimeCounter, moonPhase, false);
                applyEndVoidAtmosphere(color, worldDir, dist, horizonFogCol, exactSkyCol, atm, dither);
#else
                // At altitude the render boundary is well below the horizon.
                horizonFogCol = computeSkyColor(worldDir, fogAtm, frameTimeCounter, moonPhase, false, sunVis);
#endif
            }
#if !defined(DIMENSION_NETHER) && !defined(DIMENSION_END)
#ifdef VOLUMETRIC_FOG
            if (FOG_DENSITY > 0.001) {
                applyUnifiedVolumetricFog(color, fogGodrays, worldDir, dist, isSky, horizonFogCol, fogAtm, dither);
                integratedVL = true;
            }
#else
            if (!isSky && FOG_DENSITY > 0.001) {
                // Exact Closed-Form Analytical Height Fog fallback when VOLUMETRIC_FOG is toggled OFF
                float baseDensity = mix(0.0017, 0.0068, atm.rainFactor) * FOG_DENSITY;
                baseDensity *= mix(1.0, 1.48, atm.sunsetFactor);

                float eyeSky = float(eyeBrightnessSmooth.y) / 240.0;
                float caveFactor = smoothstep(0.05, 0.45, eyeSky);
                vec3 caveFogCol = vec3(0.007, 0.010, 0.018);
                vec3 fogBaseCol = mix(caveFogCol, horizonFogCol, caveFactor);

                // Subtle directional solar Mie in-scattering gives analytical fog natural atmospheric glow
                float cosSun = dot(worldDir, atm.lightDir);
                float mieTint = phaseHG(cosSun, 0.62) * (0.14 + 0.24 * atm.sunsetFactor) * (1.0 - atm.rainFactor * 0.72) * caveFactor;
                vec3 scatterCol = fogBaseCol + fogAtm.directColor * mieTint + fogAtm.skySunsetTint * 0.16 * caveFactor;

                float heightInt = integrateHeightFog(cameraPosition.y, worldDir.y, dist, 62.0, 0.018);
                float optDepth  = baseDensity * mix(0.45, 1.0, caveFactor) * (0.42 * dist + 0.58 * heightInt);
                float expFog    = 1.0 - exp(-optDepth);
                float borderFog = smoothstep(far * 0.64, far * 0.95, dist);
                float totalFog  = saturate(max(expFog, borderFog));
                color = mix(color, mix(scatterCol, fogBaseCol, borderFog), totalFog);
            }
#endif
#endif
        }
    }

    // --------------------------------------------------------------------------
    // 2. Terrain-Occluded 3D Volumetric Clouds (Overworld Flying In/Above Clouds!)
    // Zero-cost 3-op skip for 99% of ground pixels; soft mountain depth feathering!
    // --------------------------------------------------------------------------
#if !defined(DIMENSION_NETHER) && !defined(DIMENSION_END)
#ifdef VOLUMETRIC_CLOUDS
    if (!isHand && !isSky && isEyeInWater == 0) {
        if (rayMightHitClouds(worldDir, cameraPosition, dist, atm.rainFactor)) {
            vec3 cloudSkyHaze = computeSkyColor(worldDir, atm, frameTimeCounter, moonPhase, false);
            vec4 fgClouds = renderVolumetricCloudsOverTerrain(
                worldDir, cameraPosition, atm, frameTimeCounter, dither, dist, lightningBoltPosition, cloudSkyHaze
            );
            color = color * (1.0 - fgClouds.a) + fgClouds.rgb;
        }
    }
#endif

    // --------------------------------------------------------------------------
    // 3. Foreground Volumetric Light Shafts (Unified or Standalone Sky/Underwater)
    // Skip when submerged in opaque Lava (2) or Powder Snow (3)!
    // --------------------------------------------------------------------------
    if (!isHand && isEyeInWater < 2) {
        if (integratedVL) {
            color += fogGodrays;
        } else {
            color += computeVolumetricLight(worldDir, dist, fogAtm, dither);
        }
    }
#endif

    // Respect blindness / darkness potion effects cleanly
    if (blindness > 0.001) {
        float blindMask = smoothstep(2.0, 7.5, dist) * blindness;
        color *= (1.0 - blindMask * 0.96);
    }
    if (darknessFactor > 0.001) {
        float darkMask = smoothstep(4.0, 18.0, dist) * darknessFactor;
        color *= (1.0 - darkMask * 0.85);
    }

    if (translucentHand) color = compositeHeldItem(color, pixel);
    outColor = vec4(max(color, vec3(0.0)), playerVis);
}
