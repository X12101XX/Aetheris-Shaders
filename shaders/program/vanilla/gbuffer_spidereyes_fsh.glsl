// Minimal glowing-eye G-buffer writer (plain texture, no artificial HDR boost).
#include "/lib/util/math.glsl"

uniform sampler2D gtexture;

in vec2 texcoord;
in vec4 glcolor;

layout(location = 0) out vec4 outAlbedo;
layout(location = 1) out vec4 outPBR;

void main() {
    vec4 color = texture(gtexture, texcoord) * glcolor;
    if (maxOf(color.rgb) * color.a < 0.04) discard;

    outAlbedo = vec4(srgbToLinear(color.rgb), color.a);
    outPBR    = vec4(0.15, 0.04, 0.0, 0.0);
}
