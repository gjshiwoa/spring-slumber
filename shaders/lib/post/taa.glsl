// 轻量 TAA / TAAU：相位感知 3x3 重建、Top-3 孤立高亮噪点压制、曝光归一化 Reinhard-YCoCg 域累积与线性深度区间校验。
// 依赖：constants.glsl、uniforms.glsl、utils/color.glsl、utils/filters.glsl、utils/space.glsl、utils/noise.glsl；
// VOXY 另需 compat/voxy/scene.glsl。
#ifndef LIB_POST_TAA_GLSL
#define LIB_POST_TAA_GLSL
#ifdef STAGE_FRAGMENT

// 返回 xy = 最近邻渲染像素中心坐标，z = 最小原始深度；同步输出十字邻域内最远非天空原始深度与是否含天空。
vec3 closestDepthCross(ivec2 pixel, float centerDepth, ivec2 resolution,
                       out float farthestGeoDepth, out bool curHasSky) {
    ivec2 maxPixel = resolution - 1;
    int xL = max(pixel.x - 1, 0);
    int xR = min(pixel.x + 1, maxPixel.x);
    int yD = max(pixel.y - 1, 0);
    int yU = min(pixel.y + 1, maxPixel.y);

    float dR = texelFetch(depthtex0, ivec2(xR, pixel.y), 0).r;
    float dL = texelFetch(depthtex0, ivec2(xL, pixel.y), 0).r;
    float dU = texelFetch(depthtex0, ivec2(pixel.x, yU), 0).r;
    float dD = texelFetch(depthtex0, ivec2(pixel.x, yD), 0).r;

    ivec2 closestPixel = pixel;
    float closestDepth = centerDepth;
    if (dR < closestDepth) { closestPixel = ivec2(xR, pixel.y); closestDepth = dR; }
    if (dL < closestDepth) { closestPixel = ivec2(xL, pixel.y); closestDepth = dL; }
    if (dU < closestDepth) { closestPixel = ivec2(pixel.x, yU); closestDepth = dU; }
    if (dD < closestDepth) { closestPixel = ivec2(pixel.x, yD); closestDepth = dD; }

    curHasSky = max(centerDepth, max(max(dR, dL), max(dU, dD))) >= 1.0;
    farthestGeoDepth = centerDepth < 1.0 ? centerDepth : 0.0;
    if (dR < 1.0) farthestGeoDepth = max(farthestGeoDepth, dR);
    if (dL < 1.0) farthestGeoDepth = max(farthestGeoDepth, dL);
    if (dU < 1.0) farthestGeoDepth = max(farthestGeoDepth, dU);
    if (dD < 1.0) farthestGeoDepth = max(farthestGeoDepth, dD);
    return vec3(vec2(closestPixel) + 0.5, closestDepth);
}

#ifdef VOXY
// 十字邻域选取最近真实观察深度用于重投影，同时输出中心像素真实位置、最远几何线性深度与是否含天空。
vec3 closestVoxyDepthCross(ivec2 pixel, ivec2 resolution, vec2 jitterUv,
                           out vec3 anchorViewPos, out bool isSky, out bool isHand,
                           out vec3 centerViewPos, out bool centerIsSky, out bool centerIsHand,
                           out float farthestGeoLinearDepth, out bool curHasSky) {
    ivec2 closestPixel = pixel;
    float closestDepth = 1.0;
    float closestDistance = 1e30;
    isSky = true;
    isHand = false;
    centerViewPos = vec3(0.0);
    centerIsSky = true;
    centerIsHand = false;
    farthestGeoLinearDepth = 0.0;
    curHasSky = false;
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
        if (!valid) curHasSky = true;
        if (i == 0) {
            centerViewPos = viewPos;
            centerIsSky = !valid;
            centerIsHand = hand;
        }
        if (valid && !hand) {
            farthestGeoLinearDepth = max(farthestGeoLinearDepth, min(-viewPos.z, TAA_DEPTH_SENTINEL * 0.99));
        }
        if (i == 0 || distance < closestDistance) {
            closestPixel = tapPixel;
            closestDepth = nativeDepth;
            closestDistance = distance;
            anchorViewPos = viewPos;
            isSky = !valid;
            isHand = hand;
        }
    }
    return vec3(vec2(closestPixel) + 0.5, closestDepth);
}
#endif

float taaLuma(vec3 color) { return color.x * 0.25 + color.y * 0.5 + color.z * 0.25; }

// 利用 invExposure = 1 / exposure 免去逐 tap 乘法：E*ycocg / (1 + E*y) = ycocg / (invE + y)。
vec3 taaRgbToWorking(vec3 color, float invExposure) {
    vec3 ycocg = rgbToYCoCg(color);
    return ycocg / (invExposure + ycocg.x);
}

