// ==============================================================================
// Aetheris Shaders — Composite Pass 5 FSH (Shared by Overworld & Nether)
// 3-Scale Cinema HDR Bloom + Optional Kodak 35mm Halation & Anamorphic Shimmer
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

#ifdef BLOOM_ENABLED
const bool colortex7MipmapEnabled = true;
#endif
uniform sampler2D colortex7;
uniform float viewWidth;
uniform float viewHeight;

in vec2 texcoord;

layout(location = 0) out vec4 outFinalBloom;

#ifdef CINEMATIC_HALATION
// The input already has a ~4 px Gaussian footprint at 1080p. Overlap
// footprints across the entire streak and normalize the truncated kernel.
vec3 anamorphicBloom(vec2 uv, float pixelScale, vec4 center) {
    vec3 streak = center.rgb * saturate(center.a);
    float sum = 1.0;
    for (int i = 1; i <= 15; ++i) {
        float x = float(i) * 4.0;
        float weight = exp(-0.5 * sq(x / 20.0));
        vec2 dx = vec2(x * pixelScale, 0.0);
        vec4 l = max(textureLod(colortex7, clamp(uv - dx, vec2(0.0), vec2(1.0)), 0.0), vec4(0.0));
        vec4 r = max(textureLod(colortex7, clamp(uv + dx, vec2(0.0), vec2(1.0)), 0.0), vec4(0.0));
        streak += (l.rgb * saturate(l.a) + r.rgb * saturate(r.a)) * weight;
        sum += 2.0 * weight;
    }
    return streak / sum;
}
#endif

// Filter adjacent mip texels with a normalized 1-2-1 kernel. Wide taps
// cover the whole source footprint without pixel-dependent rotations.
vec4 bloomLevel(vec2 uv, int requested) {
    int level = min(requested, textureQueryLevels(colortex7) - 1);
    vec2 stepUV = 1.0 / vec2(textureSize(colortex7, level));
    vec4 sum = vec4(0.0);
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            vec2 tapUV = clamp(uv + vec2(x,y) * stepUV, vec2(0.0), vec2(1.0));
            float weight = float((2 - abs(x)) * (2 - abs(y))) * (1.0 / 16.0);
            sum += max(textureLod(colortex7, tapUV, float(level)), vec4(0.0)) * weight;
        }
    }
    return sum;
}

void main() {
#ifndef BLOOM_ENABLED
    outFinalBloom = vec4(0.0);
    return;
#else
    vec2 res = vec2(max(viewWidth, 1.0), max(viewHeight, 1.0));
    vec2 texel = 1.0 / res;
    float resScale = clamp(res.y / 1080.0, 0.65, 2.25);

    vec4 tight = max(textureLod(colortex7, texcoord, 0.0), vec4(0.0));
    float lod = log2(20.0 * resScale);
    int level = int(floor(lod));
    vec4 lo = bloomLevel(texcoord, level);
    vec4 mid = bloomLevel(texcoord, level + 1);
    vec4 hi = bloomLevel(texcoord, level + 2);
    vec4 medBloom = mix(lo, mid, fract(lod));
    vec4 wideBloom = mix(mid, hi, fract(lod));
    vec3 combined = tight.rgb * 0.24 + medBloom.rgb * 0.44 + wideBloom.rgb * 0.32;

#ifdef CINEMATIC_HALATION
    vec4 halo = mix(medBloom, wideBloom, 0.35);
    vec3 halationAccum = halo.rgb * saturate(halo.a);
    float halEnergy = halationAccum.r + halationAccum.g + halationAccum.b;
    float warmth = smoothstep(0.22, 0.60, halationAccum.r / max(halEnergy, 1e-4));
#ifdef DIMENSION_END
    vec3 halTint = mix(vec3(0.86, 0.96, 1.10), vec3(1.36, 0.52, 0.18), warmth);
#else
    vec3 halTint = mix(vec3(0.96, 0.94, 1.12), vec3(1.40, 0.44, 0.14), warmth);
#endif
    combined += halationAccum * halTint * 0.22;

    combined += anamorphicBloom(texcoord, resScale * texel.x, tight) * 0.15;
#endif

    if (any(isnan(combined)) || any(isinf(combined))) {
        combined = vec3(0.0);
    }
    outFinalBloom = vec4(max(combined, vec3(0.0)), 1.0);
#endif
}
