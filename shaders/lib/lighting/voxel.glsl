// ==============================================================================
// Aetheris Shaders — 3D Voxel Grid, Spectral Emitters, Exact DDA Ray Tracing
// & Unbiased RIS Next-Event Estimation (Shared by Overworld & Nether)
// ==============================================================================
#ifndef AETHERIS_VOXEL_GLSL
#define AETHERIS_VOXEL_GLSL

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

const ivec3 VOXEL_SIZE = ivec3(128, 128, 128);
const ivec3 VOXEL_HALF = ivec3(64, 64, 64);
const ivec3 MACRO_SIZE = ivec3(32, 32, 32);

#ifdef VOXEL_USE_MACRO_SSBO
struct MacroEmitterCell {
    vec4 fluxAndWeight;   // rgb = total area-weighted emitted radiance, a = total weight
    vec4 centroidAndCnt;  // xyz = flux-weighted 3D centroid in voxel space, a = emitter voxel count
};

layout(std430, binding = 1) buffer MacroEmitterBuffer {
    MacroEmitterCell macroCells[32768];
};

int macroCellIndex(ivec3 mc) {
    return mc.x + (mc.y << 5) + (mc.z << 10);
}
#endif

// Precision-safe player-relative feet space <-> 3D voxel space
vec3 feetToVoxelPos(vec3 feetPos, vec3 camPos) {
    return feetPos + fract(camPos) + vec3(VOXEL_HALF);
}

ivec3 feetToVoxelCoord(vec3 feetPos, vec3 camPos) {
    return ivec3(floor(feetToVoxelPos(feetPos, camPos)));
}

vec3 voxelToFeetPos(vec3 voxelPos, vec3 camPos) {
    return voxelPos - vec3(VOXEL_HALF) - fract(camPos);
}

bool inVoxelBounds(ivec3 vc) {
    return all(greaterThanEqual(vc, ivec3(0))) && all(lessThan(vc, VOXEL_SIZE));
}

ivec3 getVoxelCameraDelta(vec3 camPos, vec3 prevCamPos) {
    return ivec3(floor(camPos)) - ivec3(floor(prevCamPos));
}

// Physical RGB light colors for handheld dynamic light items (item.properties)
vec3 getHeldItemLightColor(int itemId) {
    if (itemId == 20001) return vec3(1.00, 0.56, 0.18); // Warm amber torch / lantern / lava
    if (itemId == 20002) return vec3(0.09, 0.86, 1.00); // Soul cyan
    if (itemId == 20003) return vec3(1.00, 0.08, 0.05); // Crimson redstone
    if (itemId == 20004) return vec3(0.52, 0.94, 1.00); // Aquatic sea lantern / conduit
    if (itemId == 20005) return vec3(0.24, 1.00, 0.50); // Verdant / copper emerald
    if (itemId == 20006) return vec3(0.62, 0.16, 1.00); // Amethyst / arcane violet
    if (itemId == 20007) return vec3(1.00, 0.88, 0.92); // Pearlescent / end rod
    return vec3(1.00, 0.58, 0.22);
}

// Sample the most luminous/chromatic pixels inside a block's atlas tile (vertex/compute safe!)
vec3 sampleHotSubTileLin(sampler2D tex, vec2 midUV, vec2 halfSize, vec3 tint) {
    vec2 hs = max(halfSize, vec2(0.0)) * 0.52;
    const vec2 offs[5] = vec2[5](
        vec2( 0.0,  0.0),
        vec2( 0.65, 0.0),
        vec2(-0.65, 0.0),
        vec2( 0.0,  0.65),
        vec2( 0.0, -0.65)
    );
    vec3 bestCol = vec3(0.0);
    float bestScore = -1.0;
    for (int i = 0; i < 5; i++) {
        vec4 s = textureLod(tex, clamp(midUV + offs[i] * hs, vec2(0.0005), vec2(0.9995)), 0.0);
        if (s.a < 0.15) continue;
        vec3 c = max(s.rgb * tint, vec3(0.0));
        float l = luminance(c);
        float chr = maxOf(c) - minOf(c);
        float score = l * 0.72 + chr * 0.85;
        if (score > bestScore) {
            bestScore = score;
            bestCol = c;
        }
    }
    return srgbToLinear(max(bestCol, vec3(0.0)));
}

// Enrich linear sample chroma so spectral emitters stay pure in colored bounce lighting
vec3 vividEmitterHue(vec3 linCol, float satBoost) {
    float l = luminance(linCol);
    vec3 v = max(mix(vec3(l), linCol, satBoost), vec3(0.0));
    float peak = maxOf(v);
    return peak > 0.01 ? (v / peak) : vec3(1.0);
}

