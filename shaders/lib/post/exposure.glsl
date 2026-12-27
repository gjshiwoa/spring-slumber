// 自动曝光工具库：对数平均测光、key 值目标曝光与帧率无关指数适应。
// 依赖：constants.glsl、uniforms.glsl、post/bloom.glsl、utils/color.glsl。
#ifndef LIB_EXPOSURE_GLSL
#define LIB_EXPOSURE_GLSL

// colortex7 曝光存储纹素坐标。
ivec2 exposureTexel() {
    return EXPOSURE_TEXEL;
}

// 在 Bloom 最粗级 tile 上按固定采样核计算线性场景对数平均亮度。
float sceneAverageLuminance() {
    vec4 rectPx = bloomTilePixelRect(BLOOM_TILE_COUNT - 1);
    ivec2 origin = ivec2(rectPx.xy);
    ivec2 extent = max(ivec2(rectPx.zw), ivec2(1));

    float logLumSum = 0.0;
    for (int i = 0; i < EXPOSURE_SAMPLE_COUNT; i++) {
        ivec2 p = origin + clamp(ivec2(EXPOSURE_SAMPLE_KERNEL[i] * extent), ivec2(0), extent - 1);
        vec3 c = max(texelFetch(colortex1, p, 0).rgb, vec3(0.0));
        logLumSum += log(rgbToLuma(c) + AUTO_EXPOSURE_MIN_LUMINANCE);
    }
    return exp(logLumSum / float(EXPOSURE_SAMPLE_COUNT));
}

// 由平均亮度计算目标曝光，经基础亮度地板限制暗景最大增益。
float targetExposure(float avgLum) {
    return clamp(AUTO_EXPOSURE_KEY_VALUE / max(avgLum, AUTO_EXPOSURE_BASE_LUMINANCE), 1e-7, 1e7);
}

// 晴晨户外目标曝光微调：暗前景占比较高时压低曝光保护亮空细节，初晓时抬升天空主导测光。
float adjustDawnTargetExposure(float target, float phase, float dawn) {
    float outdoor = smoothstep(90.0, 220.0, float(eyeBrightnessSmooth.y));
    float daylight = smoothstep(0.0, 0.005, phase);
    float exteriorDawn = dawn * outdoor * float(isEyeInWater == 0);
    float protection = exteriorDawn * daylight;
    target *= 1.0 - protection * mix(0.10, 0.44, smoothstep(0.08, 0.32, target));
    float firstLight = smoothstep(-0.006, 0.001, phase) * (1.0 - smoothstep(0.005, 0.021, phase));
    target *= 1.0 + 1.36 * exteriorDawn * firstLight / (1.0 + 5.0 * target);
    return target;
}

// 曝光域指数时间适应；首帧或无效历史直接采用目标值。
float adaptedExposure(float target) {
    float prev = texelFetch(colortex7, exposureTexel(), 0).r;
    if (prev <= 0.0) return target;
    return mix(prev, target, 1.0 - exp(-frameTime * AUTO_EXPOSURE_RATE));
}

// 返回 vec2(本帧新曝光, 上帧实际生效曝光)，供 colortex7.rg 同步存储以便 TAA 历史曝光重映射。
vec2 adaptedExposurePair(float target) {
    float prevRaw = texelFetch(colortex7, exposureTexel(), 0).r;
    float prevUsed = (prevRaw > 1e-4 && prevRaw < 1e4) ? prevRaw : 1.0;
    float curr = prevRaw <= 0.0 ? target : mix(prevRaw, target, 1.0 - exp(-frameTime * AUTO_EXPOSURE_RATE));
    return vec2(curr, prevUsed);
}

// 读取已适应的曝光系数。
float readAdaptedExposure() {
    return texelFetch(colortex7, exposureTexel(), 0).r;
}

// 读取 vec2(当前帧曝光, 上一帧生效曝光)。
vec2 readAdaptedExposurePair() {
    return texelFetch(colortex7, exposureTexel(), 0).rg;
}

#endif
