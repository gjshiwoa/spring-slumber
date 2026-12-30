// 屏幕空间反射追踪：视锥裁剪、屏幕域均匀像素步进、二分精修与命中验证（仅片段阶段）。
// 依赖：constants.glsl、uniforms.glsl、utils/noise.glsl、utils/space.glsl；
// 启用远景 LOD 时另需 compat/lod/scene.glsl。
#ifndef LIB_WATER_SSR_GLSL
#define LIB_WATER_SSR_GLSL

#ifdef STAGE_FRAGMENT

#ifdef VOXY
// 由已读取的原版/Voxy 深度直接换算负倒数视深（1/viewZ < 0），免循环内 textureSize 与 3×mat4 乘法。
float waterSsrDepthFromVoxySamples(float d, float vxD, ivec2 vxPx,
                                   float projC, float invNegProjD, VoxyDepthZParams vxParams) {
    if (d < TAA_HAND_DEPTH) return 1.0;
    float bestInvZ = d < 1.0 ? ((d * 2.0 - 1.0 + projC) * invNegProjD) : 1.0;
    float lodInvZ;
    if (voxyDepthSampleToInvViewZ(vxD, vxPx, vxParams, lodInvZ)) {
        bestInvZ = bestInvZ < 0.0 ? min(bestInvZ, lodInvZ) : lodInvZ;
    }
    return bestInvZ;
}
#elif defined(DISTANT_HORIZONS)
// 由已读取的原版/DH 深度闭式换算负倒数视深（1/viewZ < 0），免循环内除法、textureSize 与 mat4*vec4。
float waterSsrDepthFromDhSamples(float d, float dhD,
                                 float projC, float invNegProjD,
                                 float dhProjC, float invNegDhProjD) {
    if (d < TAA_HAND_DEPTH) return 1.0;
    if (d < 1.0) return (d * 2.0 - 1.0 + projC) * invNegProjD;
    if (dhD > 0.0 && dhD < 1.0) {
        float invZ = (dhD * 2.0 - 1.0 + dhProjC) * invNegDhProjD;
        return invZ < 0.0 ? invZ : 1.0;
    }
    return 1.0;
}
#endif

// 按 buffer 像素坐标读取不透明深度；LOD 档返回沿屏幕线段线性的负倒数视深（1/viewZ < 0）。
float waterSsrDepth(vec2 px, ivec2 maxPixel,
                    float projC, float invNegProjD
#ifdef VOXY
                    , VoxyDepthZParams vxParams
#elif defined(DISTANT_HORIZONS)
                    , float dhProjC, float invNegDhProjD
#endif
                    ) {
    ivec2 pixel = clamp(ivec2(px), ivec2(0), maxPixel);
    float d = texelFetch(depthtex1, pixel, 0).r;
#ifdef VOXY
    ivec2 vxPx = min(pixel, vxParams.maxPixel);
    float vxD = d >= TAA_HAND_DEPTH ? texelFetch(vxDepthTexOpaque, vxPx, 0).r : 1.0;
    return waterSsrDepthFromVoxySamples(d, vxD, vxPx, projC, invNegProjD, vxParams);
#elif defined(DISTANT_HORIZONS)
    float dhD = d >= 1.0 ? texelFetch(DH_DEPTH_OPAQUE, pixel, 0).r : 1.0;
    return waterSsrDepthFromDhSamples(d, dhD, projC, invNegProjD, dhProjC, invNegDhProjD);
#else
    return d;
#endif
}

bool waterSsrValidDepth(float d) {
#ifdef LOD_ACTIVE
    return d < 0.0; // 负倒数视深有效，1.0 为天空或手部
#else
    return d < 1.0 && d >= TAA_HAND_DEPTH;
#endif
}

// 视锥内射线深度命中快速判定：原版 rayZ <= 1.0（d < rayZ 自动排除天空），
// LOD 下 rayZ = -1/clip.w < 0（d < rayZ 自动排除天空与手部 1.0）。
bool waterSsrDepthHit(float d, float rayZ) {
#ifdef LOD_ACTIVE
    return d < rayZ;
#else
    return d < rayZ && d >= TAA_HAND_DEPTH;
#endif
}

