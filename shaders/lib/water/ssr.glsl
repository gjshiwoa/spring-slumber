// 屏幕空间反射追踪：视锥裁剪、屏幕域均匀像素步进、二分精修与命中验证（仅片段阶段）。
// 依赖：constants.glsl、uniforms.glsl、utils/noise.glsl、utils/space.glsl；
// VOXY 另需 compat/voxy/scene.glsl。
#ifndef LIB_WATER_SSR_GLSL
#define LIB_WATER_SSR_GLSL

#ifdef STAGE_FRAGMENT

// 按 buffer 像素坐标读取不透明深度；VOXY 档返回沿屏幕线段线性的负倒数视深。
float waterSsrDepth(vec2 px) {
    ivec2 pixel = clamp(ivec2(px), ivec2(0), ivec2(viewWidth, viewHeight) - 1);
    float d = texelFetch(depthtex1, pixel, 0).r;
#ifdef VOXY
    // 排除手部遮挡，返回负倒数视深以保留远景精度。
    if (d < TAA_HAND_DEPTH) return 1.0;
    vec2 jitterUv = taaJitterUV();
    vec2 fullUv = applyInverseJitter((vec2(pixel) + 0.5) / vec2(viewWidth, viewHeight), jitterUv);
    vec3 viewPos = screenToViewCanonical(fullUv, d);
    if (!voxyOpaqueBackgroundPosition(vec2(pixel) + 0.5, jitterUv, d, viewPos)) return 1.0;
    return 1.0 / viewPos.z;
#else
    return d;
#endif
}

bool waterSsrValidDepth(float d) {
#ifdef VOXY
    return d < 0.0; // 负倒数视深有效，1.0 为天空或手部
#else
    return d < 1.0 && d >= TAA_HAND_DEPTH;
#endif
}

vec3 waterSsrViewPosition(vec2 bufferUv, float d, vec2 jitterUv) {
#ifdef VOXY
    // 直接按命中 buffer UV 选纹素，避免去抖再补抖的舍入跨越像素边界。
    vec2 bufferPx = bufferUv * vec2(viewWidth, viewHeight);
    ivec2 pixel = clamp(ivec2(bufferPx), ivec2(0), ivec2(viewWidth, viewHeight) - 1);
    float nativeDepth = texelFetch(depthtex1, pixel, 0).r;
    vec2 fullUv = applyInverseJitter((vec2(pixel) + 0.5) / vec2(viewWidth, viewHeight), jitterUv);
    vec3 viewPos = screenToViewCanonical(fullUv, nativeDepth);
    voxyOpaqueBackgroundPosition(vec2(pixel) + 0.5, jitterUv, nativeDepth, viewPos);
    return viewPos;
#else
    return screenToViewCanonical(applyInverseJitter(bufferUv, jitterUv), d);
#endif
}

