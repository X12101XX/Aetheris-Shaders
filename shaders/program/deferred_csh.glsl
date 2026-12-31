// ==============================================================================
// Aetheris Shaders — Deferred Compute Pass 0: 32^3 Macro-Emitter Light Grid
// Aggregates each 4x4x4 voxel block cell into MacroEmitterBuffer (binding = 1)
// and compacts active macro cells within each workgroup.
// ==============================================================================

#define VOXEL_USE_MACRO_SSBO
#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/lighting/voxel.glsl"

layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
const ivec3 workGroups = ivec3(8, 8, 8);

uniform sampler3D voxelEmitTex;
layout(r32ui) readonly uniform uimage3D voxelDetailImg;
layout(rgba8) uniform image3D voxelAlbedoImg;

// One invocation owns each cell here, after all terrain/shadow writes.
void resolveVoxelDetail(ivec3 vc) {
    uint detail = imageLoad(voxelDetailImg, vc).r;
    if (detail == 0u) return;
    vec4 voxel = imageLoad(voxelAlbedoImg, vc);
    int shape = int(round(voxel.a * 255.0)) - 220;
    if (shape >= 10 && shape <= 13) {
        voxel.rgb = packVoxelArms(voxel.rgb, int(detail & 255u));
    } else if (voxel.a == 0.0 && (detail & 256u) != 0u) {
        voxel = vec4(0.45, 0.82, 0.96, 0.18);
    } else {
        return;
    }
    imageStore(voxelAlbedoImg, vc, voxel);
}

shared int activeCount;

void main() {
    ivec3 mc = ivec3(gl_GlobalInvocationID.xyz);
    int tile = emitterTileIndex(ivec3(gl_WorkGroupID));
    if (gl_LocalInvocationIndex == 0u) activeCount = 0;
    barrier();

    ivec3 baseVC = mc * 4;
    vec3  fluxSum = vec3(0.0);
    vec3  posSum  = vec3(0.0);
    float wSum    = 0.0;
    float count   = 0.0;

    for (int z = 0; z < 4; z++) {
        for (int y = 0; y < 4; y++) {
            for (int x = 0; x < 4; x++) {
                ivec3 vc = baseVC + ivec3(x, y, z);
                resolveVoxelDetail(vc);
                vec4 em = texelFetch(voxelEmitTex, vc, 0);
                if (em.a <= 0.005) continue;

                // Match the sphere hit probability of a small emitter. Solid
                // blocks retain the Lambertian area used by the original grid.
                float areaWeight = em.a < 0.72 ? sq(emitterRadius(em.a)) : sq(em.a) * INV_PI;
                float lumW = max(luminance(em.rgb), 0.05) * areaWeight;
                vec3 voxelCenter = vec3(vc) + 0.5;
                if (isLavaCauldron(imageLoad(voxelAlbedoImg, vc).a)) voxelCenter.y += 0.4375;

                fluxSum += max(em.rgb, vec3(0.0)) * areaWeight;
                posSum  += voxelCenter * lumW;
                wSum    += lumW;
                count   += 1.0;
            }
        }
    }

    int idx = macroCellIndex(mc);
    if (wSum > 0.0001) {
        vec3 centroidPos = posSum / wSum;
        ivec3 centroidVC = ivec3(floor(centroidPos));
        // If emitters wrap around a corner or split across a wall inside one
        // 4x4x4 macro cell, their raw average can land inside a solid wall or
        // inside an adjacent dark room. Snap to the nearest actual emitter
        // voxel in this macro cell so shadow rays always terminate on a real
        // light source.
        if (count > 1.5 && (!inVoxelBounds(centroidVC) || texelFetch(voxelEmitTex, centroidVC, 0).a <= 0.005)) {
            vec3 bestPos = centroidPos;
            float bestDist2 = 1e20;
            for (int z = 0; z < 4; z++) {
                for (int y = 0; y < 4; y++) {
                    for (int x = 0; x < 4; x++) {
                        ivec3 vc = baseVC + ivec3(x, y, z);
                        vec4 em = texelFetch(voxelEmitTex, vc, 0);
                        if (em.a <= 0.005) continue;
                        vec3 p = vec3(vc) + 0.5;
                        if (isLavaCauldron(imageLoad(voxelAlbedoImg, vc).a)) p.y += 0.4375;
                        vec3 d = p - centroidPos;
                        float d2 = dot(d, d);
                        if (d2 < bestDist2) {
                            bestDist2 = d2;
                            bestPos = p;
                        }
                    }
                }
            }
            centroidPos = bestPos;
        }
        int slot = atomicAdd(activeCount, 1);
        emitterTiles[tile].cells[slot] = idx;
        macroCells[idx].fluxAndWeight  = vec4(fluxSum, wSum);
        macroCells[idx].centroidAndCnt = vec4(centroidPos, count);
    } else {
        macroCells[idx].fluxAndWeight  = vec4(0.0);
        macroCells[idx].centroidAndCnt = vec4(0.0);
    }
    barrier();
    if (gl_LocalInvocationIndex == 0u) emitterTiles[tile].count = activeCount;
}
