// ==============================================================================
// Aetheris Shaders — Gerstner Water Waves, Biome-Aware Beer-Lambert Optics & SSR
// ==============================================================================
#ifndef AETHERIS_WATER_GLSL
#define AETHERIS_WATER_GLSL

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"

// Multi-octave directional Gerstner-like wave height field + distance-damped capillary & rain ripples
float evaluateWaterHeight(vec2 pos, float time, float rainStrength, float detailFade) {
    float h = 0.0;
    float t = time * 1.15;

    // 5 directional harmonics with irrational direction ratios (zero tiling artifacts!)
    float p1 = dot(pos, vec2( 0.72,  0.48)) * 0.65 + t * 1.35;
    float p2 = dot(pos, vec2(-0.54,  0.81)) * 0.95 - t * 1.55;
    float p3 = dot(pos, vec2( 0.88, -0.36)) * 1.45 + t * 1.90;

    h += safePow(saturate(sin(p1) * 0.5 + 0.5), 1.45) * 0.34;
    h += safePow(saturate(sin(p2) * 0.5 + 0.5), 1.40) * 0.24;
    h += sin(p3 + sin(p1) * 0.4) * 0.12;

    if (detailFade > 0.01) {
        float p4 = dot(pos, vec2(-0.31, -0.92)) * 2.35 + t * 2.40;
        float p5 = dot(pos, vec2( 0.42,  0.89)) * 3.80 - t * 3.10;
        h += (sin(p4) * 0.065 + sin(p5) * 0.032) * detailFade;

        float cap = valueNoise2D(pos * 2.8 + vec2(t * 0.65, -t * 0.48))
                  + valueNoise2D(pos * 5.6 - vec2(t * 0.92,  t * 0.71)) * 0.5;
        h += cap * 0.065 * detailFade;

        if (rainStrength > 0.04) {
            vec2 g = pos * 1.85;
            vec2 cell = floor(g);
            vec2 local = fract(g);
            vec2 rnd = hash22(cell + 13.7);
            float rt = fract(time * 0.95 + rnd.x * 4.1);
            float d = length(local - (0.2 + 0.6 * rnd));
            float ring = sin((d - rt * 0.65) * 36.0) * exp(-abs(d - rt * 0.65) * 14.0) * (1.0 - rt);
            h += ring * 0.14 * rainStrength * detailFade;
        }
    }

    return h;
}

float evaluateWaterHeight(vec2 pos, float time, float rainStrength) {
    return evaluateWaterHeight(pos, time, rainStrength, 1.0);
}

// Compute crisp analytic finite-difference wave normal with strong high-altitude anti-aliasing
vec3 computeWaterNormal(vec3 worldPos, vec3 geoNormal, float time, float rainStrength, float viewDist, float biomeWaveScale) {
#ifndef WATER_WAVES
    return geoNormal;
#endif
    // Smoothly damp far ocean normals down to ~0.07 so flying high in the sky never shimmers!
    float distFade   = mix(1.0, 0.07, smoothstep(18.0, 145.0, viewDist));
    float detailFade = 1.0 - smoothstep(14.0, 56.0, viewDist);
    float eps = mix(0.065, 0.34, smoothstep(8.0, 110.0, viewDist));

    vec2 samplePos = abs(geoNormal.y) > 0.5
        ? worldPos.xz
        : vec2(worldPos.x + worldPos.z, worldPos.y * 1.6 + time * 1.8);

    float h0 = evaluateWaterHeight(samplePos, time, rainStrength, detailFade);
    float hx = evaluateWaterHeight(samplePos + vec2(eps, 0.0), time, rainStrength, detailFade);
    float hz = evaluateWaterHeight(samplePos + vec2(0.0, eps), time, rainStrength, detailFade);

    float strength = 0.23 * WATER_WAVE_HEIGHT * biomeWaveScale * distFade * (1.0 + rainStrength * 0.35);
    vec2 grad = vec2(hx - h0, hz - h0) / eps * strength;

    if (abs(geoNormal.y) > 0.5) {
        float ySign = geoNormal.y >= 0.0 ? 1.0 : -1.0;
        return safeNormalize(vec3(-grad.x, ySign, -grad.y));
    } else {
        vec3 tangent = safeNormalize(cross(vec3(0.0, 1.0, 0.0), geoNormal));
        vec3 bitangent = vec3(0.0, 1.0, 0.0);
        return safeNormalize(geoNormal - tangent * grad.x * 0.65 - bitangent * grad.y * 0.65);
    }
}

vec3 computeWaterNormal(vec3 worldPos, vec3 geoNormal, float time, float rainStrength, float viewDist) {
    return computeWaterNormal(worldPos, geoNormal, time, rainStrength, viewDist, 1.0);
}

