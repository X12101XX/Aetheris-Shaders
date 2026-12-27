#version 330 compatibility
/* RENDERTARGETS: 0,1 */
// ==============================================================================
// Aetheris Shaders — Shadow Pass Fragment Shader (PCSS + Reflective Shadow Map)
// shadowcolor0: Translucent tint/water marker + Opaque sunlit albedo (for RSM GI & RT reflections)
// shadowcolor1: Encoded world-space surface normal + opaque solidity (B) + reflection eligibility (A)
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

    vec4 texSample = texture(gtexture, texcoord);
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
    // With separateAo = true, keep texSample.a pure for translucent glass detection
    float alpha = texSample.a;
    bool isOpaque = (blockId != 10006 && blockId != 10005 && blockId != 10014 && alpha > 0.92);

    outShadowColor0 = vec4(rgb, isOpaque ? 1.0 : clamp(alpha, 0.16, 0.90));
    // Preserve depth, albedo and solidity for ordinary shadows and diffuse GI.
    float reflectable = entityId == ENTITY_PLAYER ? 0.0 : 1.0;
    outShadowColor1 = vec4(encodeNormal(worldN), isOpaque ? 1.0 : 0.25, reflectable);
}