// 同步输出压缩域历史 RGB 与逆映射后的线性 HDR RGB，复用同一次 YCoCg -> RGB 变换。
vec3 taaFinishWorkingColor(vec3 working, float invExposure, out vec3 outHistoryColor) {
    vec3 compressedRgb = max(yCoCgToRgb(working), vec3(0.0));
    outHistoryColor = compressedRgb;
    return compressedRgb * (invExposure / max(1.0 - working.x, 1e-5));
}

// 将上帧曝光压缩域 YCoCg 精确重映射至本帧曝光压缩域：r*h / (1 + (r - 1)*h.x)。
vec3 taaRemapHistoryExposure(vec3 ycocg, float exposureRatio) {
    return ycocg * (exposureRatio / max(1.0 + (exposureRatio - 1.0) * ycocg.x, 1e-5));
}

// 天空历史 1-tap 硬件双线性采样（colortex3.rgb 已存 Reinhard 压缩域）。
vec3 taaSampleHistoryBilinear(vec2 uv, float exposureRatio) {
    vec3 compressed = max(textureLod(colortex3, uv, 0.0).rgb, vec3(0.0));
    return taaRemapHistoryExposure(rgbToYCoCg(compressed), exposureRatio);
}

// 几何历史 5-tap 硬件双线性锐化 Catmull-Rom 采样（极端高对比处抗振铃，并输出历史亮度跨度）。
vec3 taaSampleHistoryCatmull5(vec2 uv, vec2 texSize, float exposureRatio, out float outHistContrast) {
    vec3 compressed = max(
        catmullRom5Rgb(colortex3, uv, texSize, TAA_HISTORY_SHARPNESS,
                       vec2(TAA_HIST_RING_LOW, TAA_HIST_RING_HIGH), outHistContrast),
        vec3(0.0)
    );
    return taaRemapHistoryExposure(rgbToYCoCg(compressed), exposureRatio);
}

struct TaaNeighborhood {
    vec3 lo;
    vec3 hi;
#ifndef TAAU
    vec3 mean;
    vec3 sigma;
#endif
};

// Lanczos2 多项式近似权重（无分支版，调用方保证 radiusSq < 4.0）。
float taaLanczosWeightUnchecked(float radiusSq) {
    float a = 0.4 * radiusSq - 1.0;
    float b = 0.25 * radiusSq - 1.0;
    return (1.5625 * a * a - 0.5625) * b * b;
}

// Lanczos2 多项式近似权重（支撑半径 2）。
float taaLanczosWeight(float radiusSq) {
    if (radiusSq >= 4.0) return 0.0;
    return taaLanczosWeightUnchecked(radiusSq);
}

#ifdef TAAU
struct TaaReconstruction {
    vec3 color;
    float weight;
    vec3 top3; // 九点最高三档亮度 (max1 >= max2 >= max3)，用于无拖影识别 1~2 纹素孤立高亮噪点
#ifndef TAA_FIXED_BLEND
    float maxPositive;
    float sumPositive;
#endif
#ifdef TAAU_HISTORY_RAW_BOUNDS
    vec3 rawLo;
    vec3 rawHi;
#endif
};

// 无分支维护九点最高三档亮度 (max1 >= max2 >= max3)。
void taaPushTop3(float y, inout vec3 top3) {
    float a = max(top3.x, y);
    float b = min(top3.x, y);
    float c = max(top3.y, b);
    float d = min(top3.y, b);
    top3 = vec3(a, c, max(top3.z, d));
}

// 将单个外侧重建样本折叠进 Lanczos 累加器与相位连续边界，控制活跃寄存器峰值。
void taaFoldOuterTap(vec3 rawColor, float radiusSq, float invExposure,
                     vec3 anchorMean, float boundWeight,
                     inout TaaReconstruction acc, inout TaaNeighborhood stats) {
    vec3 color = taaRgbToWorking(rawColor, invExposure);
    float weight = taaLanczosWeight(radiusSq);
    taaPushTop3(color.x, acc.top3);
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
    vec3 boundColor = mix(anchorMean, color, boundWeight);
    stats.lo = min(stats.lo, boundColor);
    stats.hi = max(stats.hi, boundColor);
}

// 仅当负瓣导致非法负 RGB 时重投影回非负域，绝大多数像素直通免除除法。
vec3 taaSanitizeWorkingColor(vec3 color) {
    vec3 rawRgb = yCoCgToRgb(color);
    if (min(rawRgb.r, min(rawRgb.g, rawRgb.b)) >= 0.0) return color;
    vec3 positiveRgb = max(rawRgb, vec3(0.0));
    float denominator = max(1.0 - color.x, 1e-5) + taaLuma(positiveRgb);
    return rgbToYCoCg(positiveRgb / denominator);
}

