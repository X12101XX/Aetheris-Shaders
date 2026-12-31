#version 430 compatibility
/* RENDERTARGETS: 13,15 */
#define DIMENSION_OVERWORLD
#define WRITE_PARTICLE_DEPTH
layout(location = 1) out float particleDepth;
#include "/program/gbuffers_textured_lit_fsh.glsl"
