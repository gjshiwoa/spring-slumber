// 阴影可见性采样：shadowtex0 黄金螺旋 PCF + shadowtex1/shadowcolor0 彩色透射与水柱深度的屏幕分辨率焦散，另含屏幕空间追踪阴影
// 依赖：constants.glsl、uniforms.glsl、utils/color.glsl、utils/packing.glsl、utils/space.glsl、utils/noise.glsl、lighting/caustics.glsl
// 启用远景 LOD（VOXY / DISTANT_HORIZONS）时另需先引入 compat/lod/scene.glsl（仅片段阶段）
#ifndef LIB_SHADOW_GLSL
#define LIB_SHADOW_GLSL

#ifdef STAGE_FRAGMENT

// 单 tap 半透明透射累计（消费已并发预取的 shadowcolor0 纹素，免去逐 tap 串行 LGSB 停顿）
void shadowAccumTranslucent(vec4 transmit, float transWeight, float shadowZ, float metersPerShadowZ,
                            inout vec3 airGlassVisSum, inout float waterVisSum, inout float waterDistSum) {
    if (transmit.a < SHADOW_COLOR_WATER_TEST) {
        float waterShadowZ = unpack2x8To16(transmit.rg);
        float sunWaterDist = max(shadowZ - waterShadowZ, 0.0) * metersPerShadowZ;
        waterVisSum += transWeight;
        waterDistSum += transWeight * sunWaterDist;
    } else {
        airGlassVisSum += transWeight * srgbToLinear(transmit.rgb);
    }
}

