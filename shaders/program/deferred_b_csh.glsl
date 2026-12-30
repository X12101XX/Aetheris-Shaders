// Fill the remaining cache cells after deferred_a publishes the light masks.
// Probe interpolation in the hand, particle and water passes stays O(8).
#define VOXEL_USE_MACRO_SSBO
#include "/lib/lighting/voxel.glsl"

layout(local_size_x = 8, local_size_y = 8, local_size_z = 8) in;
const ivec3 workGroups = ivec3(16, 16, 16);

uniform sampler3D voxelAlbedoTex;
uniform sampler3D voxelEmitTex;
uniform sampler3D voxelIrradATex;
uniform sampler3D voxelIrradBTex;
layout(rgba16f) writeonly uniform image3D voxelIrradAImg;
layout(rgba16f) writeonly uniform image3D voxelIrradBImg;

uniform vec3 cameraPosition;
uniform vec3 previousCameraPosition;
uniform int frameCounter;

vec3 probeLight(int idx, vec3 p, bool inner, float scale) {
    MacroEmitterCell cell = macroCells[idx];
    vec3 target = cell.centroidAndCnt.xyz;
    vec3 delta = target - p;
    float d2 = dot(delta, delta);
    if (d2 >= 256.0) return vec3(0.0);
    float outer = smoothstep(6.0, 8.0, maxOf(abs(delta)));
    float share = inner ? 1.0 - outer : outer;
    if (share <= 0.0) return vec3(0.0);
    vec3 visibility = traceVoxelShadowRay(voxelAlbedoTex, p, target, ivec3(floor(target)));
    float weight = share * (1.0 - smoothstep(144.0, 256.0, d2)) / (d2 + 1.2);
    return cell.fluxAndWeight.rgb * visibility * (weight * scale * 0.65);
}

vec3 gatherProbe(ivec3 vc, int region, int count) {
    vec3 p = vec3(vc) + 0.5;
    ivec3 mc = vc / 4;
    vec3 light = vec3(0.0);
    uvec4 mask = nearbyEmitters[macroCellIndex(mc)];
    for (int group = 0; group < 4; ++group) {
        uint bits = mask[group];
        while (bits != 0u) {
            int i = group * 32 + findLSB(bits);
            bits &= bits - 1u;
            ivec3 cell = mc + ivec3(i % 5, (i / 5) % 5, i / 25) - 2;
            light += probeLight(macroCellIndex(cell), p, true, 1.0);
        }
    }
    // Sparse rooms get exact contributions, even from the far wall.
    int samples = min(count, 8);
    float stride = float(count) / float(samples);
    float jitter = ignTemporal(vec2(vc.x + vc.z * 11, vc.y), frameCounter);
    for (int i = 0; i < samples; ++i) {
        int rank = min(int((float(i) + jitter) * stride), count - 1);
        light += probeLight(activeMacroCell(region, rank), p, false, stride);
    }
    return clamp(light, vec3(0.0), vec3(12.0));
}

void main() {
    ivec3 vc = ivec3(gl_GlobalInvocationID);
    float occ = texelFetch(voxelAlbedoTex, vc, 0).a;
    // Disjoint ownership with deferred_a, including waterlogged emitters.
    if (occ >= 0.45 || (occ > 0.0 && texelFetch(voxelEmitTex, vc, 0).a > 0.005)) return;
    bool writeToA = (frameCounter & 1) == 0;
    int region = emitterTileIndex(vc / 16);
    int count = emitterRanges[region].probeCount;
    float tag = max(1.0, round(occ * 255.0)); // byte 1 distinguishes valid air from cleared history
    vec3 light = vec3(0.0);
    if (count > 0) {
        ivec3 old = vc + getVoxelCameraDelta(cameraPosition, previousCameraPosition);
        vec4 prev = vec4(0.0);
        if (frameCounter > 0 && inVoxelBounds(old)) {
            prev = writeToA ? texelFetch(voxelIrradBTex, old, 0) : texelFetch(voxelIrradATex, old, 0);
        }
        bool valid = prev.a == tag && !any(isnan(prev)) && !any(isinf(prev));
        // Refresh nearby probes every frame. Group distant updates in
        // world-aligned tiles to keep neighbouring GPU lanes coherent.
        ivec3 tile = (vc + ivec3(floor(cameraPosition))) >> 2;
        bool refresh = ((tile.x + 3 * tile.y + 5 * tile.z + frameCounter) & 7) == 0;
        if (!valid || refresh || maxOf(abs(vec3(vc - VOXEL_HALF))) <= 12.0) {
            light = gatherProbe(vc, region, count);
            if (valid && count > 8) light = mix(prev.rgb, light, refresh ? 0.8 : 0.3);
        } else {
            light = prev.rgb;
        }
    }
    if (writeToA) imageStore(voxelIrradAImg, vc, vec4(light, tag));
    else          imageStore(voxelIrradBImg, vc, vec4(light, tag));
}
