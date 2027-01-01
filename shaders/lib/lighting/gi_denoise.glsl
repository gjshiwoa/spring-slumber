// GI + AO 降噪库：1/4 稀疏时域累积（4-way 预取 + 掠视角深度容差 + 5-tap 中值抗噪突变检测）与
// 两级串联 REBLUR 空间降噪（Pass 1 紧半径 4-tap L1 相干 GI+AO 预滤波 + Pass 2 宽半径 6-tap 全屏一致旋转 GI 递归滤波）
// colortex0 采用 RGBA16F 线性存储（rgb=归一化RSM反弹, a=GTAO），免除编解码与随机舍入抖动。
// 依赖：constants.glsl、uniforms.glsl、utils/color.glsl、utils/packing.glsl、utils/space.glsl、utils/noise.glsl、
//       lighting/rsm_gtao.glsl；启用远景 LOD 时另需 compat/lod/scene.glsl（先定义 DH_STAGE_DEFERRED）。
#ifndef LIB_LIGHTING_GI_DENOISE_GLSL
#define LIB_LIGHTING_GI_DENOISE_GLSL

#if defined(STAGE_FRAGMENT) && defined(GI_AO_ACTIVE)

const float GI_LOG2E = 1.44269504089;

#ifdef RSM_ACTIVE
// 6-tap 面积等分黄金螺旋圆盘采样偏移（xy=归一化偏移, z=r^2，Pass 2 宽域 GI 消费 Pass 1 预平滑输出，等效 7x5=35 样本）
const vec3 GI_POISSON6[6] = vec3[6](
    vec3( 0.288675,  0.000000, 0.083333),
    vec3(-0.368684,  0.337745, 0.250000),
    vec3( 0.056433, -0.643026, 0.416667),
    vec3( 0.464703,  0.606123, 0.583333),
    vec3(-0.852787, -0.150846, 0.750000),
    vec3( 0.807834, -0.513878, 0.916667)
);
#elif defined(GTAO)
// 8-tap 面积等分黄金螺旋圆盘采样偏移（xy=归一化偏移, z=r^2，纯 GTAO 模式用）
const vec3 GI_POISSON8[8] = vec3[8](
    vec3( 0.250000,  0.000000, 0.062500),
    vec3(-0.319194,  0.292532, 0.187460),
    vec3( 0.048857, -0.556827, 0.312443),
    vec3( 0.402460,  0.524899, 0.437493),
    vec3(-0.738593, -0.130644, 0.562587),
    vec3( 0.699600, -0.445050, 0.687510),
    vec3(-0.233979,  0.870371, 0.812292),
    vec3(-0.446185, -0.859217, 0.937335)
);
#endif

// 2x2 规范 Bayer 相位 [0.125, 0.375, 0.625, 0.875]：同 Warp 内 8 线程共享偏移方向大幅压低 L2 扇区放大，
// 同时将旋转残差推向高频避免低频结块
float giBayer2x2(ivec2 px) {
    int x = px.x & 1;
    int y = px.y & 1;
    int id = (((x ^ y) & 1) << 1) | y;
    return (float(id) + 0.5) * 0.25;
}

// 无分支 5 元中值（仅 8 次 min/max）：对半分辨率 colortex6 5-tap 十字邻域求中值，
// 免疫单像素蒙特卡洛抖动与天空轮廓边界，同时对 >= 2x2 真实几何/光照变化即时响应
float giMedian5(float a, float b, float c, float d, float e) {
    float p = min(a, b);
    float q = max(a, b);
    float r = min(c, d);
    float s = max(c, d);
    float x = max(p, r);
    float y = min(q, s);
    return clamp(e, min(x, y), max(x, y));
}

// 单 tap 历史重投影双边权重（供 4-way 并发预取复用）
float giHistTapWeight(bool inBounds, vec4 tapMeta, float expectedPrevDepth,
                      float invDepthTol, vec3 normalWorld, float bilinearW) {
    if (!inBounds || tapMeta.a <= 0.0 || tapMeta.r >= TAA_DEPTH_SENTINEL * 0.99) return 0.0;
    float depthDiff = abs(tapMeta.r - expectedPrevDepth);
    float wDepth = 1.0 - depthDiff * invDepthTol;
    if (wDepth <= 0.0) return 0.0;
    vec3 tapNormalW = decodeOctahedral(tapMeta.gb);
    float nDot = dot(normalWorld, tapNormalW);
    if (nDot < GI_TEMPORAL_NORMAL_MIN) return 0.0;
    float wNorm = (nDot - GI_TEMPORAL_NORMAL_MIN) * (1.0 / (1.0 - GI_TEMPORAL_NORMAL_MIN));
    return bilinearW * wDepth * wNorm;
}

