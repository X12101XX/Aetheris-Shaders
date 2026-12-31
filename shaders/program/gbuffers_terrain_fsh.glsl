// ==============================================================================
// Aetheris Shaders — Terrain G-Buffer Fragment Shader
// Supports LabPBR 1.3, Procedural Auto-PBR & Micro-Normal Relief,
// Blackbody Plasma Fire / Soul Fire (with Sodium fallback voxelization),
// Living Molten Lava & Bioluminescent Veins
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/fire.glsl"
#include "/lib/lighting/pbr.glsl"
#include "/lib/lighting/labpbr.glsl"
#include "/lib/lighting/voxel.glsl"

uniform sampler2D gtexture;
uniform sampler2D normals;
uniform vec3 cameraPosition;
uniform float frameTimeCounter;
uniform float alphaTestRef;

layout(rgba8) writeonly uniform image3D voxelAlbedoImg;
layout(rgba16f) writeonly uniform image3D voxelEmitImg;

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
flat in vec3 vBlockCenterFeet;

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
    if (matId == MAT_DEFAULT) {
        int detectedFire = detectFireFallback(gtexture, texcoord, midTexCoord, tileHalfSize, vertTint, lmcoord);
        if (detectedFire != 0) {
            matId = detectedFire;
            // Inject fallback-detected Fire / Soul Fire directly into the 3D voxel emitter grid!
            ivec3 fireVC = feetToVoxelCoord(vBlockCenterFeet, cameraPosition);
            if (inVoxelBounds(fireVC)) {
                vec4 fAlb, fEmit;
                int fBlockId = (detectedFire == MAT_SOUL_FIRE) ? 10018 : 10017;
                classifyVoxelBlock(fBlockId, 15.0, vec3(1.0), vec3(1.0), fAlb, fEmit);
                imageStore(voxelAlbedoImg, fireVC, fAlb);
                imageStore(voxelEmitImg, fireVC, fEmit);
            }
#ifdef FIRE_EFFECTS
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
    // 1. Calibrated Blackbody Plasma Fire & Arcane Soul Fire
    // --------------------------------------------------------------------------
    if (isFire) {
        finalAO = 1.0;
#ifdef FIRE_EFFECTS
        vec3 wp = mod(feetPosOut + cameraPosition, 128.0);
        float flameH = saturate(0.5 + (midTexCoord.y - texcoord.y) / max(tileHalfSize.y * 2.0, 1e-5));
        float t = mod(frameTimeCounter, 3600.0) * 3.4;
        float turb1 = valueNoise3D(wp * vec3(4.0, 2.5, 4.0) + vec3(0.0, -t, 0.0));
        float turb2 = valueNoise3D(wp * vec3(8.0, 5.0, 8.0) + vec3(sin(t * 0.7) * 0.7, -t * 1.65, cos(t * 0.6) * 0.7));
        float plasma = turb1 * 0.62 + turb2 * 0.38;

        // Perceptual luminance preserves the full tip -> body -> core contrast
        // of the sprite instead of flattening saturated reds/cyans to high heat.
        float texHeat = smoothstep(0.20, 0.94, luminance(texSample.rgb));
        float baseProfile = safePow(1.0 - flameH, 1.45);
        float heat = saturate(texHeat * 0.68 + baseProfile * 0.26 + (plasma - 0.50) * 0.24);

        vec3 plasmaCol;
        if (matId == MAT_FIRE) {
            vec3 cEdge = vec3(0.42, 0.022, 0.002);
            vec3 cMid  = vec3(0.86, 0.16,  0.006);
            vec3 cGold = vec3(0.98, 0.46,  0.032);
            vec3 cCore = vec3(1.00, 0.84,  0.34);
            plasmaCol = mix(cEdge, cMid,  smoothstep(0.04, 0.34, heat));
            plasmaCol = mix(plasmaCol, cGold, smoothstep(0.32, 0.68, heat));
            plasmaCol = mix(plasmaCol, cCore, smoothstep(0.72, 0.97, heat));
        } else {
            vec3 sEdge = vec3(0.012, 0.10, 0.50);
            vec3 sMid  = vec3(0.018, 0.44, 0.84);
            vec3 sIce  = vec3(0.09,  0.76, 0.96);
            vec3 sCore = vec3(0.52,  0.94, 1.00);
            plasmaCol = mix(sEdge, sMid,  smoothstep(0.04, 0.34, heat));
            plasmaCol = mix(plasmaCol, sIce,  smoothstep(0.32, 0.68, heat));
            plasmaCol = mix(plasmaCol, sCore, smoothstep(0.72, 0.97, heat));
        }

        albedoLinear = mix(albedoLinear, plasmaCol, 0.62);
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

    vec4 pbrData;
#ifdef LABPBR_SUPPORT
    vec4 sTex = textureGrad(specular, texcoord, dUVdx, dUVdy);
    vec4 nTex = textureGrad(normals, texcoord, dUVdx, dUVdy);
    bool authored = hasLabSpecular(sTex);
    // Keep intentionally flat parts of a material flat.
    bool mappedNormal = hasLabNormal(nTex);
    usedLabNormal = authored || mappedNormal;
    if (mappedNormal) {
        surfN = safeNormalize(TBN * labTangentNormal(nTex.xy));
        finalAO *= nTex.b;
    }
    if (authored) pbrData = packLabMaterial(sTex);
    else
#endif
        pbrData = generateAutoPBR(albedoSrgb, matId);

#ifdef PROCEDURAL_NORMALS
    if (!usedLabNormal && BUMP_STRENGTH > 0.001 && matId != MAT_FOLIAGE && matId != MAT_LEAVES && matId != MAT_GLASS && matId != MAT_WATER && viewDist < 42.0) {
        vec2 atlasSize = max(vec2(textureSize(gtexture, 0)), vec2(16.0));
        vec2 invAtlas  = 1.0 / atlasSize;
        vec2 stepUV    = 0.65 * invAtlas;
        vec2 safeStep  = min(stepUV, max(tileHalfSize * 0.85, vec2(0.0)));

        if (min(safeStep.x, safeStep.y) > 0.20 * min(invAtlas.x, invAtlas.y)) {
            vec2 signIn = vec2(texcoord.x > midTexCoord.x ? -1.0 : 1.0,
                               texcoord.y > midTexCoord.y ? -1.0 : 1.0);
            vec4 sX = textureGrad(gtexture, texcoord + vec2(signIn.x * safeStep.x, 0.0), dUVdx, dUVdy);
            vec4 sY = textureGrad(gtexture, texcoord + vec2(0.0, signIn.y * safeStep.y), dUVdx, dUVdy);

            float lC = luminance(texSample.rgb);
            float lX = sX.a > 0.5 ? luminance(sX.rgb) : lC;
            float lY = sY.a > 0.5 ? luminance(sY.rgb) : lC;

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

    outAlbedo   = vec4(albedoLinear, 1.0);
    outNormals  = vec4(encodeNormal(surfN), encodeNormal(geoN));
    outMatLight = vec4(lmcoord.x, lmcoord.y, float(matId) / 255.0, finalAO);
    outPBR      = pbrData;
}
