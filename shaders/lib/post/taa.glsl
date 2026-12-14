// 轻量 TAA / TAAU：相位感知 3x3 重建、曝光归一化 Reinhard-YCoCg 域累积与线性深度区间校验。
// 依赖：constants.glsl、uniforms.glsl、utils/color.glsl、utils/filters.glsl、utils/space.glsl、utils/noise.glsl；
// VOXY 另需 compat/voxy/scene.glsl。
#ifndef LIB_POST_TAA_GLSL
#define LIB_POST_TAA_GLSL
#ifdef STAGE_FRAGMENT

vec3 closestDepthCross(ivec2 pixel, float centerDepth, ivec2 resolution) {
    ivec2 closestPixel = pixel;
    float closestDepth = centerDepth;
    for (int i = 0; i < 4; i++) {
        ivec2 tapPixel = clamp(pixel + taaCrossOffsets[i], ivec2(0), resolution - 1);
        float tapDepth = texelFetch(depthtex0, tapPixel, 0).r;
        if (tapDepth < closestDepth) {
            closestPixel = tapPixel;
            closestDepth = tapDepth;
        }
    }
    return vec3((vec2(closestPixel) + 0.5) / vec2(resolution), closestDepth);
}

#ifdef VOXY
// 十字邻域选取最近真实观察深度，并保留 LOD 重建位置供重投影。
vec3 closestVoxyDepthCross(ivec2 pixel, ivec2 resolution, vec2 jitterUv,
                           out vec3 anchorViewPos, out bool isSky, out bool isHand) {
    ivec2 closestPixel = pixel;
    float closestDepth = 1.0;
    float closestDistance = 1e30;
    isSky = true;
    isHand = false;
    for (int i = 0; i < 5; i++) {
        ivec2 tapPixel = i == 0 ? pixel : clamp(pixel + taaCrossOffsets[i - 1], ivec2(0), resolution - 1);
        vec2 bufferPx = vec2(tapPixel) + 0.5;
        float nativeDepth = texelFetch(depthtex0, tapPixel, 0).r;
        vec2 fullUv = applyInverseJitter(bufferPx / vec2(viewWidth, viewHeight), jitterUv);
        vec3 viewPos = screenToViewCanonical(fullUv, nativeDepth);
        bool lodSurface;
        bool valid = voxyScenePosition(bufferPx, jitterUv, nativeDepth, true, viewPos, lodSurface);
        bool hand = valid && !lodSurface && nativeDepth < TAA_HAND_DEPTH;
        float distance = valid ? (hand ? nativeDepth - 1.0 : -viewPos.z) : 1e30;
        if (i == 0 || distance < closestDistance) {
            closestPixel = tapPixel;
            closestDepth = nativeDepth;
            closestDistance = distance;
            anchorViewPos = viewPos;
            isSky = !valid;
            isHand = hand;
        }
    }
    return vec3((vec2(closestPixel) + 0.5) / vec2(resolution), closestDepth);
}
#endif

float taaLuma(vec3 color) { return color.x * 0.25 + color.y * 0.5 + color.z * 0.25; }
vec3 taaTonemap(vec3 color) { return color / (1.0 + taaLuma(color)); }
vec3 taaRgbToWorking(vec3 color) {
    vec3 ycocg = rgbToYCoCg(color);
    return ycocg / (1.0 + ycocg.x);
}
vec3 taaWorkingToRgb(vec3 color) {
    return yCoCgToRgb(color / max(1.0 - color.x, 1e-5));
}

