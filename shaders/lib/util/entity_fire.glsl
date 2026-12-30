// Vanilla draws burning-entity flames as full-block-light quads from the
// block atlas, with the same two animated sprites as fire on the terrain.
#ifndef AETHERIS_ENTITY_FIRE_GLSL
#define AETHERIS_ENTITY_FIRE_GLSL
#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

uniform sampler2D gtexture;
in vec2 mc_midTexCoord;
flat out int entityFireMaterial;

int identifyEntityFlame(vec2 uv, float blockLight, vec3 tint) {
    if (blockLight < 0.99 || minOf(tint) < 0.98) return 0;
    ivec2 size = textureSize(gtexture, 0);
    if (max(size.x, size.y) < 512 || any(lessThanEqual(mc_midTexCoord, vec2(0.0)))) return 0;
    vec2 halfSize = abs(uv - mc_midTexCoord);
    vec2 extent = halfSize * vec2(size);
    // Exclude skins, narrow UV strips and partial atlas quads.
    if (min(extent.x, extent.y) < 5.0 || abs(extent.x - extent.y) > 1.0) return 0;
    if (any(lessThan(mc_midTexCoord - halfSize, vec2(-1e-5))) ||
        any(greaterThan(mc_midTexCoord + halfSize, vec2(1.00001)))) return 0;

    // Other full-bright atlas items can share a flame's hue. Check for a
    // clear top, continuous bright base and several saturated middle texels.
    vec2 center = mc_midTexCoord * vec2(size);
    bool warm = true, cool = true;
    int count = 0;
    float contrast = 0.0;
    for (int i = 0; i < 4; ++i) {
        float x = (i < 2 ? -1.0 : 1.0) * ((i & 1) == 0 ? 0.69 : 0.31);
        vec2 col = center + vec2(x * extent.x, 0.0);
        ivec2 top = ivec2(col - vec2(0.0, extent.y - 0.5));
        if (texelFetch(gtexture, top, 0).a > 0.2) return 0;
        vec4 base = texelFetch(gtexture, ivec2(col + vec2(0.0, extent.y * 0.81)), 0);
        if (base.a < 0.8) return 0;
        vec4 c = texelFetch(gtexture, ivec2(col + vec2(0.0, extent.y * 0.31)), 0);
        if (c.a < 0.5) continue;
        warm = warm && min(c.r, base.r) > 0.66 && c.r + 0.01 >= c.g && c.g + 0.01 >= c.b;
        cool = cool && min(c.b, base.b) > 0.44 && abs(c.g - c.b) < 0.12;
        contrast = max(contrast, abs(c.r - c.b));
        ++count;
    }
    if (count < 2 || contrast < 0.34) return 0;
    return warm ? MAT_FIRE : (cool ? MAT_SOUL_FIRE : 0);
}
#endif
