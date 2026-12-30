// Accumulate multipart model corners before reducing to a single RGBA8 voxel.
// Water shares a block coordinate with waterlogged geometry. It records a
// separate bit so the order of the shadow and terrain draws cannot erase it.
#ifndef AETHERIS_VOXEL_DETAIL_GLSL
#define AETHERIS_VOXEL_DETAIL_GLSL

layout(r32ui) uniform uimage3D voxelDetailImg;

void recordVoxelDetail(int id, vec3 midBlock, vec3 feet, vec3 camera) {
    uint detail = 0u;
    if (id == 10001) {
        if ((gl_VertexID & 3) != 0) return;
        detail = 256u;
    } else {
        if (id < 10100 || id >= 10200) return;
        int shape = (id - 10100) % 20;
        if (shape < 10 || shape > 13) return;
        // Only the end of an arm reaches a horizontal block boundary.
        // Vertices of the post and the inner rail ends do not qualify.
        detail = voxelArmBits(midBlock);
        if (detail == 0u) return;
    }
    ivec3 cell = feetToVoxelCoord(feet + midBlock / 64.0, camera);
    if (inVoxelBounds(cell)) imageAtomicOr(voxelDetailImg, cell, detail);
}

#endif
