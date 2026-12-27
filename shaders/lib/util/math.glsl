// ==============================================================================
// Aetheris Shaders — Core Math, Encoding, Noise & Dithering Utilities
// ==============================================================================
#ifndef AETHERIS_MATH_GLSL
#define AETHERIS_MATH_GLSL

const float PI      = 3.14159265359;
const float TAU     = 6.28318530718;
const float HALF_PI = 1.57079632679;
const float INV_PI  = 0.31830988618;
const float EPS     = 1e-5;

float saturate(float x) { return clamp(x, 0.0, 1.0); }
vec2  saturate(vec2 x)  { return clamp(x, vec2(0.0), vec2(1.0)); }
vec3  saturate(vec3 x)  { return clamp(x, vec3(0.0), vec3(1.0)); }
vec4  saturate(vec4 x)  { return clamp(x, vec4(0.0), vec4(1.0)); }

float sq(float x)   { return x * x; }
vec3  sq(vec3 x)    { return x * x; }
float cube(float x) { return x * x * x; }
float pow4(float x) { float x2 = x * x; return x2 * x2; }
float pow5(float x) { float x2 = x * x; return x2 * x2 * x; }

float maxOf(vec3 v) { return max(v.x, max(v.y, v.z)); }
float minOf(vec3 v) { return min(v.x, min(v.y, v.z)); }

float remap(float val, float inMin, float inMax, float outMin, float outMax) {
    float t = saturate((val - inMin) / max(inMax - inMin, EPS));
    return mix(outMin, outMax, t);
}

float luminance(vec3 c) {
    return dot(c, vec3(0.2126, 0.7152, 0.0722));
}

vec3 safeNormalize(vec3 v) {
    float l = length(v);
    return l > 1e-6 ? v / l : vec3(0.0, 1.0, 0.0);
}

// Accurate sRGB <-> Linear conversions (driver-safe at 0.0 for Vulkan/OpenGL)
vec3 srgbToLinear(vec3 c) {
    vec3 safe = max(c, vec3(0.0));
    return mix(vec3(0.0), pow(max(safe, vec3(1e-7)), vec3(2.2)), greaterThan(safe, vec3(0.0)));
}

vec3 linearToSrgb(vec3 c) {
    vec3 safe = max(c, vec3(0.0));
    return mix(vec3(0.0), pow(max(safe, vec3(1e-7)), vec3(1.0 / 2.2)), greaterThan(safe, vec3(0.0)));
}

// Driver-safe pow() for Vulkan/OpenGL/Metal (prevents NaN when base <= 0.0)
float safePow(float x, float y) {
    return x > 0.0 ? pow(max(x, 1e-7), y) : 0.0;
}

vec3 safePow(vec3 x, vec3 y) {
    vec3 safe = max(x, vec3(0.0));
    return mix(vec3(0.0), pow(max(safe, vec3(1e-7)), y), greaterThan(safe, vec3(0.0)));
}

// ------------------------------------------------------------------------------
// Octahedral Unit Vector Encoding (packs 3D normal into vec2 in [0, 1])
// ------------------------------------------------------------------------------
vec2 octWrap(vec2 v) {
    vec2 s = vec2(v.x >= 0.0 ? 1.0 : -1.0, v.y >= 0.0 ? 1.0 : -1.0);
    return (1.0 - abs(v.yx)) * s;
}

vec2 encodeNormal(vec3 n) {
    vec3 v = safeNormalize(n);
    v /= (abs(v.x) + abs(v.y) + abs(v.z) + 1e-6);
    vec2 enc = v.z >= 0.0 ? v.xy : octWrap(v.xy);
    return enc * 0.5 + 0.5;
}

vec3 decodeNormal(vec2 enc) {
    vec2 f = enc * 2.0 - 1.0;
    vec3 n = vec3(f.x, f.y, 1.0 - abs(f.x) - abs(f.y));
    float t = saturate(-n.z);
    n.x += n.x >= 0.0 ? -t : t;
    n.y += n.y >= 0.0 ? -t : t;
    return safeNormalize(n);
}

// ------------------------------------------------------------------------------
// High-Quality Interleaved Gradient Noise & Temporal Golden-Ratio Shift
// ------------------------------------------------------------------------------
float ign(vec2 pixelCoord) {
    vec3 magic = vec3(0.06711056, 0.00583715, 52.9829189);
    return fract(magic.z * fract(dot(pixelCoord, magic.xy)));
}

float ignTemporal(vec2 pixelCoord, int frameCounter) {
    float frame = float(frameCounter & 63);
    return fract(ign(pixelCoord + 5.588238 * frame));
}

