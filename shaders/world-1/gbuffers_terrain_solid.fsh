#version 330 compatibility
#if defined(MC_GL_VERSION) && MC_GL_VERSION >= 420
#extension GL_ARB_shader_image_load_store : enable
layout(early_fragment_tests) in;
#endif
#define STAGE_FRAGMENT
#define NETHER
#define GBUFFER_SOLID
#define GBUFFER_PARALLAX
#include "/program/gbuffers_opaque.glsl"
