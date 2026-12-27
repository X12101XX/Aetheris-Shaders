#version 330 compatibility
/* RENDERTARGETS: 0,4 */
// ==============================================================================
// Aetheris Shaders — Composite Pass 2 FSH
// Cinema-Grade Temporal Anti-Aliasing (TAA)
// 5-Tap Catmull-Rom History + 3x3 YCoCg Variance Clipping + Airtight Hand Guard
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"

uniform sampler2D colortex0; // Current jittered HDR frame
uniform sampler2D colortex2; // Material & lightmap buffer (identifies MAT_HAND directly!)
uniform sampler2D colortex4; // Persistent TAA history buffer (colortex4Clear = false)
uniform sampler2D depthtex0;

uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferPreviousModelView;
uniform mat4 gbufferPreviousProjection;

uniform vec3 cameraPosition;
uniform vec3 previousCameraPosition;
uniform float viewWidth;
uniform float viewHeight;
uniform int frameCounter;

in vec2 texcoord;

layout(location = 0) out vec4 outColor;
layout(location = 1) out vec4 outHistory;

bool isHandPixel(vec2 uv, float depth) {
    if (isHandDepth(depth)) return true;
    int matId = int(floor(texture(colortex2, uv).b * 255.0 + 0.5));
    return matId == MAT_HAND;
}

// Reversible Tone-Weighted YCoCg for ghost-free HDR variance clipping
vec3 rgbToYCoCg(vec3 c) {
    float co = c.r - c.b;
    float t  = c.b + co * 0.5;
    float cg = c.g - t;
    float y  = t + cg * 0.5;
    return vec3(y, co, cg);
}

vec3 yCoCgToRgb(vec3 c) {
    float t = c.x - c.z * 0.5;
    float g = c.z + t;
    float b = t - c.y * 0.5;
    float r = b + c.y;
    return max(vec3(r, g, b), vec3(0.0));
}

vec3 sanitizeHDR(vec3 c) {
    return (any(isnan(c)) || any(isinf(c))) ? vec3(0.0) : max(c, vec3(0.0));
}

// Reinhard-like perceptual compression before blending prevents bright HDR firefly trails
vec3 compressHDR(vec3 c) {
    vec3 safe = sanitizeHDR(c);
    return safe / (1.0 + maxOf(safe));
}

vec3 expandHDR(vec3 c) {
    return c / max(1.0 - maxOf(clamp(c, vec3(0.0), vec3(0.998))), 1e-3);
}

// 5-Tap Sharp Catmull-Rom History Sample in Compressed Perceptual HDR Space
vec3 sampleHistoryCatmullRomCompressed(sampler2D tex, vec2 uv, vec2 res, out float oldVis) {
    vec2 pos = uv * res;
    vec2 center = floor(pos - 0.5) + 0.5;
    vec2 f = pos - center;
    vec2 f2 = f * f;
    vec2 f3 = f2 * f;

    vec2 w0 = f2 - 0.5 * (f3 + f);
    vec2 w1 = 1.5 * f3 - 2.5 * f2 + 1.0;
    vec2 w3 = 0.5 * (f3 - f2);
    vec2 w2 = 1.0 - w0 - w1 - w3;

    vec2 w12 = w1 + w2;
    vec2 uvMin = vec2(0.001);
    vec2 uvMax = vec2(0.999);
    vec2 tc0  = clamp((center - 1.0) / res, uvMin, uvMax);
    vec2 tc3  = clamp((center + 2.0) / res, uvMin, uvMax);
    vec2 tc12 = clamp((center + w2 / max(w12, vec2(1e-4))) / res, uvMin, uvMax);

    vec3 s0 = compressHDR(texture(tex, vec2(tc12.x, tc0.y)).rgb);
    vec3 s1 = compressHDR(texture(tex, vec2(tc0.x,  tc12.y)).rgb);
    vec4 centralTap = texture(tex, tc12);
    oldVis = centralTap.a;
    vec3 s2 = compressHDR(centralTap.rgb);
    vec3 s3 = compressHDR(texture(tex, vec2(tc3.x,  tc12.y)).rgb);
    vec3 s4 = compressHDR(texture(tex, vec2(tc12.x, tc3.y)).rgb);

    vec3 result = s0 * (w12.x * w0.y)
                + s1 * (w0.x  * w12.y)
                + s2 * (w12.x * w12.y)
                + s3 * (w3.x  * w12.y)
                + s4 * (w12.x * w3.y);

    float norm = (w12.x * w0.y) + (w0.x * w12.y) + (w12.x * w12.y) + (w3.x * w12.y) + (w12.x * w3.y);
    vec3 filtered = result / max(norm, 1e-4);

    // Tightly bound negative-lobe undershoot/overshoot to eliminate emissive halo ringing
    vec3 minTap = min(s2, min(min(s0, s1), min(s3, s4)));
    vec3 maxTap = max(s2, max(max(s0, s1), max(s3, s4)));
    return clamp(filtered, max(minTap * 0.94, vec3(0.0)), min(maxTap * 1.04, vec3(0.998)));
}

