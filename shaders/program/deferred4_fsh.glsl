// ==============================================================================
// Aetheris Shaders — Deferred Pass 4 FSH: SVGF À-Trous Filter (Step = 2)
// Reads colortex11 -> Writes colortex6
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/lighting/svgf.glsl"

uniform sampler2D colortex11;

layout(location = 0) out vec4 outFiltered;

void main() {
    outFiltered = evaluateSVGFAtrous(colortex11, 2);
}
