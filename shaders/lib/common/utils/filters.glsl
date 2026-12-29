// 通用采样与滤波工具（显式传参，不依赖 uniforms）
// 可选依赖：constants.glsl（RCAS_DENOISE，仅影响 rcasLobe 去噪分支）
#ifndef LIB_SAMPLING_GLSL
#define LIB_SAMPLING_GLSL

// smoothstep 加权双线性采样（Inigo Quilez），单次采样近似双三次插值
//
// The MIT License
// Copyright © 2013 Inigo Quilez
// https://www.youtube.com/c/InigoQuilez
// https://iquilezles.org/
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.
vec3 textureNice(sampler2D src, vec2 uv) {
    vec2 resolution = vec2(textureSize(src, 0));
    uv = uv * resolution + 0.5;
    vec2 iuv = floor(uv);
    vec2 fuv = fract(uv);
    uv = iuv + fuv * fuv * (3.0 - 2.0 * fuv);
    uv = (uv - 0.5) / resolution;
    return texture(src, uv).rgb;
}

// 4-tap 对角盒/tent 滤波核（显式 LOD 0，clampRect 钳回源区域边界）
vec3 tentFilter4(sampler2D src, vec2 center, vec2 tapStep, vec4 clampRect) {
    vec3 result = vec3(0.0);
    result += textureLod(src, clamp(center + tapStep * vec2(-1.0, -1.0), clampRect.xy, clampRect.zw), 0.0).rgb;
    result += textureLod(src, clamp(center + tapStep * vec2( 1.0, -1.0), clampRect.xy, clampRect.zw), 0.0).rgb;
    result += textureLod(src, clamp(center + tapStep * vec2(-1.0,  1.0), clampRect.xy, clampRect.zw), 0.0).rgb;
    result += textureLod(src, clamp(center + tapStep * vec2( 1.0,  1.0), clampRect.xy, clampRect.zw), 0.0).rgb;
    return result * 0.25;
}

// 9-tap 3x3 tent 上采样核（显式 LOD 0），权重 (1,2,1; 2,4,2; 1,2,1) / 16
vec3 tentFilter9(sampler2D src, vec2 center, vec2 tapStep, vec4 clampRect) {
    vec4 d = tapStep.xyxy * vec4(1.0, 1.0, -1.0, 0.0);
    vec3 result  = textureLod(src, clamp(center - d.xy, clampRect.xy, clampRect.zw), 0.0).rgb;
    result      += textureLod(src, clamp(center - d.wy, clampRect.xy, clampRect.zw), 0.0).rgb * 2.0;
    result      += textureLod(src, clamp(center - d.zy, clampRect.xy, clampRect.zw), 0.0).rgb;
    result      += textureLod(src, clamp(center + d.zw, clampRect.xy, clampRect.zw), 0.0).rgb * 2.0;
    result      += textureLod(src, clamp(center,        clampRect.xy, clampRect.zw), 0.0).rgb * 4.0;
    result      += textureLod(src, clamp(center + d.xw, clampRect.xy, clampRect.zw), 0.0).rgb * 2.0;
    result      += textureLod(src, clamp(center + d.zy, clampRect.xy, clampRect.zw), 0.0).rgb;
    result      += textureLod(src, clamp(center + d.wy, clampRect.xy, clampRect.zw), 0.0).rgb * 2.0;
    result      += textureLod(src, clamp(center + d.xy, clampRect.xy, clampRect.zw), 0.0).rgb;
    return result * (1.0 / 16.0);
}

// 13-tap 能量守恒下采样核（COD: Advanced Warfare 布局，步长取 1.0 源纹素）
const vec2  downsample13Offsets[13] = vec2[13](
    vec2(-2.0,  2.0), vec2(0.0,  2.0), vec2( 2.0,  2.0),
    vec2(-2.0,  0.0), vec2(0.0,  0.0), vec2( 2.0,  0.0),
    vec2(-2.0, -2.0), vec2(0.0, -2.0), vec2( 2.0, -2.0),
    vec2(-1.0,  1.0), vec2(1.0,  1.0), vec2(-1.0, -1.0), vec2(1.0, -1.0)
);
const float downsample13Weights[13] = float[13](
    0.03125, 0.0625, 0.03125,
    0.0625,  0.125,  0.0625,
    0.03125, 0.0625, 0.03125,
    0.125,   0.125,  0.125,  0.125
);

