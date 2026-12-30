// 水面反射工具：Fresnel 权重、SSR 命中段雾化与天空盒回退（仅片段阶段）。
// 依赖：water/fog.glsl、atmosphere/sky.glsl、atmosphere/aerial.glsl、
// constants.glsl、uniforms.glsl、utils/space.glsl。
#ifndef LIB_WATER_REFLECTION_GLSL
#define LIB_WATER_REFLECTION_GLSL

#ifdef STAGE_FRAGMENT

// 水面 Schlick Fresnel；水下按物理折射率计算 Snell 窗口并在临界角附近平滑过渡至全内反射 1.0。
float waterFresnel(vec3 viewDirW, vec3 normalW, bool underwater) {
    float cosView = dot(-viewDirW, normalW);
    if (!underwater) {
        float omc = 1.0 - clamp(cosView, 0.0, 1.0);
        float omc2 = omc * omc;
        return WATER_F0 + (1.0 - WATER_F0) * (omc2 * omc2 * omc);
    }
    float cosI = clamp(-cosView, 0.0, 1.0);
    float sinT2 = WATER_REFRAT_IOR * WATER_REFRAT_IOR * (1.0 - cosI * cosI);
    float tirRim = smoothstep(WATER_UW_TIR_EDGE_LOW, WATER_UW_TIR_EDGE_HIGH, sinT2);
    float cosT = sqrt(max(1.0 - sinT2, 0.0));
    float omc = 1.0 - cosT;
    float omc2 = omc * omc;
    float baseFresnel = WATER_F0 + (1.0 - WATER_F0) * (omc2 * omc2 * omc);
    return mix(baseFresnel, 1.0, tirRim);
}

#ifndef DIM_NO_ATMOSPHERE
// 复用已求方位参数与 LUT 矩形采样日/月双半区天空色（免重复 textureSize 与方位角求值）。
vec3 waterSampleSkyLutReuse(vec4 sunRect, vec4 moonRect, bool hasSun, bool hasMoon,
                            float sunAzim, float moonAzim, float zenithParam,
                            vec3 dirWorld, vec3 sunDirWorld, bool skyLutValid) {
    if (!skyLutValid) return fallbackSkyColor(dirWorld, sunDirWorld);
    vec3 color = vec3(0.0);
    if (hasSun)  color += sampleSkyViewLutHalf(sunRect,  vec2(sunAzim,  zenithParam));
    if (hasMoon) color += sampleSkyViewLutHalf(moonRect, vec2(moonAzim, zenithParam));
    return color;
}

// 预计算角距阈值常量，避免片元内对宏表达式重复求 cos。
const float WATER_SUN_HALO_OUTER  = 1.0 - cos(SUN_HALO_MAX_ANGLE);
const float WATER_SUN_HALO_INNER  = 1.0 - cos(SUN_HALO_FADE_ANGLE);
const float WATER_SUN_DISK_OUTER  = 1.0 - cos(SUN_DISK_RADIUS + SUN_DISK_SOFTEN);
// 波面倒影保留明亮核心，向内拓宽日盘边缘过渡。
const float WATER_SUN_DISK_INNER  = 1.0 - cos(SUN_DISK_RADIUS * 0.78);
#ifdef MOON_DISK
const float WATER_MOON_DISK_OUTER = 1.0 - cos(MOON_DISK_RADIUS + MOON_DISK_SOFTEN);
const float WATER_MOON_DISK_INNER = 1.0 - cos(MOON_DISK_RADIUS);
#endif
#endif

