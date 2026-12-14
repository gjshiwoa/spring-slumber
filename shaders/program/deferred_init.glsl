// 延迟初始化 pass（deferred1）：解包 gbuffer（colortex4/5）完成不透明几何光照与天空/云绘制，
// 输出线性主颜色 colortex6、曝光归一化背景快照 colortex4（供水面折射/SSR）及顺序标记 colortex7。
// SR 超分启用时同步在 colortex31 写入相机重投影运动矢量（保留实体 MV）。

#define FULLSCREEN_DIRECT_TRANSMITTANCE

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/packing.glsl"
#include "/lib/common/utils/color.glsl"
#include "/lib/common/utils/filters.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/common/utils/noise.glsl"
#include "/lib/common/pipeline/gbuffer_data.glsl"
#include "/lib/compat/voxy/scene.glsl"
#include "/lib/post/bloom.glsl"
#include "/lib/post/exposure.glsl"
#include "/lib/atmosphere/atmosphere.glsl"
#ifdef CLOUDS_2D
#define FULLSCREEN_CLOUD_TRANSMITTANCE
#endif
#include "/lib/lighting/ambient.glsl"
#include "/program/fullscreen_vsh.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/atmosphere/fog.glsl"
#include "/lib/atmosphere/clouds.glsl"
#include "/lib/lighting/shadow.glsl"
#ifdef STAGE_FRAGMENT
// 通用全屏 vsh 传入的帧数据（须位于 lighting.glsl 之前供 shadeSurface 直接引用）
in vec2 vJitter;
in vec3 vSunDirection;
in vec3 vMoonDirection;
in vec3 vLightDirection;
in vec3 vDirectIrradiance;
in vec3 vDirectTransmittance;
#ifdef CLOUDS_2D
in vec3 vCloudTransmittance;
#endif
in vec3 vSkyAmbient;
in vec3 vSkyAmbientSun;
in vec3 vSkyAmbientAnti;
in vec3 vHorizon;
in float vExposure; // 背景快照编码用
flat in float vSkyLutValid;
#endif
#include "/lib/lighting/lighting.glsl"

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

// 引擎输出指令须直接检查 SR 注入宏，避免旧版 OptiFine 误扫失活分支中的派生宏
#if defined(SR_INSTALLED) && defined(SR_SHOULD_APPLY_SCALE) && SR_SHOULD_APPLY_SCALE == 1
/* RENDERTARGETS: 4,6,7,31 */
#else
/* DRAWBUFFERS:467 */
#endif

layout(location = 0) out vec4 outBgSnapshot; // colortex4：曝光归一化背景快照
layout(location = 1) out vec4 outColor;      // colortex6：线性场景主颜色
layout(location = 2) out vec4 outMisc;       // colortex7：pass 顺序标记与其余槽位透传
#ifdef SR_UPSCALE
layout(location = 3) out vec4 outMotion;     // colortex31：SR 运动矢量
#endif