// ------------------------------------------------------------------------------
// Voxel Optical Class & Spectral Emission Classifier
//   outAlbedoOcc.rgb = linear albedo / glass transmittance
//   outAlbedoOcc.a   = occupancy class:
//       0.00 : air / non-occluding grass & flowers
//       0.18 : water
//       0.26 : translucent stained glass / ice / slime / nether portal
//       0.50 : partial emitter / leaves
//       0.85 : solid opaque block
//       1.00 : full-block emitter
//   outEmitRad.rgb   = physical HDR emitted radiance
//   outEmitRad.a     = physical fill radius [0.0 = non-emitter, 0.32..1.0]
// ------------------------------------------------------------------------------
void classifyVoxelBlock(
    int blockId,
    float blockLightAttr,
    vec3 albedoLin,
    vec3 hotSampleLin,
    out vec4 outAlbedoOcc,
    out vec4 outEmitRad
) {
    vec3 safeAlb = clamp(max(albedoLin, vec3(0.0)), vec3(0.0), vec3(1.0));
    vec3 hotHue  = vividEmitterHue(hotSampleLin, 1.55);
    float emMul  = float(EMISSIVE_INTENSITY);

    outAlbedoOcc = vec4(safeAlb, 0.85);
    outEmitRad   = vec4(0.0);

    // Non-occluding foliage & flowers
    if (blockId == 10002 || blockId == 10003) {
        outAlbedoOcc = vec4(safeAlb, 0.0);
        return;
    }
    // Water
    if (blockId == 10001) {
        outAlbedoOcc = vec4(vec3(0.45, 0.82, 0.96), 0.18);
        return;
    }
    // Tree Leaves (partially attenuates rays)
    if (blockId == 10004) {
        outAlbedoOcc = vec4(safeAlb, 0.52);
        return;
    }
    // Stained Glass (transmits colored rays!)
    if (blockId == 10006) {
        vec3 glassTint = max(vividEmitterHue(safeAlb, 1.45), vec3(0.08));
        float albPeak = maxOf(safeAlb);
        vec3 trans = mix(vec3(0.92), glassTint * 0.95, smoothstep(0.08, 0.45, maxOf(safeAlb) - minOf(safeAlb)));
        if (albPeak < 0.15) trans = vec3(0.32); // black/tinted glass
        outAlbedoOcc = vec4(clamp(trans, vec3(0.04), vec3(0.98)), 0.26);
        return;
    }
    // Ice & Slime
    if (blockId == 10005 || blockId == 10014) {
        outAlbedoOcc = vec4(clamp(safeAlb * 1.15, vec3(0.15), vec3(0.95)), 0.26);
        return;
    }

    // --- Pure Spectral Emitters ---
    if (blockId == 10017) {
        // Fire (blackbody orange)
        outAlbedoOcc = vec4(vec3(1.00, 0.42, 0.08), 0.45);
        outEmitRad   = vec4(vec3(1.00, 0.42, 0.08) * (14.0 * emMul), 0.45);
        return;
    }
    if (blockId == 10018) {
        // Soul Fire (electric cyan)
        outAlbedoOcc = vec4(vec3(0.08, 0.86, 1.00), 0.45);
        outEmitRad   = vec4(vec3(0.08, 0.86, 1.00) * (15.0 * emMul), 0.45);
        return;
    }
    if (blockId == 10019) {
        // Lava (deep molten orange-gold)
        outAlbedoOcc = vec4(vec3(1.00, 0.34, 0.04), 1.00);
        outEmitRad   = vec4(vec3(1.00, 0.34, 0.04) * (12.0 * emMul), 1.00);
        return;
    }
    if (blockId == 10021) {
        // Redstone / Crimson torches & cinnabar
        outAlbedoOcc = vec4(vec3(1.00, 0.08, 0.05), 0.45);
        outEmitRad   = vec4(vec3(1.00, 0.08, 0.05) * (10.2 * emMul), 0.36);
        return;
    }
    if (blockId == 10022) {
        // Soul Torch / Soul Lantern / Soul Campfire
        outAlbedoOcc = vec4(vec3(0.09, 0.86, 1.00), 0.45);
        outEmitRad   = vec4(vec3(0.09, 0.86, 1.00) * (14.2 * emMul), 0.42);
        return;
    }
    if (blockId == 10023) {
        // Sea Lantern / Beacon / Conduit / Sea Pickle
        bool isFull = (blockLightAttr >= 14.0);
        outAlbedoOcc = vec4(vec3(0.52, 0.94, 1.00), isFull ? 1.00 : 0.45);
        outEmitRad   = vec4(vec3(0.52, 0.94, 1.00) * ((isFull ? 12.0 : 12.2) * emMul), isFull ? 1.00 : 0.48);
        return;
    }
    if (blockId == 10024) {
        // Verdant Froglight / Copper Torch / Copper Lantern / Glow Lichen
        vec3 col = mix(vec3(0.24, 1.00, 0.50), hotHue, 0.35);
        bool isFull = (blockLightAttr >= 14.0 && maxOf(safeAlb) > 0.25);
        outAlbedoOcc = vec4(clamp(col, vec3(0.0), vec3(1.0)), isFull ? 1.00 : 0.45);
        outEmitRad   = vec4(col * ((isFull ? 9.5 : 12.8) * emMul), isFull ? 1.00 : 0.42);
        return;
    }
    if (blockId == 10025) {
        // Amethyst clusters/buds, Crying Obsidian, Respawn Anchor, Nether Portal, Chorus Flower
        vec3 violet = mix(vec3(0.54, 0.14, 1.00), hotHue, 0.30);
        float maxH = maxOf(safeAlb);
        bool isPortalLike = (safeAlb.b > 0.25 && safeAlb.r > 0.15 && blockLightAttr >= 10.0 && maxH < 0.72);
        if (isPortalLike) {
            outAlbedoOcc = vec4(clamp(violet, vec3(0.0), vec3(1.0)), 0.28);
            outEmitRad   = vec4(violet * (10.5 * emMul), 0.95);
        } else if (blockLightAttr >= 10.0 && maxH < 0.22) {
            // Crying obsidian / respawn anchor dark solid body
            outAlbedoOcc = vec4(safeAlb, 1.00);
            outEmitRad   = vec4(violet * (7.2 * emMul), 1.00);
        } else {
            // Amethyst cluster / buds / chorus flower
            float power = (blockLightAttr >= 4.5 || maxOf(hotSampleLin) > 0.35) ? 13.2 : 8.8;
            outAlbedoOcc = vec4(clamp(violet, vec3(0.0), vec3(1.0)), 0.45);
            outEmitRad   = vec4(violet * (power * emMul), 0.55);
        }
        return;
    }
    if (blockId == 10026) {
        // Pearlescent Froglight / End Rod / Trial Spawner / Vault
        vec3 col = mix(vec3(1.00, 0.86, 0.92), hotHue, 0.45);
        bool isFull = (blockLightAttr >= 14.0);
        outAlbedoOcc = vec4(clamp(col, vec3(0.0), vec3(1.0)), isFull ? 1.00 : 0.45);
        outEmitRad   = vec4(col * ((isFull ? 9.5 : 12.8) * emMul), isFull ? 1.00 : 0.40);
        return;
    }
    if (blockId == 10027) {
        // Colored Candles (dyed candle hue + warm flame tip)
        vec3 col = mix(hotHue, vec3(1.00, 0.66, 0.28), 0.28);
        outAlbedoOcc = vec4(clamp(col, vec3(0.0), vec3(1.0)), 0.45);
        outEmitRad   = vec4(col * (8.8 * emMul), 0.32);
        return;
    }
    if (blockId == 10028) {
        // Full-Block Warm Emitters (Glowstone, Shroomlight, Ochre Froglight, Lamp, Furnace, Magma, Copper Bulb)
        vec3 warmCol = mix(vec3(1.00, 0.66, 0.24), hotHue, 0.52);
        warmCol *= vec3(1.08, 0.94, 0.78);
        float power = (blockLightAttr > 0.5 && blockLightAttr < 6.0) ? 4.8 : 11.0;
        outAlbedoOcc = vec4(clamp(warmCol, vec3(0.0), vec3(1.0)), 1.00);
        outEmitRad   = vec4(warmCol * (power * emMul), 1.00);
        return;
    }
    if (blockId == 10008) {
        // Classic Warm Partial Emitters (Torch, Lantern, Campfire, Glow Berries)
        outAlbedoOcc = vec4(vec3(1.00, 0.54, 0.16), 0.45);
        outEmitRad   = vec4(vec3(1.00, 0.54, 0.16) * (12.8 * emMul), 0.38);
        return;
    }
    if (blockId == 10009) {
        // General Cool / Sculk Emitters
        vec3 col = mix(vec3(0.08, 0.74, 0.88), hotHue, 0.45);
        outAlbedoOcc = vec4(safeAlb, 0.85);
        outEmitRad   = vec4(col * (5.5 * emMul), 0.80);
        return;
    }
    if (blockId == 10010) {
        // General Arcane Block Entities (Enchanting Table, Brewing Stand, Dragon Egg)
        vec3 col = mix(vec3(0.58, 0.22, 1.00), hotHue, 0.35);
        outAlbedoOcc = vec4(safeAlb, 0.85);
        outEmitRad   = vec4(col * (5.2 * emMul), 0.75);
        return;
    }
    if (blockId == 10016) {
        // End Portal / End Gateway
        outAlbedoOcc = vec4(vec3(0.32, 0.14, 0.65), 1.00);
        outEmitRad   = vec4(vec3(0.45, 0.22, 0.96) * (8.0 * emMul), 1.00);
        return;
    }
    if (blockId == 10020) {
        // Bioluminescent Nether Stems & Hyphae
#ifdef NETHER_BIOLUMINESCENCE
        float chr = maxOf(hotSampleLin) - minOf(hotSampleLin);
        if (chr > 0.08) {
            outEmitRad = vec4(hotHue * (1.8 * emMul), 0.85);
        }
#endif
        outAlbedoOcc = vec4(safeAlb, 0.85);
        return;
    }
    if (blockId == 10013 && blockLightAttr > 0.5) {
        // Lit Redstone Ore
        outAlbedoOcc = vec4(safeAlb, 0.85);
        outEmitRad   = vec4(vec3(1.00, 0.10, 0.06) * (5.0 * emMul), 0.85);
        return;
    }

    // Universal fallback for any unknown/modded light-emitting block
    if (blockLightAttr >= 2.0) {
        float strength = safePow(clamp(blockLightAttr / 15.0, 0.0, 1.0), 1.4) * 10.0 * emMul;
        outEmitRad = vec4(hotHue * strength, 0.75);
    }
}