// 6-tap 解耦批处理 PCF：单份实现供 6/12-tap 循环复用，避免 3 倍内联膨胀与寄存器暴涨；
// 并发发射 6 次 shadowtex0 硬件比较，全亮批零接触 shadowtex1/shadowcolor0；
// 各遮挡点按 6-way 全并发比较不透明深度并预取 shadowcolor0，避免低 Occupancy 下拆批引入串行 LGSB 停顿。
void shadowPcfBatch6(vec2 centerUv, float shadowZ, mat2 scaledRot, float metersPerShadowZ, int offsetBase,
                     inout vec3 airGlassVisSum, inout float waterVisSum, inout float waterDistSum) {
    vec2 uv0 = centerUv + scaledRot * SHADOW_PCF_OFFSETS[offsetBase];
    vec2 uv1 = centerUv + scaledRot * SHADOW_PCF_OFFSETS[offsetBase + 1];
    vec2 uv2 = centerUv + scaledRot * SHADOW_PCF_OFFSETS[offsetBase + 2];
    vec2 uv3 = centerUv + scaledRot * SHADOW_PCF_OFFSETS[offsetBase + 3];
    vec2 uv4 = centerUv + scaledRot * SHADOW_PCF_OFFSETS[offsetBase + 4];
    vec2 uv5 = centerUv + scaledRot * SHADOW_PCF_OFFSETS[offsetBase + 5];

    float v0 = textureLod(shadowtex0, vec3(uv0, shadowZ), 0.0);
    float v1 = textureLod(shadowtex0, vec3(uv1, shadowZ), 0.0);
    float v2 = textureLod(shadowtex0, vec3(uv2, shadowZ), 0.0);
    float v3 = textureLod(shadowtex0, vec3(uv3, shadowZ), 0.0);
    float v4 = textureLod(shadowtex0, vec3(uv4, shadowZ), 0.0);
    float v5 = textureLod(shadowtex0, vec3(uv5, shadowZ), 0.0);

    float vSum = v0 + v1 + v2 + v3 + v4 + v5;
    airGlassVisSum += vec3(vSum);
    if (vSum >= 6.0) return;

    float shadowResF = float(shadowMapResolution);
    ivec2 maxShadowTexel = ivec2(shadowMapResolution - 1);
    ivec2 tx0 = clamp(ivec2(uv0 * shadowResF), ivec2(0), maxShadowTexel);
    ivec2 tx1 = clamp(ivec2(uv1 * shadowResF), ivec2(0), maxShadowTexel);
    ivec2 tx2 = clamp(ivec2(uv2 * shadowResF), ivec2(0), maxShadowTexel);
    ivec2 tx3 = clamp(ivec2(uv3 * shadowResF), ivec2(0), maxShadowTexel);
    ivec2 tx4 = clamp(ivec2(uv4 * shadowResF), ivec2(0), maxShadowTexel);
    ivec2 tx5 = clamp(ivec2(uv5 * shadowResF), ivec2(0), maxShadowTexel);

    // shadowtex1 保持原始深度（供 RSM 使用），此处 6-way 并发显式比较不透明遮挡
    float o0 = v0 < 1.0 ? step(shadowZ, texelFetch(shadowtex1, tx0, 0).r) : 1.0;
    float o1 = v1 < 1.0 ? step(shadowZ, texelFetch(shadowtex1, tx1, 0).r) : 1.0;
    float o2 = v2 < 1.0 ? step(shadowZ, texelFetch(shadowtex1, tx2, 0).r) : 1.0;
    float o3 = v3 < 1.0 ? step(shadowZ, texelFetch(shadowtex1, tx3, 0).r) : 1.0;
    float o4 = v4 < 1.0 ? step(shadowZ, texelFetch(shadowtex1, tx4, 0).r) : 1.0;
    float o5 = v5 < 1.0 ? step(shadowZ, texelFetch(shadowtex1, tx5, 0).r) : 1.0;

    float w0 = max(o0 - v0, 0.0);
    float w1 = max(o1 - v1, 0.0);
    float w2 = max(o2 - v2, 0.0);
    float w3 = max(o3 - v3, 0.0);
    float w4 = max(o4 - v4, 0.0);
    float w5 = max(o5 - v5, 0.0);
    if (max(max(w0, w1), max(max(w2, w3), max(w4, w5))) <= 1e-4) return;

    // 并发发射全部半透明 tap 的 shadowcolor0 读取，将河床/彩玻 6 次串行停顿折叠为 1 次延迟
    vec4 t0 = w0 > 1e-4 ? texelFetch(shadowcolor0, tx0, 0) : vec4(0.0);
    vec4 t1 = w1 > 1e-4 ? texelFetch(shadowcolor0, tx1, 0) : vec4(0.0);
    vec4 t2 = w2 > 1e-4 ? texelFetch(shadowcolor0, tx2, 0) : vec4(0.0);
    vec4 t3 = w3 > 1e-4 ? texelFetch(shadowcolor0, tx3, 0) : vec4(0.0);
    vec4 t4 = w4 > 1e-4 ? texelFetch(shadowcolor0, tx4, 0) : vec4(0.0);
    vec4 t5 = w5 > 1e-4 ? texelFetch(shadowcolor0, tx5, 0) : vec4(0.0);

    if (w0 > 1e-4) shadowAccumTranslucent(t0, w0, shadowZ, metersPerShadowZ, airGlassVisSum, waterVisSum, waterDistSum);
    if (w1 > 1e-4) shadowAccumTranslucent(t1, w1, shadowZ, metersPerShadowZ, airGlassVisSum, waterVisSum, waterDistSum);
    if (w2 > 1e-4) shadowAccumTranslucent(t2, w2, shadowZ, metersPerShadowZ, airGlassVisSum, waterVisSum, waterDistSum);
    if (w3 > 1e-4) shadowAccumTranslucent(t3, w3, shadowZ, metersPerShadowZ, airGlassVisSum, waterVisSum, waterDistSum);
    if (w4 > 1e-4) shadowAccumTranslucent(t4, w4, shadowZ, metersPerShadowZ, airGlassVisSum, waterVisSum, waterDistSum);
    if (w5 > 1e-4) shadowAccumTranslucent(t5, w5, shadowZ, metersPerShadowZ, airGlassVisSum, waterVisSum, waterDistSum);
}

