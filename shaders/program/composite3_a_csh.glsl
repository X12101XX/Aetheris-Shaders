// ==============================================================================
// Aetheris Shaders — Composite Compute Pass 3A: Histogram Auto-Exposure Reduction
// Core Principle:
//   - Trims bottom 38% shadows & top (1 - AUTO_EXP_HIGH_PERCENTILE) highlights
//     so small bright lamps, sun disk, lava falls & amethyst crystals naturally
//     overexpose into bloom without darkening the entire scene.
//   - Measures overexposed pixel area at baseTargetExp; ONLY pulls exposure back
//     when overexposedFrac exceeds AUTO_EXP_OVEREXPOSE_AREA!
//   - Asymmetric temporal adaptation with +-0.025 EV hysteresis deadband.
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/post/exposure.glsl"

layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;
const ivec3 workGroups = ivec3(1, 1, 1);

uniform float frameTime;
#ifdef DIMENSION_END
uniform float endFlashIntensity;
uniform float previousEndFlashIntensity;
#endif

shared uint sBins[64];

float percentileLogLuma(uint totalW, float pct) {
    if (totalW == 0u) return -2.0;
    float targetW = float(totalW) * clamp(pct, 0.0, 1.0);
    float accum = 0.0;
    for (int i = 0; i < AE_HIST_BINS; i++) {
        float bw = float(sBins[i]);
        if (accum + bw >= targetW) {
            return histBinToLogLuma(i);
        }
        accum += bw;
    }
    return histBinToLogLuma(AE_HIST_BINS - 1);
}