// Helper for vertex-stage voxelization (safe, non-atomic, only writes emitters when emit > 0.001)
void packVoxelVertexData(
    vec3 feetPos,
    vec3 camPos,
    vec4 midBlock,
    int blockId,
    sampler2D gtex,
    vec2 midUV,
    vec2 halfSize,
    vec3 vertTint,
    out ivec3 outVC,
    out bool outValid,
    out vec4 outAlbOcc,
    out vec4 outEmit
) {
    // Reject unbound OpenGL default at_midBlock = vec4(0, 0, 0, 1) from entities/held items
    if (dot(midBlock.xyz, midBlock.xyz) <= 0.25) {
        outVC = ivec3(0);
        outValid = false;
        outAlbOcc = vec4(0.0);
        outEmit = vec4(0.0);
        return;
    }
    vec3 blockCenterFeet = feetPos + midBlock.xyz * (1.0 / 64.0);
    outVC = feetToVoxelCoord(blockCenterFeet, camPos);
    outValid = inVoxelBounds(outVC);
    outAlbOcc = vec4(0.0);
    outEmit   = vec4(0.0);
    if (!outValid) return;

    vec4 midTex = textureLod(gtex, clamp(midUV, vec2(0.0005), vec2(0.9995)), 0.0);
    vec3 albLin = srgbToLinear(max(midTex.rgb * vertTint, vec3(0.0)));
    vec3 hotLin = sampleHotSubTileLin(gtex, midUV, halfSize, vertTint);
    float blockLightAttr = max(midBlock.w, 0.0);
    if (blockLightAttr > 15.5) blockLightAttr *= (1.0 / 16.0);

    classifyVoxelBlock(blockId, blockLightAttr, albLin, hotLin, outAlbOcc, outEmit);
}

