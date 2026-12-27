// 边界雾（BOUNDARY_FOG 门控）：主世界按距离与天顶角双因子向天空 LUT 融接，下界统一雾档按纯距离向常量色融接
// 依赖：constants.glsl、uniforms.glsl；LUT 档另需 utils/space.glsl、atmosphere.glsl、sky.glsl
#ifndef LIB_ATMOSPHERE_FOG_GLSL
#define LIB_ATMOSPHERE_FOG_GLSL

#ifdef BOUNDARY_FOG

#ifndef FOG_UNIFIED_COLOR
// 几何远端统一按 BOUNDARY_FOG_ZENITH 随仰角柔和淡出（日出不再截短至贴地窄带）
float boundaryFogZenithFactor(float viewY) {
    return 1.0 - smoothstep(0.0, BOUNDARY_FOG_ZENITH, viewY);
}

// 边界雾目标天色：晴晨沿实际仰角采样并绕过太阳附近 dawnFan 红斑区，避免雾带出现怪异红斑
vec3 boundaryFogColor(vec3 dirWorld, vec3 sunDirWorld, vec3 moonDirWorld, vec3 horizon, bool lutValid) {
    dirWorld.y = fogElevation(dirWorld.y, horizon);
    if (!lutValid)
        return getSkyColorWorld(dirWorld, sunDirWorld, moonDirWorld, horizon, false);

    float zenithParam = skyViewLutZenithParam(dirWorld, horizon);
    vec3 color = vec3(0.0);
    if (sunDirWorld.y > SKY_LIGHT_MIN_HEIGHT)
        color += sampleSkyViewLutHalf(skyViewLutSunRect(),
                                      vec2(boundaryFogSunAzimuthParam(dirWorld, sunDirWorld), zenithParam));
    if (moonDirWorld.y > SKY_LIGHT_MIN_HEIGHT)
        color += sampleSkyViewLutHalf(skyViewLutMoonRect(),
                                      vec2(skyViewLutAzimuthParam(dirWorld, moonDirWorld), zenithParam));

    if (sunDirWorld.y < SKY_AIRGLOW_SUN_MAX) {
        float nightFade = 1.0 - smoothstep(SKY_AIRGLOW_SUN_MIN, SKY_AIRGLOW_SUN_MAX, sunDirWorld.y);
        float elev = clamp(dirWorld.y, 0.0, 1.0);
        vec3 airglow = mix(SKY_AIRGLOW_HORIZON, SKY_AIRGLOW_ZENITH, sqrt(elev));
        color += airglow * (nightFade * (1.0 - SKY_AIRGLOW_RAIN_FADE * rainStrength));
    }
    return color;
}

// 天空与远景云的前置边界雾（在叠加日月盘与解析日晕前调用），返回雾权重供云遮挡与星盘联动
float applySkyBoundaryFog(inout vec3 color, vec3 dirWorld,
                          vec3 sunDirWorld, vec3 moonDirWorld, vec3 horizon, bool lutValid) {
    if (isEyeInWater != 0) return 0.0;
    float zenithFactor = skyBoundaryWeight(dirWorld.y, BOUNDARY_FOG_ZENITH);
    float fogFactor = zenithFactor * zenithFactor;
    if (fogFactor <= 0.0) return 0.0;

    color = mix(color, boundaryFogColor(dirWorld, sunDirWorld, moonDirWorld, horizon, lutValid), fogFactor);
    return fogFactor;
}
#endif

// 几何像素边界雾总入口；天空像素（已前置处理）与水下/熔岩中直接跳过
void applyBoundaryFog(inout vec3 color, vec3 viewPos, bool skyPixel,
                      vec3 sunDirWorld, vec3 moonDirWorld, vec3 horizon, bool lutValid) {
    if (skyPixel || isEyeInWater != 0) return;

    float boundaryDistance = max(far, 1.0);
#ifdef VOXY
    boundaryDistance = max(boundaryDistance, float(vxRenderDistance) * 16.0);
#endif
    float distanceFactor = smoothstep(boundaryDistance * BOUNDARY_FOG_START,
                                      boundaryDistance * BOUNDARY_FOG_END,
                                      length(viewPos));
    if (distanceFactor <= 0.0) return;

#ifdef FOG_UNIFIED_COLOR
    // 下界统一雾档：纯距离平方淡入，向常量雾色融接
    float fogFactor = distanceFactor * distanceFactor;
    color = mix(color, NETHER_FOG_COLOR, fogFactor);
#else
    vec3 dirWorld = normalize(viewToWorldDirection(viewPos));
    float zenithFactor = boundaryFogZenithFactor(dirWorld.y);
    float fogFactor = distanceFactor * zenithFactor;
    fogFactor *= fogFactor;
    if (fogFactor <= 0.0) return;

    color = mix(color, boundaryFogColor(dirWorld, sunDirWorld, moonDirWorld, horizon, lutValid), fogFactor);
#endif
}

#endif

#endif
