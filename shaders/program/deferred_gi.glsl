// 半渲染分辨率 RSM + GTAO 追踪 pass（deferred1）：仅在左下 ceil(regionSize / 2) 像素区运行，
// 每帧按 2x2 对角交错相位追踪全渲染区 1/4 像素的 RSM 归一化反弹系数与 GTAO 可见性，
// 临时输出至 deferred5 前完全空闲的 colortex6（RGBA16F，免占 colortex1 使其保持 R11F_G11F_B10F）。

#define FULLSCREEN_GI_TRACE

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

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

flat in vec2 vJitter;
flat in vec2 vProjInvXY;
flat in vec2 vInvViewSize;
#ifdef RSM_ACTIVE
flat in vec3 vSunDirection;
flat in vec3 vDirectIrradiance;
#endif

/* DRAWBUFFERS:6 */

layout(location = 0) out vec4 outGiAo; // colortex6：左下 1/4 槽位临时写 (rsmBounce.rgb, gtaoVis)

void main() {
#ifdef GI_AO_ACTIVE
#ifdef RSM_ACTIVE
    // 夜间月光（vSunDirection.y <= 0）与水下直接跳过整套 RSM 追踪
    bool rsmSunActive = (isEyeInWater == 0) && (vSunDirection.y > 0.0) && (rgbToLuma(vDirectIrradiance) > 1e-3);
#else
    bool rsmSunActive = false;
#endif
    outGiAo = traceGiAoHalfPixel(ivec2(gl_FragCoord.xy), vJitter, vInvViewSize, vProjInvXY, rsmSunActive);
#else
    outGiAo = vec4(0.0, 0.0, 0.0, 1.0);
#endif
}

#endif
