// Simple unjittered translucent G-buffer vertex shader (no waves) for Nether / End.
#include "/lib/util/math.glsl"

in vec4 mc_Entity;

out vec2 texcoord;
out vec2 lmcoord;
out vec4 glcolor;
out vec3 viewNormal;
flat out float vIsWater;

void main() {
    texcoord = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
    vec2 rawLM = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;
    lmcoord = saturate((rawLM - 0.03125) / 0.9375);
    glcolor = gl_Color;

    int blockId = int(floor(mc_Entity.x + 0.5));
    vIsWater = (blockId == 10001) ? 1.0 : 0.0;

    viewNormal = gl_NormalMatrix * gl_Normal;
    gl_Position = gl_ProjectionMatrix * gl_ModelViewMatrix * gl_Vertex;
}
