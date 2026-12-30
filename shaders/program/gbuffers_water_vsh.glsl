// ==============================================================================
// Aetheris Shaders — Translucent Terrain (Water, Stained Glass, Ice, Slime, Portal) VSH
// Shared across Overworld & Nether + Translucent 3D Voxelization
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/water/waves.glsl"
#include "/lib/lighting/voxel.glsl"

in vec4 mc_Entity;
in vec2 mc_midTexCoord;
in vec4 at_midBlock;

uniform sampler2D gtexture;
uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform vec3 cameraPosition;
uniform float frameTimeCounter;
uniform float viewWidth;
uniform float viewHeight;
uniform int frameCounter;

layout(rgba8) uniform image3D voxelAlbedoImg;
layout(rgba16f) writeonly uniform image3D voxelEmitImg;

out vec2 texcoord;
out vec2 lmcoord;
out vec4 glcolor;
out vec3 viewNormal;
out vec3 feetPosOut;
flat out float vMatId;

void main() {
    texcoord = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
    vec2 rawLM = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;
    lmcoord = saturate((rawLM - 0.03125) / 0.9375);
    glcolor = gl_Color;

    int blockId = int(floor(mc_Entity.x + 0.5));
    int matId;
    if (blockId == 10001)      matId = MAT_WATER;
    else if (blockId == 10005 || (blockId >= 10180 && blockId < 10200)) matId = MAT_ICE;
    else if (blockId == 10006 || blockId == 10032) matId = MAT_GLASS;
    else if (blockId == 10014) matId = MAT_SLIME;
    else if (blockId == 10010 || blockId == 10016 || blockId == 10025) matId = MAT_EMISSIVE_MAGIC;
    else                       matId = MAT_GLASS;
    vMatId = float(matId);

    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
    vec3 feetPos = (gbufferModelViewInverse * viewPos).xyz;

    // Voxelize translucent water, stained glass, ice & glowing Nether Portals
    if ((gl_VertexID & 3) == 0 && dot(at_midBlock.xyz, at_midBlock.xyz) > 0.25) {
        ivec3 vc;
        bool valid;
        vec4 albOcc, emitRad;
        vec2 halfSize = abs(texcoord - mc_midTexCoord);
        packVoxelVertexData(
            feetPos, cameraPosition, at_midBlock, blockId,
            gtexture, mc_midTexCoord, halfSize, gl_Color.rgb,
            vc, valid, albOcc, emitRad
        );
        if (valid) {
            // The opaque/shadow volume has already been resolved. Only fill
            // missing water, never erase a waterlogged stair, slab or rail.
            if (blockId != 10001 || imageLoad(voxelAlbedoImg, vc).a == 0.0)
                imageStore(voxelAlbedoImg, vc, albOcc);
            if (emitRad.a > 0.001) {
                imageStore(voxelEmitImg, vc, emitRad);
            }
        }
    }

#ifdef WATER_WAVES
    if (matId == MAT_WATER && gl_Normal.y > 0.5) {
        vec2 p = mod(cameraPosition.xz, WATER_PERIOD) + feetPos.xz;
        float fade = swellWeight(length(feetPos));
        float swell = fade > 0.0 ? waterSwell(p, frameTimeCounter).x * fade : 0.0;
        feetPos.y += (swell - 0.045) * WATER_WAVE_HEIGHT;
        viewPos = gbufferModelView * vec4(feetPos, 1.0);
    }
#endif

    feetPosOut = feetPos;
    viewNormal = safeNormalize(gl_NormalMatrix * gl_Normal);

    vec4 clipPos = gl_ProjectionMatrix * viewPos;
#ifdef TAA_ENABLED
    vec2 jitter = halton23(frameCounter) * (2.0 / vec2(max(viewWidth, 1.0), max(viewHeight, 1.0)));
    clipPos.xy += jitter * clipPos.w;
#endif
    gl_Position = clipPos;
}
