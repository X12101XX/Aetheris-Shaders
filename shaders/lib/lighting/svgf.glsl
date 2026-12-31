// SVGF edge-aware à-trous filtering of demodulated voxel irradiance.
#ifndef AETHERIS_SVGF_GLSL
#define AETHERIS_SVGF_GLSL

#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"

uniform sampler2D colortex10; // View depth, encoded world normal, history length
uniform mat4 gbufferModelView;
uniform mat4 gbufferProjectionInverse;
uniform int frameCounter;

vec4 evaluateSVGFAtrous(sampler2D irradVarTex, int stepSize) {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    ivec2 size = textureSize(colortex10, 0);
    vec4 center = texelFetch(irradVarTex, pixel, 0);
    vec4 meta = texelFetch(colortex10, pixel, 0);
    if (meta.a <= 0.0) return center;

    // Measure separation perpendicular to the receiver. A depth threshold
    // scaled by the wavelet stride leaks light across parallel walls.
    vec3 normal = decodeNormal(meta.gb);
    vec3 viewN = worldDirToView(normal, gbufferModelView);
    vec2 uv = (vec2(pixel) + 0.5) / vec2(size) - rasterJitterUV(frameCounter, size);
    vec3 ray = screenToView(vec3(uv, 0.5), gbufferProjectionInverse);
    float planeSlope = dot(ray, viewN) / -ray.z;
    vec2 pixelSlope = 2.0 * viewN.xy * vec2(gbufferProjectionInverse[0][0], gbufferProjectionInverse[1][1]) / vec2(size);
    float phiZ = max(0.015, 0.0015 * meta.r);
    float centerLuma = luminance(center.rgb);

    // Compact 3x3 kernel at strides 1, 2 and 4.
    const float kernel[2] = float[2](1.0, 0.75);
    vec3 sumRGB = center.rgb;
    float sumVar = center.a;
    float sumW = 1.0;
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            if (x == 0 && y == 0) continue;
            ivec2 offset = ivec2(x, y) * stepSize;
            ivec2 p = pixel + offset;
            if (any(lessThan(p, ivec2(0))) || any(greaterThanEqual(p, size))) continue;
            vec4 m = texelFetch(colortex10, p, 0);
            if (m.a <= 0.0) continue;
            float planeError = abs(planeSlope * (m.r - meta.r) + dot(pixelSlope, vec2(offset)) * m.r);
            if (planeError > 3.0 * phiZ) continue;
            float ndot = saturate(dot(normal, decodeNormal(m.gb)));
            if (ndot < 0.85) continue;
            // Prevent multi-pixel à-trous strides from jumping over a thin
            // partition wall or pillar onto a coplanar floor/wall behind it.
            if (stepSize >= 2) {
                ivec2 midOffset = offset >> 1;
                vec4 mMid = texelFetch(colortex10, pixel + midOffset, 0);
                if (mMid.a <= 0.0) continue;
                float midPlaneError = abs(planeSlope * (mMid.r - meta.r) + dot(pixelSlope, vec2(midOffset)) * mMid.r);
                if (midPlaneError > 3.0 * phiZ || dot(normal, decodeNormal(mMid.gb)) < 0.85) continue;
            }

            vec4 s = texelFetch(irradVarTex, p, 0);
            // A dark, low-variance centre must still accept noisy bright neighbours.
            float phiL = 0.10 + 0.12 * centerLuma + 4.0 * sqrt(max(center.a, s.a));
            float w = kernel[abs(x)] * kernel[abs(y)] * sq(pow4(pow4(ndot)));
            w *= exp(-sq(planeError / phiZ) - abs(luminance(s.rgb) - centerLuma) / phiL);
            sumRGB += s.rgb * w;
            sumVar += s.a * w * w;
            sumW += w;
        }
    }

    // Variance of a weighted mean uses the square of the total weight.
    return vec4(sumRGB / sumW, sumVar / sq(sumW));
}

#endif
