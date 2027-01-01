// 噪声、抖动与 TAA/超分视角抖动工具
// 依赖：constants.glsl（GOLDEN_RATIO / TAA_JITTER_* / EFFECTIVE_RENDER_SCALE）、
//   uniforms.glsl（frameCounter / viewWidth / viewHeight / SR*）
#ifndef LIB_NOISE_GLSL
#define LIB_NOISE_GLSL

// ---- 抖动与有序噪声 ----

// 2x2 Bayer 有序抖动基矩阵，下方宏递归扩展至 64x64
float bayer2(vec2 a) {
    a = floor(a);
    return fract(dot(a, vec2(0.5, a.y * 0.75)));
}

#define bayer4(a)  (bayer2(0.5 * (a)) * 0.25 + bayer2(a))
#define bayer8(a)  (bayer4(0.5 * (a)) * 0.25 + bayer2(a))
#define bayer16(a) (bayer8(0.5 * (a)) * 0.25 + bayer2(a))
#define bayer32(a) (bayer16(0.5 * (a)) * 0.25 + bayer2(a))
#define bayer64(a) (bayer32(0.5 * (a)) * 0.25 + bayer2(a))

// 64 帧黄金比例相位步进的时域 Bayer 噪声，保持单帧低频以兼容 TAA
float temporalBayer64(vec2 pixelPos) {
    return fract(bayer64(pixelPos) + float(frameCounter % 64) * GOLDEN_RATIO);
}

// Interleaved Gradient Noise，单帧高频分布，用于末级 8-bit 去色带与体积光蓝噪抖动
float interleavedGradientNoise(vec2 pixelPos) {
    return fract(52.9829189 * fract(dot(pixelPos, vec2(0.06711056, 0.00583715))));
}

// 256 帧黄金比例 R1 低差异时域 IGN 蓝噪：单帧无 2x2 格点谐波，多帧以最小间隔均匀覆盖 [0, 1) 全区间
float temporalIGN(vec2 pixelPos) {
    return fract(interleavedGradientNoise(pixelPos) + float(frameCounter & 255) * GOLDEN_RATIO);
}

// 对称三角分布 [-1, 1] 屏幕抖动（TPDF），消除 sRGB 量化环
float triangularDither(vec2 pixelPos) {
    float orig = interleavedGradientNoise(pixelPos) * 2.0 - 1.0;
    return sign(orig) * (1.0 - sqrt(max(1.0 - abs(orig), 0.0)));
}

// ---- 哈希与 Simplex 噪声 ----
// rand2 / hash13 / hash33 源自 "Hash without Sine"，输入坐标须控制在 ~1e4 量级内
//
// MIT License
//
// Copyright (c) 2014 David Hoskins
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

vec2 rand2(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.xx + p3.yz) * p3.zy);
}

// simplex 梯度向量 [-1, 1]
vec2 hash22(vec2 p) {
    return -1.0 + 2.0 * rand2(p);
}

float hash13(vec3 p3) {
    p3 = fract(p3 * 0.1031);
    p3 += dot(p3, p3.zyx + 31.32);
    return fract((p3.x + p3.y) * p3.z);
}

vec3 hash33(vec3 p3) {
    p3 = fract(p3 * vec3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yxz + 33.33);
    return fract((p3.xxy + p3.yxx) * p3.zyx);
}

// 2D 解析 Simplex 噪声，输出 [-1, 1]
float simplex2d(vec2 p) {
    const float K1 = 0.366025404;
    const float K2 = 0.211324865;

    vec2 i = floor(p + (p.x + p.y) * K1);
    vec2 a = p - (i - (i.x + i.y) * K2);
    vec2 o = (a.x < a.y) ? vec2(0.0, 1.0) : vec2(1.0, 0.0);
    vec2 b = a - o + K2;
    vec2 c = a - 1.0 + 2.0 * K2;
    vec3 h = max(0.5 - vec3(dot(a, a), dot(b, b), dot(c, c)), 0.0);
    vec3 n = h * h * h * h * vec3(dot(a, hash22(i)), dot(b, hash22(i + o)), dot(c, hash22(i + 1.0)));
    return dot(vec3(70.0), n);
}

