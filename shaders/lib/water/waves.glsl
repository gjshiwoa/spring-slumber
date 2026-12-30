// 混合风浪湖面高度场与解析世界空间法线（片段阶段求值多步 POM 视差遮挡、高度与法线）：
// 5 级非对称顺风涌浪（重力波色散 + 左右波群包络 + 前 4 级多步 POM 视差遮挡）叠加 2 级各向异性噪声毛细风纹（双相有限差分），
// 按方向频率足迹平方域带限，兼顾立体波浪高度遮挡、中远景波纹延续与极远防闪烁，并输出解析斜率能量占比与波峰因子。
// 依赖：constants.glsl、uniforms.glsl；开启 WAVE_ROUGHNESS_MASK 时另需 utils/space.glsl。
//
// Swell wave form inspired by afl_ext ("Very fast procedural ocean", MIT License):
// Copyright (c) 2017-2024 afl_ext
#ifndef LIB_WATER_WAVES_GLSL
#define LIB_WATER_WAVES_GLSL

#ifdef STAGE_FRAGMENT

// 5 级非对称顺风湖涌（主风轴 58°、左右均衡交替）：覆盖 1.2m ~ 9.8m 滚动湖涌；
// 前 4 级驱动多步视差高度遮挡（POM），前 3 级用于水体漫射与浪尖 SSS。
const int WAVE_OCTAVE_COUNT     = 5;
const int WAVE_PARALLAX_OCTAVES = 4;
const int WAVE_BODY_OCTAVES     = 3;

const vec2 WAVE_DIRS[WAVE_OCTAVE_COUNT] = vec2[WAVE_OCTAVE_COUNT](
    vec2( 0.5591929, 0.8290376), // 56°（主涌 -2°）
    vec2( 0.9271839, 0.3746066), // 22°
    vec2( 0.2419219, 0.9702957), // 76°
    vec2( 0.7313537, 0.6819984), // 43°
    vec2(-0.2923717, 0.9563048)  // 107°
);

// 非等比角波数 k（rad/m），与 WAVE_FREQUENCY 共同覆盖约 1.2m ~ 9.8m 滚动湖涌。
const float WAVE_K[WAVE_OCTAVE_COUNT] = float[WAVE_OCTAVE_COUNT](
    0.44, 0.74, 1.24, 2.08, 3.45
);

// 预计算角波数平方比 (k / TAU)^2，避免每级循环做 sqrt 与除法。
const float WAVE_K_OVER_TAU_SQ[WAVE_OCTAVE_COUNT] = float[WAVE_OCTAVE_COUNT](
    0.00490395, 0.01387087, 0.03894786, 0.10958900, 0.30149385
);

// 预计算深水重力波角频率 √k * WAVE_SPEED_MUL，消除循环内运行期 sqrt(k)。
const float WAVE_OMEGA[WAVE_OCTAVE_COUNT] = float[WAVE_OCTAVE_COUNT](
    0.6235255, 0.9290597, 1.0912817, 1.6152882, 2.1546053
);

// 降低固定方向短波的权重，细节主要由两层噪声风纹提供。
const float WAVE_SLOPE_W[WAVE_OCTAVE_COUNT] = float[WAVE_OCTAVE_COUNT](
    0.37, 0.46, 0.40, 0.23, 0.13
);

// 预计算高度权重比 WAVE_SLOPE_W / k 与导数推挤系数 WAVE_DOMAIN_WARP / k。
const float WAVE_HEIGHT_W[WAVE_OCTAVE_COUNT] = float[WAVE_OCTAVE_COUNT](
    WAVE_SLOPE_W[0] / WAVE_K[0], WAVE_SLOPE_W[1] / WAVE_K[1],
    WAVE_SLOPE_W[2] / WAVE_K[2], WAVE_SLOPE_W[3] / WAVE_K[3],
    WAVE_SLOPE_W[4] / WAVE_K[4]
);

// 前 4 级 POM 参考总高度权与活跃波高映射区间（将步进精度集中于真实波浪起伏带 [0.14, 0.88]）
const float WAVE_PARALLAX_W_REF  = WAVE_HEIGHT_W[0] + WAVE_HEIGHT_W[1]
                                 + WAVE_HEIGHT_W[2] + WAVE_HEIGHT_W[3];
const float WAVE_PARALLAX_H_LOW  = 0.14;
const float WAVE_PARALLAX_H_HIGH = 0.88;
const float WAVE_PARALLAX_H_SPAN = WAVE_PARALLAX_H_HIGH - WAVE_PARALLAX_H_LOW;
const float WAVE_PARALLAX_H_BIAS = WAVE_PARALLAX_H_LOW / WAVE_PARALLAX_H_SPAN;

