// RSM 全局光照 + GTAO 环境光遮蔽（半渲染分辨率 1/4 交错采样，GLSL 330 无扩展兼容）
// - RSM：在未扭曲 shadow 视图空间（单位：米）按 r/(r^2+b) 精确逆变换 CDF 重要性撒点并 2-way 批量预取，彻底与相机距离/阴影距离解耦；
// - GTAO：基于投影焦距校正像素半径的解析地平线积分，按每切片理论无遮挡立体角归一化消除低切片掠视角偏暗，
//   全维度（主世界/下界/末地）与全 LOD（Voxy/DH）兼容。
// 依赖：constants.glsl、uniforms.glsl、utils/color.glsl、utils/packing.glsl、utils/space.glsl、utils/noise.glsl、
//       pipeline/gbuffer_data.glsl；启用远景 LOD 时另需 compat/lod/scene.glsl（调用方须先定义 DH_STAGE_DEFERRED）。
#ifndef LIB_LIGHTING_RSM_GTAO_GLSL
#define LIB_LIGHTING_RSM_GTAO_GLSL

#if defined(STAGE_FRAGMENT) && defined(GI_AO_ACTIVE)

// 无方向性 2D 整数哈希（每像素独立初相，搭配时域低差异步进，彻底消除周期相位引发的斜向扫动条纹）
vec2 giPixelHash2(ivec2 px) {
    uvec2 q = uvec2(px) * uvec2(1597334677u, 3812015801u);
    q = (q ^ (q.yx >> 16u)) * uvec2(2246822519u, 3266489917u);
    q = q ^ (q >> 15u);
    return vec2(q & 0x00FFFFFFu) * (1.0 / 16777216.0);
}

// 2x2 对角交错相位偏移：(0,0) -> (1,1) -> (1,0) -> (0,1)，每帧追踪全渲染区 1/4 像素
ivec2 giPhaseOffset() {
    int p = frameCounter & 3;
    return ivec2((p == 1 || p == 2) ? 1 : 0, (p == 1 || p == 3) ? 1 : 0);
}

// 渲染子区域有效像素尺寸（钳至缓冲上限）
ivec2 giRenderRegionSizePx() {
    return clamp(ivec2(ceil(renderRegionSize())), ivec2(1), ivec2(viewWidth, viewHeight));
}

// 深度反投影预计算参数：将像素坐标 -> viewXY/(-viewZ) 折叠为单次 2D FMA，省去 GTAO 内循环重复除法与抖动求逆
struct GiDepthParams {
    vec2 xyScale;
    vec2 xyBias;
#ifdef DISTANT_HORIZONS
    vec2 uvScale;
    vec2 uvBias;
#endif
    float projC;
    float projD;
#ifdef VOXY
    VoxyDepthZParams vxParams;
#endif
};

void giPrepareDepthParams(vec2 jitterUv, vec2 invViewSize, vec2 projInvXY, out GiDepthParams p) {
    vec2 invRegionScale = 1.0 / renderRegionScale();
    vec2 uvScale = invViewSize * invRegionScale;
    vec2 uvBias  = (0.5 * invViewSize - jitterUv) * invRegionScale;
    p.xyScale = (2.0 * uvScale) * projInvXY;
    p.xyBias  = (2.0 * uvBias - 1.0) * projInvXY;
#ifdef DISTANT_HORIZONS
    p.uvScale = uvScale;
    p.uvBias  = uvBias;
#endif
    p.projC = gbufferProjection[2].z;
    p.projD = gbufferProjection[3].z;
#ifdef VOXY
    voxyPrepareDepthZParams(vxDepthTexOpaque, jitterUv, p.vxParams);
#endif
}

