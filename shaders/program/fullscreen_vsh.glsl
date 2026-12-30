// 通用全屏顶点着色器：计算逐帧恒定的光照、方向、曝光与地平线数据并输出为 varying，
// 供 deferred_init / deferred_ssr / deferred_voxy_translucent / composite_fog / composite_taa / final 按需声明 in 消费。
// 需先行引入 constants、uniforms、space、noise、ambient、exposure（透射率/晴晨表面光/水面天体宏需 atmosphere，水波宏需 water/waves）。

#ifndef PROGRAM_FULLSCREEN_VSH_GLSL
#define PROGRAM_FULLSCREEN_VSH_GLSL

#ifdef STAGE_VERTEX

out vec2 vTexCoord;
flat out vec2 vJitter;
flat out float vExposure;
#if defined(FULLSCREEN_TAA_REPROJECT) || defined(FULLSCREEN_FOG)
flat out vec2 vProjInvXY;
#endif
#if defined(FULLSCREEN_FOG) && defined(WATER_FOG) && defined(WATER_UW_GODRAYS) && defined(CAUSTICS_3D_SAMPLER) && !defined(DIM_NO_SHADOW) && !defined(DIM_NO_DIRECT_LIGHT)
flat out float vWaterSurfaceY;
#endif
#ifdef FULLSCREEN_TAA_REPROJECT
flat out float vInvExposure;
flat out float vExposureRatio;
flat out mat3  vCurrToPrevRot;
flat out vec3  vCurrToPrevTrans;
flat out vec3  vCurrToPrevHandTrans;
flat out vec2  vInvViewSize;
#ifdef TAAU
flat out float vStillScale;
#endif
#endif
flat out vec3 vSunDirection;
flat out vec2 vSunHorizDir;
flat out vec3 vMoonDirection;
flat out vec3 vLightDirection;
flat out vec3 vLightDirView;
flat out vec3 vDirectIrradiance;
#ifdef FULLSCREEN_DIRECT_TRANSMITTANCE
flat out vec3 vDirectTransmittance;
#endif
#ifdef FULLSCREEN_CLOUD_TRANSMITTANCE
flat out vec3 vCloudTransmittance;
flat out vec4 vCloudFieldUvRect;
flat out vec3 vCloudSkyAmbient;
#endif
#if defined(FULLSCREEN_WATER_CELESTIAL) && !defined(DIM_NO_ATMOSPHERE)
flat out vec4 vSunDiskTrans;
flat out vec3 vMoonDiskTrans;
#endif
#ifdef FULLSCREEN_FINAL
out vec2 vBloomUv;
flat out vec4 vBloomClamp;
flat out float vSceneScale;
flat out float vBloomScale;
#if TONEMAP == 4 && OPENDRT_LOOK == 0 && !defined(DIM_NO_ATMOSPHERE)
flat out float vOpenDrtDawn;
#endif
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

#if defined(FULLSCREEN_TAA_REPROJECT) || defined(FULLSCREEN_FOG)
    vProjInvXY = 1.0 / vec2(gbufferProjection[0].x, gbufferProjection[1].y);
#endif
#ifdef FULLSCREEN_TAA_REPROJECT
    vec2 expPair = readAdaptedExposurePair();
    float exposure = expPair.x;
    vExposure = (exposure > 1e-4 && exposure < 1e4) ? exposure : 1.0; // 无效槽位回退 1.0
    float prevExposure = (expPair.y > 1e-4 && expPair.y < 1e4) ? expPair.y : vExposure;
    vInvExposure = 1.0 / vExposure;
    vExposureRatio = vExposure / prevExposure;
    // 预合成当前观察空间 -> 上帧观察空间仿射变换与帧级常量，片元重投影减半矩阵乘加
    mat3 prevMvRot = mat3(gbufferPreviousModelView);
    vCurrToPrevRot = prevMvRot * mat3(gbufferModelViewInverse);
    vCurrToPrevHandTrans = prevMvRot * gbufferModelViewInverse[3].xyz + gbufferPreviousModelView[3].xyz;
    vec3 taaCamDelta = cameraPosition - previousCameraPosition;
    vCurrToPrevTrans = vCurrToPrevHandTrans + prevMvRot * taaCamDelta;
    vInvViewSize = 1.0 / vec2(viewWidth, viewHeight);
