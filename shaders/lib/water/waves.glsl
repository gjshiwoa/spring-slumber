// 水波高度场与世界空间差分法线（仅片段阶段）。
// 依赖：constants.glsl、uniforms.glsl；开启 WAVE_ROUGHNESS_MASK 时另需 utils/space.glsl。
//
// Upstream MIT License ("Very fast procedural ocean"):
// Copyright (c) 2017-2024 afl_ext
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
#ifndef LIB_WATER_WAVES_GLSL
#define LIB_WATER_WAVES_GLSL

#ifdef STAGE_FRAGMENT

// smoothstep 加权双线性噪声采样，消除原生双线性的菱形取向纹。
float waterNoiseTexel(vec2 uv) {
    vec2 t = uv * float(noiseTextureResolution) + 0.5;
    vec2 i = floor(t);
    vec2 f = t - i;
    f = f * f * (3.0 - 2.0 * f);
    return textureLod(noisetex, (i + f - 0.5) / float(noiseTextureResolution), 0.0).x;
}

// 从 2D 噪声纹理按 17 texel 偏移切层构造 3D 值噪声。
float waterNoise3D(vec3 p) {
    vec3 shifted = p + vec3(0.5);
    vec3 voxel = floor(shifted);
    vec3 f = shifted - voxel;
    vec2 uvLower = voxel.xy + voxel.z * vec2(17.0) + f.xy;
    vec2 uvUpper = uvLower + vec2(17.0);
    float lo = waterNoiseTexel((uvLower + vec2(0.5)) / float(noiseTextureResolution));
    float hi = waterNoiseTexel((uvUpper + vec2(0.5)) / float(noiseTextureResolution));
    return mix(lo, hi, f.z);
}

const mat3 WAVE1_M3 = mat3( 0.00,  0.80,  0.60,
                           -0.80,  0.36, -0.48,
                           -0.60, -0.48,  0.64 );

// 双 octave 3D fbm，按像素足迹衰减未解析的高频细节并保持均值。
float waterFbm(vec3 p, float footprint) {
    float f = 0.0;
    f += 0.5000 * waterNoise3D(p);
    p = WAVE1_M3 * p * 2.02;
    float detailWeight = 1.0 - smoothstep(WAVE_FILTER_LOW, WAVE_FILTER_HIGH, footprint * 2.02);
    f += 0.2500 * mix(0.5, waterNoise3D(p), detailWeight);
    p = WAVE1_M3 * p * 2.03;
    return f / 0.75;
}

const mat2 WAVE_ROT_A = mat2( 0.7316889,  0.6816388, -0.6816388, 0.7316889);
const mat2 WAVE_ROT_B = mat2( 0.9553365,  0.2955202, -0.2955202, 0.9553365);

#ifdef WAVE_ROUGHNESS_MASK
// 低频双层慢漂移粗糙度遮罩，用于调制波团疏密。
float waterWaveRoughnessMask(vec2 pos) {
    float tM = frameTimeCounter * WAVE_SPEED * 0.06;
    vec2 mp0 = pos * 0.018 + vec2(tM, tM * 0.7);
    vec2 mp1 = pos * 0.045 - vec2(tM * 0.5, tM * 0.9) + vec2(53.1, 11.7);
    float m0 = waterNoiseTexel(mp0 / float(noiseTextureResolution));
    float m1 = waterNoiseTexel(mp1 / float(noiseTextureResolution));
    float mask = mix(m0, m1, 0.33);
    return remapSaturate(mask, 0.25, 0.75, 0.33, 1.0);
}
#endif

// 双层旋转拉伸 fbm 混合原始波高（范围约 [0, 1]）。
float waterWaveHeightRaw(vec2 pos, float footprint) {
    float t = frameTimeCounter * WAVE_SPEED * 3.0;

    vec2 pA = WAVE_ROT_A * (pos * 0.35);
    pA.y *= 4.0;
    float tA = t * 0.3;
    pA -= vec2(0.0, tA);
    float hA = waterFbm(vec3(pA, tA * 0.5), footprint * 1.4);

    vec2 pB = WAVE_ROT_B * (pos * 0.4);
    pB.y *= 4.0;
    float tB = t * 0.35;
    pB -= vec2(0.0, tB);
    float hB = waterFbm(vec3(pB, tB * 0.5), footprint * 1.6);

    return mix(hA, hB, 0.33);
}

// 世界坐标锚定并按幅值混入平水基准（1.0）的滤波波高。
float waterWaveHeightFiltered(vec2 worldXz, float amplitude, float footprint) {
    float waveHeight = waterWaveHeightRaw(worldXz * WAVE_FREQUENCY, footprint * WAVE_FREQUENCY);
    return clamp(mix(1.0, waveHeight, amplitude), 0.0, 1.0);
}

float waterWaveHeight(vec2 worldXz, float amplitude) {
    return waterWaveHeightFiltered(worldXz, amplitude, 0.0);
}

// 世界空间三点高度差分求波面法线，差分步长随像素足迹自适应限幅。
vec3 waterWaveNormalW(vec2 worldXz, float amplitude, float footprint) {
    float normalStep = clamp(footprint * WAVE_FILTER_NORMAL_SCALE, WAVE_NORMAL_EPS, WAVE_FILTER_NORMAL_MAX);
    float hC = waterWaveHeightFiltered(worldXz, amplitude, footprint);
    float hX = waterWaveHeightFiltered(worldXz + vec2(normalStep, 0.0), amplitude, footprint);
    float hZ = waterWaveHeightFiltered(worldXz + vec2(0.0, normalStep), amplitude, footprint);
    vec3 n = normalize(cross(vec3(0.0, hZ - hC, normalStep),
                             vec3(normalStep, hX - hC, 0.0)));
    return n.y < 0.0 ? -n : n;
}

#endif

#endif