// 读取不透明几何观察空间位置（统一兼容原版、Voxy、Distant Horizons，排除天空与手部）
bool giReadOpaqueViewPos(ivec2 pixel, GiDepthParams p, out vec3 viewPos, out bool isLod) {
    viewPos = vec3(0.0);
    isLod = false;
    float d = texelFetch(depthtex1, pixel, 0).r;
    if (d < TAA_HAND_DEPTH) return false;

#ifdef VOXY
    ivec2 vxPx = min(pixel, p.vxParams.maxPixel);
    float vxD = texelFetch(vxDepthTexOpaque, vxPx, 0).r;
    float lodZ;
    bool hasLod = voxyDepthSampleToViewZ(vxD, vxPx, p.vxParams, lodZ);
    bool hasNative = d < 1.0;
    if (!hasNative && !hasLod) return false;
    float nativeZ = hasNative ? (-p.projD / (d * 2.0 - 1.0 + p.projC)) : -1e30;
    if (hasLod && (!hasNative || lodZ > nativeZ)) {
        isLod = true;
        return voxyDepthSampleViewPosition(vxD, vxPx, p.vxParams.ndcScale, p.vxParams.ndcOffset, viewPos);
    }
    viewPos = vec3((vec2(pixel) * p.xyScale + p.xyBias) * (-nativeZ), nativeZ);
    return true;
#elif defined(DISTANT_HORIZONS)
    if (d < 1.0) {
        float nativeZ = -p.projD / (d * 2.0 - 1.0 + p.projC);
        viewPos = vec3((vec2(pixel) * p.xyScale + p.xyBias) * (-nativeZ), nativeZ);
        return true;
    }
    float dhD = texelFetch(DH_DEPTH_OPAQUE, pixel, 0).r;
    if (dhD <= 0.0 || dhD >= 1.0) return false;
    vec2 fullUv = vec2(pixel) * p.uvScale + p.uvBias;
    viewPos = dhViewPositionFromDepth(fullUv, dhD);
    isLod = viewPos.z < 0.0;
    return isLod;
#else
    if (d >= 1.0) return false;
    float nativeZ = -p.projD / (d * 2.0 - 1.0 + p.projC);
    viewPos = vec3((vec2(pixel) * p.xyScale + p.xyBias) * (-nativeZ), nativeZ);
    return true;
#endif
}

#ifdef RSM_ACTIVE

// 有效阴影覆盖半径（与 lighting/shadow.glsl 同源，避免低原版视距 + LOD 采到阴影贴图外沿）
float rsmEffectiveShadowDistance() {
#ifdef LOD_ACTIVE
    return min(shadowDistance, max(far, 16.0));
#else
    return shadowDistance;
#endif
}

// 编译期折叠跨半径亮度归一化（带径向窗 (1-(r/R)^2) 的水平+垂直墙参考视角因子闭式积分）与逆 CDF 常数，免逐像素 log/atan
const float RSM_INV_RADIUS_SQ = 1.0 / (RSM_RADIUS * RSM_RADIUS);
const float RSM_LOG_TERM      = log(1.0 + (RSM_RADIUS * RSM_RADIUS) / RSM_DIST_BIAS_SQ);
const float RSM_LOG2_TERM     = RSM_LOG_TERM * 1.44269504089;
const float RSM_REF_A_BASE    = RSM_REF_RADIUS / RSM_REF_HEIGHT;
const float RSM_REF_A_BASE2   = RSM_REF_A_BASE * RSM_REF_A_BASE;
const float RSM_REF_INT_BASE  = max(0.5 * (
    (1.0 - log(1.0 + RSM_REF_A_BASE2) / RSM_REF_A_BASE2)
  + (2.0 / PI) * ((1.0 + 3.0 / RSM_REF_A_BASE2) * atan(RSM_REF_A_BASE) - 3.0 / RSM_REF_A_BASE)
), 1e-4);
const float RSM_REF_A_CUR     = RSM_RADIUS / RSM_REF_HEIGHT;
const float RSM_REF_A_CUR2    = RSM_REF_A_CUR * RSM_REF_A_CUR;
const float RSM_REF_INT_CUR   = max(0.5 * (
    (1.0 - log(1.0 + RSM_REF_A_CUR2) / RSM_REF_A_CUR2)
  + (2.0 / PI) * ((1.0 + 3.0 / RSM_REF_A_CUR2) * atan(RSM_REF_A_CUR) - 3.0 / RSM_REF_A_CUR)
), 1e-4);
const float RSM_BOUNCE_GAIN_NORM = RSM_BOUNCE_GAIN * (RSM_REF_INT_BASE / RSM_REF_INT_CUR);

// RSM 第 1 阶段几何剪枝（仅依赖 shadowtex1）：先算接收面 cosP 并剔除背向 VPL，避免无效读取 shadowcolor1 与 Flux
bool rsmEvalReceiverTerm(bool valid, float qDepth, vec2 offsetMeters,
                         float depthZScale, float depthZBias, vec3 pShadowNormal, vec3 pNormalOff,
                         inout float wBase, out vec3 pqDir) {
    pqDir = vec3(0.0);
    if (!valid || qDepth >= 1.0) return false;
    float dzMeters = qDepth * depthZScale + depthZBias;
    vec3 pqMeters = vec3(offsetMeters.x, offsetMeters.y, dzMeters) - pNormalOff;
    float distSq = dot(pqMeters, pqMeters);
    if (distSq < 1e-4) return false;
    pqDir = pqMeters * inversesqrt(distSq);
    float cosP = dot(pqDir, pShadowNormal);
    if (cosP <= 1e-4) return false;
    wBase = (wBase * cosP) / (distSq + RSM_DIST_BIAS_SQ);
    return true;
}