// 5-tap 锐化 Catmull-Rom 历史采样：在曝光归一化 Reinhard 压缩域加权以抑制高光振铃。
vec3 taaSampleHistoryCatmull5(vec2 uv, vec2 texSize, float exposure) {
    vec2 position = uv * texSize;
    vec2 centerPosition = floor(position - 0.5) + 0.5;
    vec2 f = position - centerPosition;
    vec2 f2 = f * f;
    vec2 f3 = f2 * f;

    float c = TAA_HISTORY_SHARPNESS;
    vec2 w0 =        -c  * f3 +  2.0 * c         * f2 - c * f;
    vec2 w1 =  (2.0 - c) * f3 - (3.0 - c)        * f2         + 1.0;
    vec2 w2 = -(2.0 - c) * f3 + (3.0 -  2.0 * c) * f2 + c * f;
    vec2 w3 =         c  * f3 -                 c * f2;

    vec2 w12 = w1 + w2;
    vec2 tc12 = (centerPosition + w2 / w12) / texSize;
    vec2 tc0 = (centerPosition - 1.0) / texSize;
    vec2 tc3 = (centerPosition + 2.0) / texSize;

    float wt0 = w12.x * w0.y;
    float wt1 = w0.x  * w12.y;
    float wt2 = w12.x * w12.y;
    float wt3 = w3.x  * w12.y;
    float wt4 = w12.x * w3.y;

    vec3 s0 = taaTonemap(max(textureLod(colortex3, vec2(tc12.x, tc0.y),  0.0).rgb, vec3(0.0)) * exposure);
    vec3 s1 = taaTonemap(max(textureLod(colortex3, vec2(tc0.x,  tc12.y), 0.0).rgb, vec3(0.0)) * exposure);
    vec3 s2 = taaTonemap(max(textureLod(colortex3, vec2(tc12.x, tc12.y), 0.0).rgb, vec3(0.0)) * exposure);
    vec3 s3 = taaTonemap(max(textureLod(colortex3, vec2(tc3.x,  tc12.y), 0.0).rgb, vec3(0.0)) * exposure);
    vec3 s4 = taaTonemap(max(textureLod(colortex3, vec2(tc12.x, tc3.y),  0.0).rgb, vec3(0.0)) * exposure);

    vec3 result = (s0 * wt0 + s1 * wt1 + s2 * wt2 + s3 * wt3 + s4 * wt4) / (wt0 + wt1 + wt2 + wt3 + wt4);
    return rgbToYCoCg(max(result, vec3(0.0)));
}

struct TaaNeighborhood {
    vec3 lo;
    vec3 hi;
#ifndef TAAU
    vec3 mean;
    vec3 sigma;
#endif
};

// Lanczos2 多项式近似权重（支撑半径 2）。
float taaLanczosWeight(float radiusSq) {
    if (radiusSq >= 4.0) return 0.0;
    float a = 0.4 * radiusSq - 1.0;
    float b = 0.25 * radiusSq - 1.0;
    return (1.5625 * a * a - 0.5625) * b * b;
}

#ifdef TAAU
// 高反差边缘的历史盒颜色容差，带绝对上限。
float taaHistoryBoundMargin(float span, float edgeContrast) {
    return min(max(span * TAAU_HISTORY_MARGIN_SCALE, TAAU_HISTORY_MARGIN_FLOOR),
               TAAU_HISTORY_MARGIN_MAX) * edgeContrast;
}

struct TaaReconstruction {
    vec3 color;
    float weight;
#ifndef TAA_FIXED_BLEND
    float maxPositive;
    float sumPositive;
#endif
#ifdef TAAU_HISTORY_RAW_BOUNDS
    vec3 rawLo;
    vec3 rawHi;
#endif
};

// 累加单个 3x3 重建采样点并记录原始极值与正权重统计。
vec3 taaAccumulateTap(ivec2 centerPixel, ivec2 offset, vec2 delta,
                      ivec2 resolution, float exposure,
                      inout TaaReconstruction acc) {
    ivec2 tapPixel = clamp(centerPixel + offset, ivec2(0), resolution - 1);
    vec3 color = taaRgbToWorking(max(texelFetch(colortex6, tapPixel, 0).rgb, vec3(0.0)) * exposure);
    float weight = taaLanczosWeight(dot(delta, delta) * TAAU_KERNEL_BIAS * TAAU_KERNEL_BIAS);
#ifdef TAAU_HISTORY_RAW_BOUNDS
    acc.rawLo = min(acc.rawLo, color);
    acc.rawHi = max(acc.rawHi, color);
#endif
    acc.color += color * weight;
    acc.weight += weight;
#ifndef TAA_FIXED_BLEND
    float positiveWeight = max(weight, 0.0);
    acc.maxPositive = max(acc.maxPositive, positiveWeight);
    acc.sumPositive += positiveWeight;
#endif
    return color;
}