void main() {
    uint tid = gl_LocalInvocationIndex;
    sBins[tid] = histBins[tid];
    // Reset histogram immediately for next frame
    histBins[tid] = 0u;
    barrier();

    if (tid != 0u) return;

#ifndef AUTO_EXPOSURE
    adaptedExposure = 1.0;
    targetExposure  = 1.0;
    overexposedFrac = 0.0;
    initialized     = 1u;
    return;
#else
    uint totalW = 0u;
    for (int i = 0; i < AE_HIST_BINS; i++) {
        totalW += sBins[i];
    }
    validPixels = totalW;
    if (totalW < 16u) {
        if (initialized == 0u) {
            adaptedExposure = 1.0;
            targetExposure  = 1.0;
            avgLogLuma      = -2.0;
            overexposedFrac = 0.0;
            initialized     = 1u;
        }
        return;
    }

    // 1. Percentile-trimmed weighted average log2 luminance
#ifdef DIMENSION_END
    // Deep-space vacuum sky naturally fills ~40-60% of exterior End views;
    // raise lower trim so ink-black space never pumps exposure into island whiteout.
    float lowCut  = float(totalW) * 0.48;
#else
    float lowCut  = float(totalW) * 0.38;
#endif
    float highCut = float(totalW) * float(AUTO_EXP_HIGH_PERCENTILE);
    float cum = 0.0;
    float trimLogSum = 0.0;
    float trimW = 0.0;

    for (int i = 0; i < AE_HIST_BINS; i++) {
        float bw = float(sBins[i]);
        float bStart = cum;
        float bEnd   = cum + bw;
        float ovStart = max(bStart, lowCut);
        float ovEnd   = min(bEnd, highCut);
        if (ovEnd > ovStart) {
            float takeW = ovEnd - ovStart;
            trimLogSum += histBinToLogLuma(i) * takeW;
            trimW += takeW;
        }
        cum = bEnd;
    }

    float trimmedLogL = (trimW > 1.0) ? (trimLogSum / trimW) : percentileLogLuma(totalW, 0.55);
    float trimmedLuma = exp2(clamp(trimmedLogL, LOG_LUMA_MIN, LOG_LUMA_MAX));
    avgLogLuma = trimmedLogL;

    // 2. Calibrated key value (keeps daytime clouds radiant & sky vivid; caves & Nether moody!)
#ifdef DIMENSION_NETHER
    float keyBase   = 0.24;
    float minExp    = 0.32;
    float maxExp    = 1.85;
    float overKnee  = 2.20;
    float guardRef  = 1.85;
    float scotopicShift = mix(0.72, 1.05, smoothstep(-5.5, 0.5, trimmedLogL));
#elif defined(DIMENSION_END)
    float keyBase   = 0.22;
    float minExp    = 0.62;
    float maxExp    = 1.48;
    float overKnee  = 2.65;
    float guardRef  = 2.10;
    float scotopicShift = mix(0.78, 1.04, smoothstep(-5.5, 0.0, trimmedLogL));
#ifdef END_FLASH_EFFECTS
    float efCur  = (isnan(endFlashIntensity) || isinf(endFlashIntensity)) ? 0.0 : clamp(endFlashIntensity, 0.0, 1.0);
    float efPrev = (isnan(previousEndFlashIntensity) || isinf(previousEndFlashIntensity)) ? 0.0 : clamp(previousEndFlashIntensity, 0.0, 1.0);
    float efLevel = max(efCur, efPrev);
    float efDelta = abs(efCur - efPrev);
    // Allow intentional dramatic flash brilliance to shine without collapsing scene exposure
    overKnee = mix(overKnee, overKnee * 1.42, efLevel);
    guardRef = mix(guardRef, guardRef * 1.24, efLevel);
#endif
#else
    float keyBase   = 0.50;
    float minExp    = 0.78;
    float maxExp    = 2.05;
    float overKnee  = 3.40;
    float guardRef  = 2.60;
    float scotopicShift = mix(0.68, 1.08, smoothstep(-5.5, 0.5, trimmedLogL));
#endif
    float keyVal = keyBase * scotopicShift;
    float baseTargetExp = clamp(keyVal / max(trimmedLuma, 0.002), minExp, maxExp);

    // 3. Large-Area Overexposure Detection at baseTargetExp
    float overW = 0.0;
    for (int i = 0; i < AE_HIST_BINS; i++) {
        float binLuma = exp2(histBinToLogLuma(i));
        if (binLuma * baseTargetExp > overKnee) {
            overW += float(sBins[i]);
        }
    }
    float overFrac = overW / float(totalW);
    overexposedFrac = overFrac;

    // 4. Only pull back exposure when large-area overexposure exceeds threshold
    float thresh = float(AUTO_EXP_OVEREXPOSE_AREA);
    float guardBlend = smoothstep(thresh, thresh + 0.22, overFrac);
    float p82Luma = exp2(clamp(percentileLogLuma(totalW, 0.82), LOG_LUMA_MIN, LOG_LUMA_MAX));
    float guardExp = clamp(guardRef / max(p82Luma, 0.01), minExp, maxExp);

    float finalTarget = clamp(mix(baseTargetExp, min(baseTargetExp, guardExp), guardBlend), minExp, maxExp);
    targetExposure = finalTarget;

    // 5. Temporal eye adaptation in EV (log2) space with hysteresis deadband
    if (initialized == 0u || isnan(adaptedExposure) || isinf(adaptedExposure) || adaptedExposure <= 0.01) {
        adaptedExposure = finalTarget;
        initialized = 1u;
        return;
    }

    float dt = clamp(frameTime, 0.001, 0.25);
    float curEV = log2(max(adaptedExposure, 0.01));
    float tgtEV = log2(max(finalTarget, 0.01));
    float diffEV = tgtEV - curEV;

    // Ignore tiny +-0.025 EV fluctuations to prevent micro-movement flicker
    if (abs(diffEV) < 0.025) {
        return;
    }

    float speed = (diffEV < 0.0 ? 2.2 : 0.85) * float(AUTO_EXP_SPEED);
#ifdef DIMENSION_END
#ifdef END_FLASH_EFFECTS
    // Protect auto-exposure against violent breathing/darkening during transient End Flashes:
    // softly cushion peak brightness (-0.40 EV max dive) while slowing downward slam and
    // smoothly assisting recovery as the flash decays back to deep-space equilibrium.
    if (efLevel > 0.01) {
        if (diffEV < 0.0) {
            float flashDamp = saturate(efLevel * 1.05 + efDelta * 4.5);
            diffEV = max(diffEV, mix(diffEV, -0.40, flashDamp * 0.85));
            speed *= mix(1.0, 0.32, flashDamp);
        } else if (efCur < efPrev - 0.004) {
            speed *= mix(1.0, 1.80, saturate(efDelta * 7.0 + (1.0 - efCur) * 0.45));
        }
    }
#endif
#endif
    float k = 1.0 - exp(-speed * dt);
    float nextEV = curEV + diffEV * k;
    adaptedExposure = clamp(exp2(nextEV), minExp, maxExp);
#endif
}