// ------------------------------------------------------------------------------
// Exact 3D Amanatides-Woo DDA Shadow Ray
// Returns colored RGB transmittance (vec3(0) if blocked by solid opaque voxel)
// ------------------------------------------------------------------------------
vec3 traceVoxelShadowRay(
    sampler3D voxelAlbedoTex,
    vec3 originV,
    vec3 targetV,
    ivec3 targetVC
) {
    vec3 delta = targetV - originV;
    float maxDist = length(delta);
    if (maxDist <= 0.08) return vec3(1.0);
    vec3 dir = delta / maxDist;

    ivec3 vc = ivec3(floor(originV));
    ivec3 stepDir = ivec3(
        dir.x >= 0.0 ? 1 : -1,
        dir.y >= 0.0 ? 1 : -1,
        dir.z >= 0.0 ? 1 : -1
    );
    vec3 invDir = vec3(
        abs(dir.x) > 1e-6 ? 1.0 / abs(dir.x) : 1e20,
        abs(dir.y) > 1e-6 ? 1.0 / abs(dir.y) : 1e20,
        abs(dir.z) > 1e-6 ? 1.0 / abs(dir.z) : 1e20
    );
    vec3 tMax = vec3(
        ((dir.x >= 0.0 ? float(vc.x + 1) - originV.x : originV.x - float(vc.x))) * invDir.x,
        ((dir.y >= 0.0 ? float(vc.y + 1) - originV.y : originV.y - float(vc.y))) * invDir.y,
        ((dir.z >= 0.0 ? float(vc.z + 1) - originV.z : originV.z - float(vc.z))) * invDir.z
    );

    vec3 trans = vec3(1.0);
    float t = 0.0;
    const int MAX_SHADOW_STEPS = 72;

    for (int i = 0; i < MAX_SHADOW_STEPS; i++) {
        if (tMax.x < tMax.y) {
            if (tMax.x < tMax.z) { t = tMax.x; vc.x += stepDir.x; tMax.x += invDir.x; }
            else                 { t = tMax.z; vc.z += stepDir.z; tMax.z += invDir.z; }
        } else {
            if (tMax.y < tMax.z) { t = tMax.y; vc.y += stepDir.y; tMax.y += invDir.y; }
            else                 { t = tMax.z; vc.z += stepDir.z; tMax.z += invDir.z; }
        }

        if (t >= maxDist || !inVoxelBounds(vc)) break;
        if (vc == targetVC) return trans;

        vec4 vox = texelFetch(voxelAlbedoTex, vc, 0);
        float occ = vox.a;
        if (occ >= 0.72) {
            return vec3(0.0);
        } else if (occ >= 0.20 && occ < 0.42) {
            // Stained glass / ice / slime colored transmission
            trans *= mix(vec3(1.0), clamp(vox.rgb * 1.45, vec3(0.04), vec3(0.98)), 0.80);
            if (maxOf(trans) < 0.02) return vec3(0.0);
        } else if (occ > 0.10 && occ < 0.20) {
            // Water subtle cyan absorption
            trans *= vec3(0.88, 0.95, 0.99);
        } else if (occ >= 0.48 && occ < 0.65) {
            // Leaves softly dapple light
            trans *= mix(vec3(0.42), clamp(vox.rgb * 1.15, vec3(0.18), vec3(0.75)), 0.55);
            if (maxOf(trans) < 0.02) return vec3(0.0);
        }
    }
    return trans;
}

// Unified analytical ray-sphere hit test for partial emitters (torches, lanterns, candles, buds)
bool rayHitsEmitterSphere(vec3 originV, vec3 dir, vec3 center, float rad, out float tHit) {
    vec3 toC = center - originV;
    float d2 = dot(toC, toC);
    float r2 = rad * rad;
    if (d2 <= r2) {
        tHit = 0.0;
        return true;
    }
    float proj = dot(toC, dir);
    if (proj <= 0.0) {
        tHit = 0.0;
        return false;
    }
    float dPerp2 = max(d2 - proj * proj, 0.0);
    if (dPerp2 > r2) {
        tHit = 0.0;
        return false;
    }
    tHit = max(proj - sqrt(max(r2 - dPerp2, 0.0)), 0.0);
    return true;
}

