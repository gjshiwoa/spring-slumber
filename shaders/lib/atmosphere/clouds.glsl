// 双层解析云：下层 2.5D 立体积云（包络步进 + 收敛表面细节雕刻 + 三级定向光）与上层高空鱼鳞/扭曲羽毛卷云
// noisetex 通道：R 积云骨架/柔绒羽丝基、G 棉絮细节、B 紧致鱼鳞细胞侵蚀场、A 宏观天气与旋度势场（全部显式 textureLod 0）
// 依赖：constants.glsl、uniforms.glsl、utils/noise.glsl、post/bloom.glsl、atmosphere.glsl（仅片段阶段）
#ifndef LIB_CLOUDS_GLSL
#define LIB_CLOUDS_GLSL

#ifdef CLOUDS_2D

#ifdef STAGE_FRAGMENT

// 射线-球求交（球心在原点），返回 (近根, 远根)，无交返回 vec2(-1.0)
vec2 cloudRaySphere(vec3 origin, vec3 dir, float radius) {
    float b = dot(origin, dir);
    float c = dot(origin, origin) - radius * radius;
    float disc = b * b - c;
    if (disc < 0.0) return vec2(-1.0);
    float sq = sqrt(disc);
    return vec2(-b - sq, -b + sq);
}

// 宏观天气场求值：输出局部覆盖率与低频气流弯曲
void cloudMacroEval(vec2 baseUv, float driftMacro, out float localCov, out vec2 flowBend) {
    vec4 macro = textureLod(noisetex, baseUv * CLOUDS_2D_MACRO_SCALE + vec2(driftMacro, 0.0), 0.0);
    flowBend = (macro.ar - vec2(0.54, 0.48)) * CLOUDS_2D_FLOW_WARP;
    float cov = mix(CLOUDS_2D_COVERAGE + CLOUDS_2D_COVERAGE_COMP, CLOUDS_2D_COVERAGE_RAIN, rainStrength);
    float weather = mix(macro.a, macro.r, 0.24);
    float clusterAmp = mix(CLOUDS_2D_WEATHER_CONTRAST, 0.06, rainStrength);
    localCov = clamp(cov + (weather - 0.5) * clusterAmp, 0.05, 0.995);
}

// 中尺度各向同性涡旋扭曲场（作用在云体可见尺度上，弯曲云团轮廓与云臂，雨天收敛）
vec2 cloudSwirlWarp(vec2 baseUv, float driftWarp) {
    vec2 warpUv = (CLOUDS_2D_WARP_ROT * baseUv) * CLOUDS_2D_WARP_SCALE + vec2(driftWarp, 0.0);
    vec4 ws = textureLod(noisetex, warpUv, 0.0);
    float angle = (ws.a - 0.54) * 3.8;
    float amp = mix(0.65, 1.0, ws.r) * CLOUDS_2D_SWIRL_WARP * mix(1.0, 0.45, rainStrength);
    return vec2(cos(angle), sin(angle)) * amp;
}

// 积云低频基础骨架密度 [0, 1]
float cloudBaseDensity(vec2 baseUv, float driftBase, float localCov, vec2 totalBend, float detailMix) {
    vec4 baseSample = textureLod(noisetex, baseUv + vec2(driftBase, 0.0) + totalBend, 0.0);
    float baseNoise = mix(baseSample.r, baseSample.g, detailMix);
    float threshold = 1.0 - localCov;
    return clamp((baseNoise - threshold) / max(localCov, 1e-4), 0.0, 1.0);
}

// 云形状场生成（供 deferred_cloud_field 逐纹素写入）
float cloudFieldShape(vec2 p) {
    vec2 baseUv = (CLOUDS_2D_WIND_ROT * p) * CLOUDS_2D_UV_SCALE;
    float t = frameTimeCounter * CLOUDS_2D_SPEED;
    float localCov;
    vec2 flowBend;
    cloudMacroEval(baseUv, fract(t * 0.45), localCov, flowBend);
    float baseShape = cloudBaseDensity(baseUv, fract(t), localCov, flowBend, 0.16);
    return smoothstep(0.0, 1.0, baseShape);
}

// 采样 colortex1 云形状场（用于宏观太阳遮挡探针；cloudFieldUvRect 为顶点预计算的归一化矩形）
float sampleCloudField(vec2 worldXz, vec4 cloudFieldUvRect) {
    vec2 local = (worldXz - cameraPosition.xz) / CLOUDS_2D_FIELD_WORLD + 0.5;
    return textureLod(colortex1, cloudFieldUvRect.xy + local * cloudFieldUvRect.zw, 0.0).r;
}

// 积云高度剖面：平底凝结面 + 隆起云冠，雨天压平为层积云
float cloudHeightProfile(float h, float baseShape, float rain) {
    // 浅云的凝结面略高，厚云瓣向下伸展。雨天恢复较平的云底。
    float baseLift = (1.0 - smoothstep(0.12, 0.68, baseShape)) * (1.0 - rain) * 0.085;
    float baseRise = smoothstep(baseLift, baseLift + 0.12, h);
    // mix(x, sqrt(x), 0.76) 逼近 x^0.62（[0,1] 误差 < 0.017），省去 log2/exp2 双 SFU 开销
    float fairTop = mix(0.18, 1.0, mix(baseShape, sqrt(max(baseShape, 0.0)), 0.76));
    float rainTop = mix(0.52, 0.72, baseShape);
    float topCap = mix(fairTop, rainTop, rain);
    float topFade = 1.0 - smoothstep(topCap * 0.56, topCap, h);
    return baseRise * topFade;
}

// 由预采样的 noisetex 纹素计算单步平滑包络密度（配合 2-way 并发预取使用）
float cloudEnvelopeFromSample(vec4 baseSample, float h, float localCov, float rain, out float outBase) {
    // 在步进和向阳探针中使用相同的团块，让云隙也能透光。
    float tower = smoothstep(0.12, 0.70, h);
    float detailMix = mix(0.16 + 0.09 * tower, 0.14 + 0.035 * tower, rain);
    float baseNoise = mix(baseSample.r, baseSample.g, detailMix);
    baseNoise += (0.085 + 0.065 * tower) * (baseSample.g - 0.56) * (1.0 - rain);
    float threshold = 1.0 - localCov;
    outBase = clamp((baseNoise - threshold) / max(localCov, 1e-4), 0.0, 1.0);
    // 雨天层积云铺展填补云隙，同时保留低频厚薄层次
    outBase = mix(outBase, mix(0.42, 1.0, outBase), rain);
    return outBase * cloudHeightProfile(h, outBase, rain);
}

// 平滑 3D 包络单步密度（骨架 + 随高度增强的涡旋扭曲 + 高度剖面）
float cloudEnvelopeDensity(vec2 baseUv, float h, float driftBase, float localCov,
                           vec2 flowBend, vec2 swirlBend, float rain, out float outBase) {
    vec2 shearUv = baseUv + vec2(h * CLOUDS_2D_SHEAR + driftBase, 0.0);
    vec2 totalBend = flowBend + swirlBend * (1.0 + (h - 0.35) * 0.30);
    vec4 baseSample = textureLod(noisetex, shearUv + totalBend, 0.0);
    return cloudEnvelopeFromSample(baseSample, h, localCov, rain, outBase);
}