const float WAVE_WARP_K[WAVE_OCTAVE_COUNT] = float[WAVE_OCTAVE_COUNT](
    WAVE_DOMAIN_WARP / WAVE_K[0], WAVE_DOMAIN_WARP / WAVE_K[1],
    WAVE_DOMAIN_WARP / WAVE_K[2], WAVE_DOMAIN_WARP / WAVE_K[3],
    WAVE_DOMAIN_WARP / WAVE_K[4]
);

// 伪随机初相位，打破坐标原点同步对齐。
const float WAVE_PHASE[WAVE_OCTAVE_COUNT] = float[WAVE_OCTAVE_COUNT](
    0.41, 2.17, 4.83, 1.09, 3.65
);

// 3 级远景低频大风涌（波长约 23m / 51m / 120m）：随近景波谱被足迹滤除平滑接管，
// 并沿用同一平方域各向异性带限防远景闪烁，消除 100m~1300m 远海/LOD 水面退化为纯平镜面。
const int   WAVE_MACRO_COUNT = 3;
const vec2  WAVE_MACRO_DIRS[WAVE_MACRO_COUNT] = vec2[WAVE_MACRO_COUNT](
    vec2( 0.8480481, 0.5299193), // 32°
    vec2( 0.1736482, 0.9848078), // 80°
    vec2(-0.5000000, 0.8660254)  // 120°
);
const float WAVE_MACRO_K[WAVE_MACRO_COUNT] = float[WAVE_MACRO_COUNT](
    0.19, 0.085, 0.036
);
const float WAVE_MACRO_K_OVER_TAU_SQ[WAVE_MACRO_COUNT] = float[WAVE_MACRO_COUNT](
    0.00091445, 0.00018300, 0.00003283
);
const float WAVE_MACRO_OMEGA[WAVE_MACRO_COUNT] = float[WAVE_MACRO_COUNT](
    0.4097, 0.2740, 0.1784
);
const float WAVE_MACRO_SLOPE_W[WAVE_MACRO_COUNT] = float[WAVE_MACRO_COUNT](
    0.30, 0.24, 0.18
);
const float WAVE_MACRO_PHASE[WAVE_MACRO_COUNT] = float[WAVE_MACRO_COUNT](
    1.53, 4.19, 0.77
);

// 2 级各向异性噪声毛细风纹（模拟大风吹皱湖面的无重复碎浪与细皱）：
// 顺风方向波距密、横风方向拉长 2.5 倍（aspect=0.40），2 级绕 58° 主风对称微倾（47°/72°）顺风快扫。
const int   WAVE_CAP_COUNT  = 2;
const float WAVE_CAP_ASPECT = 0.40;
const vec2  WAVE_CAP_DIRS[WAVE_CAP_COUNT] = vec2[WAVE_CAP_COUNT](
    vec2(0.6819984, 0.7313537), // 47°（主风 -11°）
    vec2(0.3090170, 0.9510565)  // 72°（主风 +14°）
);
// smoothstep value noise 梯度频谱有效主频约 0.38 cycles/texel，据此预计算沿/横风方向足迹频率平方 (f * 0.38)^2。
const float WAVE_CAP_FREQ_ALONG[WAVE_CAP_COUNT]        = float[WAVE_CAP_COUNT](1.18, 2.95);
const float WAVE_CAP_FREQ_ALONG_FP_SQ[WAVE_CAP_COUNT]  = float[WAVE_CAP_COUNT](0.201063, 1.256641);
const float WAVE_CAP_FREQ_ACROSS_FP_SQ[WAVE_CAP_COUNT] = float[WAVE_CAP_COUNT](0.032170, 0.201063);
const float WAVE_CAP_SPEED[WAVE_CAP_COUNT]               = float[WAVE_CAP_COUNT](1.10, 3.35);
const float WAVE_CAP_SLOPE_W[WAVE_CAP_COUNT]             = float[WAVE_CAP_COUNT](0.37, 0.21);
const vec2  WAVE_CAP_OFFSET[WAVE_CAP_COUNT]              = vec2[WAVE_CAP_COUNT](
    vec2(17.3, 41.9), vec2(83.7, 19.4)
);

