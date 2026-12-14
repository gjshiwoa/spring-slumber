// 阴影可见性采样：shadowtex0 黄金螺旋 PCF + shadowtex1/shadowcolor0 彩色与水焦散阴影，另含屏幕空间追踪阴影
// 依赖：constants.glsl、uniforms.glsl、utils/color.glsl、utils/space.glsl、utils/noise.glsl
// 启用 VOXY 时另需先引入 compat/voxy/scene.glsl（仅片段阶段）
#ifndef LIB_SHADOW_GLSL
#define LIB_SHADOW_GLSL

#ifdef STAGE_FRAGMENT

// 阴影贴图采样（返回 RGB 透射可见性，1 = 全亮）；ndl 须传未截断原始值以保证 SSS 背光面法向偏移有效
// 水下视角下焦散强度随接收面天光 lmSky 平方衰减
vec3 sampleShadowVisibility(vec3 relativeWorldPos, vec3 normalWorld, float ndl, float distWorld,
                            float sssStrength, float lmSky) {
    if (distWorld > shadowDistance) return vec3(1.0);

    // 世界空间法向偏移（随距离与坡度放大），避免自阴影痤疮
    vec3 shadowOrigin = relativeWorldPos
                      + normalWorld * (SHADOW_BIAS_NORMAL * (1.0 + distWorld * 0.01)
                                       * (2.0 - clamp(ndl, 0.0, 1.0)));

    float distortFactor;
    vec3 shadowPos = relativeWorldToShadowScreen(shadowOrigin, distortFactor);
    if (any(notEqual(clamp(shadowPos.xy, 0.0, 1.0), shadowPos.xy))) return vec3(1.0);
    shadowPos.z -= SHADOW_BIAS_DEPTH;

    // 软半径按扭曲因子补偿纹素密度，保持世界半径一致
    float radiusTexels = SHADOW_RADIUS_BASE
                       + SHADOW_RADIUS_DIST * clamp(distWorld / shadowDistance, 0.0, 1.0)
                       + 2.0 * rainStrength
                       + SSS_SOFT_RADIUS_MAX * sssStrength;
    float radius = radiusTexels / (distortFactor * float(shadowMapResolution));

    int sampleCount = radiusTexels > SHADOW_PCF_LOW_TIER_TEXELS
                    ? SHADOW_PCF_SAMPLES : SHADOW_PCF_SAMPLES_LOW;

    // 水下视角焦散水深衰减（lmSky 平方）
    float causticBoost = WATER_CAUSTICS_BOOST * (isEyeInWater == 1 ? lmSky * lmSky : 1.0);

    // 时域 Bayer 驱动盘旋转（基准方向查表，每像素仅一对 sincos）
    float noise = temporalBayer64(gl_FragCoord.xy);
    float phi = noise * (GOLDEN_ANGLE + TAU * 17.3333333);
    vec2 rot = vec2(cos(phi), sin(phi));
    mat2 rotM = mat2(rot.x, rot.y, -rot.y, rot.x);

    vec3 visibilitySum = vec3(0.0);
    for (int i = 0; i < sampleCount; i++) {
        float r = sqrt((float(i) + noise) / float(sampleCount)) * radius;
        vec2 tapUv = shadowPos.xy + r * (rotM * SHADOW_PCF_DIRS[i]);

        // shadowtex0 硬件比较（含半透明几何）
        float allVis = textureLod(shadowtex0, vec3(tapUv, shadowPos.z), 0.0);

        vec3 tapVisibility = vec3(allVis);
        if (allVis < 1.0) {
            // shadowtex1 区分不透明与半透明遮挡：半透明取 shadowcolor0 透射色（水标记直接线性放大重建 HDR 焦散）
            ivec2 tapTexel = clamp(ivec2(tapUv * float(shadowMapResolution)),
                                   ivec2(0), ivec2(shadowMapResolution - 1));
            float opaqueVis = step(shadowPos.z, texelFetch(shadowtex1, tapTexel, 0).r);
            if (opaqueVis > 0.0) {
                vec4 transmit = texelFetch(shadowcolor0, tapTexel, 0);
                vec3 transmission = transmit.a < SHADOW_COLOR_WATER_TEST
                                  ? transmit.rgb * causticBoost
                                  : srgbToLinear(transmit.rgb);
                tapVisibility = mix(transmission, vec3(1.0), allVis);
            }
        }
        visibilitySum += tapVisibility;
    }
    vec3 visibility = visibilitySum / float(sampleCount);
#ifdef SHADOW_SCREEN_SPACE
    // 0.9D -> D 向全亮平滑淡出，交接给远景屏幕空间阴影
    visibility = mix(vec3(1.0), visibility,
                     remapSaturate(distWorld, SHADOW_SS_HANDOVER * shadowDistance, shadowDistance, 1.0, 0.0));
#endif
    return visibility;
}

#ifdef SHADOW_SCREEN_SPACE