vec3 downsample13Tap(sampler2D src, vec2 center, vec2 tapStep, vec4 clampRect) {
    vec3 result = vec3(0.0);
    for (int i = 0; i < 13; i++) {
        vec2 uv = clamp(center + tapStep * downsample13Offsets[i], clampRect.xy, clampRect.zw);
        result += textureLod(src, uv, 0.0).rgb * downsample13Weights[i];
    }
    return result;
}

// 5-tap 锐化 Catmull-Rom 重采样，同步插值 rgba 全通道（sharpenAmount: 0 标准 ~ 1 最锐）
vec4 catmullRom5(sampler2D src, vec2 uv, vec2 texSize, float sharpenAmount) {
    vec2 position = uv * texSize;
    vec2 centerPosition = floor(position - 0.5) + 0.5;
    vec2 f = position - centerPosition;
    vec2 f2 = f * f;
    vec2 f3 = f2 * f;

    float c = sharpenAmount; // 勿改 const：参数初始化 const 在部分驱动报错
    vec2 w0 =        -c  * f3 +  2.0 * c         * f2 - c * f;
    vec2 w1 =  (2.0 - c) * f3 - (3.0 - c)        * f2         + 1.0;
    vec2 w2 = -(2.0 - c) * f3 + (3.0 -  2.0 * c) * f2 + c * f;
    vec2 w3 =         c  * f3 -                 c * f2;

    vec2 w12 = w1 + w2;
    vec2 tc12 = (centerPosition + w2 / w12) / texSize;
    vec2 tc0 = (centerPosition - 1.0) / texSize;
    vec2 tc3 = (centerPosition + 2.0) / texSize;

    vec4 result = vec4(0.0);
    float weightSum = 0.0;

    result += textureLod(src, vec2(tc12.x, tc0.y), 0.0) * (w12.x * w0.y);
    weightSum += w12.x * w0.y;
    result += textureLod(src, vec2(tc0.x,  tc12.y), 0.0) * (w0.x * w12.y);
    weightSum += w0.x * w12.y;
    result += textureLod(src, vec2(tc12.x, tc12.y), 0.0) * (w12.x * w12.y);
    weightSum += w12.x * w12.y;
    result += textureLod(src, vec2(tc3.x,  tc12.y), 0.0) * (w3.x * w12.y);
    weightSum += w3.x * w12.y;
    result += textureLod(src, vec2(tc12.x, tc3.y), 0.0) * (w12.x * w3.y);
    weightSum += w12.x * w3.y;

    return result / weightSum;
}

