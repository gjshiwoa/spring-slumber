#version 330 compatibility
#define STAGE_FRAGMENT
#define WET_SURFACE_GBUFFER // rain wetness normal flattening (block entities are world-anchored too)
#include "/program/gbuffers_opaque.glsl"