// RSM 第 2 阶段发射面筛选（消费并发预取的 shadowcolor1）：解包迎光法线并剔除背向/无效 VPL
bool rsmEvalEmitterTerm(bool valid, vec2 normEnc, vec3 pqDir, inout float wBase) {
    if (!valid) return false;
    vec2 qNormXY = normEnc * 2.0 - 1.0;
    float nxyLenSq = dot(qNormXY, qNormXY);
    if (nxyLenSq > 1.15) return false; // 水面 / 半透明 / 零天光无效 VPL 标记
    vec3 qShadowNormal = vec3(qNormXY, sqrt(max(1.0 - nxyLenSq, 0.0)));
    float cosQ = dot(-pqDir, qShadowNormal);
    if (cosQ <= 1e-4) return false;
    wBase *= cosQ;
    return true;
}

// RSM 1-bounce 漫反射反弹系数（无量纲：不含主光源绝对亮度，合成端乘 vDirectIrradiance * vDirectTransmittance）
// 按核函数 r/(r^2 + b) 精确逆变换 CDF 撒点，2-way 批处理保高 Occupancy，2x2 阴影纹素量化 + colortex1 128² 线性 Flux 并行预取压低 L2 带宽。
vec3 sampleRsmBounce(vec3 relWorldPos, vec3 normalWorld, float distWorld, float skyLm,
                     float noiseA, float noiseB) {
    if (skyLm <= 1e-3) return vec3(0.0);
    float effShadowDist = rsmEffectiveShadowDistance();
    if (distWorld >= effShadowDist) return vec3(0.0);
    // 连续天光幂次调制：露天全额保留，窗边柔和漫入，室内深处自然衰减防室外草地穿墙漏光
    float skyGate = pow(skyLm, RSM_SKY_POWER);
    if (skyGate <= 1e-4) return vec3(0.0);
    float distFade = 1.0 - smoothstep(effShadowDist * RSM_FADE_START_FRAC, effShadowDist, distWorld);

    // 转换至 shadow 视图空间（刚体正交系，单位：米）与未扭曲 shadow NDC
    vec3 pShadowView = (shadowModelView * vec4(relWorldPos, 1.0)).xyz;
    vec3 pShadowNormal = mat3(shadowModelView) * normalWorld;
    vec3 pNormalOff = pShadowNormal * RSM_NORMAL_OFFSET;
    vec3 pShadowNdc = (shadowProjection * vec4(pShadowView, 1.0)).xyz;

    // 正交投影 XY 缩放与 Z 线性换算系数（预折叠免循环内多次乘除）
    vec2 ndcPerMeterXY = vec2(shadowProjection[0][0], shadowProjection[1][1]);
    float invProjZ = 1.0 / shadowProjection[2][2];
    float depthZScale = (2.0 / SHADOW_DEPTH_SCALE) * invProjZ;
    float depthZBias  = -(1.0 / SHADOW_DEPTH_SCALE + pShadowNdc.z) * invProjZ;

    // 按距离与雨势整批（2-way）缩减采样数：~45m 起逐步降档，权重按 1/nSamples 严格守恒无亮度跳变
    float distFrac = clamp(distWorld / max(effShadowDist, 1.0), 0.0, 1.0);
    float lodReduce = max(smoothstep(0.20, 0.55, distFrac), rainStrength * 0.85);
    int maxBatches = max(RSM_SAMPLES / 2, 1);
    int minBatches = max(min(maxBatches, 2), 1);
    int nBatches = int(floor(mix(float(maxBatches), float(minBatches), lodReduce) + 0.5));
    int nSamples = nBatches * 2;

    float firstAngle = noiseA * TAU;
    vec2 curDir = vec2(cos(firstAngle), sin(firstAngle));
    const float COS_GOLD = -0.737368878;
    const float SIN_GOLD =  0.675490294;

    float invN = 1.0 / float(nSamples);
    // 精确逆变换 CDF：p(r) = 2r / (C * (r^2 + b))，r^2 + b = b * exp(C * u)，循环内仅标量连乘免 exp/pow；
    // 蒙特卡洛权重 (C / N) * (r^2 + b) 与分母 1/(d^2 + b) 抵消，近景密度翻倍且消除远环带 L2 抖动
    float expStep = exp2(RSM_LOG2_TERM * invN);
    float expVal  = exp2(RSM_LOG2_TERM * (noiseB * invN));
    float areaScale = RSM_LOG_TERM * invN;
    float shadowResF = float(shadowMapResolution);
    // 2x2 阴影纹素网格对齐 + 4 周期对角子格轮换：单帧仅触及 1/4 阴影纹素提升 L2 命中，周期短于时域窗免生低频闪动
    int sp = (frameCounter >> 2) & 3;
    ivec2 snapSub = ivec2((sp == 1 || sp == 2) ? 1 : 0, (sp == 1 || sp == 3) ? 1 : 0);
    ivec2 maxSnapTexel = ivec2(shadowMapResolution - 2);
    float fluxScale = float(RSM_FLUX_TILE_RES) / shadowResF;
    ivec2 maxFluxTexel = min(ivec2(RSM_FLUX_TILE_RES), ivec2(viewWidth, viewHeight)) - 1;

    vec3 bounceSum = vec3(0.0);
    for (int b = 0; b < maxBatches; b++) {
        if (b >= nBatches) break;

        // 预计算本批 2 个 VPL 采样位置与逆 PDF 基础权重（2-way 控制活寄存器保高 SM Occupancy）
        float r2PlusB0 = RSM_DIST_BIAS_SQ * expVal;
        float r2_0 = max(r2PlusB0 - RSM_DIST_BIAS_SQ, 0.0);
        vec2 off0 = curDir * sqrt(r2_0);
        float w0 = r2PlusB0 * clamp(1.0 - r2_0 * RSM_INV_RADIUS_SQ, 0.0, 1.0);
        curDir = vec2(curDir.x * COS_GOLD + curDir.y * SIN_GOLD, -curDir.x * SIN_GOLD + curDir.y * COS_GOLD);
        expVal *= expStep;

        float r2PlusB1 = RSM_DIST_BIAS_SQ * expVal;
        float r2_1 = max(r2PlusB1 - RSM_DIST_BIAS_SQ, 0.0);
        vec2 off1 = curDir * sqrt(r2_1);
        float w1 = r2PlusB1 * clamp(1.0 - r2_1 * RSM_INV_RADIUS_SQ, 0.0, 1.0);
        curDir = vec2(curDir.x * COS_GOLD + curDir.y * SIN_GOLD, -curDir.x * SIN_GOLD + curDir.y * COS_GOLD);
        expVal *= expStep;

        vec2 qNdc0 = pShadowNdc.xy + off0 * ndcPerMeterXY;
        vec2 qNdc1 = pShadowNdc.xy + off1 * ndcPerMeterXY;

        bool ok0 = all(lessThanEqual(abs(qNdc0), vec2(1.0)));
        bool ok1 = all(lessThanEqual(abs(qNdc1), vec2(1.0)));
        if (!(ok0 || ok1)) continue;

        ivec2 tx0 = (clamp(ivec2((shadowDistort(qNdc0) * 0.5 + 0.5) * shadowResF), ivec2(0), maxSnapTexel) & ~1) | snapSub;
        ivec2 tx1 = (clamp(ivec2((shadowDistort(qNdc1) * 0.5 + 0.5) * shadowResF), ivec2(0), maxSnapTexel) & ~1) | snapSub;

        // 阶段 1：2-way 并发发射 shadowtex1，先按 cosP 剪枝背向接收面的 VPL
        float d0 = ok0 ? texelFetch(shadowtex1, tx0, 0).r : 1.0;
        float d1 = ok1 ? texelFetch(shadowtex1, tx1, 0).r : 1.0;

        vec3 pqDir0, pqDir1;
        ok0 = rsmEvalReceiverTerm(ok0, d0, off0, depthZScale, depthZBias, pShadowNormal, pNormalOff, w0, pqDir0);
        ok1 = rsmEvalReceiverTerm(ok1, d1, off1, depthZScale, depthZBias, pShadowNormal, pNormalOff, w1, pqDir1);
        if (!(ok0 || ok1)) continue;

        // 阶段 2：2-way 并发发射 shadowcolor1 与 colortex1（64 KB L1/L2 常驻），将 Flux 延迟完全隐藏在 shadowcolor1 之后
        vec2 n0 = ok0 ? texelFetch(shadowcolor1, tx0, 0).rg : vec2(0.0);
        vec2 n1 = ok1 ? texelFetch(shadowcolor1, tx1, 0).rg : vec2(0.0);
        ivec2 fx0 = clamp(ivec2(vec2(tx0) * fluxScale), ivec2(0), maxFluxTexel);
        ivec2 fx1 = clamp(ivec2(vec2(tx1) * fluxScale), ivec2(0), maxFluxTexel);
        vec3 flux0 = ok0 ? texelFetch(colortex1, fx0, 0).rgb : vec3(0.0);
        vec3 flux1 = ok1 ? texelFetch(colortex1, fx1, 0).rgb : vec3(0.0);

        if (rsmEvalEmitterTerm(ok0, n0, pqDir0, w0)) {
            bounceSum += flux0 * w0;
        }
        if (rsmEvalEmitterTerm(ok1, n1, pqDir1, w1)) {
            bounceSum += flux1 * w1;
        }
    }

    vec3 bounce = bounceSum * (RSM_BOUNCE_GAIN_NORM * areaScale * skyGate * distFade);
    float bounceLuma = rgbToLuma(bounce);
    if (bounceLuma > RSM_BOUNCE_CAP) {
        bounce *= RSM_BOUNCE_CAP / bounceLuma;
    }
    return bounce;
}