void main() {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    float depth = texelFetch(depthtex1, pixel, 0).r;
#ifdef VOXY
    // 由 LOD 材质标记区分深度与法线来源（depthtex1 不含 Voxy LOD）
    vec4 lodMaterial = texelFetch(colortex4, pixel, 0);
    vec4 lodAlbedo = unpack2x16To4x8(lodMaterial.rg);
    bool lodSurface = isLodMaterialMarker(lodAlbedo.a);
#endif

    // 去抖全视场 UV（天空视线与几何位置重建共用）
    vec2 uv = applyInverseJitter(gl_FragCoord.xy / vec2(viewWidth, viewHeight), vJitter);

#ifdef VOXY
    vec3 surfaceViewPos = vec3(0.0);
    bool lodPositionValid = false;
    if (lodSurface) {
        lodPositionValid = voxyDepthViewPosition(vxDepthTexOpaque, gl_FragCoord.xy, vJitter, surfaceViewPos);
    }
#endif
    vec3 color;
    bool skyPixel = depth >= 1.0;
#ifdef VOXY
    skyPixel = skyPixel && !lodSurface;
#endif
    if (skyPixel) {
#ifdef DIM_NO_ATMOSPHERE
        // 无大气维度使用常量天空色
        color = DIMENSION_SKY_COLOR;
#if defined(END) && defined(STARS)
        // 末地复用星盘覆盖虚空
        vec3 skyDirView = screenToView(vec3(uv, 1.0));
        vec3 skyDirWorld = normalize(viewToWorldDirection(skyDirView));
        color += getStars(skyDirWorld, vSunDirection, vMoonDirection);
#endif
#else
        // 世界视线方向一次归一，供天空 LUT、天体与平面云共享
        vec3 skyDirView = screenToView(vec3(uv, 1.0));
        vec3 skyDirWorld = normalize(viewToWorldDirection(skyDirView));
        vec3 skyBase = getSkyColorWorld(skyDirWorld, vSunDirection, vMoonDirection, vHorizon, vSkyLutValid > 0.5);

        // 先对天空与云施加边界雾，再按真实云不透明度叠加天体，避免日晕被雾抹除
        vec3 celestial = getSunDiskWorld(skyDirWorld, vSunDirection);
#ifdef MOON_DISK
        celestial += getMoonDiskWorld(skyDirWorld, vMoonDirection);
#endif
        vec3 stars = vec3(0.0);
#ifdef STARS
        stars = getStars(skyDirWorld, vSunDirection, vMoonDirection);
#endif
        float cloudAlpha = 0.0;
#ifdef CLOUDS_2D
        vec4 cloud = getPlanarCloudsWorld(skyDirWorld, vLightDirection,
                                          vDirectIrradiance, vCloudTransmittance, vSkyAmbient,
                                          skyBase, true);
        cloudAlpha = cloud.a;
        color = mix(skyBase, cloud.rgb, cloudAlpha);
#else
        color = skyBase;
#endif
        float skyFogFactor = 0.0;
#ifdef BOUNDARY_FOG
        skyFogFactor = applySkyBoundaryFog(color, skyDirWorld, vSunDirection, vMoonDirection,
                                           vHorizon, vSkyLutValid > 0.5);
#endif
        // 使用真实云不透明度遮挡天体（不乘 1 - skyFogFactor），确保厚云完全遮日
        float celestialVis = 1.0 - smoothstep(0.08, 0.50, cloudAlpha);
        celestialVis *= celestialVis;
        celestialVis *= celestialVis;
        color += (celestial + stars * (1.0 - skyFogFactor)) * celestialVis;
#endif // DIM_NO_ATMOSPHERE
    } else {
        // 解包 gbuffer 几何属性并执行表面着色
#ifdef VOXY
        vec4 gAlbedoSpec = lodMaterial;
#else
        vec4 gAlbedoSpec = texelFetch(colortex4, pixel, 0);
#endif
        vec4 gNormalLm = texelFetch(colortex5, pixel, 0);
#ifdef VOXY
        vec4 gAlbedo = lodAlbedo;
#else
        vec4 gAlbedo = unpack2x16To4x8(gAlbedoSpec.rg);
#endif
        vec3 albedo = srgbToLinear(gAlbedo.rgb);
        float sssStrength = materialSSSStrength(gAlbedo.a);
        vec3 normalView = decodeOctahedral(gNormalLm.rg);
#ifdef VOXY
        if (lodSurface)
            normalView = normalize(mat3(gbufferModelView) * (mat3(vxModelViewInv) * normalView));
#endif
        vec2 lm = remapLightmap(gNormalLm.ba);
#ifdef VOXY
        // 缺失 LOD 深度时无法求阴影位置，回退光照贴图着色保留有效颜色
        if (lodSurface && !lodPositionValid) {
            color = forwardLightmapShade(albedo, lm, vSkyAmbient);
        } else
#endif
        {
#ifdef VOXY
            // LOD 已由独立深度重建位置，避免重复计算原版投影
            vec3 viewPos = lodPositionValid ? surfaceViewPos : screenToView(vec3(uv, depth));
#else
            vec3 viewPos = screenToView(vec3(uv, depth));
#endif
            color = shadeSurface(albedo, normalView, lm, viewPos, vDirectTransmittance, sssStrength,
                                 unpack2x16To4x8(gAlbedoSpec.ba));
        }
    }

    // 写入 pass 顺序标记 1（标志已过 deferred），其余 colortex7 像素透传保值
    outMisc = pixel == PASS_ORDER_MARKER_TEXEL ? vec4(1.0) : texelFetch(colortex7, pixel, 0);

#ifdef SR_UPSCALE
    // 保留实体 MV（b > 0.5），其余像素按不透明深度写相机运动矢量
    vec4 entityMotion = texelFetch(colortex31, pixel, 0);
    outMotion = entityMotion.b > 0.5 ? entityMotion
              : vec4(
#ifdef VOXY
                  lodPositionValid ? voxySceneMotionVector(uv, surfaceViewPos) :
#endif
                  srSceneMotionVector(uv, depth), 0.0, 1.0);
#endif

    // 写入曝光归一化背景快照至 colortex4，供水面位移采样解码使用
    outBgSnapshot = vec4(clamp(color * vExposure / WATER_BG_SNAPSHOT_HEADROOM, 0.0, 1.0), 1.0);
    outColor = vec4(color, 1.0);
}

#endif