// Base Curated Beer-Lambert Water Absorption & In-Scatter Palette
void getWaterOpticalProps(out vec3 absorption, out vec3 scatterColor) {
#if WATER_STYLE == 0
    // Tropical Crystal: clear turquoise shallows fading into rich sapphire oceans
    absorption   = vec3(0.44, 0.125, 0.068);
    scatterColor = vec3(0.024, 0.25, 0.32);
#elif WATER_STYLE == 1
    // Deep Realistic: coastal emerald-teal into dark Atlantic navy
    absorption   = vec3(0.54, 0.21, 0.13);
    scatterColor = vec3(0.015, 0.11, 0.16);
#else
    // Vibrant Fantasy: luminous crystalline aquamarine & cerulean
    absorption   = vec3(0.38, 0.088, 0.044);
    scatterColor = vec3(0.032, 0.32, 0.42);
#endif
}

// Smooth Biome-Specific Water Optics derived natively from Minecraft's vertex biome water colormap!
// Zero chunk seams (inherits Minecraft's smooth 5x5 biome blend across MC 1.20.1 - 26.4.1+):
//   - Warm Ocean (#43D5EE): ultra-clear turquoise crystal shallows & bright emerald crest SSS
//   - Lukewarm Ocean (#45ADF2): vivid sunlit Caribbean azure-cyan
//   - Swamp / Mangrove (#617B64 / #3A7A6A): murky organic mossy olive-jade with calmer ripples
//   - Cold / Frozen Ocean (#3D57D6 / #3938C9): deep dark arctic sapphire-indigo with crisp ocean swell
//   - Temperate River / Ocean (#3F76E4): balanced crystal cerulean-teal
void getBiomeWaterOpticalProps(
    vec3 biomeSrgb,
    out vec3 absorption,
    out vec3 scatterColor,
    out vec3 crestTint,
    out float foamScale
) {
    getWaterOpticalProps(absorption, scatterColor);
    crestTint = vec3(0.04, 0.48, 0.46);
    foamScale = 1.0;

#ifdef BIOME_WATER
    // Classify biome water continuously from sRGB tint channels
    float swampW  = smoothstep(-0.04, 0.14, biomeSrgb.g - biomeSrgb.b) * smoothstep(0.58, 0.30, biomeSrgb.b);
    float warmW   = smoothstep(0.56, 0.82, biomeSrgb.g) * smoothstep(0.74, 0.92, biomeSrgb.b) * (1.0 - swampW);
    float lukeW   = smoothstep(0.49, 0.68, biomeSrgb.g) * smoothstep(0.84, 0.95, biomeSrgb.b) * (1.0 - warmW) * (1.0 - swampW);
    float coldW   = smoothstep(0.42, 0.22, biomeSrgb.g) * smoothstep(0.68, 0.86, biomeSrgb.b) * (1.0 - swampW);

    // 1. Warm / Tropical Ocean: ultra-transparent turquoise jewel water
    absorption   = mix(absorption,   absorption * vec3(0.82, 0.68, 0.72), warmW);
    scatterColor = mix(scatterColor, vec3(0.028, 0.36, 0.40),             warmW * 0.78);
    crestTint    = mix(crestTint,    vec3(0.06, 0.66, 0.58),              warmW * 0.85);

    // 2. Lukewarm Ocean: bright sunlit sky-cerulean
    absorption   = mix(absorption,   absorption * vec3(0.92, 0.84, 0.82), lukeW * 0.65);
    scatterColor = mix(scatterColor, vec3(0.022, 0.28, 0.38),             lukeW * 0.55);

    // 3. Cold / Frozen Ocean: deep moody arctic navy & glacial indigo
    absorption   = mix(absorption,   absorption * vec3(1.18, 1.28, 0.96), coldW);
    scatterColor = mix(scatterColor, vec3(0.012, 0.085, 0.21),            coldW * 0.82);
    crestTint    = mix(crestTint,    vec3(0.05, 0.24, 0.52),              coldW * 0.80);

    // 4. Swamp / Mangrove Swamp: rich organic turbid olive-jade (murkier, calmer!)
    float mangroveTilt = smoothstep(0.34, 0.20, biomeSrgb.r);
    vec3 swampAbs = mix(vec3(0.72, 0.44, 0.88), vec3(0.76, 0.36, 0.56), mangroveTilt);
    vec3 swampScat = mix(vec3(0.075, 0.125, 0.052), vec3(0.032, 0.135, 0.095), mangroveTilt);
    absorption   = mix(absorption,   swampAbs,                            swampW * 0.88);
    scatterColor = mix(scatterColor, swampScat,                           swampW * 0.88);
    crestTint    = mix(crestTint,    vec3(0.14, 0.28, 0.12),              swampW * 0.85);
    foamScale    = mix(1.0, 0.35, swampW);

    // Preserve any custom/modded/Cherry/Pale biome water hue smoothly
    vec3 biomeLin = srgbToLinear(clamp(biomeSrgb, vec3(0.05), vec3(1.0)));
    vec3 biomeNorm = biomeLin / max(luminance(biomeLin), 0.10);
    scatterColor *= mix(vec3(1.0), clamp(biomeNorm, vec3(0.55), vec3(1.45)), 0.26);
#endif
}