// Vogel Disk Golden-Angle Sampling Pattern
vec2 vogelDiskSample(int idx, int sampleCount, float phi) {
    const float goldenAngle = 2.399963229728653;
    float r = sqrt((float(idx) + 0.5) / max(float(sampleCount), 1.0));
    float theta = float(idx) * goldenAngle + phi;
    return vec2(cos(theta), sin(theta)) * r;
}

// Halton (2, 3) Sub-Pixel Jitter for TAA (16-frame cycle)
vec2 halton23(int index) {
    const vec2 offsets[16] = vec2[16](
        vec2(0.500000, 0.333333), vec2(0.250000, 0.666667),
        vec2(0.750000, 0.111111), vec2(0.125000, 0.444444),
        vec2(0.625000, 0.777778), vec2(0.375000, 0.222222),
        vec2(0.875000, 0.555556), vec2(0.062500, 0.888889),
        vec2(0.562500, 0.037037), vec2(0.312500, 0.370370),
        vec2(0.812500, 0.703704), vec2(0.187500, 0.148148),
        vec2(0.687500, 0.481481), vec2(0.437500, 0.814815),
        vec2(0.937500, 0.259259), vec2(0.031250, 0.592593)
    );
    return offsets[index & 15] - 0.5;
}

// ------------------------------------------------------------------------------
// Procedural Hashes & Smooth Multi-Octave Value Noise (2D / 3D)
// ------------------------------------------------------------------------------
float hash12(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

vec2 hash22(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.xx + p3.yz) * p3.zy);
}

float hash13(vec3 p3) {
    p3 = fract(p3 * 0.1031);
    p3 += dot(p3, p3.zyx + 31.32);
    return fract((p3.x + p3.y) * p3.z);
}

vec3 hash33(vec3 p3) {
    p3 = fract(p3 * vec3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yxz + 33.33);
    return fract((p3.xxy + p3.yxx) * p3.zyx);
}

// Omitted Worley centres are at least 1.0 - 0.34 away. Fade out before that boundary.
// Compact domes keep the eight-cell search continuous.
float worley3DFast(vec3 p) {
    vec3 base = floor(p - 0.5);
    vec3 f = p - base; // guaranteed in [0.5, 1.5)
    float minDist2 = 4.0;
    for (int z = 0; z <= 1; z++) {
        for (int y = 0; y <= 1; y++) {
            for (int x = 0; x <= 1; x++) {
                vec3 cell = vec3(float(x), float(y), float(z));
                vec3 h = hash33(base + cell);
                vec3 diff = (cell + 0.5 + (h - 0.5) * 0.68) - f;
                minDist2 = min(minDist2, dot(diff, diff));
            }
        }
    }
    return 1.0 - smoothstep(0.0, 0.4356, minDist2);
}

// Periodic gradient noise. Wrap lattice corners separately so crossing the
// camera's 256-block origin leaves both the field and its derivatives intact.
vec2 periodicGradient(vec2 cell) {
    vec2 g = hash22(mod(cell, 256.0) + vec2(19.0, 73.0)) * 2.0 - 1.0;
    return g * inversesqrt(max(dot(g, g), 1e-6));
}

// Value in x, analytic derivatives in yz. Scalar callers can discard the slope.
vec3 gradientNoiseWithSlope(vec2 p) {
    vec2 i = floor(p), f = fract(p);
    vec2 a = periodicGradient(i);
    vec2 b = periodicGradient(i + vec2(1,0));
    vec2 c = periodicGradient(i + vec2(0,1));
    vec2 d = periodicGradient(i + 1.0);
    vec4 h = vec4(dot(a,f), dot(b,f-vec2(1,0)), dot(c,f-vec2(0,1)), dot(d,f-1.0));
    vec2 u = f*f*f * (f * (6.0*f - 15.0) + 10.0);
    vec2 du = 30.0 * f*f * (f-1.0)*(f-1.0);
    vec2 rows = mix(h.xz, h.yw, u.x);
    vec2 slope = mix(mix(a,b,u.x), mix(c,d,u.x), u.y)
               + du * vec2(mix(h.y-h.x, h.w-h.z, u.y), rows.y-rows.x);
    return vec3(mix(rows.x, rows.y, u.y), slope);
}

float gradientNoise2D(vec2 p) {
    return gradientNoiseWithSlope(p).x;
}

