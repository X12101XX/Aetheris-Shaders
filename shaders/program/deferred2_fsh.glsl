// ==============================================================================
// Aetheris Shaders — Deferred Pass 2 FSH
// SVGF Temporal Reprojection & Variance Estimation
// Reprojects raw RT irradiance (colortex11) against history (colortex9/10)
// Outputs:
//   colortex9  : updated temporal irradiance RGB + historyLen A
//   colortex10 : depth R + encoded worldGeoN GB + luminance variance A
//   colortex12 : accumulated irradiance RGB + variance A (feeds À-Trous Passes)
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"

uniform sampler2D depthtex0;
uniform sampler2D colortex1;  // Current encoded view normals (geoN in .zw)
uniform sampler2D colortex9;  // Previous temporal irradiance RGB + historyLen A
uniform sampler2D colortex10; // Previous depth R + encoded worldGeoN GB + variance A
uniform sampler2D colortex11; // Current raw RT irradiance RGB + skyRTVis A

uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferPreviousModelView;
uniform mat4 gbufferPreviousProjection;
uniform mat4 gbufferPreviousModelViewInverse;
uniform mat4 gbufferPreviousProjectionInverse;

uniform vec3 cameraPosition;
uniform vec3 previousCameraPosition;
uniform float viewWidth;
uniform float viewHeight;

in vec2 texcoord;

layout(location = 0) out vec4 outHistIrrad;
layout(location = 1) out vec4 outHistMeta;
layout(location = 2) out vec4 outAtrousIn;

void main() {
    float depth = texture(depthtex0, texcoord).r;
    vec3 currIrrad = max(texture(colortex11, texcoord).rgb, vec3(0.0));
    if (any(isnan(currIrrad)) || any(isinf(currIrrad))) currIrrad = vec3(0.0);

    if (depth >= 0.9999 || isHandDepth(depth)) {
        outHistIrrad = vec4(currIrrad, 0.0);
        outHistMeta  = vec4(depth, 0.5, 0.5, 0.0);
        outAtrousIn  = vec4(currIrrad, 0.0);
        return;
    }

    vec3 viewPos    = screenToView(vec3(texcoord, depth), gbufferProjectionInverse);
    vec3 feetPos    = viewToFeet(viewPos, gbufferModelViewInverse);
    vec3 worldGeoN  = viewDirToWorld(decodeNormal(texture(colortex1, texcoord).zw), gbufferModelViewInverse);
    vec2 encWorldN  = encodeNormal(worldGeoN);

    // 3x3 spatial moments for anti-firefly clamping & fresh-pixel variance estimate
    vec2 texel = 1.0 / vec2(max(viewWidth, 1.0), max(viewHeight, 1.0));
    vec3 m1 = vec3(0.0);
    vec3 m2 = vec3(0.0);
    float l1 = 0.0;
    float l2 = 0.0;
    float validCount = 0.0;
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            vec2 offUV = clamp(texcoord + vec2(float(dx), float(dy)) * texel, vec2(0.001), vec2(0.999));
            float sd = texture(depthtex0, offUV).r;
            if (sd >= 0.9998 || isHandDepth(sd)) continue;
            vec3 s = max(texture(colortex11, offUV).rgb, vec3(0.0));
            if (any(isnan(s)) || any(isinf(s))) continue;
            m1 += s;
            m2 += s * s;
            float sl = luminance(s);
            l1 += sl;
            l2 += sl * sl;
            validCount += 1.0;
        }
    }
    float invC = 1.0 / max(validCount, 1.0);
    vec3 meanRGB = m1 * invC;
    vec3 stdRGB  = sqrt(max(m2 * invC - meanRGB * meanRGB, vec3(0.0)));
    float meanL  = l1 * invC;
    float spatialVar = max(l2 * invC - meanL * meanL, 0.0);

    // Reproject world position to previous frame
    vec3 prevFeet = feetPos + (cameraPosition - previousCameraPosition);
    vec4 prevView = gbufferPreviousModelView * vec4(prevFeet, 1.0);
    vec4 prevClip = gbufferPreviousProjection * prevView;
    vec2 prevUV   = (prevClip.xy / max(abs(prevClip.w), 1e-6)) * 0.5 + 0.5;

    bool validHistory = false;
    vec3 prevIrrad = vec3(0.0);
    float prevHistLen = 0.0;
    float prevVar = spatialVar;

    if (prevClip.w > 0.0 && prevUV.x > 0.002 && prevUV.x < 0.998 && prevUV.y > 0.002 && prevUV.y < 0.998) {
        vec4 prevMeta = texture(colortex10, prevUV);
        float prevDepth = prevMeta.r;
        if (prevDepth > 0.0 && prevDepth < 0.9998 && !isHandDepth(prevDepth)) {
            vec3 prevSurfView = screenToView(vec3(prevUV, prevDepth), gbufferPreviousProjectionInverse);
            vec3 prevSurfFeet = viewToFeet(prevSurfView, gbufferPreviousModelViewInverse);
            float posErr = length(prevSurfFeet - prevFeet);
            float posTol = max(length(feetPos) * 0.045, 0.25);

            vec3 prevGeoN = decodeNormal(prevMeta.gb);
            float nDot = dot(worldGeoN, prevGeoN);

            if (posErr < posTol && nDot > 0.85) {
                vec4 hSample = texture(colortex9, prevUV);
                prevIrrad = max(hSample.rgb, vec3(0.0));
                if (!any(isnan(prevIrrad)) && !any(isinf(prevIrrad))) {
                    prevHistLen = clamp(hSample.a, 0.0, 16.0);
                    prevVar = max(prevMeta.a, 0.0);
                    validHistory = true;
                }
            }
        }
    }

    vec3 accumIrrad = currIrrad;
    float nextHistLen = 1.0;
    float outVar = spatialVar;

    if (validHistory) {
        // Gentle anti-firefly variance clamp lets dramatic light changes respond quickly
        vec3 clampMin = max(meanRGB - stdRGB * 2.8, vec3(0.0));
        vec3 clampMax = meanRGB + stdRGB * 2.8 + vec3(0.08);
        vec3 clampedPrev = clamp(prevIrrad, clampMin, clampMax);

        nextHistLen = min(prevHistLen + 1.0, 16.0);
        float alpha = max(1.0 / nextHistLen, 0.0625);
        // Respond rapidly when a torch/lava is placed or removed nearby
        float currL = luminance(currIrrad);
        float prevL = luminance(clampedPrev);
        float relJump = abs(currL - prevL) / max(max(currL, prevL), 0.15);
        alpha = max(alpha, smoothstep(0.65, 1.45, relJump) * 0.45);

        accumIrrad = mix(clampedPrev, currIrrad, alpha);
        float instVar = sq(currL - luminance(accumIrrad));
        outVar = mix(prevVar, mix(spatialVar, instVar, 0.5), alpha);
    }

    outVar = clamp(outVar, 0.0, 64.0);
    outHistIrrad = vec4(max(accumIrrad, vec3(0.0)), nextHistLen);
    outHistMeta  = vec4(depth, encWorldN.x, encWorldN.y, outVar);
    outAtrousIn  = vec4(max(accumIrrad, vec3(0.0)), outVar);
}