// 将工作空间颜色钳制回非负 RGB 后重新映射，消除负瓣导致的非法色。
vec3 taaSanitizeWorkingColor(vec3 color) {
    vec3 rawRgb = yCoCgToRgb(color);
    vec3 positiveRgb = max(rawRgb, vec3(0.0));
    float denominator = max(1.0 - color.x, 1e-5) + taaLuma(positiveRgb);
    return rgbToYCoCg(positiveRgb / denominator);
}

// 3x3 相位感知重建：用最近 2x2 双线性锚点平滑收回外侧样本以去振铃，同时维护历史颜色盒。
vec3 taaReconstruct(vec2 position, ivec2 resolution, float exposure,
                    out TaaNeighborhood stats, out float confidence) {
    vec2 p = position - 0.5;
    ivec2 centerPixel = ivec2(floor(p + 0.5));
    vec2 phase = p - vec2(centerPixel);
    ivec2 toward = ivec2(phase.x >= 0.0 ? 1 : -1, phase.y >= 0.0 ? 1 : -1);
    // 轴向偏移顺序：外侧、中心、朝相位侧。
    vec3 dx = vec3(-float(toward.x), 0.0, float(toward.x)) - phase.x;
    vec3 dy = vec3(-float(toward.y), 0.0, float(toward.y)) - phase.y;
    float boundX = 1.0 - smoothstep(1.0, 1.5, abs(dx.x));
    float boundY = 1.0 - smoothstep(1.0, 1.5, abs(dy.x));
    TaaReconstruction acc;
    acc.color = vec3(0.0);
    acc.weight = 0.0;
#ifndef TAA_FIXED_BLEND
    acc.maxPositive = 0.0;
    acc.sumPositive = 0.0;
#endif
#ifdef TAAU_HISTORY_RAW_BOUNDS
    acc.rawLo = vec3(1e20);
    acc.rawHi = vec3(-1e20);
#endif
    vec3 c00 = taaAccumulateTap(centerPixel, ivec2(0, 0),
                                vec2(dx.y, dy.y), resolution, exposure, acc);
    vec3 c10 = taaAccumulateTap(centerPixel, ivec2(toward.x, 0),
                                vec2(dx.z, dy.y), resolution, exposure, acc);
    vec3 c01 = taaAccumulateTap(centerPixel, ivec2(0, toward.y),
                                vec2(dx.y, dy.z), resolution, exposure, acc);
    vec3 c11 = taaAccumulateTap(centerPixel, ivec2(toward.x, toward.y),
                                vec2(dx.z, dy.z), resolution, exposure, acc);
    stats.lo = min(min(c00, c10), min(c01, c11));
    stats.hi = max(max(c00, c10), max(c01, c11));
    vec2 bilerpT = abs(phase);
    vec3 anchorMean = mix(mix(c00, c10, bilerpT.x), mix(c01, c11, bilerpT.x), bilerpT.y);
    vec3 outer0 = taaAccumulateTap(centerPixel, ivec2(-toward.x, -toward.y),
                                    vec2(dx.x, dy.x), resolution, exposure, acc);
    vec3 outer1 = taaAccumulateTap(centerPixel, ivec2(0, -toward.y),
                                    vec2(dx.y, dy.x), resolution, exposure, acc);
    vec3 outer2 = taaAccumulateTap(centerPixel, ivec2(toward.x, -toward.y),
                                    vec2(dx.z, dy.x), resolution, exposure, acc);
    vec3 outer3 = taaAccumulateTap(centerPixel, ivec2(-toward.x, 0),
                                    vec2(dx.x, dy.y), resolution, exposure, acc);
    vec3 outer4 = taaAccumulateTap(centerPixel, ivec2(-toward.x, toward.y),
                                    vec2(dx.x, dy.z), resolution, exposure, acc);
    // 外侧样本按相位平滑收回双线性锚点，保持边界连续。
    {
        vec3 boundColor = mix(anchorMean, outer0, boundX * boundY);
        stats.lo = min(stats.lo, boundColor);
        stats.hi = max(stats.hi, boundColor);
    }
    {
        vec3 boundColor = mix(anchorMean, outer1, boundY);
        stats.lo = min(stats.lo, boundColor);
        stats.hi = max(stats.hi, boundColor);
    }
    {
        vec3 boundColor = mix(anchorMean, outer2, boundY);
        stats.lo = min(stats.lo, boundColor);
        stats.hi = max(stats.hi, boundColor);
    }
    {
        vec3 boundColor = mix(anchorMean, outer3, boundX);
        stats.lo = min(stats.lo, boundColor);
        stats.hi = max(stats.hi, boundColor);
    }
    {
        vec3 boundColor = mix(anchorMean, outer4, boundX);
        stats.lo = min(stats.lo, boundColor);
        stats.hi = max(stats.hi, boundColor);
    }
#ifdef TAA_FIXED_BLEND
    confidence = 1.0;
#else
    confidence = clamp(acc.maxPositive / max(acc.sumPositive, 1e-5), 0.0, 1.0);
#endif
    vec3 current = acc.weight > 1e-3 ? acc.color / acc.weight : anchorMean;
    // 当前帧用相位连续边界去振铃；历史盒按宏采用原始九点范围并叠加高反差余量。
    current = taaSanitizeWorkingColor(clamp(current, stats.lo, stats.hi));
#ifdef TAAU_HISTORY_RAW_BOUNDS
    stats.lo = acc.rawLo;
    stats.hi = acc.rawHi;
#endif
#ifdef TAAU_HISTORY_BOUND_SLACK
    float boundContrast = smoothstep(TAAU_EDGE_CONTRAST_LOW, TAAU_EDGE_CONTRAST_HIGH,
                                     stats.hi.x - stats.lo.x);
    vec3 boundSpan = stats.hi - stats.lo;
    vec3 margin = vec3(taaHistoryBoundMargin(boundSpan.x, boundContrast),
                       taaHistoryBoundMargin(boundSpan.y, boundContrast),
                       taaHistoryBoundMargin(boundSpan.z, boundContrast));
    // 限制 Reinhard 亮度不超过 1，防止逆映射在高曝光处发散。
    stats.lo -= margin;
    stats.hi.yz += margin.yz;
    stats.lo.x = max(stats.lo.x, 0.0);
    stats.hi.x += min(margin.x, max(1.0 - stats.hi.x, 0.0) * 0.25);
#endif
    return current;
}
#else
TaaNeighborhood taaCrossStatistics(ivec2 pixel, ivec2 resolution, float exposure, out vec3 centerColor) {
    TaaNeighborhood stats;
    vec3 center = taaRgbToWorking(max(texelFetch(colortex6, pixel, 0).rgb, vec3(0.0)) * exposure);
    centerColor = center;
    vec3 m1 = center;
    vec3 m2 = center * center;
    stats.lo = center;
    stats.hi = center;
    for (int i = 0; i < 4; i++) {
        vec3 color = taaRgbToWorking(max(texelFetch(colortex6, clamp(pixel + taaCrossOffsets[i], ivec2(0), resolution - 1), 0).rgb, vec3(0.0)) * exposure);
        m1 += color;
        m2 += color * color;
        stats.lo = min(stats.lo, color);
        stats.hi = max(stats.hi, color);
    }
    stats.mean = m1 * 0.2;
    stats.sigma = sqrt(max(m2 * 0.2 - stats.mean * stats.mean, vec3(0.0)));
    return stats;
}
#endif

