// ==============================================================================
// Aetheris Shaders — Deferred Compute Pass 0A: Multi-Bounce 3D Voxel Radiance Cache
// Ping-pongs voxelIrradA <-> voxelIrradB (128^3 RGBA16F) with integer camera
// delta reprojection and 6 stochastic DDA rays per occupied voxel!
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#ifndef DIMENSION_NETHER
#include "/lib/util/shadow_grid.glsl"
#endif
#include "/lib/atmosphere/sky.glsl"
#define VOXEL_USE_MACRO_SSBO
#include "/lib/lighting/voxel.glsl"

layout(local_size_x = 8, local_size_y = 8, local_size_z = 8) in;
const ivec3 workGroups = ivec3(16, 16, 16);

uniform sampler3D voxelAlbedoTex;
uniform sampler3D voxelEmitTex;
uniform sampler3D voxelIrradATex;
uniform sampler3D voxelIrradBTex;
uniform usampler3D voxelFaceATex;
uniform usampler3D voxelFaceBTex;

layout(rgba16f) writeonly uniform image3D voxelIrradAImg;
layout(rgba16f) writeonly uniform image3D voxelIrradBImg;
layout(r32ui) writeonly uniform uimage3D voxelFaceAImg;
layout(r32ui) writeonly uniform uimage3D voxelFaceBImg;

#ifndef DIMENSION_NETHER
uniform sampler2D shadowtex1;
uniform mat4 shadowModelView;
uniform mat4 shadowProjection;
#endif

uniform mat4 gbufferModelViewInverse;
uniform vec3 cameraPosition;
uniform vec3 previousCameraPosition;
uniform vec3 sunPosition;
uniform vec3 moonPosition;
#ifdef DIMENSION_END
uniform vec3 shadowLightPosition;
#endif
uniform float rainStrength;
uniform float thunderStrength;
uniform int frameCounter;

vec4 readPrevIrrad(ivec3 vc, bool writeToA) {
    if (!inVoxelBounds(vc)) return vec4(0.0);
    return writeToA ? texelFetch(voxelIrradBTex, vc, 0)
                    : texelFetch(voxelIrradATex, vc, 0);
}

uint readPrevFacePacked(ivec3 vc, int face, bool writeToA) {
    if (!inVoxelBounds(vc)) return 0u;
    ivec3 fc = voxelFaceCoord(vc, face);
    return writeToA ? texelFetch(voxelFaceBTex, fc, 0).r
                    : texelFetch(voxelFaceATex, fc, 0).r;
}

vec3 readPrevFaceIrrad(ivec3 vc, int face, bool writeToA) {
    return unpackVoxelRGB9E5(readPrevFacePacked(vc, face, writeToA));
}

void writeFacePacked(ivec3 vc, int face, uint radianceBits, bool writeToA) {
    ivec3 fc = voxelFaceCoord(vc, face);
    if (writeToA) imageStore(voxelFaceAImg, fc, uvec4(radianceBits, 0u, 0u, 0u));
    else          imageStore(voxelFaceBImg, fc, uvec4(radianceBits, 0u, 0u, 0u));
}

// The previous compute pass has finished writing macroCells. Share this
// neighbourhood scan across all receivers in the same 4x4x4 region.
void buildEmitterMask(ivec3 center) {
    uvec4 mask = uvec4(0u);
    for (int z = -2; z <= 2; ++z) {
        for (int y = -2; y <= 2; ++y) {
            for (int x = -2; x <= 2; ++x) {
                ivec3 mc = center + ivec3(x, y, z);
                if (any(lessThan(mc, ivec3(0))) || any(greaterThanEqual(mc, MACRO_SIZE))) continue;
                if (macroCells[macroCellIndex(mc)].fluxAndWeight.a <= 0.0) continue;
                int bit = (z + 2) * 25 + (y + 2) * 5 + x + 2;
                mask[bit >> 5] |= 1u << uint(bit & 31);
            }
        }
    }
    nearbyEmitters[macroCellIndex(center)] = mask;
}

