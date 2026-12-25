// Minimal deferred pass: no SSR / reflections in Nether & End.
uniform sampler2D colortex0;

in vec2 texcoord;

layout(location = 0) out vec4 outColor;

void main() {
    outColor = vec4(texture(colortex0, texcoord).rgb, 1.0);
}
