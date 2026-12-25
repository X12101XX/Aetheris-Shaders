#version 330 compatibility
// ==============================================================================
// Aetheris Shaders — Basic Sky Pass VSH
// ==============================================================================

void main() {
    gl_Position = gl_ProjectionMatrix * gl_ModelViewMatrix * gl_Vertex;
}
