// 最终合成输出 pass（final → 屏幕）：线性域叠加 bloom 与曝光，经 RCAS 锐化、色彩滤镜、
// tonemap 与 sRGB 转换（含 1-LSB 三角抖动）输出至屏幕（全管线唯一离开线性空间之处）。
// SR 超分启用时编译剔除 RCAS 以避免双重锐化。

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/filters.glsl"
#include "/lib/common/utils/color.glsl"
#include "/lib/post/bloom.glsl"
#include "/lib/post/tonemap.glsl"
#include "/lib/post/exposure.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/common/utils/noise.glsl"
#include "/lib/lighting/ambient.glsl"
#include "/program/fullscreen_vsh.glsl"

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

/* DRAWBUFFERS:0 */

// 通用全屏 vsh 传入的帧数据
in vec2 vTexCoord;
in float vExposure;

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
    // 线性域采样 bloom（5-tap 锐化共享，水下按倍率增强）
    float bloomStrength = BLOOM_STRENGTH * (isEyeInWater == 1 ? BLOOM_UW_STRENGTH_MULT : 1.0);
    vec3 bloom = getBloom(vTexCoord) * bloomStrength;

    // 中心像素线性直通值（无 RCAS 或天空像素共用）
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    vec3 color = (texelFetch(colortex6, pixel, 0).rgb + bloom) * vExposure;

#if defined(RCAS) && !defined(SR_UPSCALE)
    // 以 colortex3.a 深度跳过天空像素；Reinhard 代理域统计 lobe 增益，线性域组合输出
    if (texelFetch(colortex3, pixel, 0).a < TAA_DEPTH_SENTINEL * 0.999) {
        ivec2 sizeMax = textureSize(colortex6, 0) - ivec2(1);
        const ivec2 rcasNeighborOffsets[4] = ivec2[4](
            ivec2( 0, -1), ivec2(-1,  0), ivec2( 1, 0), ivec2( 0,  1));
        vec3 neighborLinear[4];
        vec3 neighborPerceptual[4];
        for (int i = 0; i < 4; i++) {
            vec3 tap = texelFetch(colortex6, clamp(pixel + rcasNeighborOffsets[i], ivec2(0), sizeMax), 0).rgb;
            tap = (tap + bloom) * vExposure;
            neighborLinear[i] = tap;
            neighborPerceptual[i] = tap / (tap + RCAS_SURROGATE_K);
        }
        vec3 centerPerceptual = color / (color + RCAS_SURROGATE_K);

        float lobe = rcasLobe(neighborPerceptual[0], neighborPerceptual[1], centerPerceptual, neighborPerceptual[2], neighborPerceptual[3], RCAS_SHARPNESS);
        color = (lobe * (neighborLinear[0] + neighborLinear[1] + neighborLinear[2] + neighborLinear[3]) + color) / (4.0 * lobe + 1.0);
    }
#endif

    // 线性域色彩滤镜（亮度 / 对比度 / 饱和度），三值 1.0 时逐位直通
    color *= COLOR_BRIGHTNESS;
    color = mix(vec3(COLOR_CONTRAST_PIVOT), color, COLOR_CONTRAST);
    color = mix(vec3(rgbToLuma(color)), color, COLOR_SATURATION);

    // Tonemap + sRGB 转换，施加 1-LSB 三角分布抖动以消除 8-bit 量化色带
    vec3 srgb = linearToSrgb(applyTonemap(color));
    srgb = clamp(srgb + triangularDither(gl_FragCoord.xy) / 255.0, 0.0, 1.0);
    outColor = vec4(srgb, 1.0);
}

#endif
