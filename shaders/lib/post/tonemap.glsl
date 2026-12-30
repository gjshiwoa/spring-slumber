// Tonemap 算子族（AgX / Filmic / ACES / Hable / OpenDRT），统一输出 display-referred linear [0, 1]。
// 依赖：constants.glsl、utils/color.glsl；OpenDRT 另需 uniforms.glsl（定义 OPENDRT_LUT），AgX 晨光风格另需 atmosphere.glsl。
#ifndef LIB_TONEMAP_GLSL
#define LIB_TONEMAP_GLSL

// Blender 4.0 Rec.2020 工作空间 AgX Inset / Outset 矩阵。
const mat3 AGX_INSET_MATRIX = mat3(
    0.856627153315983,  0.137318972929847,  0.11189821299995,
    0.0951212405381588, 0.761241990602591,  0.0767994186031903,
    0.0482516061458583, 0.101439036467562,  0.811302368396859
);

// Rec.2020 版 outset 刻意不是 inset 的逆，用于保留色相旋转并仅恢复部分纯度。
const mat3 AGX_OUTSET_MATRIX = mat3(
    1.1271005818144368,   -0.1413297634984383,  -0.14132976349843826,
    -0.11060664309660323,  1.157823702216272,   -0.11060664309660294,
    -0.016493938717834573, -0.016493938717834257, 1.2519364065950405
);

// 求出让曲线从原点以 slope 出发、并经过 (extentX, extentY) 的纵向缩放。
float agxCurveScale(float extentX, float extentY, float slope, float power) {
    float ratio = extentY / (slope * extentX);
    return extentY / pow(1.0 - pow(ratio, power), 1.0 / power);
}

// AgX 参数化 S 对比度曲线（Blender 4.0 风格）。
vec3 agxContrastCurve(vec3 normalizedLogColor) {
    float pivotX = -AGX_MIN_EV / (AGX_MAX_EV - AGX_MIN_EV);
    float pivotY = pow(AGX_MID_GRAY, 1.0 / AGX_CURVE_GAMMA);

    // 支点斜率必须大于两端割线斜率，否则缩放分母会小于零并产生 NaN。
    float minSlope = max(pivotY / pivotX, (1.0 - pivotY) / (1.0 - pivotX));
    float slope = max(AGX_CONTRAST_SLOPE, minSlope + 0.01);

    float toeScale = agxCurveScale(pivotX, pivotY, slope, AGX_TOE_POWER);
    float shoulderScale = agxCurveScale(1.0 - pivotX, 1.0 - pivotY, slope, AGX_SHOULDER_POWER);

    vec3 offset = normalizedLogColor - pivotX;
    bvec3 isShoulder = greaterThanEqual(offset, vec3(0.0));
    vec3 scale = mix(vec3(toeScale), vec3(shoulderScale), isShoulder);
    vec3 power = mix(vec3(AGX_TOE_POWER), vec3(AGX_SHOULDER_POWER), isShoulder);

    vec3 linearDelta = abs(offset) * slope;
    vec3 curvedOffset = linearDelta / pow(1.0 + pow(linearDelta / scale, power), 1.0 / power);
    return pivotY + mix(-curvedOffset, curvedOffset, isShoulder);
}

#if TONEMAP == 0 && AGX_LOOK == 1 && !defined(DIM_NO_ATMOSPHERE)
// 在 outset 矩阵前的 AgX inset HSV 空间微调晴晨观感，保持中性灰轴与黑白端点不变。
vec3 agxDawnLook(vec3 hsv, float strength) {
    float v = hsv.z;
    float mid = 4.0 * v * (1.0 - v);
    float warm = 1.0 - smoothstep(0.025, 0.105, abs(hsv.x - 0.055));
    float gold = warm * smoothstep(0.02, 0.24, hsv.y) * smoothstep(0.04, 0.52, v);
    hsv.x = mix(hsv.x, 0.108, 0.31 * gold * strength);
    hsv.y += strength * hsv.y * (1.0 - hsv.y) * (0.09 + 0.16 * mid + 0.20 * gold);
    hsv.z += strength * mid * (0.023 * (v - 0.32) - 0.032 * gold);
    return hsv;
}
#endif