// ---- TAA / 超分抖动与子区域映射 ----

// 当前帧抖动偏移（渲染像素域 [-0.5, 0.5]），SR 接管时使用 SRJitterOffset
vec2 taaJitterSample() {
#ifdef SR_UPSCALE
    return SRJitterOffset;
#elif defined(TAAU)
    return TAA_JITTER_SAMPLES[frameCounter & 15] * TAA_JITTER_SCALE;
#else
    return TAA_JITTER_SAMPLES[frameCounter & 7] * TAA_JITTER_SCALE;
#endif
}

// 上一帧抖动偏移（渲染像素域 [-0.5, 0.5]，供抖动网格历史重投影对齐；SR 无上帧抖动 uniform 返回 0）
vec2 taaPrevJitterSample() {
#ifdef SR_UPSCALE
    return vec2(0.0);
#elif defined(TAAU)
    return TAA_JITTER_SAMPLES[(frameCounter - 1) & 15] * TAA_JITTER_SCALE;
#else
    return TAA_JITTER_SAMPLES[(frameCounter - 1) & 7] * TAA_JITTER_SCALE;
#endif
}

// 实际渲染区域像素尺寸与占比（SR 视口为整数截断，须以实际尺寸为准）
vec2 renderRegionSize() {
#ifdef SR_UPSCALE
    return max(SRScaledViewportSize, vec2(1.0));
#elif defined(TAAU) && defined(VOXY)
    // Voxy 按整数视口光栅化，原版几何和全屏子区域须落在同一像素网格。
    return max(floor(vec2(viewWidth, viewHeight) * EFFECTIVE_RENDER_SCALE), vec2(1.0));
#elif defined(TAAU)
    return vec2(viewWidth, viewHeight) * EFFECTIVE_RENDER_SCALE;
#else
    return vec2(viewWidth, viewHeight);
#endif
}

vec2 renderRegionScale() {
#if defined(SR_UPSCALE) || (defined(TAAU) && defined(VOXY))
    return renderRegionSize() / vec2(viewWidth, viewHeight);
#elif defined(TAAU)
    return vec2(EFFECTIVE_RENDER_SCALE);
#else
    return vec2(1.0);
#endif
}

// 当前帧抖动偏移（全屏 UV 域）
vec2 taaJitterUV() {
    return taaJitterSample() / vec2(viewWidth, viewHeight);
}

// 裁剪空间注入：先缩进左下渲染子区域，再在完整缓冲域叠加抖动
vec4 applyTAAJitter(vec4 clipPos) {
#if defined(TAAU) || defined(SR_UPSCALE)
    vec2 regionScale = renderRegionScale();
    clipPos.xy = clipPos.xy * regionScale + (regionScale - 1.0) * clipPos.w;
#endif
    clipPos.xy += taaJitterSample() * (2.0 / vec2(viewWidth, viewHeight)) * clipPos.w;
    return clipPos;
}

// 无抖动全视场 UV -> 缓冲 UV
vec2 applyJitter(vec2 uv) {
#if defined(TAAU) || defined(SR_UPSCALE)
    uv *= renderRegionScale();
#endif
    return uv + taaJitterUV();
}

// 缓冲 UV -> 无抖动全视场 UV（传入预计算 jitterUv 以避免每像素查表）
vec2 applyInverseJitter(vec2 uv, vec2 jitterUv) {
#if defined(TAAU) || defined(SR_UPSCALE)
    return (uv - jitterUv) / renderRegionScale();
#else
    return uv - jitterUv;
#endif
}

vec2 applyInverseJitter(vec2 uv) {
    return applyInverseJitter(uv, taaJitterUV());
}

// 子区域外片元剔除：须置于屏幕导数计算之后、纹理采样之前（+1 纹素容差防边界误杀）
#ifdef STAGE_FRAGMENT
bool outsideRenderRegion() {
#if defined(TAAU) || defined(SR_UPSCALE)
    vec2 limit = ceil(renderRegionSize()) + 1.0;
    return any(greaterThan(gl_FragCoord.xy, limit)) || any(lessThan(gl_FragCoord.xy, vec2(-1.0)));
#else
    return false;
#endif
}
#endif

#endif
