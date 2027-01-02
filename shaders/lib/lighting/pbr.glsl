// ==============================================================================
// Aetheris Shaders — Physically-Based Rendering (GGX BRDF, SSS, LabPBR & Auto-PBR)
// ==============================================================================
#ifndef AETHERIS_PBR_GLSL
#define AETHERIS_PBR_GLSL

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

struct MaterialPBR {
    vec3  albedo;      // Linear RGB
    float smoothness;  // Perceptual smoothness [0, 1]
    float roughness;   // GGX alpha = clamp((1 - smoothness)^2, 0.02, 1.0)
    float f0;          // Dielectric F0 or >= 230/255 for LabPBR metal
    float metallic;    // [0, 1]
    float sss;         // Subsurface scattering strength [0, 1]
    float porosity;    // Wet darkening porosity [0, 1]
    bool  authored;    // Material has a LabPBR specular map
    float emission;    // Emissive radiance factor [0, 1+]
};

// LabPBR 1.3 hardcoded metal F0 table (indices 230..237) and albedo-tinted metals (238..255)
vec3 getMetalF0(float f0Enc, vec3 albedo) {
    int code = int(floor(f0Enc * 255.0 + 0.5));
    if (code == 230) return vec3(0.56, 0.57, 0.58); // Iron
    if (code == 231) return vec3(1.00, 0.78, 0.34); // Gold
    if (code == 232) return vec3(0.91, 0.92, 0.92); // Aluminum
    if (code == 233) return vec3(0.55, 0.56, 0.55); // Chrome
    if (code == 234) return vec3(0.95, 0.64, 0.54); // Copper
    if (code == 235) return vec3(0.63, 0.62, 0.64); // Lead
    if (code == 236) return vec3(0.77, 0.78, 0.78); // Platinum
    if (code == 237) return vec3(0.97, 0.96, 0.91); // Silver
    return max(albedo, vec3(0.04));
}

// Compute effective RGB F0 from decoded PBR material
vec3 computeF0(MaterialPBR mat) {
    if (mat.f0 >= (229.5 / 255.0)) {
        return getMetalF0(mat.f0, mat.albedo);
    }
    if (mat.authored) return vec3(mat.f0);
    return mix(vec3(max(mat.f0, 0.02)), mat.albedo, mat.metallic);
}

// Decode packed colortex3 (LabPBR-compatible layout) into MaterialPBR
MaterialPBR unpackMaterial(vec3 albedoLinear, vec4 pbrData, int matId) {
    MaterialPBR m;
    m.authored = pbrData.b < 0.0;
    if (m.authored) pbrData.b = -pbrData.b - 1.0;
    m.albedo     = albedoLinear;
    m.smoothness = saturate(pbrData.r);
    m.roughness  = clamp(sq(1.0 - m.smoothness), 0.025, 1.0);
    m.f0         = saturate(pbrData.g);
    m.metallic   = m.f0 >= (229.5 / 255.0) ? 1.0 : 0.0;
    m.porosity   = pbrData.b < (64.5 / 255.0) ? (pbrData.b * (255.0 / 64.0)) : 0.0;
    m.sss        = pbrData.b >= (64.5 / 255.0) ? ((pbrData.b - 64.0 / 255.0) * (255.0 / 191.0)) : 0.0;
    m.emission   = max(pbrData.a, 0.0);

    if (m.authored) {
        m.sss = saturate((pbrData.b * 255.0 - 65.0) / 190.0);
        return m;
    }

    // Ensure key material IDs always carry guaranteed SSS even without LabPBR
    if (matId == MAT_LEAVES)  m.sss = max(m.sss, 0.82);
    if (matId == MAT_FOLIAGE) m.sss = max(m.sss, 0.68);
    if (matId == MAT_SNOW)    m.sss = max(m.sss, 0.45);
    if (matId == MAT_ICE)     m.sss = max(m.sss, 0.58);
    if (matId == MAT_SLIME)   m.sss = max(m.sss, 0.65);

    return m;
}

