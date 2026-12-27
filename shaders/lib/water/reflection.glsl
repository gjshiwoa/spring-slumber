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
const float WATER_SUN_DISK_INNER  = 1.0 - cos(SUN_DISK_RADIUS);
#ifdef MOON_DISK
const float WATER_MOON_DISK_OUTER = 1.0 - cos(MOON_DISK_RADIUS + MOON_DISK_SOFTEN);
const float WATER_MOON_DISK_INNER = 1.0 - cos(MOON_DISK_RADIUS);
#endif
#endif

// SSR 命中段雾化：水下走解耦吸收与方向水雾，水上按命中点高度分水雾吸收或沿折线全长施轻量大气/边界雾。
// 复用 surfaceDist 与 waterSampleSkyLutReuse，避免内联完整 getSkyColorWorld / boundaryFogColor 推高寄存器水位。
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
#ifdef FOG_UNIFIED_COLOR
#ifdef AERIAL_PERSPECTIVE
            float aerialFade = smoothstep(far * NETHER_AERIAL_FOG_START, far * NETHER_AERIAL_FOG_END, pathDist);
            if (aerialFade > 0.0) {
                float transmit = exp(-pathDist * NETHER_AERIAL_DENSITY);
                color = mix(color, color * transmit + NETHER_FOG_COLOR * (1.0 - transmit), aerialFade);
            }
#endif
#ifdef BOUNDARY_FOG
            float boundaryDist = max(far, 1.0);
#ifdef VOXY
            boundaryDist = max(boundaryDist, float(vxRenderDistance) * 16.0);
#endif
            float distFade = smoothstep(boundaryDist * BOUNDARY_FOG_START, boundaryDist * BOUNDARY_FOG_END, pathDist);
            if (distFade > 0.0) color = mix(color, NETHER_FOG_COLOR, distFade * distFade);
#endif
#elif !defined(DIM_NO_ATMOSPHERE)
            float aerialFade = 0.0;
#ifdef AERIAL_PERSPECTIVE
            if (lutValid) aerialFade = smoothstep(far * AERIAL_FOG_START, far * AERIAL_FOG_END, pathDist);
#endif
            float boundaryDistFade = 0.0;
#ifdef BOUNDARY_FOG
            float boundaryDist = max(far, 1.0);
#ifdef VOXY
            boundaryDist = max(boundaryDist, float(vxRenderDistance) * 16.0);
#endif
            boundaryDistFade = smoothstep(boundaryDist * BOUNDARY_FOG_START, boundaryDist * BOUNDARY_FOG_END, pathDist);
#endif
            if (aerialFade > 0.0 || boundaryDistFade > 0.0) {
                vec3 dirWorld = segDist > 1e-4 ? viewToWorldDirection(segView) / segDist : vec3(0.0, 1.0, 0.0);
#ifdef AERIAL_PERSPECTIVE
                if (aerialFade > 0.0) {
                    float tEff = pathDist * AERIAL_DIST_SCALE * (1.0 + AERIAL_RAIN_BOOST * rainStrength);
                    vec4 aerial = sampleAerialLut(dirWorld, tEff, sunDirWorld, moonDirWorld, horizon);
                    color = mix(color, color * aerial.a + aerial.rgb, aerialFade);
                }
#endif
#ifdef BOUNDARY_FOG
                if (boundaryDistFade > 0.0) {
                    float zenithFactor = 1.0 - smoothstep(0.0, BOUNDARY_FOG_ZENITH, dirWorld.y);
                    float fogFactor = boundaryDistFade * zenithFactor;
                    fogFactor *= fogFactor;
                    if (fogFactor > 0.0) {
                        vec2 invAux4 = 1.0 / vec2(textureSize(gaux4, 0));
                        vec2 lutOrigin = vec2(float(SKYVIEW_LUT_ORIGIN_X), 0.0) * invAux4;
                        vec2 lutHalfSize = vec2(float(SKYVIEW_LUT_W), float(SKYVIEW_LUT_H)) * invAux4;
                        vec4 moonRect = vec4(lutOrigin, lutHalfSize);
                        vec4 sunRect  = vec4(lutOrigin + vec2(0.0, lutHalfSize.y), lutHalfSize);
                        bool hasSun  = sunDirWorld.y  > SKY_LIGHT_MIN_HEIGHT;
                        bool hasMoon = moonDirWorld.y > SKY_LIGHT_MIN_HEIGHT;
                        vec3 fogDir = vec3(dirWorld.x, fogElevation(dirWorld.y, horizon), dirWorld.z);
                        float sunAzim  = (lutValid && hasSun)  ? boundaryFogSunAzimuthParam(fogDir, sunDirWorld) : 0.0;
                        float moonAzim = (lutValid && hasMoon) ? skyViewLutAzimuthParam(fogDir, moonDirWorld)    : 0.0;
                        float fogZenith = skyViewLutZenithParam(fogDir, horizon);
                        vec3 fogColor = waterSampleSkyLutReuse(sunRect, moonRect, hasSun, hasMoon,
                                                               sunAzim, moonAzim, fogZenith, fogDir, sunDirWorld, lutValid);
                        color = mix(color, fogColor, fogFactor);
                    }
                }
#endif
            }