// ------------------------------------------------------------------------------
// High-Precision Screen-Space Reflections (SSR) with Crossing Guard & Binary Search
// Used as a fast-path acceleration layer ahead of World-Space Ray Tracing!
// ------------------------------------------------------------------------------
vec4 traceSSR(
    sampler2D colorTex,
    sampler2D depthTex,
    vec3 viewPos,
    vec3 viewGeoN,
    vec3 viewReflectDir,
    mat4 proj,
    mat4 projInv,
    float dither
) {
#ifndef SSR_REFLECTIONS
    return vec4(0.0);
#endif
    // Reject rays pointing sharply behind camera (World-Space RT handles those!)
    if (viewReflectDir.z > 0.52) return vec4(0.0);

#if SSR_QUALITY == 1
    const int MAX_STEPS = 20;
    const int REFINE_STEPS = 3;
    const float STEP_GROWTH = 1.18;
#elif SSR_QUALITY == 2
    const int MAX_STEPS = 34;
    const int REFINE_STEPS = 4;
    const float STEP_GROWTH = 1.14;
#else
    const int MAX_STEPS = 48;
    const int REFINE_STEPS = 5;
    const float STEP_GROWTH = 1.12;
#endif

    // Offset along geometric normal + reflection direction so vertical walls never self-hit!
    vec3 startView = viewPos + viewGeoN * 0.055 + viewReflectDir * 0.055;
    float stepScale = max(length(viewPos) * 0.022, 0.14);

    vec3 rayPos = startView + viewReflectDir * (stepScale * dither);
    vec3 prevPos = startView;

    bool hit = false;
    bool prevInFront = true;
    vec3 hitScreen = vec3(0.0);

    for (int i = 0; i < MAX_STEPS; i++) {
        if (rayPos.z >= -0.05) break;

        vec3 sc = viewToScreen(rayPos, proj);
        if (sc.x < 0.0 || sc.x > 1.0 || sc.y < 0.0 || sc.y > 1.0 || sc.z <= 0.0 || sc.z >= 1.0) {
            break;
        }

        float sceneDepth = texture(depthTex, sc.xy).r;
        // Strictly skip sky & first-person hand (HAND_DEPTH_THRESHOLD = 0.565)
        if (sceneDepth < 0.9998 && !isHandDepth(sceneDepth)) {
            vec3 sceneView = screenToView(vec3(sc.xy, sceneDepth), projInv);
            float zDiff = sceneView.z - rayPos.z;

            // Tighter thickness + strict crossing check eliminates wrong-angle foreground/wall grabs!
            float maxThickness = clamp(stepScale * 1.55, 0.26, 1.75);
            if (prevInFront && zDiff > 0.015 && zDiff < maxThickness) {
                hitScreen = sc;
                vec3 lo = prevPos;
                vec3 hi = rayPos;
                for (int j = 0; j < REFINE_STEPS; j++) {
                    vec3 mid = 0.5 * (lo + hi);
                    if (mid.z >= -0.05) break;
                    vec3 msc = viewToScreen(mid, proj);
                    if (msc.x < 0.0 || msc.x > 1.0 || msc.y < 0.0 || msc.y > 1.0) break;
                    float md = texture(depthTex, msc.xy).r;
                    if (md < 0.9998 && !isHandDepth(md)) {
                        vec3 mv = screenToView(vec3(msc.xy, md), projInv);
                        if (mv.z > mid.z) {
                            hi = mid;
                            hitScreen = msc;
                        } else {
                            lo = mid;
                        }
                    } else {
                        lo = mid;
                    }
                }
                hit = true;
                break;
            }
            prevInFront = (zDiff <= 0.015);
        } else {
            prevInFront = true;
        }

        prevPos = rayPos;
        rayPos += viewReflectDir * stepScale;
        stepScale *= STEP_GROWTH;
    }

    if (!hit) return vec4(0.0);

    vec2 edge = smoothstep(vec2(0.0), vec2(0.12), hitScreen.xy)
              * smoothstep(vec2(1.0), vec2(0.88), hitScreen.xy);
    float fade = edge.x * edge.y * smoothstep(0.52, 0.12, viewReflectDir.z);

    vec3 reflColor = texture(colorTex, hitScreen.xy).rgb;
    reflColor = clamp(reflColor, vec3(0.0), vec3(40.0));
    return vec4(reflColor, saturate(fade));
}

// Backward-compatible 7-argument overload
vec4 traceSSR(
    sampler2D colorTex,
    sampler2D depthTex,
    vec3 viewPos,
    vec3 viewReflectDir,
    mat4 proj,
    mat4 projInv,
    float dither
) {
    return traceSSR(colorTex, depthTex, viewPos, safeNormalize(-viewPos), viewReflectDir, proj, projInv, dither);
}

#endif
