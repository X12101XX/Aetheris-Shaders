#version 330 compatibility
/* RENDERTARGETS: 5,6,7 */
// ==============================================================================
// Aetheris Shaders — Translucent G-Buffer (Water, Stained Glass, Ice, Slime) FSH
// Writes clean translucent attributes to colortex5/6/7 (keeps colortex0 untouched
// so composite.fsh can refract & blend the fully lit seafloor behind the water!)
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/water/water.glsl"

uniform sampler2D gtexture;
uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform vec3 cameraPosition;
uniform float frameTimeCounter;
uniform float rainStrength;

in vec2 texcoord;
in vec2 lmcoord;
in vec4 glcolor;
in vec3 viewNormal;
in vec3 feetPosOut;
flat in float vMatId;

// Disable hardware blend artifacts by writing clean alpha = 1.0 to data buffers!
layout(location = 0) out vec4 outTransAlbedo;   // colortex5: linear tint RGB + real opacity A
layout(location = 1) out vec4 outTransNormals;  // colortex6: encoded view wave normal + geo normal
layout(location = 2) out vec4 outTransData;     // colortex7: blocklight, skylight, matId/255, mask=1.0

void main() {
    float footprint = max(length(dFdx(feetPosOut)), length(dFdy(feetPosOut)));
    int matId = int(floor(vMatId + 0.5));
    vec4 texSample = texture(gtexture, texcoord);
    if (matId != MAT_WATER && texSample.a < 0.02) {
        discard;
    }

    vec3 viewGeoN  = safeNormalize(viewNormal);
    vec3 worldGeoN = viewDirToWorld(viewGeoN, gbufferModelViewInverse);
    vec3 worldPos  = feetPosOut + mod(cameraPosition, WATER_PERIOD);
    float viewDist = length(feetPosOut);

    vec3 viewSurfN = viewGeoN;
    // With separateAo = true, glcolor.a holds vanilla AO rather than opacity — keep texSample.a pure!
    vec3 linearTint = srgbToLinear(texSample.rgb * glcolor.rgb);
    float opacity = texSample.a;

    if (matId == MAT_WATER) {
        // Calmer waves in murky swamps, livelier chop in cold oceans (derived from biome tint)
        float biomeWaveScale = 1.0;
#ifdef BIOME_WATER
        float swampCalm = smoothstep(-0.04, 0.14, glcolor.g - glcolor.b) * smoothstep(0.58, 0.30, glcolor.b);
        float coldChop  = smoothstep(0.42, 0.22, glcolor.g) * smoothstep(0.68, 0.86, glcolor.b) * (1.0 - swampCalm);
        biomeWaveScale  = mix(1.0, 0.62, swampCalm) * mix(1.0, 1.16, coldChop);
#endif
        vec3 worldWaveN = computeWaterNormal(worldPos, worldGeoN, frameTimeCounter, rainStrength, viewDist, biomeWaveScale, footprint);
        viewSurfN = worldDirToView(worldWaveN, gbufferModelView);
        // Pass pure sRGB biome water colormap cleanly to composite_fsh for exact biome optics!
        linearTint = clamp(glcolor.rgb, vec3(0.02), vec3(1.0));
        opacity = 1.0; // Handled physically via Beer-Lambert depth in composite.fsh
    }

    outTransAlbedo  = vec4(linearTint, opacity);
    outTransNormals = vec4(encodeNormal(viewSurfN), encodeNormal(viewGeoN));
    outTransData    = vec4(lmcoord.x, lmcoord.y, float(matId) / 255.0, 1.0);
}
