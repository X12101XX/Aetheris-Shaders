#version 330 compatibility
// ==============================================================================
// Aetheris Shaders — Entities G-Buffer VSH (Mobs, Players, Armor, Items)
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

uniform float viewWidth;
uniform float viewHeight;
uniform int frameCounter;
uniform int entityId;

out vec2 texcoord;
out vec2 lmcoord;
out vec4 glcolor;
out vec3 viewNormal;
flat out float vEntId;

void main() {
    texcoord = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
    vec2 rawLM = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;
    lmcoord = saturate((rawLM - 0.03125) / 0.9375);
    glcolor = gl_Color;
    vEntId = float(entityId);

    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
    viewNormal = safeNormalize(gl_NormalMatrix * gl_Normal);

    vec4 clipPos = gl_ProjectionMatrix * viewPos;
#ifdef TAA_ENABLED
    vec2 jitter = halton23(frameCounter) * (2.0 / vec2(max(viewWidth, 1.0), max(viewHeight, 1.0)));
    clipPos.xy += jitter * clipPos.w;
#endif
    gl_Position = clipPos;
}
