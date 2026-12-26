// 通用全屏顶点着色器：计算逐帧恒定的光照、方向、曝光与地平线数据并输出为 varying，
// 供 deferred_init / deferred_ssr / composite_fog / composite_taa / final 按需声明 in 消费。
// 需先行引入 constants、uniforms、space、noise、ambient、exposure（透射率宏需引入 atmosphere）。

#ifndef PROGRAM_FULLSCREEN_VSH_GLSL
#define PROGRAM_FULLSCREEN_VSH_GLSL

#ifdef STAGE_VERTEX

out vec2 vTexCoord;
flat out vec2 vJitter;
flat out float vExposure;
#ifdef FULLSCREEN_TAA_REPROJECT
flat out float vInvExposure;
flat out float vExposureRatio;
#endif
flat out vec3 vSunDirection;
flat out vec2 vSunHorizDir;
flat out vec3 vMoonDirection;
flat out vec3 vLightDirection;
flat out vec3 vLightDirView;
flat out float vSunHeight;
flat out float vMoonHeight;
flat out float vNoonFactor;
flat out float vNightFactor;
flat out vec3 vDirectIrradiance;
#ifdef FULLSCREEN_DIRECT_TRANSMITTANCE
flat out vec3 vDirectTransmittance;
#endif
#ifdef FULLSCREEN_CLOUD_TRANSMITTANCE
flat out vec3 vCloudTransmittance;
flat out vec4 vCloudFieldUvRect;
#endif
#ifdef FULLSCREEN_WATER_WAVES
flat out vec4 vWaveCapCS;
#endif
flat out vec3 vSkyAmbient;
flat out vec3 vSkyAmbientSun;
flat out vec3 vSkyAmbientAnti;
flat out vec3 vHorizon;
flat out float vSkyLutValid;

void main() {
    gl_Position = ftransform();
    vTexCoord = gl_MultiTexCoord0.xy;
#if defined(FULLSCREEN_RENDER_REGION) && (defined(TAAU) || defined(SR_UPSCALE))
    // TAAU / SR 启用且声明 FULLSCREEN_RENDER_REGION 时，将 quad 缩至左下渲染子区域
    vec2 regionScale = renderRegionScale();
    gl_Position.xy = gl_Position.xy * regionScale + (regionScale - 1.0) * gl_Position.w;
    vTexCoord *= regionScale;
#endif
    vJitter = taaJitterUV();

#ifdef FULLSCREEN_TAA_REPROJECT
    vec2 expPair = readAdaptedExposurePair();
    float exposure = expPair.x;
    vExposure = (exposure > 1e-4 && exposure < 1e4) ? exposure : 1.0; // 无效槽位回退 1.0
    float prevExposure = (expPair.y > 1e-4 && expPair.y < 1e4) ? expPair.y : vExposure;
    vInvExposure = 1.0 / vExposure;
    vExposureRatio = vExposure / prevExposure;
#else
    float exposure = readAdaptedExposure();
    vExposure = (exposure > 1e-4 && exposure < 1e4) ? exposure : 1.0; // 无效槽位回退 1.0
#endif

    vSunDirection = normalize(viewToWorldDirection(sunPosition));
    float sunHorizLen = length(vSunDirection.xz);
    vSunHorizDir = sunHorizLen > 1e-4 ? (vSunDirection.xz / sunHorizLen) : vec2(0.0);
    vMoonDirection = normalize(viewToWorldDirection(moonPosition));
    vLightDirView = normalize(shadowLightPosition);
    vLightDirection = normalize(viewToWorldDirection(shadowLightPosition));

    // 统一时间因子与大气顶直射辐照度
    vSunHeight  = sin(sunAngle * TAU);
    vMoonHeight = vMoonDirection.y;
    vNoonFactor  = clamp(vSunHeight  * TIME_NOON_RAMP,  0.0, 1.0);
    vNightFactor = clamp(vMoonHeight * TIME_NIGHT_RAMP, 0.0, 1.0);
    vDirectIrradiance = frameDirectIrradiance(vSunHeight, vMoonHeight);

    // 观察者地平线几何与主光源透射率
    float r = EARTH_RADIUS + max(cameraPosition.y, 1.0);
#ifdef FULLSCREEN_DIRECT_TRANSMITTANCE
    // 按相机高度近似表面透射率，并缩放光学深度防止低日角过度偏红
    vDirectTransmittance = exp(-opticalDepthToSpace(r, vLightDirection.y) * DIRECT_TRANSMITTANCE_TAU_SCALE);
#endif
#ifdef FULLSCREEN_CLOUD_TRANSMITTANCE
    // 云层海拔处主光源透射率（与相机高度解耦）与云形状场归一化矩形（免片元逐像素查表）
    vCloudTransmittance = exp(-opticalDepthToSpace(EARTH_RADIUS + CLOUDS_2D_HEIGHT, vLightDirection.y));
    vec2 invCloudBuf = 1.0 / vec2(textureSize(colortex1, 0));
    vCloudFieldUvRect = cloudFieldRect() * invCloudBuf.xyxy;
#endif
    vHorizon = observerHorizonGeometry();

    // 天空 LUT 有效性探针与方向性天光环境色
    float skyLutValid;
    skyAmbientDirectional(vSkyAmbient, vSkyAmbientSun, vSkyAmbientAnti, skyLutValid);
    vSkyLutValid = skyLutValid;
#if defined(FULLSCREEN_SURFACE_LIGHT) && !defined(DIM_NO_DIRECT_LIGHT)
    float dawn = clearDawnWeight() * smoothstep(0.0, 0.015, vSunHeight);
    vDirectTransmittance = surfaceDawnTransmission(vDirectTransmittance, dawn);
    vSkyAmbientSun = dawnSideLight(vSkyAmbientSun, vSkyAmbient, dawn);
    vSkyAmbientAnti = dawnSideLight(vSkyAmbientAnti, vSkyAmbient, dawn);
#endif
#ifdef FULLSCREEN_WATER_WAVES
    vWaveCapCS = waterWaveCapMorphCS();
#endif
}

#endif

#endif
