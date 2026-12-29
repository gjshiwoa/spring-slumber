// 材质贴图采样：子区域渲染时按输出分辨率足迹选择 mip
// 依赖：constants.glsl（TAAU / SR_UPSCALE / EFFECTIVE_RENDER_SCALE）
#ifndef LIB_MATERIAL_TEXTURE_GLSL
#define LIB_MATERIAL_TEXTURE_GLSL

#ifdef STAGE_FRAGMENT
// 一致控制流首选（solid 全路径与 cutout discard 前）：用隐式导数 + 标量 LOD 偏移替代 textureGrad，
// 与 duv*S 数学等价且免除 TXD 显式导数指令节流（TEXTHR）与额外寄存器占用。
vec4 sampleMaterialTexture(sampler2D samplerTex, vec2 texCoord) {
#if defined(TAAU) || defined(SR_UPSCALE)
    return texture(samplerTex, texCoord, log2(EFFECTIVE_RENDER_SCALE));
#else
    return texture(samplerTex, texCoord);
#endif
}

// 非一致控制流回退（cutout discard 后采样 normals/specular）：消费预求屏幕导数以严格满足 GLSL 规范。
// 导数须在 discard 前求好传入；不要缩放传给 calculateTBN 的原始导数。
vec4 sampleMaterialTexture(sampler2D samplerTex, vec2 texCoord, vec2 duv1, vec2 duv2) {
#if defined(TAAU) || defined(SR_UPSCALE)
    // 抵消低分辨率渲染对 UV 导数的放大，等效 mip bias = log2(scale)
    duv1 *= EFFECTIVE_RENDER_SCALE;
    duv2 *= EFFECTIVE_RENDER_SCALE;
#endif
    return textureGrad(samplerTex, texCoord, duv1, duv2);
}
#endif

#endif