// 归一化 Henyey-Greenstein 相位（球面均值 = 1）
float cloudHGPhase(float mu, float g) {
    float g2 = g * g;
    float denom = max(1.0 + g2 - 2.0 * g * mu, 1e-3);
    return (1.0 - g2) / (denom * sqrt(denom));
}

// 宽双瓣基础相位（前向截顶防近太阳过曝）
float cloudDualPhase(float mu) {
    float fwd = min(cloudHGPhase(mu, CLOUDS_2D_PHASE_G1), 2.4);
    float back = cloudHGPhase(mu, CLOUDS_2D_PHASE_G2);
    return mix(back, fwd, CLOUDS_2D_PHASE_FWD_W);
}

// 仅在日盘周围约 17 度内收紧明暗交界，散射仍沿用较宽的逆光范围。
float cloudSunContrast(float mu) {
    return smoothstep(0.955, 1.0, mu);
}

// 近处云瓣和地平线云带共享同一晨光响应与天空补光。
vec3 cloudDawnLight(vec3 skyAmbient, float ambLuma, float skyLuma, float mu,
                    float beam, float edge, float rimMask, float ao) {
    float facing = mix(1.0 / (1.0 + 5.0 * max(1.0 - mu, 0.0)), twilightSunward(mu), 0.36);
    vec3 gold = mix(SKY_DAWN_AMBER, SKY_DAWN_CORE, 0.75 + 0.24 * edge);
    gold = mix(vec3(1.0), gold, 0.62 + 0.38 * facing);
    // 按局部天空亮度软限幅薄边前向相峰，防止亮边过曝
    float rim = max(beam, 0.0) * (0.145 + (0.36 + 0.58 * facing) * edge);
    float limit = skyLuma * (3.2 + 4.8 * facing);
    vec3 lit = gold * (rim * limit / (limit + rim) + skyLuma * facing * edge * 0.52);
    // 太阳升离地平薄雾前，下层云带保持漫射天光主导
    float sunrise = smoothstep(0.006, 0.030, dawnPhase());
    float reach = mix(0.025, 1.0, sunrise) + (0.06 + 0.24 * rimMask) * edge * (1.0 - sunrise);
    vec3 fill = mix(skyAmbient, vec3(ambLuma), 0.80) * mix(0.55, 1.0, sunrise);
    fill *= mix(vec3(0.89, 0.91, 1.12), vec3(1.20, 0.87, 0.79), facing * (1.0 - sunrise));
    // 云底接收冷天光，受光薄边从侧向玫瑰色过渡到向阳侧的琥珀色。
    float scatter = skyLuma * ambLuma / max(ambLuma + 0.35 * skyLuma, 1e-5);
    vec3 rimTint = mix(vec3(1.50, 0.67, 0.58), vec3(2.18, 0.86, 0.23), facing);
    float rimWeight = edge * (0.48 + 1.12 * facing) * (1.0 - 0.72 * sunrise);
    return lit * reach + fill * ao + rimTint * (scatter * rimWeight);
}

