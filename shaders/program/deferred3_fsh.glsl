// ==============================================================================
// Aetheris Shaders — Deferred Pass 3 FSH: SVGF À-Trous Filter (Step = 1)
// Reads colortex12 -> Writes colortex11
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/lighting/svgf.glsl"

uniform sampler2D colortex12;

layout(location = 0) out vec4 outFiltered;

void main() {
    outFiltered = evaluateSVGFAtrous(colortex12, 1);
}
