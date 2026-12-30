// 延迟初始化 pass（deferred1）：解包 gbuffer（colortex4/5）完成不透明几何光照与天空/云绘制，
// 输出线性主颜色 colortex6 与曝光归一化背景快照 colortex4（供水面折射/SSR）；
// colortex7 顺序标记已前移至 deferred pass，免除本 pass 全屏读写 colortex7。
// 天空与地形同 pass 执行以便全 SM 并行排布、避免小占比天空独立 pass 引发尾波空转与额外 colortex6 写带宽；
// SR 超分启用时同步在 colortex31 写入相机重投影运动矢量（保留实体 MV），启用远景 LOD 时一并导出 colortex20 合并深度。

#define FULLSCREEN_DIRECT_TRANSMITTANCE
#define FULLSCREEN_SURFACE_LIGHT
#define CAUSTICS_3D_ON_COLORTEX3

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/packing.glsl"
#include "/lib/common/utils/color.glsl"
#include "/lib/common/utils/filters.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/common/utils/noise.glsl"
#include "/lib/common/pipeline/gbuffer_data.glsl"
#define DH_STAGE_DEFERRED
#include "/lib/compat/lod/scene.glsl"
#include "/lib/post/bloom.glsl"
#include "/lib/post/exposure.glsl"
#include "/lib/atmosphere/atmosphere.glsl"
#ifdef CLOUDS_2D
#define FULLSCREEN_CLOUD_TRANSMITTANCE
#endif
#include "/lib/lighting/ambient.glsl"
#include "/program/fullscreen_vsh.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/atmosphere/clouds.glsl"
#include "/lib/lighting/caustics.glsl"
#include "/lib/lighting/shadow.glsl"
#ifdef STAGE_FRAGMENT
// 通用全屏 vsh 传入的帧数据（全 flat 免去逐片元 IPA 插值，须位于 lighting.glsl 之前供 shadeSurface 直接引用）
flat in vec2 vJitter;
flat in vec3 vSunDirection;
flat in vec2 vSunHorizDir;
flat in vec3 vMoonDirection;
flat in vec3 vLightDirection;
flat in vec3 vLightDirView;
flat in vec3 vDirectIrradiance;
flat in vec3 vDirectTransmittance;
#ifdef CLOUDS_2D
flat in vec3 vCloudTransmittance;
flat in vec4 vCloudFieldUvRect;
flat in vec3 vCloudSkyAmbient;
#endif
flat in vec3 vSkyAmbient;
flat in vec3 vSkyAmbientSun;
flat in vec3 vSkyAmbientAnti;
flat in vec3 vHorizon;
flat in float vExposure; // 背景快照编码用
flat in float vSkyLutValid;
#endif
#include "/lib/lighting/lighting.glsl"

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

// 引擎输出指令须直接检查外部注入宏，避免旧版 OptiFine 误扫失活分支中的派生宏
#if (defined(VOXY) || defined(DISTANT_HORIZONS)) && defined(SR_INSTALLED) && defined(SR_SHOULD_APPLY_SCALE) && SR_SHOULD_APPLY_SCALE == 1
/* RENDERTARGETS: 4,6,20,31 */
#elif defined(SR_INSTALLED) && defined(SR_SHOULD_APPLY_SCALE) && SR_SHOULD_APPLY_SCALE == 1
/* RENDERTARGETS: 4,6,31 */
#else
/* DRAWBUFFERS:46 */
#endif

layout(location = 0) out vec4 outBgSnapshot; // colortex4：曝光归一化背景快照
layout(location = 1) out vec4 outColor;      // colortex6：线性场景主颜色
#if defined(LOD_ACTIVE) && defined(SR_UPSCALE)
layout(location = 2) out vec4 outSrDepth;    // colortex20：SR 合并深度（原版投影域）
layout(location = 3) out vec4 outMotion;     // colortex31：SR 运动矢量
#elif defined(SR_UPSCALE)
layout(location = 2) out vec4 outMotion;     // colortex31：SR 运动矢量
#endif

