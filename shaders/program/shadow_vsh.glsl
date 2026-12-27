// ==============================================================================
// Aetheris Shaders — Shadow Pass Vertex Shader & 3D Scene Voxelization
// Shared across Overworld & Nether (DIMENSION_NETHER skips shadow map projection)
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/util/waving.glsl"
#include "/lib/lighting/voxel.glsl"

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

layout(rgba8) writeonly uniform image3D voxelAlbedoImg;
layout(rgba16f) writeonly uniform image3D voxelEmitImg;

out vec2 texcoord;
flat out vec2 midTexCoord;
out vec2 tileHalfSize;
out vec2 lmcoord;
out vec4 glcolor;
out vec3 vWorldNormal;
flat out float vBlockId;

bool isEmissiveBlockId(int id) {
    return (id == 10008 || id == 10009 || id == 10010 || id == 10016
         || id == 10017 || id == 10018 || id == 10019 || id == 10020
         || (id >= 10021 && id <= 10028));
}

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

    vec3 shadowViewN = safeNormalize(gl_NormalMatrix * gl_Normal);
    vWorldNormal = safeNormalize(mat3(shadowModelViewInverse) * shadowViewN);

    vec4 shadowViewPos = gl_ModelViewMatrix * gl_Vertex;
    vec3 feetPos = (shadowModelViewInverse * shadowViewPos).xyz;

    // 3D Scene Voxelization (using unwaved feetPos + at_midBlock for exact grid alignment)
    if (entityId <= 0) {
        bool isEmit = isEmissiveBlockId(blockId) || (at_midBlock.w >= 1.0);
        bool writeVertex = isEmit ? ((gl_VertexID & 1) == 0) : ((gl_VertexID & 3) == 0);
        if (writeVertex) {
            ivec3 vc;
            bool valid;
            vec4 albOcc, emitRad;
            packVoxelVertexData(
                feetPos, cameraPosition, at_midBlock, blockId,
                gtexture, mc_midTexCoord, tileHalfSize, gl_Color.rgb,
                vc, valid, albOcc, emitRad
            );
            if (valid) {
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
    if (dot(windOffset, windOffset) > 0.0) {
        feetPos += windOffset;
        shadowViewPos = shadowModelView * vec4(feetPos, 1.0);
    }

    vec4 clipPos = gl_ProjectionMatrix * shadowViewPos;
    gl_Position = distortShadowClipPos(clipPos);
#endif
}
