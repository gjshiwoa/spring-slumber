// 通用全屏顶点着色器：计算逐帧恒定的光照、方向、曝光与地平线数据并输出为 varying，
// 供 deferred_init / deferred_ssr / deferred_voxy_translucent / composite_fog / composite_taa / final 按需声明 in 消费。
// 需先行引入 constants、uniforms、space、noise、ambient、exposure（透射率/晴晨表面光/水面天体宏需 atmosphere，水波宏需 water/waves）。

#ifndef PROGRAM_FULLSCREEN_VSH_GLSL
#define PROGRAM_FULLSCREEN_VSH_GLSL

#ifdef STAGE_VERTEX

out vec2 vTexCoord;
flat out vec2 vJitter;
flat out float vExposure;
#if defined(FULLSCREEN_TAA_REPROJECT) || defined(FULLSCREEN_FOG) || defined(FULLSCREEN_GI_REBLUR) || defined(FULLSCREEN_GI_TRACE)
flat out vec2 vProjInvXY;
flat out vec2 vInvViewSize;
#endif
#if defined(FULLSCREEN_FOG) && defined(WATER_FOG) && defined(WATER_UW_GODRAYS) && defined(CAUSTICS_3D_SAMPLER) && !defined(DIM_NO_SHADOW) && !defined(DIM_NO_DIRECT_LIGHT)
flat out float vWaterSurfaceY;
#endif
#ifdef FULLSCREEN_TAA_REPROJECT
flat out vec2  vPrevJitterPx;
flat out float vInvExposure;
flat out float vExposureRatio;
flat out mat3  vCurrToPrevRot;
flat out vec3  vCurrToPrevTrans;
flat out vec3  vCurrToPrevHandTrans;
#ifdef TAAU
flat out float vStillScale;
#endif
#endif
#if defined(FULLSCREEN_GI_REBLUR) && defined(RSM_ACTIVE)
flat out vec2 vReblurRotCsSn;
#endif
flat out vec3 vSunDirection;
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
#ifdef FULLSCREEN_SURFACE_LIGHT
flat out vec3 vSkyAmbientSh0;
flat out vec3 vSkyAmbientShX;
flat out vec3 vSkyAmbientShY;
flat out vec3 vSkyAmbientShZ;
flat out vec3 vSunAmbientBounce;
#ifdef RSM_ACTIVE
flat out float vRsmSunFactor;
#endif
#endif
flat out vec3 vHorizon;
flat out float vSkyLutValid;

void main() {
    gl_Position = ftransform();
    vTexCoord = gl_MultiTexCoord0.xy;
#ifdef FULLSCREEN_HALF_RENDER_REGION
    // 半渲染分辨率 pass（如 deferred1 RSM+GTAO）将 quad 裁切至左下 ceil(regionSize * 0.5) 像素区
    vec2 halfScale = min(ceil(renderRegionSize() * 0.5) / vec2(viewWidth, viewHeight), vec2(1.0));
    gl_Position.xy = gl_Position.xy * halfScale + (halfScale - 1.0) * gl_Position.w;
    vTexCoord *= halfScale;
#elif defined(FULLSCREEN_RENDER_REGION) && (defined(TAAU) || defined(SR_UPSCALE))
    // TAAU / SR 启用且声明 FULLSCREEN_RENDER_REGION 时，将 quad 缩至左下渲染子区域
    vec2 regionScale = renderRegionScale();
    gl_Position.xy = gl_Position.xy * regionScale + (regionScale - 1.0) * gl_Position.w;
    vTexCoord *= regionScale;
#endif
    vJitter = taaJitterUV();

#if defined(FULLSCREEN_TAA_REPROJECT) || defined(FULLSCREEN_FOG) || defined(FULLSCREEN_GI_REBLUR) || defined(FULLSCREEN_GI_TRACE)
    vProjInvXY = 1.0 / vec2(gbufferProjection[0].x, gbufferProjection[1].y);
    vInvViewSize = 1.0 / vec2(viewWidth, viewHeight);
#endif
#if defined(FULLSCREEN_GI_REBLUR) && defined(RSM_ACTIVE)
    float reblurAngle = fract(float(frameCounter & 255) * GOLDEN_RATIO + 0.38196601) * TAU;
    vReblurRotCsSn = vec2(cos(reblurAngle), sin(reblurAngle));
#endif
#ifdef FULLSCREEN_TAA_REPROJECT
    vPrevJitterPx = taaPrevJitterSample();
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
    // 云层海拔处主光源透射率（与云天空盒烘焙同源）、云形状场矩形与预烘焙纯大气天光（防自反馈）
    vCloudTransmittance = cloudDirectTransmittance(vLightDirection, vSunDirection);
    vec2 invCloudBuf = 1.0 / vec2(textureSize(colortex1, 0));
    vCloudFieldUvRect = cloudFieldRect() * invCloudBuf.xyxy;
    float cloudLutValid;
    vCloudSkyAmbient = skyAmbientPureCached(cloudLutValid);
#endif
#if defined(FULLSCREEN_WATER_CELESTIAL) && !defined(DIM_NO_ATMOSPHERE)
    // 水面镜中日/月盘与日晕用纯物理透射率（与主天空解耦于地表晨光校色）
    vSunDiskTrans = celestialSunTransmittance(r, vSunDirection);
    vMoonDiskTrans = celestialMoonTransmittance(r, vMoonDirection);
#endif
    vHorizon = observerHorizonGeometry();

    // 天空 LUT 有效性探针与世界坐标 L1 球谐天光环境色
    float skyLutValid;
#ifdef FULLSCREEN_SURFACE_LIGHT
    vec3 sh0;
    vec3 shX;
    vec3 shY;
    vec3 shZ;
    skyAmbientSH(sh0, shX, shY, shZ, skyLutValid);
    vSkyLutValid = skyLutValid;
    // vSkyAmbient 始终保持纯天空盒朝上天光，不被地表 sunBounce 污染
    vSkyAmbient = max(sh0 + shY, vec3(0.0));
#ifndef DIM_NO_DIRECT_LIGHT
    // 晴晨竖直面侧向补光平滑抬升 L0 并按同比例收敛水平 L1 方向差，同时扣减 L0 增量保朝天面稳定
    float sideDawn = clearDawnWeight();
    if (sideDawn > 0.0) {
        vec3 sh0Orig = sh0;
        sh0 = dawnSideLight(sh0, vSkyAmbient, sideDawn);
        float dawnHorizKeep = 1.0 - sideDawn * 0.59;
        shX *= dawnHorizKeep;
        shZ *= dawnHorizKeep;
        shY = max(shY - max(sh0 - sh0Orig, vec3(0.0)), min(shY, vec3(0.0)));
    }
#endif
    vSkyAmbientSh0 = sh0;
    vSkyAmbientShX = shX;
    vSkyAmbientShY = shY;
    vSkyAmbientShZ = shZ;
#if defined(FULLSCREEN_DIRECT_TRANSMITTANCE) && !defined(DIM_NO_DIRECT_LIGHT)
    vSunAmbientBounce = surfaceSunAmbientBounce(vLightDirection, vDirectIrradiance * vDirectTransmittance);
#else
    vSunAmbientBounce = vec3(0.0);
#endif
#ifdef RSM_ACTIVE
    vRsmSunFactor = smoothstep(0.0, 0.22, vSunDirection.y) * (1.0 - 0.75 * rainStrength);
#endif
#else
    vSkyAmbient = skyAmbientColor(skyLutValid);
    vSkyLutValid = skyLutValid;
#endif
}

#endif

#endif
