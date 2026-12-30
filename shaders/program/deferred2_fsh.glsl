// SVGF temporal accumulation. All three persistent buffers are RGBA16F.
// colortex9  = luminance variance, max channel variance, block light, sky visibility
// colortex10 = positive view depth, octahedral world normal, history length
// colortex12 = irradiance RGB, estimated variance of the accumulated luminance

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"

uniform sampler2D depthtex0;
uniform sampler2D colortex1;
uniform sampler2D colortex2;
uniform sampler2D colortex9;
uniform sampler2D colortex10;
uniform sampler2D colortex11;
uniform sampler2D colortex12;

uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferPreviousModelView;
uniform mat4 gbufferPreviousProjection;
uniform vec3 cameraPosition;
uniform vec3 previousCameraPosition;
uniform int frameCounter;

in vec2 texcoord;

layout(location = 0) out vec4 outNoiseSky;
layout(location = 1) out vec4 outHistMeta;
layout(location = 2) out vec4 outAtrousIn;

// Validate the four taps before interpolating. Filtering depth or octahedral
// normals first can invent a surface between a foreground edge and its background.
float gatherHistory(vec3 feetPos, vec3 worldN, ivec2 size, float blockLight,
                    out vec4 history, out vec2 noise) {
    noise = vec2(0.0);
    history = vec4(0.0);
    vec3 prevFeet = feetPos + (cameraPosition - previousCameraPosition);
    vec3 prevView = feetToView(prevFeet, gbufferPreviousModelView);
    vec4 clip = gbufferPreviousProjection * vec4(prevView, 1.0);
    if (clip.w <= 0.0 || prevView.z >= 0.0) return 0.0;
    vec2 uv = clip.xy / clip.w * 0.5 + 0.5 + rasterJitterUV(frameCounter - 1, size);
    if (any(lessThan(uv, vec2(0.0))) || any(greaterThanEqual(uv, vec2(1.0)))) return 0.0;

    vec2 pixel = uv * vec2(size) - 0.5;
    ivec2 base = ivec2(floor(pixel));
    vec2 f = fract(pixel);
    vec3 prevN = worldDirToView(worldN, gbufferPreviousModelView);
    vec2 pixelScale = 2.0 / (vec2(size) * vec2(gbufferPreviousProjection[0][0], gbufferPreviousProjection[1][1]));
    float weight = 0.0;
    float age = 0.0;
    for (int y = 0; y < 2; ++y) {
        for (int x = 0; x < 2; ++x) {
            ivec2 p = base + ivec2(x, y);
            if (any(lessThan(p, ivec2(0))) || any(greaterThanEqual(p, size))) continue;
            vec4 meta = texelFetch(colortex10, p, 0);
            if (!(meta.a >= 1.0 && meta.a <= 16.0 && meta.r > 0.0)) continue;
            if (dot(worldN, decodeNormal(meta.gb)) < 0.90) continue;

            // Compare against the receiver plane so slanted surfaces retain history.
            float dz = meta.r + prevView.z;
            vec3 delta = prevView * (dz / -prevView.z);
            delta.xy += (vec2(p) - pixel) * pixelScale * meta.r;
            if (abs(dz) > max(0.15, -prevView.z * 0.05) ||
                abs(dot(prevN, delta)) > max(0.025, -prevView.z * 0.0015)) continue;

            vec4 noiseSky = texelFetch(colortex9, p, 0);
            // Only use the lightmap to invalidate stale lighting after a block update.
            if (abs(noiseSky.b - blockLight) > 0.10) continue;
            vec3 irradiance = texelFetch(colortex12, p, 0).rgb;
            if (any(isnan(noiseSky)) || any(isinf(noiseSky)) ||
                any(isnan(irradiance)) || any(isinf(irradiance))) continue;
            vec2 w = mix(1.0 - f, f, vec2(x, y));
            float tapWeight = w.x * w.y;
            history += vec4(irradiance, noiseSky.a) * tapWeight;
            noise += noiseSky.rg * tapWeight;
            age += meta.a * tapWeight;
            weight += tapWeight;
        }
    }
    if (weight < 0.1) return 0.0;
    history /= weight;
    noise /= weight;
    return age / weight;
}

