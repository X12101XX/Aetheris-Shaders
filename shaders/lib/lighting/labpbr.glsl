// LabPBR 1.3 atlas decoding shared by material and voxel passes.
#ifndef AETHERIS_LABPBR_GLSL
#define AETHERIS_LABPBR_GLSL

#ifdef LABPBR_SUPPORT
uniform sampler2D specular;

bool hasLabSpecular(vec4 s) {
    // Iris supplies transparent black for an absent specular tile.
    return any(greaterThan(s, vec4(0.5 / 255.0)));
}

float labEmission(float alpha) {
    // 254 is full intensity. 255 is the opaque RGB texture sentinel.
    return alpha < 254.5 / 255.0 ? min(alpha * (255.0 / 254.0), 1.0) : 0.0;
}

vec4 packLabMaterial(vec4 s) {
    // Negative B tags authored materials in the floating-point G-buffer.
    // Offset by one so zero porosity is distinguishable from auto-PBR.
    return vec4(s.rg, -1.0 - s.b, labEmission(s.a));
}

// The brewing stand / enchanting table group has a synthetic purple light.
// Respect a pack's emission mask there without disabling real Minecraft lights.
void applyLabVoxelEmission(int blockId, vec2 uv, vec3 albedo, inout vec4 emitter) {
    if (blockId != 10010) return;
    vec4 s = textureLod(specular, uv, 0.0);
    if (!hasLabSpecular(s)) return;
    float emission = labEmission(s.a);
    emitter = emission > 0.0 ? vec4(albedo * (emission * 5.2 * float(EMISSIVE_INTENSITY)), emitter.a)
                             : vec4(0.0);
}

bool hasLabNormal(vec4 n) {
    // Accept both common encodings of a neutral normal (127 and 128).
    return any(greaterThan(abs(n.xy - 0.5), vec2(0.51 / 255.0)))
        || min(n.b, n.a) < 254.5 / 255.0;
}

vec3 labTangentNormal(vec2 rg) {
    vec2 xy = rg * 2.0 - 1.0;
    return normalize(vec3(xy, sqrt(max(1.0 - dot(xy, xy), 0.0))));
}
#endif

#endif