#endif // RSM_ACTIVE

#ifdef GTAO

// 3 阶多项式快速 acos（误差 < 6.8e-5 rad，降低 GTAO 切片 XU 特殊函数管线开销）
float gtaoFastAcos(float x) {
    float c = clamp(x, -1.0, 1.0);
    float ax = abs(c);
    float res = sqrt(max(1.0 - ax, 0.0))
              * (1.5707288 + ax * (-0.2121144 + ax * (0.0742610 - 0.0187293 * ax)));
    return c >= 0.0 ? res : (PI - res);
}

// 由已并发预取的深度样本重建观察空间位置（供 GTAO 单侧 3-way 批量预取复用）
#ifdef VOXY
bool giReconstructOpaqueViewPos(ivec2 pixel, float d, float vxD, ivec2 vxPx, GiDepthParams p, out vec3 viewPos) {
    viewPos = vec3(0.0);
    if (d < TAA_HAND_DEPTH) return false;
    float lodZ;
    bool hasLod = voxyDepthSampleToViewZ(vxD, vxPx, p.vxParams, lodZ);
    bool hasNative = d < 1.0;
    if (!hasNative && !hasLod) return false;
    float nativeZ = hasNative ? (-p.projD / (d * 2.0 - 1.0 + p.projC)) : -1e30;
    if (hasLod && (!hasNative || lodZ > nativeZ)) {
        return voxyDepthSampleViewPosition(vxD, vxPx, p.vxParams.ndcScale, p.vxParams.ndcOffset, viewPos);
    }
    viewPos = vec3((vec2(pixel) * p.xyScale + p.xyBias) * (-nativeZ), nativeZ);
    return true;
}
#elif defined(DISTANT_HORIZONS)
bool giReconstructOpaqueViewPos(ivec2 pixel, float d, float dhD, GiDepthParams p, out vec3 viewPos) {
    viewPos = vec3(0.0);
    if (d < TAA_HAND_DEPTH) return false;
    if (d < 1.0) {
        float nativeZ = -p.projD / (d * 2.0 - 1.0 + p.projC);
        viewPos = vec3((vec2(pixel) * p.xyScale + p.xyBias) * (-nativeZ), nativeZ);
        return true;
    }
    if (dhD <= 0.0 || dhD >= 1.0) return false;
    vec2 fullUv = vec2(pixel) * p.uvScale + p.uvBias;
    viewPos = dhViewPositionFromDepth(fullUv, dhD);
    return viewPos.z < 0.0;
}
#else
bool giReconstructOpaqueViewPos(ivec2 pixel, float d, GiDepthParams p, out vec3 viewPos) {
    viewPos = vec3(0.0);
    if (d < TAA_HAND_DEPTH || d >= 1.0) return false;
    float nativeZ = -p.projD / (d * 2.0 - 1.0 + p.projC);
    viewPos = vec3((vec2(pixel) * p.xyScale + p.xyBias) * (-nativeZ), nativeZ);
    return true;
}
#endif

