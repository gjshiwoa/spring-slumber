#version 330 compatibility
#define STAGE_FRAGMENT
#define WET_SURFACE_GBUFFER // rain wetness normal flattening (world-anchored noise; hand skips it)
#include "/program/gbuffers_opaque.glsl"