// 等效总斜率能量基准（5 级涌浪 + 2 级毛细风纹按均方根斜率比折算），供远景未解析微表面波光精确守恒。
const float WAVE_CAP_VAR_WEIGHT  = 1.397398;
const float WAVE_TOTAL_SLOPE_VAR =
    WAVE_SLOPE_W[0] * WAVE_SLOPE_W[0] +
    WAVE_SLOPE_W[1] * WAVE_SLOPE_W[1] +
    WAVE_SLOPE_W[2] * WAVE_SLOPE_W[2] +
    WAVE_SLOPE_W[3] * WAVE_SLOPE_W[3] +
    WAVE_SLOPE_W[4] * WAVE_SLOPE_W[4] +
    WAVE_CAP_VAR_WEIGHT *
    (WAVE_CAP_SLOPE_W[0] * WAVE_CAP_SLOPE_W[0] + WAVE_CAP_SLOPE_W[1] * WAVE_CAP_SLOPE_W[1]);

// 指数波脊 exp(WAVE_SHARPNESS * (sin(phi) - 1.0)) 的 4 阶 FMA 多项式拟合常量（WAVE_SHARPNESS = 1.22，
// 令 t = 0.5 + 0.5 * sin(phi) ∈ [0, 1]，全区间最大误差 < 0.0005，彻底消除循环内 MUFU.EX2 XU 指令）。
const float WAVE_EXP_H_MIN    = 0.087161;
const float WAVE_EXP_INV_SPAN = 1.095483; // 1 / (1 - exp(-2.44))

float waterExpWavePoly(float sinPhi) {
    float t = 0.5 + 0.5 * sinPhi;
    return 0.087161 + t * (0.195395 + t * (0.397426 + t * (-0.143776 + 0.463795 * t)));
}

// 平方域足迹带限常量（自动跟随 WAVE_FILTER_LOW / WAVE_FILTER_HIGH，零除法 / sqrt / log2）。
const float WAVE_FILTER_LOW_SQ      = WAVE_FILTER_LOW * WAVE_FILTER_LOW;
const float WAVE_FILTER_HIGH_SQ     = WAVE_FILTER_HIGH * WAVE_FILTER_HIGH;
const float WAVE_FILTER_INV_SPAN_SQ = 1.0 / (WAVE_FILTER_HIGH_SQ - WAVE_FILTER_LOW_SQ);
// 高频第 2 级细风纹提前收束上限（中远景更早跳过以削减 L1 抖动，近景维持满锐度）。
const float WAVE_CAP_FINE_HIGH_SQ     = (WAVE_FILTER_HIGH * 0.85) * (WAVE_FILTER_HIGH * 0.85);
const float WAVE_CAP_FINE_INV_SPAN_SQ = 1.0 / (WAVE_CAP_FINE_HIGH_SQ - WAVE_FILTER_LOW_SQ);

// 平方域平滑带限权重：输入为单级波方向的像素周期足迹平方（(cycles/px)^2），
// 在安全解析区保持高保真，并在奈奎斯特极限附近干净滚降归零。
float waterFootprintWeightFromSq(float fpSq) {
    if (fpSq >= WAVE_FILTER_HIGH_SQ) return 0.0;
    if (fpSq <= WAVE_FILTER_LOW_SQ)  return 1.0;
    float t = (fpSq - WAVE_FILTER_LOW_SQ) * WAVE_FILTER_INV_SPAN_SQ;
    return 1.0 - t * t * (3.0 - 2.0 * t);
}

float waterCapFineFootprintWeightFromSq(float fpSq) {
    if (fpSq >= WAVE_CAP_FINE_HIGH_SQ) return 0.0;
    if (fpSq <= WAVE_FILTER_LOW_SQ)    return 1.0;
    float t = (fpSq - WAVE_FILTER_LOW_SQ) * WAVE_CAP_FINE_INV_SPAN_SQ;
    return 1.0 - t * t * (3.0 - 2.0 * t);
}

// 像素椭圆正交轴投影至波方向 d，求该波频率下的像素周期足迹平方（无 sqrt）。
float waterDirectionalFootprintSq(vec2 dir, float kOverTauSq, vec2 axisPerp, vec2 axisPara) {
    float p0 = dot(dir, axisPerp);
    float p1 = dot(dir, axisPara);
    return kOverTauSq * (p0 * p0 + p1 * p1);
}

// 预计算前 4 级主涌方向足迹权重（供多步 POM 视差与法线求值共享，免重复计算与条件展开）。
void waterPrecomputeSwellFpWeights(vec2 fpAxisPerp, vec2 fpAxisPara, out float fpW[WAVE_PARALLAX_OCTAVES]) {
    vec2 scaledPerp = fpAxisPerp * WAVE_FREQUENCY;
    vec2 scaledPara = fpAxisPara * WAVE_FREQUENCY;
    float perpLenSq = dot(scaledPerp, scaledPerp);
    for (int i = 0; i < WAVE_PARALLAX_OCTAVES; i++) {
        if (WAVE_K_OVER_TAU_SQ[i] * perpLenSq >= WAVE_FILTER_HIGH_SQ) {
            fpW[i] = 0.0;
        } else {
            float fpSq = waterDirectionalFootprintSq(WAVE_DIRS[i], WAVE_K_OVER_TAU_SQ[i], scaledPerp, scaledPara);
            fpW[i] = waterFootprintWeightFromSq(fpSq);
        }
    }
}