// ------------------------------------------------------------------------------
// Exact 3D Amanatides-Woo DDA Hemisphere Path-Trace Ray
// Collects near direct emitters (wNear), multi-bounce GI, and sky transmittance
// ------------------------------------------------------------------------------
vec3 traceVoxelHemisphereRay(
    sampler3D voxelAlbedoTex,
    sampler3D voxelEmitTex,
    sampler3D voxelIrradTex,
    vec3 originV,
    vec3 dir,
    int maxSteps,
    bool useBounceCache,
    out bool hitSky,
    out vec3 skyTrans
) {
    hitSky = false;
    skyTrans = vec3(1.0);

    ivec3 vc = ivec3(floor(originV));
    // Test starting voxel before stepping so the 1x1 block directly beneath a torch
    // (whose biased origin lies inside the torch voxel) smoothly sees the torch above it.
    if (inVoxelBounds(vc)) {
        vec4 startEm = texelFetch(voxelEmitTex, vc, 0);
        if (startEm.a > 0.01) {
            float startOcc = texelFetch(voxelAlbedoTex, vc, 0).a;
            if (startOcc >= 0.72) {
                return startEm.rgb;
            }
            float rad = clamp(startEm.a * 0.90, 0.32, 0.43);
            float tHit;
            if (rayHitsEmitterSphere(originV, dir, vec3(vc) + 0.5, rad, tHit)) {
                float wNear = 1.0 - smoothstep(3.0, 5.0, tHit);
                return startEm.rgb * wNear;
            }
        }
    }

    ivec3 stepDir = ivec3(
        dir.x >= 0.0 ? 1 : -1,
        dir.y >= 0.0 ? 1 : -1,
        dir.z >= 0.0 ? 1 : -1
    );
    vec3 invDir = vec3(
        abs(dir.x) > 1e-6 ? 1.0 / abs(dir.x) : 1e20,
        abs(dir.y) > 1e-6 ? 1.0 / abs(dir.y) : 1e20,
        abs(dir.z) > 1e-6 ? 1.0 / abs(dir.z) : 1e20
    );
    vec3 tMax = vec3(
        ((dir.x >= 0.0 ? float(vc.x + 1) - originV.x : originV.x - float(vc.x))) * invDir.x,
        ((dir.y >= 0.0 ? float(vc.y + 1) - originV.y : originV.y - float(vc.y))) * invDir.y,
        ((dir.z >= 0.0 ? float(vc.z + 1) - originV.z : originV.z - float(vc.z))) * invDir.z
    );

    vec3 throughput = vec3(1.0);
    vec3 radiance   = vec3(0.0);
    float t = 0.0;

    for (int i = 0; i < maxSteps; i++) {
        if (tMax.x < tMax.y) {
            if (tMax.x < tMax.z) { t = tMax.x; vc.x += stepDir.x; tMax.x += invDir.x; }
            else                 { t = tMax.z; vc.z += stepDir.z; tMax.z += invDir.z; }
        } else {
            if (tMax.y < tMax.z) { t = tMax.y; vc.y += stepDir.y; tMax.y += invDir.y; }
            else                 { t = tMax.z; vc.z += stepDir.z; tMax.z += invDir.z; }
        }

        if (!inVoxelBounds(vc)) {
            hitSky = true;
            skyTrans = throughput;
            return radiance;
        }

        vec4 vox = texelFetch(voxelAlbedoTex, vc, 0);
        float occ = vox.a;
        vec4 em = texelFetch(voxelEmitTex, vc, 0);

        // Direct emitter hit paired cleanly with far-field RIS NEE (wNear + wFar == 1.0)
        if (em.a > 0.01) {
            if (occ >= 0.72) {
                float wNear = 1.0 - smoothstep(3.0, 5.0, t);
                radiance += em.rgb * throughput * wNear;
                return radiance;
            } else {
                float rad = clamp(em.a * 0.90, 0.32, 0.43);
                float tHit;
                if (rayHitsEmitterSphere(originV, dir, vec3(vc) + 0.5, rad, tHit)) {
                    float wNear = 1.0 - smoothstep(3.0, 5.0, tHit);
                    radiance += em.rgb * throughput * wNear;
                    return radiance;
                }
            }
        }

        if (occ >= 0.72) {
            // Opaque surface hit: gather multi-bounce cached radiance and terminate
            if (useBounceCache) {
                vec3 bounce = max(texelFetch(voxelIrradTex, vc, 0).rgb, vec3(0.0));
                radiance += bounce * throughput;
            }
            return radiance;
        } else if (occ >= 0.20 && occ < 0.42) {
            throughput *= mix(vec3(1.0), clamp(vox.rgb * 1.45, vec3(0.04), vec3(0.98)), 0.80);
            if (maxOf(throughput) < 0.02) return radiance;
        } else if (occ > 0.10 && occ < 0.20) {
            throughput *= vec3(0.88, 0.95, 0.99);
        } else if (occ >= 0.48 && occ < 0.65) {
            if (useBounceCache) {
                radiance += max(texelFetch(voxelIrradTex, vc, 0).rgb, vec3(0.0)) * throughput * 0.28;
            }
            throughput *= mix(vec3(0.50), clamp(vox.rgb * 1.15, vec3(0.22), vec3(0.80)), 0.55);
            if (maxOf(throughput) < 0.02) return radiance;
        }
    }

    hitSky = true;
    skyTrans = throughput;
    return radiance;
}

// ------------------------------------------------------------------------------
// 3D Voxel DDA Specular Reflection Ray (works in caves, geodes & Nether!)
// ------------------------------------------------------------------------------
vec4 traceVoxelReflectionRay(
    sampler3D voxelAlbedoTex,
    sampler3D voxelEmitTex,
    sampler3D voxelIrradTex,
    vec3 originV,
    vec3 dir,
    int maxSteps
) {
    ivec3 vc = ivec3(floor(originV));
    ivec3 stepDir = ivec3(
        dir.x >= 0.0 ? 1 : -1,
        dir.y >= 0.0 ? 1 : -1,
        dir.z >= 0.0 ? 1 : -1
    );
    vec3 invDir = vec3(
        abs(dir.x) > 1e-6 ? 1.0 / abs(dir.x) : 1e20,
        abs(dir.y) > 1e-6 ? 1.0 / abs(dir.y) : 1e20,
        abs(dir.z) > 1e-6 ? 1.0 / abs(dir.z) : 1e20
    );
    vec3 tMax = vec3(
        ((dir.x >= 0.0 ? float(vc.x + 1) - originV.x : originV.x - float(vc.x))) * invDir.x,
        ((dir.y >= 0.0 ? float(vc.y + 1) - originV.y : originV.y - float(vc.y))) * invDir.y,
        ((dir.z >= 0.0 ? float(vc.z + 1) - originV.z : originV.z - float(vc.z))) * invDir.z
    );

    vec3 throughput = vec3(1.0);
    float t = 0.0;

    for (int i = 0; i < maxSteps; i++) {
        if (tMax.x < tMax.y) {
            if (tMax.x < tMax.z) { t = tMax.x; vc.x += stepDir.x; tMax.x += invDir.x; }
            else                 { t = tMax.z; vc.z += stepDir.z; tMax.z += invDir.z; }
        } else {
            if (tMax.y < tMax.z) { t = tMax.y; vc.y += stepDir.y; tMax.y += invDir.y; }
            else                 { t = tMax.z; vc.z += stepDir.z; tMax.z += invDir.z; }
        }

        if (!inVoxelBounds(vc)) return vec4(0.0);

        vec4 em = texelFetch(voxelEmitTex, vc, 0);
        if (em.a > 0.01) {
            float conf = smoothstep(float(maxSteps), float(maxSteps) * 0.55, float(i));
            return vec4(clamp(em.rgb * throughput, vec3(0.0), vec3(24.0)), conf);
        }

        vec4 vox = texelFetch(voxelAlbedoTex, vc, 0);
        float occ = vox.a;
        if (occ >= 0.72) {
            vec3 rad = max(texelFetch(voxelIrradTex, vc, 0).rgb, vec3(0.0)) * 1.15;
            float conf = smoothstep(float(maxSteps), float(maxSteps) * 0.55, float(i));
            return vec4(clamp(rad * throughput, vec3(0.0), vec3(18.0)), conf);
        } else if (occ >= 0.20 && occ < 0.42) {
            throughput *= mix(vec3(1.0), clamp(vox.rgb * 1.35, vec3(0.08), vec3(0.95)), 0.65);
        }
    }
    return vec4(0.0);
}

