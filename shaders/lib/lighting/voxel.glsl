// ==============================================================================
// Aetheris Shaders — 3D Voxel Grid, Spectral Emitters, Exact DDA Ray Tracing
// & Unbiased RIS Next-Event Estimation (Shared by Overworld & Nether)
// ==============================================================================
#ifndef AETHERIS_VOXEL_GLSL
#define AETHERIS_VOXEL_GLSL

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/fire.glsl"
#include "/lib/lighting/voxel_shapes.glsl"

const ivec3 VOXEL_SIZE = ivec3(128, 128, 128);
const ivec3 VOXEL_HALF = ivec3(64, 64, 64);
const ivec3 MACRO_SIZE = ivec3(32, 32, 32);

#ifdef VOXEL_USE_MACRO_SSBO
struct MacroEmitterCell {
    vec4 fluxAndWeight;   // rgb = total area-weighted emitted radiance, a = total weight
    vec4 centroidAndCnt;  // xyz = flux-weighted 3D centroid in voxel space, a = emitter voxel count
};

// One workgroup covers 4^3 macro cells (16^3 blocks). A receiver tile's
// 5^3 neighbourhood contains every emitter within 32 blocks, even at edges.
struct EmitterTile {
    int count;
    int cells[64];
};
struct EmitterRange {
    int tileCount;
    int lightCount;
    int probeCount;  // first 3^3 tiles cover the shorter 16-block probe rays
    int starts[125]; // first rank << 9 | tile index, empty tiles omitted
};

layout(std430, binding = 1) buffer MacroEmitterBuffer {
    MacroEmitterCell macroCells[32768];
    uvec4 nearbyEmitters[32768];
    EmitterTile emitterTiles[512];
    EmitterRange emitterRanges[512];
};

int emitterTileIndex(ivec3 tile) {
    return tile.x + (tile.y << 3) + (tile.z << 6);
}

