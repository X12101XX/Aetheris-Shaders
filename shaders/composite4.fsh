#version 330 compatibility
/* RENDERTARGETS: 7 */
// ==============================================================================
// Aetheris Shaders — Composite Pass 4 FSH
// Wide Vertical Gaussian Blur (colortex6 -> colortex7)
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

uniform sampler2D colortex6;
uniform float viewWidth;
uniform float viewHeight;

in vec2 texcoord;

layout(location = 0) out vec4 outBloomV;

void main() {
#ifndef BLOOM_ENABLED
    outBloomV = vec4(0.0);
    return;
#else
    vec2 res = vec2(max(viewWidth, 1.0), max(viewHeight, 1.0));
    vec2 texel = 1.0 / res;
    // Aspect-correct resolution scale matching Pass 3
    float resScale = clamp(res.y / 1080.0, 0.65, 2.25);

    const float offsets[6] = float[6](0.0, 1.6, 3.6, 6.0, 8.8, 12.0);
    const float weights[6] = float[6](0.1786758, 0.1681878, 0.1315431, 0.0763182, 0.0286658, 0.0059472);

    vec4 sum = max(texture(colortex6, texcoord), vec4(0.0)) * weights[0];
    for (int i = 1; i < 6; i++) {
        vec2 off = vec2(0.0, offsets[i] * resScale * texel.y);
        vec4 s1 = max(texture(colortex6, clamp(texcoord + off, vec2(0.001), vec2(0.999))), vec4(0.0));
        vec4 s2 = max(texture(colortex6, clamp(texcoord - off, vec2(0.001), vec2(0.999))), vec4(0.0));
        sum += (s1 + s2) * weights[i];
    }

    outBloomV = max(sum, vec4(0.0));
#endif
}