// 2x2 几何感知双线性重投影：4-way 无分支并发预取 colortex2+colortex0 消除串行 LGSB，
// 并按视角夹角放宽深度容差防止掠视角平地误判解遮挡闪烁
bool giSampleHistory(vec3 viewPos, vec3 normalView, vec3 normalWorld,
                     mat3 currToPrevRot, vec3 currToPrevTrans,
                     vec2 prevJitterPx, ivec2 regionMaxPx,
                     out vec4 outHist, out float outPrevLen) {
    outHist = vec4(0.0, 0.0, 0.0, 1.0);
    outPrevLen = 0.0;
    if (frameCounter <= 1) return false;

    vec3 prevViewPos = currToPrevRot * viewPos + currToPrevTrans;
    if (prevViewPos.z >= -1e-4) return false;

    vec4 prevClip = gbufferPreviousProjection * vec4(prevViewPos, 1.0);
    if (prevClip.w <= 1e-5) return false;

    vec2 prevFullUv = prevClip.xy / prevClip.w * 0.5 + 0.5;
    if (any(lessThan(prevFullUv, vec2(0.0))) || any(greaterThan(prevFullUv, vec2(1.0)))) return false;

    vec2 prevBufPx = prevFullUv * renderRegionSize() + prevJitterPx;
    vec2 f = prevBufPx - 0.5;
    ivec2 basePx = ivec2(floor(f));
    vec2 frac = f - vec2(basePx);

    float expectedPrevDepth = -prevViewPos.z;
    // 掠视角表面相邻像素线性深度差按 1/|N·V| 放大，补偿容差消除远处草地/墙面微动闪噪
    float viewCos = max(abs(dot(normalView, viewPos)) * inversesqrt(max(dot(viewPos, viewPos), 1e-6)), 0.20);
    float depthTol = max(expectedPrevDepth * (GI_TEMPORAL_DEPTH_REL / viewCos), GI_TEMPORAL_DEPTH_ABS);
    float invDepthTol = 1.0 / max(depthTol, 1e-4);

    ivec2 p00 = basePx;
    ivec2 p10 = basePx + ivec2(1, 0);
    ivec2 p01 = basePx + ivec2(0, 1);
    ivec2 p11 = basePx + ivec2(1, 1);

    bool ok00 = all(greaterThanEqual(p00, ivec2(0))) && all(lessThanEqual(p00, regionMaxPx));
    bool ok10 = all(greaterThanEqual(p10, ivec2(0))) && all(lessThanEqual(p10, regionMaxPx));
    bool ok01 = all(greaterThanEqual(p01, ivec2(0))) && all(lessThanEqual(p01, regionMaxPx));
    bool ok11 = all(greaterThanEqual(p11, ivec2(0))) && all(lessThanEqual(p11, regionMaxPx));

    ivec2 c00 = clamp(p00, ivec2(0), regionMaxPx);
    ivec2 c10 = clamp(p10, ivec2(0), regionMaxPx);
    ivec2 c01 = clamp(p01, ivec2(0), regionMaxPx);
    ivec2 c11 = clamp(p11, ivec2(0), regionMaxPx);

    // 4-way 无分支并发发射 2x2 邻域的元数据与历史缓冲（落于同一 L1 缓存行，消除二次串行 LGSB）
    vec4 m00 = texelFetch(colortex2, c00, 0);
    vec4 m10 = texelFetch(colortex2, c10, 0);
    vec4 m01 = texelFetch(colortex2, c01, 0);
    vec4 m11 = texelFetch(colortex2, c11, 0);
#ifdef RSM_ACTIVE
    vec4 h00 = texelFetch(colortex0, c00, 0);
    vec4 h10 = texelFetch(colortex0, c10, 0);
    vec4 h01 = texelFetch(colortex0, c01, 0);
    vec4 h11 = texelFetch(colortex0, c11, 0);
#else
    float a00 = texelFetch(colortex0, c00, 0).a;
    float a10 = texelFetch(colortex0, c10, 0).a;
    float a01 = texelFetch(colortex0, c01, 0).a;
    float a11 = texelFetch(colortex0, c11, 0).a;
#endif

    float fx0 = 1.0 - frac.x;
    float fy0 = 1.0 - frac.y;
    float w00 = giHistTapWeight(ok00, m00, expectedPrevDepth, invDepthTol, normalWorld, fx0 * fy0);
    float w10 = giHistTapWeight(ok10, m10, expectedPrevDepth, invDepthTol, normalWorld, frac.x * fy0);
    float w01 = giHistTapWeight(ok01, m01, expectedPrevDepth, invDepthTol, normalWorld, fx0 * frac.y);
    float w11 = giHistTapWeight(ok11, m11, expectedPrevDepth, invDepthTol, normalWorld, frac.x * frac.y);

    float wSum = w00 + w10 + w01 + w11;
    if (wSum <= 1e-4) return false;
    float invW = 1.0 / wSum;
#ifdef RSM_ACTIVE
    outHist = (h00 * w00 + h10 * w10 + h01 * w01 + h11 * w11) * invW;
#else
    outHist = vec4(0.0, 0.0, 0.0, (a00 * w00 + a10 * w10 + a01 * w01 + a11 * w11) * invW);
#endif
    outPrevLen = (m00.a * w00 + m10.a * w10 + m01.a * w01 + m11.a * w11) * invW;
    return true;
}

