// 水雾光照、水下方向散射雾与焦散对齐水下体积光柱（WATER_FOG 门控；顶点阶段估算水下真实水面高度，片段阶段渲染水雾与光柱）。
// 依赖：constants.glsl、uniforms.glsl（光柱另需 CAUSTICS_3D_SAMPLER、utils/packing.glsl）、utils/color.glsl、utils/space.glsl、utils/noise.glsl。
#ifndef LIB_WATER_FOG_GLSL
#define LIB_WATER_FOG_GLSL

#if defined(STAGE_VERTEX) && defined(WATER_FOG) && defined(WATER_UW_GODRAYS) && defined(CAUSTICS_3D_SAMPLER) && !defined(DIM_NO_SHADOW) && !defined(DIM_NO_DIRECT_LIGHT)
// 顶点阶段估算水下相机所在水体的真实水面高度（仅 isEyeInWater == 1 时执行，4 顶点零片元开销）：
// 以世界空间水平探针采样 shadowtex1/shadowtex0/shadowcolor0，过滤实心遮挡与未清屏旧残留，
// 优先采用相机正上方水面，被桥/崖遮挡时平滑回退至 3m/10m 邻域水面，保证与海底焦散同源零漂移对齐。
float waterEstimateSurfaceY(vec3 lightDirWorld) {
    vec3 eyeRelWorld = gbufferModelViewInverse[3].xyz;
    float eyeWorldY = eyeRelWorld.y + cameraPosition.y;
    if (isEyeInWater != 1 || lightDirWorld.y <= 1e-4) return eyeWorldY;

    float metersPerShadowZ = 2.0 / max(abs(shadowProjection[2][2]) * SHADOW_DEPTH_SCALE, 1e-6);
    float shadowResF = float(shadowMapResolution);
    ivec2 maxShadowTexel = ivec2(shadowMapResolution - 1);

    const vec2 probes[9] = vec2[9](
        vec2(  0.0,   0.0),
        vec2(  3.0,   0.0), vec2( -3.0,   0.0), vec2(  0.0,   3.0), vec2(  0.0,  -3.0),
        vec2( 10.0,   0.0), vec2(-10.0,   0.0), vec2(  0.0,  10.0), vec2(  0.0, -10.0)
    );

    float ySum = 0.0;
    float count = 0.0;
    for (int i = 0; i < 9; i++) {
        // 中心命中即代表相机正上方开阔水面；近环命中则不再扩大到远环，避免误采远处不同海拔水池
        if ((i == 1 || i == 5) && count > 0.0) break;

        float dummyDistort;
        vec3 sp = relativeWorldToShadowScreen(eyeRelWorld + vec3(probes[i].x, 0.0, probes[i].y), dummyDistort);
        if (any(notEqual(clamp(sp.xy, 0.0, 1.0), sp.xy))) continue;

        float spZ = sp.z - SHADOW_BIAS_DEPTH;
        // 严格以 shadowtex1 > 0.5 && shadowtex0 < 0.5 门控：排除实心遮挡及 shadowcolor0 未清屏旧残留
        ivec2 texel = clamp(ivec2(sp.xy * shadowResF), ivec2(0), maxShadowTexel);
        float o = step(spZ, texelFetch(shadowtex1, texel, 0).r);
        float v = textureLod(shadowtex0, vec3(sp.xy, spZ), 0.0);
        if (o > 0.5 && v < 0.5) {
            vec4 sc = texelFetch(shadowcolor0, texel, 0);
            if (sc.a < SHADOW_COLOR_WATER_TEST) {
                float waterShadowZ = unpack2x8To16(sc.rg);
                if (sp.z >= waterShadowZ - 1e-4) {
                    float sunWaterDist = max(sp.z - waterShadowZ, 0.0) * metersPerShadowZ;
                    ySum += eyeWorldY + sunWaterDist * lightDirWorld.y;
                    count += 1.0;
                }
            }
        }
    }
    return count > 0.0 ? (ySum / count) : eyeWorldY;
}
#endif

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
    vec3 sunTint = mix(vec3(rgbToLuma(directIrradiance)), directIrradiance, 0.50);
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

    // 沿主光源方向求前向散射（与日盘及体积光柱汇聚点一致）；开启体积光柱时收敛无阴影漫散光晕，避免冲灰背光轮廓
    float cosTheta = clamp(dot(dirWorld, lightDirWorld), -1.0, 1.0);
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
vec3 waterUnderwaterGodrays(vec3 viewDirW, vec3 lightDirWorld, vec3 directIrradiance,
                            float maxDist, float waterSurfaceY) {
    float envLight = waterUwEnvLight();
    float rainFade = 1.0 - 0.85 * rainStrength;
    if (maxDist <= 0.05 || rainFade <= 0.01 || envLight <= 0.02
        || rgbToLuma(directIrradiance) <= 1e-4) {
        return vec3(0.0);
    }

    // 按斯涅尔定律沿水下折射光线反投至真实水面交点（与 caustics.glsl 完全同源对齐）：
    // 水面枢轴 waterSurfaceY 消除 y=0 海拔伪漂移，折射方向 refrLightDir 同步驱动 Mie 前向高峰与 Snell 窗口太阳汇聚
    const float invWaterIor = 1.0 / WATER_REFRAT_IOR;
    float refrY = sqrt(max(1.0 - dot(lightDirWorld.xz, lightDirWorld.xz) * (invWaterIor * invWaterIor), 1e-4));
    vec3 refrLightDir = vec3(lightDirWorld.x * invWaterIor, refrY, lightDirWorld.z * invWaterIor);
    vec2 refrSlope = refrLightDir.xz / refrLightDir.y;

    float cosTheta = clamp(dot(viewDirW, refrLightDir), -1.0, 1.0);
    // 双层 Mie(HG) 相函数：宽瓣保侧视光柱层次，窄前向瓣经 C^∞ 软限幅拉出太阳方向高峰
    float phaseWide = waterUwPhaseHG(cosTheta, WATER_UW_GODRAYS_PHASE_G1);
    float phasePeakRaw = waterUwPhaseHG(cosTheta, WATER_UW_GODRAYS_PHASE_G2);
    float phasePeak = phasePeakRaw / (1.0 + phasePeakRaw * WATER_UW_GODRAYS_PHASE_PEAK_K);
    float phase = WATER_UW_GODRAYS_PHASE_W1 * phaseWide
                + WATER_UW_GODRAYS_PHASE_W2 * phasePeak;

    // 预计算阴影与 3D 焦散投影射线（关于步距 t 线性，按向量顺序变换免逐像素 mat4*mat4）
    vec3 eyeRelWorld = gbufferModelViewInverse[3].xyz;
    vec3 shadowOrigin = (shadowProjection * (shadowModelView * vec4(eyeRelWorld, 1.0))).xyz;
    vec3 shadowDir = (shadowProjection * vec4(mat3(shadowModelView) * viewDirW, 0.0)).xyz;

    // 与 caustics.glsl 严格同源的水面斯涅尔折射投影 + 90° 正交交叉层（消除单向波纹在侧视方向的各向异性盲区）
    vec2 driftMacro = CAUSTICS_WIND_DIR * (frameTimeCounter * CAUSTICS_DRIFT_SPEED);
    float eyeWaterDepth = waterSurfaceY - (eyeRelWorld.y + cameraPosition.y);
    vec2 eyeProj = eyeRelWorld.xz + eyeWaterDepth * refrSlope;
    vec2 stepProj = viewDirW.xz - viewDirW.y * refrSlope;
    vec2 causticUvOrigin = fract(cameraPosition.xz / CAUSTICS_TILE_SIZE - driftMacro)
                         + eyeProj / CAUSTICS_TILE_SIZE;
    vec2 causticUvStep = stepProj / CAUSTICS_TILE_SIZE;

    const float crossTile = CAUSTICS_TILE_SIZE * 0.87;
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

    float shadowResF = float(shadowMapResolution);
    ivec2 maxShadowTexel = ivec2(shadowMapResolution - 1);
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
            ivec2 shadowTx = clamp(ivec2(spXY * shadowResF), ivec2(0), maxShadowTexel);
            lit = step(spZ - 0.0002, texelFetch(shadowtex1, shadowTx, 0).r);
        }
        if (lit > 1e-3) {
            // 解码 R8 sqrt 压缩的 3D 光学焦散，保留暗隙与亮丝凸对比并软限幅防单帧萤火虫
            float s1 = textureLod(CAUSTICS_3D_SAMPLER, vec3(causticUvOrigin + causticUvStep * t, zMacro), 0.0).r;
            float s2 = textureLod(CAUSTICS_3D_SAMPLER, vec3(crossUvOrigin   + crossUvStep   * t, zCross), 0.0).r;
            float i1 = s1 * s1 * CAUSTICS_TEX_MAX;
            float i2 = s2 * s2 * CAUSTICS_TEX_MAX;
            float p1 = max(i1 - 0.55, 0.0);
            float p2 = max(i2 - 0.55, 0.0);
            float b1 = (p1 * p1) / (1.0 + 0.28 * p1);
            float b2 = (p2 * p2) / (1.0 + 0.28 * p2);
            float prod = b1 * b2;
            float causticShaft = 0.06 + 1.08 * (b1 + b2) + 0.32 * prod / (1.0 + 0.12 * prod);
            float uvFootprint = uvFootprintScale / oneMinusUCdf;
            float shaft = mix(0.63, causticShaft, 1.0 / (1.0 + uvFootprint * uvFootprint * 0.45));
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
                        vec3 lightDirWorld, vec3 directIrradiance, vec3 skyAmbient,
                        float waterSurfaceY) {
    float dist = skyPixel ? 1e6 : length(viewPos); // 天空像素按满雾处理
    vec3 viewDirW = normalize(viewToWorldDirection(viewPos));
    vec3 fogLit = waterUnderwaterFogColor(viewDirW, lightDirWorld, directIrradiance, skyAmbient);
    color *= exp(-waterUwAbsorption() * dist);
    color = mix(color, fogLit, 1.0 - exp(-dist / WATER_UW_VISIBILITY));
#if defined(WATER_UW_GODRAYS) && defined(CAUSTICS_3D_SAMPLER) && !defined(DIM_NO_SHADOW) && !defined(DIM_NO_DIRECT_LIGHT)
    color += waterUnderwaterGodrays(viewDirW, lightDirWorld, directIrradiance, dist, waterSurfaceY);
#endif
}
#endif

#endif

#endif