void main() {
    vec2 res = vec2(max(viewWidth, 1.0), max(viewHeight, 1.0));
    vec2 texel = 1.0 / res;

#ifndef TAA_ENABLED
    vec4 raw = texture(colortex0, texcoord);
    vec3 rawCol = max(raw.rgb, vec3(0.0));
    outColor   = vec4(rawCol, 1.0);
    outHistory = vec4(rawCol, raw.a);
    return;
#else
    float rawDepth = texture(depthtex0, texcoord).r;
    // First-person hand is rendered unjittered -> bypass TAA completely (depth <= 0.565 OR MAT_HAND)
    // Prevents transparent/double-exposed sword ghosting when moving in front of portals or terrain!
    if (isHandPixel(texcoord, rawDepth)) {
        vec3 handCol = max(texture(colortex0, texcoord).rgb, vec3(0.0));
        outColor   = vec4(handCol, 1.0);
        outHistory = vec4(handCol, 1.0);
        return;
    }

    // Unjitter UV when sampling current color for exact sub-pixel alignment
    vec2 jitterUV = halton23(frameCounter) * texel;
    vec2 sampleUV = clamp(texcoord + jitterUV, vec2(0.0), vec2(1.0));
    float dC = texture(depthtex0, sampleUV).r;
    if (isHandPixel(sampleUV, dC)) {
        vec3 handCol = max(texture(colortex0, texcoord).rgb, vec3(0.0));
        outColor   = vec4(handCol, 1.0);
        outHistory = vec4(handCol, 1.0);
        return;
    }

    // History alpha stores only the player shadow on ice. Do not blend
    // it with the ground-reprojected RGB: it was resolved in composite.
    vec4 scene = texture(colortex0, sampleUV);
    float playerVis = scene.a;
    vec3 current = max(scene.rgb, vec3(0.0));
    if (any(isnan(current)) || any(isinf(current))) {
        current = vec3(0.0);
    }

    // 5-tap closest-depth dilation keeps moving foreground silhouettes & fences ghost-free
    vec2 uvL = clamp(sampleUV - vec2(texel.x, 0.0), vec2(0.0), vec2(1.0));
    vec2 uvR = clamp(sampleUV + vec2(texel.x, 0.0), vec2(0.0), vec2(1.0));
    vec2 uvD = clamp(sampleUV - vec2(0.0, texel.y), vec2(0.0), vec2(1.0));
    vec2 uvU = clamp(sampleUV + vec2(0.0, texel.y), vec2(0.0), vec2(1.0));
    float dL = texture(depthtex0, uvL).r;
    float dR = texture(depthtex0, uvR).r;
    float dD = texture(depthtex0, uvD).r;
    float dU = texture(depthtex0, uvU).r;
    float closestDepth = min(dC, min(min(dL, dR), min(dD, dU)));

    // Guard 1px border around first-person hand from history bleed
    if (isHandDepth(closestDepth) || isHandPixel(uvL, dL) || isHandPixel(uvR, dR) || isHandPixel(uvD, dD) || isHandPixel(uvU, dU)) {
        outColor   = vec4(current, 1.0);
        outHistory = vec4(current, playerVis);
        return;
    }

    // Reproject current world position into previous frame's screen space
    vec3 viewPos  = screenToView(vec3(texcoord, closestDepth), gbufferProjectionInverse);
    vec3 feetPos  = viewToFeet(viewPos, gbufferModelViewInverse);
    float linDist = length(viewPos);
    vec3 prevFeet = feetPos + (closestDepth >= 0.9999 ? vec3(0.0) : (cameraPosition - previousCameraPosition));

    vec4 prevView = gbufferPreviousModelView * vec4(prevFeet, 1.0);
    vec4 prevClip = gbufferPreviousProjection * prevView;
    vec2 prevUV   = (prevClip.xy / max(abs(prevClip.w), 1e-6)) * 0.5 + 0.5;

    // Reject out-of-bounds reprojection
    if (prevUV.x <= 0.001 || prevUV.x >= 0.999 || prevUV.y <= 0.001 || prevUV.y >= 0.999 || prevClip.w <= 0.0) {
        outColor   = vec4(current, 1.0);
        outHistory = vec4(current, playerVis);
        return;
    }

    // 3x3 Neighborhood Statistics in Compressed YCoCg Space (Variance Clipping, excluding diagonal hand taps)
    vec3 m1 = vec3(0.0);
    vec3 m2 = vec3(0.0);
    float validTaps = 0.0;
    for (int x = -1; x <= 1; x++) {
        for (int y = -1; y <= 1; y++) {
            vec2 offUV = clamp(sampleUV + vec2(float(x), float(y)) * texel, vec2(0.0), vec2(1.0));
            if (x != 0 && y != 0) {
                float diagD = texture(depthtex0, offUV).r;
                if (isHandPixel(offUV, diagD)) continue;
            }
            vec3 s = max(texture(colortex0, offUV).rgb, vec3(0.0));
            if (any(isnan(s)) || any(isinf(s))) s = current;
            vec3 yc = rgbToYCoCg(compressHDR(s));
            m1 += yc;
            m2 += yc * yc;
            validTaps += 1.0;
        }
    }
    float invTaps = 1.0 / max(validTaps, 1.0);
    vec3 mean   = m1 * invTaps;
    vec3 stddev = sqrt(max(m2 * invTaps - mean * mean, vec3(0.0)));

    float velocity = length((texcoord - prevUV) * res);
    // Distant terrain viewed from high altitude benefits from slightly calmer variance clamping to kill subpixel shimmer
    float farBoost = (closestDepth < 0.9999) ? smoothstep(40.0, 120.0, linDist) : 0.0;
    float gamma = mix(1.25 + farBoost * 0.25, 0.92, saturate(velocity * 0.06));
    vec3 boxMin = mean - stddev * gamma;
    vec3 boxMax = mean + stddev * gamma;

    float oldVis;
    vec3 historyComp = sampleHistoryCatmullRomCompressed(colortex4, prevUV, res, oldVis);
    if (any(isnan(historyComp)) || any(isinf(historyComp))) {
        historyComp = compressHDR(current);
    }
    vec3 histYC = rgbToYCoCg(historyComp);
    vec3 clippedHistYC = clamp(histYC, boxMin, boxMax);
    vec3 clippedHist = yCoCgToRgb(clippedHistYC);

    vec3 currComp = compressHDR(current);

    // Transient HDR flash guard (e.g. Lightning Bolts lasting 2-4 ticks with depthWrite=false):
    // Prevents dark pre-strike storm history from crushing 91% of a lightning bolt's peak HDR radiance
    // before Bloom runs!
    float currLuma = luminance(current);
    float histLuma = luminance(expandHDR(clippedHist));
    float flashBoost = smoothstep(1.8, 5.5, currLuma) * smoothstep(1.4, 3.2, currLuma / max(histLuma, 0.08));

    // Increase current frame weight smoothly during rapid camera movement or sudden HDR flashes
    float baseAlpha = mix(0.09, 0.06, farBoost);
    float blendAlpha = max(mix(baseAlpha, 0.30, saturate(velocity * 0.04)), flashBoost * 0.88);

    // Suppress stale ground history at both leading and trailing edges.
    float shadowChange = (oldVis >= 0.0 && oldVis <= 1.0)
                       ? smoothstep(0.015, 0.18, abs(playerVis - oldVis)) : 1.0;
    blendAlpha = mix(blendAlpha, 1.0, shadowChange);

    vec3 resolvedComp = mix(clippedHist, currComp, blendAlpha);
    vec3 resolvedHDR  = expandHDR(resolvedComp);

    if (any(isnan(resolvedHDR)) || any(isinf(resolvedHDR))) {
        resolvedHDR = current;
    }

    outColor   = vec4(resolvedHDR, 1.0);
    outHistory = vec4(resolvedHDR, playerVis);
#endif
}