vec3 taaClipBox(vec3 color, vec3 lo, vec3 hi) {
    vec3 center = (hi + lo) * 0.5;
    vec3 extents = max((hi - lo) * 0.5, vec3(1e-5));
    vec3 delta = color - center;
    vec3 unit = abs(delta / extents);
    float extent = max(unit.x, max(unit.y, unit.z));
    return center + delta / max(extent, 1.0);
}

// 历史颜色盒约束：按宏选择逐分量钳制或径向盒裁剪。
vec3 taaBoundHistory(vec3 color, vec3 lo, vec3 hi) {
#if defined(TAAU) && defined(TAAU_HISTORY_COMPONENT_CLAMP)
    return clamp(color, lo, hi);
#else
    return taaClipBox(color, lo, hi);
#endif
}

#ifdef TAAU_DEPTH_RANGE_CLIP
float taaDepthRangeTolerance(float expectedLinearDepth) {
    return max(expectedLinearDepth * TAA_DEPTH_LINEAR_REL_TOL, TAA_DEPTH_LINEAR_ABS_TOL);
}

// 线性观察深度 3x3 区间校验：隔离天空哨兵，满足预期区间即早退。
float taaHistoryDepthRangeConfidence(vec2 historyUV, vec2 viewSize,
                                     float expectedLinearDepth, bool isSky) {
    const float skyThreshold = TAA_DEPTH_SENTINEL * 0.999;
    ivec2 maxPixel = ivec2(viewSize) - 1;
    ivec2 centerPixel = clamp(ivec2(historyUV * viewSize), ivec2(0), maxPixel);
    float centerDepth = texelFetch(colortex3, centerPixel, 0).a;
    if (isSky) {
        if (centerDepth >= skyThreshold) return 1.0;
        for (int y = -1; y <= 1; y++) {
            for (int x = -1; x <= 1; x++) {
                if (x == 0 && y == 0) continue;
                ivec2 tapPixel = clamp(centerPixel + ivec2(x, y), ivec2(0), maxPixel);
                if (texelFetch(colortex3, tapPixel, 0).a >= skyThreshold) return 1.0;
            }
        }
        return 0.0;
    }
    if (expectedLinearDepth <= 0.0 || expectedLinearDepth >= skyThreshold) return 0.0;
    float tol = taaDepthRangeTolerance(expectedLinearDepth);
    float depthMin = TAA_DEPTH_SENTINEL;
    float depthMax = 0.0;
    if (centerDepth > 0.0 && centerDepth < skyThreshold) {
        if (abs(centerDepth - expectedLinearDepth) <= tol) return 1.0;
        depthMin = centerDepth;
        depthMax = centerDepth;
    }
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            if (x == 0 && y == 0) continue;
            ivec2 tapPixel = clamp(centerPixel + ivec2(x, y), ivec2(0), maxPixel);
            float depth = texelFetch(colortex3, tapPixel, 0).a;
            if (depth <= 0.0 || depth >= skyThreshold) continue;
            depthMin = min(depthMin, depth);
            depthMax = max(depthMax, depth);
            if (expectedLinearDepth >= depthMin - tol && expectedLinearDepth <= depthMax + tol) return 1.0;
        }
    }
    return 0.0;
}
#endif

