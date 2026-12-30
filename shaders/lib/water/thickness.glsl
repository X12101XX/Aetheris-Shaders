// Estimate a finite water column when the opaque depth belongs to the sky
// or distant terrain behind a waterfall. The water surface itself guarantees
// the first cell even if that block was not visible in the shadow pass.
#ifndef AETHERIS_WATER_THICKNESS_GLSL
#define AETHERIS_WATER_THICKNESS_GLSL

#include "/lib/lighting/voxel.glsl"

float waterColumnLength(sampler3D albedoTex, vec3 frontV, vec3 ray, vec3 outward) {
    ivec3 vc = ivec3(floor(frontV - outward * 0.025));
    float fallback = 1.0 / max(abs(dot(ray, outward)), 0.25);
    if (!inVoxelBounds(vc)) return fallback;

    ivec3 stepDir = ivec3(mix(vec3(-1), vec3(1), greaterThanEqual(ray, vec3(0))));
    vec3 invDir = 1.0 / max(abs(ray), vec3(1e-6));
    vec3 local = clamp(frontV - vec3(vc), vec3(0.0), vec3(1.0));
    vec3 tMax = mix(local, 1.0 - local, greaterThanEqual(ray, vec3(0))) * invDir;
    for (int i = 0; i < 16; ++i) {
        float t = stepVoxel(vc, tMax, stepDir, invDir);
        if (t >= 8.0) break;
        if (!inVoxelBounds(vc)) return max(t, fallback);
        float occ = texelFetch(albedoTex, vc, 0).a;
        if (occ < 0.10 || occ >= 0.20) return max(t, 0.02);
    }
    return 8.0;
}

#endif
