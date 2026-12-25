// ==============================================================================
// Aetheris Shaders — Final Post-Processing Pass FSH
// Distance-Aware AMD CAS Sharpening + Multi-Scale HDR Bloom
// + Jitter-Compensated 25-Tap Smooth Solar Lens Flare + AgX/ACES Tone Mapping
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/post/tonemap.glsl"

uniform sampler2D colortex0; // TAA-resolved HDR scene
uniform sampler2D colortex6; // Multi-scale silky HDR bloom
uniform sampler2D depthtex0;

uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferModelViewInverse;
uniform vec3 sunPosition;
uniform vec3 moonPosition;
uniform float rainStrength;
uniform float thunderStrength;
uniform float viewWidth;
uniform float viewHeight;
uniform int frameCounter;
uniform int isEyeInWater;

in vec2 texcoord;

layout(location = 0) out vec4 fragColor;

vec3 sanitizeFinalHDR(vec3 c) {
    return (any(isnan(c)) || any(isinf(c))) ? vec3(0.0) : max(c, vec3(0.0));
}

// ------------------------------------------------------------------------------
// AMD FidelityFX Contrast Adaptive Sharpening (CAS) in perceptual HDR space
// ------------------------------------------------------------------------------
vec3 applyCAS(sampler2D tex, vec2 uv, vec2 texel, float sharpness) {
    vec3 c = sanitizeFinalHDR(texture(tex, uv).rgb);
    if (sharpness <= 0.001) return c;

    vec2 uvMin = texel * 0.5;
    vec2 uvMax = vec2(1.0) - uvMin;
    vec3 n = sanitizeFinalHDR(texture(tex, clamp(uv + vec2(0.0,  texel.y), uvMin, uvMax)).rgb);
    vec3 s = sanitizeFinalHDR(texture(tex, clamp(uv + vec2(0.0, -texel.y), uvMin, uvMax)).rgb);
    vec3 e = sanitizeFinalHDR(texture(tex, clamp(uv + vec2( texel.x, 0.0), uvMin, uvMax)).rgb);
    vec3 w = sanitizeFinalHDR(texture(tex, clamp(uv + vec2(-texel.x, 0.0), uvMin, uvMax)).rgb);

    vec3 cc = c / (1.0 + c);
    vec3 nc = n / (1.0 + n);
    vec3 sc = s / (1.0 + s);
    vec3 ec = e / (1.0 + e);
    vec3 wc = w / (1.0 + w);

    vec3 minRGB = min(cc, min(min(nc, sc), min(ec, wc)));
    vec3 maxRGB = max(cc, max(max(nc, sc), max(ec, wc)));

    float lC = luminance(cc);
    float lN = luminance(nc);
    float lS = luminance(sc);
    float lE = luminance(ec);
    float lW = luminance(wc);
    float minL = min(lC, min(min(lN, lS), min(lE, lW)));
    float maxL = max(lC, max(max(lN, lS), max(lE, lW)));

    float amp = clamp(min(minL, 1.0 - maxL) / max(maxL, 1e-4), 0.0, 1.0);
    amp = sqrt(amp);
    float contrastGuard = 1.0 - smoothstep(0.42, 0.82, maxL - minL);

    float peak = -1.0 / mix(8.0, 5.0, saturate(sharpness));
    float weight = amp * peak * contrastGuard;
    vec3 sharpC = (cc + (nc + sc + ec + wc) * weight) / (1.0 + 4.0 * weight);
    sharpC = clamp(sharpC, minRGB, min(maxRGB, vec3(0.996)));

    vec3 sharpHDR = sharpC / max(1.0 - sharpC, vec3(0.004));
    return mix(c, sharpHDR, contrastGuard);
}