vec3 waterSsrViewPosition(vec2 bufferUv, float d, vec2 jitterUv) {
    vec2 fullUv = applyInverseJitter(bufferUv, jitterUv);
#ifdef LOD_ACTIVE
    // LOD 档 d 即精修终点负倒数视深（1/viewZ < 0），按当前原版透视闭式重建命中坐标，免二次深度采样与矩阵乘法。
    float viewZ = 1.0 / d;
    vec2 ndc = fullUv * 2.0 - 1.0;
    return vec3(ndc / vec2(gbufferProjection[0].x, gbufferProjection[1].y) * (-viewZ), viewZ);
#else
    return screenToViewCanonical(fullUv, d);
#endif
}

// 深度带命中验证：检查精修交点穿透深度是否落在整步跨度容差内，拒收前景剪影伪命中。
float waterSsrHitConfidence(float rayDepthW, float bandLoZ, float bandHiZ, float sceneDepthW, float projC, float projD) {
#ifdef LOD_ACTIVE
    float rayD   = -1.0 / rayDepthW;
    float bandLo = -1.0 / bandLoZ;
    float bandHi = -1.0 / bandHiZ;
    float sceneD = -1.0 / sceneDepthW;
#else
    float rayD   = projD / (rayDepthW  * 2.0 - 1.0 + projC);
    float bandLo = projD / (bandLoZ    * 2.0 - 1.0 + projC);
    float bandHi = projD / (bandHiZ    * 2.0 - 1.0 + projC);
    float sceneD = projD / (sceneDepthW * 2.0 - 1.0 + projC);
#endif
    float band = abs(bandHi - bandLo) * WATER_SSR_HIT_BIAS + WATER_SSR_HIT_TOLERANCE;
    float residual = abs(rayD - sceneD) / max(band, 1e-5);
    return 1.0 - smoothstep(WATER_SSR_CONFIDENCE_START, 1.0, residual);
}

// 方向一致性信任：利用已重建的命中点观察空间坐标检查射线方向夹角，过滤深度跳变伪命中。
float waterSsrDirectionTrust(vec3 origin, vec3 dir, vec3 hitView) {
#ifndef WATER_SSR_DIR_TRUST
    return 1.0;
#else
    vec3 toHit = hitView - origin;
    float dirDot = dot(toHit * inversesqrt(max(dot(toHit, toHit), 1e-8)), dir);
    return smoothstep(WATER_SSR_DIR_MIN_DOT, 1.0, dirDot);
#endif
}

// Liang-Barsky 半空间裁剪：在 f(t) = f0 + fd * t >= 0 约束下收窄 [tEnter, tExit]。
bool waterSsrClipHalfSpace(float f0, float fd, inout float tEnter, inout float tExit) {
    if (abs(fd) < 1e-6) return f0 >= 0.0;
    float t = -f0 / fd;
    if (fd > 0.0) tEnter = max(tEnter, t);
    else          tExit  = min(tExit, t);
    return tEnter <= tExit;
}

// 判定裁剪后的射线出口是否落在视锥远平面内。
bool waterSsrExitsFarPlane(vec4 cs, vec4 cd, float tEnter, float tExit) {
    float fd = cd.w - cd.z;
    if (fd >= 0.0) return false;
    float tFar = (cs.z - cs.w) / fd;
    if (tFar < tEnter || tFar > tExit) return false;
    vec4 p = cs + cd * tFar;
    return p.w >= max(abs(p.x), abs(p.y));
}