// 积云着色：短/中/宏观三级太阳定向光、双阶散射、窄 Mie 金边与天光环境；outShadowFactor 输出暗部权重
vec3 cloudShadeCumulus(vec2 hitWorldXz, vec2 surfBaseUv, float avgH, float coreThick, float fluff, float detailSlope, float detailFade,
                       float lobe, float viewOpacity, float dawn, float driftBase, float localCov, vec2 flowBend, vec2 swirlBend,
                       float cloudRadius, float layerThickness, vec3 dirWorld, vec3 sunDirWorld, vec3 lightDirWorld,
                       vec3 directIrradiance, vec3 cloudTransmittance, vec3 skyAmbient, vec3 skyColor,
                       vec4 cloudFieldUvRect, bool highQuality, out float outShadowFactor) {
    // 限制高太阳角下的探针爬升斜率，保持云冠立体感
    float sunSlopeNear = clamp(lightDirWorld.y * 0.52, 0.08, 0.44);
    float sunSlopeFar  = clamp(lightDirWorld.y * 0.65, 0.08, 0.58);
    float invThickness = 1.0 / max(layerThickness, 1.0);
    float sunTau = 0.0;
    float domeSlope = 0.0;

    // 预旋转太阳水平步进向量，短/中距探针复用同一单位 UV 增量
    vec2 sunUvPerMeter = (CLOUDS_2D_WIND_ROT * lightDirWorld.xz) * (CLOUDS_2D_UV_SCALE / cloudRadius);

    // 1) 短距定向探针并顺带提取云冠朝向梯度；2) 中距自遮蔽与 3) 宏观云场阴影（高精度路径并发取样）
    float hNear = avgH + CLOUDS_2D_SUN_STEP_NEAR * sunSlopeNear * invThickness;
    if (highQuality) {
        float hFar   = avgH + CLOUDS_2D_SUN_STEP_FAR * sunSlopeFar * invThickness;
        float hMacro = avgH + CLOUDS_2D_LIGHT_DRIFT  * sunSlopeFar * invThickness;
        bool doNear  = hNear  < 0.99;
        bool doFar   = hFar   < 0.99;
        bool doMacro = hMacro < 1.15;

        vec4 nearSample = vec4(0.0);
        vec4 farSample  = vec4(0.0);
        float macroOcc  = 0.0;
        if (doNear) {
            vec2 uvNear = surfBaseUv + sunUvPerMeter * CLOUDS_2D_SUN_STEP_NEAR
                        + vec2(hNear * CLOUDS_2D_SHEAR + driftBase, 0.0)
                        + flowBend + swirlBend * (1.0 + (hNear - 0.35) * 0.30);
            nearSample = textureLod(noisetex, uvNear, 0.0);
        }
        if (doFar) {
            vec2 uvFar = surfBaseUv + sunUvPerMeter * CLOUDS_2D_SUN_STEP_FAR
                       + vec2(hFar * CLOUDS_2D_SHEAR + driftBase, 0.0)
                       + flowBend + swirlBend * (0.60 * (1.0 + (hFar - 0.35) * 0.30));
            farSample = textureLod(noisetex, uvFar, 0.0);
        }
        if (doMacro) {
            macroOcc = sampleCloudField(hitWorldXz + lightDirWorld.xz * CLOUDS_2D_LIGHT_DRIFT, cloudFieldUvRect);
        }

        if (doNear) {
            float nearBase;
            float nearEnv = cloudEnvelopeFromSample(nearSample, hNear, localCov, rainStrength, nearBase);
            sunTau += nearEnv * 0.68;
            // 云冠上方的探针已离开云体，平滑卸掉坡度项。
            domeSlope = clamp((coreThick - nearBase) * 0.94, -0.26, 0.32)
                      * (1.0 - smoothstep(0.70, 0.99, hNear));
        }
        if (doFar) {
            float farBase;
            float farEnv = cloudEnvelopeFromSample(farSample, hFar, localCov, rainStrength, farBase);
            sunTau += farEnv * 0.58;
        }
        if (doMacro) {
            float macroWeight = 1.0 - smoothstep(0.25, 1.15, hMacro);
            sunTau += macroOcc * (0.44 * macroWeight);
        }
    } else {
        if (hNear < 0.99) {
            vec2 uvNear = surfBaseUv + sunUvPerMeter * CLOUDS_2D_SUN_STEP_NEAR;
            float nearBase;
            float nearEnv = cloudEnvelopeDensity(uvNear, hNear, driftBase, localCov, flowBend, swirlBend,
                                                 rainStrength, nearBase);
            sunTau += nearEnv * 0.68;
            domeSlope = clamp((coreThick - nearBase) * 0.94, -0.26, 0.32)
                      * (1.0 - smoothstep(0.70, 0.99, hNear));
        }
        sunTau += coreThick * (1.0 - avgH) * 0.56;
    }

    float hClamped = clamp(avgH, 0.0, 1.0);
    sunTau += coreThick * (1.0 - hClamped) * 0.54;

    // 光学深度仅由体积包络与大尺度云冠决定；雨天阳光经厚云漫射，显著柔化自遮蔽与高频噪声暗斑
    float rainSoft = mix(1.0, 0.44, rainStrength);
    float rainDetail = 1.0 - 0.85 * rainStrength;
    float tau = max(sunTau * (CLOUDS_2D_SUN_OPTICAL_SCALE * rainSoft) - domeSlope * (0.48 * rainSoft), 0.0);
    float mu = dot(dirWorld, lightDirWorld);
    float phase = cloudDualPhase(mu);

    // 逐阶减弱消光与方向性，用视线方向的厚度限制薄边散射。
    float puff = (fluff - 0.56) * detailFade * rainDetail;
    tau = max(0.0, tau + 0.24 * puff - 0.46 * detailSlope * rainDetail);
    float beer1 = exp(-tau);
    float beer2 = exp(-tau * 0.42);
    float beer3 = exp(-tau * 0.14);
    float scatter = beer2 * mix(1.0, phase, 0.28) * 0.35 + beer3 * 0.19;
    float crown = smoothstep(0.12, 0.58, hClamped + 0.12 * puff);
    float crownLift = mix(mix(0.74, 1.09, crown), mix(0.94, 1.08, crown), rainStrength);
    float slopeLit = 1.0 + domeSlope * (0.36 * rainSoft) + detailSlope * (0.26 * rainDetail);
    // 斜视时薄云也会积累到不透明。用局部密度和高度区分浅层与隆起的云冠。
    float body = smoothstep(0.14, 0.68, coreThick + 0.10 * puff);
    float relief = smoothstep(0.14, 0.49, hClamped + 0.24 * domeSlope + 0.08 * detailSlope);
    float exposed = relief * smoothstep(0.10, 0.85, beer1) * mix(0.44, 1.0, body);
    float sunlight = smoothstep(0.13, 0.76, 0.32 * body + 0.56 * exposed + 0.12 * viewOpacity);
    float shade = 0.5 * (1.0 - sunlight) * (1.0 - rainStrength);
    float powder = 1.0 - 0.78 * shade;
    // 云腹主要由散射光和天光照亮，保留云瓣朝向与相邻凹陷的明暗差。
    float interior = (1.0 - 0.94 * beer1) * rainDetail;
    float bounce = 1.0 + interior * (1.22 * detailSlope + 0.76 * lobe);
    float directScatter = (beer1 * phase * 0.66 * slopeLit + scatter * mix(0.50, 1.0, viewOpacity) * bounce)
                        * crownLift * powder;
    vec3 directLight = directIrradiance * cloudTransmittance * (directScatter * CLOUDS_2D_DIRECT_SCALE);

    // 窄 Mie 前向金边项（随细部棉絮呈现柔和亮边起伏）
    // 软化前向相位峰，保留太阳中心到云边的角度梯度。
    float forward = cloudHGPhase(mu, CLOUDS_2D_SILVER_G);
    float silverPhase = forward / (1.0 + 0.032 * forward);
    float backlight = smoothstep(0.90, 1.0, mu);
    float rimDetail = mix(1.0, mix(0.84, 1.20, fluff), detailFade);
    float rimTransmit = beer1 * mix(1.24, 0.24, coreThick) * rimDetail
                      * mix(powder, 1.0, backlight)
                      * mix(1.0, 1.22 - 1.12 * viewOpacity, backlight);
    float silverEnergy = silverPhase * rimTransmit * CLOUDS_2D_SILVER_STRENGTH * (1.0 - 0.75 * rainStrength);
    vec3 silverGlow = directIrradiance * cloudTransmittance * vec3(1.07, 0.99, 0.87) * silverEnergy;

    float rimSuppress = clamp(silverEnergy * 0.85, 0.0, 1.0);
    outShadowFactor = clamp((1.0 - beer1 * 0.85) * (1.0 - hClamped * 0.38) * (1.0 - rimSuppress), 0.0, 1.0);

    // 高度天光 AO（雨天柔化底面暗度并抬升漫射天光，使阴云亮度与边界雾自然衔接），并吸收背景天色色度
    float rainAmbLift = mix(1.0, 1.65, rainStrength);
    float puffAO = mix(1.0, mix(0.91, 1.06, fluff), detailFade * 0.80 * rainDetail);
    float heightAO = mix(mix(0.60, 0.86, rainStrength), 0.98, hClamped)
                   * (1.0 - mix(0.12, 0.05, rainStrength) * coreThick * (1.0 - hClamped))
                   * puffAO * (1.0 - 0.36 * shade)
                   * (1.0 + interior * (0.64 * lobe + 0.36 * detailSlope));
    float ambLuma = max(dot(skyAmbient, vec3(0.2126, 0.7152, 0.0722)), 1e-4);
    float skyLuma = max(dot(skyColor,   vec3(0.2126, 0.7152, 0.0722)), 1e-4);
    vec3 skyTintedAmb = skyColor * (ambLuma / skyLuma);
    vec3 localAmbient = mix(skyAmbient, skyTintedAmb, 0.78);
    vec3 ambientLight = localAmbient * (heightAO * CLOUDS_2D_AMBIENT_SCALE * rainAmbLift);

    // 日盘附近以向光坡度和透射率收紧明暗交界，厚云腹保留自遮蔽。
    float solar = smoothstep(0.0, 0.012, dawnPhase());
    float hardLight = cloudSunContrast(mu);
    float contrast = hardLight * solar * (1.0 - rainStrength);
    float scatterWeight = backlight * solar * (1.0 - rainStrength);
    float facet = smoothstep(0.32, 0.64, beer1 + 0.55 * domeSlope + 0.72 * detailSlope
                                        + 0.23 * lobe - 0.24 * body * viewOpacity);
    // 直射光保留云瓣的明暗交界，银边随透光厚度和向光坡度渐变。
    float thin = 1.0 - viewOpacity * mix(0.48, 1.0, coreThick);
    float sunward = smoothstep(-0.20, 0.32, domeSlope + 0.62 * detailSlope);
    directLight *= mix(1.0, 0.66 + 0.56 * facet, contrast);
    ambientLight *= 1.0 - 0.10 * contrast * (1.0 - facet);
    silverGlow *= mix(1.0, 0.40 + thin * (0.34 + 0.64 * sunward), scatterWeight);
    // 日盘周围的薄云由多次散射补亮，厚云内部仍遮挡日光。
    float diffusion = scatterWeight * thin * beer2 / (1.0 + 110.0 * max(1.0 - mu, 0.0));
    directLight += directIrradiance * cloudTransmittance * (0.23 * diffusion);

    // 掠角日光仅照亮外露云瓣，致密云底保留在天空漫射中
    if (dawn > 0.0) {
        float face = clamp(0.68 * beer1 + 0.44 * detailSlope + 0.20 * lobe + 0.64 * domeSlope, 0.0, 1.0);
        float edge = face * (1.0 - 0.60 * body * viewOpacity);
        edge = mix(edge, smoothstep(0.22, 0.65, edge), contrast);
        float beam = dot(directLight + 0.38 * silverGlow, vec3(0.2126, 0.7152, 0.0722));
        float ao = mix(heightAO, 0.85, 0.28) * (1.10 - 0.14 * body)
                 * (1.0 - 0.22 * contrast * (1.0 - facet));
        float dawnMu = dot(dirWorld, sunDirWorld);
        float sunEdge = edge * (0.45 + 0.55 * thin) * (0.56 + 0.44 * sunward);
        sunEdge += (1.0 - sunEdge) * (1.0 - viewOpacity) * (0.28 + 0.64 * sunward) * beer2;
        ao *= 1.0 - 0.16 * body * viewOpacity * (1.0 - exposed);
        vec3 morning = cloudDawnLight(skyAmbient, ambLuma, skyLuma, dawnMu, beam, sunEdge, cloudSunContrast(dawnMu) * facet, ao);
        directLight = mix(directLight, morning, dawn);
        silverGlow *= 1.0 - dawn;
        ambientLight *= 1.0 - dawn;
    }

    // 昼夜窗口外调制云瓣明暗对比与夜空冷蓝基调
    vec2 cycle = skyDayNightWeights();
    float litEdge = thin * (0.40 + 0.60 * sunward) * beer2;
    float coreShade = body * viewOpacity * (1.0 - exposed);
    directLight *= 1.0 + cycle.x * (0.21 * litEdge - 0.22 * coreShade)
                       - cycle.y * (0.44 + 0.20 * coreShade - 0.38 * backlight * litEdge);
    ambientLight *= mix(vec3(1.0), vec3(0.80, 0.92, 1.06), cycle.x * coreShade);
    ambientLight *= mix(vec3(1.0), vec3(0.42, 0.55, 0.74), cycle.y);
    silverGlow *= mix(vec3(1.0), vec3(0.64, 0.85, 1.16), cycle.y);
    // 雨天补偿晴天偏低的 BRIGHTNESS_BASE 与直射衰减，使阴云亮度与地平线雨雾齐平
    float rainBrightLift = mix(1.0, 1.48, rainStrength);
    return (directLight + silverGlow + ambientLight) * (CLOUDS_2D_BRIGHTNESS * CLOUDS_2D_BRIGHTNESS_BASE * rainBrightLift);
}

