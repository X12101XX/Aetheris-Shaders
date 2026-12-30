// Entity geometry, enchanted glint and glowing outlines must produce the
// same clip-space coordinates before the depth test.
#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"

uniform float viewWidth;
uniform float viewHeight;
uniform int frameCounter;
uniform int renderStage;

out vec2 texcoord;
out vec4 glcolor;

#ifndef ENTITY_OVERLAY
#include "/lib/util/entity_fire.glsl"
uniform int entityId;
out vec2 lmcoord;
out vec3 viewNormal;
flat out float vEntId;
#endif

void main() {
    texcoord = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
    glcolor = gl_Color;
#ifndef ENTITY_OVERLAY
    vec2 rawLM = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;
    lmcoord = saturate((rawLM - 0.03125) / 0.9375);
    vEntId = float(entityId);
    entityFireMaterial = identifyEntityFlame(texcoord, lmcoord.x, glcolor.rgb);
    viewNormal = safeNormalize(gl_NormalMatrix * gl_Normal);
#endif

    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
    vec4 clipPos = gl_ProjectionMatrix * viewPos;
#ifdef TAA_ENABLED
    bool jittered = true;
    // Glint can also be drawn on the unjittered first-person item.
#ifdef MC_RENDER_STAGE_HAND_SOLID
    jittered = renderStage != MC_RENDER_STAGE_HAND_SOLID;
#endif
#ifdef MC_RENDER_STAGE_HAND_TRANSLUCENT
    jittered = jittered && renderStage != MC_RENDER_STAGE_HAND_TRANSLUCENT;
#endif
    if (jittered) {
        vec2 jitter = halton23(frameCounter) * (2.0 / vec2(max(viewWidth, 1.0), max(viewHeight, 1.0)));
        clipPos.xy += jitter * clipPos.w;
    }
#endif
    gl_Position = clipPos;
}