// The previous dispatch owns the tile lists. No cross-workgroup counter
// reset or global synchronization is needed within either dispatch.
void buildEmitterRange(ivec3 center) {
    int region = emitterTileIndex(center);
    int total = 0, tiles = 0;
    // Put the 16-block neighbourhood first, so probes can skip regions
    // lit only by distant sources and spend all samples within reach.
    for (int radius = 1; radius <= 2; ++radius) {
        int width = radius * 2 + 1;
        for (int i = 0; i < width * width * width; ++i) {
            ivec3 offset = ivec3(i % width, (i / width) % width, i / (width * width)) - radius;
            if (radius == 2 && all(lessThan(abs(offset), ivec3(2)))) continue;
            ivec3 t = center + offset;
            if (any(lessThan(t, ivec3(0))) || any(greaterThanEqual(t, ivec3(8)))) continue;
            int tile = emitterTileIndex(t);
            int n = emitterTiles[tile].count;
            if (n == 0) continue;
            emitterRanges[region].starts[tiles++] = (total << 9) | tile;
            total += n;
        }
        if (radius == 1) emitterRanges[region].probeCount = total;
    }
    emitterRanges[region].tileCount = tiles;
    emitterRanges[region].lightCount = total;
}

void main() {
    ivec3 vc = ivec3(gl_GlobalInvocationID.xyz);
    if (all(lessThan(vc, MACRO_SIZE))) buildEmitterMask(vc);
    if (all(lessThan(vc, ivec3(8)))) buildEmitterRange(vc);

    bool writeToA = ((frameCounter & 1) == 0);
    vec4 albOcc = texelFetch(voxelAlbedoTex, vc, 0);
    vec4 emit = albOcc.a > 0.0 ? texelFetch(voxelEmitTex, vc, 0) : vec4(0.0);

    // The cauldron shell reflects light but must not broadcast the lava's
    // radiance through the isotropic cache or the radial emitter probe.
    if (isLavaCauldron(albOcc.a)) emit = vec4(0.0);
    // deferred_b fills air, water and glass after the emitter masks are complete.
    if (albOcc.a < 0.45 && emit.a <= 0.005) return;

    // Reproject previous frame's voxel radiance cache using exact integer camera delta
    ivec3 camDelta = getVoxelCameraDelta(cameraPosition, previousCameraPosition);
    ivec3 prevVC = vc + camDelta;
    // Retain the occupancy tag in the cache. Newly visible cells and a
    // change of shape or emission must never inherit the old surface.
    vec4 prev = readPrevIrrad(prevVC, writeToA);
    float tag = emit.a > 0.005 ? -emit.a : albOcc.a;
    bool hasPrev = frameCounter > 0 && abs(cachedOccupancy(prev.a) - tag) < 0.001
                && !any(isnan(prev)) && !any(isinf(prev));
    vec3 prevRad = hasPrev ? max(prev.rgb, vec3(0.0)) : vec3(0.0);
#ifdef RT_GI
    // Refresh distant diffuse bounces every other frame in world-aligned
    // tiles. Reproject on skipped frames, and always update emitters.
    vec3 rel = voxelToFeetPos(vec3(vc) + 0.5, cameraPosition);
    bool stagger = hasPrev && tag > 0.0 && dot(rel, rel) > 576.0;
    ivec3 tile = (vc + ivec3(floor(cameraPosition))) >> 3;
    if (stagger && ((tile.x + tile.y + tile.z + frameCounter) & 1) != 0) {
        if (writeToA) imageStore(voxelIrradAImg, vc, prev);
        else          imageStore(voxelIrradBImg, vc, prev);
        for (int f = 0; f < 6; ++f) {
            writeFacePacked(vc, f, readPrevFacePacked(prevVC, f, writeToA), writeToA);
        }
        return;
    }
#endif

    int litAxes = 0;
    vec3 emitSeed = emit.a > 0.005 ? (emit.rgb * 0.65) : vec3(0.0);
    float alpha = hasPrev ? 0.22 : 1.0;
#ifdef RT_GI
    if (stagger) alpha = 1.0 - sq(1.0 - alpha);
#ifndef DIMENSION_NETHER
#ifdef DIMENSION_END
    vec3 endLightView = dot(shadowLightPosition, shadowLightPosition) > 0.01 ? shadowLightPosition : sunPosition;
    vec3 sunDir  = viewDirToWorld(safeNormalize(endLightView), gbufferModelViewInverse);
#else
    vec3 sunDir  = viewDirToWorld(safeNormalize(sunPosition), gbufferModelViewInverse);
#endif
    vec3 moonDir = viewDirToWorld(safeNormalize(moonPosition), gbufferModelViewInverse);
    AtmosphereParams atm = computeAtmosphereParams(sunDir, moonDir, rainStrength, thunderStrength);
    mat4 shadowView = resolveStableShadowView(shadowModelView, shadowProjection, cameraPosition,
                                              float(shadowMapResolution));
    bool testSun = tag > 0.0 && atm.lightDir.y > 0.04
                && dot(rel.xz, rel.xz) < shadowDistance * shadowDistance * 0.80;
#endif

    // Trace 1 stochastic cosine-hemisphere DDA ray per exposed face and store
    // each face's bounce independently so 1-block walls/floors/ceilings never
    // bleed light from one side to the other.
    const int CACHE_RAYS = 6;
    const int CACHE_STEPS = 24;
    const vec3 dirs[6] = vec3[6](
        vec3( 1.0,  0.0,  0.0), vec3(-1.0,  0.0,  0.0),
        vec3( 0.0,  1.0,  0.0), vec3( 0.0, -1.0,  0.0),
        vec3( 0.0,  0.0,  1.0), vec3( 0.0,  0.0, -1.0)
    );

    float seedA = ignTemporal(vec2(vc.x + vc.z * 11, vc.y * 7), frameCounter);
    float seedB = ignTemporal(vec2(vc.y * 13 + vc.z, vc.x * 5), frameCounter + 19);
    vec3 bounceAlb = min(albOcc.rgb, vec3(0.80));
    float bounceScale = (1.0 / float(CACHE_RAYS)) * INV_PI * float(RT_BOUNCE_STRENGTH) * 2.2;

    vec3 summaryAccum = vec3(0.0);
    float exposedCount = 0.0;
    for (int i = 0; i < CACHE_RAYS; i++) {
        vec3 faceN = dirs[i];
        // Skip rays whose immediate neighbor is completely solid opaque rock (interior wall culling)
        ivec3 nbVC = vc + ivec3(faceN);
        if (!inVoxelBounds(nbVC)) {
            writeFacePacked(vc, i, 0u, writeToA);
            continue;
        }
        float neighbor = texelFetch(voxelAlbedoTex, nbVC, 0).a;
        if (neighbor >= 0.72 && !partialVoxel(neighbor)) {
            writeFacePacked(vc, i, 0u, writeToA);
            continue;
        }

#ifndef DIMENSION_NETHER
        // Test the exposed face itself. The opposite side of a one-block
        // roof or wall must never inherit this side's direct illumination.
        if (testSun && dot(faceN, atm.lightDir) > 0.0) {
            float df;
            vec3 sc = feetToShadowScreen(rel + faceN * 0.55, shadowView, shadowProjection, df);
            if (all(greaterThan(sc, vec3(0.004))) && all(lessThan(sc, vec3(0.996)))) {
                float bias = abs(shadowProjection[2][2]) * 0.012;
                if (sc.z <= textureLod(shadowtex1, sc.xy, 0.0).r + bias)
                    litAxes |= 1 << (i / 2);
            }
        }
#endif
        float u1 = fract(seedA + float(i) * 0.61803398875);
        float u2 = fract(seedB + float(i) * 0.38196601125);
        vec3 rayDir = sampleCosineHemisphere(vec2(u1, u2), faceN);
        vec3 origin = vec3(vc) + 0.5 + faceN * 0.55;

        ivec3 rvc = ivec3(floor(origin));
        ivec3 prevRvc = vc;
        ivec3 stepDir = ivec3(
            rayDir.x >= 0.0 ? 1 : -1,
            rayDir.y >= 0.0 ? 1 : -1,
            rayDir.z >= 0.0 ? 1 : -1
        );
        vec3 invDir = vec3(
            abs(rayDir.x) > 1e-6 ? 1.0 / abs(rayDir.x) : 1e20,
            abs(rayDir.y) > 1e-6 ? 1.0 / abs(rayDir.y) : 1e20,
            abs(rayDir.z) > 1e-6 ? 1.0 / abs(rayDir.z) : 1e20
        );
        vec3 tMax = vec3(
            ((rayDir.x >= 0.0 ? float(rvc.x + 1) - origin.x : origin.x - float(rvc.x))) * invDir.x,
            ((rayDir.y >= 0.0 ? float(rvc.y + 1) - origin.y : origin.y - float(rvc.y))) * invDir.y,
            ((rayDir.z >= 0.0 ? float(rvc.z + 1) - origin.z : origin.z - float(rvc.z))) * invDir.z
        );

        vec3 faceGather = vec3(0.0);
        vec3 throughput = vec3(1.0);
        for (int s = 0; s < CACHE_STEPS; s++) {
            // Escaping sky rays are evaluated at the receiver in Stream A.
            if (!inVoxelBounds(rvc)) break;
            vec4 aHit = texelFetch(voxelAlbedoTex, rvc, 0);
            if (partialVoxel(aHit.a) && !hitsVoxelShape(aHit, origin - vec3(rvc), vec3(stepDir) * invDir, 256.0))
                aHit.a = 0.0;
            vec4 eHit = aHit.a > 0.0 ? texelFetch(voxelEmitTex, rvc, 0) : vec4(0.0);
            if (eHit.a > 0.005 && (!isLavaCauldron(aHit.a) || seesCauldronLava(origin, rayDir, rvc))) {
                // Crossing a torch's cell does not imply hitting the emitter.
                // Its projected area is accounted for by the sphere test.
                float tHit;
                if (aHit.a >= 0.72 || rayHitsEmitterSphere(origin, rayDir, vec3(rvc) + 0.5,
                                                           emitterRadius(eHit.a), tHit)) {
                    faceGather += max(eHit.rgb, vec3(0.0)) * throughput;
                    break;
                }
            }
            if (aHit.a >= 0.72) {
                vec4 bounce = readPrevIrrad(rvc + camDelta, writeToA);
                if (abs(cachedOccupancy(bounce.a) - aHit.a) < 0.001) {
                    int hitFace = voxelFaceIndex(prevRvc - rvc);
                    vec3 faceBounce = readPrevFaceIrrad(rvc + camDelta, hitFace, writeToA);
                    faceGather += faceBounce * throughput * 0.72;
                }
                break;
            } else if (aHit.a >= 0.20 && aHit.a < 0.42) {
                throughput *= mix(vec3(1.0), clamp(aHit.rgb * 1.45, vec3(0.04), vec3(0.98)), 0.78);
            }

            prevRvc = rvc;
            stepVoxel(rvc, tMax, stepDir, invDir);
        }

        vec3 faceOut = emitSeed + bounceAlb * faceGather * bounceScale;
        faceOut = min(max(faceOut, vec3(0.0)), vec3(24.0));
        if (any(isnan(faceOut)) || any(isinf(faceOut))) faceOut = vec3(0.0);
        vec3 prevFace = hasPrev ? readPrevFaceIrrad(prevVC, i, writeToA) : vec3(0.0);
        vec3 faceBlended = mix(prevFace, faceOut, alpha);
        writeFacePacked(vc, i, packVoxelRGB9E5(faceBlended), writeToA);
        summaryAccum += faceBlended;
        exposedCount += 1.0;
    }

    vec3 blended = exposedCount > 0.0 ? (summaryAccum / exposedCount) : emitSeed;
#else
    vec3 outRad = min(max(emitSeed, vec3(0.0)), vec3(24.0));
    if (any(isnan(outRad)) || any(isinf(outRad))) outRad = vec3(0.0);
    vec3 blended = mix(prevRad, outRad, alpha);
    uint packedEmit = packVoxelRGB9E5(blended);
    for (int f = 0; f < 6; ++f) {
        writeFacePacked(vc, f, packedEmit, writeToA);
    }
#endif // RT_GI

    if (tag > 0.0) tag = round(tag * 255.0) + float(litAxes << 8);
    if (writeToA) imageStore(voxelIrradAImg, vc, vec4(blended, tag));
    else          imageStore(voxelIrradBImg, vc, vec4(blended, tag));
}
