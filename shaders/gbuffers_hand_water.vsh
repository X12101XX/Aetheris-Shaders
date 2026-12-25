#version 330 compatibility
// ==============================================================================
// Aetheris Shaders — Translucent First-Person Hand VSH (Glass, Ice, Slime in Hand)
// ==============================================================================

#include "/lib/util/math.glsl"

out vec2 texcoord;
out vec2 lmcoord;
out vec4 glcolor;
out vec3 viewNormal;

void main() {
    texcoord = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
    vec2 rawLM = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;
    lmcoord = saturate((rawLM - 0.03125) / 0.9375);
    glcolor = gl_Color;
    viewNormal = safeNormalize(gl_NormalMatrix * gl_Normal);
    gl_Position = gl_ProjectionMatrix * gl_ModelViewMatrix * gl_Vertex;
}