void main() {
    ivec2 size = textureSize(depthtex0, 0);
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    float depth = texelFetch(depthtex0, pixel, 0).r;
    vec4 current = max(texelFetch(colortex11, pixel, 0), vec4(0.0));
    if (any(isnan(current)) || any(isinf(current))) current = vec4(0.0);
    if (depth >= 0.9999 || isHandMaterial(materialAt(colortex2, pixel))) {
        outNoiseSky = vec4(0.0, 0.0, 0.0, current.a);
        outHistMeta = vec4(0.0);
        outAtrousIn = vec4(current.rgb, 0.0);
        return;
    }

    vec2 uv = texcoord - rasterJitterUV(frameCounter, size);
    vec3 viewPos = screenToView(vec3(uv, depth), gbufferProjectionInverse);
    vec3 viewN = decodeNormal(texelFetch(colortex1, pixel, 0).zw);
    vec3 worldN = viewDirToWorld(viewN, gbufferModelViewInverse);
    vec3 feetPos = viewToFeet(viewPos, gbufferModelViewInverse);

    // Estimate current noise only from the same surface.
    vec4 sum = current;
    vec4 sumSq = current * current;
    float lumSq = sq(luminance(current.rgb));
    float count = 1.0;
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            if (x == 0 && y == 0) continue;
            ivec2 p = pixel + ivec2(x, y);
            if (any(lessThan(p, ivec2(0))) || any(greaterThanEqual(p, size))) continue;
            float d = texelFetch(depthtex0, p, 0).r;
            if (d >= 0.9999 || isHandMaterial(materialAt(colortex2, p))) continue;
            vec3 pos = screenToView(vec3(uv + vec2(x, y) / vec2(size), d), gbufferProjectionInverse);
            if (abs(dot(pos - viewPos, viewN)) > max(0.025, -viewPos.z * 0.0015)) continue;
            if (dot(viewN, decodeNormal(texelFetch(colortex1, p, 0).zw)) < 0.90) continue;
            vec4 s = max(texelFetch(colortex11, p, 0), vec4(0.0));
            if (any(isnan(s)) || any(isinf(s))) continue;
            sum += s;
            sumSq += s * s;
            lumSq += sq(luminance(s.rgb));
            count += 1.0;
        }
    }
    vec4 mean = sum / count;
    vec4 spatialVar = max(sumSq / count - mean * mean, vec4(0.0));

    float blockLight = texelFetch(colortex2, pixel, 0).r;
    vec4 history;
    vec2 prevNoise;
    float age = gatherHistory(feetPos, worldN, size, blockLight, history, prevNoise);
    float nextAge = min(age + 1.0, 16.0);
    float alpha = 1.0 / nextAge;
    vec4 result = current;
    float lumVar = max(lumSq / count - sq(luminance(mean.rgb)), 0.0);
    vec2 noise = vec2(lumVar, maxOf(spatialVar.rgb));
    if (age > 0.0) {
        // A whole 3x3 neighbourhood can miss a small emitter. Keep the recent
        // noise estimate so one such frame cannot clamp the history to black.
        vec3 sigma = sqrt(max(spatialVar.rgb, vec3(prevNoise.y)));
        vec4 radius = 2.5 * vec4(sigma, sqrt(spatialVar.a)) + vec4(0.035, 0.035, 0.035, 0.06);
        vec4 bounded = clamp(history, mean - radius, mean + radius);
        float change = luminance(abs(mean.rgb - history.rgb)) / (luminance(sigma) + 0.035);
        alpha = max(alpha, 0.5 * smoothstep(2.0, 4.0, change));
        result.rgb = mix(bounded.rgb, current.rgb, alpha);
        result.a = mix(bounded.a, current.a, 1.0 / nextAge);
        noise = mix(prevNoise, noise, max(alpha, 0.2));
    }

    outNoiseSky = vec4(noise, blockLight, result.a);
    outHistMeta = vec4(-viewPos.z, encodeNormal(worldN), nextAge);
    outAtrousIn = vec4(result.rgb, min(noise.x * alpha, 256.0));
}