// 仅在 3/4 未更新像素发生解遮挡/历史失效时触发的 2x2 邻近半分辨率双边补洞（数据源为 deferred1 写出的 colortex6）
vec4 giFillDisoccluded(ivec2 pixel, vec3 viewPos, vec3 normalView, vec3 normalWorld,
                       ivec2 phase, ivec2 regionMaxPx, ivec2 halfMaxPx, GiDepthParams depthParams) {
    ivec2 baseHalf = ivec2(floor(vec2(pixel - phase) * 0.5));
    float planeScale = max(-viewPos.z * 0.04, 0.05);

    vec4 sumVal = vec4(0.0);
    float sumW = 0.0;
    vec4 fallbackSum = vec4(0.0);
    float fallbackCount = 0.0;

    for (int dy = 0; dy <= 1; dy++) {
        for (int dx = 0; dx <= 1; dx++) {
            ivec2 halfPx = clamp(baseHalf + ivec2(dx, dy), ivec2(0), halfMaxPx);
            ivec2 tapFullPx = min(halfPx * 2 + phase, regionMaxPx);

            vec4 tapVal = texelFetch(colortex6, halfPx, 0);
            vec3 tapViewPos;
            bool tapIsLod;
            if (!giReadOpaqueViewPos(tapFullPx, depthParams, tapViewPos, tapIsLod)) {
                continue;
            }
            fallbackSum += tapVal;
            fallbackCount += 1.0;

            vec3 tapNormDec = decodeOctahedral(texelFetch(colortex5, tapFullPx, 0).rg);
#ifdef LOD_ACTIVE
            vec3 tapNormW = tapIsLod ? lodNormalToWorld(tapNormDec) : viewToWorldDirection(tapNormDec);
#else
            vec3 tapNormW = viewToWorldDirection(tapNormDec);
#endif
            float planeDist = abs(dot(tapViewPos - viewPos, normalView));
            float wPlane = exp(-planeDist / planeScale);
            float wNorm = pow(max(dot(normalWorld, tapNormW), 0.0), 8.0);
            float w = wPlane * wNorm;
            sumVal += tapVal * w;
            sumW += w;
        }
    }

    if (sumW > 1e-4) return sumVal / sumW;
    if (fallbackCount > 0.0) return fallbackSum / fallbackCount;
    return vec4(0.0, 0.0, 0.0, 1.0);
}

