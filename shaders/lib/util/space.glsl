// ==============================================================================
// Aetheris Shaders — Coordinate Transforms, Hand Material Mask & Shadow Distortion
// ==============================================================================
#ifndef AETHERIS_SPACE_GLSL
#define AETHERIS_SPACE_GLSL

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

// Near-plane scenery can have the same depth as the hand. Fetch discrete
// IDs without interpolation, even for jittered or reprojected coordinates.
int materialAt(sampler2D materials, ivec2 pixel) {
    return int(texelFetch(materials, pixel, 0).b * 255.0 + 0.5);
}

int materialAt(sampler2D materials, vec2 uv) {
    ivec2 size = textureSize(materials, 0);
    return materialAt(materials, clamp(ivec2(uv * vec2(size)), ivec2(0), size - 1));
}

bool isHandMaterial(int id) {
    return id == MAT_HAND || id == MAT_HAND_TRANSLUCENT;
}

bool isHandPixel(sampler2D materials, vec2 uv) {
    return isHandMaterial(materialAt(materials, uv));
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
// Allocates ~3.4x effective texel density near the player while keeping full range
// ------------------------------------------------------------------------------
const float SHADOW_DISTORT_BIAS = 0.85;

// Keep nearby objects at a constant texel density. A quadratic joins the
// linear core to the original radial warp with no discontinuity in slope.
const float SHADOW_CORE = 0.16;
const float SHADOW_JOIN = 0.18;
const float SHADOW_BLEND = SHADOW_JOIN - SHADOW_CORE;
const float SHADOW_BASE = 1.0 - SHADOW_DISTORT_BIAS;
const float SHADOW_SCALE = SHADOW_BASE + 0.5 * SHADOW_DISTORT_BIAS * (SHADOW_CORE + SHADOW_JOIN);

float getShadowDistortionFactor(vec2 shadowClipXY) {
    float r = length(shadowClipXY);
    if (r >= SHADOW_JOIN) return SHADOW_BASE + SHADOW_DISTORT_BIAS * r;
    float x = max(r - SHADOW_CORE, 0.0);
    return SHADOW_SCALE + (0.5 * SHADOW_DISTORT_BIAS / SHADOW_BLEND) * x * x;
}

// Inverse radial derivative of r' = r / f(r): f^2 / (f - r f').
float getShadowDistortionJacobian(float f) {
    if (f <= SHADOW_SCALE) return SHADOW_SCALE;
    if (f >= SHADOW_BASE + SHADOW_DISTORT_BIAS * SHADOW_JOIN) return f*f / SHADOW_BASE;
    float x = sqrt((f - SHADOW_SCALE) * (2.0 * SHADOW_BLEND / SHADOW_DISTORT_BIAS));
    return f*f / (f - (SHADOW_CORE + x) * (SHADOW_DISTORT_BIAS / SHADOW_BLEND) * x);
}

// Anchor the light-plane grid to the world. Iris' two-block recentering
// otherwise moves a static edge by a fractional texel. Change the map centre
// in single texels, so even the nonlinear outer region never steps two blocks.
mat4 stableShadowView(mat4 mv, mat4 proj, vec3 camera, float resolution) {
    vec2 pitch = (2.0 * SHADOW_SCALE / resolution) / vec2(proj[0][0], proj[1][1]);
    // Bound the lever arm of solar rotation even at large horizontal coordinates.
    // Match opposite XZ tile edges modulo one texel across the last five blocks
    // instead of jumping at the tile seam. Keep Y continuous without wrapping
    // (Minecraft Y is bounded) so hovering at high altitude never hits a Y seam.
    vec2 localXZ = mod(camera.xz + 64.0, 128.0) - 64.0;
    vec3 local = vec3(localXZ.x, camera.y - 64.0, localXZ.y);
    vec2 light = (mat3(mv) * local).xy;
    vec2 seam = 0.5 * sign(localXZ) * smoothstep(vec2(59.0), vec2(64.0), abs(localXZ));
    vec2 spanX = mv[0].xy * 128.0;
    vec2 spanZ = mv[2].xy * 128.0;
    light -= seam.x * (spanX - floor(spanX / pitch + 0.5) * pitch);
    light -= seam.y * (spanZ - floor(spanZ / pitch + 0.5) * pitch);
    mv[3].xy = light - floor(light / pitch + 0.5) * pitch;
    return mv;
}

// The rotation is unchanged. Undo the light-plane translation for RSM and RT.
mat4 stableShadowInverse(mat4 original, mat4 aligned, mat4 inv) {
    inv[3].xyz += mat3(inv) * (original[3].xyz - aligned[3].xyz);
    return inv;
}

// Player geometry follows the camera rather than the world grid.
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
    const float joinScale = SHADOW_BASE + SHADOW_DISTORT_BIAS * SHADOW_JOIN;
    if (rd >= SHADOW_JOIN / joinScale) {
        scale = SHADOW_BASE / max(1.0 - SHADOW_DISTORT_BIAS * rd, 0.02);
    } else if (rd > SHADOW_CORE / SHADOW_SCALE) {
        // Solve f = SHADOW_SCALE + k*(rd*f - SHADOW_CORE)^2.
        const float k = 0.5 * SHADOW_DISTORT_BIAS / SHADOW_BLEND;
        const float c = SHADOW_SCALE + k * SHADOW_CORE * SHADOW_CORE;
        float b = 1.0 + 2.0 * k * SHADOW_CORE * rd;
        scale = 2.0 * c / (b + sqrt(max(b*b - 4.0*k*c*rd*rd, 0.0)));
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
