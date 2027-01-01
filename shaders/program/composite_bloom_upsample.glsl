// Bloom 上采样 pass（入口定义 BLOOM_LEVEL = 4~0）：自粗向细 tent 放大合并至 colortex1。
// BLOOM_LEVEL == 0 时同步维护 colortex7（天空 LUT、云天空盒、空气透视 LUT、曝光与顺序标记），DRAWBUFFERS 由入口声明。
// 所有非目标像素复制回写而非 discard，确保 main/alt 缓冲翻转下跨 pass 保值。

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/pipeline/varying_io.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/filters.glsl"
#include "/lib/common/utils/color.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/common/utils/noise.glsl"
#include "/lib/common/utils/packing.glsl"
#include "/lib/post/bloom.glsl"
#include "/lib/post/exposure.glsl"
#include "/lib/atmosphere/atmosphere.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/atmosphere/aerial.glsl"
#include "/lib/lighting/ambient.glsl"
#include "/lib/atmosphere/clouds.glsl"

VARYING vec2 vTexCoord;
flat VARYING vec4 vTargetRectPx;
#if BLOOM_LEVEL == 0
flat VARYING vec2 vMiscBboxMax;
#endif
#if BLOOM_LEVEL == 0 && !defined(DIM_NO_ATMOSPHERE)
flat VARYING float vSkyObserverRadius;
flat VARYING vec3 vSkyHorizon;
flat VARYING vec3 vSkySunDirection;
flat VARYING vec3 vSkyMoonDirection;
flat VARYING vec3 vSkySunOpticalDepth;
flat VARYING vec3 vSkyMoonOpticalDepth;
flat VARYING vec3 vSkySunAmbientField;
flat VARYING vec3 vSkyMoonAmbientField;
flat VARYING float vSkyLutValid;
// 预烘焙供 gbuffers_water / gbuffers_entities 顶点直接读取的帧级直射、天体透射与纯大气天光
flat VARYING vec3 vFrameDirectLight;
flat VARYING vec4 vFrameSunDiskTrans;
flat VARYING vec3 vFrameMoonDiskTrans;
flat VARYING vec3 vPureSkyAmbient;
#ifdef CLOUDS_2D
// 云天空盒烘焙帧数据（与 fullscreen_vsh 保持同名同式）
flat VARYING vec3 vLightDirection;
flat VARYING vec3 vDirectIrradiance;
flat VARYING vec3 vCloudTransmittance;
#endif
#endif

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

#if BLOOM_LEVEL == 0
layout(location = 0) out vec4 outColor; // colortex1：tile 图集
layout(location = 1) out vec4 outMisc;  // colortex7：天空/云/空气透视 LUT、曝光与顺序标记
#else
layout(location = 0) out vec4 outColor;
#endif

