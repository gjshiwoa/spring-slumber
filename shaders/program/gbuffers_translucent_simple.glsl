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
flat VARYING vec3 vSkyAmbient; // 帧级常量天光，flat 免去逐片元透视插值
#ifndef FORWARD_HW_BLEND
#ifdef PBR_MATERIALS
VARYING vec3 vViewPos;
#else
VARYING vec3 vViewNormal;
#endif
flat VARYING float vAfterDeferred; // pass 顺序标记（0/1）
#endif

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
#if !defined(FORWARD_HW_BLEND) && defined(PBR_MATERIALS)
    // 导数须在 discard 前计算（仅 PBR 档 deferred 之前写 gbuffer 路径消费）
    vec3 dp1 = dFdx(vViewPos);
    vec3 dp2 = dFdy(vViewPos);
    vec2 duv1 = dFdx(vTexCoord);
    vec2 duv2 = dFdy(vTexCoord);
#endif

    if (outsideRenderRegion()) discard;

    // 区域剔除后再采样图集，一致控制流直接走 TXB（免 TXD 显式导数）
    vec4 color = sampleMaterialTexture(tex, vTexCoord) * vColor;
    if (color.a < CUTOUT_REF) discard;

#ifdef FORWARD_HW_BLEND
    // water 族（hand_water / weather）恒在 deferred 之后：直接前向光照并经硬件混合输出
    vec2 lm = remapLightmap(vLmcoord);
#ifdef WEATHER_PASS
    outColor = forwardWeatherShade(color, lm, vSkyAmbient);
#else
    vec3 lit = forwardLightmapShade(srgbToLinear(color.rgb), lm, vSkyAmbient);
    outColor = vec4(lit, color.a);
#endif
#else
    if (vAfterDeferred > 0.5) {
        // deferred 之后：光照图前向着色，直通 alpha 交硬件混合；透传 colortex4/5 避免 Vulkan/严格驱动未初始化输出 UB
        ivec2 pixel = ivec2(gl_FragCoord.xy);
        outMaterial = texelFetch(gaux1, pixel, 0);
        outDetail = texelFetch(gaux2, pixel, 0);
        vec2 lm = remapLightmap(vLmcoord);
        vec3 lit = forwardLightmapShade(srgbToLinear(color.rgb), lm, vSkyAmbient);
        outColor = vec4(lit, color.a);
    } else {
        color.a = MATERIAL_NONE;
#ifdef PBR_MATERIALS
        // deferred 之前：并发发射 normals/specular 打包写入 colortex4/5；colortex6 写 0（混合下为 no-op）
        vec3 normalSample = sampleMaterialTexture(normals, vTexCoord, duv1, duv2).rgb;
        vec4 specularSample = sampleMaterialTexture(specular, vTexCoord, duv1, duv2);
        vec3 viewNormal = gbufferViewNormalFromSample(dp1, dp2, duv1, duv2, normalSample);
        outMaterial = packGbufferMaterialFromSample(color, specularSample);
        outDetail = packGbufferDetail(viewNormal, vLmcoord);
#else
        outMaterial = vec4(pack4x8To2x16(color), 0.0, 0.0);
        outDetail = packGbufferDetail(vViewNormal, vLmcoord);
#endif
        outColor = vec4(0.0);
    }
#endif
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

void main() {
    gl_Position = applyTAAJitter(ftransform());
    vTexCoord = gl_MultiTexCoord0.xy;
    vColor = gl_Color;
    vLmcoord = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;
#ifdef FORWARD_HW_BLEND
    float lutValid;
    vSkyAmbient = skyAmbientColor(lutValid);
#else
#ifdef PBR_MATERIALS
    vViewPos = (gl_ModelViewMatrix * gl_Vertex).xyz;
#else
    vec3 nView = gl_NormalMatrix * gl_Normal;
    float nLenSq = dot(nView, nView);
    vViewNormal = nLenSq > 1e-8 ? nView * inversesqrt(nLenSq) : vec3(0.0, 0.0, 1.0);
#endif
    bool afterDeferred = isAfterDeferred();
    vAfterDeferred = afterDeferred ? 1.0 : 0.0;
    if (afterDeferred) {
        float lutValid;
        vSkyAmbient = skyAmbientColor(lutValid);
    } else {
        vSkyAmbient = vec3(0.0);
    }
#endif
}

#endif