// SSR 命中段雾化：水下走解耦吸收与方向水雾，水上按命中点高度分水雾吸收或沿折线全长复用大气/边界雾统一实现。
void waterReflectionHitFog(inout vec3 color, vec3 surfaceViewPos, float surfaceDist, float surfaceWorldY,
                           vec3 hitViewPos, vec2 lm,
                           vec3 sunDirWorld, vec3 moonDirWorld, vec3 lightDirWorld, vec3 horizon, bool lutValid,
                           vec3 directIrradiance, vec3 skyAmbient) {
#if defined(BOUNDARY_FOG) || defined(WATER_FOG) || defined(AERIAL_PERSPECTIVE)
    vec3 segView = hitViewPos - surfaceViewPos;
    float segDist = length(segView);
    if (isEyeInWater == 1) {
#ifdef WATER_FOG
        vec3 segDirW = segDist > 1e-4 ? viewToWorldDirection(segView) / segDist : vec3(0.0, -1.0, 0.0);
        vec3 fogLit = waterUnderwaterFogColor(segDirW, lightDirWorld, directIrradiance, skyAmbient);
        color *= exp(-waterUwAbsorption() * segDist);
        color = mix(color, fogLit, 1.0 - exp(-segDist / WATER_UW_VISIBILITY));
#endif
    } else {
        // 命中点低于水面（含 0.2 格波高容差）按水雾吸收，否则按折线全长施大气与边界雾。
        float hitWorldY = viewToRelativeWorld(hitViewPos).y + cameraPosition.y;
        if (hitWorldY < surfaceWorldY - 0.2) {
#ifdef WATER_FOG
            vec3 reflFogBase = waterRainDesatColor(WATER_FOG_COLOR);
            vec3 fogLit = waterFogLitColor(reflFogBase, directIrradiance, skyAmbient, WATER_FOG_SUN_SCALE, WATER_FOG_SKY_SCALE,
                                           WATER_FOG_BRIGHTNESS)
                        * clamp(lm.y, 0.0, 1.0);
            color *= exp(-(vec3(1.0) - reflFogBase) * segDist * WATER_FOG_TRANSMIT);
            color = mix(color, fogLit, 1.0 - exp(-segDist / WATER_MIST_VISIBILITY));
#endif
        } else {
            float pathDist = surfaceDist + segDist;
            vec3 dirWorld = segDist > 1e-4 ? viewToWorldDirection(segView) / segDist : vec3(0.0, 1.0, 0.0);
#ifdef AERIAL_PERSPECTIVE
            applyAerialPerspectiveDist(color, dirWorld, pathDist, sunDirWorld, moonDirWorld, horizon, lutValid);
#endif
#ifdef BOUNDARY_FOG
            float boundaryDist = boundaryFogDistance();
            float distFade = smoothstep(boundaryDist * BOUNDARY_FOG_START, boundaryDist * BOUNDARY_FOG_END, pathDist);
            if (distFade > 0.0) {
#ifdef FOG_UNIFIED_COLOR
                color = mix(color, NETHER_FOG_COLOR, distFade * distFade);
#elif !defined(DIM_NO_ATMOSPHERE)
                float zenithFactor = 1.0 - smoothstep(0.0, BOUNDARY_FOG_ZENITH, dirWorld.y);
                float fogFactor = distFade * zenithFactor;
                fogFactor *= fogFactor;
                if (fogFactor > 0.0) {
                    // 轻量地平线 LUT 采样：复用 waterSampleSkyLutReuse，免引入第二份 dawnFan log2/sqrt 与完整天色回退链
                    vec3 fogColor;
                    if (lutValid) {
                        vec2 invAux4 = 1.0 / vec2(viewWidth, viewHeight);
                        vec2 lutOrigin = vec2(float(SKYVIEW_LUT_ORIGIN_X), 0.0) * invAux4;
                        vec2 lutHalfSize = vec2(float(SKYVIEW_LUT_W), float(SKYVIEW_LUT_H)) * invAux4;
                        vec4 moonRect = vec4(lutOrigin, lutHalfSize);
                        vec4 sunRect  = vec4(lutOrigin + vec2(0.0, lutHalfSize.y), lutHalfSize);
                        bool hasSun  = sunDirWorld.y  > SKY_LIGHT_MIN_HEIGHT;
                        bool hasMoon = moonDirWorld.y > SKY_LIGHT_MIN_HEIGHT;
                        float fogY = fogElevation(dirWorld.y, horizon);
                        float fogZenith = fogY == -horizon.x ? 0.5 : skyViewLutZenithParam(vec3(0.0, fogY, 0.0), horizon);
                        float sunAzim  = hasSun  ? skyViewLutAzimuthParam(dirWorld, sunDirWorld)  : 0.0;
                        float moonAzim = hasMoon ? skyViewLutAzimuthParam(dirWorld, moonDirWorld) : 0.0;
                        fogColor = waterSampleSkyLutReuse(sunRect, moonRect, hasSun, hasMoon,
                                                          sunAzim, moonAzim, fogZenith,
                                                          vec3(dirWorld.x, fogY, dirWorld.z), sunDirWorld, true)
                                 + skyAirglow(fogY, sunDirWorld.y);
                    } else {
                        fogColor = skyAmbient / PI;
                    }
                    color = mix(color, fogColor, fogFactor);
                }
#endif
            }
#endif
        }
    }
#endif
}

