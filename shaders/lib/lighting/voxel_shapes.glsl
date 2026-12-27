// Partial solids use spare bytes 220..238 in voxelAlbedo.a (RGBA8).
// Full solids use 217 or 255. Material groups share the same shape codes.
#ifndef AETHERIS_VOXEL_SHAPES_GLSL
#define AETHERIS_VOXEL_SHAPES_GLSL

bool partialVoxel(float occ) {
    return occ > 0.86 && occ < 0.94;
}

// Clip the finite ray to a box in block-local coordinates. A parallel ray
// on an outer face must not cast a shadow along an entire row of blocks.
bool intersectsVoxelBox(vec3 p, vec3 invRay, vec3 lo, vec3 hi, float limit) {
    vec3 a = (lo - p) * invRay;
    vec3 b = (hi - p) * invRay;
    float enter = max(maxOf(min(a, b)), 0.0);
    float leave = min(minOf(max(a, b)), limit);
    return enter + 0.0001 < leave;
}

bool hitsVoxelShape(float occ, vec3 p, vec3 invRay, float limit) {
    int shape = int(occ * 255.0 + 0.5) - 220;
    if (shape < 10) {
        // Reflect upper halves into the lower-half coordinate system.
        if ((shape & 1) != 0) {
            p.y = 1.0 - p.y;
            invRay.y = -invRay.y;
        }
        if (intersectsVoxelBox(p, invRay, vec3(0), vec3(1, 0.5, 1), limit)) return true;
        if (shape < 2) return false;
        // Approximate corner stairs by their facing. The second half is
        // solid towards north (-Z), south, west (-X), or east.
        vec3 lo = vec3(0), hi = vec3(1);
        if (shape < 4) hi.z = 0.5;
        else if (shape < 6) lo.z = 0.5;
        else if (shape < 8) hi.x = 0.5;
        else lo.x = 0.5;
        return intersectsVoxelBox(p, invRay, lo, hi, limit);
    }

    vec3 lo = vec3(0), hi = vec3(1);
    if (shape == 10 || shape == 13) {
        float width = shape == 10 ? 0.25 : 0.125;
        lo.xz = vec2(0.5 - width);
        hi.xz = vec2(0.5 + width);
    } else if (shape <= 12) {
        // Straight walls have no centre post.
        if (shape == 12) { p = p.zyx; invRay = invRay.zyx; }
        lo.x = 0.3125;
        hi.x = 0.6875;
        hi.y = 0.875;
    } else if (shape <= 15) {
        if (shape == 15) { p = p.zyx; invRay = invRay.zyx; }
        // Two thin rails with open space above, below and between them.
        lo.yz = vec2(0.375, 0.4375);
        hi.yz = vec2(0.5625, 0.5625);
        if (intersectsVoxelBox(p, invRay, lo, hi, limit)) return true;
        lo.y += 0.3125;
        hi.y += 0.3125;
    } else if (shape == 18) {
        lo.y = 0.8125;
    } else {
        hi.y = shape == 16 ? 0.0625 : 0.1875;
    }
    return intersectsVoxelBox(p, invRay, lo, hi, limit);
}

#endif
