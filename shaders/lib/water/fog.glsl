// 水雾光照、水下方向散射雾与轻量水下阳光光柱（仅片段阶段，WATER_FOG 门控）。
// 依赖：constants.glsl、uniforms.glsl、utils/color.glsl、utils/space.glsl、utils/noise.glsl。
#ifndef LIB_WATER_FOG_GLSL
#define LIB_WATER_FOG_GLSL

#ifdef STAGE_FRAGMENT

#ifdef WATER_FOG

// 雨天适度收敛水体基色饱和度，避免阴雨灰天中水面透射与水雾发蓝跳戏
vec3 waterRainDesatColor(vec3 baseColor) {
    if (rainStrength <= 0.0) return baseColor;
    return mix(baseColor, vec3(rgbToLuma(baseColor)), WATER_RAIN_DESAT * rainStrength);
}

// 水下比尔-朗伯吸收系数：雨天温和收敛三通道吸收差，避免阴雨天水下发蓝过重
vec3 waterUwAbsorption() {
    if (rainStrength <= 0.0) return WATER_UW_ABSORPTION;
    float meanAbs = dot(WATER_UW_ABSORPTION, vec3(0.3333));
    return mix(WATER_UW_ABSORPTION, vec3(meanAbs), WATER_RAIN_DESAT * 0.65 * rainStrength);
}

// 雾色光照：太阳直射 + 天空环境 + 基础地板，按路径系数缩放。
vec3 waterFogLitColor(vec3 fogBase, vec3 directIrradiance, vec3 skyAmbient, float sunScale, float skyScale, float brightness) {
    vec3 sunTint = mix(vec3(rgbToLuma(directIrradiance)), directIrradiance, 0.70);
    return fogBase * (sunTint * sunScale
                    + skyAmbient * skyScale
                    + MIN_AMBIENT) * brightness;
}

// 水下环境光衰减：按眼位天光级幂次整形并保留暗雾下限，不混入方块光。
float waterUwEnvLight() {
    float envL = float(eyeBrightnessSmooth.y) * WATER_UW_ENV_LIGHT_SCALE;
    return WATER_UW_ENV_FLOOR + (1.0 - WATER_UW_ENV_FLOOR) * pow(envL, WATER_UW_ENV_POWER);
}

// 归一化 Henyey-Greenstein 相函数（各向同性均值为 1）。
float waterUwPhaseHG(float cosTheta, float g) {
    float g2 = g * g;
    float denom = max(1.0 + g2 - 2.0 * g * cosTheta, 1e-4);
    return (1.0 - g2) / (denom * sqrt(denom));
}

// 方向性水下散射雾色（全屏水下雾、SSR 命中水雾与水下 TIR 回退三端共用，保证无缝衔接）。
vec3 waterUnderwaterFogColor(vec3 dirWorld, vec3 lightDirWorld,
                             vec3 directIrradiance, vec3 skyAmbient) {
#ifdef DIM_NO_DIRECT_LIGHT
    directIrradiance = vec3(0.0); // 无天光维度剔除直射项
#endif
    // 垂直深度梯度：仰望水面清亮通透，俯瞰海沟深邃幽蓝
    float vertGrad = mix(WATER_UW_DEPTH_GRAD_DOWN, WATER_UW_DEPTH_GRAD_UP,
                         smoothstep(-0.75, 0.65, dirWorld.y));

    // 沿 Snell 折射后的水下太阳方向求前向散射，营造柔和自然的水中光晕
    vec2 refractHoriz = lightDirWorld.xz / WATER_REFRAT_IOR;
    float refractY = sqrt(max(1.0 - dot(refractHoriz, refractHoriz), 0.16));
    vec3 refractSunW = vec3(refractHoriz.x, refractY, refractHoriz.y);
    float cosTheta = clamp(dot(dirWorld, refractSunW), -1.0, 1.0);
    float phase = waterUwPhaseHG(cosTheta, WATER_UW_PHASE_G);
    float sunScatter = 1.0 + WATER_UW_SUN_PHASE_STRENGTH * max(phase - 0.5, 0.0) * (1.0 - 0.8 * rainStrength);

    vec3 sunTint = mix(vec3(rgbToLuma(directIrradiance)), directIrradiance, 0.65);
    vec3 scatterTint = mix(WATER_UW_SCATTER_COLOR, vec3(0.28, 0.84, 0.96),
                           clamp((phase - 0.8) * 0.25, 0.0, 0.5));
    scatterTint = waterRainDesatColor(scatterTint);
    return scatterTint * (sunTint * (WATER_UW_SUN_SCALE * sunScatter)
                        + skyAmbient * WATER_UW_SKY_SCALE
                        + MIN_AMBIENT)
         * (WATER_UW_FOG_BRIGHTNESS * vertGrad * waterUwEnvLight());
}

