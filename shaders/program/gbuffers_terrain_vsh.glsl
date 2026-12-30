// ==============================================================================
// Aetheris Shaders — Terrain G-Buffer Vertex Shader (Opaque & Cutout Blocks)
// Shared across Overworld & Fantasy Nether + Secondary 3D Voxelization
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/waving.glsl"
#include "/lib/lighting/voxel.glsl"
#include "/lib/lighting/voxel_detail.glsl"
#include "/lib/lighting/labpbr.glsl"

in vec4 mc_Entity;
in vec2 mc_midTexCoord;
in vec4 at_tangent;
in vec4 at_midBlock;

uniform sampler2D gtexture;
uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform vec3 cameraPosition;
uniform float frameTimeCounter;
uniform float rainStrength;
uniform float viewWidth;
uniform float viewHeight;
uniform int frameCounter;

layout(rgba8) writeonly uniform image3D voxelAlbedoImg;
layout(rgba16f) writeonly uniform image3D voxelEmitImg;

out vec2 texcoord;
out vec2 lmcoord;
out vec3 vertTint;
out float vanillaAO;
out vec3 viewNormal;
out vec3 viewTangent;
out float tangentSign;
out vec3 feetPosOut;
flat out vec2 midTexCoord;
out vec2 tileHalfSize;
flat out float vMatId;
flat out vec3 vBlockCenterFeet;

int mapBlockToMatId(int id) {
    if (id >= 10210 && id <= 10216) return MAT_SNOW;
    if (id >= 10204 && id <= 10207) return MAT_METAL;
    if (id >= 10100 && id < 10200) {
        if (id >= 10180) return MAT_ICE;
        if (id >= 10160) return MAT_SNOW;
        if (id >= 10140) return MAT_POLISHED;
        if (id >= 10120) return MAT_METAL;
        return MAT_DEFAULT;
    }
    if (id == 10001) return MAT_WATER;
    if (id == 10002 || id == 10003) return MAT_FOLIAGE;
    if (id == 10004) return MAT_LEAVES;
    if (id == 10005) return MAT_ICE;
    if (id == 10006 || id == 10032) return MAT_GLASS;
    if (id == 10007) return MAT_SNOW;
    if (id == 10008 || id == 10021 || id == 10027 || id == 10028) return MAT_EMISSIVE_WARM;
    if (id == 10009 || id == 10022 || id == 10023 || id == 10024 || id == 10029 || id == 10033) return MAT_EMISSIVE_COOL;
    if (id == 10010 || id == 10016 || id == 10025 || id == 10026) return MAT_EMISSIVE_MAGIC;
    if (id == 10011 || id == 10031) return MAT_METAL;
    if (id == 10012) return MAT_POLISHED;
    if (id == 10013) return MAT_ORE;
    if (id == 10014) return MAT_SLIME;
    if (id == 10017) return MAT_FIRE;
    if (id == 10018) return MAT_SOUL_FIRE;
    if (id == 10019) return MAT_LAVA;
    // The lava quad is one pixel below the rim. Use model geometry so
    // animated or recoloured lava never turns the iron frame emissive.
    if (id == 10034) return cauldronMaterial(gl_Normal.y, at_midBlock.y);
    if (id == 10020) return MAT_NETHER_VEINS;
    return MAT_DEFAULT;
}

bool isTerrainEmissiveBlock(int id) {
    return (id == 10008 || id == 10009 || id == 10010 || id == 10016
         || id == 10017 || id == 10018 || id == 10019 || id == 10020
         || id == 10034 || (id >= 10021 && id <= 10029));
}

void main() {
    texcoord = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
    midTexCoord = mc_midTexCoord;
    tileHalfSize = abs(texcoord - mc_midTexCoord);
    vec2 rawLM = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;
    lmcoord = saturate((rawLM - 0.03125) / 0.9375);

    vertTint  = gl_Color.rgb;
    vanillaAO = saturate(gl_Color.a);

    int blockId = int(floor(mc_Entity.x + 0.5));
    vMatId = float(mapBlockToMatId(blockId));

    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
    vec3 feetPos = (gbufferModelViewInverse * viewPos).xyz;
    vBlockCenterFeet = feetPos + at_midBlock.xyz * (1.0 / 64.0);

    // Secondary voxelization write (ensures visible terrain & emitters near player are always fresh)
    bool hasValidMidBlock = dot(at_midBlock.xyz, at_midBlock.xyz) > 0.25;
    bool isEmit = isTerrainEmissiveBlock(blockId) || (at_midBlock.w >= 2.0);
    bool writeVertex = isEmit ? ((gl_VertexID & 1) == 0) : ((gl_VertexID & 3) == 0);
    if (hasValidMidBlock) recordVoxelDetail(blockId, at_midBlock.xyz, feetPos, cameraPosition);
    if (hasValidMidBlock && writeVertex && blockId != 10001) {
        ivec3 vc;
        bool valid;
        vec4 albOcc, emitRad;
        packVoxelVertexData(
            feetPos, cameraPosition, at_midBlock, blockId,
            gtexture, mc_midTexCoord, tileHalfSize, vertTint,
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

    vec3 worldPos = feetPos + cameraPosition;
    bool isUpper = texcoord.y < mc_midTexCoord.y;
    vec3 windOffset = computeWindOffset(worldPos, blockId, isUpper, frameTimeCounter, rainStrength, lmcoord.y);
    if (dot(windOffset, windOffset) > 0.0) {
        feetPos += windOffset;
        viewPos = gbufferModelView * vec4(feetPos, 1.0);
    }

    feetPosOut = feetPos;
    viewNormal = safeNormalize(gl_NormalMatrix * gl_Normal);
    viewTangent = safeNormalize(gl_NormalMatrix * at_tangent.xyz);
    tangentSign = at_tangent.w < 0.0 ? -1.0 : 1.0;

    vec4 clipPos = gl_ProjectionMatrix * viewPos;
#ifdef TAA_ENABLED
    vec2 jitter = halton23(frameCounter) * (2.0 / vec2(max(viewWidth, 1.0), max(viewHeight, 1.0)));
    clipPos.xy += jitter * clipPos.w;
#endif
    gl_Position = clipPos;
}