#endif // FOG_UNIFIED_COLOR / !DIM_NO_ATMOSPHERE
        }
    }
#endif
}

#ifndef DIM_NO_ATMOSPHERE
// 镜中轻量化日/月盘与窄前向日晕：复用帧级 directTransmittance 与地平线切线裁切，
// 同步主天空的晨昏日盘压暗、琥珀日晕调色与分项云遮挡（diskVis / haloVis / moonVis），
// 避免在片元端展开 Chapman erfcx / opticalDepthToSpace 造成寄存器暴涨。
vec3 waterReflectedCelestialDisk(vec3 reflDirW, vec3 sunDirWorld, vec3 moonDirWorld,
                                 vec3 horizon, vec3 directTransmittance,
                                 float sunVisibility, float celestialDiskScale,
                                 float diskVis, float haloVis, float moonVis) {
    float scale = sunVisibility * celestialDiskScale;
    if (scale <= 0.0) return vec3(0.0);

    vec3 result = vec3(0.0);
    if (sunDirWorld.y > SKY_LIGHT_MIN_HEIGHT) {
        float diskRain = celestialRainFactor(SUN_DISK_RAIN_FADE);
        float haloRain = celestialRainFactor(SUN_HALO_RAIN_FADE);
        float diskRain2 = diskRain * diskRain;
        float diskRainVis = diskRain2 * diskRain2;
        float haloRainVis = haloRain * haloRain;
        float d = 1.0 - dot(reflDirW, sunDirWorld);
        if ((diskRainVis > 0.0 || haloRainVis > 0.0) && d <= WATER_SUN_HALO_OUTER) {
            float dawn = clearDawnWeight();
            float dawnMask = dawnWeight();
            if (haloRainVis > 0.0) {
                float edgeFade = 1.0 - smoothstep(WATER_SUN_HALO_INNER, WATER_SUN_HALO_OUTER, d);
                float horFade = smoothstep(-0.035, 0.015, reflDirW.y);
                float haloShape = exp(-d * 140.0) * edgeFade * horFade * haloRainVis;
                vec3 halo = SOLAR_IRRADIANCE * directTransmittance * (0.25 * SKY_BRIGHTNESS * haloShape);
                if (dawnMask > 0.0) {
                    float haloEnergy = dot(halo, vec3(0.2126, 0.7152, 0.0722));
                    float lift = smoothstep(-0.005, 0.045, reflDirW.y);
                    vec3 dawnHaloTint = mix(vec3(1.0), SKY_DAWN_AMBER, dawn);
                    halo = mix(halo, dawnHaloTint * haloEnergy * (0.04 + 0.18 * lift), dawnMask);
                }
                result += halo * haloVis;
            }

            if (diskRainVis > 0.0 && d <= WATER_SUN_DISK_OUTER && reflDirW.y >= -horizon.x) {
                float disk = 1.0 - smoothstep(WATER_SUN_DISK_INNER, WATER_SUN_DISK_OUTER,
                                              d * (1.0 + 1.45 * dawnMask));
                float elevRamp = smoothstep(0.0, 0.32, max(reflDirW.y, 0.0));
                float horizonDim = (0.025 + 0.975 * (elevRamp * elevRamp)) * (1.0 - 0.965 * dawnMask);
                result += SOLAR_IRRADIANCE * directTransmittance
                        * (SUN_DISK_BRIGHTNESS * horizonDim * disk * diskVis * diskRainVis);
            }
        }
    }
#ifdef MOON_DISK
    if (moonDirWorld.y > SKY_LIGHT_MIN_HEIGHT) {
        float moonRain = celestialRainFactor(MOON_DISK_RAIN_FADE);
        float moonRain2 = moonRain * moonRain;
        float moonRainVis = moonRain2 * moonRain2;
        float dm = 1.0 - dot(reflDirW, moonDirWorld);
        if (moonRainVis > 0.0 && dm <= WATER_MOON_DISK_OUTER && reflDirW.y >= -horizon.x) {
            float disk = 1.0 - smoothstep(WATER_MOON_DISK_INNER, WATER_MOON_DISK_OUTER, dm);
            result += MOON_IRRADIANCE * directTransmittance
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
                                vec3 horizon, bool skyLutValid, vec3 directTransmittance,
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

    // 仅查询一次 gaux4 尺寸并复用主天空与边界雾的日/月方位参数
    vec2 invAux4 = 1.0 / vec2(textureSize(gaux4, 0));
    vec2 lutOrigin = vec2(float(SKYVIEW_LUT_ORIGIN_X), 0.0) * invAux4;
    vec2 lutHalfSize = vec2(float(SKYVIEW_LUT_W), float(SKYVIEW_LUT_H)) * invAux4;
    vec4 moonRect = vec4(lutOrigin, lutHalfSize);
    vec4 sunRect  = vec4(lutOrigin + vec2(0.0, lutHalfSize.y), lutHalfSize);

    bool hasSun  = sunDirWorld.y  > SKY_LIGHT_MIN_HEIGHT;
    bool hasMoon = moonDirWorld.y > SKY_LIGHT_MIN_HEIGHT;
    float sunAzim  = (skyLutValid && hasSun)  ? skyViewLutAzimuthParam(reflDirW, sunDirWorld)  : 0.0;
    float moonAzim = (skyLutValid && hasMoon) ? skyViewLutAzimuthParam(reflDirW, moonDirWorld) : 0.0;

    float airglowScale = 0.0;
    if (sunDirWorld.y < SKY_AIRGLOW_SUN_MAX) {
        float nightFade = 1.0 - smoothstep(SKY_AIRGLOW_SUN_MIN, SKY_AIRGLOW_SUN_MAX, sunDirWorld.y);
        airglowScale = nightFade * (1.0 - SKY_AIRGLOW_RAIN_FADE * rainStrength);
    }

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

    vec3 sky = waterSampleSkyLutReuse(sunRect, moonRect, hasSun, hasMoon,
                                      sunAzim, moonAzim, zenithParam, skyDir, sunDirWorld, skyLutValid);
    if (airglowScale > 0.0) {
        float elev = clamp(reflDirW.y, 0.0, 1.0);
        sky += mix(SKY_AIRGLOW_HORIZON, SKY_AIRGLOW_ZENITH, sqrt(elev) * (1.0 - fogFactor)) * airglowScale;
    }

    float cloudAlpha = 0.0;
#ifdef CLOUDS_2D
    if (skyLutValid && fogFactor < 0.999) {
        vec2 oct = encodeOctahedral(reflDirW);
        vec2 cloudUv = vec2(lutParamToTexelCenter(oct.x, float(SKYBOX_LUT_SIZE)),
                            lutParamToTexelCenter(oct.y, float(SKYBOX_LUT_SIZE)))
                     * (float(SKYBOX_LUT_SIZE) * invAux4);
        vec4 cloud = textureLod(gaux4, cloudUv, 0.0);
        cloudAlpha = cloud.a;
        sky = mix(sky, cloud.rgb, cloudAlpha * (1.0 - fogFactor));
    }
#endif

    // 与主天空同步分项云遮挡：日盘随厚云快衰、散射日晕可穿透薄云，并回传月盘/波光通用遮挡门控。
    float trans = 1.0 - cloudAlpha;
    float haloVis = trans * trans;
    float trans4 = haloVis * haloVis;
    float trans8 = trans4 * trans4;
    float daylight = smoothstep(0.10, 0.32, sunDirWorld.y) * (1.0 - rainStrength);
    float diskVis = trans8 * mix(trans8, haloVis, daylight);
    haloVis = mix(haloVis, trans, 0.65 * daylight);
    celestialVis = 1.0 - smoothstep(0.08, 0.50, cloudAlpha);
    celestialVis *= celestialVis;
    celestialVis *= celestialVis;
    vec3 celestial = waterReflectedCelestialDisk(reflDirW, sunDirWorld, moonDirWorld, horizon,
                                                 directTransmittance, sunVisibility, celestialDiskScale,
                                                 diskVis, haloVis, celestialVis);
    return sky + celestial;
#endif // DIM_NO_ATMOSPHERE
}

// 反射天空回退兼容包装（供 deferred_ssr 等无需云透过率输出的调用方使用）。
vec3 waterSkyReflection(vec3 reflDirW, vec3 sunDirWorld, vec3 moonDirWorld,
                        vec3 horizon, bool skyLutValid, float sunVisibility) {
    float dummyVis;
    return waterSkyReflectionDetailed(reflDirW, sunDirWorld, moonDirWorld,
                                      horizon, skyLutValid, vec3(1.0), sunVisibility, 1.0, dummyVis);
}

#endif

#endif
