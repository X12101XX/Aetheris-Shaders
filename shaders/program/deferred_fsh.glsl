// ==============================================================================
// Aetheris Shaders — Deferred Pass 0 FSH
// Ground-Truth AO (GTAO), Contact Shadows & True 3D Colored Light Emitter Pyramid
// Writes mipmapped emitter linear RGB flux (colortex6) & signed 3D feet-space
// emitter coordinates (colortex7) for exact 3D centroid reconstruction in Pass 1!
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#ifndef DIMENSION_NETHER
#include "/lib/atmosphere/sky.glsl"
#include "/lib/lighting/shadows.glsl"
#endif

uniform sampler2D depthtex0;
uniform sampler2D colortex0;
uniform sampler2D colortex1;
uniform sampler2D colortex2;
uniform sampler2D colortex3;

uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform vec3 sunPosition;
uniform vec3 moonPosition;
uniform vec3 shadowLightPosition;
uniform float rainStrength;
uniform float thunderStrength;
uniform float viewWidth;
uniform float viewHeight;
uniform int frameCounter;

in vec2 texcoord;

layout(location = 0) out vec4 outAOContact;
layout(location = 1) out vec4 outEmitterFlux;
layout(location = 2) out vec4 outEmitterPos;

// ------------------------------------------------------------------------------
// Extract pre-calibrated linear radiometric RGB flux & 3D feet-space position
// of any glowing block / flame / lava / crystal / luminous entity on screen.
// Matching perceptual radiance across emitter types ensures linear superposition
// between adjacent warm & cool lights (e.g. Lava + Soul Fire) has ZERO ridges!
// ------------------------------------------------------------------------------
void extractColoredEmitter3D(vec2 uv, float depth, out vec4 fluxOut, out vec4 posOut) {
    fluxOut = vec4(0.0);
    posOut  = vec4(0.0);
    if (depth >= 0.9998 || isHandDepth(depth)) return;

    vec4 ml = texture(colortex2, uv);
    int matId = int(floor(ml.b * 255.0 + 0.5));
    float emit = texture(colortex3, uv).a;

    vec3 emitCol = vec3(0.0);
    float power  = 0.0;

    if (matId == MAT_SOUL_FIRE) {
        emitCol = vec3(0.10, 0.92, 1.28);
        power   = 1.65;
    } else if (matId == MAT_FIRE) {
        emitCol = vec3(1.26, 0.56, 0.12);
        power   = 1.35;
    } else if (matId == MAT_LAVA) {
        emitCol = vec3(1.22, 0.48, 0.12);
        power   = 0.72;
    } else if (matId == MAT_LIGHTNING) {
        emitCol = vec3(0.36, 0.76, 1.34);
        power   = 1.65;
    } else if (emit > 0.08) {
        vec3 rawAlb = max(texture(colortex0, uv).rgb, vec3(0.0));
        float l = luminance(rawAlb);
        // Enrich chromatic purity so Soul Lanterns, Sea Lanterns, Copper Lanterns,
        // Crying Obsidian, Amethyst, Redstone & Colored Candles cast vivid spectral hues
        vec3 vivid = max(mix(vec3(l), rawAlb, 1.65), vec3(0.0));
        float peak = maxOf(vivid);
        if (peak > 0.02) {
            emitCol = vivid / peak;
            if (matId == MAT_EMISSIVE_COOL) {
                emitCol *= vec3(0.74, 1.08, 1.20);
                // Preserve cool cyan-aqua hue on white-hot Soul Torch / Soul Lantern / Sea Lantern cores
                if (rawAlb.b >= rawAlb.r * 0.92) {
                    emitCol = mix(emitCol, vec3(0.12, 0.88, 1.24), 0.38);
                }
            } else if (matId == MAT_EMISSIVE_MAGIC) {
                emitCol *= vec3(1.12, 0.74, 1.28);
            } else if (matId == MAT_EMISSIVE_WARM) {
                emitCol *= vec3(1.12, 0.95, 0.78);
            }
            float eNorm = clamp(0.68 / max(luminance(emitCol), 0.26), 0.85, 1.36);
            emitCol *= eNorm;

            float typeScale = 1.38;
            if (matId == MAT_NETHER_VEINS) typeScale = 0.48;
            else if (matId == MAT_ORE)     typeScale = 0.32;
            power = smoothstep(0.08, 0.68, emit) * typeScale;
        }
    }

    if (power <= 0.001) return;

    vec3 vp = screenToView(vec3(uv, depth), gbufferProjectionInverse);
    vec3 fp = viewToFeet(vp, gbufferModelViewInverse);
    float camDist = length(fp);
    float farFade = 1.0 - smoothstep(64.0, 92.0, camDist);
    if (farFade <= 0.001) return;

    // Gentle distance weighting prefers foreground emitters within shared mip cells
    float w = (power * farFade) / (1.0 + camDist * 0.06);
    fluxOut = vec4(max(emitCol, vec3(0.0)) * w, w);
    // Store signed 3D feet-space coordinates * w (RGBA16F preserves sign for exact 3D centroid!)
    posOut  = vec4(fp * w, w);
}

