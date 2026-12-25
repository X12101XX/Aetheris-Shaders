#version 330 compatibility
// ==============================================================================
// Aetheris Shaders — Translucent Terrain (Water, Stained Glass, Ice, Slime) VSH
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

in vec4 mc_Entity;

uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform vec3 cameraPosition;
uniform float frameTimeCounter;
uniform float viewWidth;
uniform float viewHeight;
uniform int frameCounter;

out vec2 texcoord;
out vec2 lmcoord;
out vec4 glcolor;
out vec3 viewNormal;
out vec3 feetPosOut;
flat out float vMatId;

void main() {
    texcoord = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
    vec2 rawLM = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;
    lmcoord = saturate((rawLM - 0.03125) / 0.9375);
    glcolor = gl_Color;

    int blockId = int(floor(mc_Entity.x + 0.5));
    int matId;
    if (blockId == 10001)      matId = MAT_WATER;
    else if (blockId == 10005) matId = MAT_ICE;
    else if (blockId == 10006) matId = MAT_GLASS;
    else if (blockId == 10014) matId = MAT_SLIME;
    else if (blockId == 10010 || blockId == 10016) matId = MAT_EMISSIVE_MAGIC;
    else                       matId = MAT_GLASS;
    vMatId = float(matId);

    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
    vec3 feetPos = (gbufferModelViewInverse * viewPos).xyz;

#ifdef WATER_WAVES
    // Gentle physical surface vertex swell on top water faces (never push bottom faces through ceilings)
    // 40*TAU is an exact integer multiple of both 2*PI/0.75 and 2*PI/0.85 -> seamless far from world origin!
    if (matId == MAT_WATER && gl_Normal.y > 0.5) {
        vec3 wp = mod(feetPos + cameraPosition, 40.0 * TAU);
        float wt = mod(frameTimeCounter, 3600.0);
        float swell = sin(wp.x * 0.75 + wt * 1.8) * 0.032
                    + cos(wp.z * 0.85 - wt * 1.55) * 0.026;
        feetPos.y += (swell - 0.045) * WATER_WAVE_HEIGHT;
        viewPos = gbufferModelView * vec4(feetPos, 1.0);
    }
#endif

    feetPosOut = feetPos;
    viewNormal = safeNormalize(gl_NormalMatrix * gl_Normal);

    vec4 clipPos = gl_ProjectionMatrix * viewPos;
#ifdef TAA_ENABLED
    vec2 jitter = halton23(frameCounter) * (2.0 / vec2(max(viewWidth, 1.0), max(viewHeight, 1.0)));
    clipPos.xy += jitter * clipPos.w;
#endif
    gl_Position = clipPos;
}
