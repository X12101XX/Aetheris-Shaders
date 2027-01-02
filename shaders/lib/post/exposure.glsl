// ==============================================================================
// Aetheris Shaders — Histogram Auto-Exposure SSBO & Metering Utilities
// Core Principle: Small bright sources naturally overexpose into bloom;
// exposure only pulls back when large-area overexposure dominates the frame.
// ==============================================================================
#ifndef AETHERIS_EXPOSURE_GLSL
#define AETHERIS_EXPOSURE_GLSL

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

const int   AE_HIST_BINS   = 64;
const float LOG_LUMA_MIN   = -10.0;
const float LOG_LUMA_MAX   = 6.0;
const float LOG_LUMA_RANGE = 16.0;

layout(std430, binding = 0) buffer AutoExposureBuffer {
    uint  histBins[64];
    float adaptedExposure;
    float targetExposure;
    float avgLogLuma;
    float overexposedFrac;
    uint  initialized;
    uint  validPixels;
    uint  pad0;
    uint  pad1;
};

// Perceptual metering luminance: slight max-channel blend ensures saturated violet amethyst,
// cyan soul fire, and crimson redstone contribute fairly instead of under-metering.
float meteringLuminance(vec3 c) {
    vec3 safe = max(c, vec3(0.0));
    return mix(luminance(safe), maxOf(safe) * 0.72, 0.22);
}

int lumaToHistBin(float luma) {
    if (luma <= 1e-4) return 0;
    float logL = clamp(log2(luma), LOG_LUMA_MIN, LOG_LUMA_MAX);
    float norm = (logL - LOG_LUMA_MIN) / LOG_LUMA_RANGE;
    return clamp(int(floor(norm * float(AE_HIST_BINS - 1) + 0.5)), 0, AE_HIST_BINS - 1);
}

float histBinToLogLuma(int bin) {
    float norm = (float(bin) + 0.5) / float(AE_HIST_BINS);
    return LOG_LUMA_MIN + norm * LOG_LUMA_RANGE;
}

float getAutoExposureMultiplier(float fallbackExp) {
#ifdef AUTO_EXPOSURE
    if (initialized == 0u) return fallbackExp;
    float ae = adaptedExposure;
    if (isnan(ae) || isinf(ae) || ae <= 0.01) return fallbackExp;
#ifdef DIMENSION_NETHER
    return clamp(ae, 0.32, 1.85);
#elif defined(DIMENSION_END)
    return clamp(ae, 0.62, 1.48);
#else
    return clamp(ae, 0.38, 2.05);
#endif
#else
    return fallbackExp;
#endif
}

#endif