#ifdef TAA_FIXED_BLEND
// 固定混合模式的历史颜色修正。
vec3 taaRectifyFixedHistory(vec3 history, TaaNeighborhood stats) {
#ifdef TAAU
    return taaBoundHistory(history, stats.lo, stats.hi);
#else
    float edgeContrast = smoothstep(TAAU_EDGE_CONTRAST_LOW, TAAU_EDGE_CONTRAST_HIGH,
                                    stats.hi.x - stats.lo.x);
    float clipGamma = mix(TAA_CLIP_GAMMA, TAAU_EDGE_CLIP_GAMMA, edgeContrast);
    vec3 lo = max(stats.mean - clipGamma * stats.sigma, stats.lo);
    vec3 hi = min(stats.mean + clipGamma * stats.sigma, stats.hi);
    vec3 bounded = taaBoundHistory(history, stats.lo, stats.hi);
    vec3 clipped = taaClipBox(bounded, lo, hi);
    float changeDistance = mix(length(history - stats.mean), length(history - bounded), edgeContrast);
    float colorChange = smoothstep(TAA_RECTIFY_CHANGE_LOW, TAA_RECTIFY_CHANGE_HIGH, changeDistance);
    float repair = mix(TAA_RECTIFY_STABLE, 1.0, colorChange);
    return mix(bounded, clipped, repair);
#endif
}
#endif

