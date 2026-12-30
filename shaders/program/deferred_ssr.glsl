// 雨天地表湿滑 SSR pass（deferred2）：复用 lib/water 反射链对 colortex6 就地混入地表反射。
// 依赖 depthtex1、colortex5 压平后法线与露天光照门控；WET_SURFACE 关闭或非雨天时直接透传。
// 输出写回 colortex6，所有早退均透传写出而非 discard，维持缓冲翻转语义。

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
#define FULLSCREEN_DIRECT_TRANSMITTANCE
#include "/lib/lighting/ambient.glsl"
#include "/program/fullscreen_vsh.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/atmosphere/aerial.glsl"
#include "/lib/common/pipeline/wetness.glsl"
#include "/lib/water/fog.glsl"
#include "/lib/water/ssr.glsl"
#include "/lib/water/reflection.glsl"

#ifdef STAGE_FRAGMENT
// 通用全屏 vsh 传入的帧数据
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

layout(location = 0) out vec4 outColor; // colortex6：混入湿滑反射后的场景颜色

void main() {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    vec3 color = texelFetch(colortex6, pixel, 0).rgb;
    // 所有早退均透传写出而非 discard，维持缓冲翻转语义
    outColor = vec4(color, 1.0);

#ifdef WET_SURFACE
    // 雨强低于门槛时直接跳过整段计算
    if (rainStrength <= 0.01 || rainStrength < WET_SSR_MIN_WETNESS) return;
    float depth = texelFetch(depthtex1, pixel, 0).r;
    if (depth < TAA_HAND_DEPTH) return;
#ifdef VOXY
    // Voxy 路径：先以标量 viewZ 筛掉纯天空、超距远景（>= 224 格）与前景遮挡，再读 colortex5 与 3D 重建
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
    // DH 早于原版绘制：原版像素（depth < 1.0）零 DH 采样直通；原版天空槽以标量 viewZ 提前筛掉 95%+ 超距 DH 与纯天空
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
    float wetSkyGate = terrainWetnessSkyGate(gNormalLm.a);
    // 先以露天与朝上门控早退，减少法线解包与噪声采样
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
    if (!(wet >= WET_SSR_MIN_WETNESS)) return;
    vec3 viewDirW = normalize(viewToWorldDirection(viewPos));
    float weight = wet * waterFresnel(viewDirW, normalWorld, false);
    vec2 lm = remapLightmap(gNormalLm.ba);

    // 天光门控仅作用于命中段雾的直射分量；雨天不渲染镜中日月盘（sunVisibility = 0）
    float skyGate = smoothstep(DIRECT_SKYLIGHT_GATE_LOW, DIRECT_SKYLIGHT_GATE_HIGH, lm.y);
    skyGate *= skyGate;
    skyGate *= skyGate;

    vec3 reflDirW = reflect(viewDirW, normalWorld);
    vec2 hitUv;
    float ssrConfidence;
    float hitDepth;
    vec3 hitViewPos;
    // 沿表面法线推离起点并执行屏幕空间光线步进
    bool ssrHit = waterSSR(viewPos, mat3(gbufferModelView) * reflDirW, distWorld,
                           mat3(gbufferModelView) * normalWorld, vJitter,
                           hitUv, ssrConfidence, hitDepth, hitViewPos);
    vec3 reflColor = vec3(0.0);
    if (ssrHit) {
        // 从写入前的 colortex6 采样命中色，直接复用 SSR 重建的 hitViewPos 施加反射命中段雾
        reflColor = textureLod(colortex6, hitUv, 0.0).rgb;
        waterReflectionHitFog(reflColor, viewPos, distWorld, relWorld.y + cameraPosition.y, hitViewPos,
                              lm, vSunDirection, vMoonDirection, vLightDirection, vHorizon,
                              vSkyLutValid > 0.5, vDirectIrradiance * vDirectTransmittance * skyGate, vSkyAmbient);
    }
    if (!ssrHit || ssrConfidence < 1.0) {
        // 未命中或边缘置信度不足时回退至天空与云层反射
        vec3 fallback = waterSkyReflection(reflDirW, vSunDirection, vMoonDirection, vHorizon,
                                           vSkyLutValid > 0.5, 0.0);
        reflColor = mix(fallback, reflColor, ssrConfidence);
    }
    color = mix(color, reflColor, weight);
#endif // WET_SURFACE

    outColor = vec4(color, 1.0);
}

#endif
