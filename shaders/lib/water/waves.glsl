#ifndef AETHERIS_WAVES_GLSL
#define AETHERIS_WAVES_GLSL

#include "/lib/util/math.glsl"

// Each octave spans an integer number of 256-cell periods per origin shift.
// Return height and its two analytic world-space derivatives in one lookup.
const float WATER_PERIOD = 2048.0;
vec3 waveBand(vec2 pos, mat2 basis, vec2 drift) {
    vec2 p = basis * (pos / WATER_PERIOD * 256.0) + drift;
    vec3 wave = gradientNoiseWithSlope(p);
    return vec3(wave.x, (wave.yz * basis) * (256.0 / WATER_PERIOD));
}

// Keep geometry and normals in sync as small distant waves become unresolved.
float swellWeight(float dist) {
    return 1.0 - smoothstep(18.0, 88.0, dist);
}

vec3 waterSwell(vec2 pos, float time) {
    return 0.082 * waveBand(pos, mat2(1,1,-1,1), time * vec2(0.16,-0.21))
         + 0.041 * waveBand(pos, mat2(3,-1,1,3), time * vec2(-0.32,0.10) + 37.4);
}
// Use only position, so the top, reverse face and side agree at every shared
// vertex. Pin block boundaries (including the mesh epsilon) and taper thin
// flowing layers before the trough can intersect the floor.
float waterVertexOffset(vec3 feet, vec3 camera, float time, float amplitude) {
    float level = fract(fract(camera.y) + feet.y);
    float weight = smoothstep(0.006, 0.26, level) * (1.0 - smoothstep(0.96, 0.994, level));
    if (weight <= 0.0) return 0.0;
    vec2 p = mod(camera.xz, WATER_PERIOD) + feet.xz;
    float fade = swellWeight(length(feet));
    float swell = fade > 0.0 ? waterSwell(p, time).x * fade : 0.0;
    return clamp((swell - 0.045) * amplitude * weight, -level + 0.002, 0.998 - level);
}
#endif