// 5-tap 锐化 Catmull-Rom 重采样（仅 RGB 通道，antiRingRange 控制极端高对比抗振铃钳制区间并输出亮度跨度）
vec3 catmullRom5Rgb(sampler2D src, vec2 uv, vec2 texSize, vec2 invSize, float sharpenAmount,
                    vec2 antiRingRange, out float outLumaSpan) {
    vec2 position = uv * texSize;
    // 亚像素零偏移（静止视角或精确落于任一纹素中心，免疫 ±1 ULP 舍入跨格）时 w0 = w3 = 0，直接 1-tap 跳过 4 次外侧采样
    vec2 fDist = position - (floor(position) + 0.5);
    if (dot(fDist, fDist) < 1e-5) {
        outLumaSpan = 0.0;
        return textureLod(src, uv, 0.0).rgb;
    }

    vec2 centerPosition = floor(position - 0.5) + 0.5;
    vec2 f = position - centerPosition;
    vec2 f1 = f - 1.0;

    // 恒等式化简：w0 = -c*f*(f-1)^2, w3 = c*f^2*(f-1), w12 = w1+w2 = 1 - c*f*(f-1)
    float c = sharpenAmount; // 勿改 const：参数初始化 const 在部分驱动报错
    vec2 cf = c * f;
    vec2 w0  = -cf * f1 * f1;
    vec2 w3  =  cf * f * f1;
    vec2 w12 = 1.0 - cf * f1;
    vec2 w2  = (-(2.0 - c) * f + (3.0 - 2.0 * c)) * (f * f) + cf;

    vec2 tc12 = (centerPosition + w2 / w12) * invSize;
    vec2 tc0  = (centerPosition - 1.0) * invSize;
    vec2 tc3  = (centerPosition + 2.0) * invSize;

    vec3 s0 = textureLod(src, vec2(tc12.x, tc0.y),  0.0).rgb;
    vec3 s1 = textureLod(src, vec2(tc0.x,  tc12.y), 0.0).rgb;
    vec3 s2 = textureLod(src, vec2(tc12.x, tc12.y), 0.0).rgb;
    vec3 s3 = textureLod(src, vec2(tc3.x,  tc12.y), 0.0).rgb;
    vec3 s4 = textureLod(src, vec2(tc12.x, tc3.y),  0.0).rgb;

    vec3 result = s0 * (w12.x * w0.y)
                + s1 * (w0.x  * w12.y)
                + s2 * (w12.x * w12.y)
                + s3 * (w3.x  * w12.y)
                + s4 * (w12.x * w3.y);
    float weightSum = w12.x + w12.y - w12.x * w12.y;

    vec3 sharpened = result / weightSum;
    // 先在标量亮度域计算 5-tap 跨度，仅在超过抗振铃起点时才执行 RGB 极值盒钳制，常规区域省去 30 次 FMNMX
    float l0 = s0.r * 0.25 + s0.g * 0.5 + s0.b * 0.25;
    float l1 = s1.r * 0.25 + s1.g * 0.5 + s1.b * 0.25;
    float l2 = s2.r * 0.25 + s2.g * 0.5 + s2.b * 0.25;
    float l3 = s3.r * 0.25 + s3.g * 0.5 + s3.b * 0.25;
    float l4 = s4.r * 0.25 + s4.g * 0.5 + s4.b * 0.25;
    outLumaSpan = max(l2, max(max(l0, l1), max(l3, l4)))
                - min(l2, min(min(l0, l1), min(l3, l4)));
    if (outLumaSpan > antiRingRange.x) {
        vec3 tapLo = min(s2, min(min(s0, s1), min(s3, s4)));
        vec3 tapHi = max(s2, max(max(s0, s1), max(s3, s4)));
        float antiRing = smoothstep(antiRingRange.x, antiRingRange.y, outLumaSpan);
        sharpened = mix(sharpened, clamp(sharpened, tapLo, tapHi), antiRing);
    }
    return sharpened;
}

// RCAS 自适应锐化增益（AMD FidelityFX FSR1）：b/d/e/f/h 为 [0,1] 感知域上/左/中/右/下邻域
// 返回线性组合系数 lobe，调用方按 (lobe*(b+d+f+h) + e) / (4*lobe + 1) 合成
//
// MIT License
//
// Copyright (c) 2023 Advanced Micro Devices, Inc. All rights reserved.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.
float rcasLobe(vec3 b, vec3 d, vec3 e, vec3 f, vec3 h, float sharpnessStops) {
    const float rcasLimit = 0.25 - 1.0 / 16.0;
    float sharpness = exp2(-sharpnessStops);

    float bL = b.b * 0.5 + (b.r * 0.5 + b.g);
    float dL = d.b * 0.5 + (d.r * 0.5 + d.g);
    float eL = e.b * 0.5 + (e.r * 0.5 + e.g);
    float fL = f.b * 0.5 + (f.r * 0.5 + f.g);
    float hL = h.b * 0.5 + (h.r * 0.5 + h.g);

#ifdef RCAS_DENOISE
    float nz = 0.25 * (bL + dL + fL + hL) - eL;
    float maxL = max(max(max(bL, dL), max(eL, fL)), hL);
    float minL = min(min(min(bL, dL), min(eL, fL)), hL);
    nz = clamp(abs(nz) / max(maxL - minL, 1e-6), 0.0, 1.0);
    nz = -0.5 * nz + 1.0;
#endif

    vec3 mn4 = min(min(b, d), min(f, h));
    vec3 mx4 = max(max(b, d), max(f, h));

    float lowerLimiterMultiplier = clamp(eL / max(min(min(min(bL, dL), fL), hL), 1e-6), 0.0, 1.0);
    vec3 hitMin = mn4 / max(4.0 * mx4, vec3(1e-6)) * lowerLimiterMultiplier;
    vec3 hitMax = (vec3(1.0) - mx4) / min(4.0 * mn4 - vec3(4.0), vec3(-1e-6));

    vec3 lobeRgb = max(-hitMin, hitMax);
    float lobe = max(-rcasLimit, min(max(max(lobeRgb.r, lobeRgb.g), lobeRgb.b), 0.0)) * sharpness;

#ifdef RCAS_DENOISE
    lobe *= nz;
#endif

    return lobe;
}

#endif
