#version 330 compatibility
/* RENDERTARGETS: 13 */
#include "/lib/util/math.glsl"

in vec4 glcolor;
layout(location = 0) out vec4 outBolt;

void main() {
    outBolt = vec4(srgbToLinear(glcolor.rgb), glcolor.a);
}
