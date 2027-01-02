#version 330 compatibility
/* RENDERTARGETS: 0,2 */
// ==============================================================================
// Aetheris Shaders — Basic Sky Pass FSH (Marks sky mask; actual sky rendered HDR in deferred1)
// ==============================================================================

#include "/lib/settings.glsl"

layout(location = 0) out vec4 outAlbedo;
layout(location = 1) out vec4 outMatLight;

void main() {
    outAlbedo   = vec4(0.0, 0.0, 0.0, 1.0);
    outMatLight = vec4(0.0, 1.0, float(MAT_SKY) / 255.0, 1.0);
}