// 由 noisetex.a（极低频平滑场）3-tap 有限差分求无散度 2D 旋度流场，同时附带中心纹素 B 通道（紧致鱼鳞细胞微扰）
vec3 cloudCirrusCurl(vec2 uv) {
    const float du = 32.0 / 512.0;
    vec4 s0 = textureLod(noisetex, uv, 0.0);
    float dx = textureLod(noisetex, uv + vec2(du, 0.0), 0.0).a - s0.a;
    float dy = textureLod(noisetex, uv + vec2(0.0, du), 0.0).a - s0.a;
    return vec3(dy * 1.15, -dx * 1.15, s0.b - 0.5);
}

// 由 noisetex.rg 各向异性拉伸合成柔绒卷云与羽丝，对齐原拉丝噪声频谱与分布
float cloudCirrusSilk(vec2 uv) {
    vec2 rg = textureLod(noisetex, uv * vec2(0.95, 2.75), 0.0).rg;
    return clamp(0.504 + (mix(rg.r, rg.g, 0.10) - 0.485), 0.0, 1.0);
}

// 高空薄云：同一风场内的波状卷积云与钩状卷云。
vec4 cloudEvalCirrus(vec3 origin, vec3 dirWorld, vec2 earthHit, vec3 sunDirWorld, vec3 lightDirWorld,
                     vec3 directIrradiance, vec3 cloudTransmittance, vec3 skyAmbient,
                     vec3 skyColor, bool highQuality, float dawn, out float lenToCirrus) {
    lenToCirrus = -1.0;
    float rainGate = 1.0 - smoothstep(0.10, 0.85, rainStrength);
    float radius = EARTH_RADIUS + CLOUDS_2D_CIRRUS_HEIGHT;
    if (rainGate <= 1e-3 || (origin.y < radius && earthHit.x > 0.0)) return vec4(0.0);

    vec2 hit = cloudRaySphere(origin, dirWorld, radius);
    lenToCirrus = origin.y < radius ? hit.y : hit.x;
    if (lenToCirrus < 0.0 || lenToCirrus >= CLOUDS_2D_CIRRUS_FAR_END
     || (earthHit.x > 0.0 && earthHit.x < lenToCirrus)) return vec4(0.0);

    // 在世界坐标平移后再缩放，避免不同频段独立取 fract 时拉断羽丝。
    vec2 p = CLOUDS_2D_WIND_ROT * (cameraPosition.xz + dirWorld.xz * lenToCirrus);
    p.x += frameTimeCounter * CLOUDS_2D_SPEED * 12500.0;
    p /= 1.18;
    vec4 weather = textureLod(noisetex, p / CLOUDS_2D_CIRRUS_BAND_SIZE + vec2(0.22, 0.14), 0.0);
    float cover = (CLOUDS_2D_COVERAGE - 0.55) * 0.65;
    float bank = smoothstep(0.54, 0.91, dot(weather.ar, vec2(0.70, 0.30)) + cover - 0.028 * dawn);
    vec2 cycle = skyDayNightWeights();
    float firstLight = dawn * (1.0 - smoothstep(0.03, 0.13, sunDirWorld.y));
    vec4 plumeSample = textureLod(noisetex, p / vec2(120000.0, 42000.0) + vec2(0.61, 0.37), 0.0);
    float weatherPlume = clamp((mix(plumeSample.a, plumeSample.r, 0.35) - 0.516) * 1.42 + 0.415, 0.0, 1.0);
    float plume = smoothstep(0.43, 0.86, weatherPlume + cover + 0.24 * firstLight) * (1.0 - bank);
    if (bank + plume < 0.01) return vec4(0.0);

    float detail = 1.0 - smoothstep(CLOUDS_2D_CIRRUS_DETAIL_START, CLOUDS_2D_CIRRUS_DETAIL_END, lenToCirrus);
    vec2 flow = detail > 0.05
        ? cloudCirrusCurl(p / 31000.0 + vec2(0.15, 0.31)).xy
        : (textureLod(noisetex, p / 31000.0 + vec2(0.15, 0.31), 0.0).ar - 0.5) * 0.5;
    vec2 q = p + flow * vec2(1320.0, 1680.0);
    float relief = 0.0;
    float scales = 0.0;
    if (bank > 0.01) {
        // 起伏的波列控制间隙，云带中心逐渐连片，边缘只剩零散云絮。
        vec2 cellUv = q / CLOUDS_2D_CIRRUS_CELL_SIZE;
        float cellG = textureLod(noisetex, cellUv, 0.0).b;
        float cellR = cloudCirrusSilk(cellUv);
        float wave = sin(dot(q, vec2(0.0024, 0.0092)) + flow.x * 4.0);
        float ridge = cellG + (cellR - 0.5) * 0.32 + wave * (0.105 - 0.065 * dawn);
        if (highQuality && detail > 0.0) {
            float fluff = textureLod(noisetex, q / 5100.0, 0.0).g;
            ridge += (fluff - 0.56) * (0.44 * detail);
            vec2 sunStep = (CLOUDS_2D_WIND_ROT * lightDirWorld.xz) * 85.0;
            float sunCell = textureLod(noisetex, cellUv + sunStep / CLOUDS_2D_CIRRUS_CELL_SIZE, 0.0).b;
            relief = clamp((cellG - sunCell) * 1.15, -0.30, 0.34) * detail;
        }
        float crest = smoothstep(0.24, 1.01, ridge + bank * 0.22);
        // 用宽幅薄云纱打散重复鱼鳞单元感
        float veil = smoothstep(0.24, 0.80, cellR * 0.55 + weatherPlume * 0.45);
        float layer = mix(0.51 + (cellR - 0.5) * 0.26, crest, detail);
        scales = bank * mix(layer, layer * (0.24 + 0.52 * veil) + 0.22 * veil, dawn);
        // 利用已有的宽频云纱调节鱼鳞纹，夜间在云带间保留更多星空。
        float veilBreak = smoothstep(0.16, 0.86, veil + 0.24 * flow.y);
        scales *= mix(1.0, 0.18 + 0.76 * veilBreak, 0.86 * cycle.x + cycle.y);
    }

    float wisps = 0.0;
    if (plume > 0.01) {
        // 横风方向的二次偏移将长丝末端卷起。远景卷云省去 3-tap 旋度差分，保留宏观弧线。
        vec3 curl = detail > 0.05
            ? cloudCirrusCurl(q / 11200.0 + vec2(0.41, 0.73))
            : vec3((textureLod(noisetex, q / 11200.0 + vec2(0.41, 0.73), 0.0).ar - 0.5) * 0.5, 0.0);
        vec2 strand = q + vec2(curl.x * 820.0, curl.y * 440.0 + curl.x * curl.x * 2400.0 + q.x * 0.44);
        vec2 uv = strand / CLOUDS_2D_CIRRUS_WISP_SIZE;
        float silk = cloudCirrusSilk(uv);
        if (highQuality && detail > 0.0) {
            float fine = cloudCirrusSilk(uv * vec2(1.75, 2.65) + vec2(0.37, 0.61));
            silk += ((fine - 0.5) * 0.51 + curl.z * 0.32) * detail;
        }
        wisps = plume * smoothstep(0.25, 1.12, silk + plume * 0.07) * 0.54;
    }

    float density = scales + wisps * (1.0 - 0.48 * dawn + 0.93 * firstLight);
    float distanceFade = 1.0 - smoothstep(24000.0, CLOUDS_2D_CIRRUS_FAR_END, lenToCirrus);
    float opacity = density * CLOUDS_2D_CIRRUS_STRENGTH * rainGate * distanceFade;
    opacity *= 1.0 + dawn * (0.17 * bank - 0.13);
    opacity *= 1.0 - 0.14 * cycle.x - 0.30 * cycle.y;
    if (opacity < 1e-4) return vec4(0.0);

    // 厚处削弱直射并保留冷色天空漫射，薄丝在逆光下透亮。
    float mu = dot(dirWorld, lightDirWorld);
    float phase = 0.76 + 0.20 * min(cloudHGPhase(mu, 0.64), 2.4);
    float forward = cloudHGPhase(mu, 0.82);
    float halo = 0.052 * forward / (1.0 + 0.052 * forward);
    float shading = 1.0 - 0.26 * scales + relief * bank;
    vec3 transmit = mix(cloudTransmittance, sqrt(max(cloudTransmittance, vec3(0.0))), 0.28);
    vec3 direct = directIrradiance * transmit * CLOUDS_2D_CIRRUS_DIRECT_SCALE
                * (phase * shading + halo * (1.0 - density * 0.75));
    vec3 ambient = skyAmbient * CLOUDS_2D_CIRRUS_AMBIENT_SCALE * (0.93 + 0.14 * scales);
    if (dawn > 0.0) {
        float dawnMu = dot(dirWorld, sunDirWorld);
        float facing = mix(1.0 / (1.0 + 6.0 * max(1.0 - dawnMu, 0.0)), twilightSunward(dawnMu), 0.32);
        float edge = clamp(0.61 - 0.28 * scales + 0.35 * relief, 0.0, 1.0);
        float beam = dot(direct, vec3(0.2126, 0.7152, 0.0722));
        float fill = max(dot(skyColor, vec3(0.2126, 0.7152, 0.0722)), 0.0);
        float ambLuma = max(dot(skyAmbient, vec3(0.2126, 0.7152, 0.0722)), 1e-4);
        // 轻微柔化极亮天空峰值，保留太阳上方受光亮区的同时避免发白过曝
        float fillSoft = fill / (1.0 + fill / (ambLuma * 6.0));
        vec3 gold = mix(SKY_DAWN_AMBER, SKY_DAWN_CORE, 0.79 + 0.21 * edge);
        gold = mix(vec3(1.0), gold, 0.48 + 0.52 * facing);
        float transmission = 0.065 + (0.21 + 0.39 * facing) * edge * edge;
        vec3 skyFill = mix(gold, vec3(1.55, 0.89, 0.56), 0.65);
        direct = mix(direct, gold * beam * transmission + skyFill * fill * facing * edge, dawn);
        // 阳光尚未触及低云层时，高空向阳薄丝先泛起暖金亮边
        float silkLight = clamp(1.04 + 0.80 * relief - 0.49 * density, 0.28, 1.18);
        vec3 silkTint = mix(vec3(1.62, 0.68, 0.54), vec3(1.94, 0.89, 0.33), facing);
        direct += silkTint * (firstLight * (0.12 + 0.88 * facing) * fillSoft * (1.45 + 2.35 * edge) * silkLight);
        ambient *= mix(vec3(1.0), vec3(0.82, 0.69, 0.76) * (1.0 - 0.33 * scales), dawn);
    }
    float moonward = 1.0 / (1.0 + 20.0 * max(1.0 - mu, 0.0));
    direct *= 1.0 + cycle.x * (0.48 * relief - 0.16 * density)
                  + cycle.y * (0.54 * moonward - 0.48);
    ambient *= mix(vec3(1.0), vec3(0.49, 0.62, 0.81), cycle.y);
    vec3 color = (direct + ambient) * (CLOUDS_2D_BRIGHTNESS * CLOUDS_2D_BRIGHTNESS_BASE);
    float haze = exp(-max(lenToCirrus - 16000.0, 0.0) * (0.000022 - 0.000009 * dawn));
    return vec4(mix(skyColor, color, 0.95 * haze), opacity);
}

