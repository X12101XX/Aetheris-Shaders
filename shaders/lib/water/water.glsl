// ==============================================================================
// Aetheris Shaders — Filtered Water Waves, Biome-Aware Beer-Lambert Optics & SSR
// ==============================================================================
#ifndef AETHERIS_WATER_GLSL
#define AETHERIS_WATER_GLSL

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"

#include "/lib/water/waves.glsl"

// Fade each band before its wavelength becomes smaller than the projected pixel.
vec3 computeWaterNormal(vec3 pos, vec3 geoNormal, float time, float rainStrength,
                        float viewDist, float biomeWaveScale, float footprint) {
#ifndef WATER_WAVES
    return geoNormal;
#else
    float fade = (1.0 - smoothstep(0.45, 2.0, footprint)) * swellWeight(viewDist);
    if (fade <= 0.0) return geoNormal;
    bool horizontal = abs(geoNormal.y) > 0.5;
    vec2 p = horizontal ? pos.xz : vec2(pos.x + pos.z, pos.y * 1.6 + time * 1.8);
    vec2 grad = waterSwell(p, time).yz;
    if (footprint < 0.85) {
        grad += 0.019 * (1.0 - smoothstep(0.18, 0.85, footprint))
              * waveBand(p, mat2(4,7,-7,4), time * vec2(0.44,0.32) + 17.5).yz;
    }
    if (footprint < 0.32) {
        grad += 0.008 * (1.0 - smoothstep(0.06, 0.32, footprint))
              * waveBand(p, mat2(17,-9,9,17), time * vec2(-0.61,0.57) + 83.1).yz;
    }
    if (rainStrength > 0.0 && footprint < 0.12) {
        vec2 g = p * 1.85;
        vec2 rnd = hash22(floor(g) + 13.7);
        vec2 delta = fract(g) - (0.32 + 0.36 * rnd);
        float r = length(delta);
        float age = fract(time * 1.35 + rnd.x * 4.1);
        float crest = r - age * 0.30;
        float envelope = smoothstep(0.0, 0.12, age) * (1.0 - age)
                       * (1.0 - smoothstep(0.23, 0.32, r));
        grad += delta * inversesqrt(dot(delta,delta) + 0.0001)
              * (0.12 * rainStrength * envelope * sin(crest * 55.0) * exp(-sq(crest * 18.0)))
              * (1.0 - smoothstep(0.025, 0.12, footprint));
    }
    grad *= WATER_WAVE_HEIGHT * biomeWaveScale * fade * (1.0 + rainStrength * 0.35);
    if (horizontal) return safeNormalize(vec3(-grad.x, sign(geoNormal.y), -grad.y));
    vec3 tangent = safeNormalize(cross(vec3(0,1,0), geoNormal));
    return safeNormalize(geoNormal - 0.65 * (tangent * grad.x + vec3(0,grad.y,0)));
#endif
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
// Fade high-frequency hits to the sky/ground environment before the
// projected geometry becomes subpixel. Keep SSR longer than the shadow trace.
float screenReflectionWeight(float dist) {
    return 1.0 - smoothstep(32.0, 88.0, dist);
}

vec4 traceSSR(
    sampler2D colorTex,
    sampler2D depthTex,
    sampler2D materialTex,
    vec3 viewPos,
    vec3 viewGeoN,
    vec3 viewReflectDir,
    mat4 proj,
    mat4 projInv,
    vec2 jitterUV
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

    vec3 rayPos = startView + viewReflectDir * (stepScale * 0.5);
    vec3 prevPos = startView;

    float confidence = 0.0;
    bool prevInFront = true;
    vec3 hitScreen = vec3(0.0);

    for (int i = 0; i < MAX_STEPS; i++) {
        if (rayPos.z >= -0.05) break;

        vec3 sc = viewToScreen(rayPos, proj);
        sc.xy += jitterUV;
        if (sc.x < 0.0 || sc.x >= 1.0 || sc.y < 0.0 || sc.y >= 1.0 || sc.z <= 0.0 || sc.z >= 1.0) {
            break;
        }

        // Both the deferred and depthtex1 paths sample opaque scene colour.
        // Translucent held items are still in a separate layer here.
        float sceneDepth = texture(depthTex, sc.xy).r;
        if (sceneDepth < 0.9998 && materialAt(materialTex, sc.xy) != MAT_HAND) {
            vec3 sceneView = screenToView(vec3(sc.xy - jitterUV, sceneDepth), projInv);
            float zDiff = sceneView.z - rayPos.z;

            // A long stride can cross a thin surface by several blocks. Reject
            // impossible jumps now, but apply thickness to the refined interval.
            float travelZ = max(prevPos.z - rayPos.z, 0.0);
            if (prevInFront && zDiff > 0.015 && zDiff < travelZ + 1.75) {
                float residual = zDiff;
                hitScreen = sc;
                vec3 lo = prevPos;
                vec3 hi = rayPos;
                for (int j = 0; j < REFINE_STEPS; j++) {
                    vec3 mid = 0.5 * (lo + hi);
                    if (mid.z >= -0.05) break;
                    vec3 msc = viewToScreen(mid, proj);
                    msc.xy += jitterUV;
                    if (msc.x < 0.0 || msc.x >= 1.0 || msc.y < 0.0 || msc.y >= 1.0) break;
                    float md = texture(depthTex, msc.xy).r;
                    if (md < 0.9998 && materialAt(materialTex, msc.xy) != MAT_HAND) {
                        vec3 mv = screenToView(vec3(msc.xy - jitterUV, md), projInv);
                        if (mv.z > mid.z) {
                            residual = mv.z - mid.z;
                            hi = mid;
                            hitScreen = msc;
                        } else {
                            lo = mid;
                        }
                    } else {
                        lo = mid;
                    }
                }
                float tolerance = clamp(abs(hi.z - lo.z) + 0.08, 0.12, 0.90);
                confidence = 1.0 - smoothstep(tolerance, tolerance * 2.0, residual);
                if (confidence > 0.0) break;
            }
            prevInFront = (zDiff <= 0.015);
        } else {
            prevInFront = true;
        }

        prevPos = rayPos;
        rayPos += viewReflectDir * stepScale;
        stepScale *= STEP_GROWTH;
    }

    if (confidence <= 0.0) return vec4(0.0);

    vec2 edge = smoothstep(vec2(0.0), vec2(0.12), hitScreen.xy)
              * (1.0 - smoothstep(vec2(0.88), vec2(1.0), hitScreen.xy));
    float fade = edge.x * edge.y * (1.0 - smoothstep(0.12, 0.52, viewReflectDir.z));

    // Bilinear reconstruction with per-tap material rejection. Excluded
    // weights go to the environment instead of leaking neighboring skin colors.
    ivec2 size = textureSize(materialTex, 0);
    vec2 p = hitScreen.xy * vec2(size) - 0.5;
    vec2 f = fract(p);
    vec4 sum = vec4(0.0);
    for (int y = 0; y < 2; ++y) {
        for (int x = 0; x < 2; ++x) {
            ivec2 pixel = clamp(ivec2(floor(p)) + ivec2(x,y), ivec2(0), size - 1);
            int material = int(texelFetch(materialTex, pixel, 0).b * 255.0 + 0.5);
            if (material == MAT_PLAYER || material == MAT_HAND) continue;
            float w = (x == 0 ? 1.0 - f.x : f.x) * (y == 0 ? 1.0 - f.y : f.y);
            sum += vec4(texelFetch(colorTex, pixel, 0).rgb, 1.0) * w;
        }
    }
    vec3 color = clamp(sum.rgb / max(sum.a, 1e-5), vec3(0.0), vec3(40.0));
    return vec4(color, saturate(fade * sum.a * confidence));
}

#endif
