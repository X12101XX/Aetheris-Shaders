// Shared terrain material IDs for the HDR and lightweight End pipelines.
#ifndef AETHERIS_BLOCK_MATERIAL_GLSL
#define AETHERIS_BLOCK_MATERIAL_GLSL
#include "/lib/settings.glsl"

int cauldronMaterial(float normalY, float midBlockY) {
    return normalY > 0.5 && abs(midBlockY + 28.0) < 1.5 ? MAT_LAVA : MAT_METAL;
}

int mapBlockToMatId(int id, float normalY, float midBlockY) {
    if (id >= 10210 && id <= 10216) return MAT_SNOW;
    if (id >= 10204 && id <= 10207) return MAT_METAL;
    if (id >= 10100 && id < 10200) {
        if (id >= 10180) return MAT_ICE;
        if (id >= 10160) return MAT_SNOW;
        if (id >= 10140) return MAT_POLISHED;
        if (id >= 10120) return MAT_METAL;
        return MAT_DEFAULT;
    }
    if (id == 10001) return MAT_WATER;
    if (id == 10002 || id == 10003) return MAT_FOLIAGE;
    if (id == 10004) return MAT_LEAVES;
    if (id == 10005) return MAT_ICE;
    if (id == 10006 || id == 10032 || id == 10035) return MAT_GLASS;
    if (id == 10007) return MAT_SNOW;
    if (id == 10008 || id == 10021 || id == 10027 || id == 10028) return MAT_EMISSIVE_WARM;
    if (id == 10009 || id == 10022 || id == 10023 || id == 10024 || id == 10029 || id == 10033) return MAT_EMISSIVE_COOL;
    if (id == 10010 || id == 10016 || id == 10025 || id == 10026) return MAT_EMISSIVE_MAGIC;
    if (id == 10011 || id == 10031) return MAT_METAL;
    if (id == 10012) return MAT_POLISHED;
    if (id == 10013) return MAT_ORE;
    if (id == 10014) return MAT_SLIME;
    if (id == 10017) return MAT_FIRE;
    if (id == 10018) return MAT_SOUL_FIRE;
    if (id == 10019) return MAT_LAVA;
    // The lava quad is one pixel below the rim. Use model geometry so
    // animated or recoloured lava never turns the iron frame emissive.
    if (id == 10034) return cauldronMaterial(normalY, midBlockY);
    if (id == 10020) return MAT_NETHER_VEINS;
    return MAT_DEFAULT;
}

#endif
