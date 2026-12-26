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

    // 沿 Snell 折射后的水下太阳方向求前向散射；开启体积光柱时收敛无阴影漫散光晕，避免冲灰背光轮廓
    vec2 refractHoriz = lightDirWorld.xz / WATER_REFRAT_IOR;
    float refractY = sqrt(max(1.0 - dot(refractHoriz, refractHoriz), 0.16));
    vec3 refractSunW = vec3(refractHoriz.x, refractY, refractHoriz.y);
    float cosTheta = clamp(dot(dirWorld, refractSunW), -1.0, 1.0);
    float phase = waterUwPhaseHG(cosTheta, WATER_UW_PHASE_G);
#if defined(WATER_UW_GODRAYS) && !defined(DIM_NO_SHADOW) && !defined(DIM_NO_DIRECT_LIGHT)
    float sunScale = WATER_UW_SUN_SCALE;
    float phaseStrength = WATER_UW_SUN_PHASE_STRENGTH;
#else
    float sunScale = WATER_UW_SUN_SCALE_NO_RAYS;
    float phaseStrength = WATER_UW_SUN_PHASE_NO_RAYS;
#endif
    float sunScatter = 1.0 + phaseStrength * max(phase - 0.5, 0.0) * (1.0 - 0.8 * rainStrength);

    vec3 sunTint = mix(vec3(rgbToLuma(directIrradiance)), directIrradiance, 0.65);
    vec3 scatterTint = mix(WATER_UW_SCATTER_COLOR, vec3(0.12, 0.70, 0.90),
                           clamp((phase - 0.8) * 0.22, 0.0, 0.30));
    scatterTint = waterRainDesatColor(scatterTint);
    return scatterTint * (sunTint * (sunScale * sunScatter)
                        + skyAmbient * WATER_UW_SKY_SCALE
                        + MIN_AMBIENT)
         * (WATER_UW_FOG_BRIGHTNESS * vertGrad * waterUwEnvLight());
}

