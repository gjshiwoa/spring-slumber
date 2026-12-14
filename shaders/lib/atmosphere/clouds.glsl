// 双层解析云：下层 2.5D 立体积云（包络步进 + 收敛表面细节雕刻 + 三级定向光）与上层高空卷云
// colortex2 通道：R 积云骨架、G 棉絮细节、B 卷云纤维、A 宏观天气场（全部显式 textureLod 0）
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
    vec4 macro = textureLod(colortex2, baseUv * CLOUDS_2D_MACRO_SCALE + vec2(driftMacro, 0.0), 0.0);
    flowBend = (macro.ar - 0.5) * CLOUDS_2D_FLOW_WARP;
    float cov = mix(CLOUDS_2D_COVERAGE + CLOUDS_2D_COVERAGE_COMP, CLOUDS_2D_COVERAGE_RAIN, rainStrength);
    float weather = mix(macro.a, macro.r, 0.24);
    float clusterAmp = mix(CLOUDS_2D_WEATHER_CONTRAST, 0.10, rainStrength);
    localCov = clamp(cov + (weather - 0.5) * clusterAmp, 0.05, 0.98);
}

// 积云低频基础骨架密度 [0, 1]
float cloudBaseDensity(vec2 baseUv, float driftBase, float localCov, vec2 flowBend) {
    vec4 baseSample = textureLod(colortex2, baseUv + vec2(driftBase, 0.0) + flowBend, 0.0);
    float baseNoise = mix(baseSample.r, baseSample.g, 0.14);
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
    float baseShape = cloudBaseDensity(baseUv, fract(t), localCov, flowBend);
    return smoothstep(0.0, 1.0, baseShape);
}

// 采样 colortex1 云形状场（用于宏观太阳遮挡探针）
float sampleCloudField(vec2 worldXz) {
    vec4 rect = cloudFieldRect();
    vec2 fieldSize = vec2(textureSize(colortex1, 0));
    vec2 local = (worldXz - cameraPosition.xz) / CLOUDS_2D_FIELD_WORLD + 0.5;
    vec2 fieldUv = (rect.xy + local * rect.zw) / fieldSize;
    return textureLod(colortex1, fieldUv, 0.0).r;
}

// 积云高度剖面：平底凝结面 + 隆起云冠，雨天压平为层积云
float cloudHeightProfile(float h, float baseShape, float rain) {
    float baseRise = smoothstep(0.0, 0.16, h);
    float fairTop = mix(0.30, 1.0, pow(max(baseShape, 1e-4), 0.62));
    float rainTop = mix(0.52, 0.72, baseShape);
    float topCap = mix(fairTop, rainTop, rain);
    float topFade = 1.0 - smoothstep(topCap * 0.44, topCap, h);
    return baseRise * topFade;
}

