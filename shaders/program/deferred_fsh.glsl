// ==============================================================================
// Aetheris Shaders — Deferred Pass 0 FSH: Ground-Truth AO (GTAO) & Contact Shadows
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/lighting/shadows.glsl"

uniform sampler2D depthtex0;
uniform sampler2D colortex1;
uniform sampler2D colortex2;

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
    float dimStrength = 0.72;
    float minAO = 0.36;
#elif defined(DIMENSION_END)
    float dimStrength = 0.82;
    float minAO = 0.32;
#else
    float dimStrength = 1.0;
    float minAO = 0.24;
#endif

    float rawAO = 1.0 - saturate((occ / float(DIRS)) * 1.40 * GTAO_STRENGTH * dimStrength);
    // Multi-bounce crevice lift + dimension-safe floor prevents crushed black corners
    float ao = mix(minAO, 1.0, rawAO / (rawAO + (1.0 - rawAO) * 0.55 + 1e-4));
    float distFade = 1.0 - smoothstep(34.0, 66.0, dist);
    return mix(1.0, ao, distFade);
}

void main() {
    float depth = texture(depthtex0, texcoord).r;
    if (depth >= 0.9999 || isHandDepth(depth)) {
        outAOContact = vec4(1.0, 1.0, 0.0, 1.0);
        return;
    }

    int matId = int(floor(texture(colortex2, texcoord).b * 255.0 + 0.5));
    // Plasma fire, soul fire, lightning & hand never receive ambient occlusion or contact shadows
    if (matId == MAT_FIRE || matId == MAT_SOUL_FIRE || matId == MAT_LIGHTNING || matId == MAT_HAND) {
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
        contact = computeContactShadow(depthtex0, contactOrigin, viewLightDir, gbufferProjection, gbufferProjectionInverse, jitterUV, dither);
    }
#endif

    outAOContact = vec4(ao, contact, 0.0, 1.0);
}