// 屏幕空间追踪阴影（沿主光源方向世界空间 ray march，对 depthtex1 做 3D 距离窗命中判定）
// 兼顾近景接触影与超 shadowDistance 远景接管；命中按步序软化避免 TAA 历史抖动
float screenSpaceShadowVisibility(vec3 viewPos, vec3 normalView, float distWorld) {
    vec3 lightDirView = normalize(shadowLightPosition);

    // 近场沿用锚点曲线，远场线性增长步长与厚度窗、平方根增长起点偏移
    const float DIST_ANCHOR = 5.0;
    float distanceRamp = max(distWorld - DIST_ANCHOR, 0.0) / max(shadowDistance - DIST_ANCHOR, 1.0);
    float distanceRatio = distWorld / shadowDistance;
    float rayLength = mix(SHADOW_SS_LENGTH_NEAR, SHADOW_SS_LENGTH_FAR, distanceRamp);
    float biasRamp = distanceRamp > 1.0 ? sqrt(distanceRamp) : distanceRamp;
    float startBias = mix(SHADOW_SS_START_BIAS_NEAR, SHADOW_SS_START_BIAS_FAR, biasRamp);
    // D24 深度量化误差保护（仅估计原版投影深度，避免误外推到独立投影的 LOD 远景）
    float nativeViewDepth = min(abs(viewPos.z), far);
    float depthBias = SHADOW_SS_DEPTH_BIAS_ULPS * nativeViewDepth * nativeViewDepth /
                      (8388608.0 * max(abs(gbufferProjection[3].z), 1e-6));
    startBias = max(startBias, min(depthBias, SHADOW_SS_START_BIAS_FAR));
    float thickness = remapSaturate(pow(min(distanceRatio, 1.0), 4.0),
                                    DIST_ANCHOR / shadowDistance, 1.0,
                                    SHADOW_SS_THICKNESS_NEAR, SHADOW_SS_THICKNESS_FAR)
                      * max(distanceRatio, 1.0);
    float thicknessSq = thickness * thickness;

    vec3 origin = viewPos + (lightDirView + normalView) * startBias;

    float dither = temporalBayer64(gl_FragCoord.xy);
    float stepLen = rayLength / float(SHADOW_SS_STEPS);
    vec3 stepVec = lightDirView * stepLen;

    // 端点齐次插值投影（与逐点投影等价）及视锥常数闭式重建系数出循环
    vec4 clipOrigin = gbufferProjection * vec4(origin, 1.0);
    vec4 clipStep = gbufferProjection * vec4(stepVec, 0.0);

    float projC = gbufferProjection[2].z;
    float projD = gbufferProjection[3].z;
    vec2 projXY = 1.0 / vec2(gbufferProjection[0].x, gbufferProjection[1].y);

    // 折叠 NDC -> buffer UV 仿射变换（含 TAA/TAAU 抖动）与纹素中心反算系数
    vec2 bufJitter = applyJitter(vec2(0.0));
    vec2 halfScale = (applyJitter(vec2(1.0)) - bufJitter) * 0.5;
    vec2 bufOffset = halfScale + bufJitter;
    vec2 bufferSize = vec2(viewWidth, viewHeight);
    vec2 inverseHalfScale = 1.0 / halfScale;
    vec2 sceneNdcScale = inverseHalfScale / bufferSize;
    vec2 sceneNdcOffset = -bufOffset * inverseHalfScale;
#if defined(TAAU) || defined(SR_UPSCALE)
    vec2 bufferLimit = renderRegionScale();
#else
    vec2 bufferLimit = vec2(1.0);
#endif

    for (int i = 0; i < SHADOW_SS_STEPS; i++) {
        float t = float(i) + dither;

        // clip.w <= 0 表示射线越过近平面到相机后方，必须提前终止
        vec4 clip = clipOrigin + t * clipStep;
        if (clip.w <= 0.0) break;

        float invW = 1.0 / clip.w;
        vec2 ndc = clip.xy * invW;

        vec2 bufUv = ndc * halfScale + bufOffset;
        if (any(lessThan(bufUv, vec2(0.0))) || any(greaterThanEqual(bufUv, bufferLimit))) break;

        ivec2 scenePixel = clamp(ivec2(bufUv * bufferSize), ivec2(0), ivec2(bufferSize) - 1);
        float depth = texelFetch(depthtex1, scenePixel, 0).r;
#ifndef VOXY
        if (depth >= 1.0) continue;
#endif
        if (depth < TAA_HAND_DEPTH) continue;

        vec3 p = origin + t * stepVec;
        vec2 sceneNdc = (vec2(scenePixel) + 0.5) * sceneNdcScale + sceneNdcOffset;
        vec3 scene = vec3(sceneNdc * projXY, -1.0) * (projD / (depth * 2.0 - 1.0 + projC));
#ifdef VOXY
        if (!voxyOpaqueBackgroundPosition(vec2(scenePixel) + 0.5, bufJitter, depth, scene))
            continue;
#endif
        // 场景点在射线点前方且落入厚度窗即命中；贴面死区内满影，其后按步序软化
        if (dot(scene, scene) < dot(p, p) && dot(scene - p, scene - p) < thicknessSq)
            return max(float(i - SHADOW_SS_CONTACT_STEPS), 0.0) / float(SHADOW_SS_STEPS);
    }

    // miss 路径远场缩放与渲染边界向全亮淡出（命中分支已在循环内返回，保留远景接管影）
    float visibility = remapSaturate(distWorld, SHADOW_SS_HANDOVER * shadowDistance, shadowDistance,
                                     1.0, SHADOW_SS_FAR_SCALE);
    float edgeFade = remapSaturate(distWorld, SHADOW_SS_EDGE_START * far, SHADOW_SS_EDGE_END * far,
                                   1.0, 0.0);
    return mix(1.0, visibility, edgeFade);
}

#endif // SHADOW_SCREEN_SPACE

#endif

#endif
