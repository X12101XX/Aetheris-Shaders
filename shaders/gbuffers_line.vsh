#version 330 compatibility
// ==============================================================================
// Aetheris Shaders — Block Selection Outline & Lines VSH
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

uniform float viewWidth;
uniform float viewHeight;
uniform int frameCounter;

out vec4 glcolor;

void main() {
    glcolor = gl_Color;
    vec4 clipPos = gl_ProjectionMatrix * gl_ModelViewMatrix * gl_Vertex;
#ifdef TAA_ENABLED
    vec2 jitter = halton23(frameCounter) * (2.0 / vec2(max(viewWidth, 1.0), max(viewHeight, 1.0)));
    clipPos.xy += jitter * clipPos.w;
#endif
    gl_Position = clipPos;
}