// ------------------------------------------------------------------------------
// Fast 3D Voxel Colored Probe (Water, Glass, Ice, Particles & First-Person Hand)
// ------------------------------------------------------------------------------
vec3 sampleVoxelColoredProbe(
    sampler3D voxelEmitTex,
    sampler3D voxelIrradTex,
    vec3 feetPos,
    vec3 camPos
) {
    ivec3 baseVC = feetToVoxelCoord(feetPos, camPos);
    if (!inVoxelBounds(baseVC)) return vec3(0.0);

    vec3 accum = vec3(0.0);
    float wSum = 0.0;
    const ivec3 offs[7] = ivec3[7](
        ivec3(0, 0, 0),
        ivec3(1, 0, 0), ivec3(-1, 0, 0),
        ivec3(0, 1, 0), ivec3(0, -1, 0),
        ivec3(0, 0, 1), ivec3(0, 0, -1)
    );
    for (int i = 0; i < 7; i++) {
        ivec3 vc = baseVC + offs[i];
        if (!inVoxelBounds(vc)) continue;
        float w = (i == 0) ? 2.0 : 1.0;
        vec3 em  = max(texelFetch(voxelEmitTex, vc, 0).rgb, vec3(0.0)) * 0.35;
        vec3 irr = max(texelFetch(voxelIrradTex, vc, 0).rgb, vec3(0.0));
        accum += (em + irr) * w;
        wSum  += w;
    }
    return (accum / max(wSum, 1.0)) * float(RT_COLORED_LIGHT_STRENGTH);
}

// Orthonormal basis from unit normal (Duff et al., branchless)
void buildONB(vec3 n, out vec3 t, out vec3 b) {
    float s = n.z >= 0.0 ? 1.0 : -1.0;
    float a = -1.0 / (s + n.z);
    float c = n.x * n.y * a;
    t = vec3(1.0 + s * n.x * n.x * a, s * c, -s * n.x);
    b = vec3(c, s + n.y * n.y * a, -n.y);
}

vec3 sampleCosineHemisphere(vec2 u, vec3 n) {
    float r = sqrt(saturate(u.x));
    float phi = TAU * u.y;
    vec3 local = vec3(r * cos(phi), r * sin(phi), sqrt(max(1.0 - u.x, 0.0)));
    vec3 t, b;
    buildONB(n, t, b);
    return safeNormalize(t * local.x + b * local.y + n * local.z);
}

