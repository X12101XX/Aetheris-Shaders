// ==============================================================================
// Aetheris Shaders — Deferred Pass 4 FSH: SVGF À-Trous Filter (Step = 2)
// Reads colortex10 -> Writes colortex11
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/lighting/svgf.glsl"

uniform sampler2D colortex10;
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
    outFiltered = evaluateSVGFAtrous(colortex10, depthtex0, colortex1, texcoord, texel, near, far, 2);
}
