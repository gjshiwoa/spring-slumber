// 全渲染分辨率 GI + AO 稀疏时域累积 pass（deferred2）：
// 本帧轮到的 1/4 像素直取 colortex6 精确追踪值并与历史做 EMA 融合；
// 其余 3/4 像素历史有效时直接复用含上帧抖动对齐的重投影历史（零升采样糊化），仅解遮挡失效分支触发 2x2 双边补洞。
// 输出 colortex0（rgb=RSM反弹, a=GTAO）与 colortex2（r=线性深度, gb=世界空间八面体法线, a=historyLen）。

#define FULLSCREEN_TAA_REPROJECT

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/color.glsl"
#include "/lib/common/utils/packing.glsl"
#include "/lib/common/pipeline/gbuffer_data.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/common/utils/noise.glsl"
#define DH_STAGE_DEFERRED
#include "/lib/compat/lod/scene.glsl"
#include "/lib/common/utils/filters.glsl"
#include "/lib/post/bloom.glsl"
#include "/lib/post/exposure.glsl"
#include "/lib/lighting/ambient.glsl"
#include "/program/fullscreen_vsh.glsl"
#include "/lib/lighting/rsm_gtao.glsl"
#include "/lib/lighting/gi_denoise.glsl"

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

flat in vec2 vJitter;
flat in vec2 vPrevJitterPx;
flat in vec2 vProjInvXY;
flat in vec2 vInvViewSize;
flat in mat3 vCurrToPrevRot;
flat in vec3 vCurrToPrevTrans;

/* DRAWBUFFERS:02 */

layout(location = 0) out vec4 outHistory; // colortex0：rgb=时域累积 RSM 反弹, a=时域累积 GTAO
layout(location = 1) out vec4 outMeta;    // colortex2：r=线性深度, gb=世界空间八面体法线, a=historyLen

void main() {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
#ifdef GI_AO_ACTIVE
    vec4 histVal;
    vec4 metaVal;
    giTemporalAccumulate(pixel, vJitter, vPrevJitterPx, vInvViewSize, vProjInvXY,
                         vCurrToPrevRot, vCurrToPrevTrans, histVal, metaVal);
    outHistory = histVal;
    outMeta = metaVal;
#else
    outHistory = vec4(0.0, 0.0, 0.0, 1.0);
    outMeta = vec4(TAA_DEPTH_SENTINEL, 0.5, 0.5, 0.0);
#endif
}

#endif