// 单 tap 地平线余弦更新：平方距离衰减（向切平面基线 horizonCosBase 收敛，保留完整搜索半径）+ 前景薄物体厚度启发式
void gtaoUpdateHorizon(vec3 tapPos, vec3 originPos, vec3 viewDir,
                       float radiusSq, float invFalloffSpan, float horizonCosBase,
                       inout float maxHorizonCos) {
    vec3 horizonVec = tapPos - originPos;
    float horizonLenSq = dot(horizonVec, horizonVec);
    if (horizonLenSq < 1e-5 || horizonLenSq >= radiusSq) return;

    float dzTowardsCam = dot(horizonVec, viewDir);
    float horizonCos = dzTowardsCam * inversesqrt(horizonLenSq);
    // 衰减后结果不可能超过原 horizonCos，不高于当前最大地平线时直接早退免去 falloff 与双 smoothstep
    if (horizonCos <= maxHorizonCos) return;
    float falloff = clamp((radiusSq - horizonLenSq) * invFalloffSpan, 0.0, 1.0);
    falloff *= falloff;
    // 前景遮挡体若显著凸向相机且远离表面，温和压低权重防轮廓黑边
    float thickAtten = 1.0 - 0.65 * smoothstep(0.60, 0.95, horizonCos)
                                  * smoothstep(0.35 * GTAO_RADIUS, 0.85 * GTAO_RADIUS, dzTowardsCam);
    falloff *= thickAtten;
    horizonCos = mix(horizonCosBase, horizonCos, falloff);
    maxHorizonCos = max(maxHorizonCos, horizonCos);
}

