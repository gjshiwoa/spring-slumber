// 水面反射工具：Fresnel 权重、SSR 命中段雾化与天空盒回退（仅片段阶段）。
// 依赖：water/fog.glsl、atmosphere/sky.glsl、atmosphere/aerial.glsl、atmosphere/fog.glsl、
// constants.glsl、uniforms.glsl、utils/space.glsl。
#ifndef LIB_WATER_REFLECTION_GLSL
#define LIB_WATER_REFLECTION_GLSL

#ifdef STAGE_FRAGMENT

// 水面 Schlick Fresnel；水下按 Snell 折射角计算，超临界角返回全内反射 1.0。
float waterFresnel(vec3 viewDirW, vec3 normalW, bool underwater) {
    float cosView = dot(-viewDirW, normalW);
    if (!underwater)
        return WATER_F0 + (1.0 - WATER_F0) * pow(1.0 - clamp(cosView, 0.0, 1.0), 5.0);
    float cosI = clamp(-cosView, 0.0, 1.0);
    float sinT2 = WATER_REFRAT_IOR * WATER_REFRAT_IOR * (1.0 - cosI * cosI);
    if (sinT2 >= 1.0) return 1.0;
    return WATER_F0 + (1.0 - WATER_F0) * pow(1.0 - sqrt(1.0 - sinT2), 5.0);
}

// SSR 命中段雾化：水下走水下雾，水上按命中点高度分水雾吸收或沿折线全长施大气/边界雾。
void waterReflectionHitFog(inout vec3 color, vec3 surfaceViewPos, float surfaceWorldY,
                           vec3 hitViewPos, vec2 lm,
                           vec3 sunDirWorld, vec3 moonDirWorld, vec3 horizon, bool lutValid,
                           vec3 directIrradiance, vec3 skyAmbient) {
#if defined(BOUNDARY_FOG) || defined(WATER_FOG) || defined(AERIAL_PERSPECTIVE)
    vec3 segView = hitViewPos - surfaceViewPos;
    float segDist = length(segView);
    if (isEyeInWater == 1) {
#ifdef WATER_FOG
        vec3 fogLit = waterFogLitColor(WATER_FOG_COLOR, directIrradiance, skyAmbient, WATER_UW_SUN_SCALE, WATER_UW_SKY_SCALE,
                                       WATER_UW_FOG_BRIGHTNESS)
                    * waterUwEnvLight();
        color *= exp(-(vec3(1.0) - WATER_FOG_COLOR) * segDist * WATER_UW_TRANSMIT);
        color = mix(color, fogLit, 1.0 - exp(-segDist / WATER_UW_VISIBILITY));
#endif
    } else {
        // 命中点低于水面（含 0.2 格波高容差）按水雾吸收，否则按折线全长施大气与边界雾。
        float hitWorldY = viewToRelativeWorld(hitViewPos).y + cameraPosition.y;
        if (hitWorldY < surfaceWorldY - 0.2) {
#ifdef WATER_FOG
            vec3 fogLit = waterFogLitColor(WATER_FOG_COLOR, directIrradiance, skyAmbient, WATER_FOG_SUN_SCALE, WATER_FOG_SKY_SCALE,
                                           WATER_FOG_BRIGHTNESS)
                        * clamp(lm.y, 0.0, 1.0);
            color *= exp(-(vec3(1.0) - WATER_FOG_COLOR) * segDist * WATER_FOG_TRANSMIT);
            color = mix(color, fogLit, clamp(segDist / WATER_MIST_VISIBILITY, 0.0, 1.0));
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

// 反射天空回退：合成 LUT 天空、烘焙云层天空盒与边界雾，再按云遮挡叠加日/月盘。
vec3 waterSkyReflection(vec3 reflDirW, vec3 sunDirWorld, vec3 moonDirWorld,
                        vec3 horizon, bool skyLutValid, float sunVisibility) {
#ifdef DIM_NO_ATMOSPHERE
    return DIMENSION_SKY_COLOR;
#else
    vec3 sky = getSkyColorWorld(reflDirW, sunDirWorld, moonDirWorld, horizon, skyLutValid);
    vec3 celestial = getSunDiskWorld(reflDirW, sunDirWorld) * sunVisibility;
#ifdef MOON_DISK
    celestial += getMoonDiskWorld(reflDirW, moonDirWorld) * sunVisibility;
#endif
    float cloudAlpha = 0.0;
#ifdef CLOUDS_2D
    if (skyLutValid) {
        vec4 cloud = sampleCloudSkybox(reflDirW);
        cloudAlpha = cloud.a;
        sky = mix(sky, cloud.rgb, cloudAlpha);
    }
#endif
#ifdef BOUNDARY_FOG
    applySkyBoundaryFog(sky, reflDirW, sunDirWorld, moonDirWorld, horizon, skyLutValid);
#endif
    // 按真实云不透明度遮挡镜中日/月盘。
    float celestialVis = 1.0 - smoothstep(0.08, 0.50, cloudAlpha);
    celestialVis *= celestialVis;
    celestialVis *= celestialVis;
    return sky + celestial * celestialVis;
#endif // DIM_NO_ATMOSPHERE
}

#endif

#endif