#ifndef DIM_NO_ATMOSPHERE
// 镜中轻量化日/月盘与窄前向日晕：消费顶点预计算的纯物理日/月透射率与 Mie 空气质量，
// 与 sky.glsl 的 getSunDiskWorld / getMoonDiskWorld 共用相函数、晨昏压暗、琥珀日晕调色与分项云遮挡，
// 避免在片元端展开 Chapman erfcx 造成寄存器暴涨，且在晨昏日月重叠时各自独立不串色。
vec3 waterReflectedCelestialDisk(vec3 reflDirW, vec3 sunDirWorld, vec3 moonDirWorld,
                                 vec3 horizon, vec4 sunDiskTrans, vec3 moonDiskTrans,
                                 float sunVisibility, float celestialDiskScale,
                                 float diskVis, float haloVis, float moonVis) {
    float scale = sunVisibility * celestialDiskScale;
    if (scale <= 0.0) return vec3(0.0);

    vec3 result = vec3(0.0);
    if (sunDirWorld.y > SKY_LIGHT_MIN_HEIGHT) {
        float diskRainVis = celestialDiskRainVis(SUN_DISK_RAIN_FADE);
        float haloRainVis = celestialHaloRainVis(SUN_HALO_RAIN_FADE);
        float mu = dot(reflDirW, sunDirWorld);
        float d = 1.0 - mu;
        if ((diskRainVis > 0.0 || haloRainVis > 0.0) && d <= WATER_SUN_HALO_OUTER) {
            float dawn = clearDawnWeight();
            float dawnMask = dawnWeight();
            float deltaPhase = max(henyeyGreensteinPhaseG(mu, MIE_PHASE_G1_HALO)
                                 - henyeyGreensteinPhase(mu), 0.0) * (1.0 - MIE_PHASE_W);
            if (haloRainVis > 0.0 && deltaPhase > 0.0) {
                float edgeFade = 1.0 - smoothstep(WATER_SUN_HALO_INNER, WATER_SUN_HALO_OUTER, d);
                float horFade = smoothstep(-0.035, 0.015, reflDirW.y);
                vec3 haloTrans = pow(max(sunDiskTrans.rgb, vec3(1e-6)),
                                     vec3(1.0 / DIRECT_TRANSMITTANCE_TAU_SCALE));
                vec3 halo = SOLAR_IRRADIANCE * haloTrans
                          * (sunDiskTrans.a * deltaPhase * SKY_BRIGHTNESS * edgeFade * horFade * haloRainVis);
                halo = applyDawnSunHaloGrade(halo, reflDirW.y, dawn, dawnMask);
                result += halo * haloVis;
            }

            if (diskRainVis > 0.0 && d <= WATER_SUN_DISK_OUTER && reflDirW.y >= -horizon.x) {
                float disk = 1.0 - smoothstep(WATER_SUN_DISK_INNER, WATER_SUN_DISK_OUTER,
                                              d * (1.0 + 1.45 * dawnMask));
                float horizonDim = sunDiskHorizonDim(reflDirW.y, dawnMask);
                result += SOLAR_IRRADIANCE * sunDiskTrans.rgb
                        * (SUN_DISK_BRIGHTNESS * horizonDim * disk * diskVis * diskRainVis);
            }
        }
    }
#ifdef MOON_DISK
    if (moonDirWorld.y > SKY_LIGHT_MIN_HEIGHT) {
        float moonRainVis = celestialDiskRainVis(MOON_DISK_RAIN_FADE);
        float dm = 1.0 - dot(reflDirW, moonDirWorld);
        if (moonRainVis > 0.0 && dm <= WATER_MOON_DISK_OUTER && reflDirW.y >= -horizon.x) {
            float disk = 1.0 - smoothstep(WATER_MOON_DISK_INNER, WATER_MOON_DISK_OUTER, dm);
            result += MOON_IRRADIANCE * moonDiskTrans
                    * (MOON_DISK_BRIGHTNESS * disk * moonVis * moonRainVis);
        }
    }
#endif
    return result * scale;
}
#endif

