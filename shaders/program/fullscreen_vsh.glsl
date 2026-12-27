// 通用全屏顶点着色器：计算逐帧恒定的光照、方向、曝光与地平线数据并输出为 varying，
// 供 deferred_init / deferred_ssr / composite_fog / composite_taa / final 按需声明 in 消费。
// 需先行引入 constants、uniforms、space、noise、ambient、exposure（透射率/晴晨表面光宏需 atmosphere，水波宏需 water/waves）。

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
flat out vec3 vCloudSkyAmbient;
#endif
#ifdef FULLSCREEN_WATER_WAVES
flat out vec4 vWaveCapCS;
#endif
#if defined(FULLSCREEN_WATER_CELESTIAL) && !defined(DIM_NO_ATMOSPHERE)
flat out vec4 vSunDiskTrans;
flat out vec3 vMoonDiskTrans;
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

    // 统一采用真实世界太阳/月亮高度（含 sunPathRotation 倾角投影），与大气 LUT、透射率及水面严格同轴
    vSunHeight  = vSunDirection.y;
    vMoonHeight = vMoonDirection.y;
    vNoonFactor  = clamp(vSunHeight  * TIME_NOON_RAMP,  0.0, 1.0);
    vNightFactor = clamp(vMoonHeight * TIME_NIGHT_RAMP, 0.0, 1.0);
    vDirectIrradiance = frameDirectIrradiance(vSunHeight, vMoonHeight);

    // 观察者地平线几何与统一直射透射率（与大气天空昼/晨/夜/雨色度同源）
    float r = EARTH_RADIUS + max(cameraPosition.y, 1.0);
#ifdef FULLSCREEN_DIRECT_TRANSMITTANCE
#ifdef DIM_NO_DIRECT_LIGHT
    vDirectTransmittance = vec3(0.0);
#else
    vDirectTransmittance = surfaceDirectTransmittance(r, vLightDirection, vSunDirection);
#endif
#endif
#ifdef FULLSCREEN_CLOUD_TRANSMITTANCE
    // 云层海拔处主光源透射率（与云天空盒烘焙同源）、云形状场矩形与纯大气天光（防自反馈）
    vCloudTransmittance = cloudDirectTransmittance(vLightDirection, vSunDirection);
    vec2 invCloudBuf = 1.0 / vec2(textureSize(colortex1, 0));
    vCloudFieldUvRect = cloudFieldRect() * invCloudBuf.xyxy;
    float cloudLutValid;
    vCloudSkyAmbient = skyAmbientPureColor(cloudLutValid);
#endif
#if defined(FULLSCREEN_WATER_CELESTIAL) && !defined(DIM_NO_ATMOSPHERE)
    // 水面镜中日/月盘与日晕用纯物理透射率（与主天空解耦于地表晨光校色）
    vSunDiskTrans = celestialSunTransmittance(r, vSunDirection);
    vMoonDiskTrans = celestialMoonTransmittance(r, vMoonDirection);
#endif
    vHorizon = observerHorizonGeometry();

    // 天空 LUT 有效性探针与方向性天光环境色
    float skyLutValid;
    skyAmbientDirectional(vSkyAmbient, vSkyAmbientSun, vSkyAmbientAnti, skyLutValid);
    vSkyLutValid = skyLutValid;
#if defined(FULLSCREEN_SURFACE_LIGHT) && !defined(DIM_NO_DIRECT_LIGHT)
    // 晨昏竖直面侧向补光直接跟随 clearDawnWeight 平滑过渡，消除日出过地平线跳变
    float sideDawn = clearDawnWeight();
    vSkyAmbientSun = dawnSideLight(vSkyAmbientSun, vSkyAmbient, sideDawn);
    vSkyAmbientAnti = dawnSideLight(vSkyAmbientAnti, vSkyAmbient, sideDawn);
#endif
#ifdef FULLSCREEN_WATER_WAVES
    vWaveCapCS = waterWaveCapMorphCS();
#endif
}

#endif

#endif
