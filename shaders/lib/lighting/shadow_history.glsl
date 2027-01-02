// The outer radial projection changes texel density as the camera travels.
// Reproject only its scalar visibility. Depth in G is positive for opaque
// surfaces and negative for translucent ones. Zero means no usable history.
#ifndef AETHERIS_SHADOW_HISTORY_GLSL
#define AETHERIS_SHADOW_HISTORY_GLSL

uniform sampler2D colortex8;
uniform mat4 gbufferPreviousProjection;
uniform mat4 gbufferPreviousModelView;
uniform vec3 previousCameraPosition;

float distantShadowWeight(vec3 feetPos, mat4 shadowView, mat4 proj) {
#if SHADOW_QUALITY == 0
    return 0.0;
#else
    vec3 local = mat3(shadowView) * feetPos;
    float r = length((mat3(proj) * local).xy);
    return smoothstep(SHADOW_CORE - 0.025, SHADOW_JOIN, r);
#endif
}

// Keep temporal stabilization active across static terrain (moderated in the
// near core for slow sun rotation, full strength in the nonlinear outer zone),
// while bypassing moving player shadows so they never ghost.
float shadowHistoryWeight(vec3 feetPos, mat4 shadowView, mat4 proj, float playerOcclusion) {
#if SHADOW_QUALITY == 0
    return 0.0;
#else
    if (playerOcclusion > 0.0) return 0.0;
#ifdef AETHERIS_SHADOW_GRID_GLSL
    // Drop stale shadow history immediately whenever the shadow light basis jumps
    // (such as End Flash shadow activation/re-aiming) so old shadows never ghost.
    if (shadowBasisJumped()) return 0.0;
#endif
    return mix(0.55, 1.0, distantShadowWeight(feetPos, shadowView, proj));
#endif
}

float resolveObjectShadow(float current, vec3 feetPos, vec3 cameraDelta,
                          float layer, float weight, int frame) {
    if (weight <= 0.0 || dot(cameraDelta, cameraDelta) > 1.0) return current;
    vec4 prevView = gbufferPreviousModelView * vec4(feetPos + cameraDelta, 1.0);
    vec4 clip = gbufferPreviousProjection * prevView;
    if (clip.w <= 0.0 || prevView.z >= 0.0) return current;
    ivec2 size = textureSize(colortex8, 0);
    vec2 uv = clip.xy / clip.w * 0.5 + 0.5;
    uv += rasterJitterUV(frame - 1, size);
    if (any(lessThan(uv, vec2(0.001))) || any(greaterThan(uv, vec2(0.999)))) return current;

    // 2x2 depth- and layer-validated bilateral fetch prevents silhouette
    // flickering under TAA Halton jitter and rejects empty or wrong-layer taps.
    vec2 pos = uv * vec2(size) - 0.5;
    ivec2 base = ivec2(floor(pos));
    vec2 f = pos - vec2(base);
    float tolerance = max(0.08, -prevView.z * 0.012);
    float histSum = 0.0;
    float wSum = 0.0;
    for (int dy = 0; dy <= 1; ++dy) {
        for (int dx = 0; dx <= 1; ++dx) {
            ivec2 tap = clamp(base + ivec2(dx, dy), ivec2(0), size - 1);
            vec2 h = texelFetch(colortex8, tap, 0).rg;
            float depthMatch = h.g * layer;
            if (depthMatch > 0.0 && abs(depthMatch + prevView.z) < tolerance
                && h.r >= 0.0 && h.r <= 1.0) {
                float bw = (dx == 0 ? 1.0 - f.x : f.x) * (dy == 0 ? 1.0 - f.y : f.y);
                histSum += h.r * bw;
                wSum += bw;
            }
        }
    }
    if (wSum <= 1e-4) return current;
    float histVis = histSum / wSum;
    // Reject new occluders and disocclusions instead of dragging old edges.
    float farness = smoothstep(0.60, 0.95, weight);
    float trust = 1.0 - smoothstep(mix(0.18, 0.35, farness), mix(0.36, 0.62, farness),
                                   abs(current - histVis));
    return mix(current, histVis, 0.82 * weight * trust);
}
#endif