// ------------------------------------------------------------------------------
// Procedural Auto-PBR (for Vanilla textures without a LabPBR resource pack)
// ------------------------------------------------------------------------------
vec4 generateAutoPBR(vec3 albedoSrgb, int matId) {
    float lum = luminance(albedoSrgb);
    float maxC = maxOf(albedoSrgb);
    float minC = minOf(albedoSrgb);
    float chroma = maxC - minC;
    float sat = chroma / max(maxC, 1e-4);

    float smoothness = 0.08 + lum * 0.14;
    float f0         = 0.04;
    float poroSSS    = 0.18; // Moderate porosity (< 64/255 = 0.25)
    float emission   = 0.0;

#ifdef AUTO_PBR
    if (matId == MAT_METAL) {
        smoothness = clamp(0.62 + lum * 0.28, 0.55, 0.92);
        f0 = 0.94; // Albedo-tinted metal in LabPBR range
        poroSSS = 0.0;
    } else if (matId == MAT_POLISHED) {
        // Dark volcanic glass (obsidian, polished blackstone, smooth basalt):
        // Refined sleek obsidian gloss so it reflects surroundings naturally via hybrid RT+SSR
        // without looking like a fake bright blue mirror; in The End, sharpen obsidian glass polish
        // so pillars reflect the deep-space cosmos and show crisp orbital grazing contours.
        float obsidianGlass = smoothstep(0.24, 0.07, lum);
#ifdef DIMENSION_END
        smoothness = clamp(mix(0.56 + lum * 0.22, 0.72 + lum * 0.28, obsidianGlass), 0.54, 0.82);
        f0 = mix(0.058, 0.072, obsidianGlass);
#else
        smoothness = clamp(mix(0.56 + lum * 0.24, 0.64 + lum * 0.34, obsidianGlass), 0.54, 0.78);
        f0 = mix(0.058, 0.055, obsidianGlass);
#endif
        poroSSS = 0.03;
    } else if (matId == MAT_ICE) {
        smoothness = 0.86;
        f0 = 0.04;
        poroSSS = 0.65;
    } else if (matId == MAT_GLASS) {
        smoothness = 0.95;
        f0 = 0.06;
        poroSSS = 0.0;
    } else if (matId == MAT_SNOW) {
        smoothness = 0.24 + lum * 0.16;
        f0 = 0.03;
        poroSSS = 0.55;
    } else if (matId == MAT_LEAVES) {
        smoothness = 0.22;
        f0 = 0.03;
        poroSSS = 0.85;
    } else if (matId == MAT_FOLIAGE) {
        smoothness = 0.18;
        f0 = 0.03;
        poroSSS = 0.72;
    } else if (matId == MAT_SLIME) {
        smoothness = 0.82;
        f0 = 0.05;
        poroSSS = 0.70;
    } else if (matId == MAT_ORE) {
        // Detect bright or vivid mineral flecks without triggering on dark red Netherrack host rock
        float colorFleck  = smoothstep(0.24, 0.50, chroma) * smoothstep(0.46, 0.68, maxC);
        float brightFleck = smoothstep(0.60, 0.82, lum);
        float fleck = saturate(max(colorFleck, brightFleck * 0.90));
        smoothness = mix(0.15, 0.85, fleck);
        f0 = mix(0.04, 0.94, fleck);
#ifdef GLOWING_ORES
        emission = fleck * 0.45;
#endif
    }
#endif

    // Dedicated Blackbody Plasma Fire & Soul Fire always emit at full intensity
    if (matId == MAT_FIRE || matId == MAT_SOUL_FIRE) {
        return vec4(0.10, 0.02, 0.0, 1.0);
    }

    // Smart selective emissives: preserve a thermal/luminance emission gradient
    // from saturated rims to bright hot cores while frames & wood stay non-emissive
    if (matId == MAT_EMISSIVE_WARM) {
        float warmEnergy = max(lum, albedoSrgb.r * 0.90 + albedoSrgb.g * 0.10);
        float warmDiff   = albedoSrgb.r - albedoSrgb.b;
        float hotWarm    = smoothstep(0.50, 0.76, warmEnergy) * smoothstep(0.36, 0.64, warmDiff);
        float yellowHot  = smoothstep(0.42, 0.88, lum);
        float whiteHot   = smoothstep(0.78, 0.98, lum);
        emission = saturate(max(hotWarm * mix(0.44, 0.80, yellowHot), whiteHot * 0.96) + hotWarm * whiteHot * 0.10);
        // Keep neutral gray iron lantern frames metallic while wood sticks & magma rock stay matte
        float ironFrame = (1.0 - emission) * smoothstep(0.22, 0.06, sat) * smoothstep(0.12, 0.38, lum);
        smoothness = mix(0.20, 0.64, ironFrame);
        f0 = mix(0.04, 0.84, ironFrame);
    } else if (matId == MAT_EMISSIVE_COOL) {
        float coolEnergy = max(lum, max(albedoSrgb.b, albedoSrgb.g) * 0.88);
        float coolBias   = saturate((max(albedoSrgb.b, albedoSrgb.g) - albedoSrgb.r) * 1.65);
        float coolFlame  = smoothstep(0.36, 0.66, coolEnergy) * smoothstep(0.18, 0.54, coolBias);
        float cyanHot    = smoothstep(0.38, 0.88, lum);
        float whiteCool  = smoothstep(0.78, 0.98, lum);
        emission = saturate(max(coolFlame * mix(0.46, 0.82, cyanHot), whiteCool * 0.96) + coolFlame * whiteCool * 0.10);
        float frameMask = (1.0 - emission) * smoothstep(0.12, 0.45, lum);
        smoothness = mix(0.25, 0.62, frameMask);
        f0 = mix(0.04, 0.78, frameMask * smoothstep(0.30, 0.08, sat));
    } else if (matId == MAT_EMISSIVE_MAGIC) {
        // Gate by chroma * maxC so dark obsidian body stays sleek & non-emissive while
        // crying obsidian tears, respawn anchor cores, end rods, chorus flowers & amethyst glow
        float arcaneGlow = smoothstep(0.22, 0.54, chroma) * smoothstep(0.32, 0.64, maxC);
        float magicHot   = smoothstep(0.32, 0.84, lum);
        float brightCore = smoothstep(0.64, 0.92, lum);
        emission = saturate(max(arcaneGlow * mix(0.48, 0.84, magicHot), brightCore * 0.94));
        smoothness = mix(0.62, 0.82, emission);
        f0 = 0.07;
    } else if (matId == MAT_NETHER_VEINS) {
        // Bioluminescent animated veins on Crimson & Warped stems/hyphae; dark bark stays matte & textured
        smoothness = 0.16 + lum * 0.18;
        f0 = 0.04;
        poroSSS = 0.22;
#ifdef NETHER_BIOLUMINESCENCE
        float veinChroma = smoothstep(0.18, 0.42, chroma) * smoothstep(0.36, 0.62, maxC);
        float veinBright = smoothstep(0.32, 0.58, lum);
        float isCyanVein = smoothstep(0.05, 0.25, min(albedoSrgb.g, albedoSrgb.b) - albedoSrgb.r * 0.75);
        float isRoseVein = smoothstep(0.12, 0.35, albedoSrgb.r - albedoSrgb.g * 0.85)
                         * smoothstep(0.18, 0.42, albedoSrgb.b + albedoSrgb.r * 0.35);
        float veinMask = saturate(veinChroma * max(veinBright, max(isCyanVein, isRoseVein)));
        emission = veinMask * 0.64;
        smoothness = mix(smoothness, 0.52, veinMask);
#endif
    }

    return vec4(saturate(smoothness), saturate(f0), saturate(poroSSS), saturate(emission));
}

