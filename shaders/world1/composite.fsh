#version 330 compatibility
/* RENDERTARGETS: 0 */
/*
const int colortex0Format = RGBA16F;
const int colortex1Format = RGBA16F;
const int colortex2Format = RGBA8;
const int colortex3Format = RGBA8;
const int colortex5Format = RGBA16F;
const int colortex6Format = RGBA8;
const int colortex7Format = RGBA16F;
const int colortex13Format = RGBA16F;
const int colortex14Format = RGBA16F;
*/
const bool colortex14Clear = true;
const vec4 colortex14ClearColor = vec4(0.0, 0.0, 0.0, 0.0);
const bool colortex13Clear = true;
const vec4 colortex13ClearColor = vec4(0.0, 0.0, 0.0, 0.0);
#include "/program/vanilla/composite_fsh.glsl"
