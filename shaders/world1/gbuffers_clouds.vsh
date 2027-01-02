#version 330 compatibility
// Keep the vanilla cloud draw out of the sky and forward particle layers.
void main() {
    gl_Position = gl_ProjectionMatrix * gl_ModelViewMatrix * gl_Vertex;
}
