// Depth and colour of the world behind a translucent first-person item.
// The opaque depth copy predates the item. For a water or glass surface,
// colortex7.a holds its original view distance along the camera Z axis.
#ifndef AETHERIS_HAND_GLSL
#define AETHERIS_HAND_GLSL
#include "/lib/util/space.glsl"

uniform sampler2D depthtex1;
uniform sampler2D colortex7;
uniform sampler2D colortex14;
uniform mat4 gbufferProjection;

float depthBehindHand(ivec2 pixel) {
    float opaque = texelFetch(depthtex1, pixel, 0).r;
    float surfaceZ = texelFetch(colortex7, pixel, 0).a;
    if (surfaceZ <= 0.0) return opaque;
    return min(opaque, viewToScreen(vec3(0.0, 0.0, -surfaceZ), gbufferProjection).z);
}

vec3 compositeHeldItem(vec3 fogged, ivec2 pixel) {
    vec4 hand = texelFetch(colortex14, pixel, 0);
    return hand.rgb + fogged * (1.0 - hand.a);
}
#endif
