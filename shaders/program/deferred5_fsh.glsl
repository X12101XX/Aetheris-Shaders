// ==============================================================================
// Aetheris Shaders — Deferred Pass 5 FSH: SVGF À-Trous Filter (Step = 4)
// Reads colortex12 -> Writes colortex11
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/lighting/svgf.glsl"

uniform sampler2D colortex12;
uniform sampler2D colortex1;
uniform sampler2D depthtex0;
uniform float near;
uniform float far;
uniform float viewWidth;
uniform float viewHeight;

in vec2 texcoord;

layout(location = 0) out vec4 outFiltered;

void main() {
    vec2 texel = 1.0 / vec2(max(viewWidth, 1.0), max(viewHeight, 1.0));
    outFiltered = evaluateSVGFAtrous(colortex12, depthtex0, colortex1, texcoord, texel, near, far, 4);
}