// ------------------------------------------------------------------------------
// Dynamic Rain Wetness, Dramatic Mirror Puddles & 3-Layer Raindrop Ripples
// Supports PUDDLE_MODE: 0=Off, 1=Rain & After-Rain, 2=Always Wet Showcase
// ------------------------------------------------------------------------------
void applyRainPuddles(
    inout MaterialPBR mat,
    inout vec3 worldNormal,
    vec3 worldGeoNormal,
    vec3 worldPos,
    float skylight,
    float wetness,
    float rainStrength,
    float time,
    int matId
) {
#if (PUDDLE_MODE == 0) || defined(DIMENSION_NETHER) || defined(DIMENSION_END)
    return;
#endif
#if PUDDLE_MODE == 2
    float effWet = max(wetness, 0.92);
#else
    float effWet = wetness;
#endif
    if (effWet <= 0.005 || matId == MAT_WATER || matId == MAT_LEAVES || matId == MAT_FOLIAGE
        || matId == MAT_SNOW || matId == MAT_FIRE || matId == MAT_SOUL_FIRE || matId == MAT_LIGHTNING
        || matId == MAT_LAVA || matId == MAT_ENTITY || (matId == MAT_EMISSIVE_WARM && mat.emission > 0.45)) {
        return;
    }

    float outdoor  = smoothstep(0.66, 0.95, skylight);
    float upFacing = smoothstep(0.52, 0.90, worldGeoNormal.y);
    float wetAmt   = effWet * outdoor;
    if (wetAmt <= 0.005) return;

    // Sculpted multi-scale organic puddles controlled by PUDDLE_COVERAGE
    float macroPool   = fbm2D(worldPos.xz * 0.13 + vec2(3.1, 7.4), 3);
    float detailEdge  = valueNoise2D(worldPos.xz * 0.72 - vec2(5.2, 1.8)) * 0.14;
    float puddleField = macroPool + detailEdge - 0.07;

    float covShift   = (1.0 - float(PUDDLE_COVERAGE)) * 0.18;
    float thresh     = clamp(0.46 + covShift, 0.24, 0.68);
    float dampRing   = smoothstep(thresh - 0.13, thresh + 0.02, puddleField) * upFacing * wetAmt;
    float puddleMask = smoothstep(thresh, thresh + 0.075, puddleField) * upFacing * wetAmt;

    // Porous wet darkening (extra-rich damp bevel rim around puddle shorelines!)
    float dampBoost    = saturate(wetAmt * (0.45 + 0.55 * mat.porosity) + dampRing * 0.32);
    float porousDarken = mix(1.0, 0.54, dampBoost * (1.0 - mat.metallic));
    mat.albedo *= porousDarken;
    mat.smoothness = mix(mat.smoothness, max(mat.smoothness, 0.76), wetAmt * 0.72);

    if (puddleMask > 0.01) {
        // Near-mirror water surface inside sculpted puddles
        mat.smoothness = mix(mat.smoothness, 0.985, puddleMask);
        mat.roughness  = clamp(sq(1.0 - mat.smoothness), 0.012, 1.0);
        mat.f0         = mix(mat.f0, 0.024, puddleMask * (1.0 - mat.metallic));

        // Flatten underlying block micro-bump into liquid mirror + 3-layer expanding raindrop rings
        vec3 flatUp = worldGeoNormal;
        if (rainStrength > 0.04) {
            vec2 rippleGrad = vec2(0.0);
            for (int i = 0; i < 3; i++) {
                float scale = 1.9 + float(i) * 0.85;
                vec2 grid   = worldPos.xz * scale + vec2(float(i) * 5.7, float(i) * 3.1);
                vec2 cell   = floor(grid);
                vec2 local  = fract(grid);
                vec2 rnd    = hash22(cell + float(i) * 19.1);
                float t     = fract(time * (0.82 + float(i) * 0.14) + rnd.x * 4.3);
                vec2 d      = local - (0.18 + 0.64 * rnd);
                float dist  = length(d);
                float wavePos = dist - t * 0.64;
                float ring  = sin(wavePos * 38.0) * exp(-abs(wavePos) * 14.5) * (1.0 - t) * smoothstep(0.0, 0.08, t);
                rippleGrad += (d / max(dist, 0.01)) * ring * (1.0 - float(i) * 0.18);
            }
            flatUp = safeNormalize(flatUp + vec3(rippleGrad.x, 0.0, rippleGrad.y) * 0.095 * rainStrength);
        } else {
            // Ultra-subtle liquid wind micro-shimmer during calm after-rain / showcase puddles
            float wx = sin(worldPos.x * 3.2 + worldPos.z * 1.7 + time * 1.9) * 0.0045;
            float wz = cos(worldPos.z * 2.9 - worldPos.x * 2.1 + time * 1.6) * 0.0045;
            flatUp = safeNormalize(flatUp + vec3(wx, 0.0, wz));
        }
        worldNormal = safeNormalize(mix(worldNormal, flatUp, puddleMask));
    } else {
        mat.roughness = clamp(sq(1.0 - mat.smoothness), 0.025, 1.0);
    }
}

