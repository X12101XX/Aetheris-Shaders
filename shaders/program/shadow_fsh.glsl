// ==============================================================================
// Aetheris Shaders — Shadow Pass Fragment Shader (PCSS + RSM)
// Shared across Overworld & Nether (DIMENSION_NETHER discards immediately)
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/fire.glsl"

uniform sampler2D gtexture;
uniform int entityId;

in vec2 texcoord;
flat in vec2 midTexCoord;
in vec2 tileHalfSize;
in vec2 lmcoord;
in vec4 glcolor;
in vec3 vWorldNormal;
flat in float vBlockId;

layout(location = 0) out vec4 outShadowColor0;
layout(location = 1) out vec4 outShadowColor1;

void main() {
#ifdef DIMENSION_NETHER
    discard;
#else
    int blockId = int(floor(vBlockId + 0.5));
    // Fire, Soul Fire & Lightning Bolts are pure intangible plasma — never cast dark shadows!
    if (blockId == 10017 || blockId == 10018 || entityId == 103) {
        discard;
    }

    vec3 worldN = safeNormalize(vWorldNormal);

    // Flag water surfaces in shadowcolor0 with alpha = 0.05 so opaque seafloor receives caustics
    if (blockId == 10001) {
        outShadowColor0 = vec4(0.35, 0.78, 0.95, 0.05);
        outShadowColor1 = vec4(encodeNormal(worldN), 0.0, 1.0);
        return;
    }

    // Cast one partially occluding canopy per leaf block. A single tile-centre
    // lookup preserves the tint for reflections without tracing the cutout holes.
    if (blockId == 10004) {
        vec3 leaf = textureLod(gtexture, midTexCoord, 2.0).rgb * glcolor.rgb;
        const float coverage = 0.80;
        outShadowColor0 = vec4(leaf, 1.0);
        outShadowColor1 = vec4(encodeNormal(worldN), 1.0, 0.5 + 0.5 * coverage);
        return;
    }

    // Retain cutout coverage for short plants and vines.
    vec2 dx = dFdx(texcoord), dy = dFdy(texcoord);
    vec4 texSample;
    float coverage = 1.0;
#if SHADOW_QUALITY > 0
    if (blockId == 10002 || blockId == 10003) {
        vec2 limit = max(tileHalfSize - 0.5 / vec2(textureSize(gtexture, 0)), vec2(0.0));
        vec2 lo = midTexCoord - limit, hi = midTexCoord + limit;
        vec2 u = 0.25 * (dx + dy), v = 0.25 * (dx - dy);
        vec4 a = textureGrad(gtexture, clamp(texcoord + u, lo, hi), dx, dy);
        vec4 b = textureGrad(gtexture, clamp(texcoord - u, lo, hi), dx, dy);
        vec4 c = textureGrad(gtexture, clamp(texcoord + v, lo, hi), dx, dy);
        vec4 d = textureGrad(gtexture, clamp(texcoord - v, lo, hi), dx, dy);
        float sum = a.a + b.a + c.a + d.a;
        coverage = sum * 0.25;
        texSample = vec4((a.rgb*a.a + b.rgb*b.a + c.rgb*c.a + d.rgb*d.a) / max(sum, 1e-5), coverage);
    } else
#endif
    {
        texSample = textureGrad(gtexture, texcoord, dx, dy);
    }
    if (texSample.a < 0.1) {
        discard;
    }

    // Sodium/Fabric multipart fallback: ensure fire/soul_fire with stripped blockId never casts shadows
    if (blockId == 0 && lmcoord.x > 0.35) {
        int detFire = detectFireFallback(gtexture, texcoord, midTexCoord, tileHalfSize, glcolor.rgb, lmcoord);
        if (detFire != 0) {
            discard;
        }
    }

    vec3 rgb = texSample.rgb * glcolor.rgb;
    float alpha = texSample.a;
    bool isOpaque = (blockId != 10006 && blockId != 10032 && blockId != 10005 && blockId != 10014 && alpha > 0.92);
    if (blockId == 10035) {
        // Tinted glass renders in the translucent shadow pass (shadowtex0),
        // but must block 100% of direct sunlight and volumetric shafts.
        outShadowColor0 = vec4(0.0, 0.0, 0.0, 1.0);
        outShadowColor1 = vec4(encodeNormal(worldN), 1.0, 1.0);
        return;
    }

    outShadowColor0 = vec4(rgb, isOpaque ? 1.0 : clamp(alpha, 0.16, 0.90));
    // Preserve depth, albedo and solidity for ordinary shadows and diffuse GI.
    // Reserve values below 0.5 for player rejection in the reflection pass.
    float reflectable = entityId == ENTITY_PLAYER ? 0.0 : 0.5 + 0.5 * coverage;
    outShadowColor1 = vec4(encodeNormal(worldN), isOpaque ? 1.0 : 0.25, reflectable);
#endif
}
