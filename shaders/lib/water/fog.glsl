// 水雾光照与水下整屏雾（仅片段阶段，WATER_FOG 门控）。
// 依赖：constants.glsl、uniforms.glsl、utils/color.glsl。
#ifndef LIB_WATER_FOG_GLSL
#define LIB_WATER_FOG_GLSL

#ifdef STAGE_FRAGMENT

#ifdef WATER_FOG

// 雾色光照：半去饱和太阳直射 + 天空环境 + 基础地板，按路径系数缩放。
vec3 waterFogLitColor(vec3 fogBase, vec3 directIrradiance, vec3 skyAmbient, float sunScale, float skyScale, float brightness) {
    vec3 sunTint = mix(vec3(rgbToLuma(directIrradiance)), directIrradiance, 0.5);
    return fogBase * (sunTint * sunScale
                    + skyAmbient * skyScale
                    + MIN_AMBIENT) * brightness;
}

// 水下环境光衰减：按眼位天光级幂次整形并保留暗雾下限，不混入方块光。
float waterUwEnvLight() {
    float envL = float(eyeBrightnessSmooth.y) * WATER_UW_ENV_LIGHT_SCALE;
    return WATER_UW_ENV_FLOOR + (1.0 - WATER_UW_ENV_FLOOR) * pow(envL, WATER_UW_ENV_POWER);
}

// 相机在水中的整屏吸收与距离雾（composite_fog 消费）。
void applyUnderwaterFog(inout vec3 color, vec3 viewPos, bool skyPixel,
                        vec3 directIrradiance, vec3 skyAmbient) {
#ifdef DIM_NO_DIRECT_LIGHT
    directIrradiance = vec3(0.0); // 无天光维度剔除直射项
#endif
    float dist = skyPixel ? 1e6 : length(viewPos); // 天空像素按满雾处理
    vec3 fogLit = waterFogLitColor(WATER_FOG_COLOR, directIrradiance, skyAmbient, WATER_UW_SUN_SCALE, WATER_UW_SKY_SCALE,
                                   WATER_UW_FOG_BRIGHTNESS)
                * waterUwEnvLight();
    color *= exp(-(vec3(1.0) - WATER_FOG_COLOR) * dist * WATER_UW_TRANSMIT);
    color = mix(color, fogLit, 1.0 - exp(-dist / WATER_UW_VISIBILITY));
}
#endif

#endif

#endif
