// 前向水面主着色：去抖、视差、波面法线重定基、折射、水雾、SSR 反射与高光（仅片段阶段）。
// 依赖：water/{waves,fog,ssr,reflection}.glsl、atmosphere/{sky,aerial,fog}.glsl、
// lighting/ambient.glsl、constants.glsl、uniforms.glsl、utils/{color,noise,space}.glsl；VOXY 另需 compat/voxy/scene.glsl。
#ifndef LIB_WATER_SURFACE_GLSL
#define LIB_WATER_SURFACE_GLSL

#ifdef STAGE_FRAGMENT

// 水面主着色入口，返回线性 HDR 颜色。
// bgDecode 为背景快照（gaux1）曝光解码系数；faceNormalW 为未定向的几何面世界法线。
vec3 shadeWaterSurface(vec3 viewPos, vec3 waterColorSrgb, vec2 lm,
                       vec3 sunDirWorld, vec3 moonDirWorld, vec3 lightDirWorld, vec3 horizon,
                       float skyLutValid, vec3 directIrradiance, vec3 directTransmittance,
                       vec3 skyAmbient, float bgDecode, vec2 jitterUv, vec3 faceNormalW, float waveFootprint) {
    bool underwater = isEyeInWater == 1;
    float faceUpness = abs(faceNormalW.y);

    // 水平面采样点去抖：用未抖动像素中心视线与水平面求交，避免远水随 jitter 闪烁；竖直流面跳过。
    if (faceUpness >= WATER_DEJIT_MIN_UPNESS) {
        vec2 dejitUv = applyInverseJitter(gl_FragCoord.xy / vec2(viewWidth, viewHeight), jitterUv);
        vec3 upV = mat3(gbufferModelView) * vec3(0.0, 1.0, 0.0);
        vec3 dejitDir = normalize(screenToViewCanonical(dejitUv, 1.0));
        float s = dot(upV, viewPos) / dot(upV, dejitDir);
        float planarLimit = far * 4.0;
        if (s > 0.0 && s < planarLimit) viewPos = dejitDir * s;
    }

    float distWorld = length(viewPos);
    vec3 viewDirW = normalize(viewToWorldDirection(viewPos));
    vec3 worldPos = viewToRelativeWorld(viewPos) + cameraPosition;
    vec3 relWorldShadow = worldPos - cameraPosition;

    // 将几何面法线统一朝向空气侧，供波面重定基、背向回退与 SSR 起点推离使用。
    if ((dot(faceNormalW, viewDirW) < 0.0) == underwater) faceNormalW = -faceNormalW;

    // 掠视角波幅衰减与低频粗糙度调制（视差与法线共用）。
    float grazeFade = 1.0;
#ifdef WAVE_GRAZE_FADE
    grazeFade = mix(1.0, abs(dot(viewDirW, faceNormalW)), WAVE_GRAZE_STRENGTH);
#endif
    float waveAmp = pow(WAVE_HEIGHT, 1.35) * grazeFade;
#ifdef WAVE_ROUGHNESS_MASK
    waveAmp *= waterWaveRoughnessMask(worldPos.xz * WAVE_FREQUENCY);
#endif

    // 水平面高度场视差：一阶预测加单次割线迭代，将着色点移至隐式波面。
#ifdef WAVE_PARALLAX
    if (faceUpness >= WATER_DEJIT_MIN_UPNESS) {
        float g0 = (1.0 - waterWaveHeight(worldPos.xz, waveAmp)) * WAVE_PARALLAX_HEIGHT;
        if (g0 > 0.0) {
            float t1 = clamp(g0 / (-viewDirW.y), -WAVE_PARALLAX_MAX_SHIFT, WAVE_PARALLAX_MAX_SHIFT);
            vec3 p1 = worldPos + t1 * viewDirW;
            float g1 = t1 * viewDirW.y
                     + (1.0 - waterWaveHeight(p1.xz, waveAmp)) * WAVE_PARALLAX_HEIGHT;
            float tShift = clamp(t1 * g0 / (g0 - g1), -WAVE_PARALLAX_MAX_SHIFT, WAVE_PARALLAX_MAX_SHIFT);
            worldPos += tShift * viewDirW;
            viewPos += tShift * normalize(viewPos);
            distWorld = length(viewPos);
        }
    }
#endif

    // 按几何面法线重定基波面扰动，使水平面与竖直流面共用同一法线路径。
    vec2 worldXz = worldPos.xz;
    vec3 normalW = normalize(faceNormalW + (waterWaveNormalW(worldXz, waveAmp, waveFootprint) - vec3(0.0, 1.0, 0.0)));

    // 直射可见性：shadowtex1 单次硬判定叠加天光门。
    float sunVis = 1.0;
#ifndef DIM_NO_SHADOW
    if (distWorld <= shadowDistance) {
        sunVis = shadowTex1HardVisibility(relWorldShadow + vec3(0.0, SHADOW_BIAS_NORMAL, 0.0));
    }
#endif
    float skyGate = smoothstep(DIRECT_SKYLIGHT_GATE_LOW, DIRECT_SKYLIGHT_GATE_HIGH, lm.y);
    skyGate *= skyGate;
    skyGate *= skyGate;
#ifdef DIM_NO_DIRECT_LIGHT
    vec3 directIrradianceLit = vec3(0.0);
#else
    vec3 directIrradianceLit = directIrradiance * directTransmittance * (sunVis * skyGate);
#endif

    // 折射采样：按波面扰动偏移背景快照坐标，水下视角翻转切向符号。
    vec2 viewSize = vec2(viewWidth, viewHeight);
#if defined(TAAU) || defined(SR_UPSCALE)
    vec2 regionMax = ceil(renderRegionSize()) - 1.5;
#else
    vec2 regionMax = viewSize - 1.5;
#endif
    vec3 perturbV = mat3(gbufferModelView) * (normalW - vec3(0.0, 1.0, 0.0));
    float refractSign = underwater ? 1.0 : -1.0;
    vec2 offsetPx = clamp(perturbV.xy * (refractSign * WATER_REFRACTION_STRENGTH * viewHeight / (distWorld + 0.5)),
                          vec2(-WATER_REFRACTION_MAX * viewHeight), vec2(WATER_REFRACTION_MAX * viewHeight));
    vec2 samplePx = clamp(gl_FragCoord.xy + offsetPx, vec2(0.5), regionMax);
    vec2 sampleFullUv;
    float bgDepth;
    {
        sampleFullUv = applyInverseJitter(samplePx / viewSize, jitterUv);
        bgDepth = texelFetch(depthtex1, ivec2(samplePx), 0).r;
    }
    vec3 bgViewPos = screenToViewCanonical(sampleFullUv, bgDepth);
    bool bgValid = bgDepth < 1.0;
#ifdef VOXY
    bgValid = voxyOpaqueBackgroundPosition(samplePx, jitterUv, bgDepth, bgViewPos);
#endif

    // 折射有效性守卫：背景必须位于透射介质一侧，否则退回本像素直采。
    float bgDirY = dot(normalize(viewToWorldDirection(bgViewPos - viewPos)), vec3(0.0, 1.0, 0.0));
    if (bgValid && (underwater ? bgDirY < 0.01 : bgDirY > -0.01)) {
        bgDepth = texelFetch(depthtex1, ivec2(gl_FragCoord.xy), 0).r;
        sampleFullUv = applyInverseJitter(gl_FragCoord.xy / viewSize, jitterUv);
        bgViewPos = screenToViewCanonical(sampleFullUv, bgDepth);
        bgValid = bgDepth < 1.0;
#ifdef VOXY
        bgValid = voxyOpaqueBackgroundPosition(gl_FragCoord.xy, jitterUv, bgDepth, bgViewPos);
#endif
        samplePx = gl_FragCoord.xy;
    }
    // 从背景快照（gaux1）读取折射场景色，避免读写活缓冲产生光栅序裂缝。
    vec3 color = textureLod(gaux1, samplePx / viewSize, 0.0).rgb * bgDecode;

    // 水上视角水深吸收与距离雾（水下雾由 composite_fog 整屏结算）。
    float deep = max(length(bgViewPos) - distWorld, 0.0);
#ifdef WATER_FOG
    if (!underwater) {
        vec3 fogBase = clamp(mix(WATER_FOG_COLOR, srgbToLinear(waterColorSrgb), WATER_FOG_BIOME_MIX),
                             vec3(0.0), vec3(1.0));
        float sunLift = mix(1.0, pow(clamp(dot(normalW, lightDirWorld), 0.0, 1.0), WATER_DIFFUSE_POWER),
                            WATER_DIFFUSE_STRENGTH);
        vec3 fogLit = waterFogLitColor(fogBase, directIrradianceLit * sunLift, skyAmbient, WATER_FOG_SUN_SCALE, WATER_FOG_SKY_SCALE,
                                       WATER_FOG_BRIGHTNESS)
                    * clamp(lm.y, 0.0, 1.0);
        color *= exp(-(vec3(1.0) - fogBase) * deep * WATER_FOG_TRANSMIT);
        color = mix(color, fogLit, clamp(deep / WATER_MIST_VISIBILITY, 0.0, 1.0));
    }
#endif

    // 反射方向：水上背向几何面时退回几何镜面方向，避免二次采样湖底。
    vec3 reflDirW = reflect(viewDirW, normalW);
    if (!underwater && dot(reflDirW, faceNormalW) <= 0.0) {
        reflDirW = reflect(viewDirW, faceNormalW);
    }
    vec3 reflDirV = mat3(gbufferModelView) * reflDirW;
    float fresnel = waterFresnel(viewDirW, normalW, underwater);
    bool lutValid = skyLutValid > 0.5;

    vec3 reflColor = vec3(0.0);
    vec2 hitUv;
    float ssrConfidence = 0.0;
    float hitDepth;
    bool ssrHit = waterSSR(viewPos, reflDirV, distWorld, faceNormalW, hitUv, ssrConfidence, hitDepth);
    if (ssrHit) {
        reflColor = textureLod(gaux1, hitUv, 0.0).rgb * bgDecode;
        vec3 hitViewPos = waterSsrViewPosition(hitUv, hitDepth, jitterUv);
        waterReflectionHitFog(reflColor, viewPos, worldPos.y, hitViewPos, lm,
                              sunDirWorld, moonDirWorld, horizon, lutValid,
                              directIrradianceLit, skyAmbient);
    }
    if (!ssrHit || ssrConfidence < 1.0) {
        vec3 fallbackColor;
        // 按天光门压暗洞窟/室内水面天空回退，门值为零时跳过整链求值。
        float skyReflGate = pow(remapSaturate(lm.y, WATER_REFL_SKY_GATE_LOW, 1.0, 0.0, 1.0),
                                WATER_REFL_SKY_GATE_GAMMA);
        if (skyReflGate > 0.0) {
            fallbackColor = waterSkyReflection(reflDirW, sunDirWorld, moonDirWorld, horizon, lutValid,
                                           sunVis * skyGate) * skyReflGate;
        } else {
            fallbackColor = vec3(0.0);
        }
        // 水下 TIR 未命中回退压暗并偏向水体色调。
        if (underwater) fallbackColor *= WATER_UW_REFL_DIM * WATER_UW_REFL_TINT;
        reflColor = mix(fallbackColor, reflColor, ssrConfidence);
    }
    color = mix(color, reflColor, fresnel);

    // 仅在 SSR 命中侧叠加主导光源镜面波光（未命中侧天空回退已含解析日/月盘）。
    if (ssrHit) {
        float glint = pow(clamp(dot(reflDirW, lightDirWorld), 0.0, 1.0), WATER_GLINT_EXP);
        float lmGate = remapSaturate(lm.y, 0.5, 1.0, 0.0, 1.0);
        color += directIrradianceLit * (glint * lmGate * fresnel * WATER_GLINT_BRIGHTNESS * ssrConfidence);
    }
    return color;
}

#endif

#endif
