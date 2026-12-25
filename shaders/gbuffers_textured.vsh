#version 330 compatibility
// ==============================================================================
// Aetheris Shaders — Textured / Particle Pass VSH
// ==============================================================================

#include "/lib/util/math.glsl"

out vec2 texcoord;
out vec2 lmcoord;
out vec4 glcolor;

void main() {
    texcoord = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
    vec2 rawLM = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;
    lmcoord = saturate((rawLM - 0.03125) / 0.9375);
    glcolor = gl_Color;
    gl_Position = gl_ProjectionMatrix * gl_ModelViewMatrix * gl_Vertex;
}