#if defined(WATER_UW_GODRAYS) && !defined(DIM_NO_SHADOW) && !defined(DIM_NO_DIRECT_LIGHT)
// 极简水下阳光光柱：沿视线 8 步指数抖动采样 shadowtex1，叠加波面汇聚光束调制，由后继 TAA 免费降噪。
vec3 waterUnderwaterGodrays(vec3 viewDirW, vec3 lightDirWorld, vec3 directIrradiance, float maxDist) {
    float envLight = waterUwEnvLight();
    float rainFade = 1.0 - 0.85 * rainStrength;
    if (maxDist <= WATER_UW_GODRAYS_MIN_DIST || rainFade <= 0.01 || envLight <= 0.02
        || rgbToLuma(directIrradiance) <= 1e-4) {
        return vec3(0.0);
    }

    vec2 refractHoriz = lightDirWorld.xz / WATER_REFRAT_IOR;
    float refractY = sqrt(max(1.0 - dot(refractHoriz, refractHoriz), 0.16));
    vec3 refractSunW = vec3(refractHoriz.x, refractY, refractHoriz.y);
    vec2 refractSlope = refractHoriz / refractY;
    float cosTheta = clamp(dot(viewDirW, refractSunW), -1.0, 1.0);
    float phase = waterUwPhaseHG(cosTheta, WATER_UW_GODRAYS_PHASE_G);

    float tMin = WATER_UW_GODRAYS_MIN_DIST;
    float tMax = min(maxDist, WATER_UW_GODRAYS_MAX_DIST);
    float ratio = tMax / tMin;
    float dither = temporalBayer64(gl_FragCoord.xy);
    vec2 camMod36 = mod(cameraPosition.xz, 36.0);
    float tAnim = frameTimeCounter * 0.7;

    float scatterSum = 0.0;
    const float invSteps = 1.0 / float(WATER_UW_GODRAYS_STEPS);
    for (int i = 0; i < WATER_UW_GODRAYS_STEPS; i++) {
        float t0 = tMin * pow(ratio, float(i) * invSteps);
        float t1 = tMin * pow(ratio, float(i + 1) * invSteps);
        float dt = t1 - t0;
        float t = mix(t0, t1, dither);

        vec3 relWorld = viewDirW * t;
        float distortFactor;
        vec3 sp = relativeWorldToShadowScreen(relWorld, distortFactor);
        float lit = 1.0;
        if (all(equal(clamp(sp.xy, 0.0, 1.0), sp.xy))) {
            lit = textureLod(shadowtex1, vec3(sp.xy, sp.z - 0.0002), 0.0);
        }
        if (lit > 0.0) {
            // 沿折射光束叠加宽尺度波面汇聚光条与宏观束群调制，使开阔海域也呈现鲜明流动丁达尔光束
            vec2 shaftPos = mod(relWorld.xz + camMod36 - (relWorld.y + cameraPosition.y) * refractSlope, 36.0);
            float w0 = sin(dot(shaftPos, vec2(1.0,  2.0) * (TAU / 18.0)) - tAnim);
            float w1 = cos(dot(shaftPos, vec2(2.0, -1.0) * (TAU / 18.0)) - tAnim * 0.72);
            float wMacro = 0.5 + 0.5 * sin(dot(shaftPos, vec2(1.0, -1.0) * (TAU / 36.0)) + tAnim * 0.38);
            float shaft = smoothstep(0.32, 0.88, 0.5 + 0.5 * w0 * w1) * mix(0.45, 1.0, wMacro);
            scatterSum += mix(0.15, 1.85, shaft) * dt * exp(-t * WATER_UW_GODRAYS_EXTINCT);
        }
    }

    vec3 beamTint = mix(vec3(rgbToLuma(directIrradiance)), directIrradiance, 0.45) * vec3(0.32, 0.90, 1.00);
    return beamTint * (scatterSum * phase * WATER_UW_GODRAYS_STRENGTH * rainFade * envLight);
}
#endif

// 相机在水中的整屏比尔-朗伯吸收、方向性水雾与轻量阳光光柱（composite_fog 消费）。
void applyUnderwaterFog(inout vec3 color, vec3 viewPos, bool skyPixel,
                        vec3 lightDirWorld, vec3 directIrradiance, vec3 skyAmbient) {
    float dist = skyPixel ? 1e6 : length(viewPos); // 天空像素按满雾处理
    vec3 viewDirW = normalize(viewToWorldDirection(viewPos));
    vec3 fogLit = waterUnderwaterFogColor(viewDirW, lightDirWorld, directIrradiance, skyAmbient);
    color *= exp(-waterUwAbsorption() * dist);
    color = mix(color, fogLit, 1.0 - exp(-dist / WATER_UW_VISIBILITY));
#if defined(WATER_UW_GODRAYS) && !defined(DIM_NO_SHADOW) && !defined(DIM_NO_DIRECT_LIGHT)
    color += waterUnderwaterGodrays(viewDirW, lightDirWorld, directIrradiance, dist);
#endif
}
#endif

#endif

#endif