#if GTAO_STEPS != 3
#error computeGtao uses fixed 3-way unrolled fetches; update unrolled taps when changing GTAO_STEPS.
#endif

// 屏幕空间地平线积分环境光遮蔽（GTAO，Jimenez et al. 2016 解析积分 + 单侧 3-way 无分支预取 + 理论上限归一化）
float computeGtao(ivec2 fullPx, vec3 viewPos, float viewDist, vec3 viewDir, vec3 normalView,
                  ivec2 regionSize, ivec2 regionMaxPx, GiDepthParams depthParams, bool isLod,
                  float noiseA, float noiseB) {
    if (viewDist >= GTAO_FADE_END) return 1.0;
    float farFade = 1.0 - smoothstep(GTAO_FADE_START, GTAO_FADE_END, viewDist);

    // 按垂直投影焦距与渲染子区域高度换算屏幕像素搜索半径，FOV 与宽高比严格不变
    float radiusPx = GTAO_RADIUS * (0.5 * gbufferProjection[1].y * float(regionSize.y))
                   / max(-viewPos.z, 0.1);
    radiusPx = clamp(radiusPx, GTAO_MIN_RADIUS_PX, GTAO_MAX_RADIUS_PX);

    // 中远距或小屏幕半径自动缩减至单切片（每切片自归一化零亮度跳变，显著节省 depthtex1 带宽）
    int activeSlices = GTAO_SLICES;
    if (activeSlices > 1 && (radiusPx <= 10.0 || viewDist > 40.0)) {
        activeSlices = 1;
    }

    // 轻微沿法线抬起起点，消除浅角度平面浮点自遮挡灰斑
    vec3 originPos = viewPos + normalView * (0.015 + 0.002 * viewDist);
    float radiusSpan = radiusPx - 1.0;
    float radiusSq = GTAO_RADIUS * GTAO_RADIUS;
    float invFalloffSpan = 1.0 / max(radiusSq * 0.75, 1e-4);
    float sliceAngleStep = PI / float(activeSlices);
    float invSteps = 1.0 / float(GTAO_STEPS);
#ifdef VOXY
    // 远低于原版视距的近景像素跳过 Voxy LOD 深度二次采样，省去半数深度读取
    bool checkVoxy = isLod || viewDist > far * 0.65;
#endif

    float visibilitySum = 0.0;
    float weightSum = 0.0;

    for (int s = 0; s < GTAO_SLICES; s++) {
        if (s >= activeSlices) break;
        float phi = (float(s) + noiseA) * sliceAngleStep;
        vec2 omega = vec2(cos(phi), sin(phi));

        vec3 sliceDir = vec3(omega.x, omega.y, 0.0);
        vec3 tangent = sliceDir - dot(sliceDir, viewDir) * viewDir;
        float tLenSq = dot(tangent, tangent);
        if (tLenSq < 1e-8) continue;
        tangent *= inversesqrt(tLenSq);
        vec3 orthoAxis = cross(viewDir, tangent);

        vec3 projNormal = normalView - dot(normalView, orthoAxis) * orthoAxis;
        float projNormalLen = length(projNormal);
        if (projNormalLen < 1e-4) continue;
        float cosN = clamp(dot(projNormal, viewDir) / projNormalLen, -1.0, 1.0);
        float nAngle = sign(dot(projNormal, tangent)) * gtaoFastAcos(cosN);
        float sinN = sin(nAngle);

        float sliceVis = 0.0;
        for (int dirIdx = 0; dirIdx < 2; dirIdx++) {
            float side = dirIdx == 0 ? 1.0 : -1.0;
            float stepJit = fract(noiseB + float(s) * 0.61803399 + float(dirIdx) * 0.38196601);
            float u0 = stepJit * invSteps;
            float u1 = u0 + invSteps;
            float u2 = u1 + invSteps;

            vec2 dirOmega = omega * side;
            ivec2 px0 = fullPx + ivec2(round(dirOmega * (1.0 + radiusSpan * (u0 * u0))));
            ivec2 px1 = fullPx + ivec2(round(dirOmega * (1.0 + radiusSpan * (u1 * u1))));
            ivec2 px2 = fullPx + ivec2(round(dirOmega * (1.0 + radiusSpan * (u2 * u2))));

            bool ok0 = all(greaterThanEqual(px0, ivec2(0))) && all(lessThanEqual(px0, regionMaxPx)) && px0 != fullPx;
            bool ok1 = all(greaterThanEqual(px1, ivec2(0))) && all(lessThanEqual(px1, regionMaxPx)) && px1 != fullPx && px1 != px0;
            bool ok2 = all(greaterThanEqual(px2, ivec2(0))) && all(lessThanEqual(px2, regionMaxPx)) && px2 != fullPx && px2 != px1;

            px0 = clamp(px0, ivec2(0), regionMaxPx);
            px1 = clamp(px1, ivec2(0), regionMaxPx);
            px2 = clamp(px2, ivec2(0), regionMaxPx);

            // 单侧 3-way 无分支并发发射 depthtex1：消除 6-way 条件分支导致的 TEXTHR 节流并大幅压低活寄存器
            float d0 = texelFetch(depthtex1, px0, 0).r;
            float d1 = texelFetch(depthtex1, px1, 0).r;
            float d2 = texelFetch(depthtex1, px2, 0).r;

            // 切平面无遮挡地平线余弦：cos(nAngle + side * PI/2) = -side * sinN（零三角函数开销）
            float horizonCosBase = -side * sinN;
            float maxHorizonCos = horizonCosBase;
            vec3 tapPos;

#ifdef VOXY
            ivec2 vpx0 = min(px0, depthParams.vxParams.maxPixel);
            ivec2 vpx1 = min(px1, depthParams.vxParams.maxPixel);
            ivec2 vpx2 = min(px2, depthParams.vxParams.maxPixel);
            float vx0 = (checkVoxy && ok0 && d0 >= TAA_HAND_DEPTH) ? texelFetch(vxDepthTexOpaque, vpx0, 0).r : 1.0;
            float vx1 = (checkVoxy && ok1 && d1 >= TAA_HAND_DEPTH) ? texelFetch(vxDepthTexOpaque, vpx1, 0).r : 1.0;
            float vx2 = (checkVoxy && ok2 && d2 >= TAA_HAND_DEPTH) ? texelFetch(vxDepthTexOpaque, vpx2, 0).r : 1.0;

            if (ok0 && giReconstructOpaqueViewPos(px0, d0, vx0, vpx0, depthParams, tapPos))
                gtaoUpdateHorizon(tapPos, originPos, viewDir, radiusSq, invFalloffSpan, horizonCosBase, maxHorizonCos);
            if (ok1 && giReconstructOpaqueViewPos(px1, d1, vx1, vpx1, depthParams, tapPos))
                gtaoUpdateHorizon(tapPos, originPos, viewDir, radiusSq, invFalloffSpan, horizonCosBase, maxHorizonCos);
            if (ok2 && giReconstructOpaqueViewPos(px2, d2, vx2, vpx2, depthParams, tapPos))
                gtaoUpdateHorizon(tapPos, originPos, viewDir, radiusSq, invFalloffSpan, horizonCosBase, maxHorizonCos);
#elif defined(DISTANT_HORIZONS)
            float dh0 = (ok0 && d0 >= 1.0) ? texelFetch(DH_DEPTH_OPAQUE, px0, 0).r : 1.0;
            float dh1 = (ok1 && d1 >= 1.0) ? texelFetch(DH_DEPTH_OPAQUE, px1, 0).r : 1.0;
            float dh2 = (ok2 && d2 >= 1.0) ? texelFetch(DH_DEPTH_OPAQUE, px2, 0).r : 1.0;

            if (ok0 && giReconstructOpaqueViewPos(px0, d0, dh0, depthParams, tapPos))
                gtaoUpdateHorizon(tapPos, originPos, viewDir, radiusSq, invFalloffSpan, horizonCosBase, maxHorizonCos);
            if (ok1 && giReconstructOpaqueViewPos(px1, d1, dh1, depthParams, tapPos))
                gtaoUpdateHorizon(tapPos, originPos, viewDir, radiusSq, invFalloffSpan, horizonCosBase, maxHorizonCos);
            if (ok2 && giReconstructOpaqueViewPos(px2, d2, dh2, depthParams, tapPos))
                gtaoUpdateHorizon(tapPos, originPos, viewDir, radiusSq, invFalloffSpan, horizonCosBase, maxHorizonCos);
#else
            if (ok0 && giReconstructOpaqueViewPos(px0, d0, depthParams, tapPos))
                gtaoUpdateHorizon(tapPos, originPos, viewDir, radiusSq, invFalloffSpan, horizonCosBase, maxHorizonCos);
            if (ok1 && giReconstructOpaqueViewPos(px1, d1, depthParams, tapPos))
                gtaoUpdateHorizon(tapPos, originPos, viewDir, radiusSq, invFalloffSpan, horizonCosBase, maxHorizonCos);
            if (ok2 && giReconstructOpaqueViewPos(px2, d2, depthParams, tapPos))
                gtaoUpdateHorizon(tapPos, originPos, viewDir, radiusSq, invFalloffSpan, horizonCosBase, maxHorizonCos);
#endif

            float hAngle = maxHorizonCos > horizonCosBase + 1e-5
                ? (nAngle + clamp(side * gtaoFastAcos(maxHorizonCos) - nAngle, -0.5 * PI, 0.5 * PI))
                : (nAngle + side * (0.5 * PI));
            sliceVis += -cos(2.0 * hAngle - nAngle) + cosN + 2.0 * hAngle * sinN;
        }

        // 按本切片理论无遮挡立体角上限加权归一化，确保任意低切片数与掠视角下开阔平地严格等于 1.0
        visibilitySum += (0.25 * projNormalLen) * sliceVis;
        weightSum += projNormalLen * (cosN + nAngle * sinN);
    }

    float ao = weightSum > 1e-4 ? clamp(visibilitySum / weightSum, 0.0, 1.0) : 1.0;
    return mix(1.0, ao, farFade);
}