// 9-tap 顺序统计孤立高亮噪点压制：仅压缩 1~2 纹素高反差尖峰（偶发单像素亮孔/细缝）；
// 直线边、斜边、1px 细线与 >=3 纹素真实孔洞的 top3.z 已同亮，因此零模糊且零运动拖影。
void taaSuppressFirefly(vec3 top3, inout vec3 current, inout TaaNeighborhood stats) {
    float spike1 = smoothstep(TAAU_FIREFLY1_LOW, TAAU_FIREFLY1_HIGH, top3.x - top3.y);
    float spike2 = smoothstep(TAAU_FIREFLY2_LOW, TAAU_FIREFLY2_HIGH, top3.x - top3.z);
    float yCap = min(mix(top3.x, top3.y + TAAU_FIREFLY1_PAD, spike1),
                     mix(top3.x, top3.z + TAAU_FIREFLY2_PAD, spike2 * TAAU_FIREFLY2_STRENGTH));
    if (yCap < top3.x) {
        if (current.x > yCap) current *= yCap / max(current.x, 1e-5);
        stats.hi.x = min(stats.hi.x, yCap);
        stats.lo = min(stats.lo, current);
        stats.hi = max(stats.hi, current);
    }
}

// 纯静止高对比细镂空按帧间亮度跳变衰减混合权重，压低单帧亮度阶跃频闪。
float taaDampFlickerBlend(float blend, float currentY, float historyY,
                          float edgeContrast, float still, bool isHand, float depthConf) {
    if (isHand || edgeContrast <= 0.0 || depthConf <= 0.0 || still <= 0.0) return blend;
    float lumaJump = abs(currentY - historyY);
    float flickerDamp = edgeContrast * (1.0 + lumaJump * TAAU_FLICKER_JUMP_GAIN) * still;
    return blend / (1.0 + flickerDamp * TAAU_FLICKER_DAMP_GAIN);
}

