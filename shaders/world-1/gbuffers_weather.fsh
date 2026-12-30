#version 330 compatibility
/* RENDERTARGETS: 13 */
// ==============================================================================
// Aetheris Shaders — Weather (Atmospheric Rain Streaks & Soft Snowflakes) FSH
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/atmosphere/sky.glsl"

uniform sampler2D gtexture;
uniform mat4 gbufferModelViewInverse;
uniform vec3 sunPosition;
uniform vec3 moonPosition;
uniform vec4 lightningBoltPosition;
uniform float rainStrength;
uniform float thunderStrength;

in vec2 texcoord;
in vec2 lmcoord;
in vec4 glcolor;

layout(location = 0) out vec4 outColor;

void main() {
    vec4 tex = texture(gtexture, texcoord) * glcolor;
    if (tex.a < 0.05) {
        discard;
    }

    vec3 sunDir  = viewDirToWorld(safeNormalize(sunPosition), gbufferModelViewInverse);
    vec3 moonDir = viewDirToWorld(safeNormalize(moonPosition), gbufferModelViewInverse);
    AtmosphereParams atm = computeAtmosphereParams(sunDir, moonDir, rainStrength, thunderStrength);

    // Rain is blue-tinted in vanilla texture while snow is bright neutral white
    bool isSnow = (tex.r > 0.72 && tex.g > 0.72 && abs(tex.b - tex.r) < 0.15);

    vec3 baseCol = isSnow ? vec3(0.92, 0.96, 1.0) : vec3(0.62, 0.74, 0.88);
    vec3 litCol  = baseCol * (atm.skyHorizon * 0.85 + atm.directColor * 0.12 + vec3(0.06))
                 + vec3(1.0, 0.65, 0.30) * safePow(lmcoord.x, 2.2) * 0.95;

#ifdef LIGHTNING_EFFECTS
    if (lightningBoltPosition.w > 0.5) {
        float boltDist = length(lightningBoltPosition.xz);
        float flash = 1.0 / (1.0 + boltDist * boltDist * 0.0018);
        litCol += vec3(0.45, 0.72, 1.40) * flash * 0.95;
    }
#endif

    float alpha = isSnow ? tex.a * 0.72 : tex.a * 0.34;
    outColor = vec4(litCol, alpha);
}
