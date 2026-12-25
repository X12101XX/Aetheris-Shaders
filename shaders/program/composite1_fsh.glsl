// ==============================================================================
// Aetheris Shaders — Composite Pass 1 FSH
// Thermal Heat-Shimmer Refraction + Unified 3D Raymarched Volumetric Fog (optional)
// + Stained-Glass Colored Godrays + Thunderstorm Lightning Fog Flash
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/atmosphere/sky.glsl"

uniform sampler2D colortex0;
uniform sampler2D colortex2;
uniform sampler2D colortex3;
uniform sampler2D depthtex0;
uniform sampler2D shadowtex0;
uniform sampler2D shadowcolor0;

uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferModelViewInverse;
uniform mat4 shadowModelView;
uniform mat4 shadowProjection;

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
vec3 sampleHeatDistortedScene(vec2 uv, float centerDepth, bool isSky, bool isHand) {
#ifndef HEAT_DISTORTION
    return texture(colortex0, uv).rgb;
#else
    vec3 baseCol = texture(colortex0, uv).rgb;
    if (isHand || isEyeInWater == 1 || isEyeInWater == 3) {
        return baseCol;
    }

    vec2 res = vec2(max(viewWidth, 1.0), max(viewHeight, 1.0));
    vec2 texel = 1.0 / res;
    float resScale = clamp(res.y / 1080.0, 0.65, 2.25);

    float heat = 0.0;
    const float tapPy[3] = float[3](0.0, 18.0, 42.0);
    const float tapW[3]  = float[3](0.85, 1.0, 0.60);
    for (int i = 0; i < 3; i++) {
        vec2 tapUV = clamp(uv - vec2(0.0, tapPy[i] * resScale * texel.y), vec2(0.002), vec2(0.998));
        float td = texture(depthtex0, tapUV).r;
        if (isHandDepth(td) || td >= 0.9998) continue;
        if (!isSky && td > centerDepth + 0.004) continue;

        vec4 ml = texture(colortex2, tapUV);
        int tapMat = int(floor(ml.b * 255.0 + 0.5));
        float srcHeat = 0.0;
        if (tapMat == MAT_FIRE || tapMat == MAT_SOUL_FIRE) {
            srcHeat = 1.0;
        } else if (tapMat == MAT_EMISSIVE_WARM) {
            float em = texture(colortex3, tapUV).a;
            srcHeat = smoothstep(0.55, 0.92, em) * 0.68;
        }
        if (srcHeat > 0.01) {
            vec3 tapView = screenToView(vec3(tapUV, td), gbufferProjectionInverse);
            float tapDist = length(tapView);
            float nearMask = 1.0 - smoothstep(12.0, 34.0, tapDist);
            heat = max(heat, srcHeat * tapW[i] * nearMask);
        }
    }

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
    if (isHandDepth(shimmerDepth) || (!isSky && shimmerDepth < centerDepth - 0.002)) {
        return baseCol;
    }

    vec3 refracted = texture(colortex0, shimmerUV).rgb;
    return mix(baseCol, refracted, saturate(heat * 0.92));
#endif
}

