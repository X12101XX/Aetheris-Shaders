#version 330 compatibility
/* RENDERTARGETS: 0 */
// Some renderer paths still draw the vanilla mesh with clouds=off.
// Aetheris supplies both planar and volumetric clouds during sky shading.
layout(location = 0) out vec4 outColor;

void main() {
    discard;
}
