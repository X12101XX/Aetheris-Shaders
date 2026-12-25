// Simple untextured linear color pass (block outline, lines, basic geometry) for Nether / End.
#include "/lib/util/math.glsl"

in vec4 glcolor;

layout(location = 0) out vec4 outColor;

void main() {
    if (glcolor.a < 0.01) discard;
    outColor = vec4(srgbToLinear(glcolor.rgb), glcolor.a);
}