// ------------------------------------------------------------------------------
// Unified 3D Volumetric Fog (Replaces legacy flat fog when VOLUMETRIC_FOG is ON)
// Combines height-stratified aerial perspective, animated 3D valley/forest mist,
// per-step shadow-map sunlit in-scattering (with stained glass!), lightning flash
// scattering, cave haze & exact horizon-matched chunk-border dissolve!
// ------------------------------------------------------------------------------
void applyVolumetricFog(
    inout vec3 color,
    vec3 rayDirWorld,
    float maxDist,
    bool isSky,
    vec3 horizonFogCol,
    AtmosphereParams atm,
    float dither
) {
#ifndef VOLUMETRIC_FOG
    return;
#else
    if (FOG_DENSITY <= 0.001 || isEyeInWater != 0 || isSky) return;

    float eyeSky = float(eyeBrightnessSmooth.y) / 240.0;
    float outdoorFactor = smoothstep(0.05, 0.45, eyeSky);

    // Base atmospheric extinction + golden-hour / rain / morning valley boost
    // Calibrated so rainstorms stay moody & atmospheric without burying nearby trees in milky white fog!
    float weatherMood = max(atm.sunsetFactor * 0.90, max(atm.rainFactor * 0.72, atm.nightFactor * 0.38));
    float baseExtinct = mix(0.0014, 0.0038, atm.rainFactor) * mix(1.0, 1.42, atm.sunsetFactor) * FOG_DENSITY;
    float mistBoost   = mix(0.20, 0.85, weatherMood) * outdoorFactor * FOG_DENSITY;

    float marchDist = min(maxDist, min(far * 0.98, 220.0));
    if (marchDist <= 0.05) return;

    // 14 exact quadratic strata spanning [0, marchDist]: sum(dt) == marchDist regardless of dither!
    const int FOG_STEPS = 14;
    const float INV_FOG_STEPS = 1.0 / float(FOG_STEPS);
    float transmittance = 1.0;
    vec3 inScatter = vec3(0.0);

    float cosTheta = dot(rayDirWorld, atm.lightDir);
    float miePhase = mix(phaseHG(cosTheta, 0.66), phaseHG(cosTheta, 0.14), 0.36);

    vec3 caveFogCol = vec3(0.022, 0.028, 0.042);
    vec3 baseFogTint = mix(caveFogCol, horizonFogCol, outdoorFactor);

    for (int i = 0; i < FOG_STEPS; i++) {
        if (transmittance < 0.03) break;
        float f0 = float(i) * INV_FOG_STEPS;
        float f1 = float(i + 1) * INV_FOG_STEPS;
        float t0 = marchDist * (f0 * f0);
        float t1 = marchDist * (f1 * f1);
        float dt = t1 - t0;
        if (dt <= 1e-4) continue;
        float t = mix(t0, t1, dither);

        vec3 sampleFeet = rayDirWorld * t;
        vec3 wPos = cameraPosition + sampleFeet;

        // 1. Stratified atmospheric height density (clean air up high, denser near ground)
        float hAboveSea = max(wPos.y - 62.0, 0.0);
        float heightStrat = exp(-hAboveSea * 0.017);
        float airDensity = baseExtinct * mix(0.42, 1.0, outdoorFactor) * (0.42 + 0.58 * heightStrat);

        // 2. Animated 3D drifting valley, river & forest mist pockets (y = 46..98)
        float valleyBand = exp(-max(wPos.y - 64.0, 0.0) * 0.052) * smoothstep(38.0, 56.0, wPos.y);
        float mistDensity = 0.0;
        if (valleyBand > 0.015 && mistBoost > 0.02) {
            vec3 mp = wPos * vec3(0.032, 0.085, 0.032) + vec3(frameTimeCounter * 0.13, 0.0, frameTimeCounter * 0.07);
            float n1 = valueNoise3D(mp);
            float n2 = valueNoise3D(mp * 2.1 - vec3(frameTimeCounter * 0.08, 0.0, frameTimeCounter * 0.11));
            float wisp = n1 * 0.65 + n2 * 0.35;
            mistDensity = smoothstep(0.40, 0.86, wisp) * valleyBand * 0.0068 * mistBoost;
        }

        float stepDensity = airDensity + mistDensity;
        if (stepDensity <= 1e-5) continue;

        // 3. Per-step shadow visibility (sunlit fog pockets glow golden; shadowed forests stay cool blue!)
        vec3 sunVis = vec3(outdoorFactor);
        if (outdoorFactor > 0.05 && t < shadowDistance * 0.90) {
            float df = 1.0;
            vec3 sc = feetToShadowScreen(sampleFeet, shadowModelView, shadowProjection, df);
            if (sc.x > 0.002 && sc.x < 0.998 && sc.y > 0.002 && sc.y < 0.998 && sc.z > 0.0001 && sc.z < 0.9999) {
                float sd = texture(shadowtex0, sc.xy).r;
                if (sc.z > sd + 0.00035) {
                    sunVis = vec3(0.14 * outdoorFactor);
#ifdef COLORED_SHADOWS
                    vec4 scol = texture(shadowcolor0, sc.xy);
                    if (scol.a >= 0.12 && scol.a < 0.96) {
                        sunVis = srgbToLinear(scol.rgb) * (1.25 * outdoorFactor);
                    }
#endif
                }
            }
        }

        // Physical single-scattering radiance: horizon aerial tint + sunlit Mie shafts + sunset glow
        vec3 stepScatter = baseFogTint * (0.76 + 0.24 * sunVis)
                         + atm.directColor * sunVis * miePhase * (0.14 + 0.26 * atm.sunsetFactor) * outdoorFactor
                         + atm.skySunsetTint * sunVis * 0.24 * outdoorFactor;

#ifdef LIGHTNING_EFFECTS
        // Localized electric sapphire volumetric halo tightly hugging the active lightning bolt
        // (avoids milky full-screen fog washout during thunderstorms!)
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

    // Beyond marchDist (ultra-far terrain near chunk render distance), extend clean analytical extinction
    if (maxDist > marchDist) {
        float remDist = maxDist - marchDist;
        float remTrans = exp(-remDist * baseExtinct * 0.72);
        inScatter += transmittance * baseFogTint * (1.0 - remTrans);
        transmittance *= remTrans;
    }

    color = color * transmittance + inScatter;

    // Seamless chunk render-distance edge dissolve into exact y=0 horizon sky (zero grey horizon seam!)
    float borderFog = smoothstep(far * 0.62, far * 0.94, maxDist);
    color = mix(color, baseFogTint, borderFog);
#endif
}

// ------------------------------------------------------------------------------
// Raymarched Volumetric Light Shafts (Crepuscular Godrays & Underwater Sunbeams)
// ------------------------------------------------------------------------------
vec3 computeVolumetricLight(
    vec3 rayDirWorld,
    float maxDist,
    bool isSky,
    AtmosphereParams atm,
    float dither
) {
#ifndef VOLUMETRIC_LIGHT
    return vec3(0.0);
#else
#ifdef DIMENSION_NETHER
    return vec3(0.0);
#else
    float marchLimit = min(maxDist, min(shadowDistance * 0.92, 145.0));
    float nearRamp = smoothstep(0.5, 4.0, marchLimit);
    if (nearRamp <= 0.001) return vec3(0.0);

    float cosTheta = dot(rayDirWorld, atm.lightDir);
    float phase = mix(phaseHG(cosTheta, 0.72), phaseHG(cosTheta, 0.20), 0.30);

    int vlSamples = max(VL_SAMPLES, 1);
    float invSamples = 1.0 / float(vlSamples);
    vec3 scatterAccum = vec3(0.0);
    float heightBase = cameraPosition.y;

    for (int i = 0; i < vlSamples; i++) {
        // Exact quadratic stratum interval width: sum(localWeight) == 1.0 for every dither & VL_SAMPLES!
        float f0 = float(i) * invSamples;
        float f1 = float(i + 1) * invSamples;
        float localWeight = (f1 * f1) - (f0 * f0);
        float fSample = mix(f0, f1, dither);
        float dist = fSample * fSample * marchLimit;

        vec3 sampleFeet = rayDirWorld * dist;
        float distortFactor = 1.0;
        vec3 sc = feetToShadowScreen(sampleFeet, shadowModelView, shadowProjection, distortFactor);

        vec3 stepVis = vec3(1.0);
        if (sc.x > 0.002 && sc.x < 0.998 && sc.y > 0.002 && sc.y < 0.998 && sc.z > 0.0001 && sc.z < 0.9999) {
            float sd = texture(shadowtex0, sc.xy).r;
            if (sc.z > sd + 0.00025) {
                vec4 scol = texture(shadowcolor0, sc.xy);
                if (scol.a < 0.12 && isEyeInWater == 1) {
                    stepVis = vec3(0.45, 0.88, 1.0);
                } else {
                    stepVis = vec3(0.0);
#ifdef COLORED_SHADOWS
                    if (scol.a >= 0.12 && scol.a < 0.96) {
                        stepVis = srgbToLinear(scol.rgb) * 1.35;
                    }
#endif
                }
            }
        }

        float worldY = heightBase + sampleFeet.y;
        float heightDensity = exp(-max(worldY - 66.0, 0.0) * 0.014);
        float distAtten = exp(-dist * 0.011);

        scatterAccum += stepVis * heightDensity * distAtten * localWeight;
    }

    float moodBoost = 1.0 + atm.sunsetFactor * 2.45 + atm.rainFactor * 0.85;
    vec3 vlColor = atm.directColor;
    if (isEyeInWater == 1) {
        vlColor *= vec3(0.28, 0.82, 0.96) * 2.35;
        moodBoost = 1.75;
    }
    float eyeSky = float(eyeBrightnessSmooth.y) / 240.0;
    float caveGate = mix(0.10, 1.0, smoothstep(0.05, 0.45, eyeSky));
    // Keep empty blue sky saturated & clean while terrain godrays blaze crisply
    float skyAtten = (isSky && isEyeInWater != 1) ? 0.24 : 1.0;
    // Slight balance when VOLUMETRIC_FOG is also active so combined glow never washes out
#ifdef VOLUMETRIC_FOG
    float vlScale = (isEyeInWater == 1) ? 0.185 : 0.135;
#else
    float vlScale = 0.185;
#endif
    return scatterAccum * vlColor * phase * moodBoost * VL_STRENGTH * vlScale * caveGate * skyAtten * nearRamp * (marchLimit / 90.0);
#endif
#endif
}

void main() {
    float depth = texture(depthtex0, texcoord).r;
    bool isSky  = depth >= 0.9999;
    bool isHand = isHandDepth(depth);

    vec3 viewPos  = screenToView(vec3(texcoord, isSky ? 1.0 : depth), gbufferProjectionInverse);
    vec3 feetPos  = viewToFeet(viewPos, gbufferModelViewInverse);
    float dist    = isSky ? far : length(feetPos);
    vec3 worldDir = safeNormalize(feetPos);
    float dither  = ignTemporal(gl_FragCoord.xy, frameCounter);
    float endY    = cameraPosition.y + feetPos.y;

    // Fetch HDR scene with convective thermal heat shimmer near fire/lava
    vec3 color = sampleHeatDistortedScene(texcoord, depth, isSky, isHand);

    vec3 sunDir  = viewDirToWorld(safeNormalize(sunPosition), gbufferModelViewInverse);
    vec3 moonDir = viewDirToWorld(safeNormalize(moonPosition), gbufferModelViewInverse);
    AtmosphereParams atm = computeAtmosphereParams(sunDir, moonDir, rainStrength, thunderStrength);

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
        } else if (!isSky && FOG_DENSITY > 0.001) {
            // Exact y=0 horizon sky match ensures distant sea & mountains dissolve seamlessly into sky!
            vec3 horizonDir = safeNormalize(vec3(worldDir.x, 0.0, worldDir.z));
            vec3 horizonFogCol = computeSkyColor(horizonDir, atm, frameTimeCounter, moonPhase, false);

#ifdef VOLUMETRIC_FOG
            // Unified 3D Raymarched Volumetric Fog (replaces flat exponential fog!)
            applyVolumetricFog(color, worldDir, dist, isSky, horizonFogCol, atm, dither);
#else
            // Lightweight Analytical Height Fog fallback when VOLUMETRIC_FOG is toggled OFF
            float eyeY = cameraPosition.y;
            float midY = 0.5 * (eyeY + endY);
            float avgH = max(midY - 62.0, 0.0);
            float heightFactor = exp(-avgH * 0.018);

            float baseDensity = mix(0.0018, 0.0075, atm.rainFactor) * FOG_DENSITY;
            baseDensity *= mix(1.0, 1.55, atm.sunsetFactor);

            float eyeSky = float(eyeBrightnessSmooth.y) / 240.0;
            float caveFactor = smoothstep(0.05, 0.45, eyeSky);
            vec3 caveFogCol = vec3(0.022, 0.028, 0.042);
            horizonFogCol = mix(caveFogCol, horizonFogCol, caveFactor);
            baseDensity *= mix(0.45, 1.0, caveFactor);

            float expFog = 1.0 - exp(-dist * baseDensity * (0.45 + 0.55 * heightFactor));
            float borderFog = smoothstep(far * 0.62, far * 0.94, dist);
            float totalFog = saturate(max(expFog, borderFog));
            color = mix(color, horizonFogCol, totalFog);
#endif
        }
    }

    // --------------------------------------------------------------------------
    // 2. Additive Volumetric Light Shafts (Crepuscular Godrays & Underwater Beams)
    // Skip when submerged in opaque Lava (2) or Powder Snow (3)!
    // --------------------------------------------------------------------------
    if (!isHand && isEyeInWater < 2) {
        vec3 godrays = computeVolumetricLight(worldDir, dist, isSky, atm, dither);
        color += godrays;
    }

    // Respect blindness / darkness potion effects cleanly
    if (blindness > 0.001) {
        float blindMask = smoothstep(2.0, 7.5, dist) * blindness;
        color *= (1.0 - blindMask * 0.96);
    }
    if (darknessFactor > 0.001) {
        float darkMask = smoothstep(4.0, 18.0, dist) * darknessFactor;
        color *= (1.0 - darkMask * 0.85);
    }

    outColor = vec4(max(color, vec3(0.0)), 1.0);
}