// 单步包络透射率与加权表面属性累计（供 2-way 并发预取循环复用）
void cloudAccumEnvelopeStep(vec4 baseSample, float hStep, vec2 stepWorldXz,
                            float localCov, float extScale, float heightOffset,
                            inout float envTrans, inout float weightSum,
                            inout float weightedH, inout float weightedBase,
                            inout vec2 weightedWorldXz) {
    // 两点高斯求积共用一次纹理读取，避免薄云冠恰好落在相邻高度之间。
    float stepBase;
    float stepEnv = cloudEnvelopeFromSample(baseSample, hStep - heightOffset, localCov, rainStrength, stepBase);
    if (heightOffset > 0.0) {
        float upperBase;
        float upperEnv = cloudEnvelopeFromSample(baseSample, hStep + heightOffset, localCov, rainStrength, upperBase);
        stepEnv = 0.5 * (stepEnv + upperEnv);
        stepBase = 0.5 * (stepBase + upperBase);
    }
    if (stepEnv > 1e-4) {
        float stepAlpha = 1.0 - exp(-stepEnv * extScale);
        float contrib = envTrans * stepAlpha;
        float nextWeight = weightSum + contrib;
        weightedH += hStep * contrib;
        weightedBase += stepBase * contrib;
        weightedWorldXz = (weightSum > 0.0)
            ? mix(weightedWorldXz, stepWorldXz, contrib / nextWeight)
            : stepWorldXz;
        weightSum = nextWeight;
        envTrans *= (1.0 - stepAlpha);
    }
}

