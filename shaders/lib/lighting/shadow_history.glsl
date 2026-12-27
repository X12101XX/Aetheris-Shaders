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

float resolveObjectShadow(float current, vec3 feetPos, vec3 cameraDelta,
                          float layer, float weight, int frame) {
    if (weight <= 0.0 || dot(cameraDelta, cameraDelta) > 1.0) return current;
    vec4 prevView = gbufferPreviousModelView * vec4(feetPos + cameraDelta, 1.0);
    vec4 clip = gbufferPreviousProjection * prevView;
    if (clip.w <= 0.0 || prevView.z >= 0.0) return current;
    vec2 uv = clip.xy / clip.w * 0.5 + 0.5;
    uv += rasterJitterUV(frame - 1, textureSize(colortex8, 0));
    if (any(lessThan(uv, vec2(0.001))) || any(greaterThan(uv, vec2(0.999)))) return current;

    vec2 history = textureLod(colortex8, uv, 0.0).rg;
    float error = abs(history.g * layer + prevView.z);
    float tolerance = max(0.04, -prevView.z * 0.003);
    if (!(error < tolerance && history.r >= 0.0 && history.r <= 1.0)) return current;
    // Reject new occluders and disocclusions instead of dragging old edges.
    float trust = 1.0 - smoothstep(0.30, 0.55, abs(current - history.r));
    return mix(current, history.r, 0.82 * weight * trust);
}
#endif