// 屏幕域二分精修：在 (lo, hi] 内夹逼面后侧交点，并返回最终 hi 处的场景深度。
float waterSsrRefine(vec3 sa, vec3 seg, float lo, float hi, float hiDepth,
                     ivec2 maxPixel, float projC, float invNegProjD,
#ifdef VOXY
                     VoxyDepthZParams vxParams,
#elif defined(DISTANT_HORIZONS)
                     float dhProjC, float invNegDhProjD,
#endif
                     out float refinedDepth) {
    refinedDepth = hiDepth;
    float intervalLengthSq = dot(seg.xy, seg.xy);
#ifdef LOD_ACTIVE
    // 远景最多 5 次二分，区间小于 0.25 buffer 像素时早退（与 texelFetch 整数栅格精度匹配，减半串行 LGSB）。
    for (int j = 0; j < 5; j++) {
        if (intervalLengthSq * (hi - lo) * (hi - lo) <= 0.0625) break;
#else
    // 原版最多 4 次二分，区间小于 0.25 buffer 像素时早退（texelFetch 整数栅格下已达亚像素精度，省串行 LGSB）。
    for (int j = 0; j < 4; j++) {
        if (intervalLengthSq * (hi - lo) * (hi - lo) <= 0.0625) break;
#endif
        float mid = (lo + hi) * 0.5;
        vec3 spm = sa + seg * mid;
        float zm = waterSsrDepth(spm.xy, maxPixel, projC, invNegProjD
#ifdef VOXY
                                 , vxParams
#elif defined(DISTANT_HORIZONS)
                                 , dhProjC, invNegDhProjD
#endif
                                 );
        if (waterSsrDepthHit(zm, spm.z)) {
            hi = mid;
            refinedDepth = zm;
        } else {
            lo = mid;
        }
    }
    return hi;
}

// 沿反射方向对 depthtex1 做全屏屏幕空间渐进步进，命中返回 buffer UV、置信度、深度与复用命中点观察坐标。
bool waterSSR(vec3 viewPos, vec3 reflDirView, float distWorld, vec3 faceNormalView, vec2 jitterUv,
              out vec2 hitBufUv, out float hitConfidence, out float hitDepth, out vec3 hitViewPos) {
    hitBufUv = vec2(0.0);
    hitConfidence = 0.0;
    hitDepth = 1.0;
    hitViewPos = vec3(0.0);
    vec3 dir = reflDirView;
    // 沿几何面法线向反射射线所在一侧推离起点（水上推向空气、水下 TIR 推向水内），避免自相交。
    float pushSign = dot(dir, faceNormalView) < 0.0 ? -1.0 : 1.0;
    vec3 origin = viewPos + faceNormalView * (pushSign * clamp(distWorld / 60.0, 0.01, 0.33));

    // 视锥半空间裁剪（LOD 档仅裁 xy 与近面，并用 LOD 视距封顶）。
    vec4 cs = gbufferProjection * vec4(origin, 1.0);
    vec4 cd = gbufferProjection * vec4(dir, 0.0);
    float tEnter = 0.0;
#ifdef LOD_ACTIVE
    float tExit = max(boundaryFogDistance(), far) * 2.0;
    if (!waterSsrClipHalfSpace(cs.w + cs.z, cd.w + cd.z, tEnter, tExit)) return false;
    const int clipAxes = 2;
#else
    float tExit = 1e20;
    const int clipAxes = 3;
#endif
    for (int i = 0; i < clipAxes; i++) {
        if (!waterSsrClipHalfSpace(cs.w + cs[i], cd.w + cd[i], tEnter, tExit) ||
            !waterSsrClipHalfSpace(cs.w - cs[i], cd.w - cd[i], tEnter, tExit)) return false;
    }
    if (tExit <= tEnter) return false;
#ifdef LOD_ACTIVE
    bool farPlaneExit = true;
#else
    bool farPlaneExit = waterSsrExitsFarPlane(cs, cd, tEnter, tExit);
#endif

    // 端点投影并折叠进带 jitter 的有效渲染子区域（兼容 TAAU / SR_UPSCALE）。
    vec4 clip0 = cs + cd * tEnter;
    vec4 clip1 = cs + cd * tExit;
    if (abs(clip0.w) < 1e-8 || abs(clip1.w) < 1e-8) return false;
    vec3 s0 = vec3(clip0.xy / clip0.w * 0.5 + 0.5, clip0.z / clip0.w * 0.5 + 0.5);
    vec3 s1 = vec3(clip1.xy / clip1.w * 0.5 + 0.5, clip1.z / clip1.w * 0.5 + 0.5);
#ifdef LOD_ACTIVE
    s0.z = -1.0 / clip0.w;
    s1.z = -1.0 / clip1.w;
#endif
#if defined(TAAU) || defined(SR_UPSCALE)
    vec2 limit = renderRegionScale();
#else
    vec2 limit = vec2(1.0);
#endif
    s0.xy = s0.xy * limit + jitterUv;
    s1.xy = s1.xy * limit + jitterUv;

    vec2 segDelta = s1.xy - s0.xy;
    float aEnter = 0.0;
    float aExit = 1.0;
    for (int i = 0; i < 2; i++) {
        if (!waterSsrClipHalfSpace(s0[i], segDelta[i], aEnter, aExit) ||
            !waterSsrClipHalfSpace(limit[i] - s0[i], -segDelta[i], aEnter, aExit)) return false;
    }
    if (aExit <= aEnter) return false;

    // 换算到 buffer 像素域并预先钳入有效像素边界，循环内免重复 clamp。
    vec3 sa = mix(s0, s1, aEnter);
    vec3 sb = mix(s0, s1, aExit);
    vec2 viewSize = vec2(viewWidth, viewHeight);
    ivec2 maxPixel = ivec2(viewWidth, viewHeight) - 1;
    vec2 maxPxF = vec2(maxPixel);
    vec3 saPx = vec3(clamp(sa.xy * viewSize, vec2(0.0), maxPxF), sa.z);
    vec3 sbPx = vec3(clamp(sb.xy * viewSize, vec2(0.0), maxPxF), sb.z);
    vec3 segPx = sbPx - saPx;
    vec2 limitPx = limit * viewSize;
    float rayPixLen = length(segPx.xy);
    if (rayPixLen < 1e-5) return false;
    float pixelsPerStep = min(limitPx.x, limitPx.y) / WATER_SSR_SHORT_EDGE_STEPS;
#ifdef WATER_SSR_ADAPTIVE_STRIDE
    // 高入射角、中远距开阔海面与朝天高仰角射线平滑放宽步距（近岸与水平岸线倒影保持精细步长）
    float incidence = clamp(abs(dot(viewPos, faceNormalView)) / max(distWorld, 1e-5), 0.0, 1.0);
    float strideWeight = smoothstep(WATER_SSR_STRIDE_ANGLE_LOW, WATER_SSR_STRIDE_ANGLE_HIGH, incidence);
    float distStride = WATER_SSR_DIST_STRIDE_EXTRA
                     * smoothstep(WATER_SSR_DIST_STRIDE_START, WATER_SSR_DIST_STRIDE_END, distWorld);
    float elevStride = 0.0;
    if (isEyeInWater == 0) {
        float reflUp = dot(dir, gbufferModelView[1].xyz);
        float elevDistGate = mix(0.35, 1.0, smoothstep(8.0, 24.0, distWorld));
        elevStride = WATER_SSR_ELEV_STRIDE_EXTRA
                   * smoothstep(WATER_SSR_ELEV_STRIDE_LOW, WATER_SSR_ELEV_STRIDE_HIGH, reflUp)
                   * elevDistGate;
    }
    pixelsPerStep *= 1.0 + WATER_SSR_STRIDE_MAX_EXTRA * strideWeight + distStride + elevStride;
#endif
    float curStep = min(pixelsPerStep / rayPixLen, 1.0) * WATER_SSR_INITIAL_STEP_SCALE;
#ifdef WATER_SSR_SHORT_SEGMENT_SAMPLES
    // 保证经裁剪的短屏幕段至少有最低采样点数。
    curStep = min(curStep, 1.0 / WATER_SSR_SHORT_SEGMENT_MIN_STEPS);
#endif

    float projC = gbufferProjection[2].z;
    float projD = gbufferProjection[3].z;
    float invNegProjD = -1.0 / projD;
#ifdef VOXY
    VoxyDepthZParams vxParams;
    voxyPrepareDepthZParams(vxDepthTexOpaque, jitterUv, vxParams);
#elif defined(DISTANT_HORIZONS)
    float dhProjC = dhProjection[2].z;
    float invNegDhProjD = -1.0 / dhProjection[3].z;
#endif

    // 轻量时域蓝噪声起始偏移（IGN + 64 帧黄金比例相位）
    float dither = fract(interleavedGradientNoise(gl_FragCoord.xy) + float(frameCounter % 64) * GOLDEN_RATIO);
    float alpha = curStep * dither;
    float lastGood = 0.0;
    bool hasCandidate = false;
    bool isFirstStep = false;
    bool hasEndZ = false;
    float endZ = 1.0;
    float candLo = 0.0;
    float candHi = 1.0;
    float candHiDepth = 1.0;

    // 全模式统一 4-way 批量预取（3 批 × 4 = 12 步）：最大化 depthtex1 与 LOD 深度并发访存隐藏 L2 延迟。
    const float g1 = WATER_SSR_STEP_GROWTH;
    const float g2 = g1 * g1;
    const float g3 = g2 * g1;
    const float g4 = g2 * g2;
    for (int i = 0; i < WATER_SSR_MAX_STEPS && alpha <= 1.0; i += 4) {
        float step0 = curStep;
        float a0 = alpha;
        float a1 = a0 + step0;
        float a2 = a1 + step0 * g1;
        float a3 = a2 + step0 * g2;

        ivec2 px0 = ivec2(saPx.xy + segPx.xy * a0);
        ivec2 px1 = ivec2(saPx.xy + segPx.xy * min(a1, 1.0));
        ivec2 px2 = ivec2(saPx.xy + segPx.xy * min(a2, 1.0));
        ivec2 px3 = ivec2(saPx.xy + segPx.xy * min(a3, 1.0));

        float z0 = texelFetch(depthtex1, px0, 0).r;
        float z1 = texelFetch(depthtex1, px1, 0).r;
        float z2 = texelFetch(depthtex1, px2, 0).r;
        float z3 = texelFetch(depthtex1, px3, 0).r;
#ifdef VOXY
        ivec2 vpx0 = min(px0, vxParams.maxPixel);
        ivec2 vpx1 = min(px1, vxParams.maxPixel);
        ivec2 vpx2 = min(px2, vxParams.maxPixel);
        ivec2 vpx3 = min(px3, vxParams.maxPixel);
        float vx0 = z0 >= TAA_HAND_DEPTH ? texelFetch(vxDepthTexOpaque, vpx0, 0).r : 1.0;
        float vx1 = z1 >= TAA_HAND_DEPTH ? texelFetch(vxDepthTexOpaque, vpx1, 0).r : 1.0;
        float vx2 = z2 >= TAA_HAND_DEPTH ? texelFetch(vxDepthTexOpaque, vpx2, 0).r : 1.0;
        float vx3 = z3 >= TAA_HAND_DEPTH ? texelFetch(vxDepthTexOpaque, vpx3, 0).r : 1.0;
        z0 = waterSsrDepthFromVoxySamples(z0, vx0, vpx0, projC, invNegProjD, vxParams);
        z1 = waterSsrDepthFromVoxySamples(z1, vx1, vpx1, projC, invNegProjD, vxParams);
        z2 = waterSsrDepthFromVoxySamples(z2, vx2, vpx2, projC, invNegProjD, vxParams);
        z3 = waterSsrDepthFromVoxySamples(z3, vx3, vpx3, projC, invNegProjD, vxParams);
#elif defined(DISTANT_HORIZONS)
        float dh0 = z0 >= 1.0 ? texelFetch(DH_DEPTH_OPAQUE, px0, 0).r : 1.0;
        float dh1 = z1 >= 1.0 ? texelFetch(DH_DEPTH_OPAQUE, px1, 0).r : 1.0;
        float dh2 = z2 >= 1.0 ? texelFetch(DH_DEPTH_OPAQUE, px2, 0).r : 1.0;
        float dh3 = z3 >= 1.0 ? texelFetch(DH_DEPTH_OPAQUE, px3, 0).r : 1.0;
        z0 = waterSsrDepthFromDhSamples(z0, dh0, projC, invNegProjD, dhProjC, invNegDhProjD);
        z1 = waterSsrDepthFromDhSamples(z1, dh1, projC, invNegProjD, dhProjC, invNegDhProjD);
        z2 = waterSsrDepthFromDhSamples(z2, dh2, projC, invNegProjD, dhProjC, invNegDhProjD);
        z3 = waterSsrDepthFromDhSamples(z3, dh3, projC, invNegProjD, dhProjC, invNegDhProjD);
#endif

        if (waterSsrDepthHit(z0, saPx.z + segPx.z * a0)) {
            candLo = lastGood; candHi = a0; candHiDepth = z0;
            isFirstStep = (i == 0); hasCandidate = true; break;
        }
        // aK > 1.0 时 min(aK, 1.0) 已将 pxK 钉在终点 sbPx.xy，直接透出 zK 供远平面兜底复用，免循环外二次采深度
        if (a1 > 1.0) { lastGood = a0; alpha = a1; endZ = z1; hasEndZ = true; break; }
        if (waterSsrDepthHit(z1, saPx.z + segPx.z * a1)) {
            candLo = a0; candHi = a1; candHiDepth = z1;
            hasCandidate = true; break;
        }
        if (a2 > 1.0) { lastGood = a1; alpha = a2; endZ = z2; hasEndZ = true; break; }
        if (waterSsrDepthHit(z2, saPx.z + segPx.z * a2)) {
            candLo = a1; candHi = a2; candHiDepth = z2;
            hasCandidate = true; break;
        }
        if (a3 > 1.0) { lastGood = a2; alpha = a3; endZ = z3; hasEndZ = true; break; }
        if (waterSsrDepthHit(z3, saPx.z + segPx.z * a3)) {
            candLo = a2; candHi = a3; candHiDepth = z3;
            hasCandidate = true; break;
        }
        lastGood = a3;
        alpha = a3 + step0 * g3;
        curStep = step0 * g4;
    }

    // 远平面出口兜底：优先复用批内已采终点深度，仅在 a3 <= 1.0 自然跨出时补采一次，命中天空直接跳过精修。
    if (!hasCandidate && farPlaneExit && alpha > 1.0) {
        if (!hasEndZ) {
            endZ = waterSsrDepth(sbPx.xy, maxPixel, projC, invNegProjD
#ifdef VOXY
                                 , vxParams
#elif defined(DISTANT_HORIZONS)
                                 , dhProjC, invNegDhProjD
#endif
                                 );
        }
        if (waterSsrValidDepth(endZ) && sbPx.z >= endZ) {
            candLo = lastGood;
            candHi = 1.0;
            candHiDepth = endZ;
            hasCandidate = true;
        }
    }

    if (!hasCandidate) return false;

    // 统一单路径二分精修与深度/方向验证，并将重建后的 hitViewPos 直接透出给调用方复用。
    float sceneZHit;
    float alphaRefined = waterSsrRefine(saPx, segPx, candLo, candHi, candHiDepth,
                                        maxPixel, projC, invNegProjD,
#ifdef VOXY
                                        vxParams,
#elif defined(DISTANT_HORIZONS)
                                        dhProjC, invNegDhProjD,
#endif
                                        sceneZHit);
    vec3 spHit = saPx + segPx * alphaRefined;
    float candidateConfidence = waterSsrHitConfidence(spHit.z,
                                                      saPx.z + segPx.z * candLo,
                                                      saPx.z + segPx.z * candHi,
                                                      sceneZHit, projC, projD);
    if (candidateConfidence <= 0.0) return false;

    hitBufUv = clamp(spHit.xy, vec2(0.0), limitPx) / viewSize;
    // 屏幕四边柔和淡出（按有效渲染子区域归一化，兼容 TAAU / SR），先淡出早退免无效位置重建。
    vec2 hitRegionUv = hitBufUv / max(limit, vec2(1e-4));
    vec2 edgeDist = min(hitRegionUv, vec2(1.0) - hitRegionUv);
    float edgeFade = smoothstep(0.0, WATER_SSR_EDGE_FADE_X, edgeDist.x)
                   * smoothstep(0.0, WATER_SSR_EDGE_FADE_Y, edgeDist.y);
    candidateConfidence *= edgeFade;
    if (candidateConfidence <= 0.0) return false;

    // 直接复用精修终点的场景深度完成单次 3D 命中位置重建（免跨像素补采分支与额外 texelFetch）。
    hitDepth = sceneZHit;
    hitViewPos = waterSsrViewPosition(hitBufUv, hitDepth, jitterUv);
    if (!isFirstStep) {
        candidateConfidence *= waterSsrDirectionTrust(origin, dir, hitViewPos);
        if (candidateConfidence <= 0.0) return false;
    }

    hitConfidence = candidateConfidence;
    return true;
}

#endif

#endif