// 世界系双层云总入口（dirWorld 须已归一化）；返回未预乘 (rgb, alpha)
// highQuality = true 用于主天空全精度路径，false 用于天空盒烘焙快路径
vec4 getPlanarCloudsWorld(vec3 dirWorld, vec3 sunDirWorld, vec3 lightDirWorld, vec3 directIrradiance,
                          vec3 cloudTransmittance, vec3 skyAmbient, vec3 skyColor,
                          vec4 cloudFieldUvRect, bool highQuality) {
    vec3 origin = vec3(0.0, EARTH_RADIUS + cameraPosition.y, 0.0);
    vec2 earthHit = cloudRaySphere(origin, dirWorld, EARTH_RADIUS);

    float dawn = clearDawnWeight();
    float cumulusTStart = -1.0;
    vec4 cumulusResult = vec4(0.0);
    // 下层积云双球壳求交（支持云下仰视、云内与云上俯视）
    float layerThickness = CLOUDS_2D_THICKNESS * mix(1.0, 0.65, rainStrength);
    float rBase = EARTH_RADIUS + CLOUDS_2D_HEIGHT;
    float rTop = rBase + layerThickness;

    float cumulusTEnd = -1.0;
    if (!(origin.y < rBase && earthHit.x > 0.0)) {
        vec2 hitBase = cloudRaySphere(origin, dirWorld, rBase);
        vec2 hitTop = cloudRaySphere(origin, dirWorld, rTop);
        if (origin.y < rBase) {
            cumulusTStart = hitBase.y;
            cumulusTEnd = hitTop.y;
        } else if (origin.y > rTop) {
            if (hitTop.x > 0.0) {
                cumulusTStart = hitTop.x;
                cumulusTEnd = hitBase.x > 0.0 ? hitBase.x : hitTop.y;
            }
        } else {
            cumulusTStart = 0.0;
            cumulusTEnd = hitBase.x > 0.0 ? hitBase.x : hitTop.y;
        }
        if (earthHit.x > 0.0 && earthHit.x < cumulusTStart) {
            cumulusTStart = -1.0;
        }
    }

    // 同步主天空与反射天空盒的远距积云裁切边界
    float cloudEnd = mix(CLOUDS_2D_FAR_MELT_END, SKY_DAWN_CLOUD_END, dawn);
    float shellDistance = cumulusTStart;
    float farWeight = dawn * smoothstep(34000.0, 86000.0, shellDistance);
    if (shellDistance >= 0.0 && shellDistance < cloudEnd && cumulusTEnd > shellDistance && farWeight < 1.0) {
        // 低仰角下截短的采样段靠近云内，避免远处只采到凝结面。
        float shellLen = cumulusTEnd - cumulusTStart;
        // 低仰角下缩短晴天采样段，避免沿视线串起多个独立云团。
        float distant = smoothstep(10500.0, 29500.0, cumulusTStart) * (1.0 - rainStrength);
        float marchLen = min(shellLen, mix(CLOUDS_2D_MAX_MARCH_LEN, 1450.0, distant));
        if (origin.y < rBase) {
            cumulusTStart += (shellLen - marchLen) * 0.28;
        }
        float tMid = cumulusTStart + marchLen * 0.5;
        vec2 midWorldXz = cameraPosition.xz + dirWorld.xz * tMid;
        vec2 midBaseUv = (CLOUDS_2D_WIND_ROT * (midWorldXz / rBase)) * CLOUDS_2D_UV_SCALE;

        float t = frameTimeCounter * CLOUDS_2D_SPEED;
        float driftMacro = fract(t * 0.45);
        float driftWarp = fract(t * 0.78);
        float driftBase = fract(t);
        float driftDetail = fract(t * 1.24);
        float driftMicro = fract(t * 1.56);

        float localCov;
        vec2 flowBend;
        cloudMacroEval(midBaseUv, driftMacro, localCov, flowBend);
        vec2 swirlBend = cloudSwirlWarp(midBaseUv, driftWarp);

        float detailFade = 1.0 - smoothstep(CLOUDS_2D_DETAIL_FADE_START, CLOUDS_2D_DETAIL_FADE_END, tMid);
        float envTrans = 1.0;
        float weightSum = 0.0;
        float weightedH = 0.0;
        float weightedBase = 0.0;
        vec2 weightedWorldXz = midWorldXz;

#if CLOUDS_2D_STYLE == 0
        // 每批预取两步：近中景 8 步（4 批），中远景 4 步（2 批），地平线远雾区 2 步（1 批），保持光学厚度守恒
        int batchCount = highQuality ? (tMid < 14000.0 ? 4 : (tMid < 28000.0 ? 2 : 1)) : 1;
        float invSteps = 0.5 / float(batchCount);
        float ds = marchLen * invSteps;
        float extScale = CLOUDS_2D_SIGMA * ds;
        float invThickness = 1.0 / max(layerThickness, 1.0);
        float horizSqOver2R = (1.0 - dirWorld.y * dirWorld.y) / (2.0 * rBase);
        float heightOffset = highQuality
            ? abs(dirWorld.y + 2.0 * tMid * horizSqOver2R) * ds * invThickness * 0.288675
            : 0.0;
        float camRelBase = cameraPosition.y - CLOUDS_2D_HEIGHT;
        float stepJitter = highQuality ? mix(0.5, temporalIGN(gl_FragCoord.xy), 0.38) : 0.5;

        vec2 startWorldXz = cameraPosition.xz + dirWorld.xz * cumulusTStart;
        vec2 deltaWorldXz = dirWorld.xz * marchLen;
        vec2 startUv = (CLOUDS_2D_WIND_ROT * (startWorldXz / rBase)) * CLOUDS_2D_UV_SCALE;
        vec2 deltaUv = (CLOUDS_2D_WIND_ROT * (deltaWorldXz / rBase)) * CLOUDS_2D_UV_SCALE;

        for (int b = 0; b < batchCount; b++) {
            float stepTa = (float(b * 2) + stepJitter) * invSteps;
            float stepTb = stepTa + invSteps;
            float tA = cumulusTStart + marchLen * stepTa;
            float tB = cumulusTStart + marchLen * stepTb;
            float hA = clamp((camRelBase + dirWorld.y * tA + (tA * tA) * horizSqOver2R) * invThickness, 0.0, 1.0);
            float hB = clamp((camRelBase + dirWorld.y * tB + (tB * tB) * horizSqOver2R) * invThickness, 0.0, 1.0);

            vec2 uvA = startUv + deltaUv * stepTa + vec2(hA * CLOUDS_2D_SHEAR + driftBase, 0.0)
                     + flowBend + swirlBend * (1.0 + (hA - 0.35) * 0.30);
            vec2 uvB = startUv + deltaUv * stepTb + vec2(hB * CLOUDS_2D_SHEAR + driftBase, 0.0)
                     + flowBend + swirlBend * (1.0 + (hB - 0.35) * 0.30);

            vec4 sampA = textureLod(noisetex, uvA, 0.0);
            vec4 sampB = textureLod(noisetex, uvB, 0.0);

            cloudAccumEnvelopeStep(sampA, hA, startWorldXz + deltaWorldXz * stepTa,
                                   localCov, extScale, heightOffset, envTrans, weightSum,
                                   weightedH, weightedBase, weightedWorldXz);
            if (envTrans < 0.02) break;
            cloudAccumEnvelopeStep(sampB, hB, startWorldXz + deltaWorldXz * stepTb,
                                   localCov, extScale, heightOffset, envTrans, weightSum,
                                   weightedH, weightedBase, weightedWorldXz);
            if (envTrans < 0.02) break;
        }
#else
        // 极速 2D 档：单次中层包络求值
        float singleBase;
        float singleEnv = cloudEnvelopeDensity(midBaseUv, 0.38, driftBase, localCov, flowBend, swirlBend,
                                               rainStrength, singleBase);
        if (singleEnv > 1e-4) {
            float alpha2d = 1.0 - exp(-singleEnv * CLOUDS_2D_SIGMA * min(marchLen, 1100.0));
            weightSum = 1.0;
            weightedH = (origin.y < rBase) ? mix(0.46, 0.22, singleBase) : mix(0.54, 0.82, singleBase);
            weightedBase = singleBase;
            weightedWorldXz = midWorldXz;
            envTrans = 1.0 - alpha2d;
        }
#endif

        float envAlpha = clamp(1.0 - envTrans, 0.0, 1.0);
        if (envAlpha > 1e-4 && weightSum > 1e-5) {
            float avgH = weightedH / weightSum;
            float coreThick = clamp(weightedBase / weightSum, 0.0, 1.0);

            // 低仰角下，透射加权位置会在相邻云瓣间跳动。将细节锚向稳定的云层交点。
            vec2 surfBaseUv = (CLOUDS_2D_WIND_ROT * (weightedWorldXz / rBase)) * CLOUDS_2D_UV_SCALE;
            float grazing = 1.0 - smoothstep(0.20, 0.66, abs(dirWorld.y));
            vec2 surfUv = mix(surfBaseUv, midBaseUv, 0.14 + 0.72 * grazing)
                        + flowBend
                        + swirlBend * (0.68 + (avgH - 0.35) * 0.30)
                        + vec2(avgH * CLOUDS_2D_SHEAR, 0.0);

            vec2 detailUv = (CLOUDS_2D_DETAIL_ROT * surfUv) * CLOUDS_2D_DETAIL_SCALE
                          + vec2(driftDetail, 0.0);
            // 沿光线两侧作中心差分，避免单点高密度被误读成斜坡；远景 detailFade 归零时跳过细节采样
            bool doDetail = detailFade > 0.01;
            bool doDetailSun = highQuality && detailFade > 0.05;
            vec4 detailSample = doDetail ? textureLod(noisetex, detailUv, 0.0) : vec4(0.48, 0.56, 0.5, 0.54);
            float detailSlope = 0.0;
            float curvature = 0.0;
            if (doDetailSun) {
                vec2 sunDetailDir = CLOUDS_2D_DETAIL_ROT * (CLOUDS_2D_WIND_ROT * lightDirWorld.xz);
                vec2 offsetUv = sunDetailDir * (0.52 * CLOUDS_2D_DETAIL_SUN_OFFSET);
                vec2 lit = textureLod(noisetex, detailUv + offsetUv, 0.0).rg;
                vec2 shade = textureLod(noisetex, detailUv - offsetUv, 0.0).rg;
                detailSlope = clamp(dot(shade - lit, vec2(0.44, 0.66)), -0.32, 0.32) * detailFade;
                curvature = dot(detailSample.rg - 0.5 * (lit + shade), vec2(0.46, 0.54));
            }
            float detailG = detailSample.g;
            float fluff = detailG;

            if (highQuality && detailFade > 0.15) {
                // 仅用平滑 A 通道驱动细部微卷曲，保持棉絮圆润蓬松不拉丝
                float curlAngle = (detailSample.a - 0.54) * 3.8;
                float curlAmp = CLOUDS_2D_DETAIL_WARP * detailFade * mix(1.0, 0.45, rainStrength);
                vec2 fineCurl = vec2(cos(curlAngle), sin(curlAngle)) * curlAmp;

                float microW = smoothstep(0.15, 0.80, detailFade);
                vec2 microUv = (CLOUDS_2D_MICRO_ROT * surfUv) * CLOUDS_2D_MICRO_SCALE
                             + vec2(driftMicro, 0.0) + fineCurl;
                // 近中距第三级超细棉絮与二级并发取样（远界自动退化跳过采样）
                float fineFade = 1.0 - smoothstep(CLOUDS_2D_FINE_FADE_START, CLOUDS_2D_FINE_FADE_END, tMid);
                bool doFine = fineFade > 0.05;
                vec2 fineUv = (CLOUDS_2D_FINE_ROT * surfUv) * CLOUDS_2D_FINE_SCALE
                            + vec2(fract(t * 1.92), 0.0) + fineCurl * 1.20;

                float microG = textureLod(noisetex, microUv, 0.0).g;
                float fineG = doFine ? textureLod(noisetex, fineUv, 0.0).g : 0.56;
                fluff += (microG - 0.56) * (0.42 * microW)
                       + (doFine ? (fineG - 0.56) * (0.24 * fineFade) : 0.0);
                fluff = clamp(fluff, 0.0, 1.0);
            }

            // 用中尺度噪声分开相邻云瓣，小尺度絮状细节保留半透明碎边。
            float breakup = mix(detailSample.r - 0.48, fluff - 0.56, 0.42);
            float lobe = clamp(1.20 * breakup + 0.80 * curvature, -0.46, 0.46) * detailFade;
            float gaps = (1.0 - smoothstep(-0.32, 0.08, breakup)) * detailFade * (1.0 - rainStrength);
            float edgeWeight = (1.0 - coreThick * 0.48) * mix(0.82, 1.15, avgH);
            float erodeAmt = (1.0 - fluff) * CLOUDS_2D_EROSION * mix(0.42, 1.0, detailFade) * edgeWeight
                           * mix(1.0, 0.12, rainStrength);
            float protectCore = grazing * smoothstep(0.55, 0.96, envAlpha) * (1.0 - rainStrength);
            erodeAmt *= 1.0 - 0.16 * protectCore;
            float tornAlpha = envAlpha * (1.0 - gaps * (0.76 - 0.47 * coreThick) * (1.0 - 0.38 * protectCore));
            float edgeLift = lobe * envAlpha * (1.0 - envAlpha) * (1.0 - rainStrength);
            float rawAlpha = clamp((tornAlpha + edgeLift - erodeAmt) / max(1.0 - erodeAmt * 0.45, 0.36), 0.0, 1.0);
            // 低 alpha 柔和羽化消去剪纸硬边，高 alpha 平滑归顶至 1.0 防止太阳盘穿透厚云心
            float softAlpha = rawAlpha * rawAlpha * (3.0 - 2.0 * rawAlpha);
            float cumulusAlpha = min(mix(rawAlpha, softAlpha, 0.78 - 0.38 * dawn) / (0.90 + 0.10 * dawn), 1.0);

            if (cumulusAlpha > 1e-4) {
                // 阶段三：积云光照、暗部天色融入与远界融边（45 km 外地平线高雾区切单探针免远景冗余采样）
                float shadowFactor;
                vec3 cumulusRgb = cloudShadeCumulus(weightedWorldXz, surfBaseUv, avgH, coreThick, fluff, detailSlope, detailFade,
                                                    lobe, cumulusAlpha, dawn, driftBase, localCov, flowBend, swirlBend,
                                                    rBase, layerThickness, dirWorld, sunDirWorld, lightDirWorld,
                                                    directIrradiance, cloudTransmittance, skyAmbient, skyColor,
                                                    cloudFieldUvRect, highQuality && tMid < 45000.0, shadowFactor);

                float shadowSkyMix = mix(0.02, 0.14, shadowFactor) * (1.0 - 0.75 * rainStrength);
                // 雨天不加速混入暗淡的高空天色（低仰角由边界雾统一衔接），避免中低空云带发暗
                float aerialFade = 1.0 - exp(-max(tMid - CLOUDS_2D_AERIAL_START, 0.0)
                                             * (CLOUDS_2D_AERIAL_DENSITY * mix(1.0, 0.35, rainStrength)));
                float skyBlend = 1.0 - (1.0 - shadowSkyMix) * (1.0 - aerialFade) * (1.0 - 0.58 * distant);
                skyBlend = mix(skyBlend, 0.09 + 0.40 * skyBlend + 0.19 * distant, dawn);
                float dawnFill = dawn * smoothstep(0.085, 0.36, dirWorld.y)
                                * (1.0 - smoothstep(0.04, 0.14, sunDirWorld.y));
                float nearSun = cloudSunContrast(dot(dirWorld, sunDirWorld));
                skyBlend += (1.0 - skyBlend) * 0.32 * dawnFill * (1.0 - 0.82 * nearSun);
                cumulusRgb = mix(cumulusRgb, skyColor, skyBlend);

                cumulusAlpha += 0.18 * dawn * cumulusAlpha * (1.0 - cumulusAlpha);
                cumulusResult = vec4(cumulusRgb, cumulusAlpha);
            }
        }
    }

    // 超出精细步进范围后仅解析大尺度天气轮廓，远近两段沿同一球壳（含地平线下方）衔接
    if (farWeight > 0.0 && shellDistance < cloudEnd && cumulusTEnd > shellDistance) {
        float depth = mix(shellDistance, cumulusTEnd, 0.36);
        vec2 xz = cameraPosition.xz + dirWorld.xz * depth;
        vec2 uv = (CLOUDS_2D_WIND_ROT * (xz / rBase)) * CLOUDS_2D_UV_SCALE;
        float wind = frameTimeCounter * CLOUDS_2D_SPEED;
        vec4 weather = textureLod(noisetex, uv * CLOUDS_2D_MACRO_SCALE + vec2(wind * 0.45, 0.0), 0.0);
        float body = textureLod(noisetex, uv * 0.12 + vec2(wind, 0.0), 0.0).r;
        float coverage = smoothstep(0.28, 0.75, dot(weather.ar, vec2(0.38, 0.20)) + 0.42 * body);
        float light = dot(skyColor, vec3(0.2126, 0.7152, 0.0722));
        float mu = dot(dirWorld, lightDirWorld);
        // 以平均云瓣估算远云受光，沿用近云的晨光色和亮度倍率。
        float ambLuma = dot(skyAmbient, vec3(0.2126, 0.7152, 0.0722));
        float beam = dot(directIrradiance * cloudTransmittance, vec3(0.2126, 0.7152, 0.0722))
                   * CLOUDS_2D_DIRECT_SCALE * (0.16 + 0.12 * cloudDualPhase(mu));
        float edge = mix(0.32, 0.10, coverage);
        float dawnMu = dot(dirWorld, sunDirWorld);
        vec3 morning = cloudDawnLight(skyAmbient, ambLuma, max(light, 1e-4), dawnMu, beam, edge, 0.0, 0.68)
                     * (CLOUDS_2D_BRIGHTNESS * CLOUDS_2D_BRIGHTNESS_BASE);
        // 先消除云雾色差再填平云隙，避免中间出现一条更暗的实色带。
        float bank = smoothstep(48000.0, 120000.0, shellDistance);
        vec3 distantColor = mix(morning, skyColor, 0.62 + 0.38 * bank);
        coverage = mix(coverage, 1.0, bank * bank);
        float a = cumulusResult.a * (1.0 - farWeight);
        float b = farWeight * coverage * 0.86 * smoothstep(0.00004, 0.003, 1.0 - dawnMu);
        cumulusResult = vec4(mix(cumulusResult.rgb, distantColor, b / max(a + b, 1e-6)), a + b);
    }
    float farMelt = 1.0 - smoothstep(cloudEnd - 40000.0, cloudEnd, shellDistance);
    float opticalDepth = max(shellDistance - 28000.0, 0.0) / 117000.0;
    cumulusResult.a *= farMelt * mix(1.0, exp2(-opticalDepth * opticalDepth), dawn);

    // 上层高空卷云（仅在相机位于下方且积云接近不透明遮挡时跳过，免厚云后浪费 14-tap 卷云）
    vec4 cirrusResult = vec4(0.0);
    float lenToCirrus = -1.0;
    if (cumulusResult.a < 0.94 || cameraPosition.y >= CLOUDS_2D_CIRRUS_HEIGHT) {
        cirrusResult = cloudEvalCirrus(origin, dirWorld, earthHit, sunDirWorld, lightDirWorld,
                                       directIrradiance, cloudTransmittance, skyAmbient,
                                       skyColor, highQuality, dawn, lenToCirrus);
    }

    // 按相机距离自动排序前向合成
    if (cirrusResult.a <= 1e-4) return cumulusResult;
    if (cumulusResult.a <= 1e-4) return cirrusResult;

    bool cirrusInFront = (lenToCirrus >= 0.0 && cumulusTStart >= 0.0 && lenToCirrus < cumulusTStart);
    vec4 frontLayer = cirrusInFront ? cirrusResult : cumulusResult;
    vec4 backLayer  = cirrusInFront ? cumulusResult : cirrusResult;

    float totalA = frontLayer.a + backLayer.a * (1.0 - frontLayer.a);
    vec3 totalRgb = (frontLayer.rgb * frontLayer.a + backLayer.rgb * backLayer.a * (1.0 - frontLayer.a))
                  / max(totalA, 1e-5);
    return vec4(totalRgb, clamp(totalA, 0.0, 1.0));
}

#endif

#endif // CLOUDS_2D

#endif
