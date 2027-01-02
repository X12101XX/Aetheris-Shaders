// ==============================================================================
// Aetheris Shaders — Block Entities G-Buffer FSH
// Shared across all dimensions (incl. cosmic HDR End Portal galaxy vortex)
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/lighting/pbr.glsl"
#include "/lib/lighting/labpbr.glsl"

#ifdef LABPBR_SUPPORT
uniform sampler2D normals;
uniform mat4 gbufferModelView;
#endif

uniform sampler2D gtexture;
uniform float alphaTestRef;
uniform float frameTimeCounter;
uniform vec3 cameraPosition;

in vec2 texcoord;
in vec2 lmcoord;
in vec4 glcolor;
in vec3 viewNormal;
in vec3 feetPosOut;
flat in float vBEntityId;

layout(location = 0) out vec4 outAlbedo;
layout(location = 1) out vec4 outNormals;
layout(location = 2) out vec4 outMatLight;
layout(location = 3) out vec4 outPBR;

int mapBlockEntityMatId(int id) {
    if (id == 10008 || id == 10021 || id == 10027 || id == 10028) return MAT_EMISSIVE_WARM;
    if (id == 10009 || id == 10022 || id == 10023 || id == 10024 || id == 10029) return MAT_EMISSIVE_COOL;
    if (id == 10010 || id == 10025 || id == 10026) return MAT_EMISSIVE_MAGIC;
    if (id == 10011 || id == 10031) return MAT_METAL;
    if (id == 10012) return MAT_POLISHED;
    return MAT_DEFAULT;
}

void main() {
    int bEntityId = int(floor(vBEntityId + 0.5));
    vec4 tex = texture(gtexture, texcoord) * glcolor;
#ifdef LABPBR_SUPPORT
    // Evaluate the derivative frame and atlas gradients with the full quad
    // active. Block entities may lack at_tangent, including along cutouts.
    vec3 dx = mat3(gbufferModelView) * dFdx(feetPosOut);
    vec3 dy = mat3(gbufferModelView) * dFdy(feetPosOut);
    vec2 du = dFdx(texcoord), dv = dFdy(texcoord);
    vec4 sTex = textureGrad(specular, texcoord, du, dv);
    vec4 nTex = textureGrad(normals, texcoord, du, dv);
#endif
    if (bEntityId != 10016 && tex.a < max(alphaTestRef, 0.05)) {
        discard;
    }

    vec3 geoN = safeNormalize(viewNormal);
    vec3 albedoLinear = srgbToLinear(tex.rgb);
    int matId = mapBlockEntityMatId(bEntityId);
    vec4 pbr;
    vec3 surfN = geoN;
    float ao = 1.0;
#ifdef LABPBR_SUPPORT
    float det = du.x * dv.y - du.y * dv.x;
    if (bEntityId != 10016 && hasLabNormal(nTex)) {
        ao = nTex.b;
        if (abs(det) > 1e-12) {
            vec3 T = safeNormalize((dx * dv.y - dy * du.y) * sign(det));
            vec3 B = safeNormalize((dy * du.x - dx * dv.x) * sign(det));
            surfN = safeNormalize(mat3(T, B, geoN) * labTangentNormal(nTex.xy));
        }
    }
    if (hasLabSpecular(sTex)) pbr = packLabMaterial(sTex);
    else
#endif
        pbr = generateAutoPBR(tex.rgb, matId);

    if (bEntityId == 10016) {
        vec3 viewDir = safeNormalize(feetPosOut);
        vec2 uv1 = viewDir.xz / (abs(viewDir.y) + 0.38);
        vec2 uv2 = viewDir.xz / (abs(viewDir.y) + 0.20);
        float t = mod(frameTimeCounter, 3600.0) * 0.11;

        float warp = fbm2D(uv1 * 2.2 + vec2(t * 0.6, -t * 0.5), 3);
        float neb1 = fbm2D(uv1 * 3.1 + vec2(warp * 0.8 + t, -warp * 0.5 - t * 0.6), 4);
        float neb2 = fbm2D(uv2 * 5.2 - vec2(t * 0.9 - warp * 0.4, t * 0.7), 3);
        float vein = safePow(saturate(1.0 - abs(neb2 * 2.0 - 1.0)), 2.6);

        vec3 galaxy = vec3(0.002, 0.005, 0.012);
#ifdef DIMENSION_END
        galaxy += vec3(0.016, 0.048, 0.095) * safePow(smoothstep(0.36, 0.82, neb1), 1.8);
        galaxy += vec3(0.032, 0.135, 0.185) * vein * smoothstep(0.32, 0.78, neb1) * 0.90;
#else
        galaxy += vec3(0.055, 0.016, 0.145) * safePow(smoothstep(0.36, 0.82, neb1), 1.8);
        galaxy += vec3(0.014, 0.115, 0.175) * vein * smoothstep(0.32, 0.78, neb1) * 0.85;
#endif

        vec2 cell1 = floor(uv1 * 28.0);
        float h1 = hash12(cell1 + 7.1);
        if (h1 > 0.935) {
            vec2 jitter1 = (hash22(cell1 + 3.7) - 0.5) * 0.45;
            float d = length(fract(uv1 * 28.0) - 0.5 - jitter1);
            float tw = 0.72 + 0.28 * sin(frameTimeCounter * 3.2 + h1 * 90.0);
#ifdef DIMENSION_END
            vec3 starCol = mix(vec3(0.72, 0.90, 1.12), vec3(1.08, 0.94, 0.76), fract(h1 * 37.0));
#else
            vec3 starCol = mix(vec3(0.75, 0.92, 1.15), vec3(1.10, 0.82, 1.25), fract(h1 * 37.0));
#endif
            galaxy += starCol * exp(-d * d * 75.0) * 1.15 * tw;
        }
        vec2 cell2 = floor(uv2 * 48.0);
        float h2 = hash12(cell2 + 31.4);
        if (h2 > 0.955) {
            float d = length(fract(uv2 * 48.0) - 0.5);
            galaxy += vec3(0.58, 0.84, 1.08) * exp(-d * d * 95.0) * 0.72;
        }

        albedoLinear = galaxy;
        matId = MAT_EMISSIVE_MAGIC;
#ifdef DIMENSION_END
        pbr = vec4(0.92, 0.08, 0.0, 0.92);
#else
        pbr = vec4(0.92, 0.08, 0.0, 0.85);
#endif
    }

    outAlbedo   = vec4(albedoLinear, 1.0);
    outNormals  = vec4(encodeNormal(surfN), encodeNormal(geoN));
    outMatLight = vec4(lmcoord.x, lmcoord.y, float(matId) / 255.0, ao);
    outPBR      = pbr;
}