// 有效阴影贴图覆盖半径：启用远景 LOD 且原版视距小于 shadowDistance 时，
// 阴影贴图不含远景 LOD 投射，须在 min(shadowDistance, far) 处提前交接给屏幕空间阴影防过渡亮带。
float effectiveShadowDistance() {
#ifdef LOD_ACTIVE
    return min(shadowDistance, max(far, 16.0));
#else
    return shadowDistance;
#endif
}

// 阴影贴图采样（返回 RGB 透射可见性，1 = 全亮）；ndl 须传未截断原始值以保证 SSS 背光面法向偏移有效
// 水面透射按精确水柱光程施加比尔-朗伯日光吸收并乘以 waterSkyAtten（水上俯视对齐水下天光衰减），在 PCF 批外求值全分辨率焦散
vec3 sampleShadowVisibility(vec3 relativeWorldPos, vec3 normalWorld, vec3 lightDirWorld,
                            float ndl, float distWorld, float sssStrength, float noise,
                            float waterSkyAtten) {
    float effShadowDist = effectiveShadowDistance();
    if (distWorld > effShadowDist) return vec3(1.0);

    // 世界空间法向偏移（随距离与坡度放大），避免自阴影痤疮；
    // 植被背光面翻转偏移方向并按 |ndl| 对称缩放，防止薄片纸片自遮挡吞掉 SSS 与水焦散
    float biasNdl = sssStrength > 0.0 ? abs(ndl) : clamp(ndl, 0.0, 1.0);
    vec3 biasNormal = (sssStrength > 0.0 && ndl < 0.0) ? -normalWorld : normalWorld;
    vec3 shadowOrigin = relativeWorldPos
                      + biasNormal * (SHADOW_BIAS_NORMAL * (1.0 + distWorld * 0.01)
                                      * (2.0 - biasNdl));

    float distortFactor;
    vec3 shadowPos = relativeWorldToShadowScreen(shadowOrigin, distortFactor);
    if (any(notEqual(clamp(shadowPos.xy, 0.0, 1.0), shadowPos.xy))) return vec3(1.0);
    shadowPos.z -= SHADOW_BIAS_DEPTH;

    // 软半径按扭曲因子补偿纹素密度，保持世界半径一致；
    // 雨天与远界交接区保留宽半径但停用 12-tap（由 Bayer64 旋转 + TAA 平滑），避免弱光/淡出区采样翻倍
    float baseRadiusTexels = SHADOW_RADIUS_BASE
                           + SHADOW_RADIUS_DIST * clamp(distWorld / shadowDistance, 0.0, 1.0)
                           + SSS_SOFT_RADIUS_MAX * sssStrength;
    float radiusTexels = baseRadiusTexels + 2.0 * rainStrength;
    float radius = radiusTexels / (distortFactor * float(shadowMapResolution));
#ifdef SHADOW_SCREEN_SPACE
    bool highTier = baseRadiusTexels > SHADOW_PCF_LOW_TIER_TEXELS
                 && distWorld < SHADOW_SS_HANDOVER * effShadowDist;
#else
    bool highTier = baseRadiusTexels > SHADOW_PCF_LOW_TIER_TEXELS;
#endif

    // 阴影窗口深度差 -> 沿太阳光线世界距离（米）的精确换算系数
    float metersPerShadowZ = 2.0 / max(abs(shadowProjection[2][2]) * SHADOW_DEPTH_SCALE, 1e-6);

    // 时域 Bayer 驱动盘旋转并预乘半径（每像素仅一对 sincos，零循环内 sqrt）
    float phi = noise * (GOLDEN_ANGLE + TAU * 17.3333333);
    vec2 rot = vec2(cos(phi), sin(phi)) * radius;
    mat2 scaledRot = mat2(rot.x, rot.y, -rot.y, rot.x);

    vec3 airGlassVisSum = vec3(0.0);
    float waterVisSum = 0.0;
    float waterDistSum = 0.0;
    int batchCount = highTier ? 2 : 1;
    int baseOffset = highTier ? 0 : SHADOW_PCF_SAMPLES;
    for (int b = 0; b < batchCount; b++) {
        shadowPcfBatch6(shadowPos.xy, shadowPos.z, scaledRot, metersPerShadowZ, baseOffset + b * 6,
                        airGlassVisSum, waterVisSum, waterDistSum);
    }

    float invSamples = highTier ? (1.0 / float(SHADOW_PCF_SAMPLES)) : (1.0 / float(SHADOW_PCF_SAMPLES_LOW));
    vec3 visibility = airGlassVisSum * invSamples;
    float waterVis = waterVisSum * invSamples;
    if (waterVis > 1e-4 && waterSkyAtten > DIRECT_SKYLIGHT_GATE_EPS) {
        float sunWaterDist = waterDistSum / waterVisSum;
        vec3 waterTransmit = vec3(waterSkyAtten);
#ifdef WATER_FOG
        // 阳光穿透水柱的真实比尔-朗伯光谱吸收（水上俯视与水下统一）
        waterTransmit *= exp(-WATER_SUN_ABSORPTION * sunWaterDist);
#endif
#ifdef WATER_CAUSTICS
        // 沿光程换算真实垂直水深（y_water - y_bed），避免低日角钳制虚增水深
        float waterDepth = sunWaterDist * max(lightDirWorld.y, 0.0);
        waterTransmit *= waterCaustics(relativeWorldPos, lightDirWorld, normalWorld, waterDepth, distWorld);
#endif
        visibility += waterVis * waterTransmit;
    }
#ifdef SHADOW_SCREEN_SPACE
    // 0.9D -> D 向全亮平滑淡出，交接给远景屏幕空间阴影（低原版视距 + LOD 时按 min(shadowDistance, far) 交接）
    visibility = mix(vec3(1.0), visibility,
                     remapSaturate(distWorld, SHADOW_SS_HANDOVER * effShadowDist, effShadowDist, 1.0, 0.0));
#endif
    return visibility;
}

