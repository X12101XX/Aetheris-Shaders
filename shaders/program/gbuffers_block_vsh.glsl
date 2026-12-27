// ==============================================================================
// Aetheris Shaders — Block Entities G-Buffer VSH (Chests, Signs, Beds, Portals)
// Shared across Overworld & Nether + Block-Entity Emitter Voxelization
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/lighting/voxel.glsl"
#include "/lib/lighting/labpbr.glsl"

uniform mat4 gbufferModelViewInverse;
uniform vec3 cameraPosition;
uniform float viewWidth;
uniform float viewHeight;
uniform int frameCounter;
uniform int blockEntityId;
#ifdef LABPBR_SUPPORT
uniform sampler2D gtexture;
in vec2 mc_midTexCoord;
#endif

layout(rgba8) writeonly uniform image3D voxelAlbedoImg;
layout(rgba16f) writeonly uniform image3D voxelEmitImg;

out vec2 texcoord;
out vec2 lmcoord;
out vec4 glcolor;
out vec3 viewNormal;
out vec3 feetPosOut;
flat out float vBEntityId;

void main() {
    texcoord = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
    vec2 rawLM = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;
    lmcoord = saturate((rawLM - 0.03125) / 0.9375);
    glcolor = gl_Color;
    vBEntityId = float(blockEntityId);

    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
    vec3 feetPos = (gbufferModelViewInverse * viewPos).xyz;
    feetPosOut = feetPos;
    viewNormal = safeNormalize(gl_NormalMatrix * gl_Normal);

    // Inject luminous block entities (beacon, conduit, enchanting table, end portal) into 3D voxel grid
    if ((gl_VertexID & 3) == 0 && (blockEntityId == 10010 || blockEntityId == 10016 || blockEntityId == 10023 || blockEntityId == 10026 || blockEntityId == 10028)) {
        ivec3 vc = feetToVoxelCoord(feetPos, cameraPosition);
        if (inVoxelBounds(vc)) {
            vec4 albOcc, emitRad;
            classifyVoxelBlock(blockEntityId, 15.0, vec3(0.85), vec3(0.85), albOcc, emitRad);
#ifdef LABPBR_SUPPORT
            if (blockEntityId == 10010) {
                vec3 albedo = srgbToLinear(textureLod(gtexture, mc_midTexCoord, 0.0).rgb);
                applyLabVoxelEmission(blockEntityId, mc_midTexCoord, albedo, emitRad);
            }
#endif
            imageStore(voxelAlbedoImg, vc, albOcc);
            if (emitRad.a > 0.001) {
                imageStore(voxelEmitImg, vc, emitRad);
            }
        }
    }

    vec4 clipPos = gl_ProjectionMatrix * viewPos;
#ifdef TAA_ENABLED
    vec2 jitter = halton23(frameCounter) * (2.0 / vec2(max(viewWidth, 1.0), max(viewHeight, 1.0)));
    clipPos.xy += jitter * clipPos.w;
#endif
    gl_Position = clipPos;
}
