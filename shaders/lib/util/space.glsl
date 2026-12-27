// ==============================================================================
// Aetheris Shaders — Coordinate Transforms, Hand-Depth Guard & Shadow Distortion
// ==============================================================================
#ifndef AETHERIS_SPACE_GLSL
#define AETHERIS_SPACE_GLSL

#include "/lib/util/math.glsl"

// Iris scales first-person hand NDC Z by MC_HAND_DEPTH = 0.125 -> depth in [0.4375, 0.5625].
// Using 0.565 safely captures every hand pixel (even extended swords at high FOV) while staying
// strictly below any real world block at near=0.05.
const float HAND_DEPTH_THRESHOLD = 0.565;

bool isHandDepth(float depth) {
    return depth <= HAND_DEPTH_THRESHOLD;
}

// Rasterization adds this offset, while the projection uniforms stay unjittered.
vec2 rasterJitterUV(int frameIndex, ivec2 size) {
#ifdef TAA_ENABLED
    return halton23(frameIndex) / vec2(size);
#else
    return vec2(0.0);
#endif
}

// Screen UV [0,1] + Depth [0,1] -> View Space Position
vec3 screenToView(vec3 screenPos, mat4 projInv) {
    vec4 clipPos = vec4(screenPos * 2.0 - 1.0, 1.0);
    vec4 viewPos = projInv * clipPos;
    float invW = (viewPos.w < 0.0 ? -1.0 : 1.0) / max(abs(viewPos.w), 1e-6);
    return viewPos.xyz * invW;
}

// View Space Position -> Screen UV [0,1] + Depth [0,1]
// Preserves clipPos.w sign so behind-camera points never fold into [0,1]
vec3 viewToScreen(vec3 viewPos, mat4 proj) {
    vec4 clipPos = proj * vec4(viewPos, 1.0);
    float invW = (clipPos.w < 0.0 ? -1.0 : 1.0) / max(abs(clipPos.w), 1e-6);
    return (clipPos.xyz * invW) * 0.5 + 0.5;
}

// View Space Position -> Player-Centered World Space (Feet Space)
vec3 viewToFeet(vec3 viewPos, mat4 mvInv) {
    return (mvInv * vec4(viewPos, 1.0)).xyz;
}

// Player-Centered World Space -> View Space
vec3 feetToView(vec3 feetPos, mat4 mv) {
    return (mv * vec4(feetPos, 1.0)).xyz;
}

// View Space Direction -> World Space Direction
vec3 viewDirToWorld(vec3 viewDir, mat4 mvInv) {
    return safeNormalize(mat3(mvInv) * viewDir);
}

// World Space Direction -> View Space Direction
vec3 worldDirToView(vec3 worldDir, mat4 mv) {
    return safeNormalize(mat3(mv) * worldDir);
}

// Linearize depth buffer value (approximate view-space Z distance)
float linearizeDepth(float depth, float nearPlane, float farPlane) {
    float z = depth * 2.0 - 1.0;
    return (2.0 * nearPlane * farPlane) / max(farPlane + nearPlane - z * (farPlane - nearPlane), 1e-4);
}

// ------------------------------------------------------------------------------
// Shadow Map Perspective-Like Distortion & Exact Inverse (for RSM / RT-Reflections)
// Allocates ~4x effective texel density near the player while keeping full range
// ------------------------------------------------------------------------------
const float SHADOW_DISTORT_BIAS = 0.85;

// Constant scale in the centre: translating a player here must not resize
// their silhouette. A quadratic joins the original radial warp with matching
// value and derivative at both ends. The outer 90% is unchanged.
const float SHADOW_CORE = 0.05;
const float SHADOW_BASE = 1.0 - SHADOW_DISTORT_BIAS;
const float SHADOW_SCALE = SHADOW_BASE + 1.5 * SHADOW_DISTORT_BIAS * SHADOW_CORE;

float getShadowDistortionFactor(vec2 shadowClipXY) {
    float r = length(shadowClipXY);
    if (r >= 2.0 * SHADOW_CORE) return SHADOW_BASE + SHADOW_DISTORT_BIAS * r;
    float x = max(r - SHADOW_CORE, 0.0);
    return SHADOW_SCALE + (0.5 * SHADOW_DISTORT_BIAS / SHADOW_CORE) * x * x;
}

