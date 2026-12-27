#version 330 compatibility
/* RENDERTARGETS: 0,8 */
/*
const int colortex0Format = RGBA16F;
const int colortex1Format = RGBA16F;
const int colortex2Format = RGBA8;
const int colortex3Format = RGBA16F;
const int colortex4Format = RGBA16F;
const int colortex5Format = RGBA16F;
const int colortex6Format = RGBA16F;
const int colortex7Format = RGBA16F;
const int colortex8Format = RG16F;
const int shadowcolor0Format = RGBA8;
const int shadowcolor1Format = RGBA16F;
*/
const bool colortex4Clear = false;
const bool colortex6MipmapEnabled = true;
const bool colortex7MipmapEnabled = true;
const bool colortex8Clear = false;

#define DIMENSION_OVERWORLD
#include "/program/composite_fsh.glsl"
