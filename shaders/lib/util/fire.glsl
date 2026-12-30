// ==============================================================================
// Aetheris Shaders — Conservative Sodium/Multipart Fire Recognition Fallback
// Sodium 0.8.15 + Fabric API 0.141.7 drops mc_Entity IDs for multipart models
// such as fire / soul fire. This fallback identifies flame sprites ONLY when:
//   - the block is a cutout sprite (transparent + opaque samples in the same tile)
//   - it is near an emitting light source (lmcoord.x)
//   - the tile contains both dark saturated flame edges and a hot bright core
//   - colours match either orange fire or electric cyan soul fire
// Opaque coloured blocks (wool, warped planks, prismarine, pumpkin, gold) have
// zero transparent samples and are therefore never misidentified.
// ==============================================================================
#ifndef AETHERIS_FIRE_GLSL
#define AETHERIS_FIRE_GLSL

#include "/lib/util/math.glsl"

// For an already known light-emitting sprite, look for the transparent
// upper edge and a broad, coloured base. This is stable across animation
// frames even when the centre of the flame happens to be transparent.
int emittingFireSprite(sampler2D atlas, vec2 mid, vec2 halfSize) {
    vec2 pixel = 1.0 / vec2(textureSize(atlas, 0));
    if (any(lessThan(halfSize, 2.0 * pixel))) return 0;
    vec2 top = mid - vec2(0.0, halfSize.y - 0.5 * pixel.y);
    vec2 side = vec2(0.60 * halfSize.x, 0.0);
    if (min(textureLod(atlas, top - side, 0.0).a,
            textureLod(atlas, top + side, 0.0).a) > 0.20) return 0;

    vec4 base = vec4(0.0);
    for (int i = 0; i < 6; ++i) {
        vec2 uv = mid + vec2(float(i % 3 - 1) * 0.62, i < 3 ? 0.32 : 0.56) * halfSize;
        vec4 sampleCol = textureLod(atlas, uv, 0.0);
        base += vec4(sampleCol.rgb * sampleCol.a, sampleCol.a);
    }
    if (base.a < 2.0) return 0;
    vec3 c = base.rgb / base.a;
    if (c.r > 0.50 && c.r > c.b * 1.40 && c.g > c.b) return MAT_FIRE;
    if (min(c.g, c.b) > 0.45 && min(c.g, c.b) > c.r * 1.40) return MAT_SOUL_FIRE;
    return 0;
}

int detectFireFallback(
    sampler2D tex,
    vec2 uv,
    vec2 midTex,
    vec2 halfSize,
    vec3 vertTint,
    vec2 lm
) {
    if (lm.x < 0.35) return 0;

    vec2 hs = max(halfSize, vec2(1e-5));

    // Fast corner pre-check: solid opaque blocks (wool, planks, gold, pumpkin,
    // prismarine) have zero transparent pixels in the tile and exit after 4 taps.
    const vec2 cornerOffs[4] = vec2[4](
        vec2(-0.58,  0.50),
        vec2( 0.58,  0.50),
        vec2(-0.58, -0.50),
        vec2( 0.58, -0.50)
    );

    int transparentCount = 0;
    int opaqueCount = 0;
    vec3 avgCol = vec3(0.0);
    float orangeScore = 0.0;
    float cyanScore = 0.0;
    float maxLum = 0.0;
    float minLum = 1.0;

    for (int i = 0; i < 4; i++) {
        vec4 s = textureLod(tex, clamp(midTex + cornerOffs[i] * hs, vec2(0.0005), vec2(0.9995)), 0.0);
        if (s.a < 0.12) {
            transparentCount++;
            continue;
        }
        vec3 c = max(s.rgb * vertTint, vec3(0.0));
        float l = luminance(c);
        opaqueCount++;
        avgCol += c;
        maxLum = max(maxLum, l);
        minLum = min(minLum, l);
        orangeScore = max(orangeScore, c.r - max(c.g * 0.75, c.b * 1.70));
        cyanScore = max(cyanScore, min(c.g, c.b) - c.r * 1.45);
    }

    // Solid opaque tile -> not a flame sprite
    if (transparentCount == 0) return 0;

    // Remaining center + cardinal samples for reliable flame colour & core detection
    const vec2 innerOffs[5] = vec2[5](
        vec2( 0.00,  0.00),
        vec2( 0.00,  0.62),
        vec2( 0.00, -0.62),
        vec2(-0.62,  0.00),
        vec2( 0.62,  0.00)
    );

    for (int i = 0; i < 5; i++) {
        vec4 s = textureLod(tex, clamp(midTex + innerOffs[i] * hs, vec2(0.0005), vec2(0.9995)), 0.0);
        if (s.a < 0.12) {
            transparentCount++;
            continue;
        }
        vec3 c = max(s.rgb * vertTint, vec3(0.0));
        float l = luminance(c);
        opaqueCount++;
        avgCol += c;
        maxLum = max(maxLum, l);
        minLum = min(minLum, l);
        orangeScore = max(orangeScore, c.r - max(c.g * 0.75, c.b * 1.70));
        cyanScore = max(cyanScore, min(c.g, c.b) - c.r * 1.45);
    }

    // Cutout sprite test: need both transparent and opaque samples
    if (transparentCount < 3 || opaqueCount < 2) return 0;

    // Flame sprites contain both dark saturated edges and a hot bright core
    if (maxLum < 0.60 || minLum > maxLum * 0.84) return 0;

    vec3 avg = avgCol / float(opaqueCount);

    // Electric cyan / blue Soul Fire
    if (cyanScore > 0.16 && avg.r < 0.48 && (avg.g + avg.b) > avg.r * 1.90
        && maxLum > 0.68 && lm.x > 0.36) {
        return MAT_SOUL_FIRE;
    }
    // Orange / yellow regular Fire
    if (orangeScore > 0.20 && avg.r > avg.b * 1.70 && avg.r > 0.40
        && maxLum > 0.72 && lm.x > 0.40) {
        return MAT_FIRE;
    }
    return 0;
}

#endif
