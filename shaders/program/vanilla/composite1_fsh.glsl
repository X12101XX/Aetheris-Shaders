// Minimal vanilla-style distance fog using the biome fog colour.
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"

#ifndef VANILLA_FOG_DENSITY
#define VANILLA_FOG_DENSITY 0.008
#endif

uniform sampler2D colortex0;
uniform sampler2D depthtex0;
uniform vec3 fogColor;
uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferModelViewInverse;

in vec2 texcoord;

layout(location = 0) out vec4 outColor;

void main() {
    vec3 col = texture(colortex0, texcoord).rgb;
    float depth = texture(depthtex0, texcoord).r;

    if (depth < 0.9999) {
        vec3 viewPos = screenToView(vec3(texcoord, depth), gbufferProjectionInverse);
        vec3 feetPos = viewToFeet(viewPos, gbufferModelViewInverse);
        float dist = length(feetPos);
        float fog = saturate(1.0 - exp(-dist * VANILLA_FOG_DENSITY));
        col = mix(col, srgbToLinear(max(fogColor, vec3(0.0))), fog);
    }

    outColor = vec4(max(col, vec3(0.0)), 1.0);
}
