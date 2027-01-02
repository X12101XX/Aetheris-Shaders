// The depth-writing core is unlit. The translucent sheath has no depth
// of its own and is resolved from the forward overlay after sky shading.
#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

uniform sampler2D gtexture;
in vec2 texcoord;
in vec4 glcolor;

layout(location = 0) out vec4 outAlbedo;
layout(location = 1) out vec4 outNormals;
layout(location = 2) out vec4 outMatLight;
layout(location = 3) out vec4 outPBR;
layout(location = 4) out vec4 outOverlay;

void main() {
    vec4 color = texture(gtexture, texcoord) * glcolor;
    if (color.a < 0.02) discard;
    vec3 lin = srgbToLinear(color.rgb);
    vec3 vivid = max(mix(vec3(luminance(lin)), lin, 1.24), vec3(0.0));
#ifdef DIMENSION_END
    // Full HDR pipeline in The End: restrained high-contrast orbital gateway / beacon beam
    vec3 beam = mix(vec3(luminance(lin)), lin, 1.05) * (3.2 * EMISSIVE_INTENSITY);
#else
    vec3 beam = vivid * (3.8 * EMISSIVE_INTENSITY);
#endif
    // All four G-buffer alpha values are 1 on the core, 0 on the sheath.
    // Source-alpha blending therefore leaves the underlying material intact.
    float core = step(0.99, glcolor.a);
    outAlbedo   = vec4(beam, core);
    outNormals  = vec4(0.5, 1.0, 0.5, core);
    outMatLight = vec4(1.0, 1.0, float(MAT_BEACON) / 255.0, core);
    outPBR      = vec4(0.0, 0.04, 0.0, core);
    outOverlay  = vec4(beam, (1.0 - core) * color.a);
}