#if defined(WATER_UW_GODRAYS) && defined(CAUSTICS_3D_SAMPLER) && !defined(DIM_NO_SHADOW) && !defined(DIM_NO_DIRECT_LIGHT)
// 焦散对齐水下体积光柱：20 步等权指数重要性分层采样（反演 exp(-sigma*t) CDF，全路径 [0, tLimit] 完整覆盖）
// + 黄金比例 R1 时域 IGN 抖动 + 双层 Mie(HG) 相函数，采样 CAUSTICS_3D_SAMPLER 3D 光学焦散使光柱与海底焦散同源对齐。
vec3 waterUnderwaterGodrays(vec3 viewDirW, vec3 lightDirWorld, vec3 directIrradiance, float maxDist) {
    float envLight = waterUwEnvLight();
    float rainFade = 1.0 - 0.85 * rainStrength;
    if (maxDist <= 0.05 || rainFade <= 0.01 || envLight <= 0.02
        || rgbToLuma(directIrradiance) <= 1e-4) {
        return vec3(0.0);
    }

    vec2 refractHoriz = lightDirWorld.xz / WATER_REFRAT_IOR;
    float refractY = sqrt(max(1.0 - dot(refractHoriz, refractHoriz), 0.16));
    vec3 refractSunW = vec3(refractHoriz.x, refractY, refractHoriz.y);
    vec2 refractSlope = refractHoriz / refractY;
    float cosTheta = clamp(dot(viewDirW, refractSunW), -1.0, 1.0);
    // 双层 Mie(HG) 相函数：宽瓣保侧视光柱层次，窄前向瓣经 C^∞ 软限幅拉出太阳方向高峰
    float phaseWide = waterUwPhaseHG(cosTheta, WATER_UW_GODRAYS_PHASE_G1);
    float phasePeakRaw = waterUwPhaseHG(cosTheta, WATER_UW_GODRAYS_PHASE_G2);
    float phasePeak = phasePeakRaw / (1.0 + phasePeakRaw * WATER_UW_GODRAYS_PHASE_PEAK_K);
    float phase = WATER_UW_GODRAYS_PHASE_W1 * phaseWide
                + WATER_UW_GODRAYS_PHASE_W2 * phasePeak;

    // 预计算阴影与 3D 焦散投影射线（关于步距 t 线性，循环内免 mat4 乘法）
    vec3 eyeRelWorld = gbufferModelViewInverse[3].xyz;
    mat4 shadowVP = shadowProjection * shadowModelView;
    vec3 shadowOrigin = (shadowVP * vec4(eyeRelWorld, 1.0)).xyz;
    vec3 shadowDir = (shadowVP * vec4(viewDirW, 0.0)).xyz;

    // 与 caustics.glsl 同源的 Snell 折射投影 + 90° 正交交叉涌浪层（消除风向主轴 SE/NW 方向的各向异性盲区）
    vec2 driftMacro = CAUSTICS_WIND_DIR * (frameTimeCounter * CAUSTICS_DRIFT_SPEED);
    vec2 eyeProj = eyeRelWorld.xz - (eyeRelWorld.y + cameraPosition.y) * refractSlope;
    vec2 stepProj = viewDirW.xz - viewDirW.y * refractSlope;
    vec2 causticUvOrigin = fract(cameraPosition.xz / CAUSTICS_TILE_SIZE - driftMacro)
                         + eyeProj / CAUSTICS_TILE_SIZE;
    vec2 causticUvStep = stepProj / CAUSTICS_TILE_SIZE;

    const float crossTile = CAUSTICS_TILE_SIZE * 1.45;
    vec2 camCross = vec2(-cameraPosition.z, cameraPosition.x);
    vec2 driftCross = vec2(-CAUSTICS_WIND_DIR.y, CAUSTICS_WIND_DIR.x)
                    * (frameTimeCounter * (CAUSTICS_DRIFT_SPEED * 0.72));
    vec2 crossUvOrigin = fract(camCross / crossTile - driftCross + vec2(0.31, 0.57))
                       + vec2(-eyeProj.y, eyeProj.x) / crossTile;
    vec2 crossUvStep = vec2(-stepProj.y, stepProj.x) / crossTile;

    float uvStepRate = length(causticUvStep);
    float zMacro = fract(frameTimeCounter * CAUSTICS_ANIM_SPEED);
    float zCross = fract(zMacro + 0.5);

    // 指数衰减重要性采样：将 [0, tLimit] 透射 CDF 等分为 N 层，各层等光程权重且由黄金比例 IGN 完整扫过全路径
    float dither = temporalIGN(gl_FragCoord.xy);
    float tLimit = min(maxDist, min(WATER_UW_GODRAYS_MAX_DIST, shadowDistance));
    const float invSteps = 1.0 / float(WATER_UW_GODRAYS_STEPS);
    const float sigma = WATER_UW_GODRAYS_EXTINCT;
    const float invSigma = 1.0 / sigma;
    float cdfSpan = 1.0 - exp(-tLimit * sigma);
    float stepWeight = cdfSpan * (invSigma * invSteps);
    float uvFootprintScale = uvStepRate * stepWeight;

    float scatterSum = 0.0;
    for (int i = 0; i < WATER_UW_GODRAYS_STEPS; i++) {
        float u = (float(i) + dither) * invSteps;
        float oneMinusUCdf = max(1.0 - u * cdfSpan, 1e-6);
        float t = -log(oneMinusUCdf) * invSigma;

        vec3 ndcPos = shadowOrigin + shadowDir * t;
        vec2 spXY = shadowDistort(ndcPos.xy) * 0.5 + 0.5;
        float spZ = ndcPos.z * (SHADOW_DEPTH_SCALE * 0.5) + 0.5;
        float lit = 1.0;
        if (all(equal(clamp(spXY, 0.0, 1.0), spXY))) {
            lit = textureLod(shadowtex1, vec3(spXY, spZ - 0.0002), 0.0);
        }
        if (lit > 1e-3) {
            // 双正交 3D 焦散层干涉出立体光柱（既与海底焦散对齐，又保证全 360° 方位均有清晰光束）
            float s1 = textureLod(CAUSTICS_3D_SAMPLER, vec3(causticUvOrigin + causticUvStep * t, zMacro), 0.0).r;
            float s2 = textureLod(CAUSTICS_3D_SAMPLER, vec3(crossUvOrigin   + crossUvStep   * t, zCross), 0.0).r;
            float c1 = max(s1 - 0.31, 0.0) * (1.0 / 0.22);
            float c2 = max(s2 - 0.31, 0.0) * (1.0 / 0.22);
            float b1 = c1 / (0.45 + 0.25 * c1);
            float b2 = c2 / (0.45 + 0.25 * c2);
            float causticShaft = 0.03 + 0.65 * (b1 + b2) + 0.65 * (b1 * b2);
            float uvFootprint = uvFootprintScale / oneMinusUCdf;
            float shaft = mix(0.58, causticShaft, 1.0 / (1.0 + uvFootprint * 1.4));
            // 朝深海向下自然衰减，使靠近水面的顶光柱更清亮立体
            float depthAtten = exp(-max(-viewDirW.y * t, 0.0) * WATER_UW_GODRAYS_DEPTH_ATTEN);
            scatterSum += lit * shaft * depthAtten;
        }
    }

    vec3 sunTint = mix(vec3(rgbToLuma(directIrradiance)), directIrradiance, 0.65);
    vec3 beamColor = mix(vec3(0.14, 0.82, 0.98), vec3(0.55, 0.96, 1.00),
                         clamp((phase - 1.5) * 0.12, 0.0, 0.72));
    beamColor = waterRainDesatColor(beamColor);
    return sunTint * beamColor * (scatterSum * stepWeight * phase * WATER_UW_GODRAYS_STRENGTH * rainFade * envLight);
}
#endif

// 相机在水中的整屏比尔-朗伯吸收、方向性水雾与焦散对齐阳光光柱（composite_fog 消费）。
void applyUnderwaterFog(inout vec3 color, vec3 viewPos, bool skyPixel,
                        vec3 lightDirWorld, vec3 directIrradiance, vec3 skyAmbient) {
    float dist = skyPixel ? 1e6 : length(viewPos); // 天空像素按满雾处理
    vec3 viewDirW = normalize(viewToWorldDirection(viewPos));
    vec3 fogLit = waterUnderwaterFogColor(viewDirW, lightDirWorld, directIrradiance, skyAmbient);
    color *= exp(-waterUwAbsorption() * dist);
    color = mix(color, fogLit, 1.0 - exp(-dist / WATER_UW_VISIBILITY));
#if defined(WATER_UW_GODRAYS) && defined(CAUSTICS_3D_SAMPLER) && !defined(DIM_NO_SHADOW) && !defined(DIM_NO_DIRECT_LIGHT)
    color += waterUnderwaterGodrays(viewDirW, lightDirWorld, directIrradiance, dist);
#endif
}
#endif

#endif

#endif
