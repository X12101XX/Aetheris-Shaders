// ==============================================================================
// Aetheris Shaders — Entities G-Buffer FSH
// Preserves damage red flash / creeper flash (entityColor) & emissive mobs
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

uniform sampler2D gtexture;
uniform vec4 entityColor;
uniform float frameTimeCounter;
uniform float alphaTestRef;

in vec2 texcoord;
in vec2 lmcoord;
in vec4 glcolor;
in vec3 viewNormal;
flat in float vEntId;
flat in int entityFireMaterial;

layout(location = 0) out vec4 outAlbedo;
layout(location = 1) out vec4 outNormals;
layout(location = 2) out vec4 outMatLight;
layout(location = 3) out vec4 outPBR;

void main() {
    vec4 sprite = texture(gtexture, texcoord);
    vec4 color = sprite * glcolor;
    if (color.a < max(alphaTestRef, 0.02)) {
        discard;
    }

    // Apply entity hurt flash / TNT / creeper charge flash
    color.rgb = mix(color.rgb, entityColor.rgb, entityColor.a);

    vec3 albedoLinear = srgbToLinear(color.rgb);
    vec3 geoN = safeNormalize(viewNormal);

    float emission = 0.0;
    float smoothness = 0.24;
    int entId = int(floor(vEntId + 0.5));
    int matId = entId == ENTITY_PLAYER ? MAT_PLAYER : MAT_ENTITY;
    if (entityFireMaterial != 0) {
        // Use the same HDR flame path in deferred6. Damage flashes affect
        // the mob underneath, never the flame sprite.
        albedoLinear = srgbToLinear(sprite.rgb);
        matId = entityFireMaterial;
        emission = 1.0;
        smoothness = 0.05;
    } else if (entId == 101) {
        // Combine luminance & peak channel so red-orange Magma Cubes, Blazes, Warden veins & Dragon Fireballs glow vividly
        float radiantEnergy = max(luminance(color.rgb), maxOf(color.rgb) * 0.78);
        emission = smoothstep(0.22, 0.66, radiantEnergy) * 0.96;
        albedoLinear *= mix(1.0, 1.48, emission);
    } else if (entId == 102) {
        // End Crystals, Experience Orbs, Eye of Ender & Fireworks blaze into lush HDR bloom!
        float pulse = 0.90 + 0.14 * sin(frameTimeCounter * 4.2);
        float coreBoost = smoothstep(0.24, 0.72, maxOf(color.rgb));
        float l = luminance(albedoLinear);
        vec3 vivid = max(mix(vec3(l), albedoLinear, 1.25), vec3(0.0));
        albedoLinear = mix(albedoLinear * 1.35, vivid * 2.55 * pulse, coreBoost);
        emission = 1.0;
        smoothness = 0.92;
    } else if (entId == 103) {
        // Dedicated Lightning Bolt Electric Plasma Core (handled like Blackbody Fire in deferred1 -> strong HDR bloom!)
#ifdef LIGHTNING_EFFECTS
        float crackle = 0.88 + 0.22 * sin(frameTimeCounter * 42.0 + texcoord.y * 19.0);
        float coreMask = smoothstep(0.18, 0.78, color.a);
        vec3 arcEdge = vec3(0.46, 0.68, 1.38);
        vec3 arcCore = vec3(1.18, 1.28, 1.55);
        albedoLinear = mix(arcEdge, arcCore, coreMask) * crackle;
        matId = MAT_LIGHTNING;
        emission = 1.0;
        smoothness = 0.10;
#else
        albedoLinear = vec3(0.75, 0.88, 1.20);
        emission = 0.85;
#endif
    }

    // Creeper white detonation flash glows cleanly
    if (entityColor.a > 0.4 && luminance(entityColor.rgb) > 0.7) {
        emission = max(emission, entityColor.a * 0.75);
    }

    // Preserve real alpha for translucent mobs (Slimes, Breeze wind, Phantoms); colortex1/2/3 have blend=off
    outAlbedo   = vec4(albedoLinear, color.a);
    outNormals  = vec4(encodeNormal(geoN), encodeNormal(geoN));
    outMatLight = vec4(lmcoord.x, lmcoord.y, float(matId) / 255.0, 1.0);
    outPBR      = vec4(smoothness, 0.04, 0.10, emission);
}
