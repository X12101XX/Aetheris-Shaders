// ==============================================================================
// Aetheris Shaders — Deferred Pass 5 FSH: SVGF À-Trous Filter (Step = 4)
// Reads colortex6 + colortex7 -> Writes colortex11
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/lighting/svgf.glsl"

uniform sampler2D colortex6;
uniform sampler2D colortex7;

layout(location = 0) out vec4 outFiltered;

void main() {
    outFiltered = evaluateSVGFAtrous(colortex6, 4);
    // Preserve sharp material normals and avoid reprojecting the lamp footprint.
    outFiltered.rgb += texelFetch(colortex7, ivec2(gl_FragCoord.xy), 0).rgb;
    float limit = 28.0 * float(RT_COLORED_LIGHT_STRENGTH);
    outFiltered.rgb *= limit / max(limit, maxOf(outFiltered.rgb));
}
