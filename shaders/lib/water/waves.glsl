// 水波高度场与解析世界空间法线（仅片段阶段）：
// 10 级全向交叉柔和指数波谱（舒展圆润湖波 + 多向折返干涉 + 导数域推挤 + 重力波色散），
// 按方向频率足迹对数平滑带限，解析求导免去有限差分，并输出解析斜率能量占比与波峰因子。
// 依赖：constants.glsl、uniforms.glsl；开启 WAVE_ROUGHNESS_MASK 时另需 utils/space.glsl。
//
// Wave form inspired by afl_ext ("Very fast procedural ocean", MIT License):
// Copyright (c) 2017-2024 afl_ext
#ifndef LIB_WATER_WAVES_GLSL
#define LIB_WATER_WAVES_GLSL

#ifdef STAGE_FRAGMENT

// 10 级自相似顺风湖面波谱（0=远景 15m 缓涌 -> 9=近距 0.44m 轻涟漪）：
// 主风向对齐原版 WAVE_ROT_A(47°) / WAVE_ROT_B(73°) 轴线（约 58°），窄风锥左右微幅交替（±4°~±28°），
// 使波脊清晰垂直于风向、沿垂直波形方向悠缓推进，同时靠重力波色散与错落波速自然起伏演化。
const int WAVE_OCTAVE_COUNT = 10;
const int WAVE_PARALLAX_OCTAVES = 5;

const vec2 WAVE_DIRS[WAVE_OCTAVE_COUNT] = vec2[WAVE_OCTAVE_COUNT](
    vec2(0.5877853, 0.8090170), // 54°（主风向 -4°）
    vec2(0.3583679, 0.9335804), // 69°（主风向 +11°）
    vec2(0.7313537, 0.6819984), // 43°（主风向 -15°）
    vec2(0.2588190, 0.9659258), // 75°（主风向 +17°）
    vec2(0.7986355, 0.6018150), // 37°（主风向 -21°）
    vec2(0.1564345, 0.9876883), // 81°（主风向 +23°）
    vec2(0.6946584, 0.7193398), // 46°（主风向 -12°）
    vec2(0.1045285, 0.9945219), // 84°（主风向 +26°）
    vec2(0.8660254, 0.5000000), // 30°（主风向 -28°）
    vec2(0.3090170, 0.9510565)  // 72°（主风向 +14°）
);

// 角波数 k（rad/m），覆盖 15m 远景缓涌 -> 0.44m 精致近距涟漪，保留细腻层次。
const float WAVE_K[WAVE_OCTAVE_COUNT] = float[WAVE_OCTAVE_COUNT](
    0.42, 0.63, 0.94, 1.40, 2.08, 3.08, 4.55, 6.70, 9.80, 14.20
);

// 预计算角波数平方比 (k / TAU)^2，避免每级循环做 sqrt 与除法。
const float WAVE_K_OVER_TAU_SQ[WAVE_OCTAVE_COUNT] = float[WAVE_OCTAVE_COUNT](
    0.00446826, 0.01005359, 0.02238185, 0.04964738, 0.10958899,
    0.24029332, 0.52440045, 1.13707698, 2.43272162, 5.10760087
);

// 预计算深水重力波角频率 √k * WAVE_SPEED_MUL，消除循环内运行期 sqrt(k)。
const float WAVE_OMEGA[WAVE_OCTAVE_COUNT] = float[WAVE_OCTAVE_COUNT](
    0.5832667, 0.8413489, 0.9113638, 1.3015376, 1.4133761,
    2.0006919, 2.1757344, 3.0025856, 3.3809348, 4.5219465
);

// 各级斜率谱权重：以 1.4m~4.5m 湖波为主骨架，保留适度高频细纹细节而不碎乱。
const float WAVE_SLOPE_W[WAVE_OCTAVE_COUNT] = float[WAVE_OCTAVE_COUNT](
    0.25, 0.32, 0.40, 0.46, 0.48, 0.43, 0.35, 0.24, 0.16, 0.10
);

// 预计算高度权重比 WAVE_SLOPE_W / k 与导数推挤系数 WAVE_DOMAIN_WARP / k。
const float WAVE_HEIGHT_W[WAVE_OCTAVE_COUNT] = float[WAVE_OCTAVE_COUNT](
    0.5952381, 0.5079365, 0.4255319, 0.3285714, 0.2307692,
    0.1396104, 0.0769231, 0.0358209, 0.0163265, 0.0070423
);

const float WAVE_WARP_K[WAVE_OCTAVE_COUNT] = float[WAVE_OCTAVE_COUNT](
    1.2380952, 0.8253968, 0.5531915, 0.3714286, 0.2500000,
    0.1688312, 0.1142857, 0.0776119, 0.0530612, 0.0366197
);

// 伪随机初相位，打破坐标原点同步对齐。
const float WAVE_PHASE[WAVE_OCTAVE_COUNT] = float[WAVE_OCTAVE_COUNT](
    0.41, 2.17, 4.83, 1.09, 3.65, 5.42, 0.87, 2.94, 4.18, 5.91
);