#ifdef TAAU
    vStillScale = 1.0 - smoothstep(TAAU_STILL_CAM_SQ_LOW, TAAU_STILL_CAM_SQ_HIGH, dot(taaCamDelta, taaCamDelta));
#endif
#else
    float exposure = readAdaptedExposure();
    vExposure = (exposure > 1e-4 && exposure < 1e4) ? exposure : 1.0; // 无效槽位回退 1.0
#endif
#ifdef FULLSCREEN_FINAL
    // final 帧常量外提至顶点阶段，免片元逐像素 textureSize / isEyeInWater / 晨昏权重计算
    vec2 bloomRectMax;
    bloomTile0UvParams(bloomRectMax, vBloomClamp);
    vBloomUv = vTexCoord * bloomRectMax;
    float bloomStrength = isEyeInWater == 1
        ? clamp(BLOOM_STRENGTH * BLOOM_UW_STRENGTH_MULT, 0.0, BLOOM_UW_STRENGTH_MAX)
        : clamp(BLOOM_STRENGTH, 0.0, 1.0);
    // 能量守恒线性混合：mix(scene * exposure, bloom * exposure, s) = scene * ((1 - s) * exposure) + bloom * (s * exposure)
    vSceneScale = (1.0 - bloomStrength) * vExposure;
    vBloomScale = bloomStrength * vExposure;
#if TONEMAP == 4 && OPENDRT_LOOK == 0 && !defined(DIM_NO_ATMOSPHERE)
    float openDrtPhase = 0.25 - abs(fract(sunAngle + 0.25) - 0.5);
    vOpenDrtDawn = smoothstep(-0.006, 0.001, openDrtPhase)
                 * (1.0 - smoothstep(0.005, 0.021, openDrtPhase))
                 * (1.0 - rainStrength);
#endif
#endif

    vSunDirection = normalize(viewToWorldDirection(sunPosition));
    float sunHorizLen = length(vSunDirection.xz);
    vSunHorizDir = sunHorizLen > 1e-4 ? (vSunDirection.xz / sunHorizLen) : vec2(0.0);
    vMoonDirection = normalize(viewToWorldDirection(moonPosition));
    vLightDirView = normalize(shadowLightPosition);
    vLightDirection = normalize(viewToWorldDirection(shadowLightPosition));
#if defined(FULLSCREEN_FOG) && defined(WATER_FOG) && defined(WATER_UW_GODRAYS) && defined(CAUSTICS_3D_SAMPLER) && !defined(DIM_NO_SHADOW) && !defined(DIM_NO_DIRECT_LIGHT)
    vWaterSurfaceY = waterEstimateSurfaceY(vLightDirection);
#endif

    // 统一采用真实世界太阳/月亮高度（含 sunPathRotation 倾角投影），与大气 LUT、透射率及水面严格同轴
    vDirectIrradiance = frameDirectIrradiance(vSunDirection.y, vMoonDirection.y);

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
    // 晨昏竖直面侧向补光直接跟随 clearDawnWeight 平滑过渡，消除日出过地平线跳变；
    // 同步将帧恒定的阳光间接反弹折叠进方向天光，免除片段端逐像素重算
    float sideDawn = clearDawnWeight();
    vSkyAmbientSun = dawnSideLight(vSkyAmbientSun, vSkyAmbient, sideDawn);
    vSkyAmbientAnti = dawnSideLight(vSkyAmbientAnti, vSkyAmbient, sideDawn);
#ifdef FULLSCREEN_DIRECT_TRANSMITTANCE
    vec3 sunBounce = surfaceSunAmbientBounce(vLightDirection, vDirectIrradiance * vDirectTransmittance);
    vSkyAmbient += sunBounce;
    vSkyAmbientSun += sunBounce;
    vSkyAmbientAnti += sunBounce;
#endif
#endif
}

#endif

#endif