#ifdef VOXEL_USE_MACRO_SSBO
// ------------------------------------------------------------------------------
// Full Pure 3D Voxel Ray-Traced Colored Lighting & Multi-Bounce Diffuse GI
//   Stream A: Stratified Cosine-Weighted Hemisphere DDA (RT_SAMPLES)
//   Stream B: Unbiased RIS Next-Event Estimation on 32^3 Macro-Emitter SSBO
//   Stream C: Ray-Traced True Colored Handheld Light (item.properties)
// Returns demodulated total irradiance (before receiver albedo multiplication)
// ------------------------------------------------------------------------------
vec3 evaluateVoxelColoredLighting(
    sampler3D voxelAlbedoTex,
    sampler3D voxelEmitTex,
    sampler3D voxelIrradTex,
    vec3 feetPos,
    vec3 camPos,
    vec3 worldSurfN,
    vec3 worldGeoN,
    float skyLightHint,
    vec3 skyZenith,
    vec3 skyHorizon,
    int heldId1,
    int heldVal1,
    int heldId2,
    int heldVal2,
    vec2 pixelCoord,
    int frameCounter,
    out float outSkyRTVis
) {
    outSkyRTVis = 0.0;
    vec3 vPos = feetToVoxelPos(feetPos, camPos);
    vec3 originV = vPos + worldGeoN * 0.06;
    if (!inVoxelBounds(ivec3(floor(originV)))) {
        outSkyRTVis = skyLightHint;
        return vec3(0.0);
    }

    // Nudge out of accidental solid starting voxel (stairs/slabs/partial blocks)
    ivec3 startVC = ivec3(floor(originV));
    if (texelFetch(voxelAlbedoTex, startVC, 0).a >= 0.72) {
        vec3 nudged = vPos + worldGeoN * 0.18;
        if (inVoxelBounds(ivec3(floor(nudged)))) {
            originV = nudged;
        }
    }

    // R2 low-discrepancy sequence shifted by per-pixel temporal IGN
    float seedA = ignTemporal(pixelCoord, frameCounter);
    float seedB = ignTemporal(pixelCoord + vec2(43.0, 29.0), frameCounter + 17);

    // --------------------------------------------------------------------------
    // Stream A: Stratified Cosine-Weighted Hemisphere DDA
    // --------------------------------------------------------------------------
#ifdef RT_GI
    const bool useBounceCache = true;
#else
    const bool useBounceCache = false;
#endif
    const int HEMI_SAMPLES = RT_SAMPLES;
    const int MAX_STEPS    = RT_MAX_STEPS;

    vec3 hemiAccum = vec3(0.0);
    vec3 skyAccum  = vec3(0.0);
    float skyVisAccum = 0.0;

    for (int s = 0; s < HEMI_SAMPLES; s++) {
        float u1 = fract(seedA + (float(s) + 0.5) / float(HEMI_SAMPLES));
        float u2 = fract(seedB + float(s) * 0.61803398875);
        vec3 rayDir = sampleCosineHemisphere(vec2(u1, u2), worldSurfN);
        // Guard against bump normal dipping ray below geometric surface plane
        float aboveGeo = dot(rayDir, worldGeoN);
        if (aboveGeo < 0.04) {
            rayDir = safeNormalize(rayDir + worldGeoN * (0.04 - aboveGeo));
        }

        bool hitSky = false;
        vec3 skyTrans = vec3(1.0);
        vec3 rayRad = traceVoxelHemisphereRay(
            voxelAlbedoTex, voxelEmitTex, voxelIrradTex,
            originV, rayDir, MAX_STEPS, useBounceCache, hitSky, skyTrans
        );
        hemiAccum += rayRad;

        if (hitSky) {
#ifdef DIMENSION_NETHER
            // Tiny deep volcanic cavern residual glow for escaping rays
            skyAccum += vec3(0.008, 0.003, 0.005) * float(NETHER_BRIGHTNESS) * skyTrans;
#else
            float skyGate = smoothstep(0.0, 0.08, skyLightHint);
            if (skyGate > 0.001) {
                vec3 sCol = mix(skyHorizon, skyZenith, safePow(saturate(rayDir.y), 0.72));
                skyAccum += sCol * skyTrans * skyGate;
                skyVisAccum += luminance(skyTrans) * skyGate;
            }
#endif
        }
    }

    float invHemi = 1.0 / float(HEMI_SAMPLES);
    vec3 totalIrrad = (hemiAccum * float(RT_BOUNCE_STRENGTH) + skyAccum * 0.35) * invHemi;
    outSkyRTVis = saturate(skyVisAccum * invHemi);

    // --------------------------------------------------------------------------
    // Stream B: Unbiased RIS Next-Event Estimation on 32^3 Macro-Emitter SSBO
    //   - Inner 5x5x5 deterministic scan (+-10 blocks) -> zero missed nearby lights
    //   - 24 stratified outer candidates (+-32 blocks) -> rich distant colored fill
    // --------------------------------------------------------------------------
    const int NEE_COUNT = RT_NEE_SAMPLES;
    ivec3 centerMC = clamp(ivec3(floor(originV * 0.25)), ivec3(0), MACRO_SIZE - ivec3(1));

    vec3  resPos[8];
    vec3  resFlux[8];
    float resPHat[8];
    float resWSum[8];
    float resW[8];
    for (int k = 0; k < NEE_COUNT; k++) {
        resPos[k]  = vec3(0.0);
        resFlux[k] = vec3(0.0);
        resPHat[k] = 0.0;
        resWSum[k] = 0.0;
        resW[k]    = 0.0;
    }

    float rngState = ignTemporal(pixelCoord + vec2(17.3, 91.7), frameCounter * 3 + 5);

    // 1) Deterministic inner 5x5x5 scan (125 cells)
    for (int dz = -2; dz <= 2; dz++) {
        int mz = centerMC.z + dz;
        if (mz < 0 || mz >= 32) continue;
        for (int dy = -2; dy <= 2; dy++) {
            int my = centerMC.y + dy;
            if (my < 0 || my >= 32) continue;
            for (int dx = -2; dx <= 2; dx++) {
                int mx = centerMC.x + dx;
                if (mx < 0 || mx >= 32) continue;

                MacroEmitterCell cell = macroCells[macroCellIndex(ivec3(mx, my, mz))];
                float wCell = cell.fluxAndWeight.a;
                if (wCell <= 0.001) continue;

                vec3 ePos  = cell.centroidAndCnt.xyz / wCell;
                vec3 toE   = ePos - originV;
                float d2   = dot(toE, toE);
                if (d2 < 0.04) continue;
                vec3 L = toE * inversesqrt(d2);
                float ndl = max(dot(worldSurfN, L), 0.06);
                float areaSoft = 1.2 + cell.centroidAndCnt.a * 0.12;
                float pHat = luminance(cell.fluxAndWeight.rgb) * ndl / (d2 + areaSoft);
                if (pHat <= 1e-5) continue;

                // Assign cell deterministically across reservoir slots via hashed bucket
                int slot = int(fract(hash13(vec3(mx, my, mz)) + seedA) * float(NEE_COUNT));
                slot = clamp(slot, 0, NEE_COUNT - 1);
                resWSum[slot] += pHat;
                rngState = fract(rngState + 0.7548776662466927);
                if (rngState * resWSum[slot] < pHat) {
                    resPos[slot]  = ePos;
                    resFlux[slot] = cell.fluxAndWeight.rgb;
                    resPHat[slot] = pHat;
                }
            }
        }
    }

    // 2) Stratified outer 24 candidates covering +-8 macro cells (+-32 blocks)
    const int OUTER_CANDS = 24;
    for (int i = 0; i < OUTER_CANDS; i++) {
        vec3 r3 = hash33(vec3(pixelCoord * 0.5 + float(i) * 13.7, float(frameCounter & 63)));
        ivec3 off = ivec3(floor((r3 * 2.0 - 1.0) * 8.0));
        if (all(lessThanEqual(abs(off), ivec3(2)))) continue; // already covered in inner scan
        ivec3 mc = centerMC + off;
        if (any(lessThan(mc, ivec3(0))) || any(greaterThanEqual(mc, MACRO_SIZE))) continue;

        MacroEmitterCell cell = macroCells[macroCellIndex(mc)];
        float wCell = cell.fluxAndWeight.a;
        if (wCell <= 0.001) continue;

        vec3 ePos  = cell.centroidAndCnt.xyz / wCell;
        vec3 toE   = ePos - originV;
        float d2   = dot(toE, toE);
        if (d2 > 1600.0) continue;
        vec3 L = toE * inversesqrt(max(d2, 0.04));
        float ndl = max(dot(worldSurfN, L), 0.05);
        float areaSoft = 1.6 + cell.centroidAndCnt.a * 0.15;
        // Scale outer candidate pdf compensation (ratio of outer box cells to sample count)
        float outerScale = 48.0 / float(OUTER_CANDS);
        float pHat = luminance(cell.fluxAndWeight.rgb) * ndl / (d2 + areaSoft);
        float wCand = pHat * outerScale;
        if (wCand <= 1e-5) continue;

        int slot = i % NEE_COUNT;
        resWSum[slot] += wCand;
        rngState = fract(rngState + 0.5698402909980532);
        if (rngState * resWSum[slot] < wCand) {
            resPos[slot]  = ePos;
            resFlux[slot] = cell.fluxAndWeight.rgb;
            resPHat[slot] = pHat;
        }
    }

    // Trace exact 3D DDA shadow rays for the selected RIS reservoirs
    vec3 neeAccum = vec3(0.0);
    for (int k = 0; k < NEE_COUNT; k++) {
        if (resPHat[k] <= 1e-5 || resWSum[k] <= 1e-5) continue;
        vec3 jit = (hash33(vec3(pixelCoord + float(k) * 7.3, float(frameCounter & 31))) - 0.5) * 0.55;
        vec3 targetV = clamp(resPos[k] + jit, vec3(0.01), vec3(127.99));
        ivec3 targetVC = ivec3(floor(resPos[k]));

        vec3 toE = targetV - originV;
        float d2 = dot(toE, toE);
        float dist = sqrt(max(d2, 0.01));
        vec3 L = toE / dist;
        float ndl = max(dot(worldSurfN, L), 0.0);
        if (ndl <= 0.01) continue;

        // Smooth transition with Stream A direct hits (wNear + wFar == 1.0)
        float wFar = smoothstep(3.0, 5.0, dist);
        if (wFar <= 0.001) continue;

        vec3 vis = traceVoxelShadowRay(voxelAlbedoTex, originV, targetV, targetVC);
        if (maxOf(vis) <= 0.001) continue;

        float areaSoft = 1.2;
        float contribW = (resWSum[k] / max(resPHat[k], 1e-5));
        float atten = (ndl * wFar) / (d2 + areaSoft);
        vec3 samp = resFlux[k] * vis * (atten * min(contribW, 24.0) * INV_PI);
        neeAccum += min(samp, vec3(12.0));
    }
    totalIrrad += neeAccum;

    // --------------------------------------------------------------------------
    // Stream C: Ray-Traced True Colored Handheld Light
    // --------------------------------------------------------------------------
#ifdef HANDHELD_LIGHT
    if (heldVal1 > 0 || heldVal2 > 0) {
        int activeId  = (heldVal1 >= heldVal2) ? heldId1 : heldId2;
        float effVal  = clamp(float(max(heldVal1, heldVal2)) + 0.25 * float(min(heldVal1, heldVal2)), 0.0, 15.0);
        if (effVal > 0.5) {
            vec3 handFeet = vec3(0.0, -0.15, 0.0);
            vec3 toHand = handFeet - feetPos;
            float handDist = length(toHand);
            float radius = effVal * 1.15;
            if (handDist < radius && handDist > 0.05) {
                vec3 handV = feetToVoxelPos(handFeet, camPos);
                ivec3 handVC = ivec3(floor(handV));
                vec3 visH = traceVoxelShadowRay(voxelAlbedoTex, originV, handV, handVC);
                if (maxOf(visH) > 0.001) {
                    vec3 Lh = toHand / handDist;
                    float ndlH = saturate(dot(worldSurfN, Lh) * 0.78 + 0.22);
                    float attenH = sq(saturate(1.0 - handDist / radius)) / (1.0 + handDist * handDist * 0.18);
                    vec3 handCol = getHeldItemLightColor(activeId);
                    totalIrrad += handCol * visH * ((effVal / 15.0) * attenH * ndlH * 8.5 * float(EMISSIVE_INTENSITY));
                }
            }
        }
    }
#endif

    // Clamp extreme single-sample fireflies before SVGF accumulation
    float maxI = maxOf(totalIrrad);
    if (maxI > 28.0) {
        totalIrrad *= (28.0 / maxI);
    }
    if (any(isnan(totalIrrad)) || any(isinf(totalIrrad))) {
        totalIrrad = vec3(0.0);
    }
    return max(totalIrrad, vec3(0.0)) * float(RT_COLORED_LIGHT_STRENGTH);
}
#endif // VOXEL_USE_MACRO_SSBO

#endif
