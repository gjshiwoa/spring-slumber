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
#include "/lib/compat/lod/scene.glsl"
#include "/lib/post/bloom.glsl"
#include "/lib/post/exposure.glsl"
#include "/lib/atmosphere/atmosphere.glsl"
#include "/lib/lighting/ambient.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/atmosphere/aerial.glsl"
#include "/lib/atmosphere/fog.glsl"
#include "/lib/water/fog.glsl"
#define FULLSCREEN_DIRECT_TRANSMITTANCE
#define FULLSCREEN_FOG
#include "/program/fullscreen_vsh.glsl"

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

// 引擎输出指令须直接检查外部注入宏，避免旧版 OptiFine 误扫派生宏
#if (defined(VOXY) || defined(DISTANT_HORIZONS)) && defined(SR_INSTALLED) && defined(SR_SHOULD_APPLY_SCALE) && SR_SHOULD_APPLY_SCALE == 1
/* RENDERTARGETS: 6,20,31 */
#else
/* DRAWBUFFERS:6 */
#endif

// 通用全屏 vsh 传入的帧数据
in vec2 vTexCoord;
flat in vec2 vJitter;
flat in vec2 vProjInvXY;
flat in vec3 vSunDirection;
flat in vec3 vMoonDirection;
flat in vec3 vLightDirection;
flat in vec3 vHorizon;
flat in vec3 vDirectIrradiance;
flat in vec3 vDirectTransmittance;
flat in vec3 vSkyAmbient;
flat in float vSkyLutValid;
#if defined(WATER_FOG) && defined(WATER_UW_GODRAYS) && defined(CAUSTICS_3D_SAMPLER) && !defined(DIM_NO_SHADOW) && !defined(DIM_NO_DIRECT_LIGHT)
flat in float vWaterSurfaceY;
#endif

layout(location = 0) out vec4 outColor; // colortex6：雾化后的场景颜色

#if defined(LOD_ACTIVE) && defined(SR_UPSCALE)
layout(location = 1) out vec4 outSrDepth;
layout(location = 2) out vec4 outSrMotion;
#endif

void main() {
#if defined(LOD_ACTIVE) && defined(SR_UPSCALE)
    // 在 LOD 半透明与前向绘制后导出 SR 深度（原版投影域）与运动矢量，不回写 depthtex
    ivec2 srPixel = ivec2(gl_FragCoord.xy);
    float srDepth = texelFetch(depthtex1, srPixel, 0).r;
    vec2 srUv = applyInverseJitter(vTexCoord, vJitter);
    float srViewZ = -gbufferProjection[3].z / (srDepth * 2.0 - 1.0 + gbufferProjection[2].z);
    vec3 srViewPos = vec3((srUv * 2.0 - 1.0) * vProjInvXY * (-srViewZ), srViewZ);
    bool srLodSurface;
    bool srSurfaceValid = lodScenePosition(gl_FragCoord.xy, vJitter, srDepth, false, srViewPos, srLodSurface);
    if (srSurfaceValid && srLodSurface)
        srDepth = min(lodWindowDepth(srViewPos), 1.0 - 1.0 / 16777216.0);
    outSrDepth = vec4(srDepth);
    outSrMotion = texelFetch(colortex31, srPixel, 0);
    if (srSurfaceValid && srLodSurface)
        outSrMotion = vec4(lodSceneMotionVector(srUv, srViewPos), 0.0, 1.0);
#endif
#if defined(END) || (!defined(BOUNDARY_FOG) && !defined(AERIAL_PERSPECTIVE) && !defined(WATER_FOG))
    // 末地或三雾全关时透传写回；不可 discard，否则缓冲翻转后目标残留黑底
    outColor = texelFetch(colortex6, ivec2(gl_FragCoord.xy), 0);
#else
    // 并行发射深度与主颜色加载，消除串行等待 depthtex0 后的 LGSB 停顿
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    float depth = texelFetch(depthtex0, pixel, 0).r;
    vec3 color = texelFetch(colortex6, pixel, 0).rgb;
    bool skyPixel = depth >= 1.0;

#ifdef LOD_ACTIVE
    bool needFogEval = true;
#elif defined(WATER_FOG)
    bool needFogEval = !skyPixel || isEyeInWater == 1;
#else
    bool needFogEval = !skyPixel;
#endif
    if (needFogEval) {
        vec2 uv = applyInverseJitter(vTexCoord, vJitter);
        float viewZ = -gbufferProjection[3].z / (depth * 2.0 - 1.0 + gbufferProjection[2].z);
        vec3 viewPos = vec3((uv * 2.0 - 1.0) * vProjInvXY * (-viewZ), viewZ);
#ifdef LOD_ACTIVE
        lodVisibleSurfacePosition(gl_FragCoord.xy, vJitter, depth, viewPos, skyPixel);
#endif
#ifdef WATER_FOG
        // 水下整屏吸收雾与轻量光柱（水下时空气透视与边界雾各自早退）
        if (isEyeInWater == 1) {
#if defined(WATER_UW_GODRAYS) && defined(CAUSTICS_3D_SAMPLER) && !defined(DIM_NO_SHADOW) && !defined(DIM_NO_DIRECT_LIGHT)
            float waterSurfaceY = vWaterSurfaceY;
#else
            float waterSurfaceY = 0.0;
#endif
            applyUnderwaterFog(color, viewPos, skyPixel, vLightDirection, vDirectIrradiance * vDirectTransmittance, vSkyAmbient, waterSurfaceY);
        } else
#endif
        if (!skyPixel && isEyeInWater == 0) {
#if defined(AERIAL_PERSPECTIVE) || defined(BOUNDARY_FOG)
            // 先按平方距离做近景早退，避免近处像素执行 sqrt 与 mat3*vec3；远景单次求出 distWorld/dirWorld 供双雾复用
#ifdef AERIAL_PERSPECTIVE
#ifdef FOG_UNIFIED_COLOR
            float fogStart = far * NETHER_AERIAL_FOG_START;
#else
            float fogStart = far * AERIAL_FOG_START;
#endif
#else
            float fogStart = max(far, 1.0) * BOUNDARY_FOG_START;
#ifdef LOD_ACTIVE
            fogStart = max(fogStart, lodBoundaryDistance() * BOUNDARY_FOG_START);
#endif
#endif
            float distSq = dot(viewPos, viewPos);
            if (distSq > fogStart * fogStart) {
                float invDist = inversesqrt(distSq);
                float distWorld = distSq * invDist;
                vec3 dirWorld = viewToWorldDirection(viewPos) * invDist;
#ifdef AERIAL_PERSPECTIVE
                applyAerialPerspectiveDist(color, dirWorld, distWorld, vSunDirection, vMoonDirection, vHorizon, vSkyLutValid > 0.5);
#endif
#ifdef BOUNDARY_FOG
                applyBoundaryFogDist(color, dirWorld, distWorld, vSunDirection, vMoonDirection, vHorizon, vSkyLutValid > 0.5);
#endif
            }
#endif
        }
    }

    outColor = vec4(color, 1.0);
#endif
    // 供 TAAU / SR 消费：保留 HDR 高光与 alpha，拒绝负 RGB
    outColor.rgb = max(outColor.rgb, vec3(0.0));
}

#endif
