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

/* DRAWBUFFERS:6 */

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

void main() {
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
        vec3 viewPos = vec3(0.0);
#ifdef LOD_ACTIVE
        if (!skyPixel || isEyeInWater == 1) {
            vec2 uv = applyInverseJitter(vTexCoord, vJitter);
            float viewZ = -gbufferProjection[3].z / (depth * 2.0 - 1.0 + gbufferProjection[2].z);
            viewPos = vec3((uv * 2.0 - 1.0) * vProjInvXY * (-viewZ), viewZ);
        }
        lodVisibleSurfacePosition(gl_FragCoord.xy, vJitter, depth, viewPos, skyPixel);
#else
        vec2 uv = applyInverseJitter(vTexCoord, vJitter);
        float viewZ = -gbufferProjection[3].z / (depth * 2.0 - 1.0 + gbufferProjection[2].z);
        viewPos = vec3((uv * 2.0 - 1.0) * vProjInvXY * (-viewZ), viewZ);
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
            float fogStart = boundaryFogDistance() * BOUNDARY_FOG_START;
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
