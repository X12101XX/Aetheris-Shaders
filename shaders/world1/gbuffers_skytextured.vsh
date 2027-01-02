#version 330 compatibility
// ==============================================================================
// Aetheris Shaders — Textured Sky Pass VSH (Replaced by procedural HDR celestials)
// ==============================================================================

void main() {
    gl_Position = gl_ProjectionMatrix * gl_ModelViewMatrix * gl_Vertex;
}