#endif // GTAO

// 半渲染分辨率单像素 RSM + GTAO 追踪：返回 rgb = 归一化 RSM 反弹反射率, a = GTAO 局部可见性
vec4 traceGiAoHalfPixel(ivec2 halfPx, vec2 jitterUv, vec2 invViewSize, vec2 projInvXY, bool rsmSunActive) {
    ivec2 regionSize = giRenderRegionSizePx();
    ivec2 regionMaxPx = regionSize - 1;
    ivec2 fullPx = min(halfPx * 2 + giPhaseOffset(), regionMaxPx);

    GiDepthParams depthParams;
    giPrepareDepthParams(jitterUv, invViewSize, projInvXY, depthParams);

    vec3 viewPos;
    bool isLod;
    if (!giReadOpaqueViewPos(fullPx, depthParams, viewPos, isLod)) {
        return vec4(0.0, 0.0, 0.0, 1.0);
    }

    float viewDist = length(viewPos);
    vec4 gNormalLm = texelFetch(colortex5, fullPx, 0);
    vec3 normalDec = decodeOctahedral(gNormalLm.rg);

    // 每全分辨率像素独立无方向性整数哈希初相 + 单像素真实更新序号 R2 低差异步进，
    // 彻底消除周期性相位与时域步进拍频导致的墙面斜向扫动亮斑
    float updateIdx = float((frameCounter >> 2) & 255);

    // 先跑 GTAO 再跑 RSM：GTAO 结束后立即释放 depthParams / fullPx / regionSize / normalView / viewDir，
    // 显著降低峰值寄存器压力并消除局部内存溢出
    float ao = 1.0;
#ifdef GTAO
    vec3 viewDir = -viewPos / max(viewDist, 1e-5);
#ifdef LOD_ACTIVE
    vec3 normalView = isLod ? lodNormalToView(normalDec) : normalDec;
#else
    vec3 normalView = normalDec;
#endif
    // 薄叶/双面草偶发背向法线轻柔翻正，避免植被自遮挡过黑
    vec3 aoNormalView = dot(normalView, viewDir) < 0.0 ? -normalView : normalView;
    vec2 aoHash = giPixelHash2(fullPx + ivec2(193, 389));
    float aoNoiseA = fract(aoHash.x + updateIdx * 0.7548776662);
    float aoNoiseB = fract(aoHash.y + updateIdx * 0.5698402910);
    ao = computeGtao(fullPx, viewPos, viewDist, viewDir, aoNormalView,
                     regionSize, regionMaxPx, depthParams, isLod, aoNoiseA, aoNoiseB);
#endif

    vec3 rsmBounce = vec3(0.0);
#ifdef RSM_ACTIVE
    if (rsmSunActive) {
#ifdef LOD_ACTIVE
        vec3 normalWorld = normalize(isLod ? lodNormalToWorld(normalDec) : viewToWorldDirection(normalDec));
#else
        vec3 normalWorld = normalize(viewToWorldDirection(normalDec));
#endif
        vec2 baseHash = giPixelHash2(fullPx);
        float noiseA = fract(baseHash.x + updateIdx * 0.7548776662);
        float noiseB = fract(baseHash.y + updateIdx * 0.5698402910);
        vec2 lm = remapLightmap(gNormalLm.ba);
        vec3 relWorldPos = viewToRelativeWorld(viewPos);
        rsmBounce = sampleRsmBounce(relWorldPos, normalWorld, viewDist, lm.y, noiseA, noiseB);
    }
#endif

    return vec4(rsmBounce, ao);
}

#endif // STAGE_FRAGMENT && GI_AO_ACTIVE

#ifdef STAGE_FRAGMENT
// Jimenez 2016 多反弹环境光遮蔽近似：亮色材质墙角保持自然饱和度与通透感，暗部维持深沉接触影
vec3 gtaoMultiBounce(vec3 albedo, float ao) {
    vec3 a =  2.0404 * albedo - 0.3324;
    vec3 b = -4.7951 * albedo + 0.6417;
    vec3 c =  2.7552 * albedo + 0.6903;
    return clamp(max(vec3(ao), ((ao * a + b) * ao + c) * ao), vec3(0.0), vec3(1.0));
}
#endif

#endif
