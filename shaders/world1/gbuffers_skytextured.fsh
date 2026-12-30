#version 330 compatibility
/* RENDERTARGETS: 0,2 */
#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

uniform sampler2D gtexture;
in vec2 texcoord;
in vec4 glcolor;
layout(location = 0) out vec4 outSky;
layout(location = 1) out vec4 outMaterial;

void main() {
    vec4 sky = texture(gtexture, texcoord) * glcolor;
    if (sky.a < 0.01) discard;
    outSky = vec4(srgbToLinear(sky.rgb), 1.0);
    outMaterial = vec4(0.0, 0.0, float(MAT_SKY) / 255.0, 1.0);
}
