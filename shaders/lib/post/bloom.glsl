// Bloom 双链金字塔工具库：colortex1 图集布局、13-tap 下采样、9-tap 上采样回卷与合并。
// 依赖：constants.glsl、uniforms.glsl、utils/filters.glsl。
#ifndef LIB_BLOOM_GLSL
#define LIB_BLOOM_GLSL

const int BLOOM_TILE_COUNT = 6; // 金字塔级数：1/4 ~ 1/128

// 返回 tile k 的整数纹素矩形（xy 原点，zw 边长）：tile0 在左上 1/4，tile1~5 在其右侧纵向堆叠，间隔 4 texel。
vec4 bloomTilePixelRect(int k) {
    vec2 bufSize = vec2(textureSize(colortex1, 0));
    vec2 size0 = max(floor(bufSize * 0.25), vec2(1.0));
    if (k == 0) return vec4(0.0, 0.0, size0);

    float yOrigin = 0.0;
    for (int i = 1; i < k; i++) {
        yOrigin += max(floor(bufSize.y * exp2(-float(i + 2))), 1.0) + 4.0;
    }
    vec2 sizeK = max(floor(bufSize * exp2(-float(k + 2))), vec2(1.0));
    return vec4(size0.x + 4.0, yOrigin, sizeK);
}

// 返回 tile k 的缓冲归一化矩形（xy 原点，zw 边长）。
vec4 bloomTileRect(int k) {
    vec2 invBufSize = 1.0 / vec2(textureSize(colortex1, 0));
    return bloomTilePixelRect(k) * invBufSize.xyxy;
}

// Bloom 图集包围盒右上角（缓冲归一化）。
vec2 bloomTileRectMax() {
    vec2 rectMax = vec2(0.0);
    for (int k = 0; k < BLOOM_TILE_COUNT; k++) {
        vec4 rect = bloomTileRect(k);
        rectMax = max(rectMax, rect.xy + rect.zw);
    }
    return rectMax;
}

// colortex7 跨帧保值区域右上角（无大气维度仅含曝光与顺序标记；主世界含云天空盒、sky-view LUT 与可选 aerial LUT）。
vec2 bloomMiscRectMax() {
    vec2 miscSize = vec2(textureSize(colortex7, 0));
#ifdef DIM_NO_ATMOSPHERE
    return vec2(float(SKYVIEW_LUT_ORIGIN_X), 1.0) / miscSize;
#else
    vec2 skyboxMax = vec2(float(SKYBOX_LUT_SIZE)) / miscSize;
    vec2 skyViewMax = vec2(
        float(SKYVIEW_LUT_ORIGIN_X + SKYVIEW_LUT_W),
        float(2 * SKYVIEW_LUT_H)
    ) / miscSize;
    vec2 rectMax = max(skyboxMax, skyViewMax);
#ifdef AERIAL_PERSPECTIVE
    rectMax = max(rectMax, vec2(float(AERIAL_LUT_ORIGIN_X + AERIAL_LUT_W),
                                float(AERIAL_LUT_H * AERIAL_LUT_SLICES)) / miscSize);
#endif
    return rectMax;
#endif
}

#ifdef CLOUDS_2D
// colortex1 上云形状场的整数纹素矩形，贴底置于 Bloom 图集右侧 4 texel 处（y = 0，与 colortex7 杂项簇等高缩小联合包围盒）。
vec4 cloudFieldRect() {
    vec2 bufSize = vec2(textureSize(colortex1, 0));
    vec2 origin = vec2(ceil(bloomTileRectMax().x * bufSize.x) + 4.0, 0.0);
    return vec4(origin, vec2(CLOUDS_2D_FIELD_RES));
}
#endif

// 计算第 k 级 tile 的下采样：k = 0 从全分辨率 colortex6 跳降至 1/4，4-tap 对角双线性恰好等权覆盖 4x4=16 纹素；
// 其余 2x 逐级下采样沿用 13-tap 能量守恒核。
vec3 bloomDownsampleTile(int k, vec2 tileLocal) {
    if (k == 0) {
        vec2 srcTexel = 1.0 / vec2(viewWidth, viewHeight);
        vec4 clampRect = vec4(srcTexel * 0.5, 1.0 - srcTexel * 0.5);
        // 钳至 R11F_G11F_B10F 有限域，防高光极值溢出成 Inf。
        return clamp(tentFilter4(colortex6, tileLocal, BLOOM_BLUR_STEP * srcTexel, clampRect),
                     vec3(0.0), vec3(65000.0));
    }
    vec4 srcRect = bloomTileRect(k - 1);
    vec2 bufTexel = 1.0 / vec2(textureSize(colortex1, 0));
    vec2 srcCenter = srcRect.xy + tileLocal * srcRect.zw;
    vec4 clampRect = vec4(srcRect.xy + bufTexel * 0.5, srcRect.xy + srcRect.zw - bufTexel * 0.5);
    return downsample13Tap(colortex1, srcCenter, BLOOM_BLUR_STEP * bufTexel, clampRect);
}

// 计算第 k 级 tile 的上采样合并：本级内容与上一级 9-tap tent 放大逐级 mix，维持各级能量归一化。
vec3 bloomUpsampleTile(int k, vec2 tileLocal, ivec2 pixel) {
    vec4 srcRect = bloomTileRect(k + 1);
    vec2 bufTexel = 1.0 / vec2(textureSize(colortex1, 0));
    vec2 srcCenter = srcRect.xy + tileLocal * srcRect.zw;
    vec4 clampRect = vec4(srcRect.xy + bufTexel * 0.5, srcRect.xy + srcRect.zw - bufTexel * 0.5);
    vec3 coarse = tentFilter9(colortex1, srcCenter, BLOOM_UPSAMPLE_RADIUS * bufTexel, clampRect);
    vec3 fine = texelFetch(colortex1, pixel, 0).rgb;
    return mix(fine, coarse, BLOOM_UPSAMPLE_MIX[k]);
}

// 预计算 tile0 归一化采样参数（供 final 顶点阶段调用，免片元逐像素 textureSize 与除法）。
void bloomTile0UvParams(out vec2 rectMax, out vec4 clampRect) {
    vec2 bufSize = vec2(textureSize(colortex1, 0));
    vec2 invBufSize = 1.0 / bufSize;
    vec2 size0 = max(floor(bufSize * 0.25), vec2(1.0));
    vec2 halfTexel = 0.5 * invBufSize;
    rectMax = size0 * invBufSize;
    clampRect = vec4(halfTexel, rectMax - halfTexel);
}

// 合并入口：消费顶点预计算的 bloomUv / clampRect / bloomScale，全分辨率单次硬件双线性采样。
vec3 sampleBloomScaled(vec2 bloomUv, vec4 clampRect, float bloomScale) {
    vec2 uv = clamp(bloomUv, clampRect.xy, clampRect.zw);
    return textureLod(colortex1, uv, 0.0).rgb * bloomScale;
}
#endif