void main() {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    vec2 pixelF = vec2(pixel);
    // 仅更新当前 BLOOM_LEVEL，整数像素边界对齐 VS 预计算的 vTargetRectPx 避免边缘串色与逐片元循环
    bool inTargetTile = all(greaterThanEqual(pixelF, vTargetRectPx.xy))
                     && all(lessThan(pixelF, vTargetRectPx.xy + vTargetRectPx.zw));
    if (inTargetTile) {
        vec2 tileLocal = (pixelF + 0.5 - vTargetRectPx.xy) / vTargetRectPx.zw;
        outColor = vec4(bloomUpsampleTile(BLOOM_LEVEL, tileLocal, pixel), 1.0);
    }

#if BLOOM_LEVEL == 0
    bool inMiscBbox = all(lessThanEqual(vTexCoord, vMiscBboxMax));

    // final 仅消费 tile0，tile1~5 在本 pass 后无任何读者，非目标区域直接清零免回读 colortex1
    if (!inTargetTile) outColor = vec4(0.0);

    if (pixel == exposureTexel()) {
        // 自动曝光槽位：单纹素测光平滑，rg 同步保存本帧新曝光与上帧生效曝光供 TAA 重映射
        float target = targetExposure(sceneAverageLuminance());
#ifndef DIM_NO_ATMOSPHERE
        target = adjustDawnTargetExposure(target, dawnPhase(), clearDawnWeight());
#endif
        outMisc = vec4(adaptedExposurePair(target), 0.0, 1.0);
    } else if (pixel == PASS_ORDER_MARKER_TEXEL) {
        // 帧末复位 pass 顺序标记，须在透传分支前执行
        outMisc = vec4(0.0);
    }
#ifndef DIM_NO_ATMOSPHERE
    else if (pixel.x == AMBIENT_SH0_TEXEL.x
          && pixel.y >= AMBIENT_SH0_TEXEL.y
          && pixel.y <= AMBIENT_SHZ_TEXEL.y) {
        // 完整上半球八面体天空盒 25 方向 L1 球谐预烘焙（4 槽合并单分支，同 warp 锁步并行）
        outMisc = skyboxAmbientBakeTexel(pixel.y - AMBIENT_SH0_TEXEL.y,
                                         vSkySunDirection, vSkyLutValid > 0.5);
    } else if (pixel == AMBIENT_PURE_TEXEL) {
        // 预烘焙纯大气天光（不含云，供主天空云层单次读取免 8-tap LUT 采样）
        outMisc = vec4(vPureSkyAmbient, SKYVIEW_LUT_VALID_MARKER);
    } else if (pixel == FRAME_DIRECT_LIGHT_TEXEL) {
        // 预烘焙帧级直射光（供 gbuffers_water / gbuffers_entities 顶点免 Chapman erfcx 读取）
        outMisc = vec4(vFrameDirectLight, SKYVIEW_LUT_VALID_MARKER);
    } else if (pixel == FRAME_SUN_DISK_TEXEL) {
        outMisc = vFrameSunDiskTrans;
    } else if (pixel == FRAME_MOON_DISK_TEXEL) {
        outMisc = vec4(vFrameMoonDiskTrans, SKYVIEW_LUT_VALID_MARKER);
    }
    else if (pixel.y < 2 * SKYVIEW_LUT_H
          && pixel.x >= SKYVIEW_LUT_ORIGIN_X
          && pixel.x <  SKYVIEW_LUT_ORIGIN_X + SKYVIEW_LUT_W) {
        // colortex7 天空 view LUT：太阳（上半）与月亮（下半）半区重算
        ivec2 localPos = ivec2(pixel.x - SKYVIEW_LUT_ORIGIN_X, pixel.y % SKYVIEW_LUT_H);
        bool sunHalf = pixel.y >= SKYVIEW_LUT_H;
        vec3 lightDirection = sunHalf ? vSkySunDirection : vSkyMoonDirection;
        vec3 lightOpticalDepth = sunHalf ? vSkySunOpticalDepth : vSkyMoonOpticalDepth;
        vec3 irradiance = sunHalf ? SOLAR_IRRADIANCE : MOON_IRRADIANCE;
        vec3 ambientField = sunHalf ? vSkySunAmbientField : vSkyMoonAmbientField;

        // 光源低于地平线阈值时整半区写黑，仅保留有效标记
        vec3 skyColor = vec3(0.0);
        if (lightDirection.y > SKY_LIGHT_MIN_HEIGHT) {
            skyColor = skyViewLutTexel(localPos, vSkyObserverRadius, vSkyHorizon,
                                       lightDirection, lightOpticalDepth, irradiance, ambientField);
        }
        outMisc = vec4(skyColor, SKYVIEW_LUT_VALID_MARKER);
    }
    else if (pixel.x < SKYBOX_LUT_SIZE && pixel.y < SKYBOX_LUT_SIZE) {
        // 完整上半球天空盒（[0,180)^2 八面体，关闭 CLOUDS_2D 时也正常烘焙纯天空）：
        // rgb = 天空 LUT + 夜空气辉（开启云时已合成云层），a = 云不透明度（供水面镜中日月盘遮挡）
        vec3 skyboxDir = cloudSkyboxDir(pixel);
        vec3 skyboxBase = getSkyColorWorld(skyboxDir, vSkySunDirection, vSkyMoonDirection,
                                           vSkyHorizon, vSkyLutValid > 0.5);
#ifdef CLOUDS_2D
        vec4 cloud = getPlanarCloudsWorld(skyboxDir, vSkySunDirection, vLightDirection,
                                          vDirectIrradiance, vCloudTransmittance, vPureSkyAmbient,
                                          skyboxBase, vec4(0.0), false);
        float cloudAlpha = clamp(cloud.a, 0.0, 1.0);
        outMisc = vec4(mix(skyboxBase, max(cloud.rgb, vec3(0.0)), cloudAlpha), cloudAlpha);
#else
        outMisc = vec4(skyboxBase, 0.0);
#endif
    }
#if defined(AERIAL_PERSPECTIVE) && !defined(FOG_UNIFIED_COLOR)
    else if (pixel.x >= AERIAL_LUT_ORIGIN_X && pixel.x < AERIAL_LUT_ORIGIN_X + AERIAL_LUT_W
          && pixel.y < AERIAL_LUT_H * AERIAL_LUT_SLICES) {
        // 空气透视 LUT（统一雾档无需生成，由上方宏门控跳过）
        outMisc = aerialLutTexel(ivec2(pixel.x - AERIAL_LUT_ORIGIN_X, pixel.y), vSkyObserverRadius, vSkyHorizon,
                                 vSkySunDirection, vSkySunOpticalDepth, vSkySunAmbientField,
                                 vSkyMoonDirection, vSkyMoonOpticalDepth, vSkyMoonAmbientField);
    }
#endif
#endif // !DIM_NO_ATMOSPHERE
    else {
        // 其余槽位在包围盒内透传保值，盒外无读者写 0
        outMisc = inMiscBbox ? texelFetch(colortex7, pixel, 0) : vec4(0.0);
    }
#else
    // 复制回写非目标 tile，维持 main/alt 翻转下的完整图集
    if (!inTargetTile) outColor = texelFetch(colortex1, pixel, 0);
#endif
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

void main() {
    vec4 pos = ftransform();
    vec2 quadUv = pos.xy / pos.w * 0.5 + 0.5;
    // 压缩 quad 到所需包围盒，并预传目标矩形给片元阶段
    vTargetRectPx = bloomTilePixelRect(BLOOM_LEVEL);
#if BLOOM_LEVEL == 0
    // final 仅消费 tile0，无需保活 tile1~5，收缩至 tile0 与 colortex7 杂项簇的联合包围盒
    vec4 tile0Rect = bloomTileRect(0);
    vec2 miscMax = bloomMiscRectMax();
    vec2 rectMax = max(tile0Rect.xy + tile0Rect.zw, miscMax);
    vMiscBboxMax = miscMax;

#ifndef DIM_NO_ATMOSPHERE
    // 逐帧 LUT 常量在顶点阶段计算一次，避免片段逐纹素重复求值
    vSkyObserverRadius = EARTH_RADIUS + max(cameraPosition.y, 1.0);
    vSkyHorizon = observerHorizonGeometry();

    vSkySunDirection = sunDirectionWorld();
    vSkyMoonDirection = moonDirectionWorld();
    vSkySunOpticalDepth = opticalDepthToSpace(vSkyObserverRadius, vSkySunDirection.y);
    vSkyMoonOpticalDepth = opticalDepthToSpace(vSkyObserverRadius, vSkyMoonDirection.y);
    vSkySunAmbientField = vSkySunDirection.y > SKY_LIGHT_MIN_HEIGHT
        ? skyAmbientField(vSkyObserverRadius, vSkySunDirection, vSkySunOpticalDepth, SOLAR_IRRADIANCE)
        : vec3(0.0);
    vSkyMoonAmbientField = vSkyMoonDirection.y > SKY_LIGHT_MIN_HEIGHT
        ? skyAmbientField(vSkyObserverRadius, vSkyMoonDirection, vSkyMoonOpticalDepth, MOON_IRRADIANCE)
        : vec3(0.0);

    float cloudSkyLutValid;
    vPureSkyAmbient = skyAmbientPureColor(cloudSkyLutValid);
    vSkyLutValid = cloudSkyLutValid;

    // 复用已求出的日/月大气光学深度预烘焙帧级透射槽，免几何顶点重复算 Chapman erfcx
    vec3 frameLightDir = normalize(viewToWorldDirection(shadowLightPosition));
    vec3 frameDirectIrr = frameDirectIrradiance(vSkySunDirection.y, vSkyMoonDirection.y);
    vFrameDirectLight = frameDirectIrr * surfaceDirectTransmittance(vSkyObserverRadius, frameLightDir, vSkySunDirection);
    float frameMieAm = MIE_SCATTERING_COEFFICIENTS.r
                     * airMass(vSkyObserverRadius, max(vSkySunDirection.y, 0.0), SKY_NO_HIT, MIE_SCALE_HEIGHT);
    vFrameSunDiskTrans = vec4(exp(-vSkySunOpticalDepth * DIRECT_TRANSMITTANCE_TAU_SCALE), frameMieAm);
    vFrameMoonDiskTrans = exp(-vSkyMoonOpticalDepth);

#ifdef CLOUDS_2D
    // 云天空盒烘焙帧数据（与 fullscreen_vsh 保持同名同式，使用纯大气天光避免云环境光自反馈）
    vLightDirection = frameLightDir;
    vDirectIrradiance = frameDirectIrr;
    vCloudTransmittance = cloudDirectTransmittance(vLightDirection, vSkySunDirection);
#endif
#endif
#else
    vec2 rectMax = bloomTileRectMax();
#endif
    vec2 rectUv = quadUv * rectMax;
    pos.xy = (rectUv * 2.0 - 1.0) * pos.w;
    gl_Position = pos;
    vTexCoord = rectUv;
}

#endif
