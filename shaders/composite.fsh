#version 430 compatibility
/* RENDERTARGETS: 0,8 */
/*
const int colortex0Format  = RGBA16F;
const int colortex1Format  = RGBA16F;
const int colortex2Format  = RGBA8;
const int colortex3Format  = RGBA16F;
const int colortex4Format  = RGBA16F;
const int colortex5Format  = RGBA16F;
const int colortex6Format  = RGBA16F;
const int colortex7Format  = RGBA16F;
const int colortex8Format  = RG16F;
const int colortex9Format  = RGBA16F;
const int colortex10Format = RGBA16F;
const int colortex11Format = RGBA16F;
const int colortex12Format = RGBA16F;
const int colortex13Format = RGBA16F;
const int colortex14Format = RGBA16F;
const int colortex15Format = R16F;
const int shadowcolor0Format = RGBA8;
const int shadowcolor1Format = RGBA16F;
*/
const bool colortex4Clear = false;
const bool colortex8Clear = false;
const bool colortex9Clear = false;
const bool colortex10Clear = false;
const bool colortex12Clear = false;
const bool colortex15Clear = true;
const vec4 colortex15ClearColor = vec4(0.0, 0.0, 0.0, 0.0);
const bool colortex14Clear = true;
const vec4 colortex14ClearColor = vec4(0.0, 0.0, 0.0, 0.0);
const bool colortex13Clear = true;
const vec4 colortex13ClearColor = vec4(0.0, 0.0, 0.0, 0.0);

#define DIMENSION_OVERWORLD
#include "/program/composite_fsh.glsl"