// 平滑 3D 包络单步密度（骨架 + 高度剖面）
float cloudEnvelopeDensity(vec2 baseUv, float h, float driftBase, float localCov, vec2 flowBend,
                           float rain, out float outBase) {
    vec2 shearUv = baseUv + vec2(h * 0.022, 0.0);
    outBase = cloudBaseDensity(shearUv, driftBase, localCov, flowBend);
    return outBase * cloudHeightProfile(h, outBase, rain);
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

// 积云着色：短/中/宏观三级太阳定向光、双阶散射、窄 Mie 金边与天光环境；outShadowFactor 输出暗部权重
vec3 cloudShadeCumulus(vec2 hitWorldXz, float avgH, float coreThick, float detailG, float detailFade,
                       float driftBase, float localCov, vec2 flowBend,
                       float cloudRadius, float layerThickness, vec3 dirWorld, vec3 lightDirWorld,
                       vec3 directIrradiance, vec3 cloudTransmittance, vec3 skyAmbient, vec3 skyColor,
                       bool highQuality, out float outShadowFactor) {
    // 限制高太阳角下的探针爬升斜率，保持云冠立体感
    float sunSlopeNear = clamp(lightDirWorld.y * 0.52, 0.08, 0.44);
    float sunSlopeFar  = clamp(lightDirWorld.y * 0.65, 0.08, 0.58);
    float invThickness = 1.0 / max(layerThickness, 1.0);
    float sunTau = 0.0;
    float domeSlope = 0.0;

    // 1) 短距定向探针并顺带提取云冠朝向梯度
    float hNear = avgH + CLOUDS_2D_SUN_STEP_NEAR * sunSlopeNear * invThickness;
    if (hNear < 0.99) {
        vec2 pNear = (hitWorldXz + lightDirWorld.xz * CLOUDS_2D_SUN_STEP_NEAR) / cloudRadius;
        vec2 uvNear = (CLOUDS_2D_WIND_ROT * pNear) * CLOUDS_2D_UV_SCALE;
        float nearBase;
        float nearEnv = cloudEnvelopeDensity(uvNear, hNear, driftBase, localCov, flowBend,
                                             rainStrength, nearBase);
        sunTau += nearEnv * 0.68;
        domeSlope = clamp((coreThick - nearBase) * 1.45, -0.35, 0.42);
    }

    // 2) 中距自遮蔽与 3) 宏观云场阴影（仅主天空高精度路径）
    if (highQuality) {
        float hFar = avgH + CLOUDS_2D_SUN_STEP_FAR * sunSlopeFar * invThickness;
        if (hFar < 0.99) {
            vec2 pFar = (hitWorldXz + lightDirWorld.xz * CLOUDS_2D_SUN_STEP_FAR) / cloudRadius;
            vec2 uvFar = (CLOUDS_2D_WIND_ROT * pFar) * CLOUDS_2D_UV_SCALE;
            float farBase;
            float farEnv = cloudEnvelopeDensity(uvFar, hFar, driftBase, localCov, flowBend,
                                                rainStrength, farBase);
            sunTau += farEnv * 0.58;
        }

        float hMacro = avgH + CLOUDS_2D_LIGHT_DRIFT * sunSlopeFar * invThickness;
        if (hMacro < 1.15) {
            float macroWeight = smoothstep(1.15, 0.25, hMacro);
            float macroOcc = sampleCloudField(hitWorldXz + lightDirWorld.xz * CLOUDS_2D_LIGHT_DRIFT);
            sunTau += macroOcc * (0.44 * macroWeight);
        }
    } else {
        sunTau += coreThick * (1.0 - avgH) * 0.56;
    }

    float hClamped = clamp(avgH, 0.0, 1.0);
    sunTau += coreThick * (1.0 - hClamped) * 0.54;

    float tau = max(sunTau * CLOUDS_2D_SUN_OPTICAL_SCALE - domeSlope * 0.85, 0.0);
    float mu = dot(dirWorld, lightDirWorld);
    float phase = cloudDualPhase(mu);

    // 双阶伪多重散射 + 前向 Powder + 云冠与坡面明暗
    float beer1 = exp(-tau);
    float beer2 = exp(-tau * 0.28);
    float powder = 1.0 - 0.24 * exp(-tau * 2.2);
    float fwdPowder = mix(1.0, powder, smoothstep(-0.2, 0.5, mu) * 0.32);
    float crownLift = mix(0.84, 1.22, smoothstep(0.16, 0.84, hClamped));
    float slopeLit = 1.0 + domeSlope * 0.42;
    float softPuff = 1.0 + (detailG - 0.5) * (0.14 * detailFade);
    float directScatter = (beer1 * phase * 0.86 + beer2 * (0.18 + 0.07 * phase))
                        * fwdPowder * crownLift * slopeLit * softPuff;
    vec3 directLight = directIrradiance * cloudTransmittance * (directScatter * CLOUDS_2D_DIRECT_SCALE);

    // 窄 Mie 前向金边项
    float silverPhase = min(cloudHGPhase(mu, CLOUDS_2D_SILVER_G), 11.0);
    float rimTransmit = exp(-tau * 1.05) * mix(1.50, 0.26, coreThick);
    float silverEnergy = silverPhase * rimTransmit * CLOUDS_2D_SILVER_STRENGTH * (1.0 - 0.75 * rainStrength);
    vec3 silverGlow = directIrradiance * cloudTransmittance * vec3(1.07, 0.99, 0.87) * silverEnergy;

    float rimSuppress = clamp(silverEnergy * 0.85, 0.0, 1.0);
    outShadowFactor = clamp((1.0 - beer1 * 0.85) * (1.0 - hClamped * 0.38) * (1.0 - rimSuppress), 0.0, 1.0);

    // 高度天光 AO，并按亮度定标吸收背景天色色度
    float rainDark = mix(1.0, 0.78, rainStrength);
    float heightAO = mix(0.46, 0.98, hClamped)
                   * (1.0 - 0.20 * coreThick * (1.0 - hClamped));
    float ambLuma = max(dot(skyAmbient, vec3(0.2126, 0.7152, 0.0722)), 1e-4);
    float skyLuma = max(dot(skyColor,   vec3(0.2126, 0.7152, 0.0722)), 1e-4);
    vec3 skyTintedAmb = skyColor * (ambLuma / skyLuma);
    vec3 localAmbient = mix(skyAmbient, skyTintedAmb, 0.78);
    vec3 ambientLight = localAmbient * (heightAO * CLOUDS_2D_AMBIENT_SCALE * rainDark);

    return (directLight + silverGlow + ambientLight) * (CLOUDS_2D_BRIGHTNESS * CLOUDS_2D_BRIGHTNESS_BASE);
}

// 独立上层高空卷云壳求值（雨天自动淡出）
vec4 cloudEvalCirrus(vec3 origin, vec3 dirWorld, vec2 earthHit, vec3 lightDirWorld,
                     vec3 directIrradiance, vec3 cloudTransmittance, vec3 skyAmbient,
                     vec3 skyColor, out float lenToCirrus) {
    lenToCirrus = -1.0;
    float rainGate = 1.0 - rainStrength;
    float covGate = smoothstep(0.22, 0.55, CLOUDS_2D_COVERAGE) * rainGate;
    if (covGate <= 1e-3) return vec4(0.0);

    float cirrusRadius = EARTH_RADIUS + CLOUDS_2D_CIRRUS_HEIGHT;
    if (origin.y < cirrusRadius && earthHit.x > 0.0) return vec4(0.0);

    vec2 cirrusHit = cloudRaySphere(origin, dirWorld, cirrusRadius);
    lenToCirrus = origin.y < cirrusRadius ? cirrusHit.y : cirrusHit.x;
    if (lenToCirrus < 0.0 || lenToCirrus >= CLOUDS_2D_CIRRUS_FAR_END
     || (earthHit.x > 0.0 && earthHit.x < lenToCirrus))
        return vec4(0.0);

    vec2 worldXz = cameraPosition.xz + dirWorld.xz * lenToCirrus;
    vec2 pCirrus = worldXz / cirrusRadius;
    vec2 windP = CLOUDS_2D_WIND_ROT * pCirrus;
    float t = frameTimeCounter * CLOUDS_2D_SPEED;

    // 宏观卷云带门控早退
    vec2 bandUv = windP * (CLOUDS_2D_CIRRUS_SCALE * 0.24) + vec2(fract(t * 0.28), 0.0);
    vec4 bandSample = textureLod(colortex2, bandUv, 0.0);
    float bandMask = smoothstep(0.32, 0.74, bandSample.a);
    if (bandMask <= 1e-3) return vec4(0.0);

    float arcBend = (bandSample.a - 0.5) * 0.09;
    vec2 fiberUv = windP * CLOUDS_2D_CIRRUS_SCALE + vec2(fract(t * 0.55), arcBend);
    float fiber = smoothstep(0.22, 0.78, textureLod(colortex2, fiberUv, 0.0).b);

    float farMelt = 1.0 - smoothstep(CLOUDS_2D_CIRRUS_FAR_END - 60000.0, CLOUDS_2D_CIRRUS_FAR_END, lenToCirrus);
    float opacity = bandMask * fiber * CLOUDS_2D_CIRRUS_STRENGTH * covGate * farMelt;
    if (opacity <= 1e-4) return vec4(0.0);

    float mu = dot(dirWorld, lightDirWorld);
    float phase = mix(0.88, min(cloudHGPhase(mu, 0.62), 2.2), 0.16);
    vec3 directLight = directIrradiance * cloudTransmittance * (phase * 0.30);
    vec3 ambientLight = skyAmbient * 0.48;
    vec3 cirrusColor = (directLight + ambientLight) * (CLOUDS_2D_BRIGHTNESS * CLOUDS_2D_BRIGHTNESS_BASE);

    float aerialFade = 1.0 - exp(-max(lenToCirrus - 35000.0, 0.0) * (CLOUDS_2D_AERIAL_DENSITY * 0.55));
    cirrusColor = mix(cirrusColor, skyColor, max(0.12 * (1.0 - rainStrength), clamp(aerialFade, 0.0, 0.90)));
    return vec4(cirrusColor, clamp(opacity, 0.0, 1.0));
}

// 世界系双层云总入口（dirWorld 须已归一化）；返回未预乘 (rgb, alpha)
// highQuality = true 用于主天空全精度路径，false 用于天空盒烘焙快路径
vec4 getPlanarCloudsWorld(vec3 dirWorld, vec3 lightDirWorld, vec3 directIrradiance,
                          vec3 cloudTransmittance, vec3 skyAmbient, vec3 skyColor,
                          bool highQuality) {
    vec3 origin = vec3(0.0, EARTH_RADIUS + cameraPosition.y, 0.0);
    vec2 earthHit = cloudRaySphere(origin, dirWorld, EARTH_RADIUS);

    // 下层积云双球壳求交（支持云下仰视、云内与云上俯视）
    float layerThickness = CLOUDS_2D_THICKNESS * mix(1.0, 0.65, rainStrength);
    float rBase = EARTH_RADIUS + CLOUDS_2D_HEIGHT;
    float rTop = rBase + layerThickness;

    float cumulusTStart = -1.0;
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

    vec4 cumulusResult = vec4(0.0);
    // 日出清晓时同步收近主天空与天空盒的远云边界
    float cloudEnd = mix(CLOUDS_2D_FAR_MELT_END, SKY_DAWN_CLOUD_END, clearDawnWeight());
    if (cumulusTStart >= 0.0 && cumulusTStart < cloudEnd && cumulusTEnd > cumulusTStart) {
        float marchLen = min(cumulusTEnd - cumulusTStart, CLOUDS_2D_MAX_MARCH_LEN);
        float tMid = cumulusTStart + marchLen * 0.5;
        vec2 midWorldXz = cameraPosition.xz + dirWorld.xz * tMid;
        vec2 midBaseUv = (CLOUDS_2D_WIND_ROT * (midWorldXz / rBase)) * CLOUDS_2D_UV_SCALE;

        float t = frameTimeCounter * CLOUDS_2D_SPEED;
        float driftMacro = fract(t * 0.45);
        float driftBase = fract(t);
        float driftDetail = fract(t * 1.24);
        float driftMicro = fract(t * 1.56);

        float localCov;
        vec2 flowBend;
        cloudMacroEval(midBaseUv, driftMacro, localCov, flowBend);

        float detailFade = 1.0 - smoothstep(CLOUDS_2D_DETAIL_FADE_START, CLOUDS_2D_DETAIL_FADE_END, tMid);
        float envTrans = 1.0;
        float weightSum = 0.0;
        float weightedH = 0.0;
        float weightedBase = 0.0;
        vec2 weightedWorldXz = midWorldXz;

#if CLOUDS_2D_STYLE == 0
        // 阶段一：2.5D 平滑包络步进（主天空 4 层带时域抖动，天空盒 2 层无抖动）
        int stepCount = highQuality ? 4 : 2;
        float invSteps = 1.0 / float(stepCount);
        float ds = marchLen * invSteps;
        float extScale = CLOUDS_2D_SIGMA * ds;
        float horizSqOver2R = (1.0 - dirWorld.y * dirWorld.y) / (2.0 * rBase);
        float camRelBase = cameraPosition.y - CLOUDS_2D_HEIGHT;
        float stepJitter = highQuality ? temporalBayer64(gl_FragCoord.xy) : 0.5;

        for (int i = 0; i < stepCount; i++) {
            float stepT = (float(i) + stepJitter) * invSteps;
            float tStep = cumulusTStart + marchLen * stepT;
            float altAboveBase = camRelBase + dirWorld.y * tStep + (tStep * tStep) * horizSqOver2R;
            float hStep = clamp(altAboveBase / max(layerThickness, 1.0), 0.0, 1.0);
            vec2 stepWorldXz = cameraPosition.xz + dirWorld.xz * tStep;
            vec2 stepUv = (CLOUDS_2D_WIND_ROT * (stepWorldXz / rBase)) * CLOUDS_2D_UV_SCALE;

            float stepBase;
            float stepEnv = cloudEnvelopeDensity(stepUv, hStep, driftBase, localCov, flowBend,
                                                 rainStrength, stepBase);
            if (stepEnv > 1e-4) {
                float stepAlpha = 1.0 - exp(-stepEnv * extScale);
                float contrib = envTrans * stepAlpha;
                weightedH += hStep * contrib;
                weightedBase += stepBase * contrib;
                weightedWorldXz = (weightSum > 0.0)
                    ? mix(weightedWorldXz, stepWorldXz, contrib / (weightSum + contrib))
                    : stepWorldXz;
                weightSum += contrib;
                envTrans *= (1.0 - stepAlpha);
                if (envTrans < 0.02) break;
            }
        }
#else
        // 极速 2D 档：单次中层包络求值
        float singleBase;
        float singleEnv = cloudEnvelopeDensity(midBaseUv, 0.38, driftBase, localCov, flowBend,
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

            // 阶段二：在收敛表面单次采样双尺度棉絮细节，避免跨步投影拖痕
            vec2 surfUv = (CLOUDS_2D_WIND_ROT * (weightedWorldXz / rBase)) * CLOUDS_2D_UV_SCALE
                        + vec2(avgH * 0.022, 0.0);
            float detailG = textureLod(colortex2,
                                       (CLOUDS_2D_DETAIL_ROT * surfUv) * CLOUDS_2D_DETAIL_SCALE
                                       + vec2(driftDetail, 0.0), 0.0).g;
            float fluff = detailG;
            if (highQuality && detailFade > 0.25) {
                float microG = textureLod(colortex2,
                                          (CLOUDS_2D_MICRO_ROT * surfUv) * CLOUDS_2D_MICRO_SCALE
                                          + vec2(driftMicro, 0.0), 0.0).g;
                fluff = mix(detailG, microG, 0.36 * smoothstep(0.25, 0.85, detailFade));
            }

            float edgeWeight = (1.0 - coreThick * 0.48) * mix(0.82, 1.15, avgH);
            float erodeAmt = (1.0 - fluff) * CLOUDS_2D_EROSION * mix(0.42, 1.0, detailFade) * edgeWeight;
            float cumulusAlpha = clamp((envAlpha - erodeAmt) / max(1.0 - erodeAmt * 0.68, 0.24), 0.0, 1.0);
            // 厚云心线性归顶至 1.0，防止太阳盘穿透
            cumulusAlpha = clamp(pow(cumulusAlpha, 0.90) / 0.88, 0.0, 1.0);

            if (cumulusAlpha > 1e-4) {
                // 阶段三：积云光照、暗部天色融入与远界融边
                float shadowFactor;
                vec3 cumulusRgb = cloudShadeCumulus(weightedWorldXz, avgH, coreThick, detailG, detailFade,
                                                    driftBase, localCov, flowBend,
                                                    rBase, layerThickness, dirWorld, lightDirWorld,
                                                    directIrradiance, cloudTransmittance, skyAmbient, skyColor,
                                                    highQuality, shadowFactor);

                float shadowSkyMix = mix(0.04, 0.34, shadowFactor) * (1.0 - 0.45 * rainStrength);
                float aerialFade = 1.0 - exp(-max(tMid - CLOUDS_2D_AERIAL_START, 0.0)
                                             * (CLOUDS_2D_AERIAL_DENSITY * (1.0 + rainStrength * 0.85)));
                cumulusRgb = mix(cumulusRgb, skyColor, max(shadowSkyMix, clamp(aerialFade, 0.0, 0.92)));

                float farMelt = 1.0 - smoothstep(cloudEnd - 40000.0, cloudEnd, cumulusTStart);
                cumulusResult = vec4(cumulusRgb, cumulusAlpha * farMelt);
            }
        }
    }

    // 上层高空卷云（未被下层积云满遮时求值）
    vec4 cirrusResult = vec4(0.0);
    float lenToCirrus = -1.0;
    if (cumulusResult.a < 0.985) {
        cirrusResult = cloudEvalCirrus(origin, dirWorld, earthHit, lightDirWorld,
                                       directIrradiance, cloudTransmittance, skyAmbient,
                                       skyColor, lenToCirrus);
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
