// 雾效合成 pass（TAA 之前）：对 colortex6 就地叠加水下雾、空气透视与边界雾。
// 依赖 depthtex0 重建全几何表面位置，统一覆盖不透明与前向半透明像素。
// 三雾全关或末地时透传写回 colortex6（不可 discard），并在输出端钳制负 RGB。

#define CAUSTICS_3D_ON_COLORTEX5
#include "/lib/common/globals/constants.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/packing.glsl"
#include "/lib/common/utils/color.glsl"
#include "/lib/common/utils/filters.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/common/utils/noise.glsl"
#include "/lib/compat/voxy/scene.glsl"
#include "/lib/post/bloom.glsl"
#include "/lib/post/exposure.glsl"
#include "/lib/atmosphere/atmosphere.glsl"
#include "/lib/lighting/ambient.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/atmosphere/aerial.glsl"
#include "/lib/atmosphere/fog.glsl"
#include "/lib/atmosphere/clouds.glsl"
#include "/lib/water/fog.glsl"
#define FULLSCREEN_DIRECT_TRANSMITTANCE
#define FULLSCREEN_SURFACE_LIGHT
#include "/program/fullscreen_vsh.glsl"

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

// 引擎输出指令须直接检查 SR 注入宏，避免旧版 OptiFine 误扫派生宏
#if defined(VOXY) && defined(SR_INSTALLED) && defined(SR_SHOULD_APPLY_SCALE) && SR_SHOULD_APPLY_SCALE == 1
/* RENDERTARGETS: 6,20,31 */
#else
/* DRAWBUFFERS:6 */
#endif

// 通用全屏 vsh 传入的帧数据
flat in vec2 vJitter;
flat in vec3 vSunDirection;
flat in vec3 vMoonDirection;
flat in vec3 vLightDirection;
flat in vec3 vHorizon;
flat in vec3 vDirectIrradiance;
flat in vec3 vDirectTransmittance;
flat in vec3 vSkyAmbient;
flat in float vSkyLutValid;

layout(location = 0) out vec4 outColor; // colortex6：雾化后的场景颜色

#if defined(VOXY) && defined(SR_UPSCALE)
layout(location = 1) out vec4 outSrDepth;
layout(location = 2) out vec4 outSrMotion;
#endif

void main() {
#if defined(VOXY) && defined(SR_UPSCALE)
    // 在 LOD 半透明与前向绘制后导出 SR 深度（原版投影域）与运动矢量，不回写 depthtex
    ivec2 srPixel = ivec2(gl_FragCoord.xy);
    float srDepth = texelFetch(depthtex1, srPixel, 0).r;
    vec2 srUv = applyInverseJitter(gl_FragCoord.xy / vec2(viewWidth, viewHeight), vJitter);
    vec3 srViewPos = screenToViewCanonical(srUv, srDepth);
    bool srLodSurface;
    bool srSurfaceValid = voxyScenePosition(gl_FragCoord.xy, vJitter, srDepth, false, srViewPos, srLodSurface);
    if (srSurfaceValid && srLodSurface)
        srDepth = min(voxyWindowDepth(srViewPos), 1.0 - 1.0 / 16777216.0);
    outSrDepth = vec4(srDepth);
    outSrMotion = texelFetch(colortex31, srPixel, 0);
    if (srSurfaceValid && srLodSurface)
        outSrMotion = vec4(voxySceneMotionVector(srUv, srViewPos), 0.0, 1.0);
#endif
#if defined(END) || (!defined(BOUNDARY_FOG) && !defined(AERIAL_PERSPECTIVE) && !defined(WATER_FOG))
    // 末地或三雾全关时透传写回；不可 discard，否则缓冲翻转后目标残留黑底
    outColor = texelFetch(colortex6, ivec2(gl_FragCoord.xy), 0);
#else
    // 读取全几何深度（含水/手/粒子）并重建无抖动观察位置
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    float depth = texelFetch(depthtex0, pixel, 0).r;
    bool skyPixel = depth >= 1.0;

    vec2 uv = applyInverseJitter(gl_FragCoord.xy / vec2(viewWidth, viewHeight), vJitter);
    vec3 viewPos = screenToViewCanonical(uv, depth);
#ifdef VOXY
    voxyVisibleSurfacePosition(gl_FragCoord.xy, vJitter, depth, viewPos, skyPixel);
#endif
    vec3 color = texelFetch(colortex6, pixel, 0).rgb;
#ifdef WATER_FOG
    // 水下整屏吸收雾与轻量光柱（水下时空气透视与边界雾各自早退）
    if (isEyeInWater == 1)
        applyUnderwaterFog(color, viewPos, skyPixel, vLightDirection, vDirectIrradiance * vDirectTransmittance, vSkyAmbient);
#endif
#ifdef AERIAL_PERSPECTIVE
    // 空气透视仅作用于几何像素，不施加于天空
    if (!skyPixel)
        applyAerialPerspective(color, viewPos, vSunDirection, vMoonDirection, vHorizon, vSkyLutValid > 0.5);
#endif
#ifdef BOUNDARY_FOG
    applyBoundaryFog(color, viewPos, skyPixel, vSunDirection, vMoonDirection, vHorizon, vSkyLutValid > 0.5);
#endif

    outColor = vec4(color, 1.0);
#endif
    // 供 TAAU / SR 消费：保留 HDR 高光与 alpha，拒绝负 RGB
    outColor.rgb = max(outColor.rgb, vec3(0.0));
}

#endif
