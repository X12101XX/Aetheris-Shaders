// ==============================================================================
// Aetheris Shaders — Global Configuration & Settings
// Compatible with Minecraft 1.20.1 - 26.4.1+ | Iris 1.7 - 1.12.5+ | Sodium 0.6 - 0.9.4+
// ==============================================================================
#ifndef AETHERIS_SETTINGS_GLSL
#define AETHERIS_SETTINGS_GLSL

// ------------------------------------------------------------------------------
// Iris Pipeline Constants (parsed directly by Iris)
// ------------------------------------------------------------------------------
const int   shadowMapResolution     = 2048;  // [1024 2048 3072 4096]
const float shadowDistance          = 160.0; // [96.0 128.0 160.0 192.0 256.0]
const float voxelDistance           = 64.0;
const float sunPathRotation         = -35.0; // [-50.0 -40.0 -35.0 -25.0 -15.0 0.0 15.0 25.0 35.0]
const float shadowIntervalSize      = 2.0;
const float shadowDistanceRenderMul = 1.0;
const bool  shadowHardwareFiltering = false;
const int   noiseTextureResolution  = 256;
const float ambientOcclusionLevel   = 1.0;
const float wetnessHalflife         = 50.0;
const float drynessHalflife         = 110.0;
const float eyeBrightnessHalflife   = 6.0;
const float centerDepthHalflife     = 1.0;

// ------------------------------------------------------------------------------
// Lighting, Shadows & Pure 3D Voxel Ray-Traced Colored Lighting
// ------------------------------------------------------------------------------
#define SHADOW_QUALITY 2             // [0 1 2 3]
#define COLORED_SHADOWS
#define CONTACT_SHADOWS
#define GTAO_ENABLED
#define GTAO_STRENGTH 1.0            // [0.5 0.75 1.0 1.25 1.5]
#define RT_GI
#define RT_GI_STRENGTH 1.0           // [0.4 0.7 1.0 1.35 1.75]
#define RT_SAMPLES 8                 // [4 6 8 12 16 24 32]
#define RT_MAX_STEPS 36              // [24 36 48 64]
#define RT_NEE_SAMPLES 4             // [2 4 6 8]
#define RT_BOUNCE_STRENGTH 1.15      // [0.5 0.85 1.15 1.45 1.8]
#define RT_COLORED_LIGHT_STRENGTH 1.25 // [0.6 0.9 1.25 1.55 1.9]
#define SUBSURFACE_SCATTERING
#define HANDHELD_LIGHT
#define EMISSIVE_INTENSITY 1.25      // [0.75 1.0 1.25 1.5 2.0]
#define FIRE_EFFECTS
#define LIGHTNING_EFFECTS

// ------------------------------------------------------------------------------
// Deep-Space End Dimension & End Flash (Minecraft 1.21.9+ / 26.x Iris)
// ------------------------------------------------------------------------------
#define END_BRIGHTNESS 1.0           // [0.6 0.8 1.0 1.25 1.5 1.8]
#define END_FLASH_EFFECTS
#define END_FLASH_STRENGTH 1.0       // [0.4 0.7 1.0 1.3 1.6]
#define END_FLASH_QUALITY 2          // [1 2 3]

// ------------------------------------------------------------------------------
// Nether Fantasy Dimension
// ------------------------------------------------------------------------------
#define NETHER_BRIGHTNESS 1.0        // [0.6 0.8 1.0 1.25 1.5 1.8]
#define NETHER_FOG_DENSITY 1.0       // [0.0 0.25 0.5 0.75 1.0 1.35 1.75]
#define NETHER_VOLUMETRIC_MIST
#define NETHER_BIOME_ATMOSPHERE
#define NETHER_BIOLUMINESCENCE

// ------------------------------------------------------------------------------
// Sky, Clouds & Volumetric Atmosphere
// ------------------------------------------------------------------------------
#define VOLUMETRIC_CLOUDS
#define PLANAR_CLOUDS
#define CLOUD_QUALITY 2              // [1 2 3]
#define CLOUD_COVERAGE 0.52          // [0.25 0.40 0.52 0.65 0.80]
#define CLOUD_ALTITUDE 220.0         // [140.0 180.0 220.0 280.0 360.0]
#define VOLUMETRIC_LIGHT
#define VL_SAMPLES 12                // [6 8 12 16 20 24]
#define VL_STRENGTH 1.0              // [0.4 0.7 1.0 1.4 1.8]
#define VOLUMETRIC_FOG
#define FOG_DENSITY 1.0              // [0.0 0.5 0.75 1.0 1.5 2.0]
#define NIGHT_STARS
#define NIGHT_AURORA
#define END_BLACKHOLE

