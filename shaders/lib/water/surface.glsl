// 前向水面主着色：去抖、视差、切空间波面法线、水深衰减折射、指数水雾与浪尖 SSS、SSR 与全路径波光（仅片段阶段）。
// 依赖：water/{waves,fog,ssr,reflection}.glsl、atmosphere/{sky,aerial}.glsl、
// lighting/ambient.glsl、constants.glsl、uniforms.glsl、utils/{color,noise,space}.glsl；启用 LOD 另需 compat/lod/scene.glsl。
#ifndef LIB_WATER_SURFACE_GLSL
#define LIB_WATER_SURFACE_GLSL

#ifdef STAGE_FRAGMENT

// 远距纵向反射倾角柔化区间倒数（自动跟随 constants.glsl，免除法与硬编码脱节）。
const float WAVE_REFL_PARA_INV_SPAN = 1.0 / (WAVE_REFL_PARA_FILTER_HIGH - WAVE_REFL_PARA_FILTER_LOW);

// 水面主着色入口，返回线性 HDR 颜色。
// bgDecode 为背景快照（gaux1）曝光解码系数；faceNormalW 为未定向的几何面世界法线；
// centerBgDepth 为调用方预读取的当前像素 depthtex1 深度（供 dh_water / deferred3 复用免二次读取）。
vec3 shadeWaterSurface(vec3 viewPos, vec3 waterColorSrgb, vec2 lm,
                       vec3 sunDirWorld, vec3 moonDirWorld, vec3 lightDirWorld, vec3 horizon,
                       float skyLutValid, vec3 directLight, vec4 sunDiskTrans, vec3 moonDiskTrans,
                       vec3 skyAmbient, float bgDecode, vec2 jitterUv, vec3 faceNormalW,
                       float centerBgDepth) {
    bool underwater = isEyeInWater == 1;
    float faceUpness = abs(faceNormalW.y);
    bool isHorizontal = faceUpness >= WATER_DEJIT_MIN_UPNESS;
    vec2 viewSize = vec2(viewWidth, viewHeight);
    vec2 centerFullUv = applyInverseJitter(gl_FragCoord.xy / viewSize, jitterUv);
    vec3 upV = gbufferModelView[1].xyz;

    // 水平面采样点去抖：用未抖动像素中心视线与水平面求交，避免远水随 jitter 闪烁；竖直流面跳过。
    if (isHorizontal) {
        vec3 dejitDir = normalize(screenToViewCanonical(centerFullUv, 1.0));
        float s = dot(upV, viewPos) / dot(upV, dejitDir);
#ifdef LOD_ACTIVE
        float planarLimit = boundaryFogDistance() * 4.0;
#else
        float planarLimit = far * 4.0;
#endif
        if (s > 0.0 && s < planarLimit) viewPos = dejitDir * s;
    }

    float distWorld = length(viewPos);
    vec3 viewDirW = viewToWorldDirection(viewPos) / max(distWorld, 1e-4);
    vec3 relWorldShadow = viewToRelativeWorld(viewPos);
    vec3 worldPos = relWorldShadow + cameraPosition;

    // 将几何面法线统一朝向空气侧，供切面定基、折射扰动与 SSR 起点推离使用。
    if ((dot(faceNormalW, viewDirW) < 0.0) == underwater) faceNormalW = -faceNormalW;
    vec3 faceNormalView = isHorizontal ? (faceNormalW.y >= 0.0 ? upV : -upV) : (mat3(gbufferModelView) * faceNormalW);

    // 非水平面切空间坐标（仅瀑布/斜坡计算一次），统一单路径提前发射风斑遮罩与直射阴影以掩盖 LGSB 延迟。
    vec2 nonHorizCoord = vec2(0.0);
    vec2 dirPara;
    if (isHorizontal) {
        vec2 viewHoriz = viewDirW.xz;
        float viewHorizLen = length(viewHoriz);
        dirPara = viewHorizLen > 1e-4 ? viewHoriz / viewHorizLen : vec2(1.0, 0.0);
    } else {
        vec3 faceTanU = normalize(vec3(-faceNormalW.z, 0.0, faceNormalW.x));
        vec3 faceTanV = cross(faceTanU, faceNormalW);
        nonHorizCoord = vec2(dot(worldPos, faceTanU), dot(worldPos, faceTanV));
        vec3 viewTanProj = viewDirW - faceNormalW * dot(viewDirW, faceNormalW);
        vec2 viewTan2 = vec2(dot(viewTanProj, faceTanU), dot(viewTanProj, faceTanV));
        float viewTan2Len = length(viewTan2);
        dirPara = viewTan2Len > 1e-4 ? viewTan2 / viewTan2Len : vec2(0.0, 1.0);
    }
#ifdef WAVE_ROUGHNESS_MASK
    vec2 maskUv0;
    vec2 maskUv1;
    waterWaveRoughnessMaskUvs((isHorizontal ? worldPos.xz : nonHorizCoord) * WAVE_FREQUENCY, maskUv0, maskUv1);
    vec4 maskM0 = textureLod(noisetex, maskUv0, 0.0);
    vec4 maskM1 = textureLod(noisetex, maskUv1, 0.0);
#endif
    float skyGate = smoothstep(DIRECT_SKYLIGHT_GATE_LOW, DIRECT_SKYLIGHT_GATE_HIGH, lm.y);
    skyGate *= skyGate;
    skyGate *= skyGate;
    float sunVis = 1.0;
#ifndef DIM_NO_SHADOW
    if (!underwater && skyGate > 0.0 && distWorld <= shadowDistance) {
        sunVis = shadowTex1HardVisibility(relWorldShadow + vec3(0.0, SHADOW_BIAS_NORMAL, 0.0));
    }
#endif

    // 消费预发射的中心不透明背景深度：同时驱动浅岸折射深度衰减、近岸抑波，并供折射守卫直接复用距离与坐标。
    bool centerBgValid = centerBgDepth < 1.0;
    vec3 centerBgViewPos = centerBgValid ? screenToViewCanonical(centerFullUv, centerBgDepth) : vec3(0.0);
#ifdef LOD_ACTIVE
    centerBgValid = lodOpaqueBackgroundPosition(gl_FragCoord.xy, jitterUv, centerBgDepth, centerBgViewPos);
#endif
    float centerBgDist = centerBgValid ? length(centerBgViewPos) : 1e6;
    float centerDeep = centerBgValid ? max(centerBgDist - distWorld, 0.0) : WATER_REFRACTION_DEPTH_FADE;

    // 解析各向异性像素足迹：天然耦合视距、掠视余弦与 TAAU/SR 渲染分辨率，统一原版与 Voxy 水面。
    float ndotv = abs(dot(viewDirW, faceNormalW));
    float renderH = max(renderRegionSize().y, 1.0);
    float pixelWorld = distWorld * (2.0 / max(abs(gbufferProjection[1][1]) * renderH, 1.0));
    float waveFpPerp = pixelWorld;
    float waveFpPara = pixelWorld / max(ndotv, WAVE_FOOTPRINT_NDOTV_MIN);
    vec2 dirPerp = vec2(-dirPara.y, dirPara.x);
    vec2 waveFpPerpVec = dirPerp * waveFpPerp;
    vec2 waveFpParaVec = dirPara * waveFpPara;

    // 水波幅值：保留近岸浅滩温和抑波与阵风/平静风带分区，水下仰望适度柔和避免切碎 Snell 窗口。
    float baseWaveAmp = WAVE_HEIGHT;
    float capAmpScale = 1.0;
    if (underwater) {
        baseWaveAmp *= WATER_UW_WAVE_SCALE;
        capAmpScale = 0.35;
    } else if (isHorizontal) {
        baseWaveAmp *= mix(WAVE_SHORE_CALM_MIN, 1.0, smoothstep(0.0, WAVE_SHORE_CALM_DEPTH, centerDeep));
    }
    float waveAmp = baseWaveAmp;
    vec2 macroWarp = vec2(0.0);
    vec2 packetEnv = vec2(1.0);
#ifdef WAVE_ROUGHNESS_MASK
    float maskCapScale;
    waveAmp *= waterWaveRoughnessMaskDecode(maskM0, maskM1, maskCapScale, macroWarp, packetEnv);
    capAmpScale *= maskCapScale;
#endif
    float capAmp = baseWaveAmp * capAmpScale;

    // 统一预计算前 4 级主涌足迹权重，供多步 POM 视差遮挡与法线求值共享（免重复足迹求值）。
    float fpWCache[WAVE_PARALLAX_OCTAVES];
    waterPrecomputeSwellFpWeights(waveFpPerpVec, waveFpParaVec, fpWCache);
#if defined(WAVE_PARALLAX) && !defined(WATER_LOD_SIMPLIFIED)
    if (isHorizontal && !underwater) {
        // 近岸浅滩、极小掠角与远距大足迹平滑收束视差位移，波面法线仍保持完整幅值。
        float parallaxShore = smoothstep(0.0, WAVE_PARALLAX_SHORE_DEPTH, centerDeep);
        float parallaxFade = smoothstep(WAVE_PARALLAX_ANGLE_LOW, WAVE_PARALLAX_ANGLE_HIGH, abs(viewDirW.y))
                           * (1.0 - smoothstep(WAVE_PARALLAX_FP_LOW, WAVE_PARALLAX_FP_HIGH, waveFpPara))
                           * parallaxShore;
        float ampRaw = waveAmp * WAVE_PARALLAX_AMP_SCALE;
        float ampNorm = ampRaw / (1.0 + ampRaw * 0.65);
        float parallaxHeight = WAVE_PARALLAX_HEIGHT * parallaxFade * ampNorm;
        if (parallaxHeight > 1e-4) {
            float tShift = waterWaveParallaxMarch(worldPos.xz + macroWarp, viewDirW, parallaxHeight,
                                                  packetEnv, fpWCache);
            if (tShift > 0.0) {
                worldPos.xz += tShift * viewDirW.xz;
                // 观察空间深度位移按中心水深限幅，防止浅滩波谷在立体视差下穿底导致水雾归零
                float depthShift = min(tShift, centerDeep * 0.45);
                worldPos.y += depthShift * viewDirW.y;
                float newDist = distWorld + depthShift;
                viewPos *= newDist / max(distWorld, 1e-4);
                distWorld = newDist;
            }
        }
    }
#endif

    // 波面解析法线：水平面沿世界 XZ（叠加大尺度平滑风场扭曲破除重复感），瀑布沿切平面自上而下流淌。
    vec2 waveCoord = isHorizontal
                   ? worldPos.xz
                   : vec2(nonHorizCoord.x, nonHorizCoord.y + frameTimeCounter * WATER_FALL_FLOW_SPEED);
    float surfaceWorldY = worldPos.y;
    float waveResolved;
    float waveCrest;
    vec2 longSlope;
    vec3 waveNormal = waterWaveNormalAniso(waveCoord, macroWarp, waveAmp, capAmp, waveFpPerpVec, waveFpParaVec, packetEnv,
                                           fpWCache, waveResolved, waveCrest, longSlope);
    vec3 normalW;
    vec3 bodyNormal;
    if (isHorizontal) {
        normalW = normalize(faceNormalW + (waveNormal - vec3(0.0, 1.0, 0.0)));
        bodyNormal = normalize(vec3(faceNormalW.x - longSlope.x, faceNormalW.y, faceNormalW.z - longSlope.y));
    } else {
        vec3 faceTanU = normalize(vec3(-faceNormalW.z, 0.0, faceNormalW.x));
        vec3 faceTanV = cross(faceTanU, faceNormalW);
        normalW = normalize(faceTanU * waveNormal.x + faceNormalW * waveNormal.y + faceTanV * waveNormal.z);
        bodyNormal = normalize(faceNormalW - faceTanU * longSlope.x - faceTanV * longSlope.y);
    }

#ifdef DIM_NO_DIRECT_LIGHT
    vec3 directIrradianceLit = vec3(0.0);
#else
    vec3 directIrradianceLit = directLight * (sunVis * skyGate);
#endif

    // 折射采样：以相对几何面的纯波扰动偏移背景快照，并按浅滩水深平滑衰减避免岸边硬切缝。
    // 远景 LOD 水面（WATER_LOD_SIMPLIFIED）折射位移处于亚像素级，直接采样中心背景并省去二次深度守卫与寄存器占用。
#ifdef WATER_LOD_SIMPLIFIED
    vec3 candBgColor = textureLod(gaux1, gl_FragCoord.xy / viewSize, 0.0).rgb;
#else
#if defined(TAAU) || defined(SR_UPSCALE)
    vec2 regionMax = ceil(renderRegionSize()) - 1.5;
#else
    vec2 regionMax = viewSize - 1.5;
#endif
    vec3 perturbV = mat3(gbufferModelView) * normalW - faceNormalView;
    float refractSign = underwater ? 1.0 : -1.0;
    // 折射随水深轻缓展开并在浅岸平滑归零，保持波纹顺滑连贯而不过度扭曲成团。
    float refractDepthScale = smoothstep(0.0, WATER_REFRACTION_DEPTH_FADE, centerDeep)
                            * (0.65 + 0.65 * (centerDeep / (centerDeep + 3.0)));
    // 按实际渲染区域换算像素，径向软限幅避免近景大斜率处出现方形截断。
    vec2 offsetUv = perturbV.xy * (refractSign * WATER_REFRACTION_STRENGTH * refractDepthScale / (distWorld + 0.5));
    vec2 offsetPx = offsetUv * (renderH * WATER_REFRACTION_MAX
                  * inversesqrt(dot(offsetUv, offsetUv) + WATER_REFRACTION_MAX * WATER_REFRACTION_MAX));
    // 并发投机发射折射深度与候选背景色（90%+ 像素通过折射守卫，将两次串行 LGSB 折叠为一次），
    // 并利用下方不依赖水深与背景色的水体光照 ALU 隐藏两者延迟。
    bool doRefract = dot(offsetPx, offsetPx) > WATER_REFRACTION_MIN_OFFSET_SQ;
    vec2 candPx = doRefract ? clamp(gl_FragCoord.xy + offsetPx, vec2(0.5), regionMax) : gl_FragCoord.xy;
    float candBgDepth = doRefract ? texelFetch(depthtex1, ivec2(candPx), 0).r : centerBgDepth;
    vec3 candBgColor = textureLod(gaux1, candPx / viewSize, 0.0).rgb;
#endif

    // 预计算不依赖折射水深的水体基色与散射光照，填满纹理访存延迟窗口。
#ifdef WATER_FOG
    vec3 fogBase = vec3(0.0);
    vec3 fogLit = vec3(0.0);
    if (!underwater) {
        vec3 biomeLin = srgbToLinear(waterColorSrgb);
        biomeLin = mix(vec3(rgbToLuma(biomeLin)), biomeLin, WATER_FOG_BIOME_SAT);
        fogBase = clamp(mix(WATER_FOG_COLOR, biomeLin, WATER_FOG_BIOME_MIX),
                        vec3(0.0), vec3(1.0));
        fogBase = waterRainDesatColor(fogBase);
        // 水体受光跟随前 3 层主浪，细纹留给界面反射与折射（bodyNormal 已提前求好，免 faceTanU/V 跨越存活）。
        float sunNdl = clamp(dot(bodyNormal, lightDirWorld), 0.0, 1.0);
        float sunLift = mix(1.0, sunNdl * sunNdl * sunNdl, WATER_DIFFUSE_STRENGTH);
        float skyCrestShade = mix(WATER_CREST_SKY_MIN, WATER_CREST_SKY_MAX, waveCrest);
        fogLit = waterFogLitColor(fogBase, directIrradianceLit * sunLift, skyAmbient * skyCrestShade,
                                  WATER_FOG_SUN_SCALE, WATER_FOG_SKY_SCALE, WATER_FOG_BRIGHTNESS)
               * clamp(lm.y, 0.0, 1.0);
        // 方块光水体散射：柔和点亮夜晚灯火河道与地下溶洞水潭
        float blockLight = lm.x * lm.x;
        blockLight *= blockLight;
        fogLit += fogBase * TORCHLIGHT_COLOR * (blockLight * WATER_FOG_TORCH_SCALE);
    }
#endif

    // 折射有效性守卫：直接在观察空间沿几何面法线判定背景侧向；仅在极少数拒收边缘像素回退采样中心背景。
    vec3 bgSampleRaw = candBgColor;
    float bgDist = centerBgDist;
#ifndef WATER_LOD_SIMPLIFIED
    if (doRefract) {
        vec2 sampleFullUv = applyInverseJitter(candPx / viewSize, jitterUv);
        bool bgValid = candBgDepth < 1.0;
        vec3 bgViewPos = bgValid ? screenToViewCanonical(sampleFullUv, candBgDepth) : vec3(0.0);
#ifdef LOD_ACTIVE
        bgValid = lodOpaqueBackgroundPosition(candPx, jitterUv, candBgDepth, bgViewPos);
#endif
        float bgDirN = dot(bgViewPos - viewPos, faceNormalView);
        if (!bgValid || (underwater ? bgDirN >= 0.01 : bgDirN <= -0.01)) {
            bgDist = bgValid ? length(bgViewPos) : 1e6;
        } else {
            bgSampleRaw = textureLod(gaux1, gl_FragCoord.xy / viewSize, 0.0).rgb;
        }
    }
#endif

    // 水上视角指数吸收、水体散射与逆光浪尖透光（SSS）（水下雾由 composite_fog 整屏结算）。
    float deep = max(bgDist - distWorld, 0.0);
    vec3 color;
#ifdef WATER_FOG
    if (!underwater) {

        vec3 transmit = exp(-(vec3(1.0) - fogBase) * deep * WATER_FOG_TRANSMIT);
        float mistFactor = 1.0 - exp(-deep / WATER_MIST_VISIBILITY);

        // 逆光穿过浪脊，保留侧向散射；日出时按入水能量收束（滑块为 0 时直接跳过）。
        vec3 sssAdd = vec3(0.0);
        if (WATER_SSS_STRENGTH > 0.0) {
            float sunCos = clamp(lightDirWorld.y, 0.0, 1.0);
            float sunOmc = 1.0 - sunCos;
            float sunOmc2 = sunOmc * sunOmc;
            float sunEnter = sunCos * (1.0 - (WATER_F0 + (1.0 - WATER_F0) * (sunOmc2 * sunOmc2 * sunOmc)));
            vec3 normalSlope = bodyNormal - faceNormalW * dot(bodyNormal, faceNormalW);
            vec3 sssLight = normalize(vec3(lightDirWorld.x, lightDirWorld.y * WATER_SSS_SUN_Y_SCALE, lightDirWorld.z));
            vec3 sssDir = normalize(sssLight - normalSlope * WATER_SSS_DISTORT);
            float sssCos = clamp(dot(viewDirW, sssDir), -1.0, 1.0);
            float sssPhase = mix(0.72, waterUwPhaseHG(sssCos, WATER_SSS_PHASE_G), 0.58);
            float sssGrazing = 1.0 - smoothstep(0.24, 0.85, abs(viewDirW.y));
            // 浪高只限定透光区域，局部坡面须同时朝向视点、背向光源。
            vec3 shoulder = mix(normalSlope, normalW - faceNormalW * dot(normalW, faceNormalW), 0.35);
            float frontSlope = smoothstep(0.0, 0.13, dot(shoulder, -viewDirW));
            float backLight = smoothstep(0.0, 0.09, -dot(shoulder, lightDirWorld));
            float sssWave = smoothstep(0.22, 0.72, waveCrest) * frontSlope * backLight * waveResolved;
            float sssDepth = smoothstep(0.25, 2.0, deep);
            vec3 sssTint = mix(fogBase, vec3(0.12, 0.64, 0.88), 0.35);
            vec3 sssDirect = mix(vec3(rgbToLuma(directIrradianceLit)), directIrradianceLit, 0.35);
            sssAdd = sssTint * sssDirect * (sunEnter * sssPhase * sssGrazing * sssWave
                   * sssDepth * (WATER_SSS_BASE_SCALE * WATER_SSS_STRENGTH) * clamp(lm.y, 0.0, 1.0));
        }

        // 此时消费已就绪的 bgSampleRaw，完成吸收、散射与 SSS 合成
        color = mix(bgSampleRaw * (bgDecode * transmit), fogLit, mistFactor) + sssAdd;
    } else {
        color = bgSampleRaw * bgDecode;
    }
#else
    color = bgSampleRaw * bgDecode;
#endif

    // 反射与 Fresnel 法线分离：反射射线执行背坡自遮挡压限防穿地，Fresnel 部分跟随压限以减轻掠角白带，同时保留波前/波背明暗对比。
    vec3 reflNormalW = normalW;
    vec3 fresnelNormalW = normalW;
    if (underwater) {
        float uwFlat = mix(WATER_UW_NORMAL_GRAZING, 1.0, smoothstep(0.08, 0.48, ndotv));
        reflNormalW = normalize(mix(faceNormalW, normalW, uwFlat));
        fresnelNormalW = reflNormalW;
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
            // 远距纵向足迹较大时轻微柔化纵向反射倾角并保留高下限，稳住地平线的同时保持中远景波面明暗层次。
            float paraT = clamp((waveFpPara - WAVE_REFL_PARA_FILTER_LOW) * WAVE_REFL_PARA_INV_SPAN, 0.0, 1.0);
            float paraSoft = mix(1.0, WAVE_REFL_PARA_FLOOR, paraT * paraT * (3.0 - 2.0 * paraT));
            float reflParaDamp = mix(1.0, paraSoft, viewTanLen);
            nParaRefl *= reflParaDamp;
            reflNormalW = normalize(faceNormalW * max(nDotFace, 1e-3) + nPerp + viewTan * nParaRefl);
            fresnelNormalW = normalize(faceNormalW * max(nDotFace, 1e-3) + nPerp
                                     + viewTan * mix(nPara, nParaRefl, 0.65));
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
    float fresnel = waterFresnel(viewDirW, fresnelNormalW, underwater);
    bool lutValid = skyLutValid > 0.5;

    vec3 reflColor = vec3(0.0);
    vec2 hitUv;
    float ssrConfidence = 0.0;
    float hitDepth;
    vec3 hitViewPos;
    bool ssrHit = false;
    // 远水边界雾区域即将被 composite_fog 雾化为天空色，平滑淡出并跳过 SSR；极低反射率同步直走回退。
    float ssrFarFade = 1.0;
#ifdef BOUNDARY_FOG
    if (!underwater) {
        float bDist = boundaryFogDistance();
        ssrFarFade = 1.0 - smoothstep(bDist * WATER_SSR_FAR_FADE_START, bDist * WATER_SSR_FAR_FADE_END, distWorld);
    }
#endif
    if (fresnel > WATER_SSR_MIN_FRESNEL && ssrFarFade > 0.0) {
        ssrHit = waterSSR(viewPos, reflDirV, distWorld, faceNormalView, jitterUv,
                          hitUv, ssrConfidence, hitDepth, hitViewPos);
        if (ssrHit) {
            ssrConfidence *= smoothstep(WATER_SSR_MIN_FRESNEL, WATER_SSR_FRESNEL_FADE, fresnel) * ssrFarFade;
            if (ssrConfidence <= 0.0) ssrHit = false;
        }
    }
    if (ssrHit) {
        reflColor = textureLod(gaux1, hitUv, 0.0).rgb * bgDecode;
        waterReflectionHitFog(reflColor, viewPos, distWorld, surfaceWorldY, hitViewPos, lm,
                              sunDirWorld, moonDirWorld, lightDirWorld, horizon, lutValid,
                              directIrradianceLit, skyAmbient);
    }

    // 远景未解析波谱由能量守恒微表面波光接管，同步温和压低天空硬圆盘防离散爆闪。
    float skyDiskResolve = waveResolved * waveResolved;
    float skyDiskScale = mix(0.16, 0.84, skyDiskResolve);
#ifndef DIM_NO_ATMOSPHERE
    // 晴朗晨昏低日角水面波光随太阳抬升同步天空 lowSun 退场，镜中日盘压暗已由 waterReflectedCelestialDisk 统一对齐主天空。
    float dawn = clearDawnWeight() * smoothstep(0.0, 0.018, sunDirWorld.y)
               * dawnLowSunWeight(sunDirWorld.y);
#endif
    float skyCelestialVis = 1.0;
    if (!ssrHit || ssrConfidence < 1.0) {
        vec3 fallbackColor;
        if (underwater) {
            // 水下 TIR 射线朝向水下深处：直接回退至同源水下散射雾色并叠加向下深海渐变，与 SSR 倒影无缝衔接。
#ifdef WATER_FOG
            fallbackColor = waterUnderwaterFogColor(reflDirW, lightDirWorld, directLight, skyAmbient);
#else
            fallbackColor = skyAmbient * 0.008;
#endif
            float downShade = mix(1.0, WATER_UW_REFL_DOWN_DIM, smoothstep(0.0, 0.75, -reflDirW.y));
            fallbackColor *= downShade;
            skyCelestialVis = 0.0;
        } else {
            // 按天光门压暗洞窟/室内水面天空回退，门值为零时跳过整链求值。
            float skyReflGate = pow(remapSaturate(lm.y, WATER_REFL_SKY_GATE_LOW, 1.0, 0.0, 1.0),
                                    WATER_REFL_SKY_GATE_GAMMA);
            if (skyReflGate > 0.0) {
                fallbackColor = waterSkyReflectionDetailed(reflDirW, sunDirWorld, moonDirWorld, horizon, lutValid,
                                                           sunDiskTrans, moonDiskTrans, sunVis * skyGate,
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

    // 开阔天空反射路径的能量守恒微表面波光：SSR 命中物体时随 (1 - ssrConfidence) 平滑隐去，避免太阳波光穿透山体/建筑倒影。
    if (!underwater && ssrConfidence < 1.0) {
        float glintOpenWeight = (1.0 - skyDiskResolve * 0.75) * skyCelestialVis;
        float glintPathWeight = glintOpenWeight * (1.0 - ssrConfidence);
        float lmGate = remapSaturate(lm.y, 0.5, 1.0, 0.0, 1.0);
        float glintGate = glintPathWeight * lmGate * fresnel * WATER_GLINT_BRIGHTNESS;
        if (glintGate > 1e-4) {
            float slopeScale = waveAmp * WATER_GLINT_ROUGHNESS_SCALE;
            float filteredVar = max(1.0 - waveResolved, 0.0) * slopeScale * slopeScale;
            float baseAlpha2 = 2.0 / (WATER_GLINT_EXP + 2.0);
            float effExp = max(2.0 / (baseAlpha2 + filteredVar) - 2.0, WATER_GLINT_EXP_MIN);
            float glintNorm = (effExp + 2.0) / (WATER_GLINT_EXP + 2.0);
            float glint = pow(clamp(dot(reflDirW, lightDirWorld), 0.0, 1.0), effExp) * glintNorm;
            vec3 sparkle = directIrradianceLit * glint;
#ifndef DIM_NO_ATMOSPHERE
            // 掠角反射时波面斜率主要在仰角方向拉长太阳倒影；随太阳抬升由暖金平滑回归物理直射色。
            if (dawn > 0.0) {
                float across = reflDirW.x * sunDirWorld.z - reflDirW.z * sunDirWorld.x;
                float along = reflDirW.y - sunDirWorld.y;
                float width = 0.00036 + 0.020 * filteredVar;
                float streak = exp2(-across * across / width - along * along * 29.0)
                             * smoothstep(0.80, 0.98, dot(reflDirW.xz, sunDirWorld.xz));
                float energy = rgbToLuma(directIrradianceLit);
                vec3 sunChroma = directIrradianceLit / max(energy, 1e-5);
                vec3 dawnTint = mix(mix(SKY_DAWN_AMBER, SKY_DAWN_CORE, 0.55), sunChroma,
                                    smoothstep(0.02, 0.09, sunDirWorld.y));
                sparkle = mix(sparkle, dawnTint * energy * (0.98 * streak + 0.045 * glint), dawn);
            }
#endif
            color += sparkle * glintGate;
        }
    }
    return color;
}

#endif

#endif