// Σ(WAVE_SLOPE_W^2)，用于计算精确解析斜率能量占比。
const float WAVE_TOTAL_SLOPE_VAR = 1.1675;

// 足迹带限平方域常量（对应 WAVE_FILTER_LOW=0.10, WAVE_FILTER_HIGH=0.45）：
// 利用 log2(sqrt(x)) = 0.5 * log2(x) 在平方域直接求权，消除全部 sqrt 并在过渡带外跳过 log2。
const float WAVE_FILTER_LOW_SQ           = WAVE_FILTER_LOW * WAVE_FILTER_LOW;
const float WAVE_FILTER_HIGH_SQ          = WAVE_FILTER_HIGH * WAVE_FILTER_HIGH;
const float WAVE_LOG2_FILTER_LOW_SQ      = -6.6438562; // log2(0.10^2)
const float WAVE_INV_LOG2_FILTER_SPAN_SQ =  0.2304227; // 1 / (log2(0.45^2) - log2(0.10^2))

// 对数域平滑带限权重：输入为单级波方向的像素周期足迹平方（(cycles/px)^2），跨倍频程均匀过渡。
float waterFootprintWeightFromSq(float fpSq) {
    if (fpSq >= WAVE_FILTER_HIGH_SQ) return 0.0;
    if (fpSq <= WAVE_FILTER_LOW_SQ)  return 1.0;
    float t = (log2(fpSq) - WAVE_LOG2_FILTER_LOW_SQ) * WAVE_INV_LOG2_FILTER_SPAN_SQ;
    return 1.0 - t * t * (3.0 - 2.0 * t);
}

// 像素椭圆正交轴投影至波方向 d，求该波频率下的像素周期足迹平方（无 sqrt）。
float waterDirectionalFootprintSq(vec2 dir, float kOverTauSq, vec2 axisPerp, vec2 axisPara) {
    float p0 = dot(dir, axisPerp);
    float p1 = dot(dir, axisPara);
    return kOverTauSq * (p0 * p0 + p1 * p1);
}

#ifdef WAVE_ROUGHNESS_MASK
// smoothstep 加权双线性噪声采样，消除原生双线性的菱形取向纹。
float waterNoiseTexel(vec2 uv) {
    vec2 t = uv * float(noiseTextureResolution) + 0.5;
    vec2 i = floor(t);
    vec2 f = t - i;
    f = f * f * (3.0 - 2.0 * f);
    return textureLod(noisetex, (i + f - 0.5) / float(noiseTextureResolution), 0.0).x;
}

// 低频双层慢漂移粗糙度遮罩，顺主风向缓缓漫过湖面，在微风涟漪区与平静水镜区之间自然流转。
float waterWaveRoughnessMask(vec2 pos) {
    float tM = frameTimeCounter * WAVE_SPEED * 0.065;
    vec2 mp0 = pos * 0.016 - vec2(tM * 0.53, tM * 0.85);
    vec2 mp1 = pos * 0.038 - vec2(tM * 0.35, tM * 0.72) + vec2(53.1, 11.7);
    float m0 = waterNoiseTexel(mp0 / float(noiseTextureResolution));
    float m1 = waterNoiseTexel(mp1 / float(noiseTextureResolution));
    float mask = mix(m0, m1, 0.35);
    return remapSaturate(mask, 0.22, 0.78, 0.30, 1.0);
}
#endif