// ------------------------------------------------------------------------------
// Water & Hybrid Ray-Traced Reflections
// ------------------------------------------------------------------------------
#define WATER_STYLE 0                // [0 1 2]
#define BIOME_WATER
#define WATER_WAVES
#define WATER_WAVE_HEIGHT 1.0        // [0.4 0.7 1.0 1.4 1.8]
#define WATER_CAUSTICS
#define CHROMATIC_CAUSTICS
#define WATER_REFRACTION
#define WATER_FOAM
#define RT_REFLECTIONS
#define SSR_REFLECTIONS
#define SSR_QUALITY 2                // [1 2 3]
#define PUDDLE_MODE 1                // [0 1 2]
#define PUDDLE_COVERAGE 1.25         // [0.6 0.9 1.25 1.6 2.0]

// ------------------------------------------------------------------------------
// World & Materials
// ------------------------------------------------------------------------------
#define WAVING_PLANTS
#define WAVING_LEAVES
#define WIND_STRENGTH 1.0            // [0.5 0.75 1.0 1.4 1.8]
#define AUTO_PBR
#define LABPBR_SUPPORT
#define PROCEDURAL_NORMALS
#define BUMP_STRENGTH 0.45           // [0.0 0.25 0.45 0.7 1.0]
#define GLOWING_ORES

// ------------------------------------------------------------------------------
// Post-Processing, Cinematic Contrast & Histogram Auto-Exposure
// ------------------------------------------------------------------------------
#define TAA_ENABLED
#define CAS_SHARPENING 0.45          // [0.0 0.25 0.45 0.65 0.85]
#define BLOOM_ENABLED
#define BLOOM_STRENGTH 1.0           // [0.3 0.6 1.0 1.4 1.8]
#define CINEMATIC_HALATION
#define HEAT_DISTORTION
#define TONEMAP_OPERATOR 0           // [0 1 2 3]
#define CONTRAST_STRENGTH 1.24       // [0.95 1.10 1.24 1.38 1.52]
#define HIGHLIGHT_ROLLOFF 1.0        // [0.65 0.85 1.0 1.25 1.5]
#define SHADOW_DEPTH 1.18            // [0.85 1.0 1.18 1.32 1.48]
#define AUTO_EXPOSURE
#define AUTO_EXP_HIGH_PERCENTILE 0.88 // [0.75 0.82 0.88 0.92 0.96]
#define AUTO_EXP_OVEREXPOSE_AREA 0.15 // [0.08 0.12 0.15 0.22 0.30]
#define AUTO_EXP_SPEED 1.0           // [0.5 0.75 1.0 1.5 2.5]
#define EXPOSURE 1.0                 // [0.7 0.85 0.95 1.0 1.05 1.15 1.3 1.5]
#define VIBRANCE 1.12                // [0.85 1.0 1.12 1.25 1.4]
#define VIGNETTE_STRENGTH 0.28       // [0.0 0.15 0.28 0.45 0.65]
#define LENS_FLARE

// ------------------------------------------------------------------------------
// Material ID Constants (shared across gbuffers, deferred, composite)
// ------------------------------------------------------------------------------
const int MAT_DEFAULT        = 0;
const int MAT_SKY            = 1;
const int MAT_WATER          = 2;
const int MAT_FOLIAGE        = 3;
const int MAT_LEAVES         = 4;
const int MAT_ICE            = 5;
const int MAT_GLASS          = 6;
const int MAT_SNOW           = 7;
const int MAT_EMISSIVE_WARM  = 8;
const int MAT_EMISSIVE_COOL  = 9;
const int MAT_EMISSIVE_MAGIC = 10;
const int MAT_METAL          = 11;
const int MAT_POLISHED       = 12;
const int MAT_ORE            = 13;
const int MAT_SLIME          = 14;
const int MAT_ENTITY         = 15;
const int MAT_HAND           = 16;
const int MAT_PARTICLE       = 17;
const int MAT_FIRE           = 18;
const int MAT_SOUL_FIRE      = 19;
const int MAT_LIGHTNING      = 20;
const int MAT_LAVA           = 21;
const int MAT_NETHER_VEINS   = 22;
const int MAT_PLAYER         = 23;
const int MAT_BEACON         = 24;
const int MAT_HAND_TRANSLUCENT = 25;
const int ENTITY_PLAYER      = 104; // entity.properties

#endif
