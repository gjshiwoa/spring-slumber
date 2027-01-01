// 雨天地表湿滑 SSR pass（deferred6）：仅主世界雨天运行，复用 lib/water 反射链对地表就地混入湿滑 SSR。
// GI/AO 合成与 colortex4 背景快照已前移至 deferred5（deferred_init），本 pass 仅需单输出 colortex6，
// 下界/末地与关闭 WET_SURFACE 时由 shaders.properties 直接禁用，主世界晴天则单次透传即刻返回。

#define FULLSCREEN_DIRECT_TRANSMITTANCE

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/utils/color.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/packing.glsl"
#include "/lib/common/pipeline/gbuffer_data.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/common/utils/noise.glsl"
#define DH_STAGE_DEFERRED
#include "/lib/compat/lod/scene.glsl"
#include "/lib/common/utils/filters.glsl"
#include "/lib/post/bloom.glsl"
#include "/lib/post/exposure.glsl"
#include "/lib/atmosphere/atmosphere.glsl"
#include "/lib/lighting/ambient.glsl"
#include "/program/fullscreen_vsh.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/atmosphere/aerial.glsl"
#include "/lib/common/pipeline/wetness.glsl"
#include "/lib/water/fog.glsl"
#include "/lib/water/ssr.glsl"
#include "/lib/water/reflection.glsl"

#ifdef STAGE_FRAGMENT
// 通用全屏 vsh 传入的帧数据（未开启 FULLSCREEN_SURFACE_LIGHT，vSkyAmbient 为纯净天空盒天光）
flat in vec2 vJitter;
flat in vec3 vSunDirection;
flat in vec3 vMoonDirection;
flat in vec3 vLightDirection;
flat in vec3 vDirectIrradiance;
flat in vec3 vDirectTransmittance;
flat in vec3 vSkyAmbient;
flat in vec3 vHorizon;
flat in float vSkyLutValid;
#endif

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

/* DRAWBUFFERS:6 */

layout(location = 0) out vec4 outColor; // colortex6：混入湿滑反射后的线性场景颜色