void main() {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    float depth = texelFetch(depthtex1, pixel, 0).r;
    // 去抖全视场 UV（天空视线与几何位置重建共用）
    vec2 uv = applyInverseJitter(gl_FragCoord.xy / vec2(viewWidth, viewHeight), vJitter);

#ifdef VOXY
    // Voxy 在原版之后绘制，由 colortex4 材质标记区分深度与法线来源
    vec4 lodMaterial = texelFetch(colortex4, pixel, 0);
    vec4 lodAlbedo = unpack2x16To4x8(lodMaterial.rg);
    bool lodSurface = isLodMaterialMarker(lodAlbedo.a);
    vec3 surfaceViewPos = vec3(0.0);
    bool lodPositionValid = false;
    if (lodSurface) {
        lodPositionValid = lodOpaqueDepthViewPosition(gl_FragCoord.xy, vJitter, surfaceViewPos);
    }
    bool skyPixel = depth >= 1.0 && !lodSurface;
#elif defined(DISTANT_HORIZONS)
    // DH 早于原版绘制：原版 depth < 1.0 时直接覆盖；仅在原版天空槽查 DH 深度，纯天空像素跳过 colortex4 读取
    float dhDepth = depth >= 1.0 ? texelFetch(DH_DEPTH_OPAQUE, pixel, 0).r : 1.0;
    bool lodSurface = depth >= 1.0 && dhDepth > 0.0 && dhDepth < 1.0;
    vec3 surfaceViewPos = vec3(0.0);
    bool lodPositionValid = false;
    if (lodSurface) {
        surfaceViewPos = dhViewPositionFromDepth(uv, dhDepth);
        lodPositionValid = surfaceViewPos.z < 0.0;
    }
    bool skyPixel = depth >= 1.0 && !lodPositionValid;
#else
    bool skyPixel = depth >= 1.0;
#endif
    vec3 color;
    if (skyPixel) {
#ifdef DIM_NO_ATMOSPHERE
        // 无大气维度使用常量天空色
        color = DIMENSION_SKY_COLOR;
#if defined(END) && defined(STARS)
        // 末地复用星盘覆盖虚空（对称透视射线直算，免 mat4 乘法与透视除法）
        vec3 skyDirView = vec3((uv * 2.0 - 1.0) / vec2(gbufferProjection[0].x, gbufferProjection[1].y), -1.0);
        vec3 skyDirWorld = normalize(viewToWorldDirection(skyDirView));
        color += getStars(skyDirWorld, vSunDirection, vMoonDirection);
#endif
#else
        // 世界视线方向一次归一，供天空 LUT、边界雾、双层云与天体共享
        vec3 skyDirView = vec3((uv * 2.0 - 1.0) / vec2(gbufferProjection[0].x, gbufferProjection[1].y), -1.0);
        vec3 skyDirWorld = normalize(viewToWorldDirection(skyDirView));
        float skyFogFactor = 0.0;
#ifdef BOUNDARY_FOG
        if (isEyeInWater == 0) {
            float zenithFactor = skyBoundaryWeight(skyDirWorld.y, BOUNDARY_FOG_ZENITH);
            skyFogFactor = zenithFactor * zenithFactor;
        }
#endif
        vec3 horizonFogColor;
        vec3 skyBase = getSkyAndHorizonWorld(skyDirWorld, vSunDirection, vMoonDirection, vHorizon,
                                             vSkyLutValid > 0.5, skyFogFactor > 0.0, horizonFogColor);

        // 先求值云层再按遮挡门控天体，避免 12 个天体寄存器跨云层步进存活，并在厚云下跳过日月星求值
        float cloudAlpha = 0.0;
#ifdef CLOUDS_2D
        vec4 cloud = getPlanarCloudsWorld(skyDirWorld, vSunDirection, vLightDirection,
                                          vDirectIrradiance, vCloudTransmittance, vCloudSkyAmbient,
                                          skyBase, vCloudFieldUvRect, true);
        cloudAlpha = cloud.a;
        color = mix(skyBase, cloud.rgb, cloudAlpha);
#else
        color = skyBase;
#endif
        if (skyFogFactor > 0.0) {
            color = mix(color, horizonFogColor, skyFogFactor);
        }
        // 高亮盘面随光学厚度快速衰减，散射日晕可穿过薄云（与水面反射共用分项遮挡公式）
        float diskVis;
        float haloVis;
        float celestialVis;
        skyCloudCelestialVisibility(cloudAlpha, vSunDirection.y, diskVis, haloVis, celestialVis);
        if (diskVis > 1e-4 || haloVis > 1e-4) {
            vec3 sunHalo;
            vec3 sunDisk = getSunDiskWorld(skyDirWorld, vSunDirection, sunHalo);
            color += sunDisk * diskVis + sunHalo * haloVis;
        }
        if (celestialVis > 1e-4) {
            vec3 celestial = vec3(0.0);
#ifdef MOON_DISK
            celestial += getMoonDiskWorld(skyDirWorld, vMoonDirection);
#endif
#ifdef STARS
            celestial += getStars(skyDirWorld, vSunDirection, vMoonDirection) * (1.0 - skyFogFactor);
#endif
            color += celestial * celestialVis;
        }
#endif // DIM_NO_ATMOSPHERE
    } else {
        // 尽早发射 gbuffer 读取，利用视角位置/视距/时域抖动 ALU 隐藏 colortex4/5 的 LGSB 延迟
#ifdef VOXY
        vec4 gAlbedoSpec = lodMaterial;
#else
        vec4 gAlbedoSpec = texelFetch(colortex4, pixel, 0);
#endif
        vec4 gNormalLm = texelFetch(colortex5, pixel, 0);

#ifdef LOD_ACTIVE
        // LOD 已由独立深度重建位置，避免重复计算原版投影
        vec3 viewPos = lodPositionValid ? surfaceViewPos : screenToViewCanonical(uv, depth);
#else
        vec3 viewPos = screenToViewCanonical(uv, depth);
#endif
        float distWorld = length(viewPos);
        float dither = temporalBayer64(gl_FragCoord.xy);

#ifdef VOXY
        vec4 gAlbedo = lodAlbedo;
#else
        vec4 gAlbedo = unpack2x16To4x8(gAlbedoSpec.rg);
#endif
        vec3 albedo = srgbToLinear(gAlbedo.rgb);
        float sssStrength = materialSSSStrength(gAlbedo.a);
        vec3 normalView = decodeOctahedral(gNormalLm.rg);
#ifdef LOD_ACTIVE
        if (lodSurface)
            normalView = lodNormalToView(normalView);
#endif
        vec2 lm = remapLightmap(gNormalLm.ba);
#ifdef LOD_ACTIVE
        // 缺失 LOD 深度时无法求阴影位置，回退光照贴图着色保留有效颜色
        if (lodSurface && !lodPositionValid) {
            color = forwardLightmapShade(albedo, lm, vSkyAmbient);
        } else
#endif
        {
#ifdef PBR_MATERIALS
            vec4 specMap = unpack2x16To4x8(gAlbedoSpec.ba);
#else
            vec4 specMap = vec4(0.0);
#endif
            color = shadeSurface(albedo, normalView, lm, viewPos, distWorld, dither,
                                 vDirectTransmittance, sssStrength, specMap);
        }
    }

#if defined(LOD_ACTIVE) && defined(SR_UPSCALE)
    // 与光照/运动矢量同源导出 SR 合并深度（原版投影域，不回写 depthtex），免 composite_fog 重复重建与覆写 colortex31
    outSrDepth = vec4(lodPositionValid ? min(lodWindowDepth(surfaceViewPos), 1.0 - 1.0 / 16777216.0) : depth);
#endif
#ifdef SR_UPSCALE
    // 保留实体 MV（b > 0.5），其余像素按不透明深度写相机运动矢量
    vec4 entityMotion = texelFetch(colortex31, pixel, 0);
    outMotion = entityMotion.b > 0.5 ? entityMotion
              : vec4(
#ifdef LOD_ACTIVE
                  lodPositionValid ? lodSceneMotionVector(uv, surfaceViewPos) :
#endif
                  srSceneMotionVector(uv, depth), 0.0, 1.0);
#endif

    // 写入曝光归一化背景快照至 colortex4，供水面位移采样解码使用
    outBgSnapshot = vec4(clamp(color * vExposure / WATER_BG_SNAPSHOT_HEADROOM, 0.0, 1.0), 1.0);
    outColor = vec4(color, 1.0);
}

#endif
