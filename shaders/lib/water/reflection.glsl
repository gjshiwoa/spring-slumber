// 水面反射工具：Fresnel 权重、SSR 命中段雾化与天空盒回退（仅片段阶段）。
// 依赖：water/fog.glsl、atmosphere/sky.glsl、atmosphere/aerial.glsl、atmosphere/fog.glsl、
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

// SSR 命中段雾化：水下走解耦吸收与方向水雾，水上按命中点高度分水雾吸收或沿折线全长施大气/边界雾。
void waterReflectionHitFog(inout vec3 color, vec3 surfaceViewPos, float surfaceWorldY,
                           vec3 hitViewPos, vec2 lm,
                           vec3 sunDirWorld, vec3 moonDirWorld, vec3 lightDirWorld, vec3 horizon, bool lutValid,
                           vec3 directIrradiance, vec3 skyAmbient) {
#if defined(BOUNDARY_FOG) || defined(WATER_FOG) || defined(AERIAL_PERSPECTIVE)
    vec3 segView = hitViewPos - surfaceViewPos;
    float segDist = length(segView);
    if (isEyeInWater == 1) {
#ifdef WATER_FOG
        vec3 segDirW = segDist > 1e-4 ? normalize(viewToWorldDirection(segView)) : vec3(0.0, -1.0, 0.0);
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
            // 沿反射段方向构造折线全长虚拟视位置，避免近段长漏雾。
            vec3 pathPosView = segView * ((length(surfaceViewPos) + segDist) / max(segDist, 1e-4));
#ifdef AERIAL_PERSPECTIVE
            applyAerialPerspective(color, pathPosView, sunDirWorld, moonDirWorld, horizon, lutValid);
#endif
#ifdef BOUNDARY_FOG
            applyBoundaryFog(color, pathPosView, false, sunDirWorld, moonDirWorld, horizon, lutValid);
#endif
        }
    }
#endif
}