// deferred2 主逻辑：全渲染分辨率 1/4 稀疏更新 + 3/4 直接复用历史（仅失效分支补洞），输出 colortex0 与 colortex2
void giTemporalAccumulate(ivec2 pixel, vec2 jitterUv, vec2 prevJitterPx, vec2 invViewSize, vec2 projInvXY,
                          mat3 currToPrevRot, vec3 currToPrevTrans,
                          out vec4 outHistory, out vec4 outMeta) {
    ivec2 regionSize = giRenderRegionSizePx();
    ivec2 regionMaxPx = regionSize - 1;
    ivec2 halfMaxPx = max((regionSize + 1) / 2 - 1, ivec2(0));

    GiDepthParams depthParams;
    giPrepareDepthParams(jitterUv, invViewSize, projInvXY, depthParams);

    vec3 viewPos;
    bool isLod;
    if (!giReadOpaqueViewPos(pixel, depthParams, viewPos, isLod)) {
        outHistory = vec4(0.0, 0.0, 0.0, 1.0);
        outMeta = vec4(TAA_DEPTH_SENTINEL, 0.5, 0.5, 0.0);
        return;
    }

    float linearDepth = min(-viewPos.z, TAA_DEPTH_SENTINEL * 0.99);
    vec3 normalDec = decodeOctahedral(texelFetch(colortex5, pixel, 0).rg);
#ifdef LOD_ACTIVE
    vec3 normalView  = isLod ? lodNormalToView(normalDec)  : normalDec;
    vec3 normalWorld = isLod ? lodNormalToWorld(normalDec) : viewToWorldDirection(normalDec);
#else
    vec3 normalView  = normalDec;
    vec3 normalWorld = viewToWorldDirection(normalDec);
#endif
    normalWorld = normalize(normalWorld);

    vec4 histVal;
    float prevLen;
    bool histValid = giSampleHistory(viewPos, normalView, normalWorld, currToPrevRot, currToPrevTrans,
                                     prevJitterPx, regionMaxPx, histVal, prevLen);

    ivec2 phase = giPhaseOffset();
    ivec2 halfPx = clamp(pixel >> 1, ivec2(0), halfMaxPx);
    ivec2 updatedFullPx = min(halfPx * 2 + phase, regionMaxPx);
    bool isUpdated = (pixel == updatedFullPx);

    float newLen = 1.0;
    if (isUpdated) {
        // 本帧轮到更新的 1/4 像素：直取 deferred1 写入 colortex6 的半分辨率精确追踪值并与历史 EMA 融合
        vec4 curVal = texelFetch(colortex6, halfPx, 0);
        if (histValid) {
            // 5-tap 半分辨率十字中值判突变（同 L1 缓存行零额外深度读）：防止 8-sample RSM/GTAO 正常蒙特卡洛方差
            // 误将历史打回 4~8 帧导致隐性增噪，同时保持对真实敲方块/光源切换的即时重置响应
            vec4 nL = texelFetch(colortex6, max(halfPx - ivec2(1, 0), ivec2(0)), 0);
            vec4 nR = texelFetch(colortex6, min(halfPx + ivec2(1, 0), halfMaxPx), 0);
            vec4 nD = texelFetch(colortex6, max(halfPx - ivec2(0, 1), ivec2(0)), 0);
            vec4 nU = texelFetch(colortex6, min(halfPx + ivec2(0, 1), halfMaxPx), 0);

#ifdef GTAO
            float medAo = giMedian5(nL.a, nR.a, nD.a, nU.a, curVal.a);
            float aoJump = abs(medAo - histVal.a);
#else
            float aoJump = 0.0;
#endif
#ifdef RSM_ACTIVE
            float curLuma = rgbToLuma(curVal.rgb);
            float lL = rgbToLuma(nL.rgb);
            float lR = rgbToLuma(nR.rgb);
            float lD = rgbToLuma(nD.rgb);
            float lU = rgbToLuma(nU.rgb);
            float medLuma = giMedian5(lL, lR, lD, lU, curLuma);
            float histLuma = rgbToLuma(histVal.rgb);
            float lumaJump = abs(medLuma - histLuma) / max(max(medLuma, histLuma), 0.08);

            // 孤立单帧极值萤火虫软钳制：仅在单像素同时远高于历史与四邻最大值时柔和回拉，不压暗正常亮区
            float nMaxLuma = max(max(lL, lR), max(lD, lU));
            float ffCap = max(max(histLuma, nMaxLuma) * 2.5, 0.20);
            if (prevLen >= 4.0 && curLuma > ffCap) {
                curVal.rgb *= ffCap / curLuma;
            }

            float effPrevLen = prevLen;
            if (lumaJump > 0.80 && aoJump > 0.25) {
                effPrevLen = min(effPrevLen, 3.0);
            } else if (aoJump > 0.35) {
                effPrevLen = min(effPrevLen, 4.0);
            } else if (lumaJump > 0.85) {
                effPrevLen = min(effPrevLen, 8.0);
            }
#else
            float effPrevLen = aoJump > 0.35 ? min(prevLen, 4.0) : prevLen;
#endif

            newLen = min(effPrevLen + 1.0, GI_MAX_HISTORY);
            float blendAlpha = 1.0 / newLen;
            outHistory = mix(histVal, curVal, blendAlpha);
        } else {
            outHistory = curVal;
            newLen = 1.0;
        }
    } else if (histValid) {
        // 其余 3/4 像素（历史有效）：直接复用精确重投影历史，零升采样糊化
        outHistory = histVal;
        newLen = prevLen;
    } else {
        // 仅解遮挡/屏幕边缘的历史失效分支：用 2x2 邻近本帧新样本双边补洞
        outHistory = giFillDisoccluded(pixel, viewPos, normalView, normalWorld,
                                       phase, regionMaxPx, halfMaxPx, depthParams);
        newLen = 1.0;
    }

#ifdef RSM_ACTIVE
    outHistory = vec4(clamp(outHistory.rgb, vec3(0.0), vec3(RSM_BOUNCE_CAP)), clamp(outHistory.a, 0.0, 1.0));
#else
    outHistory = vec4(0.0, 0.0, 0.0, clamp(outHistory.a, 0.0, 1.0));
#endif
    outMeta = vec4(linearDepth, encodeOctahedral(normalWorld), newLen);
}