#ifdef SHADOW_SCREEN_SPACE

#if !defined(LOD_ACTIVE)
// 候选步线性 viewZ 厚度窗命中验证（仅窗口深度快筛通过后触发，免 3D 反投影与 6+ 跨循环寄存器）
bool ssShadowCandidateHit(float depth, float rayWinZ, float rayViewZ,
                          float projC, float projD, float zThickness) {
    if (depth >= rayWinZ || depth < TAA_HAND_DEPTH) return false;
    float sceneZ = -projD / (depth * 2.0 - 1.0 + projC);
    float dz = sceneZ - rayViewZ;
    return dz > 0.0 && dz < zThickness;
}
#elif defined(VOXY)
// Voxy 候选步线性 viewZ 厚度窗命中验证：无 Voxy 样本时退回原版窗口深度快筛免除法
bool ssShadowCandidateHitVoxy(float depth, float vxDepth, ivec2 vxPx, float rayWinZ, float rayViewZ,
                              float projC, float projD, VoxyDepthZParams vxParams, float zThickness) {
    if (depth < TAA_HAND_DEPTH) return false;
    float lodZ;
    if (!voxyDepthSampleToViewZ(vxDepth, vxPx, vxParams, lodZ)) {
        if (depth >= 1.0 || depth >= rayWinZ) return false;
        float sceneZ = -projD / (depth * 2.0 - 1.0 + projC);
        float dz = sceneZ - rayViewZ;
        return dz > 0.0 && dz < zThickness;
    }
    float sceneZ = lodZ;
    if (depth < 1.0) {
        float nativeZ = -projD / (depth * 2.0 - 1.0 + projC);
        sceneZ = max(nativeZ, lodZ);
    }
    float dz = sceneZ - rayViewZ;
    return dz > 0.0 && dz < zThickness;
}
#elif defined(DISTANT_HORIZONS)
// DH 候选步线性 viewZ 厚度窗命中验证：原版走窗口深度快筛，原版天空槽免除法直接比较 DH 闭式厚度窗
bool ssShadowCandidateHitDh(float depth, float dhDepth, float rayWinZ, float rayViewZ,
                            float projC, float projD, float dhProjC, float negDhProjD,
                            float zThickness) {
    if (depth < TAA_HAND_DEPTH) return false;
    if (depth < 1.0) {
        if (depth >= rayWinZ) return false;
        float sceneZ = -projD / (depth * 2.0 - 1.0 + projC);
        float dz = sceneZ - rayViewZ;
        return dz > 0.0 && dz < zThickness;
    }
    if (dhDepth <= 0.0 || dhDepth >= 1.0) return false;
    float denom = dhDepth * 2.0 - 1.0 + dhProjC;
    if (denom >= 0.0) return false;
    // sceneZ = negDhProjD / denom < 0；乘负 denom 翻转不等号：rayViewZ < sceneZ < rayViewZ + zThickness
    return negDhProjD < rayViewZ * denom && negDhProjD > (rayViewZ + zThickness) * denom;
}
#endif

