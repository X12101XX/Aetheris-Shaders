// ==============================================================================
// Aetheris Shaders — Composite Pass 3 FSH (Shared by Overworld & Nether)
// Exposure-Aware Karis HDR Bloom Extraction + Edge-Firefly Stabilizer
// + Wide Horizontal Gaussian Blur
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/post/exposure.glsl"

uniform sampler2D colortex0;
uniform float viewWidth;
uniform float viewHeight;
#ifdef DIMENSION_END
uniform float endFlashIntensity;
#endif

in vec2 texcoord;

layout(location = 0) out vec4 outBloomH;

vec3 sanitizeBloomTap(vec3 c) {
    return (any(isnan(c)) || any(isinf(c))) ? vec3(0.0) : max(c, vec3(0.0));
}

vec4 extractBloom(vec2 uv, vec2 texel, float effExp) {
    vec2 cUV = clamp(uv, vec2(0.001), vec2(0.999));
    vec3 c = sanitizeBloomTap(texture(colortex0, cUV).rgb) * effExp;

    float luma = luminance(c);
    float maxC = maxOf(c);
    float energy = mix(luma, maxC, 0.42);

    if (energy > 5.0) {
        vec3 n1 = sanitizeBloomTap(texture(colortex0, clamp(cUV + vec2( texel.x, 0.0), vec2(0.001), vec2(0.999))).rgb) * effExp;
        vec3 n2 = sanitizeBloomTap(texture(colortex0, clamp(cUV - vec2( texel.x, 0.0), vec2(0.001), vec2(0.999))).rgb) * effExp;
        vec3 n3 = sanitizeBloomTap(texture(colortex0, clamp(cUV + vec2(0.0,  texel.y), vec2(0.001), vec2(0.999))).rgb) * effExp;
        vec3 n4 = sanitizeBloomTap(texture(colortex0, clamp(cUV - vec2(0.0,  texel.y), vec2(0.001), vec2(0.999))).rgb) * effExp;
        vec3 nMax = max(max(n1, n2), max(n3, n4));
        vec3 nAvg = 0.25 * (n1 + n2 + n3 + n4);
        c = min(c, max(nMax * 1.35 + nAvg * 0.45, vec3(3.2)));
        luma   = luminance(c);
        maxC   = maxOf(c);
        energy = mix(luma, maxC, 0.42);
    }

    float threshold = 1.18;
#ifdef DIMENSION_END
#ifdef END_FLASH_EFFECTS
    float efBloom = (isnan(endFlashIntensity) || isinf(endFlashIntensity)) ? 0.0 : clamp(endFlashIntensity, 0.0, 1.0);
    // Keep flash sky corona & specular glints blooming crisply without washing lit End Stone terrain
    threshold = mix(1.18, 1.44, efBloom);
#endif
#endif
    float knee = 0.52;
    float soft = clamp(energy - threshold + knee, 0.0, 2.0 * knee);
    soft = (soft * soft) / max(4.0 * knee, 1e-4);
    float contrib = max(soft, energy - threshold) / max(energy, 1e-4);
    vec3 bloom = c * contrib;

    float karis = 1.0 / (1.0 + max(luminance(bloom), maxOf(bloom) * 0.45) * 0.24);
    bloom = min(bloom * karis, vec3(6.5));

    float ultraMask = smoothstep(3.4, 10.5, energy) * clamp((energy - 3.0) * 0.10, 0.0, 1.15);
    return vec4(bloom, ultraMask);
}

void main() {
#ifndef BLOOM_ENABLED
    outBloomH = vec4(0.0);
    return;
#else
    vec2 res = vec2(max(viewWidth, 1.0), max(viewHeight, 1.0));
    vec2 texel = 1.0 / res;
    float resScale = clamp(res.y / 1080.0, 0.65, 2.25);

    float dimExp = 1.0;
#ifdef DIMENSION_NETHER
    dimExp = 0.96;
#endif
    float effExp = getAutoExposureMultiplier(1.0) * float(EXPOSURE) * dimExp;

    const float offsets[6] = float[6](0.0, 1.6, 3.6, 6.0, 8.8, 12.0);
    const float weights[6] = float[6](0.1786758, 0.1681878, 0.1315431, 0.0763182, 0.0286658, 0.0059472);

    vec4 sum = extractBloom(texcoord, texel, effExp) * weights[0];
    for (int i = 1; i < 6; i++) {
        vec2 off = vec2(offsets[i] * resScale * texel.x, 0.0);
        sum += (extractBloom(texcoord + off, texel, effExp) + extractBloom(texcoord - off, texel, effExp)) * weights[i];
    }

    outBloomH = max(sum, vec4(0.0));
#endif
}
