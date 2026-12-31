// ==============================================================================
// Aetheris Shaders — Shadow Pass Vertex Shader & 3D Scene Voxelization
// Shared across Overworld & Nether (DIMENSION_NETHER skips shadow map projection)
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#ifndef DIMENSION_NETHER
#include "/lib/util/shadow_grid.glsl"
#endif
#include "/lib/util/waving.glsl"
#include "/lib/lighting/voxel.glsl"
#include "/lib/lighting/voxel_detail.glsl"
#include "/lib/lighting/labpbr.glsl"

in vec4 mc_Entity;
in vec2 mc_midTexCoord;
in vec4 at_midBlock;

uniform sampler2D gtexture;
uniform mat4 shadowModelViewInverse;
uniform mat4 shadowModelView;
uniform vec3 cameraPosition;
uniform float frameTimeCounter;
uniform float rainStrength;
uniform int entityId;
uniform int renderStage;

layout(rgba8) writeonly uniform image3D voxelAlbedoImg;
layout(rgba16f) writeonly uniform image3D voxelEmitImg;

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
    blockId = resolveEmissiveBlockId(blockId, at_midBlock.w, gtexture, mc_midTexCoord, tileHalfSize);
    vBlockId = float(blockId);

    vec2 rawLM = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;
    lmcoord = saturate((rawLM - 0.03125) / 0.9375);
    float skylight = lmcoord.y;

    vec3 shadowViewN = safeNormalize(gl_NormalMatrix * gl_Normal);
    vWorldNormal = safeNormalize(mat3(shadowModelViewInverse) * shadowViewN);

    vec4 shadowViewPos = gl_ModelViewMatrix * gl_Vertex;
    vec3 feetPos = (shadowModelViewInverse * shadowViewPos).xyz;

    // 3D Scene Voxelization (using unwaved feetPos + at_midBlock for exact grid alignment)
    // Triple guard prevents entities & held items (whose unbound at_midBlock defaults to (0,0,0,1))
    // from ever injecting false emission into the voxel grid.
    bool isTerrainStage = true;
#ifdef MC_RENDER_STAGE_TERRAIN_SOLID
    isTerrainStage = (renderStage == MC_RENDER_STAGE_TERRAIN_SOLID
                   || renderStage == MC_RENDER_STAGE_TERRAIN_CUTOUT_MIPPED
                   || renderStage == MC_RENDER_STAGE_TERRAIN_CUTOUT
                   || renderStage == MC_RENDER_STAGE_TERRAIN_TRANSLUCENT);
#endif
    bool hasValidMidBlock = dot(at_midBlock.xyz, at_midBlock.xyz) > 0.25;
    if (isTerrainStage && hasValidMidBlock && entityId <= 0) {
        bool isEmit = isEmissiveBlockId(blockId) || (at_midBlock.w >= 2.0);
        bool writeVertex = isEmit ? ((gl_VertexID & 1) == 0) : ((gl_VertexID & 3) == 0);
        recordVoxelDetail(blockId, at_midBlock.xyz, feetPos, cameraPosition);
        if (writeVertex && blockId != 10001) {
            ivec3 vc;
            bool valid;
            vec4 albOcc, emitRad;
            packVoxelVertexData(
                feetPos, cameraPosition, at_midBlock, blockId,
                gtexture, mc_midTexCoord, tileHalfSize, gl_Color.rgb,
                vc, valid, albOcc, emitRad
            );
            if (valid) {
#ifdef LABPBR_SUPPORT
                applyLabVoxelEmission(blockId, mc_midTexCoord, albOcc.rgb, emitRad);
#endif
                imageStore(voxelAlbedoImg, vc, albOcc);
                if (emitRad.a > 0.001) {
                    imageStore(voxelEmitImg, vc, emitRad);
                }
            }
        }
    }

#ifdef DIMENSION_NETHER
    // Nether has no sun/moon shadow map; push geometry off-clip so shadow.fsh exits immediately
    gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
#else
    vec3 worldPos = feetPos + cameraPosition;
    bool isUpper = texcoord.y < mc_midTexCoord.y;
    vec3 windOffset = computeWindOffset(worldPos, blockId, isUpper, frameTimeCounter, rainStrength, skylight);
    // Damp foliage sway in the shadow map outside the dense near core so distant
    // tree silhouettes stay locked to the coarser outer shadow texels.
    float windShadowFade = 1.0 - smoothstep(22.0, 42.0, length(feetPos));
    feetPos += windOffset * windShadowFade;
    mat4 shadowView = resolveStableShadowView(shadowModelView, gl_ProjectionMatrix, cameraPosition,
                                              float(shadowMapResolution));
    vec4 clipPos = gl_ProjectionMatrix * (shadowView * vec4(feetPos, 1.0));
    gl_Position = projectShadowCaster(clipPos, feetPos, shadowView, gl_ProjectionMatrix,
                                      vec2(shadowMapResolution), entityId == ENTITY_PLAYER);
#endif
}
