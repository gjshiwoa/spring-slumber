// 通用全屏顶点着色器：计算逐帧恒定的光照、方向、曝光与地平线数据并输出为 varying，
// 供 deferred_init / deferred_ssr / composite_fog / composite_taa / final 按需声明 in 消费。
// 需先行引入 constants、uniforms、space、noise、ambient、exposure（透射率宏需引入 atmosphere）。

#ifndef PROGRAM_FULLSCREEN_VSH_GLSL
#define PROGRAM_FULLSCREEN_VSH_GLSL

#ifdef STAGE_VERTEX

out vec2 vTexCoord;
out vec2 vJitter;
out float vExposure;
out vec3 vSunDirection;
out vec3 vMoonDirection;
out vec3 vLightDirection;
out float vSunHeight;
out float vMoonHeight;
out float vNoonFactor;
out float vNightFactor;
out vec3 vDirectIrradiance;
#ifdef FULLSCREEN_DIRECT_TRANSMITTANCE
out vec3 vDirectTransmittance;
#endif
#ifdef FULLSCREEN_CLOUD_TRANSMITTANCE
out vec3 vCloudTransmittance;
#endif
out vec3 vSkyAmbient;
out vec3 vSkyAmbientSun;
out vec3 vSkyAmbientAnti;
out vec3 vHorizon;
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

    float exposure = readAdaptedExposure();
    vExposure = (exposure > 1e-4 && exposure < 1e4) ? exposure : 1.0; // 无效槽位回退 1.0

    vSunDirection = normalize(viewToWorldDirection(sunPosition));
    vMoonDirection = normalize(viewToWorldDirection(moonPosition));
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
    // 云层海拔处主光源透射率（与相机高度解耦）
    vCloudTransmittance = exp(-opticalDepthToSpace(EARTH_RADIUS + CLOUDS_2D_HEIGHT, vLightDirection.y));
#endif
    vHorizon = observerHorizonGeometry();

    // 天空 LUT 有效性探针与方向性天光环境色
    float skyLutValid;
    skyAmbientDirectional(vSkyAmbient, vSkyAmbientSun, vSkyAmbientAnti, skyLutValid);
    vSkyLutValid = skyLutValid;
}

#endif

#endif
