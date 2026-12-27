#version 330 compatibility
// ==============================================================================
// Aetheris Shaders — Shadow Pass Vertex Shader (PCSS + Reflective Shadow Map)
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/util/waving.glsl"

in vec4 mc_Entity;
in vec2 mc_midTexCoord;

uniform int entityId;
uniform mat4 shadowModelViewInverse;
uniform mat4 shadowModelView;
uniform vec3 cameraPosition;
uniform float frameTimeCounter;
uniform float rainStrength;

out vec2 texcoord;
flat out vec2 midTexCoord;
out vec2 tileHalfSize;
out vec2 lmcoord;
out vec4 glcolor;
out vec3 vWorldNormal;
flat out float vBlockId;

void main() {
    texcoord = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
    midTexCoord = mc_midTexCoord;
    tileHalfSize = abs(texcoord - mc_midTexCoord);
    glcolor  = gl_Color;
    int blockId = int(floor(mc_Entity.x + 0.5));
    vBlockId = float(blockId);

    vec2 rawLM = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;
    lmcoord = saturate((rawLM - 0.03125) / 0.9375);
    float skylight = lmcoord.y;

    // World-space surface normal for Reflective Shadow Map (RSM) colored GI & world-space RT reflections
    vec3 shadowViewN = safeNormalize(gl_NormalMatrix * gl_Normal);
    vWorldNormal = safeNormalize(mat3(shadowModelViewInverse) * shadowViewN);

    // Transform vertex into shadow view space, then feet/world space for synced foliage waving
    vec4 shadowViewPos = gl_ModelViewMatrix * gl_Vertex;
    vec3 feetPos = (shadowModelViewInverse * shadowViewPos).xyz;
    vec3 worldPos = feetPos + cameraPosition;

    bool isUpper = texcoord.y < mc_midTexCoord.y;
    vec3 windOffset = computeWindOffset(worldPos, blockId, isUpper, frameTimeCounter, rainStrength, skylight);
    feetPos += windOffset;
    mat4 shadowView = stableShadowView(shadowModelView, gl_ProjectionMatrix, cameraPosition,
                                       float(shadowMapResolution));
    vec4 clipPos = gl_ProjectionMatrix * (shadowView * vec4(feetPos, 1.0));
    gl_Position = projectShadowCaster(clipPos, feetPos, shadowView, gl_ProjectionMatrix,
                                      vec2(shadowMapResolution), entityId == ENTITY_PLAYER);
}