// 3x3 相位感知重建：天空走 2x2 双线性快速路径；几何用双线性锚点平滑收回外侧样本以去振铃。
// motionTight ∈ [0, 1]：静止时使用完整 3x3 历史盒保细镂空稳定，移动时平滑收紧至相位连续盒以消除拖影。
vec3 taaReconstruct(vec2 position, ivec2 resolution, float invExposure, bool isSky, float motionTight,
                    out TaaNeighborhood stats, out float confidence) {
    vec2 p = position - 0.5;
    ivec2 centerPixel = ivec2(floor(p + 0.5));
    vec2 phase = p - vec2(centerPixel);
    ivec2 toward = ivec2(phase.x >= 0.0 ? 1 : -1, phase.y >= 0.0 ? 1 : -1);

    ivec2 maxPixel = resolution - 1;
    int x0 = clamp(centerPixel.x, 0, maxPixel.x);
    int xP = clamp(centerPixel.x + toward.x, 0, maxPixel.x);
    int y0 = clamp(centerPixel.y, 0, maxPixel.y);
    int yP = clamp(centerPixel.y + toward.y, 0, maxPixel.y);

    // composite2 已保证 colortex6.rgb 非负，此处省去逐 tap max(..., 0.0)
    vec3 c00 = taaRgbToWorking(texelFetch(colortex6, ivec2(x0, y0), 0).rgb, invExposure);
    vec3 c10 = taaRgbToWorking(texelFetch(colortex6, ivec2(xP, y0), 0).rgb, invExposure);
    vec3 c01 = taaRgbToWorking(texelFetch(colortex6, ivec2(x0, yP), 0).rgb, invExposure);
    vec3 c11 = taaRgbToWorking(texelFetch(colortex6, ivec2(xP, yP), 0).rgb, invExposure);

    stats.lo = min(min(c00, c10), min(c01, c11));
    stats.hi = max(max(c00, c10), max(c01, c11));
    vec2 bilerpT = abs(phase);
    vec3 anchorMean = mix(mix(c00, c10, bilerpT.x), mix(c01, c11, bilerpT.x), bilerpT.y);

    vec3 current;
    if (isSky) {
        confidence = 1.0;
        current = anchorMean;
    } else {
        // 轴向偏移顺序：外侧、中心、朝相位侧；预计算缩放平方距离，内侧 4 点恒满足 r^2 <= 3.645 < 4.0。
        vec3 dx = vec3(-float(toward.x), 0.0, float(toward.x)) - phase.x;
        vec3 dy = vec3(-float(toward.y), 0.0, float(toward.y)) - phase.y;
        const float biasSq = TAAU_KERNEL_BIAS * TAAU_KERNEL_BIAS;
        vec3 dx2 = dx * dx * biasSq;
        vec3 dy2 = dy * dy * biasSq;
        float boundX = 1.0 - smoothstep(1.0, 1.5, abs(dx.x));
        float boundY = 1.0 - smoothstep(1.0, 1.5, abs(dy.x));

        float w00 = taaLanczosWeightUnchecked(dx2.y + dy2.y);
        float w10 = taaLanczosWeightUnchecked(dx2.z + dy2.y);
        float w01 = taaLanczosWeightUnchecked(dx2.y + dy2.z);
        float w11 = taaLanczosWeightUnchecked(dx2.z + dy2.z);

        TaaReconstruction acc;
        acc.color = c00 * w00 + c10 * w10 + c01 * w01 + c11 * w11;
        acc.weight = w00 + w10 + w01 + w11;
        // 3 元素直接排序初始化 top3（比连续 3 次 push 省去 9 次 min/max），再压入第 4 个内侧样本。
        float tHi01 = max(c00.x, c10.x);
        float tLo01 = min(c00.x, c10.x);
        float tMid  = max(tLo01, c01.x);
        acc.top3 = vec3(max(tHi01, tMid), min(tHi01, tMid), min(tLo01, c01.x));
        taaPushTop3(c11.x, acc.top3);
#ifndef TAA_FIXED_BLEND
        float p00 = max(w00, 0.0);
        float p10 = max(w10, 0.0);
        float p01 = max(w01, 0.0);
        float p11 = max(w11, 0.0);
        acc.maxPositive = max(max(p00, p10), max(p01, p11));
        acc.sumPositive = p00 + p10 + p01 + p11;
#endif
#ifdef TAAU_HISTORY_RAW_BOUNDS
        acc.rawLo = stats.lo;
        acc.rawHi = stats.hi;
#endif

        // 分两批并行拉取外侧 5 tap（3+2），兼顾纹理延迟隐藏与低寄存器峰值。
        int xM = clamp(centerPixel.x - toward.x, 0, maxPixel.x);
        int yM = clamp(centerPixel.y - toward.y, 0, maxPixel.y);
        vec3 raw0 = texelFetch(colortex6, ivec2(xM, yM), 0).rgb;
        vec3 raw1 = texelFetch(colortex6, ivec2(x0, yM), 0).rgb;
        vec3 raw2 = texelFetch(colortex6, ivec2(xP, yM), 0).rgb;
        taaFoldOuterTap(raw0, dx2.x + dy2.x, invExposure, anchorMean, boundX * boundY, acc, stats);
        taaFoldOuterTap(raw1, dx2.y + dy2.x, invExposure, anchorMean, boundY,          acc, stats);
        taaFoldOuterTap(raw2, dx2.z + dy2.x, invExposure, anchorMean, boundY,          acc, stats);

        vec3 raw3 = texelFetch(colortex6, ivec2(xM, y0), 0).rgb;
        vec3 raw4 = texelFetch(colortex6, ivec2(xM, yP), 0).rgb;
        taaFoldOuterTap(raw3, dx2.x + dy2.y, invExposure, anchorMean, boundX,          acc, stats);
        taaFoldOuterTap(raw4, dx2.x + dy2.z, invExposure, anchorMean, boundX,          acc, stats);

#ifdef TAA_FIXED_BLEND
        confidence = 1.0;
#else
        confidence = clamp(acc.maxPositive / max(acc.sumPositive, 1e-5), 0.0, 1.0);
#endif
        current = acc.weight > 1e-3 ? acc.color / acc.weight : anchorMean;
        // 当前帧用相位连续边界去振铃；高对比细镂空区域向正权 2x2 双线性锚点平滑回退，消除 Lanczos2 负瓣过冲。
        current = taaSanitizeWorkingColor(clamp(current, stats.lo, stats.hi));
#ifdef TAAU_HISTORY_RAW_BOUNDS
        float rawContrast = acc.rawHi.x - acc.rawLo.x;
        // 静止用原始九点盒保细镂空稳定；移动时收紧至相位连续盒，大幅压缩运动轮廓拖影带。
        stats.lo = mix(acc.rawLo, stats.lo, motionTight);
        stats.hi = mix(acc.rawHi, stats.hi, motionTight);
#else
        float rawContrast = stats.hi.x - stats.lo.x;
#endif
        float reconContrast = smoothstep(TAAU_RECON_CONTRAST_LOW, TAAU_RECON_CONTRAST_HIGH, rawContrast);
        current = mix(current, anchorMean, reconContrast);
        taaSuppressFirefly(acc.top3, current, stats);
    }
#ifdef TAAU_HISTORY_BOUND_SLACK
    float boundContrast = smoothstep(TAAU_EDGE_CONTRAST_LOW, TAAU_EDGE_CONTRAST_HIGH,
                                     stats.hi.x - stats.lo.x) * (1.0 - motionTight);
    vec3 margin = clamp((stats.hi - stats.lo) * TAAU_HISTORY_MARGIN_SCALE,
                        vec3(TAAU_HISTORY_MARGIN_FLOOR), vec3(TAAU_HISTORY_MARGIN_MAX)) * boundContrast;
    // 限制 Reinhard 亮度不超过 1，防止逆映射在高曝光处发散。
    stats.lo -= margin;
    stats.hi.yz += margin.yz;
    stats.lo.x = max(stats.lo.x, 0.0);
    stats.hi.x += min(margin.x, max(1.0 - stats.hi.x, 0.0) * 0.25);
#endif
    return current;
}
#else
TaaNeighborhood taaCrossStatistics(ivec2 pixel, ivec2 resolution, float invExposure, out vec3 centerColor) {
    TaaNeighborhood stats;
    ivec2 maxPixel = resolution - 1;
    int xL = max(pixel.x - 1, 0);
    int xR = min(pixel.x + 1, maxPixel.x);
    int yD = max(pixel.y - 1, 0);
    int yU = min(pixel.y + 1, maxPixel.y);

    vec3 center = taaRgbToWorking(texelFetch(colortex6, pixel, 0).rgb, invExposure);
    vec3 cR = taaRgbToWorking(texelFetch(colortex6, ivec2(xR, pixel.y), 0).rgb, invExposure);
    vec3 cL = taaRgbToWorking(texelFetch(colortex6, ivec2(xL, pixel.y), 0).rgb, invExposure);
    vec3 cU = taaRgbToWorking(texelFetch(colortex6, ivec2(pixel.x, yU), 0).rgb, invExposure);
    vec3 cD = taaRgbToWorking(texelFetch(colortex6, ivec2(pixel.x, yD), 0).rgb, invExposure);
    centerColor = center;
    vec3 m1 = center + cR + cL + cU + cD;
    vec3 m2 = center * center + cR * cR + cL * cL + cU * cU + cD * cD;
    stats.lo = min(center, min(min(cR, cL), min(cU, cD)));
    stats.hi = max(center, max(max(cR, cL), max(cU, cD)));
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

// 线性观察深度区间校验：中心 1-tap 快速路径 + 未命中时并行 4 十字采样与当前十字对称轮廓兜底（含天空-镂空交界）。
float taaHistoryDepthRangeConfidence(vec2 historyUV, vec2 viewSize,
                                     float expectedLinearDepth, bool isSky,
                                     float curMinPrevDepth, float curMaxPrevDepth,
                                     bool curHasGeo, bool curHasSky, bool isHand) {
    const float skyThreshold = TAA_DEPTH_SENTINEL * 0.999;
    ivec2 maxPixel = ivec2(viewSize) - 1;
    ivec2 centerPixel = clamp(ivec2(historyUV * viewSize), ivec2(0), maxPixel);
    float centerDepth = texelFetch(colortex3, centerPixel, 0).a;

    float tol = 0.0;
    if (isSky) {
        if (centerDepth >= skyThreshold) return 1.0;
    } else {
        if (expectedLinearDepth <= 0.0 || expectedLinearDepth >= skyThreshold) return 0.0;
        tol = taaDepthRangeTolerance(expectedLinearDepth);
        if (centerDepth > 0.0 && centerDepth < skyThreshold
            && abs(centerDepth - expectedLinearDepth) <= tol) {
            return 1.0;
        }
    }

    // 仅中心未命中时一次性并行发射 4 十字采样，保持完整内存级并行度。
    int xL = max(centerPixel.x - 1, 0);
    int xR = min(centerPixel.x + 1, maxPixel.x);
    int yD = max(centerPixel.y - 1, 0);
    int yU = min(centerPixel.y + 1, maxPixel.y);
    vec4 neighborDepths = vec4(
        texelFetch(colortex3, ivec2(xR, centerPixel.y), 0).a,
        texelFetch(colortex3, ivec2(xL, centerPixel.y), 0).a,
        texelFetch(colortex3, ivec2(centerPixel.x, yU), 0).a,
        texelFetch(colortex3, ivec2(centerPixel.x, yD), 0).a
    );

    bool centerValid = centerDepth > 0.0 && centerDepth < skyThreshold;
    if (isSky) {
        if (max(max(neighborDepths.x, neighborDepths.y),
                max(neighborDepths.z, neighborDepths.w)) >= skyThreshold) return 1.0;
        // 当前像素为镂空孔洞天空且 5-tap 渲染十字仍接触同深度几何（如树叶-天空孔洞）：
        // 若历史中心深度落入该几何区间则保留历史，消除镂空闪烁；大范围暴露的纯天空 curHasGeo=false 仍立即剔除。
        if (!isHand && curHasGeo && centerValid) {
            float geoTol = taaDepthRangeTolerance(centerDepth);
            if (centerDepth >= curMinPrevDepth - geoTol && centerDepth <= curMaxPrevDepth + geoTol) {
                return 1.0;
            }
        }
        return 0.0;
    }

    float depthMin = centerValid ? centerDepth : TAA_DEPTH_SENTINEL;
    float depthMax = centerValid ? centerDepth : 0.0;
    bvec4 valid = bvec4(
        neighborDepths.x > 0.0 && neighborDepths.x < skyThreshold,
        neighborDepths.y > 0.0 && neighborDepths.y < skyThreshold,
        neighborDepths.z > 0.0 && neighborDepths.z < skyThreshold,
        neighborDepths.w > 0.0 && neighborDepths.w < skyThreshold
    );
    vec4 minCandidates = mix(vec4(TAA_DEPTH_SENTINEL), neighborDepths, valid);
    vec4 maxCandidates = mix(vec4(0.0), neighborDepths, valid);
    depthMin = min(depthMin, min(min(minCandidates.x, minCandidates.y), min(minCandidates.z, minCandidates.w)));
    depthMax = max(depthMax, max(max(maxCandidates.x, maxCandidates.y), max(maxCandidates.z, maxCandidates.w)));
    if (expectedLinearDepth >= depthMin - tol && expectedLinearDepth <= depthMax + tol) return 1.0;

    // 对称轮廓区间兜底：历史中心深度落入当前 5-tap 渲染十字有效深度区间（或同处天空-镂空交界）时，
    // 保留受颜色盒约束的历史累积，防止水草与树叶镂空边缘每帧误重置；手部与大范围解遮挡仍严格剔除。
    if (!isHand) {
        if (centerValid && centerDepth >= curMinPrevDepth - tol && centerDepth <= curMaxPrevDepth + tol) {
            return 1.0;
        }
        if (centerDepth >= skyThreshold && curHasSky) {
            return 1.0;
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

// TAA / TAAU 主解析入口，输出线性 RGB、压缩域历史 RGB、本帧中心深度、纯天空标记与可选诊断标量。
vec3 resolveTAA(vec2 uv, ivec2 pixel, vec2 jitterUV, float invExposure, float exposureRatio,
                out vec3 outHistoryColor, out float outHistoryDepth, out bool outIsSky, out float debugValue) {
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
    vec3 anchorViewPos, centerViewPos;
    bool isSky, isHand, centerIsSky, centerIsHand, curHasSky;
    float farthestGeoLinearDepth;
    vec3 closest = closestVoxyDepthCross(renderPixel, renderRes, jitterUV,
                                         anchorViewPos, isSky, isHand,
                                         centerViewPos, centerIsSky, centerIsHand,
                                         farthestGeoLinearDepth, curHasSky);
    bool centerMatchesClosest = !centerIsSky && !isSky && abs(centerViewPos.z - anchorViewPos.z) <= 1e-4;
#else
    float centerDepth = texelFetch(depthtex0, renderPixel, 0).r;
    float farthestGeoDepth;
    bool curHasSky;
    vec3 closest = closestDepthCross(renderPixel, centerDepth, renderRes, farthestGeoDepth, curHasSky);
    bool isSky = closest.z >= 1.0;
    bool isHand = closest.z < TAA_HAND_DEPTH;
    bool centerIsSky = centerDepth >= 1.0;
    bool centerIsHand = centerDepth < TAA_HAND_DEPTH;
    bool centerMatchesClosest = centerDepth == closest.z;
#endif
    // 纯天空标记沿用 5-tap 全天空判定，避免树叶镂空孔洞在 final RCAS 开关间逐帧跳变。
    outIsSky = isSky;
    // 紧跟深度查询完成重投影，避免 closest / anchorViewPos 跨过重建阶段占用寄存器。
    vec2 anchorUV = applyInverseJitter(closest.xy / viewSize, jitterUV);
#ifndef VOXY
    vec3 anchorViewPos = screenToViewCanonical(anchorUV, closest.z);
#endif
    float anchorLinearDepth = isSky ? TAA_DEPTH_SENTINEL : min(-anchorViewPos.z, TAA_DEPTH_SENTINEL * 0.99);
#ifdef VOXY
    float centerLinearDepth = centerIsSky ? TAA_DEPTH_SENTINEL : min(-centerViewPos.z, TAA_DEPTH_SENTINEL * 0.99);
#else
    float projC = gbufferProjection[2].z;
    float projD = gbufferProjection[3].z;
    float centerLinearDepth = centerIsSky ? TAA_DEPTH_SENTINEL
                            : (centerMatchesClosest ? anchorLinearDepth
                               : min(projD / (centerDepth * 2.0 - 1.0 + projC), TAA_DEPTH_SENTINEL * 0.99));
    float farthestGeoLinearDepth = farthestGeoDepth > 0.0
                                 ? (farthestGeoDepth == closest.z ? anchorLinearDepth
                                    : min(projD / (farthestGeoDepth * 2.0 - 1.0 + projC), TAA_DEPTH_SENTINEL * 0.99))
                                 : 0.0;
#endif
    // 历史深度写中心未膨胀真实线性深度，避免细镂空水草被十字膨胀撑宽后在下一帧误触发深度拒绝。
    outHistoryDepth = centerLinearDepth;

    // 顺序两次 mat3*vec3 + 典则投影：无额外 varying 压力，且在无标量单元的老核显/老卡上同样省去一半乘加。
    vec3 cameraDelta = cameraPosition - previousCameraPosition;
    vec3 relWorld = mat3(gbufferModelViewInverse) * anchorViewPos
                  + (isSky ? vec3(0.0) : gbufferModelViewInverse[3].xyz + (isHand ? vec3(0.0) : cameraDelta));
    vec3 prevView = mat3(gbufferPreviousModelView) * relWorld
                  + (isSky ? vec3(0.0) : gbufferPreviousModelView[3].xyz);
    float prevClipW = -prevView.z;
    vec2 prevClipXY = vec2(gbufferPreviousProjection[0].x, gbufferPreviousProjection[1].y) * prevView.xy
                    + gbufferPreviousProjection[2].xy * prevView.z;
    vec2 previousUV = prevClipXY / max(prevClipW, 1e-5) * 0.5 + 0.5;
    vec2 velocity = anchorUV - previousUV;
    vec2 historyUV = uv - velocity;
    bool invalid = prevClipW <= 0.0 || any(lessThan(historyUV, vec2(0.0))) || any(greaterThan(historyUV, vec2(1.0)));

#ifdef TAAU_DEPTH_RANGE_CLIP
    float expectedLinearDepth;
    if (centerIsSky) {
        expectedLinearDepth = TAA_DEPTH_SENTINEL;
    } else if (centerMatchesClosest) {
        expectedLinearDepth = -prevView.z;
    } else {
#ifndef VOXY
        vec3 centerViewPos = screenToViewCanonical(applyInverseJitter((vec2(renderPixel) + 0.5) / viewSize, jitterUV), centerDepth);
#endif
        vec3 centerRelWorld = mat3(gbufferModelViewInverse) * centerViewPos
                            + gbufferModelViewInverse[3].xyz
                            + (centerIsHand ? vec3(0.0) : cameraDelta);
        expectedLinearDepth = -(dot(vec3(gbufferPreviousModelView[0].z,
                                         gbufferPreviousModelView[1].z,
                                         gbufferPreviousModelView[2].z), centerRelWorld)
                              + gbufferPreviousModelView[3].z);
    }
    float geoDepthShift = (isSky || isHand) ? 0.0 : (-prevView.z - anchorLinearDepth);
    float curMinPrevDepth = (isSky || isHand) ? expectedLinearDepth : max(-prevView.z, 0.0);
    float curMaxPrevDepth = (!isSky && !isHand && farthestGeoLinearDepth > 0.0)
                          ? max(farthestGeoLinearDepth + geoDepthShift, 0.0) : expectedLinearDepth;
#endif

#if !defined(TAA_FIXED_BLEND) || defined(TAAU)
    float velocityPx = length(velocity * viewSize);
#endif
#ifdef TAAU
    // 同时检查像素速度与相机位移平方（免 sqrt）：前进时即便屏幕中心 velocityPx≈0 也立即退出静止保护。
    float cameraMoved = smoothstep(TAAU_STILL_CAM_SQ_LOW, TAAU_STILL_CAM_SQ_HIGH, dot(cameraDelta, cameraDelta));
    float still = (1.0 - smoothstep(TAAU_STILL_MOTION_LOW, TAAU_STILL_MOTION_HIGH, velocityPx)) * (1.0 - cameraMoved);
    float motionTight = smoothstep(TAAU_MOTION_TIGHT_LOW, TAAU_MOTION_TIGHT_HIGH, velocityPx);
#endif

    TaaNeighborhood stats;
    float upsampleConfidence = 1.0;
#ifdef TAAU
    vec3 current = taaReconstruct(sourcePosition, renderRes, invExposure, isSky, motionTight, stats, upsampleConfidence);
    float localContrast = stats.hi.x - stats.lo.x;
    float localHighContrast = smoothstep(TAAU_FLICKER_CONTRAST_LOW, TAAU_FLICKER_CONTRAST_HIGH, localContrast);
#else
    // 原生分辨率直接复用中心样本，靠多相位抖动实现时间抗锯齿。
    vec3 current;
    stats = taaCrossStatistics(renderPixel, renderRes, invExposure, current);
#endif
    if (invalid || frameCounter == 0) return taaFinishWorkingColor(current, invExposure, outHistoryColor);

    float depthConf = 1.0;
#ifdef TAAU_DEPTH_RANGE_CLIP
    depthConf = taaHistoryDepthRangeConfidence(historyUV, viewSize, expectedLinearDepth, centerIsSky,
                                               curMinPrevDepth, curMaxPrevDepth, !isSky, curHasSky, isHand);
#if TAA_DEBUG_VIEW < 3
    // 移动或低对比区域深度完全失配时直接采用当前帧（blend == 1.0）；仅纯静止高对比细镂空保留温和重置。
#ifdef TAAU
    if (depthConf <= 0.0 && localHighContrast * still <= 0.0) {
#else
    if (depthConf <= 0.0) {
#endif
#if TAA_DEBUG_VIEW == 1
        debugValue = 0.0;
#elif TAA_DEBUG_VIEW == 2
        debugValue = 1.0;
#endif
        return taaFinishWorkingColor(current, invExposure, outHistoryColor);
    }
#endif
#endif
#ifndef TAA_FIXED_BLEND
    float motion = smoothstep(TAA_MOTION_LOW, TAA_MOTION_HIGH, velocityPx);
#endif
    float histContrast = 0.0;
    vec3 history;
    if (isSky) history = taaSampleHistoryBilinear(historyUV, exposureRatio);
    else history = taaSampleHistoryCatmull5(historyUV, viewSize, exposureRatio, histContrast);
#if TAA_DEBUG_VIEW == 3 || TAA_DEBUG_VIEW == 4
    vec3 unrectifiedHistory = history;
#endif
#if TAA_DEBUG_VIEW == 4 || TAA_DEBUG_VIEW == 5
    vec3 hardBoundedHistory = taaBoundHistory(history, stats.lo, stats.hi);
#endif
#ifdef TAA_FIXED_BLEND
    vec3 rectifiedHistory = taaRectifyFixedHistory(history, stats);
#else
    float clipDistance;
    vec3 rectifiedHistory = taaRectifyHistory(history, stats, motion, clipDistance);
#endif
#ifdef TAAU
    float edgeContrast = smoothstep(TAAU_FLICKER_CONTRAST_LOW, TAAU_FLICKER_CONTRAST_HIGH,
                                    max(localContrast, histContrast));
    float histClipDelta = abs(history.x - rectifiedHistory.x);
    // 仅在纯静止（无像素速度且无相机位移）且深度匹配的极端高对比细镂空区使用软钳制，
    // 防止亚像素孔洞单帧被抖动漏采时历史瞬间清零；一旦移动即刻 100% 硬钳制。
    float clampWeight = mix(1.0, TAAU_SUBPIXEL_CLAMP_MIN,
                            still * edgeContrast * depthConf * (isHand ? 0.0 : 1.0));
    history = mix(history, rectifiedHistory, clampWeight);
    // 裁剪加速刷新避开纯静止高对比细镂空（避免与软钳制冲突引发回闪）。
    float clipBoost = smoothstep(0.02, 0.15, histClipDelta) * (1.0 - edgeContrast * still);
#else
    history = rectifiedHistory;
#endif
#ifdef TAAU
    float blendBase = TAAU_BLEND_BASE;
    float depthResetBlend = mix(1.0, TAAU_EDGE_DEPTH_RESET_MIN, localHighContrast * still);
#else
    float blendBase = TAA_BLEND_BASE;
    const float depthResetBlend = 1.0;
#endif
#ifdef TAA_FIXED_BLEND
#ifdef TAAU
    // 运动时常规区域加速刷新至 0.10 消除拖影；极端高对比细镂空控制在 0.055 兼顾去拖影与防闪。
    float motionBlendCap = mix(TAAU_BLEND_MOTION_MAX, TAAU_BLEND_EDGE_MOTION_MAX, edgeContrast);
    float blend = max(mix(blendBase, motionBlendCap, motionTight),
                      mix(blendBase, TAAU_BLEND_CLIP_MAX, clipBoost));
    blend = taaDampFlickerBlend(blend, current.x, history.x, edgeContrast, still, isHand, depthConf);
#else
    float blend = blendBase;
#endif
#ifdef TAAU_DEPTH_RANGE_CLIP
    // 深度失配时默认立即采用当前帧；仅纯静止极端高对比细镂空边缘使用温和重置下限防单帧闪白。
    blend = mix(blend, depthResetBlend, 1.0 - depthConf);
#endif
#else
    float blend = max(blendBase + velocityPx * TAA_BLEND_MOTION, TAA_BLEND_MIN);
    float confidence = pow(upsampleConfidence, TAAU_CONFIDENCE_POWER);
    blend *= confidence * (1.0 - clipDistance);
    // 运动像素的亚像素偏心拒绝。
    vec2 centered = 1.0 - abs(2.0 * fract(historyUV * viewSize) - 1.0);
    float eccentricity = 1.0 - sqrt(centered.x * centered.y);
    blend += (1.0 - blend) * eccentricity * TAA_OFFCENTER_REJECTION * motion * confidence * (1.0 - clipDistance);
#ifdef TAAU
    blend = max(blend, mix(blendBase, TAAU_BLEND_CLIP_MAX, clipBoost));
    blend = taaDampFlickerBlend(blend, current.x, history.x, edgeContrast, still, isHand, depthConf);
#endif
    // 解遮挡作为独立更新下限，完全失配时默认采用当前帧（纯静止高对比细镂空边缘温和重置）。
    float disocclusion = 1.0 - depthConf;
    blend = max(blend, mix(TAA_BLEND_DISOCCCLUSION * disocclusion, depthResetBlend, disocclusion * disocclusion));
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
    return taaFinishWorkingColor(resolved, invExposure, outHistoryColor);
}

#endif
#endif