float valueNoise2D(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    float a = hash12(i + vec2(0.0, 0.0));
    float b = hash12(i + vec2(1.0, 0.0));
    float c = hash12(i + vec2(0.0, 1.0));
    float d = hash12(i + vec2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float valueNoise3D(vec3 p) {
    vec3 i = floor(p);
    vec3 f = fract(p);
    vec3 u = f * f * (3.0 - 2.0 * f);

    float n000 = hash13(i + vec3(0.0, 0.0, 0.0));
    float n100 = hash13(i + vec3(1.0, 0.0, 0.0));
    float n010 = hash13(i + vec3(0.0, 1.0, 0.0));
    float n110 = hash13(i + vec3(1.0, 1.0, 0.0));
    float n001 = hash13(i + vec3(0.0, 0.0, 1.0));
    float n101 = hash13(i + vec3(1.0, 0.0, 1.0));
    float n011 = hash13(i + vec3(0.0, 1.0, 1.0));
    float n111 = hash13(i + vec3(1.0, 1.0, 1.0));

    float nx00 = mix(n000, n100, u.x);
    float nx10 = mix(n010, n110, u.x);
    float nx01 = mix(n001, n101, u.x);
    float nx11 = mix(n011, n111, u.x);

    return mix(mix(nx00, nx10, u.y), mix(nx01, nx11, u.y), u.z);
}

// Hardware-accelerated C1-smooth 2D value noise via Iris noisetex (1 textureLod tap, world-border safe)
float smoothTexNoise2D(sampler2D noiseTex, vec2 p, float noiseRes) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    vec2 uv = (mod(i, noiseRes) + f + 0.5) / noiseRes;
    return textureLod(noiseTex, uv, 0.0).r;
}

// Hardware-accelerated C1-smooth 3D value noise via Iris noisetex (2 textureLod taps, LOD-safe in raymarch loops)
float smoothTexNoise3D(sampler2D noiseTex, vec3 p, float noiseRes) {
    vec3 i = floor(p);
    vec3 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float invRes = 1.0 / noiseRes;
    vec3 im = mod(i, noiseRes);
    const vec2 zStep = vec2(37.0, 17.0);
    vec2 uvBase = im.xy + f.xy + 0.5;
    vec2 uv0 = (uvBase + zStep * im.z) * invRes;
    vec2 uv1 = uv0 + zStep * invRes;
    float n0 = textureLod(noiseTex, uv0, 0.0).r;
    float n1 = textureLod(noiseTex, uv1, 0.0).r;
    return mix(n0, n1, f.z);
}

float texFbm2D(sampler2D noiseTex, vec2 p, int octaves, float noiseRes) {
    float val = 0.0;
    float amp = 0.5;
    float norm = 0.0;
    const mat2 rot = mat2(0.80, -0.60, 0.60, 0.80);
    for (int i = 0; i < octaves; i++) {
        val += amp * smoothTexNoise2D(noiseTex, p, noiseRes);
        norm += amp;
        p = rot * p * 2.03 + vec2(17.1, 31.7);
        amp *= 0.5;
    }
    return val / max(norm, 1e-4);
}

float texFbm3D(sampler2D noiseTex, vec3 p, int octaves, float noiseRes) {
    float val = 0.0;
    float amp = 0.5;
    float norm = 0.0;
    for (int i = 0; i < octaves; i++) {
        val += amp * smoothTexNoise3D(noiseTex, p, noiseRes);
        norm += amp;
        p = p * 2.02 + vec3(13.7, 29.3, 47.1);
        amp *= 0.5;
    }
    return val / max(norm, 1e-4);
}

float fbm2D(vec2 p, int octaves) {
    float val = 0.0;
    float amp = 0.5;
    const mat2 rot = mat2(0.80, -0.60, 0.60, 0.80);
    for (int i = 0; i < octaves; i++) {
        val += amp * valueNoise2D(p);
        p = rot * p * 2.03 + vec2(17.1, 31.7);
        amp *= 0.5;
    }
    return val;
}

float fbm3D(vec3 p, int octaves) {
    float val = 0.0;
    float amp = 0.5;
    for (int i = 0; i < octaves; i++) {
        val += amp * valueNoise3D(p);
        p = p * 2.02 + vec3(13.7, 29.3, 47.1);
        amp *= 0.5;
    }
    return val;
}

// Henyey-Greenstein Phase Function
float phaseHG(float cosTheta, float g) {
    float g2 = g * g;
    float denom = max(1.0 + g2 - 2.0 * g * cosTheta, 1e-4);
    return (1.0 - g2) / (4.0 * PI * denom * sqrt(denom));
}

// Dual-lobe Henyey-Greenstein Phase Function (forward Mie peak + soft back-scattering)
float dualPhaseHG(float cosTheta, float gFwd, float gBack, float backWeight) {
    return mix(phaseHG(cosTheta, gFwd), phaseHG(cosTheta, gBack), backWeight);
}

#endif