// ------------------------------------------------------------------------------
// GGX Microfacet PBR BRDF & Subsurface Scattering
// ------------------------------------------------------------------------------
float distributionGGX(float NdotH, float alpha) {
    float a2 = alpha * alpha;
    float denom = NdotH * NdotH * (a2 - 1.0) + 1.0;
    return a2 / max(PI * denom * denom, 1e-5);
}

float geometrySchlickGGX(float NdotV, float alpha) {
    float k = sq(alpha + 1.0) * 0.125;
    return NdotV / max(NdotV * (1.0 - k) + k, 1e-5);
}

float geometrySmith(float NdotV, float NdotL, float alpha) {
    return geometrySchlickGGX(NdotV, alpha) * geometrySchlickGGX(NdotL, alpha);
}

vec3 fresnelSchlick(float cosTheta, vec3 F0) {
    return F0 + (1.0 - F0) * pow5(saturate(1.0 - cosTheta));
}

vec3 fresnelSchlickRoughness(float cosTheta, vec3 F0, float roughness) {
    return F0 + (max(vec3(1.0 - roughness), F0) - F0) * pow5(saturate(1.0 - cosTheta));
}

// Geometric Specular Anti-Aliasing (Kaplanyan / Toksvig normal-variance roughness)
// Precomputing variance in uniform control flow avoids Vulkan/OpenGL derivative UB on silhouettes.
float applySpecularAAFromVariance(float roughness, float normalVariance, float viewDist) {
    float variance = clamp(normalVariance, 0.0, 0.35);
    float distFloor = smoothstep(28.0, 130.0, viewDist) * 0.14;
    return clamp(sqrt(roughness * roughness + variance * 0.45 + distFloor * distFloor), 0.025, 1.0);
}