// ------------------------------------------------------------------------------
// Flicker-Free Cinematic Solar Halo & Anamorphic Lens Flare (Overworld Only)
// Uses 25-tap Gaussian Vogel disk + TAA sub-pixel jitter compensation on depthtex0
// so grazing block edges and tree canopies glide smoothly without any strobing!
// ------------------------------------------------------------------------------
vec3 computeLensFlare(vec2 uv, vec2 res, AtmosphereParams atm) {
#ifdef LENS_FLARE
#ifdef DIMENSION_NETHER
    return vec3(0.0);
#elif defined(DIMENSION_END)
    return vec3(0.0);
#else
    if (atm.sunVisibility <= 0.02 || rainStrength > 0.75 || isEyeInWater >= 2) return vec3(0.0);
    if (sunPosition.z > -0.01) return vec3(0.0);

    vec3 sunScreen = viewToScreen(sunPosition, gbufferProjection);
    vec2 sunUV = sunScreen.xy;
    if (sunUV.x < -0.25 || sunUV.x > 1.25 || sunUV.y < -0.25 || sunUV.y > 1.25) {
        return vec3(0.0);
    }

    vec2 texel = 1.0 / res;
    float resScale = res.y / 1080.0;

    // Compensate for TAA sub-pixel jitter baked into depthtex0 so taps stay locked to exact world edges!
    vec2 depthSunUV = sunUV;
#ifdef TAA_ENABLED
    depthSunUV += halton23(frameCounter) * texel;
#endif

    // 25-tap static Gaussian-weighted Vogel disk across the true solar angular radius (~22px @ 1080p)
    // Eliminates the binary 5-tap edge flickering when the sun peeks behind leaves or blocks.
    const int OCC_TAPS = 25;
    float diskRadiusPx = 22.0 * resScale;
    float visSum = 0.0;
    float weightSum = 0.0;
    for (int i = 0; i < OCC_TAPS; i++) {
        vec2 off = vogelDiskSample(i, OCC_TAPS, 0.35);
        float r2 = dot(off, off);
        float w = exp(-r2 * 2.1);
        vec2 cuv = depthSunUV + off * diskRadiusPx * texel;
        if (cuv.x > 0.002 && cuv.x < 0.998 && cuv.y > 0.002 && cuv.y < 0.998) {
            float d = texture(depthtex0, cuv).r;
            // Smooth depth transition avoids hard cliff right at far plane
            float skyOpen = smoothstep(0.9990, 0.9998, d);
            visSum += skyOpen * w;
            weightSum += w;
        }
    }
    if (weightSum <= 0.001) return vec3(0.0);
    float rawVis = visSum / weightSum;
    // Soft S-curve rolloff so partial grazing behind foliage glides like silk
    float vis = safePow(smoothstep(0.06, 0.94, rawVis), 1.35);
    if (vis <= 0.005) return vec3(0.0);

    float aspect = res.x / res.y;
    vec2 d = (uv - sunUV) * vec2(aspect, 1.0);
    float dist = length(d);

    float streak = exp(-abs(d.y) * 38.0) * exp(-abs(d.x) * 3.8) * 0.21;
    float halo   = exp(-dist * 4.6) * 0.13;

    vec2 axis = vec2(0.5) - sunUV;
    vec2 g1Pos = sunUV + axis * 1.45;
    vec2 g2Pos = sunUV + axis * 2.15;
    float g1 = exp(-sq(length((uv - g1Pos) * vec2(aspect, 1.0)) * 9.5)) * 0.052;
    float g2 = exp(-sq(length((uv - g2Pos) * vec2(aspect, 1.0)) * 16.0)) * 0.042;

    vec3 warmCol = mix(vec3(1.0, 0.90, 0.72), vec3(1.0, 0.54, 0.24), atm.sunsetFactor);
    vec3 flare = warmCol * (streak + halo)
               + vec3(0.75, 0.92, 1.0) * g1
               + vec3(1.0, 0.65, 0.42) * g2;

    float waterAtten = (isEyeInWater == 1) ? 0.25 : 1.0;
    float edgeFade = smoothstep(1.25, 0.75, max(abs(sunUV.x - 0.5) * 2.0, abs(sunUV.y - 0.5) * 2.0));
    return flare * vis * atm.sunVisibility * (1.0 - rainStrength * 0.9) * waterAtten * edgeFade;
#endif
#else
    return vec3(0.0);
#endif
}

