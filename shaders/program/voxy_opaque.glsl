// Voxy 不透明 LOD 几何 pass：将材质与法线/光照细节打包输出至 outMaterial / outDetail。
#ifndef VOXY
#define VOXY
#endif
#include "/lib/common/globals/constants.glsl"
#include "/lib/common/utils/packing.glsl"
layout(location = 0) out vec4 outMaterial;
layout(location = 1) out vec4 outDetail;
#include "/lib/compat/voxy/material.glsl"