// REBLUR 空间双边切平面距离辅助（复用循环外预计算的 planeGrad / planeBase / centerPlaneD，免逐 tap 重建 viewPos）
float giReblurPlaneDist(ivec2 tapPx, float tapDepth, vec2 planeGrad, float planeBase, float centerPlaneD) {
    return abs(tapDepth * (dot(vec2(tapPx), planeGrad) + planeBase) - centerPlaneD);
}

// deferred3（REBLUR Pass 1）：紧半径 L1 相干预滤波
// - 双通道（RSM+GTAO）：4-way 无分支并发预取紧邻 4-tap，同步输出最终锐利 GTAO 与抹平 2x2 棋盘的预平滑 GI（供 Pass 2 宽核消费）；
// - 纯 GTAO（下界/末地/关 RSM）：8-tap 2-way 并发紧半径滤波，无需 Pass 2。
vec4 giReblurPass1(ivec2 pixel, vec2 jitterUv, vec2 invViewSize, vec2 projInvXY, bool rsmSunActive) {
    vec4 centerVal  = texelFetch(colortex0, pixel, 0);
    vec4 centerMeta = texelFetch(colortex2, pixel, 0);
    float centerDepth = centerMeta.r;
    float historyLen  = centerMeta.a;

    if (historyLen <= 0.0 || centerDepth >= TAA_DEPTH_SENTINEL * 0.99) {
        return centerVal;
    }

    ivec2 regionSize  = giRenderRegionSizePx();
    ivec2 regionMaxPx = regionSize - 1;
    vec2 invRegionScale = 1.0 / renderRegionScale();
    vec2 xyScale = (2.0 * invViewSize * invRegionScale) * projInvXY;
    vec2 xyBias  = (2.0 * (0.5 * invViewSize - jitterUv) * invRegionScale - 1.0) * projInvXY;

    vec3 centerNormalW = decodeOctahedral(centerMeta.gb);
    vec3 centerNormalV = mat3(gbufferModelView) * centerNormalW;
    vec2 planeGrad     = xyScale * centerNormalV.xy;
    float planeBase    = dot(xyBias, centerNormalV.xy) - centerNormalV.z;
    float centerPlaneD = centerDepth * (dot(vec2(pixel), planeGrad) + planeBase);

    float planeScale     = max(centerDepth * 0.035, 0.04);
    float invPlaneGiLog2 = GI_LOG2E / (planeScale * 1.80);
    float invPlaneAoLog2 = GI_LOG2E / (planeScale * 0.80);

#ifdef RSM_ACTIVE
    // 夜间与水下直接跳过 GI 滤波，避免空耗带宽
    bool rsmLocal = rsmSunActive && (centerDepth <= rsmEffectiveShadowDistance() + 4.0);
    float convGi  = clamp((historyLen - 1.0) / max(GI_REBLUR_CONVERGE_GI - 1.0, 1.0), 0.0, 1.0);
#ifdef GTAO
    float convAo = clamp((historyLen - 1.0) / max(GI_REBLUR_CONVERGE - 1.0, 1.0), 0.0, 1.0);
    float convAoCurve = convAo * (2.0 - convAo);
    float radiusPx = mix(GI_REBLUR_MAX_RADIUS_AO, GI_REBLUR_MIN_RADIUS_AO, convAoCurve);
#else
    if (!rsmLocal) return vec4(0.0, 0.0, 0.0, 1.0);
    float radiusPx = mix(2.6, 1.4, convGi);
#endif

    // 4-tap 零质心对称十字（±0.72 / ±0.96）：2x2 Bayer 压缩至 [0, PI/2) 确保四相位全独立且同 Warp 高度相干，
    // 复用 ±offX / ±offY 减半旋转与取整开销并严格对称
    float angle = fract(giBayer2x2(pixel) * 0.25 + float(frameCounter & 255) * (GOLDEN_RATIO * 0.25)) * TAU;
    float cs = cos(angle);
    float sn = sin(angle);
    ivec2 offX = ivec2(round(vec2(cs, -sn) * (0.72 * radiusPx)));
    ivec2 offY = ivec2(round(vec2(sn,  cs) * (0.96 * radiusPx)));

    ivec2 raw0 = pixel + offX;
    ivec2 raw1 = pixel - offX;
    ivec2 raw2 = pixel + offY;
    ivec2 raw3 = pixel - offY;

    bool ok0 = raw0 != pixel && all(greaterThanEqual(raw0, ivec2(0))) && all(lessThanEqual(raw0, regionMaxPx));
    bool ok1 = raw1 != pixel && all(greaterThanEqual(raw1, ivec2(0))) && all(lessThanEqual(raw1, regionMaxPx));
    bool ok2 = raw2 != pixel && all(greaterThanEqual(raw2, ivec2(0))) && all(lessThanEqual(raw2, regionMaxPx));
    bool ok3 = raw3 != pixel && all(greaterThanEqual(raw3, ivec2(0))) && all(lessThanEqual(raw3, regionMaxPx));

    ivec2 px0 = clamp(raw0, ivec2(0), regionMaxPx);
    ivec2 px1 = clamp(raw1, ivec2(0), regionMaxPx);
    ivec2 px2 = clamp(raw2, ivec2(0), regionMaxPx);
    ivec2 px3 = clamp(raw3, ivec2(0), regionMaxPx);

    // 4-way 无分支并发发射 colortex2 与 colortex0：紧邻 1~2 px 几乎全命中 L1，一次同时喂饱 AO 与 GI
    vec4 m0 = texelFetch(colortex2, px0, 0);
    vec4 m1 = texelFetch(colortex2, px1, 0);
    vec4 m2 = texelFetch(colortex2, px2, 0);
    vec4 m3 = texelFetch(colortex2, px3, 0);
    vec4 v0 = texelFetch(colortex0, px0, 0);
    vec4 v1 = texelFetch(colortex0, px1, 0);
    vec4 v2 = texelFetch(colortex0, px2, 0);
    vec4 v3 = texelFetch(colortex0, px3, 0);

    float giW   = mix(0.45, 1.0, convGi);
    vec3  giSum = centerVal.rgb * giW;
    float aoSum = centerVal.a;
    float aoW   = 1.0;

    ivec2 tapPxs[4]   = ivec2[4](px0, px1, px2, px3);
    bool  tapOks[4]   = bool[4](ok0, ok1, ok2, ok3);
    vec4  tapMetas[4] = vec4[4](m0, m1, m2, m3);
    vec4  tapVals[4]  = vec4[4](v0, v1, v2, v3);
    const float innerRSq[4] = float[4](0.5184, 0.5184, 0.9216, 0.9216);

    for (int i = 0; i < 4; i++) {
        vec4 tm = tapMetas[i];
        float td = tm.r;
        if (!tapOks[i] || tm.a <= 0.0 || td >= TAA_DEPTH_SENTINEL * 0.99) continue;

        vec3 tnW = decodeOctahedral(tm.gb);
        float nDot = dot(centerNormalW, tnW);
        if (nDot < 0.25) continue;

        float planeDist = giReblurPlaneDist(tapPxs[i], td, planeGrad, planeBase, centerPlaneD);
        float rSq = innerRSq[i];
        float nDot2 = nDot * nDot;
        float nDot4 = nDot2 * nDot2;

#ifdef GTAO
        float nDot8 = nDot4 * nDot4;
        float wAo = exp2(-planeDist * invPlaneAoLog2 - rSq * (1.15 * GI_LOG2E)) * (nDot8 * nDot8);
        aoSum += tapVals[i].a * wAo;
        aoW   += wAo;
#endif
        if (rsmLocal) {
            // 复用已读近邻抹平 2x2 棋盘交错噪点，补齐宽核内圈盲区且零额外纹理读取
            float wGi = exp2(-planeDist * invPlaneGiLog2 - rSq * (0.35 * GI_LOG2E)) * nDot4;
            giSum += tapVals[i].rgb * wGi;
            giW   += wGi;
        }
    }

#ifdef GTAO
    float outAo = clamp(aoSum / aoW, 0.0, 1.0);
#else
    float outAo = 1.0;
#endif
    if (!rsmLocal) return vec4(0.0, 0.0, 0.0, outAo);
    vec3 outGi = clamp(giSum / giW, vec3(0.0), vec3(RSM_BOUNCE_CAP));
    return vec4(outGi, outAo);

#elif defined(GTAO)
    // 纯 GTAO 模式（下界/末地/关闭 RSM）：8-tap 2-way 无分支并发紧半径滤波（无需 Pass 2）
    float convAo = clamp((historyLen - 1.0) / max(GI_REBLUR_CONVERGE - 1.0, 1.0), 0.0, 1.0);
    float convAoCurve = convAo * (2.0 - convAo);
    float aoRadiusPx = mix(GI_REBLUR_MAX_RADIUS_AO, GI_REBLUR_MIN_RADIUS_AO, convAoCurve);

    float angle = fract(giBayer2x2(pixel) + float(frameCounter & 255) * GOLDEN_RATIO) * TAU;
    float cs = cos(angle) * aoRadiusPx;
    float sn = sin(angle) * aoRadiusPx;
    mat2 scaledRot = mat2(cs, -sn, sn, cs);

    float aoSum = centerVal.a;
    float aoW   = 1.0;

    for (int i = 0; i < 8; i += 2) {
        vec3 p0 = GI_POISSON8[i];
        vec3 p1 = GI_POISSON8[i + 1];
        ivec2 raw0 = pixel + ivec2(round(scaledRot * p0.xy));
        ivec2 raw1 = pixel + ivec2(round(scaledRot * p1.xy));
        bool ok0 = raw0 != pixel && all(greaterThanEqual(raw0, ivec2(0))) && all(lessThanEqual(raw0, regionMaxPx));
        bool ok1 = raw1 != pixel && all(greaterThanEqual(raw1, ivec2(0))) && all(lessThanEqual(raw1, regionMaxPx));
        ivec2 px0 = clamp(raw0, ivec2(0), regionMaxPx);
        ivec2 px1 = clamp(raw1, ivec2(0), regionMaxPx);

        vec4 m0 = texelFetch(colortex2, px0, 0);
        vec4 m1 = texelFetch(colortex2, px1, 0);
        float a0 = texelFetch(colortex0, px0, 0).a;
        float a1 = texelFetch(colortex0, px1, 0).a;

        if (ok0 && m0.a > 0.0 && m0.r < TAA_DEPTH_SENTINEL * 0.99) {
            float nDot = dot(centerNormalW, decodeOctahedral(m0.gb));
            if (nDot >= 0.25) {
                float planeDist = giReblurPlaneDist(px0, m0.r, planeGrad, planeBase, centerPlaneD);
                float n2 = nDot * nDot;
                float n4 = n2 * n2;
                float n8 = n4 * n4;
                float wAo = exp2(-planeDist * invPlaneAoLog2 - p0.z * (1.15 * GI_LOG2E)) * (n8 * n8);
                aoSum += a0 * wAo;
                aoW   += wAo;
            }
        }
        if (ok1 && m1.a > 0.0 && m1.r < TAA_DEPTH_SENTINEL * 0.99) {
            float nDot = dot(centerNormalW, decodeOctahedral(m1.gb));
            if (nDot >= 0.25) {
                float planeDist = giReblurPlaneDist(px1, m1.r, planeGrad, planeBase, centerPlaneD);
                float n2 = nDot * nDot;
                float n4 = n2 * n2;
                float n8 = n4 * n4;
                float wAo = exp2(-planeDist * invPlaneAoLog2 - p1.z * (1.15 * GI_LOG2E)) * (n8 * n8);
                aoSum += a1 * wAo;
                aoW   += wAo;
            }
        }
    }
    float outAo = clamp(aoSum / aoW, 0.0, 1.0);
    return vec4(0.0, 0.0, 0.0, outAo);
#else
    return centerVal;
#endif
}

