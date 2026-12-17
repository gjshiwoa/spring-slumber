// 前向水面主着色：去抖、视差、切空间波面法线、水深衰减折射、指数水雾与浪尖 SSS、SSR 与全路径波光（仅片段阶段）。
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
                       vec3 skyAmbient, float bgDecode, vec2 jitterUv, vec3 faceNormalW) {
    bool underwater = isEyeInWater == 1;
    float faceUpness = abs(faceNormalW.y);
    bool isHorizontal = faceUpness >= WATER_DEJIT_MIN_UPNESS;
    vec2 viewSize = vec2(viewWidth, viewHeight);
    vec2 centerFullUv = applyInverseJitter(gl_FragCoord.xy / viewSize, jitterUv);

    // 水平面采样点去抖：用未抖动像素中心视线与水平面求交，避免远水随 jitter 闪烁；竖直流面跳过。
    if (isHorizontal) {
        vec3 upV = mat3(gbufferModelView) * vec3(0.0, 1.0, 0.0);
        vec3 dejitDir = normalize(screenToViewCanonical(centerFullUv, 1.0));
        float s = dot(upV, viewPos) / dot(upV, dejitDir);
        float planarLimit = far * 4.0;
        if (s > 0.0 && s < planarLimit) viewPos = dejitDir * s;
    }

    float distWorld = length(viewPos);
    vec3 viewDirW = normalize(viewToWorldDirection(viewPos));
    vec3 worldPos = viewToRelativeWorld(viewPos) + cameraPosition;
    vec3 relWorldShadow = worldPos - cameraPosition;

    // 将几何面法线统一朝向空气侧，供波面定基、折射扰动与 SSR 起点推离使用。
    if ((dot(faceNormalW, viewDirW) < 0.0) == underwater) faceNormalW = -faceNormalW;
    vec3 faceNormalView = mat3(gbufferModelView) * faceNormalW;

    // 预采中心不透明背景深度：同时驱动浅岸折射深度衰减、近岸抑波，并供折射守卫直接复用。
    float centerBgDepth = texelFetch(depthtex1, ivec2(gl_FragCoord.xy), 0).r;
    vec3 centerBgViewPos = screenToViewCanonical(centerFullUv, centerBgDepth);
    bool centerBgValid = centerBgDepth < 1.0;
#ifdef VOXY
    centerBgValid = voxyOpaqueBackgroundPosition(gl_FragCoord.xy, jitterUv, centerBgDepth, centerBgViewPos);
#endif
    float centerDeep = centerBgValid ? max(length(centerBgViewPos) - distWorld, 0.0) : WATER_REFRACTION_DEPTH_FADE;

    // 构造切面正交基：水平面直接沿世界 XZ，瀑布 / 竖直流面构造水平切线 + 沿坡向上副切线。
    vec3 faceTanU = vec3(1.0, 0.0, 0.0);
    vec3 faceTanV = vec3(0.0, 0.0, 1.0);
    if (!isHorizontal) {
        faceTanU = normalize(vec3(-faceNormalW.z, 0.0, faceNormalW.x));
        faceTanV = cross(faceTanU, faceNormalW);
    }

    // 解析各向异性像素足迹：天然耦合视距、掠视余弦与 TAAU/SR 渲染分辨率，统一原版与 Voxy 水面。
    float ndotv = abs(dot(viewDirW, faceNormalW));
    float renderH = max(renderRegionSize().y, 1.0);
    float pixelWorld = distWorld * (2.0 / max(abs(gbufferProjection[1][1]) * renderH, 1.0));
    float waveFpPerp = pixelWorld;
    float waveFpPara = pixelWorld / max(ndotv, WAVE_FOOTPRINT_NDOTV_MIN);
    vec2 dirPara;
    if (isHorizontal) {
        vec2 viewHoriz = viewDirW.xz;
        float viewHorizLen = length(viewHoriz);
        dirPara = viewHorizLen > 1e-4 ? viewHoriz / viewHorizLen : vec2(1.0, 0.0);
    } else {
        vec3 viewTanProj = viewDirW - faceNormalW * dot(viewDirW, faceNormalW);
        vec2 viewTan2 = vec2(dot(viewTanProj, faceTanU), dot(viewTanProj, faceTanV));
        float viewTan2Len = length(viewTan2);
        dirPara = viewTan2Len > 1e-4 ? viewTan2 / viewTan2Len : vec2(0.0, 1.0);
    }
    vec2 dirPerp = vec2(-dirPara.y, dirPara.x);
    vec2 waveFpPerpVec = dirPerp * waveFpPerp;
    vec2 waveFpParaVec = dirPara * waveFpPara;

    // 水波幅值：保留近岸浅滩温和抑波与低频波团遮罩，水下仰望适度柔和避免切碎 Snell 窗口。
    float waveAmp = pow(WAVE_HEIGHT, 1.35);
    if (underwater) {
        waveAmp *= WATER_UW_WAVE_SCALE;
    } else if (isHorizontal) {
        waveAmp *= mix(WAVE_SHORE_CALM_MIN, 1.0, smoothstep(0.0, WAVE_SHORE_CALM_DEPTH, centerDeep));
    }
#ifdef WAVE_ROUGHNESS_MASK
    vec2 maskCoord = isHorizontal ? worldPos.xz : vec2(dot(worldPos, faceTanU), dot(worldPos, faceTanV));
    waveAmp *= waterWaveRoughnessMask(maskCoord * WAVE_FREQUENCY);
#endif

    // 水平面高度场单步解析牛顿视差（仅水上启用：顺带缓存前 5 级足迹权重供法线复用）。
    bool hasFpCache = false;
    float fpWCache[WAVE_PARALLAX_OCTAVES] = float[WAVE_PARALLAX_OCTAVES](0.0, 0.0, 0.0, 0.0, 0.0);
#ifdef WAVE_PARALLAX
    if (isHorizontal && !underwater) {
        // 仅在极小掠角与大足迹处收束视差位移，波面法线仍保持完整幅值。
        float parallaxFade = smoothstep(WAVE_PARALLAX_ANGLE_LOW, WAVE_PARALLAX_ANGLE_HIGH, abs(viewDirW.y))
                           * (1.0 - smoothstep(WAVE_PARALLAX_FP_LOW, WAVE_PARALLAX_FP_HIGH, waveFpPara));
        float parallaxHeight = WAVE_PARALLAX_HEIGHT * parallaxFade;
        if (parallaxHeight > 1e-4) {
            vec2 gradH;
            float h0 = waterWaveHeightGradAniso(worldPos.xz, waveAmp, waveFpPerpVec, waveFpParaVec,
                                                gradH, fpWCache);
            hasFpCache = true;
            float g0 = (1.0 - h0) * parallaxHeight;
            if (g0 > 0.0) {
                float negVy = max(-viewDirW.y, 1e-4);
                float denom = max(negVy + parallaxHeight * dot(gradH, viewDirW.xz), negVy * 0.5);
                float tShift = clamp(g0 / denom, -WAVE_PARALLAX_MAX_SHIFT, WAVE_PARALLAX_MAX_SHIFT);
                worldPos += tShift * viewDirW;
                float newDist = distWorld + tShift;
                viewPos *= newDist / max(distWorld, 1e-4);
                distWorld = newDist;
            }
        }
    }
#endif

    // 波面解析法线：水平面沿世界 XZ，瀑布沿切平面自上而下高速流淌并按 TBN 映回世界空间。
    vec2 waveCoord = isHorizontal
                   ? worldPos.xz
                   : vec2(dot(worldPos, faceTanU), dot(worldPos, faceTanV) + frameTimeCounter * WATER_FALL_FLOW_SPEED);
    float waveResolved;
    float waveCrest;
    vec3 waveNormal = waterWaveNormalAniso(waveCoord, waveAmp, waveFpPerpVec, waveFpParaVec,
                                           hasFpCache, fpWCache, waveResolved, waveCrest);
    vec3 normalW = isHorizontal
                 ? normalize(faceNormalW + (waveNormal - vec3(0.0, 1.0, 0.0)))
                 : normalize(faceTanU * waveNormal.x + faceNormalW * waveNormal.y + faceTanV * waveNormal.z);

    // 直射可见性：先求天光门，室内/洞穴（skyGate == 0）直接跳过 shadowtex1 采样与阴影变换。
    float skyGate = smoothstep(DIRECT_SKYLIGHT_GATE_LOW, DIRECT_SKYLIGHT_GATE_HIGH, lm.y);
    skyGate *= skyGate;
    skyGate *= skyGate;
    float sunVis = 1.0;
#ifndef DIM_NO_SHADOW
    if (skyGate > 0.0 && distWorld <= shadowDistance) {
        sunVis = shadowTex1HardVisibility(relWorldShadow + vec3(0.0, SHADOW_BIAS_NORMAL, 0.0));
    }
#endif
#ifdef DIM_NO_DIRECT_LIGHT
    vec3 directIrradianceLit = vec3(0.0);
#else
    vec3 directIrradianceLit = directIrradiance * directTransmittance * (sunVis * skyGate);
#endif

    // 折射采样：以相对几何面的纯波扰动偏移背景快照，并按浅滩水深平滑衰减避免岸边硬切缝。
#if defined(TAAU) || defined(SR_UPSCALE)
    vec2 regionMax = ceil(renderRegionSize()) - 1.5;
#else
    vec2 regionMax = viewSize - 1.5;
#endif
    vec3 perturbV = mat3(gbufferModelView) * normalW - faceNormalView;
    float refractSign = underwater ? 1.0 : -1.0;
    float refractDepthScale = smoothstep(0.0, WATER_REFRACTION_DEPTH_FADE, centerDeep);
    vec2 offsetPx = clamp(perturbV.xy * (refractSign * WATER_REFRACTION_STRENGTH * refractDepthScale * viewHeight / (distWorld + 0.5)),
                          vec2(-WATER_REFRACTION_MAX * viewHeight), vec2(WATER_REFRACTION_MAX * viewHeight));
    vec2 samplePx = gl_FragCoord.xy;
    vec3 bgViewPos = centerBgViewPos;
    if (dot(offsetPx, offsetPx) > 0.01) {
        samplePx = clamp(gl_FragCoord.xy + offsetPx, vec2(0.5), regionMax);
        vec2 sampleFullUv = applyInverseJitter(samplePx / viewSize, jitterUv);
        float bgDepth = texelFetch(depthtex1, ivec2(samplePx), 0).r;
        bgViewPos = screenToViewCanonical(sampleFullUv, bgDepth);
        bool bgValid = bgDepth < 1.0;
#ifdef VOXY
        bgValid = voxyOpaqueBackgroundPosition(samplePx, jitterUv, bgDepth, bgViewPos);
#endif
        // 折射有效性守卫：直接在观察空间沿几何面法线判定背景侧向（免逆视图变换与归一化），否则复用中心像素。
        float bgDirN = dot(bgViewPos - viewPos, faceNormalView);
        if (bgValid && (underwater ? bgDirN < 0.01 : bgDirN > -0.01)) {
            bgViewPos = centerBgViewPos;
            samplePx = gl_FragCoord.xy;
        }
    }
    // 从背景快照（gaux1）读取折射场景色，避免读写活缓冲产生光栅序裂缝。
    vec3 color = textureLod(gaux1, samplePx / viewSize, 0.0).rgb * bgDecode;

    // 水上视角指数吸收、水体散射、逆光浪尖透光（SSS）与方块光散射（水下雾由 composite_fog 整屏结算）。
    float deep = max(length(bgViewPos) - distWorld, 0.0);
#ifdef WATER_FOG
    if (!underwater) {
        vec3 biomeLin = srgbToLinear(waterColorSrgb);
        biomeLin = mix(vec3(rgbToLuma(biomeLin)), biomeLin, WATER_FOG_BIOME_SAT);
        vec3 fogBase = clamp(mix(WATER_FOG_COLOR, biomeLin, WATER_FOG_BIOME_MIX),
                             vec3(0.0), vec3(1.0));
        fogBase = waterRainDesatColor(fogBase);
        float sunNdl = clamp(dot(normalW, lightDirWorld), 0.0, 1.0);
        float sunLift = mix(1.0, sunNdl * sunNdl * sunNdl, WATER_DIFFUSE_STRENGTH);
        vec3 fogLit = waterFogLitColor(fogBase, directIrradianceLit * sunLift, skyAmbient, WATER_FOG_SUN_SCALE, WATER_FOG_SKY_SCALE,
                                       WATER_FOG_BRIGHTNESS)
                    * clamp(lm.y, 0.0, 1.0);
        // 方块光水体散射：柔和点亮夜晚灯火河道与地下溶洞水潭
        float blockLight = lm.x * lm.x;
        blockLight *= blockLight;
        fogLit += fogBase * TORCHLIGHT_COLOR * (blockLight * WATER_FOG_TORCH_SCALE);

        color *= exp(-(vec3(1.0) - fogBase) * deep * WATER_FOG_TRANSMIT);
        float mistFactor = 1.0 - exp(-deep / WATER_MIST_VISIBILITY);
        color = mix(color, fogLit, mistFactor);

        // 水体前向次表面散射（Water SSS）：压缩日光垂向倾角并沿波面切向斜率扰动，以 HG 相函数塑造宽广自然的逆光波脊透光
        vec3 normalSlope = normalW - faceNormalW * dot(normalW, faceNormalW);
        vec3 sssLight = normalize(vec3(lightDirWorld.x, lightDirWorld.y * WATER_SSS_SUN_Y_SCALE, lightDirWorld.z));
        vec3 sssDir = normalize(sssLight - normalSlope * WATER_SSS_DISTORT);
        float sssCos = clamp(dot(viewDirW, sssDir), -1.0, 1.0);
        float sssPhase = waterUwPhaseHG(sssCos, WATER_SSS_PHASE_G);
        float crestShape = smoothstep(0.12, 0.92, waveCrest);
        float sssCrest = mix(0.35, crestShape, clamp(waveAmp * 8.0, 0.0, 1.0));
        float frontSlope = clamp(dot(normalSlope, -viewDirW) * 1.6, 0.0, 0.45);
        float sssWave = clamp(0.15 + sssCrest * 0.65 + frontSlope, 0.0, 1.0);
        float sssDepth = smoothstep(0.20, 2.8, deep);
        vec3 sssTint = mix(fogBase, vec3(0.06, 0.86, 0.78), 0.35);
        color += sssTint * directIrradianceLit * (sssPhase * sssWave * sssDepth * WATER_SSS_STRENGTH * clamp(lm.y, 0.0, 1.0));
    }
#endif

    // 反射专用法线：水上执行背坡自遮挡压限与远距柔化，水下掠视适度收敛斜率以稳定 Snell 窗口轮廓。
    vec3 reflNormalW = normalW;
    if (underwater) {
        float uwFlat = mix(WATER_UW_NORMAL_GRAZING, 1.0, smoothstep(0.08, 0.48, ndotv));
        reflNormalW = normalize(mix(faceNormalW, normalW, uwFlat));
    } else {
        vec3 viewTanRaw = viewDirW - faceNormalW * dot(viewDirW, faceNormalW);
        float viewTanLen = length(viewTanRaw);
        if (viewTanLen > 1e-4) {
            vec3 viewTan = viewTanRaw / viewTanLen;
            float nDotFace = dot(normalW, faceNormalW);
            vec3 nTan = normalW - faceNormalW * nDotFace;
            float nPara = dot(nTan, viewTan);
            vec3 nPerp = nTan - viewTan * nPara;
            // 背坡（nPara > 0）在掠视时被前浪自遮挡，经平滑饱和映射连续压限，天顶处自动退化为恒等映射。
            float backSlope = max(nPara, 0.0);
            float invMaxBack = viewTanLen / max(ndotv * WAVE_REFL_BACK_SLOPE_SCALE, 0.01);
            float nParaRefl = min(nPara, 0.0) + backSlope / (1.0 + backSlope * invMaxBack);
            // 远距纵向足迹较大时在对数域轻微柔化纵向反射倾角并保留高下限，稳住地平线的同时消除过渡断层。
            float paraT = clamp((log2(max(waveFpPara, 1e-4)) - log2(WAVE_REFL_PARA_FILTER_LOW))
                              / (log2(WAVE_REFL_PARA_FILTER_HIGH) - log2(WAVE_REFL_PARA_FILTER_LOW)), 0.0, 1.0);
            float paraSoft = mix(1.0, WAVE_REFL_PARA_FLOOR, paraT * paraT * (3.0 - 2.0 * paraT));
            float reflParaDamp = mix(1.0, paraSoft, viewTanLen);
            nParaRefl *= reflParaDamp;
            reflNormalW = normalize(faceNormalW * max(nDotFace, 1e-3) + nPerp + viewTan * nParaRefl);
        }
    }

    // 反射方向：水上以 C^∞ 连续软抬升保证射线位于几何面上方，消除硬回退引发的地平线二值跳变。
    vec3 reflDirW = reflect(viewDirW, reflNormalW);
    if (!underwater) {
        float rDotN = dot(reflDirW, faceNormalW);
        float liftEps = max(WAVE_REFL_LIFT_MIN, ndotv * WAVE_REFL_LIFT_SCALE);
        float lifted = 0.5 * (rDotN + sqrt(rDotN * rDotN + liftEps * liftEps));
        reflDirW = normalize(reflDirW + faceNormalW * (lifted - rDotN));
    }
    vec3 reflDirV = mat3(gbufferModelView) * reflDirW;
    float fresnel = waterFresnel(viewDirW, reflNormalW, underwater);
    bool lutValid = skyLutValid > 0.5;

    vec3 reflColor = vec3(0.0);
    vec2 hitUv;
    float ssrConfidence = 0.0;
    float hitDepth;
    bool ssrHit = false;
    // 极低反射率（垂直俯视或水下 Snell 窗中心）跳过 SSR 直接走回退，过渡带平滑淡入免硬边。
    if (fresnel > WATER_SSR_MIN_FRESNEL) {
        ssrHit = waterSSR(viewPos, reflDirV, distWorld, faceNormalView, jitterUv,
                          hitUv, ssrConfidence, hitDepth);
        if (ssrHit) {
            ssrConfidence *= smoothstep(WATER_SSR_MIN_FRESNEL, WATER_SSR_FRESNEL_FADE, fresnel);
            if (ssrConfidence <= 0.0) ssrHit = false;
        }
    }
    if (ssrHit) {
        reflColor = textureLod(gaux1, hitUv, 0.0).rgb * bgDecode;
        vec3 hitViewPos = waterSsrViewPosition(hitUv, hitDepth, jitterUv);
        waterReflectionHitFog(reflColor, viewPos, worldPos.y, hitViewPos, lm,
                              sunDirWorld, moonDirWorld, lightDirWorld, horizon, lutValid,
                              directIrradianceLit, skyAmbient);
    }

    // 远景未解析波谱由能量守恒微表面波光接管，同步温和压低天空硬圆盘防离散爆闪。
    float skyDiskResolve = waveResolved * waveResolved;
    float skyDiskScale = mix(0.35, 1.0, skyDiskResolve);
    float skyCelestialVis = 1.0;
    if (!ssrHit || ssrConfidence < 1.0) {
        vec3 fallbackColor;
        if (underwater) {
            // 水下 TIR 射线朝向水下深处：直接回退至同源水下散射雾色并叠加向下深海渐变，与 SSR 倒影无缝衔接。
#ifdef WATER_FOG
            fallbackColor = waterUnderwaterFogColor(reflDirW, lightDirWorld, directIrradiance * directTransmittance, skyAmbient);
#else
            fallbackColor = skyAmbient * 0.008;
#endif
            float downShade = mix(1.0, WATER_UW_REFL_DOWN_DIM, smoothstep(0.0, -0.75, reflDirW.y));
            fallbackColor *= downShade;
            skyCelestialVis = 0.0;
        } else {
            // 按天光门压暗洞窟/室内水面天空回退，门值为零时跳过整链求值。
            float skyReflGate = pow(remapSaturate(lm.y, WATER_REFL_SKY_GATE_LOW, 1.0, 0.0, 1.0),
                                    WATER_REFL_SKY_GATE_GAMMA);
            if (skyReflGate > 0.0) {
                fallbackColor = waterSkyReflectionDetailed(reflDirW, sunDirWorld, moonDirWorld, horizon, lutValid,
                                                           directTransmittance, sunVis * skyGate,
                                                           skyDiskScale, skyCelestialVis) * skyReflGate;
            } else {
                fallbackColor = vec3(0.0);
                skyCelestialVis = 0.0;
            }
        }
        reflColor = mix(fallbackColor, reflColor, ssrConfidence);
    }
    // 水下 Snell 窗口边缘柔和施以青蓝水膜，使透射天空与全内反射平滑衔接。
    if (underwater) {
        color *= mix(vec3(1.0), WATER_UW_SNELL_RIM_TINT, smoothstep(0.05, 0.85, fresnel));
    }
    color = mix(color, reflColor, fresnel);

    // 全路径能量守恒微表面波光（开阔水域与 SSR 命中侧无缝衔接，按云遮挡与解析度权重互补）。
    if (!underwater) {
        float glintOpenWeight = (1.0 - skyDiskResolve * 0.75) * skyCelestialVis;
        float glintPathWeight = mix(glintOpenWeight, 1.0, ssrConfidence);
        float lmGate = remapSaturate(lm.y, 0.5, 1.0, 0.0, 1.0);
        float glintGate = glintPathWeight * lmGate * fresnel * WATER_GLINT_BRIGHTNESS;
        if (glintGate > 1e-4) {
            float slopeScale = waveAmp * WATER_GLINT_ROUGHNESS_SCALE;
            float filteredVar = max(1.0 - waveResolved, 0.0) * slopeScale * slopeScale;
            float baseAlpha2 = 2.0 / (WATER_GLINT_EXP + 2.0);
            float effExp = max(2.0 / (baseAlpha2 + filteredVar) - 2.0, WATER_GLINT_EXP_MIN);
            float glintNorm = (effExp + 2.0) / (WATER_GLINT_EXP + 2.0);
            float glint = pow(clamp(dot(reflDirW, lightDirWorld), 0.0, 1.0), effExp) * glintNorm;
            color += directIrradianceLit * (glint * glintGate);
        }
    }
    return color;
}

#endif

#endif
