// 全渲染分辨率两级串联 REBLUR 空间降噪 pass（由入口宏 GI_REBLUR_PASS 分派）：
// - Pass 1（deferred3，默认）：紧半径 L1 相干预滤波，双通道下 4-tap 同步输出最终锐利 GTAO 与抹平 2x2 棋盘的预平滑 GI，纯 GTAO 走 8-tap；
// - Pass 2（deferred4，GI_REBLUR_PASS == 1，仅主世界 RSM 启用）：宽半径 6-tap GI 递归滤波并原样透传 Pass 1 的 GTAO，写回 colortex0。

#define FULLSCREEN_GI_REBLUR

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
flat in vec2 vProjInvXY;
flat in vec2 vInvViewSize;
#ifdef RSM_ACTIVE
flat in vec3 vSunDirection;
flat in vec3 vDirectIrradiance;
flat in vec2 vReblurRotCsSn;
#endif

/* DRAWBUFFERS:0 */

layout(location = 0) out vec4 outHistory; // colortex0：REBLUR 空间滤波后的 RSM GI + GTAO

void main() {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
#ifdef GI_AO_ACTIVE
#ifdef RSM_ACTIVE
    bool rsmSunActive = (isEyeInWater == 0) && (vSunDirection.y > 0.0) && (rgbToLuma(vDirectIrradiance) > 1e-3);
#else
    bool rsmSunActive = false;
#endif
#if defined(GI_REBLUR_PASS) && GI_REBLUR_PASS == 1
#ifdef RSM_ACTIVE
    outHistory = giReblurPass2(pixel, vJitter, vInvViewSize, vProjInvXY, vReblurRotCsSn, rsmSunActive);
#else
    outHistory = texelFetch(colortex0, pixel, 0);
#endif
#else
    outHistory = giReblurPass1(pixel, vJitter, vInvViewSize, vProjInvXY, rsmSunActive);
#endif
#else
    outHistory = texelFetch(colortex0, pixel, 0);
#endif
}

#endif