// 屏幕空间追踪阴影（沿主光源方向世界空间渐进 ray march，对 depthtex1 与远景 LOD 深度做窗口深度快筛与厚度窗命中判定）
// 兼顾近景接触影与超 effShadowDist 远景接管：二次渐进步进让首步紧贴 1 格台阶，末步保持长程覆盖。
float screenSpaceShadowVisibility(vec3 viewPos, vec3 normalView, float distWorld, float ndl,
                                  vec3 lightDirView, vec2 jitterUv, float dither) {
    // 近中场按有效阴影距离从短接触影平滑过渡到接管长度；超出 effShadowDist 后按恒定斜率缓增，避免低 shadowDistance 放大 LOD 步长
    const float DIST_ANCHOR = 5.0;
    float effShadowDist = effectiveShadowDistance();
    float nearRamp = clamp((distWorld - DIST_ANCHOR) / max(effShadowDist - DIST_ANCHOR, 1.0), 0.0, 1.0);
    float farExtraDist = max(distWorld - effShadowDist, 0.0);
    float rayLength = mix(SHADOW_SS_LENGTH_NEAR, SHADOW_SS_LENGTH_FAR, nearRamp)
                    + farExtraDist * SHADOW_SS_LOD_LENGTH_SLOPE;
    float biasRamp = distWorld > effShadowDist ? sqrt(distWorld / max(effShadowDist, 1.0)) : nearRamp;
    float startBias = mix(SHADOW_SS_START_BIAS_NEAR, SHADOW_SS_START_BIAS_FAR, biasRamp);
    // D24 深度量化误差保护（仅估计原版投影深度，避免误外推到独立投影的 LOD 远景）
    float nativeViewDepth = min(abs(viewPos.z), far);
    float depthBias = SHADOW_SS_DEPTH_BIAS_ULPS * nativeViewDepth * nativeViewDepth /
                      (8388608.0 * max(abs(gbufferProjection[3].z), 1e-6));
    startBias = max(startBias, min(depthBias, SHADOW_SS_START_BIAS_FAR));
    float thickness = max(
        mix(SHADOW_SS_THICKNESS_NEAR, SHADOW_SS_THICKNESS_FAR, nearRamp * nearRamp),
        rayLength * SHADOW_SS_THICKNESS_RAY_RATIO
    ) * max(rayLength / SHADOW_SS_LENGTH_FAR, 1.0);

    // 共用起点偏移，背光面省略反向法线，避免射线起点进入表面。
    vec3 origin = viewPos + (lightDirView + (ndl > 0.0 ? normalView : vec3(0.0))) * startBias;

    // 近景 1 批 × 4 步接触影封缝，中远景 2 批 × 4 步接管实体与远景 LOD 影（命中首批即早退）
    const float invSteps = 1.0 / float(SHADOW_SS_STEPS);
    vec3 rayVec = lightDirView * rayLength;

    // 对称透视投影直算端点与全射线齐次偏移（与 screenToViewCanonical 同源，省 2 次 mat4 乘法）
    float projX = gbufferProjection[0].x;
    float projY = gbufferProjection[1].y;
    float projC = gbufferProjection[2].z;
    float projD = gbufferProjection[3].z;
    vec4 clipOrigin = vec4(origin.x * projX, origin.y * projY, origin.z * projC + projD, -origin.z);
    vec4 clipRay    = vec4(rayVec.x * projX, rayVec.y * projY, rayVec.z * projC, -rayVec.z);

    // 复用顶点传入的 vJitter 折叠 NDC -> buffer UV 仿射变换
#if defined(TAAU) || defined(SR_UPSCALE)
    vec2 bufferLimit = renderRegionScale();
#else
    vec2 bufferLimit = vec2(1.0);
#endif
    vec2 halfScale = bufferLimit * 0.5;
    vec2 bufOffset = halfScale + jitterUv;
    vec2 bufferSize = vec2(viewWidth, viewHeight);
    ivec2 maxPixel = ivec2(bufferSize) - 1;
    ivec2 originPixel = clamp(ivec2(gl_FragCoord.xy), ivec2(0), maxPixel);

    // 沿视线方向折算 viewZ 厚度窗（等价 3D 径向厚度），免去循环内 3D 反投影
    float zThickness = thickness * (abs(viewPos.z) / max(distWorld, 1e-4));
    float originViewZ = origin.z;
    float rayViewZSpan = rayVec.z;
    const float linWeight = 1.0 - SHADOW_SS_STEP_QUAD_WEIGHT;

#ifdef VOXY
    VoxyDepthZParams vxParams;
    voxyPrepareDepthZParams(vxDepthTexOpaque, jitterUv, vxParams);
#elif defined(DISTANT_HORIZONS)
    float dhProjC = dhProjection[2].z;
    float negDhProjD = -dhProjection[3].z;
#endif
    // 近景（实体阴影贴图覆盖区内）仅跑 1 批 × 4 步接触影封缝，超距后再跑满 2 批 × 4 步接管实体影与远景 LOD 影；
    // 保持 4-way 并发预取最大化低 Occupancy 下的内存级并行度（MLP），近景直接减半 depthtex1 往返次数
    int activeSteps = distWorld < effShadowDist * entityShadowDistanceMul
                    ? SHADOW_SS_CONTACT_STEPS : SHADOW_SS_STEPS;
    for (int i = 0; i < SHADOW_SS_STEPS; i += 4) {
        if (i >= activeSteps) break;
        float u0 = (float(i) + dither) * invSteps;
        float u1 = u0 + invSteps;
        float u2 = u1 + invSteps;
        float u3 = u2 + invSteps;

        float t0 = u0 * (linWeight + SHADOW_SS_STEP_QUAD_WEIGHT * u0);
        float t1 = u1 * (linWeight + SHADOW_SS_STEP_QUAD_WEIGHT * u1);
        float t2 = u2 * (linWeight + SHADOW_SS_STEP_QUAD_WEIGHT * u2);
        float t3 = u3 * (linWeight + SHADOW_SS_STEP_QUAD_WEIGHT * u3);

        vec4 c0 = clipOrigin + clipRay * t0;
        vec4 c1 = clipOrigin + clipRay * t1;
        vec4 c2 = clipOrigin + clipRay * t2;
        vec4 c3 = clipOrigin + clipRay * t3;

        if (c0.w <= 0.0) break;
        float iw0 = 1.0 / c0.w;
        vec2 uv0 = c0.xy * iw0 * halfScale + bufOffset;
        if (any(lessThan(uv0, vec2(0.0))) || any(greaterThanEqual(uv0, bufferLimit))) break;

        bool v1 = c1.w > 0.0;
        float iw1 = v1 ? (1.0 / c1.w) : 1.0;
        vec2 uv1 = c1.xy * iw1 * halfScale + bufOffset;
        v1 = v1 && all(greaterThanEqual(uv1, vec2(0.0))) && all(lessThan(uv1, bufferLimit));

        bool v2 = v1 && c2.w > 0.0;
        float iw2 = v2 ? (1.0 / c2.w) : 1.0;
        vec2 uv2 = c2.xy * iw2 * halfScale + bufOffset;
        v2 = v2 && all(greaterThanEqual(uv2, vec2(0.0))) && all(lessThan(uv2, bufferLimit));

        bool v3 = v2 && c3.w > 0.0;
        float iw3 = v3 ? (1.0 / c3.w) : 1.0;
        vec2 uv3 = c3.xy * iw3 * halfScale + bufOffset;
        v3 = v3 && all(greaterThanEqual(uv3, vec2(0.0))) && all(lessThan(uv3, bufferLimit));

        ivec2 px0 = clamp(ivec2(uv0 * bufferSize), ivec2(0), maxPixel);
        ivec2 px1 = v1 ? clamp(ivec2(uv1 * bufferSize), ivec2(0), maxPixel) : px0;
        ivec2 px2 = v2 ? clamp(ivec2(uv2 * bufferSize), ivec2(0), maxPixel) : px0;
        ivec2 px3 = v3 ? clamp(ivec2(uv3 * bufferSize), ivec2(0), maxPixel) : px0;

        // 跳过仍停留在起点同像素的样本，防止渐进近步在平地/逆光处误自遮挡
        bool h0 = px0 != originPixel;
        bool h1 = v1 && px1 != originPixel;
        bool h2 = v2 && px2 != originPixel;
        bool h3 = v3 && px3 != originPixel;

        float d0 = texelFetch(depthtex1, px0, 0).r;
        float d1 = texelFetch(depthtex1, px1, 0).r;
        float d2 = texelFetch(depthtex1, px2, 0).r;
        float d3 = texelFetch(depthtex1, px3, 0).r;

#ifdef VOXY
        ivec2 vpx0 = min(px0, vxParams.maxPixel);
        ivec2 vpx1 = min(px1, vxParams.maxPixel);
        ivec2 vpx2 = min(px2, vxParams.maxPixel);
        ivec2 vpx3 = min(px3, vxParams.maxPixel);
        float vx0 = (h0 && d0 >= TAA_HAND_DEPTH) ? texelFetch(vxDepthTexOpaque, vpx0, 0).r : 1.0;
        float vx1 = (h1 && d1 >= TAA_HAND_DEPTH) ? texelFetch(vxDepthTexOpaque, vpx1, 0).r : 1.0;
        float vx2 = (h2 && d2 >= TAA_HAND_DEPTH) ? texelFetch(vxDepthTexOpaque, vpx2, 0).r : 1.0;
        float vx3 = (h3 && d3 >= TAA_HAND_DEPTH) ? texelFetch(vxDepthTexOpaque, vpx3, 0).r : 1.0;

        if (h0 && ssShadowCandidateHitVoxy(d0, vx0, vpx0, c0.z * iw0 * 0.5 + 0.5, originViewZ + rayViewZSpan * t0,
                                           projC, projD, vxParams, zThickness))
            return max(float(i - SHADOW_SS_CONTACT_STEPS), 0.0) * invSteps;
        if (!v1) break;
        if (h1 && ssShadowCandidateHitVoxy(d1, vx1, vpx1, c1.z * iw1 * 0.5 + 0.5, originViewZ + rayViewZSpan * t1,
                                           projC, projD, vxParams, zThickness))
            return max(float(i + 1 - SHADOW_SS_CONTACT_STEPS), 0.0) * invSteps;
        if (!v2) break;
        if (h2 && ssShadowCandidateHitVoxy(d2, vx2, vpx2, c2.z * iw2 * 0.5 + 0.5, originViewZ + rayViewZSpan * t2,
                                           projC, projD, vxParams, zThickness))
            return max(float(i + 2 - SHADOW_SS_CONTACT_STEPS), 0.0) * invSteps;
        if (!v3) break;
        if (h3 && ssShadowCandidateHitVoxy(d3, vx3, vpx3, c3.z * iw3 * 0.5 + 0.5, originViewZ + rayViewZSpan * t3,
                                           projC, projD, vxParams, zThickness))
            return max(float(i + 3 - SHADOW_SS_CONTACT_STEPS), 0.0) * invSteps;
#elif defined(DISTANT_HORIZONS)
        // 仅对原版天空槽位并发发射 DH 不透明深度读取，保持 4-way 内存级并行度
        float dh0 = (h0 && d0 >= 1.0) ? texelFetch(DH_DEPTH_OPAQUE, px0, 0).r : 1.0;
        float dh1 = (h1 && d1 >= 1.0) ? texelFetch(DH_DEPTH_OPAQUE, px1, 0).r : 1.0;
        float dh2 = (h2 && d2 >= 1.0) ? texelFetch(DH_DEPTH_OPAQUE, px2, 0).r : 1.0;
        float dh3 = (h3 && d3 >= 1.0) ? texelFetch(DH_DEPTH_OPAQUE, px3, 0).r : 1.0;

        if (h0 && ssShadowCandidateHitDh(d0, dh0, c0.z * iw0 * 0.5 + 0.5, originViewZ + rayViewZSpan * t0,
                                         projC, projD, dhProjC, negDhProjD, zThickness))
            return max(float(i - SHADOW_SS_CONTACT_STEPS), 0.0) * invSteps;
        if (!v1) break;
        if (h1 && ssShadowCandidateHitDh(d1, dh1, c1.z * iw1 * 0.5 + 0.5, originViewZ + rayViewZSpan * t1,
                                         projC, projD, dhProjC, negDhProjD, zThickness))
            return max(float(i + 1 - SHADOW_SS_CONTACT_STEPS), 0.0) * invSteps;
        if (!v2) break;
        if (h2 && ssShadowCandidateHitDh(d2, dh2, c2.z * iw2 * 0.5 + 0.5, originViewZ + rayViewZSpan * t2,
                                         projC, projD, dhProjC, negDhProjD, zThickness))
            return max(float(i + 2 - SHADOW_SS_CONTACT_STEPS), 0.0) * invSteps;
        if (!v3) break;
        if (h3 && ssShadowCandidateHitDh(d3, dh3, c3.z * iw3 * 0.5 + 0.5, originViewZ + rayViewZSpan * t3,
                                         projC, projD, dhProjC, negDhProjD, zThickness))
            return max(float(i + 3 - SHADOW_SS_CONTACT_STEPS), 0.0) * invSteps;
#else
        if (h0 && ssShadowCandidateHit(d0, c0.z * iw0 * 0.5 + 0.5, originViewZ + rayViewZSpan * t0,
                                       projC, projD, zThickness))
            return max(float(i - SHADOW_SS_CONTACT_STEPS), 0.0) * invSteps;
        if (!v1) break;
        if (h1 && ssShadowCandidateHit(d1, c1.z * iw1 * 0.5 + 0.5, originViewZ + rayViewZSpan * t1,
                                       projC, projD, zThickness))
            return max(float(i + 1 - SHADOW_SS_CONTACT_STEPS), 0.0) * invSteps;
        if (!v2) break;
        if (h2 && ssShadowCandidateHit(d2, c2.z * iw2 * 0.5 + 0.5, originViewZ + rayViewZSpan * t2,
                                       projC, projD, zThickness))
            return max(float(i + 2 - SHADOW_SS_CONTACT_STEPS), 0.0) * invSteps;
        if (!v3) break;
        if (h3 && ssShadowCandidateHit(d3, c3.z * iw3 * 0.5 + 0.5, originViewZ + rayViewZSpan * t3,
                                       projC, projD, zThickness))
            return max(float(i + 3 - SHADOW_SS_CONTACT_STEPS), 0.0) * invSteps;
#endif
    }

    // miss 路径远场缩放与渲染边界向全亮淡出（命中分支已在循环内返回，保留远景接管影）
    float visibility = remapSaturate(distWorld, SHADOW_SS_HANDOVER * effShadowDist, effShadowDist,
                                     1.0, SHADOW_SS_FAR_SCALE);
    float edgeFade = remapSaturate(distWorld, SHADOW_SS_EDGE_START * far, SHADOW_SS_EDGE_END * far,
                                   1.0, 0.0);
    return mix(1.0, visibility, edgeFade);
}

#endif // SHADOW_SCREEN_SPACE

#endif

#endif