// 各向异性足迹带限波高与解析高度梯度（前 5 级主波，输出高度 [0, 1]、世界 XZ 梯度与前 5 级足迹权重缓存）。
// 供单步牛顿视差复用同一轮循环内的导数，省去割线法第二次 5 级波求值与后续法线的重复足迹计算。
float waterWaveHeightGradAniso(vec2 worldXz, float amplitude, vec2 fpAxisPerp, vec2 fpAxisPara,
                               out vec2 gradH, inout float fpWCache[WAVE_PARALLAX_OCTAVES]) {
    vec2 p = worldXz * WAVE_FREQUENCY;
    vec2 scaledPerp = fpAxisPerp * WAVE_FREQUENCY;
    vec2 scaledPara = fpAxisPara * WAVE_FREQUENCY;
    float timeBase = frameTimeCounter * WAVE_SPEED * WAVE_DISPERSION_SPEED;

    float hMin = exp(-2.0 * WAVE_SHARPNESS);
    float invSpan = 1.0 / (1.0 - hMin);

    float eSum = 0.0;
    float wSum = 0.0;
    vec2 gradSum = vec2(0.0);
    // 像素椭圆短轴长度平方：WAVE_K 严格递增，短轴足迹达上限时当前及所有更高频波均恒为零。
    float perpLenSq = dot(scaledPerp, scaledPerp);
    for (int i = 0; i < WAVE_PARALLAX_OCTAVES; i++) {
        if (WAVE_K_OVER_TAU_SQ[i] * perpLenSq >= WAVE_FILTER_HIGH_SQ) break;
        vec2 dir = WAVE_DIRS[i];
        float fpSq = waterDirectionalFootprintSq(dir, WAVE_K_OVER_TAU_SQ[i], scaledPerp, scaledPara);
        float fpW = waterFootprintWeightFromSq(fpSq);
        fpWCache[i] = fpW;
        if (fpW <= 0.0) continue;

        float phi = WAVE_K[i] * dot(dir, p) - WAVE_OMEGA[i] * timeBase + WAVE_PHASE[i];
        float e = exp(WAVE_SHARPNESS * (sin(phi) - 1.0));
        float de = WAVE_SHARPNESS * e * cos(phi);

        // 归一化高度权重 a_i ∝ slopeW / k；梯度中 k 恰好约掉，系数为 slopeW * fpW
        float hW = WAVE_HEIGHT_W[i] * fpW;
        eSum += e * hW;
        wSum += hW;
        gradSum += dir * (de * WAVE_SLOPE_W[i] * fpW);

        // 全向波列沿导数柔推下级坐标，把直线波前揉弯为自然湖面水纹
        p -= dir * (de * fpW * WAVE_WARP_K[i]);
    }

    float ampScale = clamp(amplitude * 2.2, 0.0, 1.0);
    if (wSum > 1e-4) {
        float invW = 1.0 / wSum;
        float waveHeight = (eSum * invW - hMin) * invSpan;
        gradH = gradSum * (WAVE_FREQUENCY * invSpan * invW * ampScale);
        return clamp(mix(1.0, waveHeight, ampScale), 0.0, 1.0);
    }
    gradH = vec2(0.0);
    return clamp(mix(1.0, 0.5, ampScale), 0.0, 1.0);
}

// 解析 10 级全向交叉湖面波谱法线（免有限差分），支持复用视差阶段缓存的前 5 级足迹权重，
// 同时输出解析斜率能量占比与归一化波峰因子 [0, 1]。
vec3 waterWaveNormalAniso(vec2 worldXz, float amplitude, vec2 fpAxisPerp, vec2 fpAxisPara,
                          bool hasFpCache, float fpWCache[WAVE_PARALLAX_OCTAVES],
                          out float resolvedEnergy, out float waveCrest) {
    vec2 p = worldXz * WAVE_FREQUENCY;
    vec2 scaledPerp = fpAxisPerp * WAVE_FREQUENCY;
    vec2 scaledPara = fpAxisPara * WAVE_FREQUENCY;
    float timeBase = frameTimeCounter * WAVE_SPEED * WAVE_DISPERSION_SPEED;

    float hMin = exp(-2.0 * WAVE_SHARPNESS);
    float invSpan = 1.0 / (1.0 - hMin);

    vec2 slope = vec2(0.0);
    float resolvedVar = 0.0;
    float crestESum = 0.0;
    float crestWSum = 0.0;
    float perpLenSq = dot(scaledPerp, scaledPerp);

    for (int i = 0; i < WAVE_OCTAVE_COUNT; i++) {
        if (WAVE_K_OVER_TAU_SQ[i] * perpLenSq >= WAVE_FILTER_HIGH_SQ) break;
        vec2 dir = WAVE_DIRS[i];
        float fpW;
        if (hasFpCache && i < WAVE_PARALLAX_OCTAVES) {
            fpW = fpWCache[i];
        } else {
            float fpSq = waterDirectionalFootprintSq(dir, WAVE_K_OVER_TAU_SQ[i], scaledPerp, scaledPara);
            fpW = waterFootprintWeightFromSq(fpSq);
        }
        if (fpW <= 0.0) continue;

        float phi = WAVE_K[i] * dot(dir, p) - WAVE_OMEGA[i] * timeBase + WAVE_PHASE[i];
        float e = exp(WAVE_SHARPNESS * (sin(phi) - 1.0));
        float de = WAVE_SHARPNESS * e * cos(phi);

        float sw = WAVE_SLOPE_W[i] * fpW;
        slope += dir * (de * sw);
        resolvedVar += sw * sw;

        // 仅由前中频主波聚合波峰因子，供水体逆光透光（Water SSS）使用
        if (i < WAVE_PARALLAX_OCTAVES) {
            float cW = WAVE_HEIGHT_W[i] * fpW;
            crestESum += e * cW;
            crestWSum += cW;
        }

        // 逐级导数域推挤：赋予湖波柔和起伏与全向交错呼吸感
        p -= dir * (de * fpW * WAVE_WARP_K[i]);
    }

    slope *= amplitude * WAVE_SLOPE_GAIN;
    resolvedEnergy = clamp(resolvedVar / WAVE_TOTAL_SLOPE_VAR, 0.0, 1.0);
    waveCrest = crestWSum > 1e-4 ? clamp((crestESum / crestWSum - hMin) * invSpan, 0.0, 1.0) : 0.5;
    return normalize(vec3(-slope.x, 1.0, -slope.y));
}

#endif

#endif
