#version 330 compatibility
/* RENDERTARGETS: 6 */
// ==============================================================================
// Aetheris Shaders — Composite Pass 3 FSH
// Karis-Weighted Soft HDR Bloom Extraction + Edge-Firefly Stabilizer
// + Wide Horizontal Gaussian Blur
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

uniform sampler2D colortex0;
uniform float viewWidth;
uniform float viewHeight;

in vec2 texcoord;

layout(location = 0) out vec4 outBloomH;

vec3 sanitizeBloomTap(vec3 c) {
    return (any(isnan(c)) || any(isinf(c))) ? vec3(0.0) : max(c, vec3(0.0));
}

// Dual-tier cinema HDR bloom extraction with 1-pixel edge-peek firefly stabilization:
// Prevents isolated 1-pixel sun peeks through waving tree leaves / block edges from
// strobing the bloom halo, while preserving blazing Fire, Lightning & Sun glow!
vec4 extractBloom(vec2 uv, vec2 texel) {
    vec2 cUV = clamp(uv, vec2(0.001), vec2(0.999));
    vec3 c = texture(colortex0, cUV).rgb;
    if (any(isnan(c)) || any(isinf(c))) return vec4(0.0);
    c = max(c, vec3(0.0));

    float luma = luminance(c);
    float maxC = maxOf(c);
    float energy = mix(luma, maxC, 0.42);

    // Suppress isolated 1-pixel extreme spikes (e.g. sun peeking through 1px leaf gap)
    if (energy > 5.0) {
        vec3 n1 = sanitizeBloomTap(texture(colortex0, clamp(cUV + vec2( texel.x, 0.0), vec2(0.001), vec2(0.999))).rgb);
        vec3 n2 = sanitizeBloomTap(texture(colortex0, clamp(cUV - vec2( texel.x, 0.0), vec2(0.001), vec2(0.999))).rgb);
        vec3 n3 = sanitizeBloomTap(texture(colortex0, clamp(cUV + vec2(0.0,  texel.y), vec2(0.001), vec2(0.999))).rgb);
        vec3 n4 = sanitizeBloomTap(texture(colortex0, clamp(cUV - vec2(0.0,  texel.y), vec2(0.001), vec2(0.999))).rgb);
        vec3 nMax = max(max(n1, n2), max(n3, n4));
        vec3 nAvg = 0.25 * (n1 + n2 + n3 + n4);
        // If center is an isolated bright pixel surrounded by dark foliage, softly bound it
        c = min(c, max(nMax * 1.35 + nAvg * 0.45, vec3(3.2)));
        luma   = luminance(c);
        maxC   = maxOf(c);
        energy = mix(luma, maxC, 0.42);
    }

    float threshold = 1.18;
    float knee = 0.55;
    float soft = clamp(energy - threshold + knee, 0.0, 2.0 * knee);
    soft = (soft * soft) / max(4.0 * knee, 1e-4);
    float contrib = max(soft, energy - threshold) / max(energy, 1e-4);
    vec3 bloom = c * contrib;

    float karis = 1.0 / (1.0 + max(luminance(bloom), maxOf(bloom) * 0.45) * 0.14);
    bloom = min(bloom * karis, vec3(9.5));

    float ultraMask = smoothstep(2.6, 8.5, energy) * clamp((energy - 2.2) * 0.11, 0.0, 1.35);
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

    const float offsets[6] = float[6](0.0, 1.6, 3.6, 6.0, 8.8, 12.0);
    const float weights[6] = float[6](0.1786758, 0.1681878, 0.1315431, 0.0763182, 0.0286658, 0.0059472);

    vec4 sum = extractBloom(texcoord, texel) * weights[0];
    for (int i = 1; i < 6; i++) {
        vec2 off = vec2(offsets[i] * resScale * texel.x, 0.0);
        sum += (extractBloom(texcoord + off, texel) + extractBloom(texcoord - off, texel)) * weights[i];
    }

    outBloomH = max(sum, vec4(0.0));
#endif
}
