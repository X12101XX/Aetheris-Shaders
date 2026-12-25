#version 330 compatibility
/* RENDERTARGETS: 0 */
// ==============================================================================
// Aetheris Shaders — Textured Sky Pass FSH (Discarded so procedural sun/moon/End eclipse shine cleanly)
// ==============================================================================

layout(location = 0) out vec4 outColor;

void main() {
    discard;
    outColor = vec4(0.0);
}
