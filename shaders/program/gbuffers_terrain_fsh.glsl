// ==============================================================================
// Aetheris Shaders — Terrain G-Buffer Fragment Shader
// Supports LabPBR 1.3 resource packs, Procedural Auto-PBR & Micro-Normal Relief,
// Blackbody Plasma Fire / Soul Fire, Living Molten Lava & Bioluminescent Veins
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/fire.glsl"
#include "/lib/lighting/pbr.glsl"

uniform sampler2D gtexture;
uniform sampler2D normals;
uniform sampler2D specular;
uniform vec3 cameraPosition;
uniform float frameTimeCounter;
uniform float alphaTestRef;

in vec2 texcoord;
in vec2 lmcoord;
in vec3 vertTint;
in float vanillaAO;
in vec3 viewNormal;
in vec3 viewTangent;
in float tangentSign;
in vec3 feetPosOut;
flat in vec2 midTexCoord;
in vec2 tileHalfSize;
flat in float vMatId;

layout(location = 0) out vec4 outAlbedo;
layout(location = 1) out vec4 outNormals;
layout(location = 2) out vec4 outMatLight;
layout(location = 3) out vec4 outPBR;

void main() {
    vec2 dUVdx = dFdx(texcoord);
    vec2 dUVdy = dFdy(texcoord);
    vec2 uvFootprint = abs(dUVdx) + abs(dUVdy);
    vec4 texSample = textureGrad(gtexture, texcoord, dUVdx, dUVdy);
    int matId = int(floor(vMatId + 0.5));

    // Sodium/Fabric multipart workaround: fire & soul fire lose mc_Entity IDs.
    // Only accept cutout flame sprites near light sources (never opaque coloured blocks).
    if (matId == MAT_DEFAULT) {
        int detectedFire = detectFireFallback(gtexture, texcoord, midTexCoord, tileHalfSize, vertTint, lmcoord);
        if (detectedFire != 0) {
            matId = detectedFire;
#ifdef FIRE_EFFECTS
            // Fragment-side flame sway replaces the missing block-ID vertex wind:
            // wiggle the flame sprite strictly inside its atlas tile so it never bleeds into neighbors.
            vec3 wpSway = mod(feetPosOut + cameraPosition, 128.0);
            float tSway = mod(frameTimeCounter, 3600.0) * 3.4;
            float swayX = sin(tSway * 1.8 + wpSway.x * 3.1 + wpSway.z * 2.7) * 0.55
                        + sin(tSway * 3.1 - wpSway.y * 2.3) * 0.28;
            float swayY = cos(tSway * 2.3 + wpSway.z * 2.1) * 0.24;
            vec2 invAtlas = 1.0 / max(vec2(textureSize(gtexture, 0)), vec2(16.0));
            vec2 tilePad = max(tileHalfSize - invAtlas * 0.5, vec2(0.0));
            vec2 tileMin = clamp(midTexCoord - tilePad, vec2(0.0005), vec2(0.9995));
            vec2 tileMax = clamp(midTexCoord + tilePad, vec2(0.0005), vec2(0.9995));
            vec2 swayUV = clamp(texcoord + vec2(swayX, swayY) * invAtlas * 1.6, tileMin, tileMax);
            vec4 swayed = textureGrad(gtexture, swayUV, dUVdx, dUVdy);
            if (swayed.a >= 0.08) {
                texSample = swayed;
            } else {
                discard;
            }
#endif
        }
    }

    if (texSample.a < max(alphaTestRef, 0.1)) {
        discard;
    }

    vec3 albedoSrgb   = texSample.rgb * vertTint;
    vec3 albedoLinear = srgbToLinear(albedoSrgb);

    vec3 geoN = safeNormalize(viewNormal);
    vec3 rawT = viewTangent - geoN * dot(viewTangent, geoN);
    vec3 T = dot(rawT, rawT) > 1e-6
        ? normalize(rawT)
        : safeNormalize(cross(abs(geoN.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0), geoN));
    vec3 B = safeNormalize(cross(geoN, T) * tangentSign);
    mat3 TBN = mat3(T, B, geoN);

    vec3 surfN = geoN;
    float finalAO = vanillaAO;
    float viewDist = length(feetPosOut);

    bool isFire = (matId == MAT_FIRE || matId == MAT_SOUL_FIRE);
    bool usedLabNormal = false;

    // --------------------------------------------------------------------------
    // 1. Blackbody HDR Plasma Fire & Arcane Soul Fire
    // --------------------------------------------------------------------------
    if (isFire) {
        finalAO = 1.0;
#ifdef FIRE_EFFECTS
        // Periodic 128-block wrap matches integer spatial frequencies (4.0, 2.5, 8.0, 5.0) for seamless float32 precision
        vec3 wp = mod(feetPosOut + cameraPosition, 128.0);
        // Exact vertical position within flame tile [0 = hot base, 1 = flickering tips]
        float flameH = saturate(0.5 + (midTexCoord.y - texcoord.y) / max(tileHalfSize.y * 2.0, 1e-5));
        float t = mod(frameTimeCounter, 3600.0) * 3.4;
        float turb1 = valueNoise3D(wp * vec3(4.0, 2.5, 4.0) + vec3(0.0, -t, 0.0));
        float turb2 = valueNoise3D(wp * vec3(8.0, 5.0, 8.0) + vec3(sin(t * 0.7) * 0.7, -t * 1.65, cos(t * 0.6) * 0.7));
        float plasma = turb1 * 0.62 + turb2 * 0.38;

        float baseL = max(luminance(texSample.rgb), maxOf(texSample.rgb) * 0.85);
        float heat  = saturate(baseL * 0.70 + (1.0 - flameH) * 0.38 + (plasma - 0.45) * 0.54);

        vec3 plasmaCol;
        if (matId == MAT_FIRE) {
            // Physical Blackbody temperature gradient: crimson -> molten orange -> gold -> white-hot core
            vec3 cEdge = vec3(0.62, 0.04, 0.005);
            vec3 cMid  = vec3(0.96, 0.25, 0.015);
            vec3 cGold = vec3(1.14, 0.64, 0.11);
            vec3 cCore = vec3(1.25, 1.08, 0.76);
            plasmaCol = mix(cEdge, cMid,  smoothstep(0.05, 0.36, heat));
            plasmaCol = mix(plasmaCol, cGold, smoothstep(0.34, 0.70, heat));
            plasmaCol = mix(plasmaCol, cCore, smoothstep(0.68, 0.96, heat));
        } else {
            // Arcane Soul Fire plasma gradient: deep sapphire -> electric cyan -> ice plasma -> star-white core
            vec3 sEdge = vec3(0.05, 0.18, 0.78);
            vec3 sMid  = vec3(0.06, 0.68, 1.12);
            vec3 sIce  = vec3(0.28, 1.04, 1.22);
            vec3 sCore = vec3(0.96, 1.18, 1.26);
            plasmaCol = mix(sEdge, sMid,  smoothstep(0.05, 0.36, heat));
            plasmaCol = mix(plasmaCol, sIce,  smoothstep(0.34, 0.70, heat));
            plasmaCol = mix(plasmaCol, sCore, smoothstep(0.68, 0.96, heat));
        }

        albedoLinear = mix(albedoLinear, plasmaCol, 0.90);
#endif
        outAlbedo   = vec4(max(albedoLinear, vec3(0.0)), 1.0);
        outNormals  = vec4(encodeNormal(geoN), encodeNormal(geoN));
        outMatLight = vec4(1.0, lmcoord.y, float(matId) / 255.0, 1.0);
        outPBR      = vec4(0.10, 0.02, 0.0, 1.0);
        return;
    }

    // --------------------------------------------------------------------------
    // 2. Authentic Vanilla Lava (Preserves Pure MC Animated Lava Texture)
    // --------------------------------------------------------------------------
    if (matId == MAT_LAVA) {
        outAlbedo   = vec4(max(albedoLinear, vec3(0.0)), 1.0);
        outNormals  = vec4(encodeNormal(geoN), encodeNormal(geoN));
        outMatLight = vec4(1.0, lmcoord.y, float(MAT_LAVA) / 255.0, 1.0);
        outPBR      = vec4(0.10, 0.04, 0.0, 0.72);
        return;
    }

#ifdef LABPBR_SUPPORT
    vec4 nTex = textureGrad(normals, texcoord, dUVdx, dUVdy);
    bool hasLabNormal = (length(nTex.xy - vec2(0.5)) > 0.008)
                     || (nTex.b < 0.992 && nTex.b > 0.004)
                     || (nTex.a < 0.992 && nTex.a > 0.004);
    if (hasLabNormal) {
        vec2 nXY = nTex.xy * 2.0 - 1.0;
        float nZ = sqrt(saturate(1.0 - dot(nXY, nXY)));
        surfN = safeNormalize(TBN * vec3(nXY, nZ));
        if (nTex.b > 0.01) {
            finalAO *= mix(1.0, nTex.b, 0.55);
        }
        usedLabNormal = true;
    }
#endif

#ifdef PROCEDURAL_NORMALS
    // Tile-boundary-safe micro-relief bump mapping for vanilla textures
    if (!usedLabNormal && BUMP_STRENGTH > 0.001 && matId != MAT_FOLIAGE && matId != MAT_LEAVES && matId != MAT_GLASS && matId != MAT_WATER && viewDist < 42.0) {
        vec2 atlasSize = max(vec2(textureSize(gtexture, 0)), vec2(16.0));
        vec2 invAtlas  = 1.0 / atlasSize;
        vec2 stepUV    = 0.65 * invAtlas;
        vec2 safeStep  = min(stepUV, max(tileHalfSize * 0.85, vec2(0.0)));

        // Step strictly inward toward mc_midTexCoord using explicit gradients (no center-block mip seam!)
        if (min(safeStep.x, safeStep.y) > 0.20 * min(invAtlas.x, invAtlas.y)) {
            vec2 signIn = vec2(texcoord.x > midTexCoord.x ? -1.0 : 1.0,
                               texcoord.y > midTexCoord.y ? -1.0 : 1.0);
            vec4 sX = textureGrad(gtexture, texcoord + vec2(signIn.x * safeStep.x, 0.0), dUVdx, dUVdy);
            vec4 sY = textureGrad(gtexture, texcoord + vec2(0.0, signIn.y * safeStep.y), dUVdx, dUVdy);

            float lC = luminance(texSample.rgb);
            float lX = sX.a > 0.5 ? luminance(sX.rgb) : lC;
            float lY = sY.a > 0.5 ? luminance(sY.rgb) : lC;

            // Fade smoothly with distance and UV footprint to prevent grazing/mip shimmer
            // Keep smooth glossy blocks (Obsidian, polished blackstone, metals) sleek instead of grainy
            float glossDamp = (matId == MAT_POLISHED || matId == MAT_METAL) ? 0.30 : 1.0;
            float mipAtten  = smoothstep(max(stepUV.x, stepUV.y) * 4.0, max(stepUV.x, stepUV.y) * 1.1, max(uvFootprint.x, uvFootprint.y));
            float distAtten = 1.0 - smoothstep(14.0, 42.0, viewDist);
            float bumpScale = BUMP_STRENGTH * 2.15 * distAtten * mipAtten * glossDamp;
            vec2 grad = clamp(vec2((lC - lX) * signIn.x, (lC - lY) * signIn.y) * bumpScale, vec2(-0.44), vec2(0.44));
            vec3 tanBump = safeNormalize(vec3(grad.x, grad.y, 1.0));
            surfN = safeNormalize(TBN * tanBump);
        }
    }
#endif

    // PBR Data: prefer LabPBR 1.3 specular map when present, else Procedural Auto-PBR
    vec4 pbrData = generateAutoPBR(albedoSrgb, matId);
#ifdef LABPBR_SUPPORT
    vec4 sTex = textureGrad(specular, texcoord, dUVdx, dUVdy);
    float labEmit = (sTex.a < 0.996 && sTex.a > 0.002) ? sTex.a : 0.0;
    if (sTex.r + sTex.g + sTex.b + labEmit > 0.004) {
        pbrData = vec4(sTex.r, sTex.g, sTex.b, max(labEmit, pbrData.a * 0.5));
    }
#endif

    outAlbedo   = vec4(albedoLinear, 1.0);
    outNormals  = vec4(encodeNormal(surfN), encodeNormal(geoN));
    outMatLight = vec4(lmcoord.x, lmcoord.y, float(matId) / 255.0, finalAO);
    outPBR      = pbrData;
}
