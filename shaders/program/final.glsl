// 最终合成输出 pass（final → 屏幕）：线性域能量守恒混合 bloom 与曝光，经 RCAS 锐化、色彩滤镜、
// tonemap 与 sRGB 转换（含 1-LSB 三角抖动）输出至屏幕（全管线唯一离开线性空间之处）。
// SR 超分启用时编译剔除 RCAS 以避免双重锐化。

#include "/lib/common/globals/constants.glsl"
#if TONEMAP == 4
#define OPENDRT_LUT
#endif
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/filters.glsl"
#include "/lib/common/utils/color.glsl"
#include "/lib/post/bloom.glsl"
#if TONEMAP == 0 && AGX_LOOK == 1 && !defined(DIM_NO_ATMOSPHERE)
#include "/lib/atmosphere/atmosphere.glsl"
#endif
#include "/lib/post/tonemap.glsl"
#include "/lib/post/exposure.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/common/utils/noise.glsl"
#include "/lib/lighting/ambient.glsl"
#define FULLSCREEN_FINAL
#include "/program/fullscreen_vsh.glsl"

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

/* DRAWBUFFERS:0 */

// 旧版 OptiFine 初始化时会重置噪声开关，需在片元扫描时重新启用 texture.noise。
const int noiseTextureResolution = 512;

// 通用全屏 vsh 传入的帧数据
in vec2 vTexCoord;
in vec2 vBloomUv;
flat in vec4 vBloomClamp;
flat in float vSceneScale;
flat in float vBloomScale;
#if TONEMAP == 4 && OPENDRT_LOOK == 0 && !defined(DIM_NO_ATMOSPHERE)
flat in float vOpenDrtDawn;
#endif

layout(location = 0) out vec4 outColor;

void main() {
#if TAA_DEBUG_VIEW > 0 && !defined(SR_UPSCALE)
    // 直接输出原始 TAA 诊断值，跳过后续后处理
    float debugValue = texelFetch(colortex6, ivec2(gl_FragCoord.xy), 0).a;
#if TAA_DEBUG_VIEW == 1
    outColor = vec4(1.0 - debugValue, debugValue, 0.0, 1.0);
#else
    outColor = vec4(vec3(debugValue), 1.0);
#endif
    return;
#endif
    // 线性域采样 bloom（5-tap 锐化共享，尺度与钳制矩形已由顶点阶段预计算；vSceneScale + vBloomScale == vExposure）
    vec3 bloomExp = sampleBloomScaled(vBloomUv, vBloomClamp, vBloomScale);

    // 中心像素线性直通值（无 RCAS 或天空像素共用）；alpha 为 TAA 写入的非天空标记
    vec4 centerSample = textureLod(colortex6, vTexCoord, 0.0);
    vec3 color = centerSample.rgb * vSceneScale + bloomExp;

#if defined(RCAS) && !defined(SR_UPSCALE)
    // 以 colortex6.a 跳过天空像素（免读 colortex3）；textureLodOffset 复用硬件 CLAMP_TO_EDGE 免去逐像素整数钳制；
    // 在最大分量 Reinhard 代理域统一统计并组合 RCAS，严格落入 [0,1) 且可精确解析求逆
    if (centerSample.a > 0.5) {
        vec3 t0 = max(textureLodOffset(colortex6, vTexCoord, 0.0, ivec2( 0, -1)).rgb * vSceneScale + bloomExp, vec3(0.0));
        vec3 t1 = max(textureLodOffset(colortex6, vTexCoord, 0.0, ivec2(-1,  0)).rgb * vSceneScale + bloomExp, vec3(0.0));
        vec3 t2 = max(textureLodOffset(colortex6, vTexCoord, 0.0, ivec2( 1,  0)).rgb * vSceneScale + bloomExp, vec3(0.0));
        vec3 t3 = max(textureLodOffset(colortex6, vTexCoord, 0.0, ivec2( 0,  1)).rgb * vSceneScale + bloomExp, vec3(0.0));

        vec3 n0 = t0 * (1.0 / (max(t0.r, max(t0.g, t0.b)) + RCAS_SURROGATE_K));
        vec3 n1 = t1 * (1.0 / (max(t1.r, max(t1.g, t1.b)) + RCAS_SURROGATE_K));
        vec3 n2 = t2 * (1.0 / (max(t2.r, max(t2.g, t2.b)) + RCAS_SURROGATE_K));
        vec3 n3 = t3 * (1.0 / (max(t3.r, max(t3.g, t3.b)) + RCAS_SURROGATE_K));

        vec3 safeColor = max(color, vec3(0.0));
        vec3 centerPerceptual = safeColor * (1.0 / (max(safeColor.r, max(safeColor.g, safeColor.b)) + RCAS_SURROGATE_K));

        float lobe = rcasLobe(n0, n1, centerPerceptual, n2, n3, RCAS_SHARPNESS);
        if (lobe < 0.0) {
            vec3 sharpened = (lobe * (n0 + n1 + n2 + n3) + centerPerceptual) / (4.0 * lobe + 1.0);
            sharpened = clamp(sharpened, vec3(0.0), vec3(1.0 - 1e-5));
            float peak = max(sharpened.r, max(sharpened.g, sharpened.b));
            color = sharpened * (RCAS_SURROGATE_K / max(1.0 - peak, 1e-5));
        }
    }
#endif

    // 线性域色彩滤镜（亮度 / 对比度 / 饱和度），默认值 1.0 时编译期跳过
    if (COLOR_BRIGHTNESS != 1.0) color *= COLOR_BRIGHTNESS;
    if (COLOR_CONTRAST != 1.0)   color = mix(vec3(COLOR_CONTRAST_PIVOT), color, COLOR_CONTRAST);
    if (COLOR_SATURATION != 1.0) color = mix(vec3(rgbToLuma(color)), color, COLOR_SATURATION);

    // Tonemap + sRGB 转换（OpenDRT 非晨昏直出 LUT 免 pow），施加 1-LSB 三角分布抖动消除 8-bit 色带
#if TONEMAP == 4 && OPENDRT_LOOK == 0 && !defined(DIM_NO_ATMOSPHERE)
    vec3 srgb = applyTonemapToSrgb(color, vOpenDrtDawn);
#else
    vec3 srgb = applyTonemapToSrgb(color, 0.0);
#endif
    srgb = clamp(srgb + triangularDither(gl_FragCoord.xy) / 255.0, 0.0, 1.0);
    outColor = vec4(srgb, 1.0);
}

#endif