void main() {
    vec2 res = vec2(max(viewWidth, 1.0), max(viewHeight, 1.0));
    vec2 texel = 1.0 / res;
    float centerDepth = texture(depthtex0, texcoord).r;
    bool isHand = isHandDepth(centerDepth);
    bool isSky  = centerDepth >= 0.9999;

    // Attenuate CAS sharpening gently on distant terrain (when viewing ground from high in the sky)
    // so close/mid textures stay razor-crisp while far landscapes never shimmer!
    float effSharpness = CAS_SHARPENING;
    if (!isHand && !isSky) {
        vec3 vp = screenToView(vec3(texcoord, centerDepth), gbufferProjectionInverse);
        float linDist = length(vp);
        effSharpness *= mix(1.0, 0.18, smoothstep(42.0, 140.0, linDist));
    } else if (isSky) {
        effSharpness *= 0.25;
    }

    // 1. Fetch HDR Scene with Distance-Aware Contrast Adaptive Sharpening
    vec3 hdrColor = applyCAS(colortex0, texcoord, texel, effSharpness);

#ifdef CINEMATIC_HALATION
    if (!isHand) {
        vec2 caVec = texcoord * 2.0 - 1.0;
        float caR2 = dot(caVec, caVec);
        float caAmt = smoothstep(0.50, 1.90, caR2) * 0.45;
        if (caAmt > 0.01) {
            vec2 caShift = safeNormalize(vec3(caVec, 0.0)).xy * caAmt * texel;
            vec2 uvMin = texel * 0.5;
            vec2 uvMax = vec2(1.0) - uvMin;
            vec2 rUV = clamp(texcoord + caShift, uvMin, uvMax);
            vec2 bUV = clamp(texcoord - caShift, uvMin, uvMax);
            if (!isHandDepth(texture(depthtex0, rUV).r)) {
                float rShift = sanitizeFinalHDR(texture(colortex0, rUV).rgb).r;
                hdrColor.r = mix(hdrColor.r, min(rShift, hdrColor.r * 1.35 + 0.08), 0.72);
            }
            if (!isHandDepth(texture(depthtex0, bUV).r)) {
                float bShift = sanitizeFinalHDR(texture(colortex0, bUV).rgb).b;
                hdrColor.b = mix(hdrColor.b, min(bShift, hdrColor.b * 1.35 + 0.08), 0.72);
            }
        }
    }
#endif

    if (any(isnan(hdrColor)) || any(isinf(hdrColor))) {
        hdrColor = vec3(0.0);
    }

    // 2. Add Lush 3-Scale Cinema HDR Bloom, Film Halation & Anamorphic Shimmer
#ifdef BLOOM_ENABLED
    vec3 bloom = max(texture(colortex6, texcoord).rgb, vec3(0.0));
    if (!any(isnan(bloom)) && !any(isinf(bloom))) {
        float handBloomMask = isHand ? mix(0.08, 0.48, smoothstep(0.8, 3.0, maxOf(hdrColor))) : 1.0;
        hdrColor += bloom * (0.16 * BLOOM_STRENGTH * handBloomMask);
    }
#endif

    // 3. Add Flicker-Free Cinematic Solar Halo & Lens Flare (Overworld only)
#ifdef LENS_FLARE
#ifndef DIMENSION_NETHER
#ifndef DIMENSION_END
    vec3 sunDir  = viewDirToWorld(safeNormalize(sunPosition), gbufferModelViewInverse);
    vec3 moonDir = viewDirToWorld(safeNormalize(moonPosition), gbufferModelViewInverse);
    AtmosphereParams atm = computeAtmosphereParams(sunDir, moonDir, rainStrength, thunderStrength);
    hdrColor += computeLensFlare(texcoord, res, atm);
#endif
#endif
#endif

    // 4. Dimension-Aware Exposure Balance + Filmic Tone Mapping
    float dimExposure = 1.0;
#ifdef DIMENSION_NETHER
    dimExposure = 1.08;
#elif defined(DIMENSION_END)
    dimExposure = 1.06;
#endif
    vec3 color = applyToneMap(hdrColor * dimExposure);

    // 5. Natural Vibrance & Color Polish
    color = applyVibrance(color, VIBRANCE);

    // 6. Subtle Filmic Vignette
    if (VIGNETTE_STRENGTH > 0.001) {
        vec2 centered = texcoord * 2.0 - 1.0;
        float vig = 1.0 - dot(centered, centered) * (0.28 * VIGNETTE_STRENGTH);
        color *= saturate(vig);
    }

    // 7. Linear -> sRGB + Triangular-PDF Dithering (zero banding!)
    vec3 srgb = linearToSrgb(color);
    srgb = applyDither(srgb, gl_FragCoord.xy, frameCounter);

    fragColor = vec4(srgb, 1.0);
}