// Fast Horizon-Based / Ground-Truth Ambient Occlusion in View Space
float computeGTAO(vec2 uv, vec3 viewPos, vec3 viewN, vec2 jitterUV, float dither) {
#ifndef GTAO_ENABLED
    return 1.0;
#endif
    float dist = max(-viewPos.z, 0.25);
    if (dist > 66.0) return 1.0;

    // Project a 0.95-block world radius into screen space
    float projRadius = clamp(0.95 * gbufferProjection[1][1] / dist, 0.004, 0.065);
    float aspect = viewHeight / max(viewWidth, 1.0);
    vec2 radiusUV = vec2(projRadius * aspect, projRadius);

    const int DIRS = 6;
    const int STEPS = 2;
    float occ = 0.0;
    float baseAngle = dither * TAU;

    for (int i = 0; i < DIRS; i++) {
        float ang = baseAngle + (float(i) / float(DIRS)) * TAU;
        vec2 dir = vec2(cos(ang), sin(ang)) * radiusUV;

        float maxHorizon = 0.0;
        for (int s = 1; s <= STEPS; s++) {
            float frac = (float(s) - 0.35 + dither * 0.35) / float(STEPS);
            vec2 sampleUV = uv + dir * frac;
            if (sampleUV.x < 0.001 || sampleUV.x > 0.999 || sampleUV.y < 0.001 || sampleUV.y > 0.999) {
                continue;
            }
            float sd = texture(depthtex0, sampleUV).r;
            if (sd >= 0.9998 || isHandDepth(sd)) continue;

            vec3 sampleView = screenToView(vec3(sampleUV - jitterUV, sd), gbufferProjectionInverse);
            vec3 diff = sampleView - viewPos;
            float diffLen = length(diff);
            if (diffLen < 1e-4) continue;

            float falloff = saturate(1.0 - sq(diffLen / 1.45));
            float angleBias = 0.07 + dist * 0.0014;
            float horizon = saturate(dot(diff / diffLen, viewN) - angleBias) * falloff;
            maxHorizon = max(maxHorizon, horizon);
        }
        occ += maxHorizon;
    }

#ifdef DIMENSION_NETHER
    float dimStrength = 0.96;
    float minAO = 0.18;
#elif defined(DIMENSION_END)
    float dimStrength = 0.90;
    float minAO = 0.22;
#else
    float dimStrength = 1.12;
    float minAO = 0.15;
#endif

    float rawAO = 1.0 - saturate((occ / float(DIRS)) * 1.40 * GTAO_STRENGTH * dimStrength);
    // Multi-bounce crevice lift + dimension-safe floor prevents crushed black corners
    float ao = mix(minAO, 1.0, rawAO / (rawAO + (1.0 - rawAO) * 0.55 + 1e-4));
    float distFade = 1.0 - smoothstep(34.0, 66.0, dist);
    return mix(1.0, ao, distFade);
}

void main() {
    float depth = texture(depthtex0, texcoord).r;

    // Always write 3D emitter flux & position into mipmapped colortex6/7 before any early return
    vec4 emitterFlux, emitterPos;
    extractColoredEmitter3D(texcoord, depth, emitterFlux, emitterPos);
    outEmitterFlux = emitterFlux;
    outEmitterPos  = emitterPos;

    if (depth >= 0.9999 || isHandDepth(depth)) {
        outAOContact = vec4(1.0, 1.0, 0.0, 1.0);
        return;
    }

    int matId = int(floor(texture(colortex2, texcoord).b * 255.0 + 0.5));
    // Plasma fire, soul fire, molten lava, lightning & hand never receive ambient occlusion or contact shadows
    if (matId == MAT_FIRE || matId == MAT_SOUL_FIRE || matId == MAT_LAVA || matId == MAT_LIGHTNING || matId == MAT_HAND) {
        outAOContact = vec4(1.0, 1.0, 0.0, 1.0);
        return;
    }

    vec2 jitterUV = rasterJitterUV(frameCounter, textureSize(depthtex0, 0));
    vec3 viewPos = screenToView(vec3(texcoord - jitterUV, depth), gbufferProjectionInverse);
    vec4 normEnc = texture(colortex1, texcoord);
    vec3 viewGeoN = decodeNormal(normEnc.zw);
    vec2 pixelCoord = gl_FragCoord.xy;
    float dither = matId == MAT_SNOW ? 0.5 : ignTemporal(pixelCoord, frameCounter);

    float ao = computeGTAO(texcoord, viewPos, viewGeoN, jitterUV, dither);
    // Keep grass & tree canopies lush and airy instead of over-occluded in tight foliage clusters
    if (matId == MAT_FOLIAGE || matId == MAT_LEAVES) {
        ao = mix(1.0, ao, 0.55);
    }

    float contact = 1.0;
#ifndef DIMENSION_NETHER
#ifdef DIMENSION_END
    vec3 endShadowVec = dot(shadowLightPosition, shadowLightPosition) > 0.01 ? shadowLightPosition : sunPosition;
    vec3 sunDir  = viewDirToWorld(safeNormalize(endShadowVec), gbufferModelViewInverse);
#else
    vec3 sunDir  = viewDirToWorld(safeNormalize(sunPosition), gbufferModelViewInverse);
#endif
    vec3 moonDir = viewDirToWorld(safeNormalize(moonPosition), gbufferModelViewInverse);
    AtmosphereParams atm = computeAtmosphereParams(sunDir, moonDir, rainStrength, thunderStrength);
    vec3 viewLightDir = worldDirToView(atm.lightDir, gbufferModelView);

    // Skip back-facing geometry (saves ~45% of contact shadow raymarches) + grazing normal-offset against acne
    float ndl = dot(viewGeoN, viewLightDir);
    if (ndl > 0.04 && matId != MAT_SNOW) {
        float dist = max(-viewPos.z, 0.25);
        float slopeOff = mix(1.5, 0.8, saturate(ndl));
        vec3 contactOrigin = viewPos + viewGeoN * clamp(dist * 0.012 * slopeOff, 0.028, 0.09);
        contact = computeContactShadow(depthtex0, contactOrigin, viewLightDir, gbufferProjection, gbufferProjectionInverse, jitterUV);
    }
#endif

    outAOContact = vec4(ao, contact, 0.0, 1.0);
}
