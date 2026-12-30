// Partial solids use spare bytes 220..250 in voxelAlbedo.a (RGBA8).
// Full solids use 217 or 255. Material groups share the same shape codes.
#ifndef AETHERIS_VOXEL_SHAPES_GLSL
#define AETHERIS_VOXEL_SHAPES_GLSL

bool partialVoxel(float occ) {
    return occ > 0.86 && occ < 0.999;
}

bool isLavaCauldron(float occ) {
    return abs(255.0 * occ - 250.0) < 0.5;
}

// Only rays passing through the opening can see the liquid at y=15/16.
bool seesCauldronLava(vec3 origin, vec3 dir, ivec3 cell) {
    vec3 p = origin - vec3(cell);
    if (p.y < 0.9375 || dir.y >= -1e-6) return false;
    vec2 slope = dir.xz / dir.y;
    vec2 rim = p.xz + slope * (min(1.0, p.y) - p.y);
    vec2 surface = p.xz + slope * (0.9375 - p.y);
    return all(lessThanEqual(max(abs(rim - 0.5), abs(surface - 0.5)), vec2(0.375)));
}

// at_midBlock points from each model vertex to its block centre in 1/64
// units. Bits 0..3 are W/N/E/S arms, bits 4..7 mark full-height ends.
uint voxelArmBits(vec3 midBlock) {
    uint arm = midBlock.x > 30.0 ? 1u : midBlock.z > 30.0 ? 2u :
               midBlock.x < -30.0 ? 4u : midBlock.z < -30.0 ? 8u : 0u;
    return midBlock.y < -30.0 ? arm | (arm << 4u) : arm;
}

// Wall and fence albedos retain RGB565 precision. Keeping the connection
// bits in the same fetch avoids extra image reads inside every DDA loop.
vec3 packVoxelArms(vec3 albedo, int arms) {
    ivec3 rgb = ivec3(round(albedo * 255.0));
    ivec3 flags = ivec3(arms, arms >> 3, arms >> 5);
    ivec3 mask = ivec3(7, 3, 7);
    return vec3((rgb & ~mask) | (flags & mask)) / 255.0;
}

int voxelArms(vec3 albedo) {
    ivec3 rgb = ivec3(round(albedo * 255.0));
    return (rgb.r & 7) | ((rgb.g & 3) << 3) | ((rgb.b & 7) << 5);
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

bool hitsVoxelShape(vec4 voxel, vec3 p, vec3 invRay, float limit) {
    int shape = int(voxel.a * 255.0 + 0.5) - 220;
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
    if (shape <= 13) {
        bool fence = shape == 13;
        if (shape == 10 || fence) {
            float width = fence ? 0.125 : 0.25;
            lo.xz = vec2(0.5 - width);
            hi.xz = vec2(0.5 + width);
            if (intersectsVoxelBox(p, invRay, lo, hi, limit)) return true;
        }
        int arms = voxelArms(voxel.rgb);
        // Straight walls retain their block-state axis even when the
        // mesher culled an end face. Tall ends use the full block height.
        if (shape == 11) arms |= 10;
        if (shape == 12) arms |= 5;
        for (int side = 0; side < 4; ++side) {
            if ((arms & (1 << side)) == 0) continue;
            vec3 q = (side & 1) == 0 ? p : p.zyx;
            vec3 inv = (side & 1) == 0 ? invRay : invRay.zyx;
            if (side >= 2) { q.x = 1.0 - q.x; inv.x = -inv.x; }
            if (fence) {
                lo = vec3(0, 0.375, 0.4375);
                hi = vec3(0.5, 0.5625, 0.5625);
                if (intersectsVoxelBox(q, inv, lo, hi, limit)) return true;
                lo.y += 0.375;
                hi.y += 0.375;
            } else {
                lo = vec3(0, 0, 0.3125);
                hi = vec3(0.5, (arms & (16 << side)) != 0 ? 1.0 : 0.875, 0.6875);
            }
            if (intersectsVoxelBox(q, inv, lo, hi, limit)) return true;
        }
        return false;
    } else if (shape <= 15) {
        if (shape == 15) { p = p.zyx; invRay = invRay.zyx; }
        // Two thin rails with open space above, below and between them.
        lo.yz = vec2(0.375, 0.4375);
        hi.yz = vec2(0.5625, 0.5625);
        if (intersectsVoxelBox(p, invRay, lo, hi, limit)) return true;
        lo.y += 0.3125;
        hi.y += 0.3125;
    } else if (shape == 30) {
        // Filled bowl above the iron base, with four short feet.
        lo.y = 0.1875;
        if (intersectsVoxelBox(p, invRay, lo, hi, limit)) return true;
        for (int i = 0; i < 4; ++i) {
            lo = vec3((i & 1) == 0 ? 0.0 : 0.75, 0.0, i < 2 ? 0.0 : 0.75);
            if (intersectsVoxelBox(p, invRay, lo, lo + vec3(0.25, 0.1875, 0.25), limit)) return true;
        }
        return false;
    } else if (shape >= 26) {
        // Door panels occupy the outer three pixels, including when open.
        if ((shape & 1) != 0) { p = p.zyx; invRay = invRay.zyx; }
        if (shape < 28) hi.x = 0.1875;
        else lo.x = 0.8125;
    } else if (shape >= 19) {
        hi.y = float(shape - 18) * 0.125;
    } else if (shape == 18) {
        lo.y = 0.8125;
    } else {
        hi.y = shape == 16 ? 0.0625 : 0.1875;
    }
    return intersectsVoxelBox(p, invRay, lo, hi, limit);
}

#endif
