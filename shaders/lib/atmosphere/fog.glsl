// 边界雾（BOUNDARY_FOG 门控）：主世界按距离与天顶角双因子向天空 LUT 融接，下界统一雾档按纯距离向常量色融接
// 依赖：constants.glsl、uniforms.glsl；LUT 档另需 utils/space.glsl、atmosphere.glsl、sky.glsl
#ifndef LIB_ATMOSPHERE_FOG_GLSL
#define LIB_ATMOSPHERE_FOG_GLSL

#ifdef BOUNDARY_FOG

#ifndef FOG_UNIFIED_COLOR
// 几何远端仍需在地平线上完全融入天空。
float boundaryFogZenithFactor(float viewY) {
    float top = mix(BOUNDARY_FOG_ZENITH, SKY_DAWN_FOG_ZENITH, clearDawnWeight());
    return 1.0 - smoothstep(0.0, top, viewY);
}

// 晴晨按实际视线读回天空雾色。
vec3 boundaryFogColor(vec3 dirWorld, vec3 sunDirWorld, vec3 moonDirWorld, vec3 horizon, bool lutValid) {
    dirWorld.y = fogElevation(dirWorld.y, horizon);
    return getSkyColorWorld(dirWorld, sunDirWorld, moonDirWorld, horizon, lutValid);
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