// AgX 色调映射（Rec.2020 工作空间 + 参数化对比度曲线 + Blender 4.0 HSV 色相恢复 + 线性 outset）。
vec3 agx(vec3 color) {
    vec3 rec2020Color = REC709_TO_REC2020 * (max(color, 0.0) * AGX_EXPOSURE);
    vec3 insetColor = AGX_INSET_MATRIX * rec2020Color;

    float minEvAbs = log2(AGX_MID_GRAY) + AGX_MIN_EV;
    float maxEvAbs = log2(AGX_MID_GRAY) + AGX_MAX_EV;
    // 先钳位下界再取 log2，避免 log2(0)。
    vec3 logColor = clamp(log2(max(insetColor, 1.0e-10)), minEvAbs, maxEvAbs);
    vec3 normalizedLogColor = (logColor - minEvAbs) / (maxEvAbs - minEvAbs);

    vec3 curvedColor = agxContrastCurve(normalizedLogColor);
    // 曲线按纯 2.4 幂次标定，先解回线性并混合色相，再乘线性 outset 并转回 Rec.709。
    vec3 linearInsetColor = pow(max(curvedColor, 0.0), vec3(AGX_CURVE_GAMMA));

    vec3 preFormHsv = rgbToHsv(insetColor);
    vec3 postFormHsv = rgbToHsv(linearInsetColor);
    float hueDelta = fract(postFormHsv.x - preFormHsv.x + 0.5) - 0.5;
    postFormHsv.x = fract(preFormHsv.x + hueDelta * AGX_POST_HUE_MIX);
#if TONEMAP == 0 && AGX_LOOK == 1 && !defined(DIM_NO_ATMOSPHERE)
    float dawn = clearDawnWeight();
    if (dawn > 0.0) postFormHsv = agxDawnLook(postFormHsv, dawn);
#endif
    linearInsetColor = hsvToRgb(postFormHsv);

    vec3 linearRec2020Color = AGX_OUTSET_MATRIX * linearInsetColor;
    return clamp(REC2020_TO_REC709 * linearRec2020Color, 0.0, 1.0);
}

// ACES RRT+ODT 多项式拟合（Stephen Hill）。
const mat3 LINEAR_TO_ACES = mat3(
    0.59719, 0.07600, 0.02840,
    0.35458, 0.90834, 0.13383,
    0.04823, 0.01566, 0.83777
);

const mat3 ACES_TO_LINEAR = mat3(
    1.60475, -0.10208, -0.00327,
    -0.53108, 1.10813, -0.07276,
    -0.07367, -0.00605, 1.07602
);

vec3 RrtAndOdtFit(vec3 col) {
    vec3 a = col * (col + 0.0245786) - 0.000090537;
    vec3 b = col * (0.983729 * col + 0.4329510) + 0.238081;
    return a / b;
}

vec3 ACES(vec3 col) {
    col *= ACES_ADDITIVE;
    vec3 aces = LINEAR_TO_ACES * col;
    aces = RrtAndOdtFit(aces);
    return ACES_TO_LINEAR * aces;
}

// Hable（Uncharted 2）filmic 曲线本体。
vec3 hableCurve(vec3 x) {
    float A = 0.15;
    float B = 0.50;
    float C = 0.10;
    float D = 0.20;
    float E = 0.02;
    float F = 0.30;
    return ((x * (A * x + C * B) + D * E) / (x * (A * x + B) + D * F)) - E / F;
}

// Hable 色调映射，按 HABLE_WHITE_POINT 归一白位。
vec3 Hable(vec3 x) {
    vec3 curr = hableCurve(x * HABLE_ADDITIVE);
    vec3 whiteScale = 1.0 / hableCurve(vec3(HABLE_WHITE_POINT));
    return curr * whiteScale;
}

