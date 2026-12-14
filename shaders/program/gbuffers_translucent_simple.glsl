// 前向半透明简化处理（hand_water / weather / textured / textured_lit）：按 pass 顺序自适应。
// deferred 之后走光照图前向着色，输出直通 alpha 交硬件混合；deferred 之前打包写 colortex4/5。
// DRAWBUFFERS 位于入口文件：FORWARD_HW_BLEND 档为 6，常规档为 456。

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/pipeline/varying_io.glsl"
#include "/lib/common/utils/color.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/pipeline/material_texture.glsl"
#include "/lib/common/utils/noise.glsl"
#include "/lib/common/pipeline/gbuffer_data.glsl"
#include "/lib/common/pipeline/pass_order_marker.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/common/utils/packing.glsl"
#include "/lib/common/pipeline/material.glsl"
#include "/lib/lighting/ambient.glsl"

VARYING vec2 vTexCoord;
VARYING vec4 vColor;
VARYING vec2 vLmcoord;
VARYING vec3 vViewPos;
VARYING vec3 vSkyAmbient;
flat VARYING float vAfterDeferred; // pass 顺序标记（0/1）

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

// DRAWBUFFERS 定义于入口文件（FORWARD_HW_BLEND 为 6，否则为 456）

#ifdef FORWARD_HW_BLEND
layout(location = 0) out vec4 outColor; // colortex6
#else
layout(location = 0) out vec4 outMaterial; // colortex4
layout(location = 1) out vec4 outDetail;   // colortex5
layout(location = 2) out vec4 outColor;    // colortex6
#endif

void main() {
    // 导数须在 discard 前计算
    vec3 dp1 = dFdx(vViewPos);
    vec3 dp2 = dFdy(vViewPos);
    vec2 duv1 = dFdx(vTexCoord);
    vec2 duv2 = dFdy(vTexCoord);

    if (outsideRenderRegion()) discard;

    // 区域剔除后再采样图集，显式梯度在 discard 后仍有效
    vec4 color = sampleMaterialTexture(tex, vTexCoord, duv1, duv2) * vColor;
    if (color.a < CUTOUT_REF) discard;

    if (vAfterDeferred > 0.5) {
        // deferred 之后：光照图前向着色，直通 alpha 交硬件混合
        vec2 lm = remapLightmap(vLmcoord);
        vec3 lit = forwardLightmapShade(srgbToLinear(color.rgb), lm, vSkyAmbient);
#ifdef FORWARD_HW_BLEND
        outColor = vec4(lit, color.a);
#else
        outColor = vec4(lit, color.a);
#endif
    } else {
        // deferred 之前：打包写入 colortex4/5；colortex6 写 0（混合下为 no-op）
#ifndef FORWARD_HW_BLEND
        vec3 viewNormal = gbufferViewNormal(dp1, dp2, duv1, duv2, vTexCoord);
        color.a = MATERIAL_NONE;
        outMaterial = packGbufferMaterial(color, vTexCoord, duv1, duv2);
        outDetail = packGbufferDetail(viewNormal, vLmcoord);
#endif
        outColor = vec4(0.0);
    }
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

void main() {
    gl_Position = applyTAAJitter(ftransform());
    vTexCoord = gl_MultiTexCoord0.xy;
    vColor = gl_Color;
    vLmcoord = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;
    vViewPos = (gl_ModelViewMatrix * gl_Vertex).xyz;
    float lutValid;
    vSkyAmbient = skyAmbientColor(lutValid);
    vAfterDeferred = isAfterDeferred() ? 1.0 : 0.0;
}

#endif
