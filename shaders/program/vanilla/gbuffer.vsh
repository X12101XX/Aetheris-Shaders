// Shared unjittered G-buffer vertex shader for the vanilla-like Nether / End pipeline.
#include "/lib/util/math.glsl"

#ifdef END_ENTITY
#include "/lib/util/entity_fire.glsl"
#endif
#ifdef END_TERRAIN
#include "/lib/lighting/block_material.glsl"
in vec4 mc_Entity;
in vec4 at_midBlock;
flat out int terrainMaterial;
#endif
#ifdef END_BLOCK_ENTITY
uniform mat4 gbufferModelViewInverse;
uniform int blockEntityId;
out vec3 feetPosOut;
flat out float vBEntityId;
#endif

out vec2 texcoord;
out vec2 lmcoord;
out vec4 glcolor;
out vec3 viewNormal;

void main() {
    texcoord = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
    vec2 rawLM = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;
    lmcoord = saturate((rawLM - 0.03125) / 0.9375);
    glcolor = gl_Color;
#ifdef END_ENTITY
    entityFireMaterial = identifyEntityFlame(texcoord, lmcoord.x, glcolor.rgb);
#endif
    viewNormal = gl_NormalMatrix * gl_Normal;
    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
#ifdef END_TERRAIN
    terrainMaterial = mapBlockToMatId(int(floor(mc_Entity.x + 0.5)), gl_Normal.y, at_midBlock.y);
#endif
#ifdef END_BLOCK_ENTITY
    feetPosOut = (gbufferModelViewInverse * viewPos).xyz;
    vBEntityId = float(blockEntityId);
#endif
    gl_Position = gl_ProjectionMatrix * viewPos;
}