#ifdef WAVE_ROUGHNESS_MASK
// 计算低频双层风斑遮罩的两组 noisetex UV（供调用端提前发射纹理采样以隐藏 LGSB 延迟）。
void waterWaveRoughnessMaskUvs(vec2 pos, out vec2 uv0, out vec2 uv1) {
    const vec2 windFwd   = vec2(0.5299193, 0.8480481);  // 58° 主风向
    const vec2 windCross = vec2(-0.8480481, 0.5299193);
    vec2 windPos = vec2(dot(pos, windFwd) * 0.72, dot(pos, windCross));

    // 第二层风斑尺度更小，错开相邻波群。
    const float invTileScale = 1.0 / 9.65;
    float tM = frameTimeCounter * WAVE_SPEED * 0.085;
    uv0 = (windPos * 0.036 - vec2(tM * 0.85, tM * 0.10)) * invTileScale;
    uv1 = (pos * 0.094 - vec2(tM * 0.42, tM * 0.68)) * invTileScale + vec2(0.21, 0.47);
}

// 由预发射的 noisetex 双层采样解算涌浪幅值倍率、毛细倍率、大尺度流线扭曲与左右波群包络。
float waterWaveRoughnessMaskDecode(vec4 m0, vec4 m1, out float capAmpScale, out vec2 macroWarp, out vec2 packetEnv) {
    // 线性缓过渡并保留柔和下限，让平缓区呈自然轻波而非突兀“橡皮擦平滑带”
    float roughRaw = mix(m0.r, m1.r, 0.40);
    float calmToGust = remapSaturate(roughRaw, 0.22, 0.78, 0.0, 1.0);

    capAmpScale = mix(0.40, 1.30, calmToGust);
    const vec2 raMean = vec2(0.476, 0.537);
    // 复用两次风场采样的 G 通道，让相邻波峰以不同尺度弯折。
    vec2 bend = vec2(m0.g, m1.g) - 0.56;
    macroWarp = ((m0.ra - raMean) * 7.2 + (m1.ar - raMean.yx) * 3.6 + bend * 1.35) * WAVE_MACRO_WARP;
    packetEnv = vec2(
        mix(0.23, 1.39, smoothstep(0.26, 0.74, m0.a)),
        mix(0.23, 1.39, smoothstep(0.26, 0.74, m1.a))
    );
    return mix(0.45, 1.12, calmToGust);
}

// 低频双层柔顺风斑遮罩便捷包装（供非水平瀑布面等无法提前发射的路径调用）。
float waterWaveRoughnessMask(vec2 pos, out float capAmpScale, out vec2 macroWarp, out vec2 packetEnv) {
    vec2 uv0;
    vec2 uv1;
    waterWaveRoughnessMaskUvs(pos, uv0, uv1);
    return waterWaveRoughnessMaskDecode(textureLod(noisetex, uv0, 0.0),
                                        textureLod(noisetex, uv1, 0.0),
                                        capAmpScale, macroWarp, packetEnv);
}
#endif

#if defined(WAVE_PARALLAX) && !defined(WATER_LOD_SIMPLIFIED)
// 4 级主涌向量化波高求值（纯 vec4 独立相位、零分支、零 cos 域推挤、零额外纹理读取）：
// 4 路 sin 并发进 XU、4 阶多项式交错执行打平 WAIT 停顿，直接返回含 H_BIAS 偏置的归算高度。
float waterWaveHeightVec4(vec4 phi, vec4 hWeight) {
    vec4 t = 0.5 + 0.5 * sin(phi);
    vec4 e = 0.087161 + t * (0.195395 + t * (0.397426 + t * (-0.143776 + 0.463795 * t)));
    return dot(e, hWeight);
}