// Binary search the compact prefix table. rank is in [0, lightCount).
int activeMacroCell(int region, int rank) {
    int lo = 0, hi = emitterRanges[region].tileCount;
    while (hi - lo > 1) {
        int mid = (lo + hi) >> 1;
        if ((emitterRanges[region].starts[mid] >> 9) <= rank) lo = mid;
        else hi = mid;
    }
    int entry = emitterRanges[region].starts[lo];
    return emitterTiles[entry & 511].cells[rank - (entry >> 9)];
}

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
//       220..250 / 255 : partial block shape (see voxel_shapes.glsl)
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

    if (blockId >= 10100 && blockId < 10200) {
        int shape = (blockId - 10100) % 20;
        if (shape >= 10 && shape <= 13) outAlbedoOcc.rgb = packVoxelArms(safeAlb, 0);
        outAlbedoOcc.a = float(220 + shape) / 255.0;
        return;
    }
    if (blockId >= 10200 && blockId <= 10207) {
        outAlbedoOcc.a = float(246 + (blockId - 10200) % 4) / 255.0;
        return;
    }
    if (blockId >= 10210 && blockId <= 10216) {
        outAlbedoOcc.a = float(239 + blockId - 10210) / 255.0;
        return;
    }
    // Shade the visible cutout texels in the G-buffer, but never turn an
    // entire web, ladder or grille into an opaque cube in the light volume.
    if (blockId == 10002 || blockId == 10003 || blockId == 10030 || blockId == 10031) {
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
    // A clear pane's tile centre may be transparent black.
    if (blockId == 10032) {
        outAlbedoOcc = vec4(0.96, 0.98, 1.0, 0.26);
        return;
    }
    // Tinted glass is visually translucent but blocks 100% of light.
    if (blockId == 10035) {
        outAlbedoOcc = vec4(safeAlb, 0.85);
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
    if (blockId == 10034) {
        outAlbedoOcc = vec4(0.10, 0.11, 0.12, 250.0 / 255.0);
        outEmitRad = vec4(vec3(1.0, 0.34, 0.04) * (7.0 * emMul), 0.375);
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
    if (blockId == 10033) {
        // Four waterlogged pickles emit level 15 but never fill the voxel.
        float level = blockLightAttr > 0.0 ? saturate(blockLightAttr / 15.0) : 0.4;
        vec3 aqua = vec3(0.52, 0.94, 1.0);
        outAlbedoOcc = vec4(aqua, 0.18);
        outEmitRad = vec4(aqua * (level * 12.2 * emMul), mix(0.32, 0.46, level));
        return;
    }
    if (blockId == 10023) {
        // Sea Lantern / Beacon / Conduit
        bool isFull = (blockLightAttr >= 14.0);
        outAlbedoOcc = vec4(vec3(0.52, 0.94, 1.00), isFull ? 1.00 : 0.45);
        outEmitRad   = vec4(vec3(0.52, 0.94, 1.00) * ((isFull ? 12.0 : 12.2) * emMul), isFull ? 1.00 : 0.48);
        return;
    }
    if (blockId == 10029) {
        // Every copper torch/lantern face must write the same colour and radius.
        vec3 copper = vec3(0.24, 1.00, 0.50);
        outAlbedoOcc = vec4(copper, 0.45);
        outEmitRad = vec4(copper * (12.8 * emMul), 0.42);
        return;
    }
    if (blockId == 10024) {
        // Verdant Froglight / Glow Lichen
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
        } else if (blockLightAttr < 0.5) {
            // Chorus flower (vanilla light level 0): delicate restrained ivory-silver bloom glow
            // so outer End chorus forests stay serene instead of flooding islands with neon violet
            vec3 bloomCol = mix(vec3(0.76, 0.80, 0.94), hotHue, 0.22);
            outAlbedoOcc = vec4(clamp(safeAlb, vec3(0.0), vec3(1.0)), 0.45);
            outEmitRad   = vec4(bloomCol * (1.15 * emMul), 0.38);
        } else {
            // Amethyst cluster / buds
            float power = (blockLightAttr >= 4.5 || maxOf(hotSampleLin) > 0.35) ? 13.2 : 8.8;
            outAlbedoOcc = vec4(clamp(violet, vec3(0.0), vec3(1.0)), 0.45);
            outEmitRad   = vec4(violet * (power * emMul), 0.55);
        }
        return;
    }
    if (blockId == 10026) {
        // Pearlescent Froglight (15) / End Rod (14) / Trial Spawner / Vault
        bool isFull   = (blockLightAttr >= 14.5);
        bool isEndRod = (blockLightAttr >= 13.5 && blockLightAttr < 14.5);
        if (isEndRod) {
            // End Rod: slim luminous orbital ivory-white starlight emitter (never full cube, zero purple cast)
            vec3 rodCol = mix(vec3(0.96, 0.97, 1.00), hotHue, 0.22);
            outAlbedoOcc = vec4(clamp(rodCol, vec3(0.0), vec3(1.0)), 0.45);
            outEmitRad   = vec4(rodCol * (12.2 * emMul), 0.38);
        } else {
            vec3 col = mix(vec3(1.00, 0.86, 0.92), hotHue, 0.45);
            outAlbedoOcc = vec4(clamp(col, vec3(0.0), vec3(1.0)), isFull ? 1.00 : 0.45);
            outEmitRad   = vec4(col * ((isFull ? 9.5 : 12.8) * emMul), isFull ? 1.00 : 0.40);
        }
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
#ifdef DIMENSION_END
        outAlbedoOcc = vec4(vec3(0.18, 0.38, 0.56), 1.00);
        outEmitRad   = vec4(vec3(0.36, 0.68, 0.94) * (7.2 * emMul), 1.00);
#else
        outAlbedoOcc = vec4(vec3(0.32, 0.14, 0.65), 1.00);
        outEmitRad   = vec4(vec3(0.45, 0.22, 0.96) * (8.0 * emMul), 1.00);
#endif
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

bool isEmissiveBlockId(int id) {
    return (id >= 10008 && id <= 10010) || (id >= 10016 && id <= 10029)
        || id == 10033 || id == 10034;
}

// Recover multipart fire at vertex time, including shadow-only/offscreen
// geometry. The light attribute is independent of neighbouring light levels.
int resolveEmissiveBlockId(int id, float light, sampler2D atlas, vec2 mid, vec2 halfSize) {
    if (id > 0 || light < 2.0) return id;
    int flame = emittingFireSprite(atlas, mid, halfSize);
    if (flame == MAT_FIRE) return 10017;
    if (flame == MAT_SOUL_FIRE) return 10018;
    return id;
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

    float blockLightAttr = max(midBlock.w, 0.0);
    if (blockLightAttr > 15.5) blockLightAttr *= (1.0 / 16.0);

    // Non-occluding cutouts and fixed-colour lights need no atlas taps.
    if (blockId == 10001 || blockId == 10002 || blockId == 10003 || blockId == 10008
        || (blockId >= 10016 && blockId <= 10019) || (blockId >= 10021 && blockId <= 10023)
        || (blockId >= 10029 && blockId <= 10034)) {
        classifyVoxelBlock(blockId, blockLightAttr, vec3(0.0), vec3(0.0), outAlbOcc, outEmit);
        return;
    }

    vec4 midTex = textureLod(gtex, clamp(midUV, vec2(0.0005), vec2(0.9995)), 0.0);
    vec3 albLin = srgbToLinear(max(midTex.rgb * vertTint, vec3(0.0)));
    bool needHue = blockId == 10009 || blockId == 10010 || blockId == 10020
                || (blockId >= 10024 && blockId <= 10028) || blockLightAttr >= 2.0;
    vec3 hotLin = needHue ? sampleHotSubTileLin(gtex, midUV, halfSize, vertTint) : albLin;
    classifyVoxelBlock(blockId, blockLightAttr, albLin, hotLin, outAlbOcc, outEmit);
    // Preserve unknown full lamps. A cutout with no recognizable flame hue
    // can still contribute its sampled emission without blocking a whole cell.
    if (blockId <= 0 && blockLightAttr >= 2.0 && midTex.a < 0.12) {
        outAlbOcc.a = 0.45;
        outEmit.a = 0.40;
    }
}

// Advance one axis with the same Z/Y/X tie order for every voxel ray.
// Selecting a mask keeps neighbouring pixels on the same loop path.
float stepVoxel(inout ivec3 vc, inout vec3 tMax, ivec3 stepDir, vec3 invDir) {
    float t = min(tMax.x, min(tMax.y, tMax.z));
    bool z = tMax.z == t;
    bool y = !z && tMax.y == t;
    ivec3 axis = ivec3(!y && !z, y, z);
    vc += axis * stepDir;
    tMax += vec3(axis) * invDir;
    return t;
}

// ------------------------------------------------------------------------------
// Exact 3D Amanatides-Woo DDA Shadow Ray
// Returns colored RGB transmittance (vec3(0) if blocked by solid opaque voxel)
// ------------------------------------------------------------------------------
vec3 glassTransmission(vec3 tint) {
    return mix(vec3(1.0), clamp(tint * 1.45, vec3(0.04), vec3(0.98)), 0.80);
}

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
    // A ray can start in the open half of a stair, or inside a pane
    // touching the receiver. Never let a ray embedded in a full solid wall
    // escape out the opposite face into another room.
    if (inVoxelBounds(vc)) {
        vec4 first = texelFetch(voxelAlbedoTex, vc, 0);
        if (first.a >= 0.72) {
            if (!partialVoxel(first.a)) {
                return (vc == targetVC && first.a > 0.99) ? trans : vec3(0.0);
            }
            if (hitsVoxelShape(first, originV - vec3(vc), vec3(stepDir) * invDir, maxDist))
                return vec3(0.0);
        }
        if (vc == targetVC) return trans;
        if (first.a >= 0.20 && first.a < 0.42) trans *= glassTransmission(first.rgb);
        else if (first.a > 0.10 && first.a < 0.20) trans *= vec3(0.88, 0.95, 0.99);
    }
    float t = 0.0;
    const int MAX_SHADOW_STEPS = 72;

    for (int i = 0; i < MAX_SHADOW_STEPS; i++) {
        t = stepVoxel(vc, tMax, stepDir, invDir);

        if (t >= maxDist || !inVoxelBounds(vc)) break;
        vec4 vox = texelFetch(voxelAlbedoTex, vc, 0);
        float occ = vox.a;
        // An emitter may occupy its target voxel, but a handheld source
        // can also sit in the empty part of a non-emitting stair.
        if (vc == targetVC && isLavaCauldron(occ))
            return seesCauldronLava(originV, dir, vc) ? trans : vec3(0.0);
        if (vc == targetVC && !partialVoxel(occ)) return trans;
        if (occ >= 0.72) {
            if (partialVoxel(occ) && !hitsVoxelShape(vox, originV - vec3(vc), vec3(stepDir) * invDir, maxDist)) continue;
            return vec3(0.0);
        } else if (occ >= 0.20 && occ < 0.42) {
            // Stained glass / ice / slime colored transmission
            trans *= glassTransmission(vox.rgb);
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

float emitterRadius(float fill) {
    return clamp(fill * 0.90, 0.32, 0.43);
}

// Shared by opaque receivers and the translucent composite. Work in the same
// camera-relative space and trace only once even with two emissive items.
vec3 heldLightColor(int id1, int val1, int id2, int val2) {
    val1 = max(val1, 0);
    val2 = max(val2, 0);
    float total = float(val1 + val2);
    if (total <= 0.0) return vec3(0.0);
    return (getHeldItemLightColor(id1) * float(val1)
          + getHeldItemLightColor(id2) * float(val2)) / total;
}

vec3 evaluateHeldLight(sampler3D albedoTex, vec3 origin, vec3 feet, vec3 normal,
                       vec3 camera, int id1, int val1, int id2, int val2) {
    float level = min(float(max(val1, val2)) + 0.25 * float(max(min(val1, val2), 0)), 15.0);
    if (level < 0.5) return vec3(0.0);
    vec3 source = vec3(0.0, -0.15, 0.0);
    vec3 delta = source - feet;
    float d2 = dot(delta, delta);
    float radius = level * 1.15;
    if (d2 >= radius * radius || d2 < 0.0025) return vec3(0.0);
    float dist = sqrt(d2);
    float cosine = saturate(dot(normal, delta / dist) * 0.82 + 0.18);
    if (cosine <= 0.0) return vec3(0.0);
    vec3 target = feetToVoxelPos(source, camera);
    vec3 visibility = traceVoxelShadowRay(albedoTex, origin, target, ivec3(floor(target)));
    float falloff = sq(saturate(1.0 - d2 / sq(radius))) / (1.0 + d2 * 0.32);
    return heldLightColor(id1, val1, id2, val2) * visibility
         * (level / 15.0 * cosine * falloff * 5.5 * float(EMISSIVE_INTENSITY) * float(RT_COLORED_LIGHT_STRENGTH));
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

// Integrate nearby emitters on the receiver's side of a floor or wall.
// Fade to hemisphere sampling before the edge of the 3x3 neighbourhood.
float localEmitterWeight(vec3 delta) {
    return 1.0 - smoothstep(1.05, 1.5, maxOf(abs(delta)));
}

vec3 localEmitterLight(sampler3D albedoTex, sampler3D emitTex, vec3 origin, vec3 normal, ivec3 axis) {
    ivec3 base = ivec3(floor(origin));
    vec3 light = vec3(0.0);
    for (int i = 0; i < 9; ++i) {
        ivec3 cell = base + (i % 3 - 1) * axis.yzx + (i / 3 - 1) * axis.zxy;
        if (!inVoxelBounds(cell)) continue;
        vec4 em = texelFetch(emitTex, cell, 0);
        if (em.a <= 0.01 || texelFetch(albedoTex, cell, 0).a >= 0.72) continue;
        vec3 center = vec3(cell) + 0.5;
        vec3 delta = center - origin;
        float radius = emitterRadius(em.a);
        float d2 = dot(delta, delta);
        // Finite source: round off the hotspot and keep a soft shoulder on
        // grazing walls instead of jumping to full flux inside the emitter.
        float cosTheta = dot(normal, delta) * inversesqrt(max(d2, 1e-6));
        float facing = 0.78 * saturate(cosTheta) + 0.22 * smoothstep(-0.12, 0.24, cosTheta);
        facing = mix(1.0, facing, smoothstep(0.0, sq(radius), d2));
        float coverage = facing * sq(radius) / (d2 + 0.85 * sq(radius));
        float weight = localEmitterWeight(delta) * coverage;
        if (weight <= 0.0) continue;
        // Even adjacent lamps can be behind a riser or a pane in the first cell.
        vec3 visibility = vec3(1.0);
        if (cell != base)
            visibility = traceVoxelShadowRay(albedoTex, origin, center, cell);
        light += em.rgb * visibility * weight;
    }
    return light;
}

// RGBA16F stores integers through 2048 exactly. A surface tag packs its
// occupancy byte and three visibility bits (one light-facing side per axis).
// Negative tags still identify emitters. Never feed directional sunlight
// back into the temporally accumulated RGB bounce.
float cachedOccupancy(float tag) {
    return tag < 0.0 ? tag : mod(tag, 256.0) / 255.0;
}

// Per-face directional HDR cache (384x256x128 r32ui, RGB9E5) keeps opposite
// faces of 1-block-thick walls, floors and ceilings completely isolated.
int voxelFaceIndex(ivec3 face) {
    if (face.x != 0) return face.x > 0 ? 0 : 1;
    if (face.y != 0) return face.y > 0 ? 2 : 3;
    return face.z >= 0 ? 4 : 5;
}

ivec3 voxelFaceCoord(ivec3 vc, int face) {
    return ivec3(vc.x * 3 + (face % 3), vc.y * 2 + (face / 3), vc.z);
}

uint packVoxelRGB9E5(vec3 rgb) {
    vec3 c = clamp(max(rgb, vec3(0.0)), vec3(0.0), vec3(65000.0));
    float maxC = max(c.r, max(c.g, c.b));
    if (maxC < 1e-6) return 0u;
    int expShared = clamp(int(floor(log2(maxC))) + 16, 0, 31);
    float denom = exp2(float(expShared - 24));
    if (maxC / denom >= 511.5 && expShared < 31) {
        expShared += 1;
        denom *= 2.0;
    }
    uvec3 m = min(uvec3(round(c / denom)), uvec3(511u));
    return m.r | (m.g << 9u) | (m.b << 18u) | (uint(expShared) << 27u);
}

vec3 unpackVoxelRGB9E5(uint p) {
    if (p == 0u) return vec3(0.0);
    int expShared = int(p >> 27u);
    float scale = exp2(float(expShared - 24));
    vec3 m = vec3(p & 511u, (p >> 9u) & 511u, (p >> 18u) & 511u);
    return m * scale;
}

// Recover a valid voxel ray origin when depth precision or a 90-degree corner
// seam places vPos + worldGeoN * baseOffset inside an adjacent solid wall.
// Stepping toward the camera always moves into the visible room.
vec3 resolveVoxelRayOrigin(
    sampler3D voxelAlbedoTex,
    vec3 feetPos,
    vec3 camPos,
    vec3 worldGeoN,
    float baseOffset,
    out vec4 outFirst
) {
    vec3 vPos = feetToVoxelPos(feetPos, camPos);
    vec3 originV = vPos + worldGeoN * baseOffset;
    ivec3 vc = ivec3(floor(originV));
    outFirst = inVoxelBounds(vc) ? texelFetch(voxelAlbedoTex, vc, 0) : vec4(0.0);
    if (outFirst.a < 0.72 || partialVoxel(outFirst.a)) return originV;

    vec3 toCam = safeNormalize(-feetPos);
    const vec2 tries[4] = vec2[4](
        vec2(0.06, 0.08),
        vec2(0.18, 0.00),
        vec2(0.10, 0.16),
        vec2(0.18, 0.18)
    );
    for (int i = 0; i < 4; ++i) {
        vec3 cand = vPos + worldGeoN * tries[i].x + toCam * tries[i].y;
        ivec3 cvc = ivec3(floor(cand));
        if (!inVoxelBounds(cvc)) continue;
        vec4 cell = texelFetch(voxelAlbedoTex, cvc, 0);
        if (cell.a < 0.72 || partialVoxel(cell.a)) {
            outFirst = cell;
            return cand;
        }
    }
    return originV;
}

vec3 voxelSurfaceRadiance(vec3 bounceRGB, float tag, vec3 albedo, ivec3 face,
                          vec3 lightDir, vec3 directColor) {
    vec3 light = max(bounceRGB, vec3(0.0));
#ifdef RT_GI
#ifndef DIMENSION_NETHER
    int axis = face.x != 0 ? 1 : (face.y != 0 ? 2 : 4);
    if (tag >= 256.0 && ((int(tag) >> 8) & axis) != 0) {
        float cosine = max(dot(vec3(face), lightDir), 0.0);
        light += min(albedo, vec3(0.8)) * directColor * cosine
               * (0.55 * INV_PI * float(RT_BOUNCE_STRENGTH) * 2.2);
    }
#endif
#endif
    return light;
}

vec3 voxelSurfaceRadiance(vec4 cached, vec3 albedo, ivec3 face,
                          vec3 lightDir, vec3 directColor) {
    return voxelSurfaceRadiance(cached.rgb, cached.a, albedo, face, lightDir, directColor);
}

// ------------------------------------------------------------------------------
// Exact 3D Amanatides-Woo DDA Hemisphere Path-Trace Ray
// Collects near direct emitters (wNear), multi-bounce GI, and sky transmittance
// ------------------------------------------------------------------------------
vec3 traceVoxelHemisphereRay(
    sampler3D voxelAlbedoTex,
    sampler3D voxelEmitTex,
    sampler3D voxelIrradTex,
#ifdef VOXEL_USE_FACE_CACHE
    usampler3D voxelFaceTex,
#endif
    vec3 originV,
    vec3 dir,
    int maxSteps,
    bool useBounceCache,
    vec3 lightDir, vec3 directColor,
    ivec3 localAxis,
    vec4 first,
    out bool hitSky,
    out vec3 skyTrans
) {
    hitSky = false;
    skyTrans = vec3(1.0);

    ivec3 vc = ivec3(floor(originV));
    // Starting-cell emission is evaluated once by the caller.
    // Never let a ray embedded in a full solid wall escape out the far face.
    if (first.a >= 0.72 && !partialVoxel(first.a)) {
        return vec3(0.0);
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
    if (partialVoxel(first.a) && hitsVoxelShape(first, originV - vec3(vc), vec3(stepDir) * invDir, 256.0))
        return vec3(0.0);
    if (first.a >= 0.20 && first.a < 0.42) throughput *= glassTransmission(first.rgb);
    else if (first.a > 0.10 && first.a < 0.20) throughput *= vec3(0.88, 0.95, 0.99);
    vec3 radiance   = vec3(0.0);
    float t = 0.0;

    for (int i = 0; i < maxSteps; i++) {
        ivec3 previous = vc;
        t = stepVoxel(vc, tMax, stepDir, invDir);

        if (!inVoxelBounds(vc)) {
            hitSky = true;
            skyTrans = throughput;
            return radiance;
        }

        vec4 vox = texelFetch(voxelAlbedoTex, vc, 0);
        float occ = vox.a;
        if (occ <= 0.0) continue;
        if (partialVoxel(occ) && !hitsVoxelShape(vox, originV - vec3(vc), vec3(stepDir) * invDir, 256.0)) continue;
        vec4 em = texelFetch(voxelEmitTex, vc, 0);

        // Direct emitter hit paired cleanly with far-field RIS NEE (wNear + wFar == 1.0)
        if (em.a > 0.01 && (!isLavaCauldron(occ) || seesCauldronLava(originV, dir, vc))) {
            if (occ >= 0.72) {
                float wNear = 1.0 - smoothstep(3.0, 5.0, t);
                radiance += em.rgb * throughput * wNear;
                return radiance;
            } else {
                float rad = emitterRadius(em.a);
                float tHit;
                if (rayHitsEmitterSphere(originV, dir, vec3(vc) + 0.5, rad, tHit)) {
                    float wNear = 1.0 - smoothstep(3.0, 5.0, tHit);
                    vec3 delta = vec3(vc) + 0.5 - originV;
                    bool sameLayer = dot(vec3(localAxis), vec3(vc) - floor(originV)) == 0.0;
                    float local = sameLayer ? localEmitterWeight(delta) : 0.0;
                    radiance += em.rgb * throughput * (wNear * (1.0 - local));
                    return radiance;
                }
            }
        }

        if (occ >= 0.72) {
            // Opaque surface hit: gather multi-bounce cached radiance for THIS face only
            if (useBounceCache) {
                ivec3 hitFace = previous - vc;
                vec4 cached = texelFetch(voxelIrradTex, vc, 0);
#ifdef VOXEL_USE_FACE_CACHE
                vec3 faceRGB = unpackVoxelRGB9E5(texelFetch(voxelFaceTex, voxelFaceCoord(vc, voxelFaceIndex(hitFace)), 0).r);
                vec3 bounce = voxelSurfaceRadiance(faceRGB, cached.a, vox.rgb, hitFace, lightDir, directColor);
#else
                vec3 bounce = voxelSurfaceRadiance(cached, vox.rgb, hitFace, lightDir, directColor);
#endif
                radiance += bounce * throughput;
            }
            return radiance;
        } else if (occ >= 0.20 && occ < 0.42) {
            throughput *= glassTransmission(vox.rgb);
            if (maxOf(throughput) < 0.02) return radiance;
        } else if (occ > 0.10 && occ < 0.20) {
            throughput *= vec3(0.88, 0.95, 0.99);
        } else if (occ >= 0.48 && occ < 0.65) {
            if (useBounceCache) {
#ifdef VOXEL_USE_FACE_CACHE
                vec3 leafRGB = unpackVoxelRGB9E5(texelFetch(voxelFaceTex, voxelFaceCoord(vc, voxelFaceIndex(previous - vc)), 0).r);
                radiance += leafRGB * throughput * 0.28;
#else
                radiance += max(texelFetch(voxelIrradTex, vc, 0).rgb, vec3(0.0)) * throughput * 0.28;
#endif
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
#ifdef VOXEL_USE_FACE_CACHE
    usampler3D voxelFaceTex,
#endif
    vec3 originV,
    vec3 dir,
    int maxSteps,
    vec3 lightDir, vec3 directColor
) {
    ivec3 vc = ivec3(floor(originV));
    if (!inVoxelBounds(vc)) return vec4(0.0);
    vec4 first = texelFetch(voxelAlbedoTex, vc, 0);
    if (first.a >= 0.72 && !partialVoxel(first.a)) return vec4(0.0);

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

    if (partialVoxel(first.a) && hitsVoxelShape(first, originV - vec3(vc), vec3(stepDir) * invDir, 256.0)) {
#ifdef VOXEL_USE_FACE_CACHE
        vec3 ad = abs(dir);
        ivec3 hitFace = ad.y >= max(ad.x, ad.z) ? ivec3(0, dir.y > 0.0 ? -1 : 1, 0)
                      : ad.x >= ad.z ? ivec3(dir.x > 0.0 ? -1 : 1, 0, 0)
                      : ivec3(0, 0, dir.z > 0.0 ? -1 : 1);
        vec3 faceRGB = unpackVoxelRGB9E5(texelFetch(voxelFaceTex, voxelFaceCoord(vc, voxelFaceIndex(hitFace)), 0).r);
        return vec4(faceRGB, 1.0);
#else
        return vec4(max(texelFetch(voxelIrradTex, vc, 0).rgb, vec3(0.0)), 1.0);
#endif
    }
    vec3 throughput = vec3(1.0);
    for (int i = 0; i < maxSteps; i++) {
        ivec3 previous = vc;
        stepVoxel(vc, tMax, stepDir, invDir);

        if (!inVoxelBounds(vc)) return vec4(0.0);

        vec4 vox = texelFetch(voxelAlbedoTex, vc, 0);
        float occ = vox.a;
        if (occ <= 0.0) continue;
        if (partialVoxel(occ) && !hitsVoxelShape(vox, originV - vec3(vc), vec3(stepDir) * invDir, 256.0)) continue;
        vec4 em = texelFetch(voxelEmitTex, vc, 0);
        float conf = 1.0 - smoothstep(float(maxSteps) * 0.55, float(maxSteps), float(i));
        if (em.a > 0.01 && (!isLavaCauldron(occ) || seesCauldronLava(originV, dir, vc))) {
            // Specular rays must miss the empty corners of a torch voxel.
            float tHit;
            if (occ >= 0.72 || rayHitsEmitterSphere(originV, dir, vec3(vc) + 0.5, emitterRadius(em.a), tHit))
                return vec4(clamp(em.rgb * throughput, vec3(0.0), vec3(24.0)), conf);
        }

        if (occ >= 0.72) {
            ivec3 hitFace = previous - vc;
            vec4 cached = texelFetch(voxelIrradTex, vc, 0);
#ifdef VOXEL_USE_FACE_CACHE
            vec3 faceRGB = unpackVoxelRGB9E5(texelFetch(voxelFaceTex, voxelFaceCoord(vc, voxelFaceIndex(hitFace)), 0).r);
            vec3 rad = voxelSurfaceRadiance(faceRGB, cached.a, vox.rgb, hitFace, lightDir, directColor) * 1.15;
#else
            vec3 rad = voxelSurfaceRadiance(cached, vox.rgb, hitFace, lightDir, directColor) * 1.15;
#endif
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
bool isSolidProbeBlocker(float tag) {
    return tag >= 0.0 && cachedOccupancy(tag) >= 0.72;
}

vec3 sampleVoxelColoredProbe(
    sampler3D voxelEmitTex,
    sampler3D voxelIrradTex,
    vec3 feetPos,
    vec3 camPos
) {
    // Interpolate at voxel centres while rejecting solid wall cells and
    // diagonal corners behind solid walls so translucent surfaces & hand
    // never bleed light from emitters on the other side of a 1-block wall.
    vec3 vPos = feetToVoxelPos(feetPos, camPos);
    vec3 p = vPos - 0.5;
    ivec3 base = ivec3(floor(p));
    if (!inVoxelBounds(base) || !inVoxelBounds(base + 1)) return vec3(0.0);
    vec3 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);

    vec4 corners[8];
    for (int i = 0; i < 8; ++i) {
        ivec3 corner = (ivec3(i) >> ivec3(0, 1, 2)) & 1;
        corners[i] = texelFetch(voxelIrradTex, base + corner, 0);
    }

    ivec3 home = clamp(ivec3(floor(vPos)) - base, ivec3(0), ivec3(1));
    int homeIdx = home.x | (home.y << 1) | (home.z << 2);
    if (isSolidProbeBlocker(corners[homeIdx].a)) {
        float bestW = -1.0;
        for (int i = 0; i < 8; ++i) {
            if (isSolidProbeBlocker(corners[i].a)) continue;
            ivec3 c = (ivec3(i) >> ivec3(0, 1, 2)) & 1;
            vec3 wv = mix(1.0 - f, f, vec3(c));
            float w = wv.x * wv.y * wv.z;
            if (w > bestW) {
                bestW = w;
                home = c;
                homeIdx = i;
            }
        }
        if (bestW < 0.0) return vec3(0.0);
    }

    vec3 probeAccum = vec3(0.0);
    float validWeight = 0.0;
    vec3 emitAccum = vec3(0.0);
    for (int i = 0; i < 8; ++i) {
        ivec3 corner = (ivec3(i) >> ivec3(0, 1, 2)) & 1;
        ivec3 diff = abs(corner - home);
        int dist = diff.x + diff.y + diff.z;
        bool connected = true;
        if (dist == 2) {
            int m1 = diff.x != 0 ? (homeIdx ^ 1) : (homeIdx ^ 2);
            int m2 = diff.z != 0 ? (homeIdx ^ 4) : (homeIdx ^ 2);
            connected = !isSolidProbeBlocker(corners[m1].a) || !isSolidProbeBlocker(corners[m2].a);
        } else if (dist == 3) {
            int mx = homeIdx ^ 1;
            int my = homeIdx ^ 2;
            int mz = homeIdx ^ 4;
            bool openX = !isSolidProbeBlocker(corners[mx].a)
                      && (!isSolidProbeBlocker(corners[mx ^ 2].a) || !isSolidProbeBlocker(corners[mx ^ 4].a));
            bool openY = !isSolidProbeBlocker(corners[my].a)
                      && (!isSolidProbeBlocker(corners[my ^ 1].a) || !isSolidProbeBlocker(corners[my ^ 4].a));
            bool openZ = !isSolidProbeBlocker(corners[mz].a)
                      && (!isSolidProbeBlocker(corners[mz ^ 1].a) || !isSolidProbeBlocker(corners[mz ^ 2].a));
            connected = openX || openY || openZ;
        }
        if (!connected) continue;

        vec4 cached = corners[i];
        vec3 wv = mix(1.0 - f, f, vec3(corner));
        float w = wv.x * wv.y * wv.z;
        if (cached.a < 0.0) {
            vec3 d = p - vec3(base + corner);
            float falloff = sq(saturate(1.0 - dot(d, d)));
            vec4 em = texelFetch(voxelEmitTex, base + corner, 0);
            emitAccum += em.rgb * (0.20 * em.a * falloff);
            validWeight += w;
        } else if (cachedOccupancy(cached.a) < 0.45) {
            probeAccum += max(cached.rgb, vec3(0.0)) * w;
            validWeight += w;
        }
    }
    vec3 accum = emitAccum + (validWeight > 1e-4 ? (probeAccum / validWeight) : vec3(0.0));
    return accum * float(RT_COLORED_LIGHT_STRENGTH);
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
struct LightReservoir {
    vec3 position;
    vec3 chroma;
    float weight;
};

// Use the same target function in both proposals. Storing normalized colour
// cancels the selected light's pHat without clipping its inverse probability.
void offerEmitter(inout LightReservoir reservoir, MacroEmitterCell cell,
                  vec3 origin, vec3 normal, bool inner, float scale, float randomValue) {
    vec3 delta = cell.centroidAndCnt.xyz - origin;
    float d2 = dot(delta, delta);
    if (d2 <= 9.0 || d2 >= 1024.0) return;
    float dist = sqrt(d2);
    float cosine = max(dot(normal, delta) / dist, 0.0);
    // Every centroid within 8 blocks is guaranteed to be in the 5^3 mask.
    float outer = smoothstep(6.0, 8.0, maxOf(abs(delta)));
    float share = inner ? 1.0 - outer : outer;
    float falloff = smoothstep(3.0, 5.0, dist) * (1.0 - smoothstep(26.0, 32.0, dist));
    float power = luminance(cell.fluxAndWeight.rgb);
    float weight = power * cosine * falloff * share * scale / (d2 + 1.2);
    if (weight <= 0.0) return;
    reservoir.weight += weight;
    if (randomValue * reservoir.weight < weight) {
        reservoir.position = cell.centroidAndCnt.xyz;
        reservoir.chroma = cell.fluxAndWeight.rgb / power;
    }
}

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
#ifdef VOXEL_USE_FACE_CACHE
    usampler3D voxelFaceTex,
#endif
    vec3 feetPos,
    vec3 camPos,
    vec3 worldSurfN,
    vec3 worldGeoN,
    bool reducedBudget,
    float skyLightHint,
    vec3 skyZenith,
    vec3 skyHorizon,
    vec3 lightDir, vec3 directColor,
    int heldId1,
    int heldVal1,
    int heldId2,
    int heldVal2,
    vec2 pixelCoord,
    int frameCounter,
    out float outSkyRTVis,
    out vec3 outLocalLight
) {
    outSkyRTVis = 0.0;
    outLocalLight = vec3(0.0);
    vec4 first;
    vec3 originV = resolveVoxelRayOrigin(voxelAlbedoTex, feetPos, camPos, worldGeoN, 0.06, first);
    ivec3 startVC = ivec3(floor(originV));
    if (!inVoxelBounds(startVC)) {
#ifdef DIMENSION_END
        outSkyRTVis = 1.0;
#else
        outSkyRTVis = skyLightHint;
#endif
        return vec3(0.0);
    }

    // Independent pixel rotations avoid the diagonal bands from two translated
    // copies of IGN. Advance both dimensions even when TAA is disabled.
    vec2 rotation = fract(hash22(pixelCoord) + float(frameCounter & 255) * vec2(0.75487767, 0.56984029));
    float seedA = rotation.x;
    float seedB = rotation.y;

    // --------------------------------------------------------------------------
    // Stream A: Stratified Cosine-Weighted Hemisphere DDA
    // --------------------------------------------------------------------------
#ifdef RT_GI
    const bool useBounceCache = true;
#else
    const bool useBounceCache = false;
#endif
    // Direct visibility is independent of this indirect sampling budget.
    int hemiSamples = reducedBudget ? RT_SAMPLES / 2 : RT_SAMPLES;
    const int MAX_STEPS = RT_MAX_STEPS;
    ivec3 centerMC = startVC / 4;
    uvec4 nearby = nearbyEmitters[macroCellIndex(centerMC)];
    bool hasNearby = any(notEqual(nearby, uvec4(0u)));
    vec4 startEm = hasNearby ? texelFetch(voxelEmitTex, startVC, 0) : vec4(0.0);
    if (isLavaCauldron(first.a)) startEm = vec4(0.0);
    bool stuckSolid = first.a >= 0.72 && !partialVoxel(first.a);
    bool solidEmitter = startEm.a > 0.01 && first.a >= 0.72;
    vec3 n = abs(worldGeoN);
    ivec3 axis = n.y >= max(n.x, n.z) ? ivec3(0, 1, 0)
               : n.x >= n.z ? ivec3(1, 0, 0) : ivec3(0, 0, 1);
    vec3 nearLight = vec3(0.0);
    if (hasNearby) {
        if (solidEmitter) nearLight = startEm.rgb;
        else if (!stuckSolid) nearLight = localEmitterLight(voxelAlbedoTex, voxelEmitTex, originV, worldSurfN, axis);
    }

    vec3 hemiAccum = vec3(0.0);
    vec3 skyAccum  = vec3(0.0);
    float skyVisAccum = 0.0;

#ifdef DIMENSION_END
    float hemiSkyGate = 1.0;
#else
    float hemiSkyGate = smoothstep(0.0, 0.08, skyLightHint);
#endif

    for (int s = 0; s < hemiSamples && !solidEmitter && !stuckSolid; s++) {
        float u1 = fract(seedA + (float(s) + 0.5) / float(hemiSamples));
        float u2 = fract(seedB + float(s) * 0.61803398875);
        vec3 rayDir = sampleCosineHemisphere(vec2(u1, u2), worldSurfN);
        // Guard against bump normal dipping ray below geometric surface plane
        float aboveGeo = dot(rayDir, worldGeoN);
        if (aboveGeo < 0.04) {
            rayDir = safeNormalize(rayDir + worldGeoN * (0.04 - aboveGeo));
        }

        // The analytic source still occludes the sky and surfaces behind it.
        if (startEm.a > 0.01) {
            float tHit;
            if (rayHitsEmitterSphere(originV, rayDir, vec3(startVC) + 0.5, emitterRadius(startEm.a), tHit)) continue;
        }
        bool hitSky = false;
        vec3 skyTrans = vec3(1.0);
        vec3 rayRad = traceVoxelHemisphereRay(
            voxelAlbedoTex, voxelEmitTex, voxelIrradTex,
#ifdef VOXEL_USE_FACE_CACHE
            voxelFaceTex,
#endif
            originV, rayDir, MAX_STEPS, useBounceCache,
            lightDir, directColor * hemiSkyGate, axis, first, hitSky, skyTrans
        );
        hemiAccum += rayRad;

        if (hitSky) {
#ifdef DIMENSION_NETHER
            // Tiny deep volcanic cavern residual glow for escaping rays
            skyAccum += vec3(0.008, 0.003, 0.005) * float(NETHER_BRIGHTNESS) * skyTrans;
#elif defined(DIMENSION_END)
            // Deep-space orbital sky fill & true RT sky visibility (even though MC End has skyLight == 0)
            vec3 sCol = mix(skyHorizon, skyZenith, safePow(saturate(rayDir.y), 0.72));
            skyAccum += sCol * skyTrans;
            skyVisAccum += luminance(skyTrans);
#else
            if (hemiSkyGate > 0.001) {
                vec3 sCol = mix(skyHorizon, skyZenith, safePow(saturate(rayDir.y), 0.72));
                skyAccum += sCol * skyTrans * hemiSkyGate;
                skyVisAccum += luminance(skyTrans) * hemiSkyGate;
            }
#endif
        }
    }

    float invHemi = 1.0 / float(hemiSamples);
    outLocalLight = nearLight * float(RT_BOUNCE_STRENGTH) * float(RT_COLORED_LIGHT_STRENGTH);
    vec3 totalIrrad = (hemiAccum * float(RT_BOUNCE_STRENGTH) + skyAccum * 0.35) * invHemi;
    outSkyRTVis = saturate(skyVisAccum * invHemi);

    // --------------------------------------------------------------------------
    // Stream B: complementary deterministic and stratified active-light proposals.
    const int NEE_COUNT = RT_NEE_SAMPLES;
    LightReservoir reservoirs[NEE_COUNT];
    for (int k = 0; k < NEE_COUNT; k++)
        reservoirs[k] = LightReservoir(vec3(0.0), vec3(0.0), 0.0);

    vec2 randomSeed = rotation * 127.0;
    for (int group = 0; group < 4; ++group) {
        uint bits = nearby[group];
        while (bits != 0u) {
            int i = group * 32 + findLSB(bits);
            bits &= bits - 1u;
            ivec3 mc = centerMC + ivec3(i % 5, (i / 5) % 5, i / 25) - 2;
            int idx = macroCellIndex(mc);
            int slot = int(fract(hash13(vec3(mc)) + seedA) * float(NEE_COUNT));
            offerEmitter(reservoirs[slot], macroCells[idx], originV, worldSurfN,
                         true, 1.0, hash13(vec3(randomSeed, float(i))));
        }
    }

    // Enumerate sparse lists exactly. Dense lists get one sample per equal
    // stratum with inverse inclusion probability N/K, including near entries
    // whose contribution is already partially or fully covered by the mask.
    int region = emitterTileIndex(centerMC / 4);
    int count = emitterRanges[region].lightCount;
    int samples = min(count, min(24, RT_NEE_SAMPLES * 3));
    float stride = float(count) / float(max(samples, 1));
    for (int i = 0; i < samples; ++i) {
        int rank = min(int((float(i) + seedB) * stride), count - 1);
        int idx = activeMacroCell(region, rank);
        offerEmitter(reservoirs[i % NEE_COUNT], macroCells[idx], originV, worldSurfN,
                     false, stride, hash13(vec3(randomSeed, float(i + 125))));
    }

    vec3 neeAccum = vec3(0.0);
    for (int k = 0; k < NEE_COUNT && !stuckSolid; k++) {
        LightReservoir r = reservoirs[k];
        if (r.weight <= 0.0) continue;
        ivec3 targetVC = ivec3(floor(r.position));
        vec3 jit = hash33(vec3(pixelCoord + float(k) * 7.3, float(frameCounter & 31))) - 0.5;
        // Keep shadow ray jitter strictly inside the emitter voxel so it can
        // never jump across a wall face or above a lava cauldron's iron rim.
        vec3 targetV = clamp(r.position + jit * 0.72, vec3(targetVC) + 0.06, vec3(targetVC) + 0.94);
        if (inVoxelBounds(targetVC) && isLavaCauldron(texelFetch(voxelAlbedoTex, targetVC, 0).a)) {
            targetV.xz = clamp(targetV.xz, vec2(targetVC.xz) + 0.16, vec2(targetVC.xz) + 0.84);
            targetV.y = r.position.y;
        }
        vec3 vis = traceVoxelShadowRay(voxelAlbedoTex, originV, targetV, targetVC);
        neeAccum += r.chroma * vis * r.weight;
    }
    totalIrrad += neeAccum;

    // --------------------------------------------------------------------------
    // Stream C: Ray-Traced True Colored Handheld Light
    // --------------------------------------------------------------------------
#ifdef HANDHELD_LIGHT
    // Keep moving light out of the static irradiance history.
    outLocalLight += evaluateHeldLight(voxelAlbedoTex, originV, feetPos, worldSurfN, camPos,
                                       heldId1, heldVal1, heldId2, heldVal2);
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
