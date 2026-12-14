// 材质贴图采样：子区域渲染时按输出分辨率足迹选择 mip
// 依赖：constants.glsl（TAAU / SR_UPSCALE / EFFECTIVE_RENDER_SCALE）
#ifndef LIB_MATERIAL_TEXTURE_GLSL
#define LIB_MATERIAL_TEXTURE_GLSL

#ifdef STAGE_FRAGMENT
// 导数须在 discard 前求好传入；不要缩放传给 calculateTBN 的原始导数
vec4 sampleMaterialTexture(sampler2D tex, vec2 texCoord, vec2 duv1, vec2 duv2) {
#if defined(TAAU) || defined(SR_UPSCALE)
    // 抵消低分辨率渲染对 UV 导数的放大，等效 mip bias = log2(scale)
    duv1 *= EFFECTIVE_RENDER_SCALE;
    duv2 *= EFFECTIVE_RENDER_SCALE;
#endif
    return textureGrad(tex, texCoord, duv1, duv2);
}
#endif

#endif
