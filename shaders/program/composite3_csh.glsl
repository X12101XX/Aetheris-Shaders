// ==============================================================================
// Aetheris Shaders — Composite Compute Pass 3: Luminance Histogram Accumulation
// Accumulates center-weighted log2 luminance into 64 bins (AutoExposureBuffer).
// Skips first-person hand pixels so bright tools never skew scene exposure.
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/post/exposure.glsl"

layout(local_size_x = 16, local_size_y = 16, local_size_z = 1) in;
const vec2 workGroupsRender = vec2(0.25, 0.25);

uniform sampler2D colortex0;
uniform sampler2D colortex2;
uniform sampler2D depthtex0;
uniform float viewWidth;
uniform float viewHeight;

shared uint localHist[64];

void main() {
    uint lid = gl_LocalInvocationIndex;
    if (lid < 64u) {
        localHist[lid] = 0u;
    }
    barrier();

#ifdef AUTO_EXPOSURE
    vec2 res = vec2(max(viewWidth, 1.0), max(viewHeight, 1.0));
    vec2 gridRes = max(vec2(gl_NumWorkGroups.xy * gl_WorkGroupSize.xy), vec2(1.0));
    vec2 uv = (vec2(gl_GlobalInvocationID.xy) + 0.5) / gridRes;

    if (uv.x < 0.999 && uv.y < 0.999) {
        float depth = textureLod(depthtex0, uv, 0.0).r;
        int matId = int(floor(textureLod(colortex2, uv, 0.0).b * 255.0 + 0.5));
        if (!isHandDepth(depth) && matId != MAT_HAND) {
            vec3 hdr = textureLod(colortex0, uv, 0.0).rgb;
            if (!any(isnan(hdr)) && !any(isinf(hdr))) {
                float luma = meteringLuminance(hdr);
                int bin = lumaToHistBin(luma);

                // Smooth center weighting (keeps edges relevant for large-area overexposure detection)
                vec2 p = uv * 2.0 - 1.0;
                float r2 = dot(p, p);
                uint w = uint(clamp(round(mix(4.0, 1.0, smoothstep(0.15, 1.35, r2))), 1.0, 4.0));
                atomicAdd(localHist[bin], w);
            }
        }
    }
#endif

    barrier();
    if (lid < 64u && localHist[lid] > 0u) {
        atomicAdd(histBins[lid], localHist[lid]);
    }
}
