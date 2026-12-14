// Voxy 半透明 LOD 几何 pass：将半透明颜色与细节打包输出至 outTransColor / outTransDetail。
#define VOXY_TRANSLUCENT_PATCH
#ifndef VOXY
#define VOXY
#endif
#include "/lib/common/globals/constants.glsl"
#include "/lib/common/utils/packing.glsl"
layout(location = 0) out vec4 outTransColor;
layout(location = 1) out vec4 outTransDetail;
#include "/lib/compat/voxy/material.glsl"