// 多步光线步进视差遮挡（POM）+ 循环外割线插值与 1 步正则割线精修：
// 预计算 4 级起点相位与每步线性相位增量 dPhi，循环内零 dot(dir,p)/零分支/零 cos；
// 命中后仅 break，精修留在循环外避免展开膨胀指令缓存与寄存器压力。
float waterWaveParallaxMarch(vec2 baseXz, vec3 viewDirW, float parallaxHeight,
                             vec2 packetEnv, float fpWCache[WAVE_PARALLAX_OCTAVES]) {
    vec4 rawW = vec4(
        WAVE_HEIGHT_W[0] * fpWCache[0] * packetEnv.x,
        WAVE_HEIGHT_W[1] * fpWCache[1] * packetEnv.y,
        WAVE_HEIGHT_W[2] * fpWCache[2] * packetEnv.x,
        WAVE_HEIGHT_W[3] * fpWCache[3] * packetEnv.y
    );
    float wSum = dot(rawW, vec4(1.0));
    if (wSum <= 1e-4) return 0.0;

    // 按当前有效波高权重等比缩放视差层厚：平静风带与远距足迹过滤时自然归零，无跳变
    float effHeight = parallaxHeight * min(wSum / WAVE_PARALLAX_W_REF, 1.25);
    if (effHeight <= 1e-4) return 0.0;

    float negVy = max(-viewDirW.y, 1e-4);
    float tSlab = effHeight / (negVy + WAVE_PARALLAX_GRAZING_BIAS);
    float tMax = tSlab * WAVE_PARALLAX_MAX_SHIFT
               * inversesqrt(tSlab * tSlab + WAVE_PARALLAX_MAX_SHIFT * WAVE_PARALLAX_MAX_SHIFT);
    if (tMax <= 0.004) return 0.0;

    float timeBase = frameTimeCounter * WAVE_SPEED * WAVE_DISPERSION_SPEED;
    vec2 p0 = baseXz * WAVE_FREQUENCY;
    vec4 phi = vec4(
        WAVE_K[0] * dot(WAVE_DIRS[0], p0) - WAVE_OMEGA[0] * timeBase + WAVE_PHASE[0],
        WAVE_K[1] * dot(WAVE_DIRS[1], p0) - WAVE_OMEGA[1] * timeBase + WAVE_PHASE[1],
        WAVE_K[2] * dot(WAVE_DIRS[2], p0) - WAVE_OMEGA[2] * timeBase + WAVE_PHASE[2],
        WAVE_K[3] * dot(WAVE_DIRS[3], p0) - WAVE_OMEGA[3] * timeBase + WAVE_PHASE[3]
    );
    vec4 hWeight = rawW * (1.0 / (WAVE_PARALLAX_H_SPAN * wSum));

    // 将 H_BIAS 吸收进射线高度基准，消除步进循环内每次减法
    float rayHTop = 1.0 + WAVE_PARALLAX_H_BIAS;
    float rayHPrev = rayHTop;
    float hPrev = waterWaveHeightVec4(phi, hWeight);
    if (hPrev >= rayHTop) return 0.0;

    // 掠视加密步数保遮挡轮廓平滑、俯视收紧步数省算力（按屏幕行一致，几乎无 warp 分叉）
    int steps = int(mix(float(WAVE_PARALLAX_STEPS_MAX), float(WAVE_PARALLAX_STEPS_MIN),
                        clamp(negVy * 1.45, 0.0, 1.0)) + 0.5);
    float invSteps = 1.0 / float(steps);
    float dt = tMax * invSteps;
    vec2 stepP = viewDirW.xz * (dt * WAVE_FREQUENCY);
    vec4 dPhi = vec4(
        WAVE_K[0] * dot(WAVE_DIRS[0], stepP),
        WAVE_K[1] * dot(WAVE_DIRS[1], stepP),
        WAVE_K[2] * dot(WAVE_DIRS[2], stepP),
        WAVE_K[3] * dot(WAVE_DIRS[3], stepP)
    );

    float tPrev = 0.0;
    float tCur = tMax;
    float rayHCur = WAVE_PARALLAX_H_BIAS;
    float hCur = hPrev;
    bool hit = false;

    for (int s = 1; s <= WAVE_PARALLAX_STEPS_MAX; s++) {
        if (s > steps) break;
        phi += dPhi;
        float curT = float(s) * dt;
        float curRayH = rayHTop - float(s) * invSteps;
        float curH = waterWaveHeightVec4(phi, hWeight);
        if (curH >= curRayH) {
            tCur = curT;
            rayHCur = curRayH;
            hCur = curH;
            hit = true;
            break;
        }
        tPrev = curT;
        rayHPrev = curRayH;
        hPrev = curH;
    }

    if (!hit) return tMax;

    // 循环外单份割线插值 + 1 步正则割线精修：直接从当前 phi 回推 phiMid，免保持 phi0/baseXz 跨循环存活
    float dPrev = rayHPrev - hPrev;
    float dCur  = hCur - rayHCur;
    float w = clamp(dPrev / max(dPrev + dCur, 1e-5), 0.0, 1.0);
    float tMid = mix(tPrev, tCur, w);
    float rayHMid = mix(rayHPrev, rayHCur, w);
    float hMid = waterWaveHeightVec4(phi - dPhi * (1.0 - w), hWeight);
    if (hMid >= rayHMid) {
        float dMid = hMid - rayHMid;
        float w2 = clamp(dPrev / max(dPrev + dMid, 1e-5), 0.0, 1.0);
        return mix(tPrev, tMid, w2);
    }
    float dMid = rayHMid - hMid;
    float w2 = clamp(dMid / max(dMid + dCur, 1e-5), 0.0, 1.0);
    return mix(tMid, tCur, w2);
}
#endif

