#version 330 compatibility
// ==============================================================================
// Aetheris Shaders — Glowing Mob Eyes (Spider, Enderman, Phantom) VSH
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

uniform float viewWidth;
uniform float viewHeight;
uniform int frameCounter;

out vec2 texcoord;
out vec4 glcolor;

void main() {
    texcoord = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
    glcolor = gl_Color;
    // Match gbuffers_entities.vsh exact multiplication order + tiny anti-Z-fight bias so Enderman/Spider eyes never fail GL_LEQUAL
    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
    vec4 clipPos = gl_ProjectionMatrix * viewPos;
    clipPos.z -= 1.5e-4 * clipPos.w;
#ifdef TAA_ENABLED
    vec2 jitter = halton23(frameCounter) * (2.0 / vec2(max(viewWidth, 1.0), max(viewHeight, 1.0)));
    clipPos.xy += jitter * clipPos.w;
#endif
    gl_Position = clipPos;
}
