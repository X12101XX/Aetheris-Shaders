#version 330 compatibility
// ==============================================================================
// Aetheris Shaders — Basic Untextured Geometry & Vanilla Lightning Bolt VSH
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

uniform mat4 gbufferModelViewInverse;
uniform int entityId;
uniform float viewWidth;
uniform float viewHeight;
uniform int frameCounter;

out vec4 glcolor;
out vec3 feetPosOut;
flat out float vEntId;

void main() {
    glcolor = gl_Color;
    vEntId  = float(entityId);

    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
    feetPosOut = (gbufferModelViewInverse * viewPos).xyz;

    vec4 clipPos = gl_ProjectionMatrix * viewPos;
#ifdef TAA_ENABLED
    vec2 jitter = halton23(frameCounter) * (2.0 / vec2(max(viewWidth, 1.0), max(viewHeight, 1.0)));
    clipPos.xy += jitter * clipPos.w;
#endif
    gl_Position = clipPos;
}