// 混合风浪法线：5 级解析风涌 + 2 级各向异性噪声毛细风纹（第 0 级近景双相/中远景单相平滑切换，第 1 级单相 3-tap 快扫），
// 复用预计算的前 4 级足迹权重，输出解析斜率能量占比、归一化波峰因子 [0, 1] 与前 3 级主浪斜率。
vec3 waterWaveNormalAniso(vec2 worldXz, vec2 macroWarp, float swellAmp, float capAmp,
                          vec2 fpAxisPerp, vec2 fpAxisPara, vec2 packetEnv,
                          float fpWCache[WAVE_PARALLAX_OCTAVES],
                          out float resolvedEnergy, out float waveCrest, out vec2 longSlope) {
    vec2 p = (worldXz + macroWarp) * WAVE_FREQUENCY;
    vec2 scaledPerp = fpAxisPerp * WAVE_FREQUENCY;
    vec2 scaledPara = fpAxisPara * WAVE_FREQUENCY;
    float timeBase = frameTimeCounter * WAVE_SPEED * WAVE_DISPERSION_SPEED;

    vec2 swellSlope = vec2(0.0);
    longSlope = vec2(0.0);
    float resolvedVar = 0.0;
    float crestESum = 0.0;
    float crestWSum = 0.0;
    float perpLenSq = dot(scaledPerp, scaledPerp);

    // 1. 5 级中大尺度顺风涌浪
    for (int i = 0; i < WAVE_OCTAVE_COUNT; i++) {
        float fpW;
        if (i < WAVE_PARALLAX_OCTAVES) {
            fpW = fpWCache[i];
        } else {
            if (WAVE_K_OVER_TAU_SQ[i] * perpLenSq >= WAVE_FILTER_HIGH_SQ) break;
            float fpSq = waterDirectionalFootprintSq(WAVE_DIRS[i], WAVE_K_OVER_TAU_SQ[i], scaledPerp, scaledPara);
            fpW = waterFootprintWeightFromSq(fpSq);
        }
        if (fpW <= 0.0) continue;

        vec2 dir = WAVE_DIRS[i];
        float pkt = (i & 1) == 0 ? packetEnv.x : packetEnv.y;
        float phi = WAVE_K[i] * dot(dir, p) - WAVE_OMEGA[i] * timeBase + WAVE_PHASE[i];
        float e = waterExpWavePoly(sin(phi));
        float de = WAVE_SHARPNESS * e * cos(phi);

        float sw = WAVE_SLOPE_W[i] * fpW;
        swellSlope += dir * (de * sw * pkt);
        resolvedVar += sw * sw;

        if (i < WAVE_BODY_OCTAVES) {
            float cW = WAVE_HEIGHT_W[i] * fpW * pkt;
            longSlope = swellSlope;
            crestESum += e * cW;
            crestWSum += cW;
        }

        p -= dir * (de * fpW * WAVE_WARP_K[i]);
    }

    // 2. 2 级各向异性噪声毛细风纹：先求两级足迹与坐标，再并发发射全部活跃 noisetex 采样，
    // 将近景 uvA0 / uvB0 / uv1 的 2~3 次串行 LGSB 延迟折叠为单次窗口（数学与双相 morph 严格等价）。
    vec2 capSlope = vec2(0.0);
    if (capAmp > 1e-4 && WAVE_CAP_FREQ_ACROSS_FP_SQ[0] * perpLenSq < WAVE_FILTER_HIGH_SQ) {
        const float capUvScale   = 0.020;
        const float capDu        = 6.0 / 512.0;
        const float capGradScale = 2.743;
        const float capGMean     = 0.56;

        // 细波只跟随少量大浪偏移，避免整片纹理一起卷曲。
        vec2 pCap = (worldXz + 0.22 * macroWarp) * WAVE_FREQUENCY;
        float timeCap = frameTimeCounter * WAVE_SPEED * 0.68;

        vec2 dirAlong0  = WAVE_CAP_DIRS[0];
        vec2 dirAcross0 = vec2(-dirAlong0.y, dirAlong0.x);
        float fpSq0 = waterDirectionalFootprintSq(dirAlong0,  WAVE_CAP_FREQ_ALONG_FP_SQ[0],  scaledPerp, scaledPara)
                    + waterDirectionalFootprintSq(dirAcross0, WAVE_CAP_FREQ_ACROSS_FP_SQ[0], scaledPerp, scaledPara);
        float fpW0 = waterFootprintWeightFromSq(fpSq0);

        vec2 dirAlong1  = WAVE_CAP_DIRS[1];
        vec2 dirAcross1 = vec2(-dirAlong1.y, dirAlong1.x);
        float fpW1 = 0.0;
        if (WAVE_CAP_FREQ_ACROSS_FP_SQ[1] * perpLenSq < WAVE_CAP_FINE_HIGH_SQ) {
            float fpSq1 = waterDirectionalFootprintSq(dirAlong1,  WAVE_CAP_FREQ_ALONG_FP_SQ[1],  scaledPerp, scaledPara)
                        + waterDirectionalFootprintSq(dirAcross1, WAVE_CAP_FREQ_ACROSS_FP_SQ[1], scaledPerp, scaledPara);
            fpW1 = waterCapFineFootprintWeightFromSq(fpSq1);
        }

        // 批量并发发射所有活跃 noisetex 采样（uvA0、近景正交双相 uvB0、高频 uv1 彼此无数据依赖）
        float hA0 = 0.0, hAx0 = 0.0, hAy0 = 0.0;
        float hB0 = 0.0, hBx0 = 0.0, hBy0 = 0.0;
        float h1  = 0.0, h1x  = 0.0, h1y  = 0.0;
        float morphW = 0.0;
        if (fpW0 > 0.0) {
            float fAlong0 = WAVE_CAP_FREQ_ALONG[0];
            vec2 q0 = vec2(dot(dirAlong0, pCap) * fAlong0 - WAVE_CAP_SPEED[0] * timeCap,
                           dot(dirAcross0, pCap) * (fAlong0 * WAVE_CAP_ASPECT))
                    + WAVE_CAP_OFFSET[0];
            vec2 uvA0 = q0 * capUvScale;
            hA0  = textureLod(noisetex, uvA0, 0.0).g;
            hAx0 = textureLod(noisetex, uvA0 + vec2(capDu, 0.0), 0.0).g;
            hAy0 = textureLod(noisetex, uvA0 + vec2(0.0, capDu), 0.0).g;
#ifndef WATER_LOD_SIMPLIFIED
            // 近景 fpSq0 < 0.055 平滑启用双相正交错速演化（uvB 交换轴，+v 对应原 X 导数、+u 对应原 Y 导数）
            morphW = 1.0 - smoothstep(0.015, 0.055, fpSq0);
            if (morphW > 0.0) {
                vec2 uvB0 = vec2(uvA0.y, uvA0.x) + vec2(0.338, 0.607) + vec2(0.0, timeCap * 0.014);
                hB0  = textureLod(noisetex, uvB0, 0.0).g;
                hBx0 = textureLod(noisetex, uvB0 + vec2(0.0, capDu), 0.0).g;
                hBy0 = textureLod(noisetex, uvB0 + vec2(capDu, 0.0), 0.0).g;
            }
#endif
        }
        if (fpW1 > 0.0) {
            float fAlong1 = WAVE_CAP_FREQ_ALONG[1];
            vec2 q1 = vec2(dot(dirAlong1, pCap) * fAlong1 - WAVE_CAP_SPEED[1] * timeCap,
                           dot(dirAcross1, pCap) * (fAlong1 * WAVE_CAP_ASPECT))
                    + WAVE_CAP_OFFSET[1];
            vec2 uv1 = q1 * capUvScale;
            h1  = textureLod(noisetex, uv1, 0.0).g;
            h1x = textureLod(noisetex, uv1 + vec2(capDu, 0.0), 0.0).g;
            h1y = textureLod(noisetex, uv1 + vec2(0.0, capDu), 0.0).g;
        }

        // 统一消费已返回的采样值计算有限差分梯度
        if (fpW0 > 0.0) {
            float gx0 = (hAx0 - hA0) * capGradScale;
            float gy0 = (hAy0 - hA0) * capGradScale;
            float h0;
#ifndef WATER_LOD_SIMPLIFIED
            if (morphW > 0.0) {
                float wB = 0.70710678 * morphW;
                float wA = sqrt(1.0 - wB * wB);
                float gxB = (hBx0 - hB0) * capGradScale;
                float gyB = (hBy0 - hB0) * capGradScale;
                h0  = clamp(0.5 + (hA0 - capGMean) * wA + (hB0 - capGMean) * wB, 0.0, 1.0);
                gx0 = gx0 * wA + gxB * wB;
                gy0 = gy0 * wA + gyB * wB;
            } else {
                h0 = clamp(0.5 + (hA0 - capGMean), 0.0, 1.0);
            }
#else
            h0 = clamp(0.5 + (hA0 - capGMean), 0.0, 1.0);
#endif
            vec2 g0 = vec2(gx0, gy0) * (0.5 + h0);
            float cw0 = WAVE_CAP_SLOPE_W[0] * fpW0;
            capSlope += (dirAlong0 * g0.x + dirAcross0 * (g0.y * WAVE_CAP_ASPECT)) * cw0;
            resolvedVar += cw0 * cw0 * WAVE_CAP_VAR_WEIGHT;
        }
        if (fpW1 > 0.0) {
            float h1n = clamp(0.5 + (h1 - capGMean), 0.0, 1.0);
            vec2 g1 = vec2(h1x - h1, h1y - h1) * (capGradScale * (0.5 + h1n));
            float cw1 = WAVE_CAP_SLOPE_W[1] * fpW1;
            capSlope += (dirAlong1 * g1.x + dirAcross1 * (g1.y * WAVE_CAP_ASPECT)) * cw1;
            resolvedVar += cw1 * cw1 * WAVE_CAP_VAR_WEIGHT;
        }
    }

    resolvedEnergy = clamp(resolvedVar / WAVE_TOTAL_SLOPE_VAR, 0.0, 1.0);

    // 3. 远景低频大风涌续接：近景（resolvedEnergy 高）零开销跳过，中远景随主波谱被滤除平滑接管，
    // 仍以平方域各向异性足迹严格带限（零额外纹理读取、零闪烁），保持远海与远山倒影的自然波纹层次。
    float farMacroWeight = smoothstep(0.05, 0.70, 1.0 - resolvedEnergy);
    if (farMacroWeight > 0.0 && WAVE_MACRO_K_OVER_TAU_SQ[WAVE_MACRO_COUNT - 1] * perpLenSq < WAVE_FILTER_HIGH_SQ) {
        vec2 pMacro = (worldXz + macroWarp) * WAVE_FREQUENCY;
        vec2 macroSlope = vec2(0.0);
        for (int i = 0; i < WAVE_MACRO_COUNT; i++) {
            if (WAVE_MACRO_K_OVER_TAU_SQ[i] * perpLenSq >= WAVE_FILTER_HIGH_SQ) continue;
            float fpSq = waterDirectionalFootprintSq(WAVE_MACRO_DIRS[i], WAVE_MACRO_K_OVER_TAU_SQ[i],
                                                     scaledPerp, scaledPara);
            float fpW = waterFootprintWeightFromSq(fpSq);
            if (fpW <= 0.0) continue;

            vec2 dir = WAVE_MACRO_DIRS[i];
            float pkt = (i & 1) == 0 ? packetEnv.x : packetEnv.y;
            float phi = WAVE_MACRO_K[i] * dot(dir, pMacro) - WAVE_MACRO_OMEGA[i] * timeBase + WAVE_MACRO_PHASE[i];
            float e = waterExpWavePoly(sin(phi));
            float de = WAVE_SHARPNESS * e * cos(phi);
            macroSlope += dir * (de * WAVE_MACRO_SLOPE_W[i] * fpW * pkt);
        }
        macroSlope *= farMacroWeight;
        swellSlope += macroSlope;
        longSlope += macroSlope;
    }

    // 远景高频滤除时对剩余解析涌浪施温和有界能量补偿（近景为 1.0，零解析度时自然归零）
    float farSlopeComp = inversesqrt(mix(1.0, max(resolvedEnergy, WAVE_FAR_SLOPE_COMP_FLOOR), WAVE_FAR_SLOPE_COMP));
    longSlope *= swellAmp * WAVE_SLOPE_GAIN * farSlopeComp;
    vec2 slope = (swellSlope * swellAmp + capSlope * capAmp) * (WAVE_SLOPE_GAIN * farSlopeComp);
    waveCrest = crestWSum > 1e-4 ? clamp((crestESum / crestWSum - WAVE_EXP_H_MIN) * WAVE_EXP_INV_SPAN, 0.0, 1.0) : 0.5;
    return normalize(vec3(-slope.x, 1.0, -slope.y));
}

#endif

#endif
