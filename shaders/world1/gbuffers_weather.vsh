#version 330 compatibility
// The End has no rain or snow weather.
void main() {
    gl_Position = gl_ProjectionMatrix * gl_ModelViewMatrix * gl_Vertex;
}
