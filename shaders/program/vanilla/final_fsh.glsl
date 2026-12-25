// Minimal final output: linear -> sRGB only (no tonemap, bloom, CAS, vignette or lens flare).
#include "/lib/util/math.glsl"

uniform sampler2D colortex0;

in vec2 texcoord;

layout(location = 0) out vec4 fragColor;

void main() {
    vec3 color = clamp(texture(colortex0, texcoord).rgb, vec3(0.0), vec3(1.0));
    fragColor = vec4(linearToSrgb(color), 1.0);
}