// Inverse radial derivative of r' = r / f(r): f^2 / (f - r f').
float getShadowDistortionJacobian(float f) {
    if (f <= SHADOW_SCALE) return SHADOW_SCALE;
    float slope = min(1.0, sqrt((f - SHADOW_SCALE) * (2.0 / (SHADOW_DISTORT_BIAS * SHADOW_CORE))));
    float denom = SHADOW_SCALE - SHADOW_DISTORT_BIAS * SHADOW_CORE * slope * (1.0 + 0.5 * slope);
    return f * f / denom;
}

// Iris translates the light view as the camera moves within a shadow interval.
// Lock only player geometry to whole shadow texels, leaving terrain in place.
// Use light-plane distance so a long shadow and its caster use the same offset.
vec3 playerShadowGrid(vec3 feetPos, mat4 mv, mat4 proj, vec2 size) {
    vec2 local = (mat3(mv) * feetPos).xy;
    float influence = 1.0 - smoothstep(2.5, 3.5, length(local));
    vec2 origin = (proj * mv[3]).xy * (0.5 / SHADOW_SCALE) * size;
    return vec3((floor(origin + 0.5) - origin) * influence, influence);
}

vec4 distortShadowClipPos(vec4 shadowClipPos) {
    float factor = getShadowDistortionFactor(shadowClipPos.xy);
    shadowClipPos.xy /= max(factor, 1e-4);
    shadowClipPos.z  *= 0.5; // Prevents far shadow clipping on tall terrain
    return shadowClipPos;
}

vec4 projectShadowCaster(vec4 clip, vec3 feetPos, mat4 mv, mat4 proj, vec2 size, bool player) {
    vec4 raster = distortShadowClipPos(clip);
    if (player) raster.xy += playerShadowGrid(feetPos, mv, proj, size).xy * (2.0 / size);
    return raster;
}

// Exact analytical inverse of distortShadowClipPos for reconstructing 3D world positions from shadowtex1!
vec3 undistortShadowScreenToClip(vec3 shadowScreenPos) {
    vec3 d = shadowScreenPos * 2.0 - 1.0;
    float rd = length(d.xy);
    float scale = SHADOW_SCALE;
    const float joinScale = SHADOW_BASE + 2.0 * SHADOW_DISTORT_BIAS * SHADOW_CORE;
    if (rd >= 2.0 * SHADOW_CORE / joinScale) {
        scale = SHADOW_BASE / max(1.0 - SHADOW_DISTORT_BIAS * rd, 0.02);
    } else if (rd > SHADOW_CORE / SHADOW_SCALE) {
        // Solve f = SHADOW_SCALE + b*(rd*f - core)^2/(2*core).
        float b = 1.0 + SHADOW_DISTORT_BIAS * rd;
        float disc = b*b - (2.0 * SHADOW_DISTORT_BIAS / SHADOW_CORE) * joinScale * rd*rd;
        scale = 2.0 * joinScale / (b + sqrt(max(disc, 0.0)));
    }
    return vec3(d.xy * scale, d.z * 2.0);
}

vec3 shadowScreenToFeet(vec3 shadowScreenPos, mat4 shadowProjInv, mat4 shadowMVInv) {
    vec3 clip = undistortShadowScreenToClip(shadowScreenPos);
    vec4 view = shadowProjInv * vec4(clip, 1.0);
    vec4 feet = shadowMVInv * vec4(view.xyz / max(abs(view.w), 1e-6), 1.0);
    return feet.xyz;
}

vec3 feetToShadowScreen(vec3 feetPos, mat4 shadowMV, mat4 shadowProj, out float distortFactor) {
    vec4 shadowView = shadowMV * vec4(feetPos, 1.0);
    vec4 shadowClip = shadowProj * shadowView;
    distortFactor = getShadowDistortionFactor(shadowClip.xy);
    shadowClip = distortShadowClipPos(shadowClip);
    return shadowClip.xyz * 0.5 + 0.5;
}

#endif