void main() {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    vec3 color = texelFetch(colortex6, pixel, 0).rgb;
    // 所有早退均透传写出而非 discard，维持缓冲翻转语义
    outColor = vec4(color, 1.0);

#if defined(WET_SURFACE) && !defined(DIM_NO_ATMOSPHERE)
    if (rainStrength <= 0.01 || rainStrength < WET_SSR_MIN_WETNESS) return;

    float depth = texelFetch(depthtex1, pixel, 0).r;
    if (depth < TAA_HAND_DEPTH) return;

#ifdef VOXY
    VoxyDepthZParams vxParams;
    voxyPrepareDepthZParams(vxDepthTexOpaque, vJitter, vxParams);
    ivec2 vxPx = min(pixel, vxParams.maxPixel);
    float vxDepth = texelFetch(vxDepthTexOpaque, vxPx, 0).r;
    float lodZ;
    bool hasLod = voxyDepthSampleToViewZ(vxDepth, vxPx, vxParams, lodZ);
    bool hasNative = depth < 1.0;
    if (!hasNative && !hasLod) return;
    float nativeZ = hasNative ? (-gbufferProjection[3].z / (depth * 2.0 - 1.0 + gbufferProjection[2].z)) : -1e30;
    bool lodSurface = hasLod && (!hasNative || lodZ > nativeZ);
    float surfaceZ = lodSurface ? lodZ : nativeZ;
    if (-surfaceZ >= WET_SSR_FADE_END) return;
    float frontDepth = texelFetch(depthtex0, pixel, 0).r;
    if (frontDepth < 1.0 && frontDepth < depth - 1e-6) {
        float frontZ = -gbufferProjection[3].z / (frontDepth * 2.0 - 1.0 + gbufferProjection[2].z);
        if (frontZ > surfaceZ) return;
    }
#elif defined(DISTANT_HORIZONS)
    bool lodSurface = false;
    float dhDepth = 1.0;
    if (depth < 1.0) {
        if (texelFetch(depthtex0, pixel, 0).r < depth - 1e-6) return;
    } else {
        dhDepth = texelFetch(DH_DEPTH_OPAQUE, pixel, 0).r;
        if (dhDepth <= 0.0 || dhDepth >= 1.0) return;
        float dhZ = dhDepthToViewZ(dhDepth);
        if (dhZ >= 0.0 || -dhZ >= WET_SSR_FADE_END) return;
        float frontDepth = texelFetch(depthtex0, pixel, 0).r;
        if (frontDepth < 1.0) {
            float frontZ = -gbufferProjection[3].z / (frontDepth * 2.0 - 1.0 + gbufferProjection[2].z);
            if (frontZ > dhZ) return;
        }
        lodSurface = true;
    }
#else
    if (depth >= 1.0) return;
    if (texelFetch(depthtex0, pixel, 0).r < depth - 1e-6) return;
#endif

    vec4 gNormalLm = texelFetch(colortex5, pixel, 0);
    // 先以露天门控早退，室内/洞穴/树冠下像素免解包法线与矩阵旋转
    float wetSkyGate = terrainWetnessSkyGate(gNormalLm.a);
    if (wetSkyGate * rainStrength < WET_SSR_MIN_WETNESS) return;
    vec3 normalDecoded = decodeOctahedral(gNormalLm.rg);
#ifdef LOD_ACTIVE
    vec3 normalWorld = lodSurface ? lodNormalToWorld(normalDecoded)
                                  : (mat3(gbufferModelViewInverse) * normalDecoded);
#else
    vec3 normalWorld = mat3(gbufferModelViewInverse) * normalDecoded;
#endif

    float wetGate = wetSkyGate * terrainWetnessUpGate(normalWorld.y);
    if (wetGate * rainStrength < WET_SSR_MIN_WETNESS) return;

    vec2 uv = applyInverseJitter(gl_FragCoord.xy / vec2(viewWidth, viewHeight), vJitter);
#ifdef VOXY
    vec3 viewPos;
    if (lodSurface) {
        if (!voxyDepthSampleViewPosition(vxDepth, vxPx, vxParams.ndcScale, vxParams.ndcOffset, viewPos)) return;
    } else {
        viewPos = screenToViewCanonical(uv, depth);
    }
#elif defined(DISTANT_HORIZONS)
    vec3 viewPos = lodSurface ? dhViewPositionFromDepth(uv, dhDepth) : screenToViewCanonical(uv, depth);
#else
    vec3 viewPos = screenToViewCanonical(uv, depth);
#endif

    float distSq = dot(viewPos, viewPos);
    if (distSq >= WET_SSR_FADE_END * WET_SSR_FADE_END) return;

    float distWorld = sqrt(distSq);
    float distFade = 1.0 - smoothstep(WET_SSR_FADE_START, WET_SSR_FADE_END, distWorld);
    vec3 relWorld = viewToRelativeWorld(viewPos);
    float wet = terrainWetnessFromGate(relWorld.xz + cameraPosition.xz, wetGate) * distFade;
    // 仅按湿度早退，Fresnel 只参与混合权重，避免脚下出现硬边干圈
    if (wet < WET_SSR_MIN_WETNESS) return;

    // 清漆水膜模型：仅在湿滑 SSR 阶段将朝上表面反射法线朝重力水平面 (+Y) 压平，
    // 保留 colortex5 原始 PBR/视差法线供漫反射与火把光使用，并保护竖直墙与体素侧壁不被压平
    float flatUp = smoothstep(WET_FLAT_UP_LOW, WET_FLAT_UP_HIGH, normalWorld.y);
    vec3 reflNormalW = flatUp > 0.0
                     ? normalize(mix(normalWorld, vec3(0.0, 1.0, 0.0), wet * flatUp))
                     : normalWorld;

    vec2 lm = remapLightmap(gNormalLm.ba);
    vec3 viewDirW = normalize(viewToWorldDirection(viewPos));
    float weight = wet * waterFresnel(viewDirW, reflNormalW, false);

    // 天光门控仅作用于命中段雾的直射分量；雨天不渲染镜中日月盘（sunVisibility = 0）
    float skyGate = smoothstep(DIRECT_SKYLIGHT_GATE_LOW, DIRECT_SKYLIGHT_GATE_HIGH, lm.y);
    skyGate *= skyGate;
    skyGate *= skyGate;

    vec3 reflDirW = reflect(viewDirW, reflNormalW);
    vec2 hitUv;
    float ssrConfidence;
    float hitDepth;
    vec3 hitViewPos;
    bool ssrHit = waterSSR(viewPos, mat3(gbufferModelView) * reflDirW, distWorld,
                           mat3(gbufferModelView) * reflNormalW, vJitter,
                           hitUv, ssrConfidence, hitDepth, hitViewPos);
    vec3 reflColor = vec3(0.0);
    if (ssrHit) {
        reflColor = textureLod(colortex6, hitUv, 0.0).rgb;
        waterReflectionHitFog(reflColor, viewPos, distWorld, relWorld.y + cameraPosition.y, hitViewPos,
                              lm, vSunDirection, vMoonDirection, vLightDirection, vHorizon,
                              vSkyLutValid > 0.5, vDirectIrradiance * vDirectTransmittance * skyGate, vSkyAmbient);
    }
    if (!ssrHit || ssrConfidence < 1.0) {
        vec3 fallback = waterSkyReflection(reflDirW, vSunDirection, vMoonDirection, vHorizon,
                                           vSkyLutValid > 0.5, 0.0);
        reflColor = mix(fallback, reflColor, ssrConfidence);
    }
    outColor = vec4(mix(color, reflColor, weight), 1.0);
#endif
}

#endif