// 有理式 Filmic 曲线。
vec3 Filmic(vec3 x) {
    x *= FILMIC_ADDITIVE;
    vec3 X = max(vec3(0.0), x);
    return (X * (6.2 * X + 0.5)) / (X * (6.2 * X + 1.7) + 0.06);
}

#if TONEMAP == 4
// OpenDRT v1.1.0（Jed Smith，GPLv3）Z 轴堆叠 32^3 x 8 3D LUT 查找：
// 8 个官方 Look 沿 Z 轴排列（32x32x256），半纹素钳制防跨切片串色；LUT 直接以 gamma 1/2.2 烘焙，非晨昏零 pow 直出 sRGB。
vec3 openDrtSrgb(vec3 color, float dawnWeight) {
    const float LUT_SIZE = 32.0;
    const float LUT_DEPTH = LUT_SIZE * 8.0;
    const float SLICE_BASE = float(OPENDRT_LOOK) * LUT_SIZE;
    const vec3 LUT_SCALE = vec3((LUT_SIZE - 1.0) / (13.0 * LUT_SIZE),
                                (LUT_SIZE - 1.0) / (13.0 * LUT_SIZE),
                                (LUT_SIZE - 1.0) / (13.0 * LUT_DEPTH));
    const vec3 LUT_BIAS = vec3(0.5 / LUT_SIZE, 0.5 / LUT_SIZE, (SLICE_BASE + 0.5) / LUT_DEPTH);
    const vec3 LUT_MAX  = vec3((LUT_SIZE - 0.5) / LUT_SIZE,
                               (LUT_SIZE - 0.5) / LUT_SIZE,
                               (SLICE_BASE + LUT_SIZE - 0.5) / LUT_DEPTH);
    vec3 uvw = min(log2(1.0 + 64.0 * color) * LUT_SCALE + LUT_BIAS, LUT_MAX);
    vec3 srgb = textureLod(colortex4, uvw, 0.0).rgb;
#if OPENDRT_LOOK == 0 && !defined(DIM_NO_ATMOSPHERE)
    // 仅 Standard 在晴朗晨昏窗口（uniform 分支，非晨昏零开销）对亮琥珀光轻度恢复纯度；其余官方 Look 保持原生观感。
    if (dawnWeight > 0.0) {
        vec3 display = srgbToLinear(srgb);
        vec2 ratio = color.gb / max(color.r, 1e-5);
        float amber = (1.0 - smoothstep(0.005, 0.14, ratio.y))
                    * (1.0 - smoothstep(0.15, 0.49, ratio.x)) * smoothstep(0.0, 0.028, ratio.x);
        float recover = dawnWeight * amber * smoothstep(0.46, 0.87, display.r)
                      * (1.0 - smoothstep(0.34, 0.66, display.g));
        display.r += (1.0 - display.r) * 0.85 * recover;
        display.b *= 1.0 - 0.96 * recover;
        srgb = linearToSrgb(display);
    }
#endif
    return srgb;
}
#endif

// 统一色调映射 + sRGB 输出入口（0 = AgX，1 = Filmic，2 = ACES，3 = Hable，4 = OpenDRT）。
// 出入口均钳非负，防止前置滤镜负通道或 ACES 暗部微弱负过冲破坏后续 gamma。
vec3 applyTonemapToSrgb(vec3 color, float dawnWeight) {
    color = max(color, 0.0);
#if TONEMAP == 4
    return openDrtSrgb(color, dawnWeight);
#elif TONEMAP == 1
    return linearToSrgb(max(Filmic(color), 0.0));
#elif TONEMAP == 2
    return linearToSrgb(max(ACES(color), 0.0));
#elif TONEMAP == 3
    return linearToSrgb(max(Hable(color), 0.0));
#else
    return linearToSrgb(agx(color));
#endif
}

#endif
