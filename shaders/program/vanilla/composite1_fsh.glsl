// Minimal vanilla-style distance fog, fluid immersion fog & potion effects for Nether & End.
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/util/hand.glsl"

#ifndef VANILLA_FOG_DENSITY
#define VANILLA_FOG_DENSITY 0.008
#endif

uniform sampler2D colortex0;
uniform sampler2D colortex2;
uniform sampler2D depthtex0;
uniform vec3 fogColor;
uniform float far;
uniform float blindness;
uniform float darknessFactor;
uniform int isEyeInWater;
uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferModelViewInverse;

in vec2 texcoord;

layout(location = 0) out vec4 outColor;

void main() {
    vec3 col = texture(colortex0, texcoord).rgb;
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    int material = materialAt(colortex2, pixel);
    bool isHand = material == MAT_HAND;
    bool translucentHand = material == MAT_HAND_TRANSLUCENT;
    float depth = translucentHand ? depthBehindHand(pixel) : texelFetch(depthtex0, pixel, 0).r;
    bool isSky = depth >= 0.9999;

    if (!isHand) {
        float dist = far;
        if (!isSky) {
            vec3 viewPos = screenToView(vec3(texcoord, depth), gbufferProjectionInverse);
            vec3 feetPos = viewToFeet(viewPos, gbufferModelViewInverse);
            dist = length(feetPos);
        }

        if (isEyeInWater == 1) {
            float uwFog = saturate(1.0 - exp(-dist * 0.10));
            col = mix(col, vec3(0.02, 0.12, 0.22), uwFog);
        } else if (isEyeInWater == 2) {
            float lavaFog = saturate(1.0 - exp(-dist * 0.72));
            col = mix(col, vec3(0.82, 0.16, 0.02), lavaFog);
        } else if (isEyeInWater == 3) {
            float snowFog = saturate(1.0 - exp(-dist * 0.65));
            col = mix(col, vec3(0.55, 0.66, 0.80), snowFog);
        } else if (!isSky) {
            float fog = saturate(1.0 - exp(-dist * VANILLA_FOG_DENSITY));
            col = mix(col, srgbToLinear(max(fogColor, vec3(0.0))), fog);
        }

        if (blindness > 0.001) {
            float blindMask = smoothstep(2.0, 7.5, dist) * blindness;
            col *= (1.0 - blindMask * 0.96);
        }
        if (darknessFactor > 0.001) {
            float darkMask = smoothstep(4.0, 18.0, dist) * darknessFactor;
            col *= (1.0 - darkMask * 0.85);
        }
    }

    if (translucentHand) col = compositeHeldItem(col, pixel);
    outColor = vec4(max(col, vec3(0.0)), 1.0);
}