// 自适应混合模式的历史颜色修正，并输出到颜色盒边界的归一化距离。
vec3 taaRectifyHistory(vec3 history, TaaNeighborhood stats, float motion,
                       out float clipDistance) {
#ifdef TAAU
    vec3 lo = stats.lo;
    vec3 hi = stats.hi;
#else
    vec3 lo = max(stats.mean - TAA_CLIP_GAMMA * stats.sigma, stats.lo);
    vec3 hi = min(stats.mean + TAA_CLIP_GAMMA * stats.sigma, stats.hi);
#endif
    vec3 bounded = taaBoundHistory(history, stats.lo, stats.hi);
    vec3 extents = max((hi - lo) * 0.5, vec3(1e-5));
    vec3 unit = abs((history - (hi + lo) * 0.5) / extents);
    float maxUnit = max(unit.x, max(unit.y, unit.z));
    vec3 toEdge = max(min(history - lo, hi - history), vec3(0.0));
    clipDistance = maxUnit > 1.0 ? 0.0 : clamp(length(toEdge) * TAA_CLIP_DISTANCE_GAIN, 0.0, 1.0);
#ifdef TAAU
    return bounded;
#else
    vec3 clipped = taaClipBox(bounded, lo, hi);
    float changeDistance = length(history - stats.mean);
    float colorChange = smoothstep(TAA_RECTIFY_CHANGE_LOW, TAA_RECTIFY_CHANGE_HIGH, changeDistance);
    float repair = mix(TAA_RECTIFY_STABLE, 1.0, max(motion, colorChange));
    return mix(bounded, clipped, repair);
#endif
}