#ifdef RSM_ACTIVE
// deferred4（REBLUR Pass 2，仅主世界启用 RSM 时运行）：宽半径 6-tap GI 递归滤波
// 全屏帧一致旋转（100% 吃满 32 B L2 Sector + 相邻 Warp 共享 L1）+ 1-way 无分支成对发射（保高 SM Occupancy 消 TEXTHR），
// 消费 Pass 1 已预平滑的线性 RGBA16F colortex0.rgb（等效 7x5=35 有效样本），原样透传 Pass 1 的锐利 GTAO（colortex0.a）。
vec4 giReblurPass2(ivec2 pixel, vec2 jitterUv, vec2 invViewSize, vec2 projInvXY,
                   vec2 rotCsSn, bool rsmSunActive) {
    vec4 centerVal = texelFetch(colortex0, pixel, 0);
    if (!rsmSunActive) {
        return vec4(0.0, 0.0, 0.0, centerVal.a);
    }

    vec4 centerMeta = texelFetch(colortex2, pixel, 0);
    float centerDepth = centerMeta.r;
    float historyLen  = centerMeta.a;

    if (historyLen <= 0.0 || centerDepth >= TAA_DEPTH_SENTINEL * 0.99
     || centerDepth > rsmEffectiveShadowDistance() + 4.0) {
        return centerVal;
    }

    ivec2 regionSize  = giRenderRegionSizePx();
    ivec2 regionMaxPx = regionSize - 1;
    vec2 invRegionScale = 1.0 / renderRegionScale();
    vec2 xyScale = (2.0 * invViewSize * invRegionScale) * projInvXY;
    vec2 xyBias  = (2.0 * (0.5 * invViewSize - jitterUv) * invRegionScale - 1.0) * projInvXY;

    vec3 centerNormalW = decodeOctahedral(centerMeta.gb);
    vec3 centerNormalV = mat3(gbufferModelView) * centerNormalW;
    vec2 planeGrad     = xyScale * centerNormalV.xy;
    float planeBase    = dot(xyBias, centerNormalV.xy) - centerNormalV.z;
    float centerPlaneD = centerDepth * (dot(vec2(pixel), planeGrad) + planeBase);

    float planeScale     = max(centerDepth * 0.035, 0.04);
    float invPlaneGiLog2 = GI_LOG2E / (planeScale * 1.80);

    float convGi   = clamp((historyLen - 1.0) / max(GI_REBLUR_CONVERGE_GI - 1.0, 1.0), 0.0, 1.0);
    float resScale = clamp(float(regionSize.y) / 720.0, 0.75, 2.5);
    float meterPx  = 0.5 * gbufferProjection[1].y * float(regionSize.y) / max(centerDepth, 0.5);
    float giWorldR = mix(GI_REBLUR_WORLD_MAX_GI, GI_REBLUR_WORLD_MIN_GI, convGi);
    float giMinPx  = mix(GI_REBLUR_MAX_RADIUS_MIN, GI_REBLUR_MIN_RADIUS_MIN, convGi) * resScale;
    float giMaxPx  = mix(GI_REBLUR_MAX_RADIUS_MAX, GI_REBLUR_MIN_RADIUS_MAX, convGi) * resScale;
    float giRadiusPx = clamp(giWorldR * meterPx, giMinPx, giMaxPx);

    // 全屏帧一致黄金角旋转（由 fullscreen_vsh 预计算 cos/sin 并预乘半径免逐像素 SFU）：
    // 同 Warp 32 像素沿同一方向平移，消除 2x2 像素级旋转造成的 2x L2 扇区浪费；
    // Pass 1 已做逐像素 2x2 Bayer 预滤波，Pass 2 逐帧旋转兼具高缓存命中与平滑时域收敛
    vec2 scaledCsSn = rotCsSn * giRadiusPx;
    mat2 scaledRot = mat2(scaledCsSn.x, -scaledCsSn.y, scaledCsSn.y, scaledCsSn.x);

    float giW   = mix(0.35, 1.0, convGi);
    vec3  giSum = centerVal.rgb * giW;

    for (int i = 0; i < 6; i++) {
        vec3 p = GI_POISSON6[i];
        ivec2 raw = pixel + ivec2(round(scaledRot * p.xy));
        bool ok = raw != pixel && all(greaterThanEqual(raw, ivec2(0))) && all(lessThanEqual(raw, regionMaxPx));
        ivec2 px = clamp(raw, ivec2(0), regionMaxPx);

        // 1-way 无分支成对发射 colortex2 与 colortex0：打破双次串行 LGSB 同时压低寄存器占用保高 SM Occupancy
        vec4 m = texelFetch(colortex2, px, 0);
        vec3 gVal = texelFetch(colortex0, px, 0).rgb;

        if (ok && m.a > 0.0 && m.r < TAA_DEPTH_SENTINEL * 0.99) {
            float nDot = dot(centerNormalW, decodeOctahedral(m.gb));
            if (nDot >= 0.25) {
                float planeDist = giReblurPlaneDist(px, m.r, planeGrad, planeBase, centerPlaneD);
                float n2 = nDot * nDot;
                float wGi = exp2(-planeDist * invPlaneGiLog2 - p.z * (0.50 * GI_LOG2E)) * (n2 * n2);
                giSum += gVal * wGi;
                giW   += wGi;
            }
        }
    }

    vec3 outGi = clamp(giSum / giW, vec3(0.0), vec3(RSM_BOUNCE_CAP));
    return vec4(outGi, centerVal.a);
}
#endif

#endif // STAGE_FRAGMENT && GI_AO_ACTIVE
#endif