#ifndef DIM_NO_ATMOSPHERE
// 镜中轻量化日/月盘与窄前向日晕：复用帧级 directTransmittance 与地平线切线裁切，
// 避免在片元端展开 Chapman erfcx / opticalDepthToSpace 造成寄存器暴涨。
vec3 waterReflectedCelestialDisk(vec3 reflDirW, vec3 sunDirWorld, vec3 moonDirWorld,
                                 vec3 horizon, vec3 directTransmittance,
                                 float sunVisibility, float celestialDiskScale) {
    float scale = sunVisibility * celestialDiskScale;
    if (scale <= 0.0) return vec3(0.0);

    vec3 result = vec3(0.0);
    if (sunDirWorld.y > SKY_LIGHT_MIN_HEIGHT) {
        float d = 1.0 - dot(reflDirW, sunDirWorld);
        float haloOuter = 1.0 - cos(SUN_HALO_MAX_ANGLE);
        if (d <= haloOuter) {
            float haloInner = 1.0 - cos(SUN_HALO_FADE_ANGLE);
            float edgeFade = 1.0 - smoothstep(haloInner, haloOuter, d);
            float horFade = smoothstep(-0.035, 0.015, reflDirW.y);
            float halo = exp(-d * 140.0) * edgeFade * horFade * (1.0 - SUN_HALO_RAIN_FADE * rainStrength);
            result += SOLAR_IRRADIANCE * directTransmittance * (0.25 * SKY_BRIGHTNESS * halo);

            float edgeOuter = 1.0 - cos(SUN_DISK_RADIUS + SUN_DISK_SOFTEN);
            if (d <= edgeOuter && reflDirW.y >= -horizon.x) {
                float edgeInner = 1.0 - cos(SUN_DISK_RADIUS);
                float disk = 1.0 - smoothstep(edgeInner, edgeOuter, d);
                float elevRamp = smoothstep(0.0, 0.32, max(reflDirW.y, 0.0));
                float horizonDim = 0.025 + 0.975 * (elevRamp * elevRamp);
                result += SOLAR_IRRADIANCE * directTransmittance
                        * (SUN_DISK_BRIGHTNESS * horizonDim * disk * (1.0 - SUN_DISK_RAIN_FADE * rainStrength));
            }
        }
    }
#ifdef MOON_DISK
    if (moonDirWorld.y > SKY_LIGHT_MIN_HEIGHT) {
        float dm = 1.0 - dot(reflDirW, moonDirWorld);
        float mOuter = 1.0 - cos(MOON_DISK_RADIUS + MOON_DISK_SOFTEN);
        if (dm <= mOuter && reflDirW.y >= -horizon.x) {
            float mInner = 1.0 - cos(MOON_DISK_RADIUS);
            float disk = 1.0 - smoothstep(mInner, mOuter, dm);
            result += MOON_IRRADIANCE * directTransmittance
                    * (MOON_DISK_BRIGHTNESS * disk * (1.0 - MOON_DISK_RAIN_FADE * rainStrength));
        }
    }
#endif
    return result * scale;
}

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
        float zenithFactor = boundaryFogZenithFactor(reflDirW.y);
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

    vec3 sky;
    float cloudAlpha = 0.0;
    if (fogFactor >= 0.999) {
        // 满边界雾（地平线及以下）：直接以钳制后天顶参数采一次 LUT，跳过主天空与云盒采样
        float fogZenith = reflDirW.y >= -horizon.x ? 0.5 : skyViewLutZenithParam(reflDirW, horizon);
        vec3 fogDir = vec3(reflDirW.x, min(reflDirW.y, -horizon.x), reflDirW.z);
        sky = waterSampleSkyLutReuse(sunRect, moonRect, hasSun, hasMoon,
                                     sunAzim, moonAzim, fogZenith, fogDir, sunDirWorld, skyLutValid);
        if (airglowScale > 0.0) sky += SKY_AIRGLOW_HORIZON * airglowScale;
    } else {
        float zenithParam = skyViewLutZenithParam(reflDirW, horizon);
        sky = waterSampleSkyLutReuse(sunRect, moonRect, hasSun, hasMoon,
                                     sunAzim, moonAzim, zenithParam, reflDirW, sunDirWorld, skyLutValid);
        if (airglowScale > 0.0) {
            float elev = clamp(reflDirW.y, 0.0, 1.0);
            sky += mix(SKY_AIRGLOW_HORIZON, SKY_AIRGLOW_ZENITH, sqrt(elev)) * airglowScale;
        }
#ifdef CLOUDS_2D
        if (skyLutValid) {
            vec2 oct = encodeOctahedral(reflDirW);
            vec2 cloudUv = vec2(lutParamToTexelCenter(oct.x, float(SKYBOX_LUT_SIZE)),
                                lutParamToTexelCenter(oct.y, float(SKYBOX_LUT_SIZE)))
                         * (float(SKYBOX_LUT_SIZE) * invAux4);
            vec4 cloud = textureLod(gaux4, cloudUv, 0.0);
            cloudAlpha = cloud.a;
            sky = mix(sky, cloud.rgb, cloudAlpha);
        }
#endif
        if (fogFactor > 0.0) {
            // fogFactor < 0.999 时 reflDirW.y > 0 >= -horizon.x，地平线切线天顶参数恒为 0.5
            vec3 fogDir = vec3(reflDirW.x, -horizon.x, reflDirW.z);
            vec3 fogSky = waterSampleSkyLutReuse(sunRect, moonRect, hasSun, hasMoon,
                                                 sunAzim, moonAzim, 0.5, fogDir, sunDirWorld, skyLutValid);
            if (airglowScale > 0.0) fogSky += SKY_AIRGLOW_HORIZON * airglowScale;
            sky = mix(sky, fogSky, fogFactor);
        }
    }

    // 按真实云不透明度遮挡镜中日/月盘，并回传给水面微表面波光同步门控。
    celestialVis = 1.0 - smoothstep(0.08, 0.50, cloudAlpha);
    celestialVis *= celestialVis;
    celestialVis *= celestialVis;
    vec3 celestial = waterReflectedCelestialDisk(reflDirW, sunDirWorld, moonDirWorld, horizon,
                                                 directTransmittance, sunVisibility, celestialDiskScale);
    return sky + celestial * celestialVis;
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