// 反射天空回退（完整版）：合成 LUT 天空、云层天空盒与边界雾，按云遮挡叠加轻量化日/月盘并输出云透过率。
// celestialDiskScale 用于随波谱解析度柔化远水硬圆盘，与微表面能量守恒波光无缝衔接。
vec3 waterSkyReflectionDetailed(vec3 reflDirW, vec3 sunDirWorld, vec3 moonDirWorld,
                                vec3 horizon, bool skyLutValid,
                                vec4 sunDiskTrans, vec3 moonDiskTrans,
                                float sunVisibility, float celestialDiskScale, out float celestialVis) {
    celestialVis = 1.0;
#ifdef DIM_NO_ATMOSPHERE
    return DIMENSION_SKY_COLOR;
#else
    float fogFactor = 0.0;
#if defined(BOUNDARY_FOG) && !defined(FOG_UNIFIED_COLOR)
    if (isEyeInWater == 0) {
        // 反射端收窄地平线雾天顶带宽，在保持远景地平线无缝融合的同时，保留波面不同倾角对应的天空亮度与色相梯度。
        float zenithFactor = skyBoundaryWeight(reflDirW.y, WATER_REFL_FOG_ZENITH);
        fogFactor = zenithFactor * zenithFactor;
    }
#endif

    // 直接使用全屏缓冲尺寸倒数（colortex7 恒为全屏），免去片元 TXQ textureSize 查询
    vec2 invAux4 = 1.0 / vec2(viewWidth, viewHeight);
    vec2 lutOrigin = vec2(float(SKYVIEW_LUT_ORIGIN_X), 0.0) * invAux4;
    vec2 lutHalfSize = vec2(float(SKYVIEW_LUT_W), float(SKYVIEW_LUT_H)) * invAux4;
    vec4 moonRect = vec4(lutOrigin, lutHalfSize);
    vec4 sunRect  = vec4(lutOrigin + vec2(0.0, lutHalfSize.y), lutHalfSize);

    bool hasSun  = sunDirWorld.y  > SKY_LIGHT_MIN_HEIGHT;
    bool hasMoon = moonDirWorld.y > SKY_LIGHT_MIN_HEIGHT;
    float sunAzim  = (skyLutValid && hasSun)  ? skyViewLutAzimuthParam(reflDirW, sunDirWorld)  : 0.0;
    float moonAzim = (skyLutValid && hasMoon) ? skyViewLutAzimuthParam(reflDirW, moonDirWorld) : 0.0;

    // 将主天空与地平线边界雾合并为单次 LUT 采样（按 fogFactor 将天顶参数平滑拉向地平线 0.5），
    // 云层同步按 (1 - fogFactor) 融出：掠视海面 gaux4 采样减半，静态 TEX 指令 7 -> 3。
    float rawZenith = (fogFactor >= 0.999 && reflDirW.y >= -horizon.x)
                    ? 0.5
                    : skyViewLutZenithParam(reflDirW, horizon);
    float fogY = fogElevation(reflDirW.y, horizon);
    float fogZenith = fogY == reflDirW.y ? rawZenith
                    : (fogY == -horizon.x ? 0.5 : skyViewLutZenithParam(vec3(0.0, fogY, 0.0), horizon));
    float zenithParam = mix(rawZenith, fogZenith, fogFactor);
    vec3 skyDir = vec3(reflDirW.x, mix(reflDirW.y, fogY, fogFactor), reflDirW.z);
    if (skyLutValid && hasSun && fogFactor > 0.0) {
        float fogSunAzim = boundaryFogSunAzimuthParam(vec3(reflDirW.x, fogY, reflDirW.z), sunDirWorld);
        sunAzim = mix(sunAzim, fogSunAzim, fogFactor);
    }

#ifdef CLOUDS_2D
    bool sampleCloud = skyLutValid && fogFactor < 0.999 && reflDirW.y > 0.0;
    vec2 cloudUv = vec2(0.0);
    if (sampleCloud) {
        vec2 oct = encodeHemiOctahedralY(reflDirW);
        cloudUv = vec2(lutParamToTexelCenter(oct.x, float(SKYBOX_LUT_SIZE)),
                       lutParamToTexelCenter(oct.y, float(SKYBOX_LUT_SIZE)))
                * (float(SKYBOX_LUT_SIZE) * invAux4);
    }
#endif

    // 紧邻并发发射天空 LUT 与云天空盒两路 gaux4 采样，利用下方 skyAirglow 隐藏双路延迟
    vec3 sky = waterSampleSkyLutReuse(sunRect, moonRect, hasSun, hasMoon,
                                      sunAzim, moonAzim, zenithParam, skyDir, sunDirWorld, skyLutValid);
    float cloudAlpha = 0.0;
#ifdef CLOUDS_2D
    vec4 cloud = sampleCloud ? textureLod(gaux4, cloudUv, 0.0) : vec4(0.0);
#endif
    sky += skyAirglow(skyDir.y, sunDirWorld.y);
#ifdef CLOUDS_2D
    if (sampleCloud) {
        cloudAlpha = cloud.a;
        sky = mix(sky, cloud.rgb, cloudAlpha * (1.0 - fogFactor));
    }
#endif

    // 与主天空共用分项云遮挡：日盘随厚云快衰、散射日晕可穿透薄云，并回传月盘/波光通用遮挡门控。
    float diskVis;
    float haloVis;
    skyCloudCelestialVisibility(cloudAlpha, sunDirWorld.y, diskVis, haloVis, celestialVis);
    vec3 celestial = waterReflectedCelestialDisk(reflDirW, sunDirWorld, moonDirWorld, horizon,
                                                 sunDiskTrans, moonDiskTrans, sunVisibility, celestialDiskScale,
                                                 diskVis, haloVis, celestialVis);
    return sky + celestial;
#endif // DIM_NO_ATMOSPHERE
}

// 反射天空回退兼容包装（供 deferred_ssr 等无需镜中日月盘与云透过率的调用方使用）。
vec3 waterSkyReflection(vec3 reflDirW, vec3 sunDirWorld, vec3 moonDirWorld,
                        vec3 horizon, bool skyLutValid, float sunVisibility) {
    float dummyVis;
    return waterSkyReflectionDetailed(reflDirW, sunDirWorld, moonDirWorld,
                                      horizon, skyLutValid, vec4(0.0), vec3(0.0),
                                      sunVisibility, 0.0, dummyVis);
}

#endif

#endif
