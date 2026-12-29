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
#endif

// 按已归一化世界方向与距离施加边界雾（与空气透视共用 distWorld / dirWorld）
void applyBoundaryFogDist(inout vec3 color, vec3 dirWorld, float distWorld,
                          vec3 sunDirWorld, vec3 moonDirWorld, vec3 horizon, bool lutValid) {
    if (isEyeInWater != 0) return;

    float boundaryDistance = max(far, 1.0);
#ifdef VOXY
    boundaryDistance = max(boundaryDistance, float(vxRenderDistance) * 16.0);
#elif defined(DISTANT_HORIZONS)
    boundaryDistance = max(boundaryDistance, float(dhRenderDistance));
#endif
    float distanceFactor = smoothstep(boundaryDistance * BOUNDARY_FOG_START,
                                      boundaryDistance * BOUNDARY_FOG_END,
                                      distWorld);
    if (distanceFactor <= 0.0) return;

#ifdef FOG_UNIFIED_COLOR
    // 下界统一雾档：纯距离平方淡入，向常量雾色融接
    float fogFactor = distanceFactor * distanceFactor;
    color = mix(color, NETHER_FOG_COLOR, fogFactor);
#else
    float zenithFactor = boundaryFogZenithFactor(dirWorld.y);
    float fogFactor = distanceFactor * zenithFactor;
    fogFactor *= fogFactor;
    if (fogFactor <= 0.0) return;

    color = mix(color, getBoundaryFogColorWorld(dirWorld, sunDirWorld, moonDirWorld, horizon, lutValid), fogFactor);
#endif
}

// 几何像素边界雾总入口；天空像素（已前置处理）与水下/熔岩中直接跳过
void applyBoundaryFog(inout vec3 color, vec3 viewPos, bool skyPixel,
                      vec3 sunDirWorld, vec3 moonDirWorld, vec3 horizon, bool lutValid) {
    if (skyPixel || isEyeInWater != 0) return;
    float distWorld = length(viewPos);
    vec3 dirWorld = distWorld > 1e-4 ? (viewToWorldDirection(viewPos) / distWorld) : vec3(0.0, 1.0, 0.0);
    applyBoundaryFogDist(color, dirWorld, distWorld, sunDirWorld, moonDirWorld, horizon, lutValid);
}

#endif

#endif