// TAA / TAAU 主解析入口，输出线性 RGB、本帧观察深度与可选诊断标量。
vec3 resolveTAA(vec2 uv, ivec2 pixel, vec2 jitterUV, float exposure,
                out float outHistoryDepth, out float debugValue) {
    debugValue = 0.0;
#if TAA_DEBUG_VIEW == 2
    debugValue = 1.0;
#endif
    vec2 viewSize = vec2(viewWidth, viewHeight);
#ifdef TAAU
    vec2 renderResF = floor(viewSize * EFFECTIVE_RENDER_SCALE + 0.5);
    ivec2 renderRes = ivec2(renderResF);
    // 补偿完整光栅 jitter 定位源像素；先选真实深度样本再对锚点去抖。
    vec2 sourcePosition = uv * viewSize * EFFECTIVE_RENDER_SCALE + jitterUV * viewSize;
    ivec2 renderPixel = clamp(ivec2(floor(sourcePosition)), ivec2(0), renderRes - 1);
#else
    ivec2 renderRes = ivec2(viewSize);
    ivec2 renderPixel = pixel;
#endif
#ifdef VOXY
    vec3 anchorViewPos;
    bool isSky, isHand;
    vec3 closest = closestVoxyDepthCross(renderPixel, renderRes, jitterUV, anchorViewPos, isSky, isHand);
#else
    vec3 closest = closestDepthCross(renderPixel, texelFetch(depthtex0, renderPixel, 0).r, renderRes);
    bool isSky = closest.z >= 1.0;
    bool isHand = closest.z < TAA_HAND_DEPTH;
#endif
    TaaNeighborhood stats;
    float upsampleConfidence = 1.0;
#ifdef TAAU
    vec3 current = taaReconstruct(sourcePosition, renderRes, exposure, stats, upsampleConfidence);
#else
    // 原生分辨率直接复用中心样本，靠多相位抖动实现时间抗锯齿。
    vec3 current;
    stats = taaCrossStatistics(renderPixel, renderRes, exposure, current);
#endif
    // 去抖还原至未抖动视场域以重建视图位置。
#ifdef TAAU
    vec2 anchorUV = applyInverseJitter(closest.xy * renderResF / viewSize, jitterUV);
#else
    vec2 anchorUV = applyInverseJitter(closest.xy, jitterUV);
#endif
#ifndef VOXY
    vec3 anchorViewPos = screenToViewCanonical(anchorUV, closest.z);
#endif
    float linearDepth = isSky ? TAA_DEPTH_SENTINEL : min(-anchorViewPos.z, TAA_DEPTH_SENTINEL * 0.99);
    outHistoryDepth = linearDepth;
    vec4 previousClip;
    float expectedLinearDepth = TAA_DEPTH_SENTINEL;
    if (isSky) {
        previousClip = gbufferPreviousProjection * gbufferPreviousModelView * vec4(viewToWorldDirection(anchorViewPos), 0.0);
    } else {
        vec3 cameraDelta = isHand ? vec3(0.0) : cameraPosition - previousCameraPosition;
        vec4 previousView = gbufferPreviousModelView * vec4(viewToRelativeWorld(anchorViewPos) + cameraDelta, 1.0);
        expectedLinearDepth = -previousView.z;
        previousClip = gbufferPreviousProjection * previousView;
    }
    vec2 previousUV = previousClip.xy / max(previousClip.w, 1e-5) * 0.5 + 0.5;
    vec2 velocity = anchorUV - previousUV;
    vec2 historyUV = uv - velocity;
    bool invalid = previousClip.w <= 0.0 || any(lessThan(historyUV, vec2(0.0))) || any(greaterThan(historyUV, vec2(1.0)));
    if (invalid || frameCounter == 0) return max(taaWorkingToRgb(current) / exposure, vec3(0.0));
    float depthConf = 1.0;
#ifdef TAAU_DEPTH_RANGE_CLIP
    depthConf = taaHistoryDepthRangeConfidence(historyUV, viewSize, expectedLinearDepth, isSky);
#endif
#ifndef TAA_FIXED_BLEND
    float velocityPx = length(velocity * viewSize);
    float motion = smoothstep(TAA_MOTION_LOW, TAA_MOTION_HIGH, velocityPx);
#endif
    vec3 history;
    if (isSky) history = taaRgbToWorking(max(textureLod(colortex3, historyUV, 0.0).rgb, vec3(0.0)) * exposure);
    else history = taaSampleHistoryCatmull5(historyUV, viewSize, exposure);
#if TAA_DEBUG_VIEW == 3 || TAA_DEBUG_VIEW == 4
    vec3 unrectifiedHistory = history;
#endif
#if TAA_DEBUG_VIEW == 4 || TAA_DEBUG_VIEW == 5
    vec3 hardBoundedHistory = taaBoundHistory(history, stats.lo, stats.hi);
#endif
#ifdef TAA_FIXED_BLEND
    history = taaRectifyFixedHistory(history, stats);
#else
    float clipDistance;
    history = taaRectifyHistory(history, stats, motion, clipDistance);
#endif
#ifdef TAAU
    float blendBase = TAAU_BLEND_BASE;
#else
    float blendBase = TAA_BLEND_BASE;
#endif
#ifdef TAA_FIXED_BLEND
    float blend = blendBase;
#ifdef TAAU_DEPTH_RANGE_CLIP
    // 深度失配时直接采用当前帧。
    blend = mix(blendBase, 1.0, 1.0 - depthConf);
#endif
#else
    float blend = max(blendBase + velocityPx * TAA_BLEND_MOTION, TAA_BLEND_MIN);
    float confidence = pow(upsampleConfidence, TAAU_CONFIDENCE_POWER);
    blend *= confidence * (1.0 - clipDistance);
    // 运动像素的亚像素偏心拒绝。
    vec2 centered = 1.0 - abs(2.0 * fract(historyUV * viewSize) - 1.0);
    float eccentricity = 1.0 - sqrt(centered.x * centered.y);
    blend += (1.0 - blend) * eccentricity * TAA_OFFCENTER_REJECTION * motion * confidence * (1.0 - clipDistance);
    // 解遮挡作为独立更新下限，完全失配时直接采用当前帧。
    float disocclusion = 1.0 - depthConf;
    blend = max(blend, mix(TAA_BLEND_DISOCCCLUSION * disocclusion, 1.0, disocclusion * disocclusion));
#endif
    if (isHand) blend = max(blend, TAA_BLEND_HAND_MIN);
#if TAA_DEBUG_VIEW == 1
    debugValue = depthConf;
#elif TAA_DEBUG_VIEW == 2
    debugValue = clamp(blend, 0.0, 1.0);
#elif TAA_DEBUG_VIEW == 3
    debugValue = clamp(length(unrectifiedHistory - history) * TAA_DEBUG_CLIP_GAIN, 0.0, 1.0);
#elif TAA_DEBUG_VIEW == 4
    debugValue = clamp(length(unrectifiedHistory - hardBoundedHistory) * TAA_DEBUG_CLIP_GAIN, 0.0, 1.0);
#elif TAA_DEBUG_VIEW == 5
    debugValue = clamp(length(hardBoundedHistory - history) * TAA_DEBUG_CLIP_GAIN, 0.0, 1.0);
#endif
    vec3 resolved = mix(history, current, clamp(blend, 0.0, 1.0));
    return max(taaWorkingToRgb(resolved) / exposure, vec3(0.0));
}

#endif
#endif