float applySpecularAA(float roughness, vec3 worldNormal, float viewDist) {
    vec3 dndu = dFdx(worldNormal);
    vec3 dndv = dFdy(worldNormal);
    return applySpecularAAFromVariance(roughness, dot(dndu, dndu) + dot(dndv, dndv), viewDist);
}

// Direct Sun/Moon PBR Lighting + Translucent Foliage/Snow SSS
vec3 evaluateDirectPBR(
    MaterialPBR mat,
    vec3 N,
    vec3 geoN,
    vec3 V,
    vec3 L,
    vec3 radiance,
    vec3 shadowTransmittance,
    int matId
) {
    bool thinFoliage = (matId == MAT_LEAVES || matId == MAT_FOLIAGE);
    float geoNdotL = dot(geoN, L);
    // Prevent procedural/LabPBR bump normals and clamped grazing receiver-plane
    // slopes (n.z <= 0.025) from leaking direct sunlight or diagonal shadow acne
    // onto nearly parallel or back-facing solid walls.
    float geoGate = thinFoliage ? 1.0 : smoothstep(0.025, 0.08, geoNdotL);
    float NdotL = max(dot(N, L), 0.0) * geoGate;
    float NdotV = max(dot(N, V), 1e-4);

    vec3 F0 = computeF0(mat);
    vec3 direct = vec3(0.0);

    if (NdotL > 0.0) {
        vec3 H = safeNormalize(V + L);
        float NdotH = max(dot(N, H), 0.0);
        float HdotV = max(dot(H, V), 0.0);

        float D = distributionGGX(NdotH, mat.roughness);
        float G = geometrySmith(NdotV, NdotL, mat.roughness);
        vec3  F = fresnelSchlick(HdotV, F0);

        vec3 specular = (D * G * F) / max(4.0 * NdotV * NdotL, 1e-4);
        // Clamp extreme fireflies on grazing angles
        specular = min(specular, vec3(12.0));

        vec3 kD = (vec3(1.0) - F) * (1.0 - mat.metallic);
        vec3 diffuse = kD * mat.albedo * INV_PI;

        direct = (diffuse + specular) * radiance * shadowTransmittance * NdotL;
    }

#ifdef SUBSURFACE_SCATTERING
    if (mat.sss > 0.01) {
        // Wrapped diffuse + forward backlit glow through leaves, grass & snow
        float backScatter = safePow(saturate(dot(V, -L)), 3.2) * 0.85 + 0.25;
        float wrapLight   = saturate((-dot(N, L) + 0.65) / 1.65);
        vec3 sssTint      = mix(mat.albedo, sqrt(max(mat.albedo, vec3(0.001))) * vec3(1.05, 1.12, 0.85), 0.45);
        if (thinFoliage) {
            // Soften shadow inside canopies so backlit foliage glows warmly
            vec3 softShadow = mix(shadowTransmittance, sqrt(max(shadowTransmittance, vec3(0.0))), 0.45);
            direct += sssTint * radiance * softShadow * mat.sss * (backScatter * 0.55 + wrapLight * 0.28) * INV_PI;
        } else {
            // Solid snow/ice/slime blocks must remain strictly occluded in shadow
            // and never sample clamped grazing shadow slopes on back-facing faces.
            float solidWrap = smoothstep(0.025, 0.32, geoNdotL);
            direct += sssTint * radiance * shadowTransmittance * mat.sss * solidWrap
                    * (backScatter * 0.42 + wrapLight * 0.24) * INV_PI;
        }
    }
#endif

    return direct;
}

#endif
