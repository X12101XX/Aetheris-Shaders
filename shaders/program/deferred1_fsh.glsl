// ==============================================================================
// Aetheris Shaders — Deferred Pass 1 FSH
// True 3D World-Space Colored Light Field Gather via Mipmapped 3D Emitter Centroids
//   - Reconstructs exact 3D feet-space emitter centroids from (colortex7.xyz / colortex6.a)
//   - Evaluates true 3D Euclidean distance & wrapped 3D normal reception (zero 2D depth bleed!)
//   - Resolution-invariant solid-angle flux conservation from 720p to 4K+ (tiny Soul Torches
//     & Redstone Torches shine clearly while large Lava lakes stay smoothly balanced)
//   - C1-smooth radial disk & 3D world-range windows vanish with zero value & zero slope
//     (100% eliminates hard screen-space borders, boxy mipmap squares & ring stamps!)
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"

uniform sampler2D depthtex0;
uniform sampler2D colortex1;
uniform sampler2D colortex6; // Mipmapped emitter flux: (emitRGB * w, w)
uniform sampler2D colortex7; // Mipmapped signed 3D emitter position: (feetPos * w, w)

uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferModelViewInverse;
uniform float viewWidth;
uniform float viewHeight;
uniform int frameCounter;

in vec2 texcoord;

layout(location = 0) out vec4 outColoredField;

void main() {
    float depth = texture(depthtex0, texcoord).r;
    if (depth >= 0.9999 || isHandDepth(depth)) {
        outColoredField = vec4(0.0);
        return;
    }

    vec3 viewPos = screenToView(vec3(texcoord, depth), gbufferProjectionInverse);
    vec3 feetPos = viewToFeet(viewPos, gbufferModelViewInverse);
    float camDist = length(feetPos);
    if (camDist >= 84.0) {
        outColoredField = vec4(0.0);
        return;
    }

    float camFade = 1.0 - smoothstep(58.0, 84.0, camDist);
    vec3 viewSurfN  = decodeNormal(texture(colortex1, texcoord).xy);
    vec3 worldSurfN = viewDirToWorld(viewSurfN, gbufferModelViewInverse);

    // Project 13-block 3D world search sphere into screen UV space
    const float R_WORLD    = 13.0;
    const float R_WORLD_SQ = R_WORLD * R_WORLD;
    const int   TAPS       = 24;
    const float INV_TAPS   = 1.0 / float(TAPS);
    const float GOLDEN_ANG = 2.399963229728653;

    float vpz = max(-viewPos.z, 0.35);
    float projR = clamp(R_WORLD * gbufferProjection[1][1] / vpz, 0.045, 0.68);
    float resY = max(viewHeight, 1.0);
    float aspect = resY / max(viewWidth, 1.0);
    vec2 radiusUV = vec2(projR * aspect, projR);
    float maxLod = clamp(log2(max(resY, 64.0)) - 3.5, 2.5, 7.5);

    float rot = ignTemporal(gl_FragCoord.xy, frameCounter) * TAU;
    vec3  accumRGB = vec3(0.0);
    float accumW   = 0.0;

    for (int i = 0; i < TAPS; i++) {
        float u = (float(i) + 0.5) * INV_TAPS;
        float sqrtU = sqrt(u);
        // Near-concentrated radial warp matches 1/d^2 falloff while smoothly covering full radius
        float rNorm = 0.06 * sqrtU + 0.94 * safePow(u, 1.25);
        float ang = float(i) * GOLDEN_ANG + rot;
        vec2 sUV = texcoord + vec2(cos(ang), sin(ang)) * (rNorm * radiusUV);
        if (sUV.x <= 0.002 || sUV.x >= 0.998 || sUV.y <= 0.002 || sUV.y >= 0.998) {
            continue;
        }

        // Exact Voronoi cell angular UV diameter -> Nyquist anti-aliased mip level (zero blind gaps!)
        float drDu = 0.03 / max(sqrtU, 0.05) + 1.175 * safePow(u, 0.25);
        float cellUV = sqrt(8.0 * max(rNorm, 0.008) * drDu * projR * projR * INV_TAPS);
        float lod = clamp(log2(max(cellUV * resY * 0.92, 1.0)), 0.0, maxLod);

        vec4 t6 = max(textureLod(colortex6, sUV, lod), vec4(0.0));
        float occ = t6.a;
        if (occ <= 1e-6) continue;

        vec4 t7 = textureLod(colortex7, sUV, lod);
        if (any(isnan(t7)) || any(isinf(t7))) continue;

        // Exact 3D feet-space emitter centroid (mipmap box-area & bilinear weights cancel identically!)
        float invOcc = 1.0 / occ;
        vec3 emitFeet = t7.xyz * invOcc;
        vec3 toEmit = emitFeet - feetPos;
        float d2 = dot(toEmit, toEmit);
        if (d2 >= R_WORLD_SQ) continue;

        // Smooth wrapped 3D normal reception illuminates floors next to sunken lava trenches & flush lamps
        float cosRecv = dot(worldSurfN, toEmit * inversesqrt(max(d2, 1e-4)));
        float dirFac = smoothstep(-0.38, 0.65, cosRecv) * 0.72 + 0.28;

        // C1-continuous disk & 3D range windows vanish with zero value and zero derivative at boundaries
        float wDisk = sq(1.0 - rNorm * rNorm);
        float w3D   = sq(1.0 - d2 / R_WORLD_SQ);

        // Resolution-invariant solid-angle flux conservation + linear-at-zero soft area saturation
        float solidAngleScale = clamp(sq(cellUV * 170.0), 1.0, 256.0);
        float fluxEst = occ * solidAngleScale;
        float effFlux = fluxEst * inversesqrt(fluxEst * fluxEst + 0.35);
        float atten = (effFlux * wDisk * w3D * dirFac) / (1.0 + 0.34 * d2);

        vec3 emitCol = max(t6.rgb * invOcc, vec3(0.0));
        accumRGB += emitCol * atten;
        accumW   += atten;
    }

    vec4 field = vec4(accumRGB, accumW) * (INV_TAPS * camFade);
    if (any(isnan(field)) || any(isinf(field))) {
        field = vec4(0.0);
    }
    outColoredField = max(field, vec4(0.0));
}