// 深度带命中验证：检查精修交点穿透深度是否落在整步跨度容差内，拒收前景剪影伪命中。
float waterSsrHitConfidence(float rayDepthW, float bandLoZ, float bandHiZ, float sceneDepthW, float projC, float projD) {
#ifdef VOXY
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

// 方向一致性信任：检查起点到重建碰撞点的方向与步进方向夹角，过滤深度跳变伪命中。
float waterSsrDirectionTrust(vec3 origin, vec3 dir, vec2 hitPx, float sceneZ) {
#ifndef WATER_SSR_DIR_TRUST
    return 1.0;
#else
    vec3 hitView = waterSsrViewPosition(hitPx / vec2(viewWidth, viewHeight), sceneZ, taaJitterUV());
    vec3 toHit = hitView - origin;
    float dirDot = dot(toHit / max(length(toHit), 1e-4), dir);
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
float waterSsrRefine(vec3 sa, vec3 sb, float lo, float hi, float hiDepth, out float refinedDepth) {
    refinedDepth = hiDepth;
#ifdef VOXY
    // 远景最多 12 次迭代，区间小于 0.125 buffer 像素时早退。
    float intervalLengthSq = dot(sb.xy - sa.xy, sb.xy - sa.xy);
    for (int j = 0; j < 12; j++) {
        if (intervalLengthSq * (hi - lo) * (hi - lo) <= 0.015625) break;
#else
    for (int j = 0; j < 4; j++) {
#endif
        float mid = (lo + hi) * 0.5;
        vec3 spm = mix(sa, sb, mid);
        float zm = waterSsrDepth(spm.xy);
        if (waterSsrValidDepth(zm) && spm.z > zm) {
            hi = mid;
            refinedDepth = zm;
        } else {
            lo = mid;
        }
    }
    return hi;
}

// 沿反射方向对 depthtex1 做全屏屏幕空间步进，命中返回 buffer UV、置信度与深度。
bool waterSSR(vec3 viewPos, vec3 reflDirView, float distWorld, vec3 faceNormalW, out vec2 hitBufUv, out float hitConfidence, out float hitDepth) {
    hitBufUv = vec2(0.0);
    hitConfidence = 0.0;
    hitDepth = 1.0;
    vec3 dir = reflDirView;
    // 沿稳定几何面法线按距离推离起点，避免湖底与岸壁自相交。
    vec3 faceNormalView = mat3(gbufferModelView) * faceNormalW;
    vec3 origin = viewPos + faceNormalView * clamp(distWorld / 60.0, 0.01, 0.33);

    // 视锥半空间裁剪（VOXY 仅裁 xy 与近面，并用 Voxy 视距封顶）。
    vec4 cs = gbufferProjection * vec4(origin, 1.0);
    vec4 cd = gbufferProjection * vec4(dir, 0.0);
    float tEnter = 0.0;
#ifdef VOXY
    float tExit = max(float(vxRenderDistance) * 16.0, far) * 2.0;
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
#ifdef VOXY
    bool farPlaneExit = true;
#else
    bool farPlaneExit = waterSsrExitsFarPlane(cs, cd, tEnter, tExit);
#endif

    // 端点投影并折叠进带 jitter 的 buffer 域。
    vec4 clip0 = cs + cd * tEnter;
    vec4 clip1 = cs + cd * tExit;
    if (abs(clip0.w) < 1e-8 || abs(clip1.w) < 1e-8) return false;
    vec3 s0 = vec3(clip0.xy / clip0.w * 0.5 + 0.5, clip0.z / clip0.w * 0.5 + 0.5);
    vec3 s1 = vec3(clip1.xy / clip1.w * 0.5 + 0.5, clip1.z / clip1.w * 0.5 + 0.5);
#ifdef VOXY
    s0.z = -1.0 / clip0.w;
    s1.z = -1.0 / clip1.w;
#endif
    s0.xy = applyJitter(s0.xy);
    s1.xy = applyJitter(s1.xy);

    // 裁剪至有效渲染子区域（兼容 TAAU / SR_UPSCALE）。
#if defined(TAAU) || defined(SR_UPSCALE)
    vec2 limit = renderRegionScale();
#else
    vec2 limit = vec2(1.0);
#endif
    vec2 segDelta = s1.xy - s0.xy;
    float aEnter = 0.0;
    float aExit = 1.0;
    for (int i = 0; i < 2; i++) {
        if (!waterSsrClipHalfSpace(s0[i],             segDelta[i],         aEnter, aExit) ||
            !waterSsrClipHalfSpace(limit[i] - s0[i], -(segDelta[i]),      aEnter, aExit)) return false;
    }
    if (aExit <= aEnter) return false;

    // 换算到 buffer 像素域，按渲染短边确定均匀像素步距。
    vec3 sa = mix(s0, s1, aEnter);
    vec3 sb = mix(s0, s1, aExit);
    vec2 viewSize = vec2(viewWidth, viewHeight);
    vec3 saPx = vec3(sa.xy * viewSize, sa.z);
    vec3 sbPx = vec3(sb.xy * viewSize, sb.z);
    vec2 limitPx = limit * viewSize;
    float rayPixLen = length(sbPx.xy - saPx.xy);
    if (rayPixLen < 1e-5) return false;
    float pixelsPerStep = min(limitPx.x, limitPx.y) / WATER_SSR_SHORT_EDGE_STEPS;
#ifdef WATER_SSR_ADAPTIVE_STRIDE
    // 高入射角适当放宽步距。
    float incidence = clamp(abs(dot(viewPos, faceNormalView)) / max(distWorld, 1e-5), 0.0, 1.0);
    float strideWeight = smoothstep(WATER_SSR_STRIDE_ANGLE_LOW, WATER_SSR_STRIDE_ANGLE_HIGH, incidence);
    pixelsPerStep *= 1.0 + WATER_SSR_STRIDE_MAX_EXTRA * strideWeight;
#endif
#ifdef WATER_SSR_SHORT_SEGMENT_SAMPLES
    // 保证经裁剪的短屏幕段至少有最低采样点数。
    pixelsPerStep = min(pixelsPerStep, rayPixLen / WATER_SSR_SHORT_SEGMENT_MIN_STEPS);
#endif
    int stepCount = max(int(ceil(rayPixLen / pixelsPerStep)), 1);
    float stepAlpha = min(pixelsPerStep / rayPixLen, 1.0);

    float projC = gbufferProjection[2].z;
    float projD = gbufferProjection[3].z;

    float alpha = stepAlpha * temporalBayer64(gl_FragCoord.xy); // 64 相位时空抖动起始偏移
    float lastGood = 0.0;
    bool aborted = false;
    bool hit = false;
    float hitAlpha = 0.0;
    ivec2 hitDepthPixel = ivec2(0);
    ivec2 maxPixel = ivec2(viewWidth, viewHeight) - 1;

    for (int i = 0; i < stepCount && alpha <= 1.0; i++) {
        vec3 sp = mix(saPx, sbPx, alpha);
        if (any(lessThan(sp.xy, vec2(0.0))) || any(greaterThan(sp.xy, limitPx))) { aborted = true; break; }

        float sceneZ = waterSsrDepth(sp.xy);
        if (waterSsrValidDepth(sceneZ) && sp.z > sceneZ) {
            // 先二分精修再验证交点深度与方向；首步豁免方向检查以防近距折角误杀。
            float sceneZHit;
            float alphaRefined = waterSsrRefine(saPx, sbPx, lastGood, alpha, sceneZ, sceneZHit);
            vec3 spHit = mix(saPx, sbPx, alphaRefined);
            float candidateConfidence = waterSsrHitConfidence(spHit.z,
                                                              mix(saPx.z, sbPx.z, lastGood),
                                                              mix(saPx.z, sbPx.z, alpha),
                                                              sceneZHit, projC, projD);
            if (candidateConfidence > 0.0)
                candidateConfidence *= (i == 0 ? 1.0 : waterSsrDirectionTrust(origin, dir, spHit.xy, sceneZHit));
            if (candidateConfidence > 0.0) {
                hitConfidence = candidateConfidence;
                hitAlpha = alphaRefined;
                hitDepth = sceneZHit;
                hitDepthPixel = clamp(ivec2(spHit.xy), ivec2(0), maxPixel);
                hit = true;
            }
            aborted = true; // 命中或验证失败均终结步进，避免穿透剪影
            break;
        }
        lastGood = alpha;
        alpha += stepAlpha;
    }

    // 远平面出口兜底：未中断且从远平面离开时对末段做精修与验证。
    if (!hit && !aborted && farPlaneExit) {
        float sceneZ;
#ifdef VOXY
        float alphaRefined = waterSsrRefine(saPx, sbPx, lastGood, 1.0, 1.0, sceneZ);
#else
        float alphaRefined = waterSsrRefine(saPx, sbPx, lastGood, 1.0, -1.0, sceneZ);
#endif
        vec3 spExit = mix(saPx, sbPx, alphaRefined);
        // 若精修全程未更新 hi，补采远端深度。
#ifdef VOXY
        if (sceneZ == 1.0) sceneZ = waterSsrDepth(spExit.xy);
#else
        if (sceneZ < 0.0) sceneZ = waterSsrDepth(spExit.xy);
#endif
        float candidateConfidence = 0.0;
        if (waterSsrValidDepth(sceneZ) && spExit.z >= sceneZ) {
            candidateConfidence = waterSsrHitConfidence(spExit.z,
                                                        mix(saPx.z, sbPx.z, lastGood),
                                                        sbPx.z, sceneZ, projC, projD);
            if (candidateConfidence > 0.0)
                candidateConfidence *= waterSsrDirectionTrust(origin, dir, spExit.xy, sceneZ);
        }
        if (waterSsrValidDepth(sceneZ) && spExit.z >= sceneZ && candidateConfidence > 0.0) {
            hitConfidence = candidateConfidence;
            hitAlpha = alphaRefined;
            hitDepth = sceneZ;
            hitDepthPixel = clamp(ivec2(spExit.xy), ivec2(0), maxPixel);
            hit = true;
        }
    }

    if (!hit) return false;
    hitBufUv = clamp(mix(saPx, sbPx, hitAlpha).xy, vec2(0.0), limitPx) / viewSize;
    // 防止 UV 缩放舍入跨像素边界，仅在跨纹素时补采深度。
    ivec2 returnedPixel = clamp(ivec2(hitBufUv * viewSize), ivec2(0), maxPixel);
    if (any(notEqual(returnedPixel, hitDepthPixel))) hitDepth = waterSsrDepth(hitBufUv * viewSize);
    return true;
}

#endif

#endif
