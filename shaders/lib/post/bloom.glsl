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

// colortex7 跨帧保值区域右上角（云天空盒、sky-view LUT 与可选 aerial LUT）。
vec2 bloomMiscRectMax() {
    vec2 miscSize = vec2(textureSize(colortex7, 0));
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

// 计算第 k 级 tile 的上采样合并：本级加权内容 + 上一级 9-tap tent 放大。
vec3 bloomUpsampleTile(int k, vec2 tileLocal, ivec2 pixel) {
    vec4 srcRect = bloomTileRect(k + 1);
    vec2 bufTexel = 1.0 / vec2(textureSize(colortex1, 0));
    vec2 srcCenter = srcRect.xy + tileLocal * srcRect.zw;
    vec4 clampRect = vec4(srcRect.xy + bufTexel * 0.5, srcRect.xy + srcRect.zw - bufTexel * 0.5);
    vec3 coarse = tentFilter9(colortex1, srcCenter, BLOOM_UPSAMPLE_RADIUS * bufTexel, clampRect);
    if (k == BLOOM_TILE_COUNT - 2) coarse *= BLOOM_WEIGHTS[BLOOM_TILE_COUNT - 1];
    vec3 fine = texelFetch(colortex1, pixel, 0).rgb;
    return fine * BLOOM_WEIGHTS[k] + coarse;
}

// 合并入口：tile0 已在 composite14 经 9-tap tent 放大平滑，全分辨率单次硬件双线性采样并除以权重和归一。
vec3 getBloom(vec2 screenUv) {
    vec2 bufSize = vec2(textureSize(colortex1, 0));
    vec2 invBufSize = 1.0 / bufSize;
    vec2 size0 = max(floor(bufSize * 0.25), vec2(1.0));
    vec2 halfTexel = 0.5 * invBufSize;
    vec2 rectMax = size0 * invBufSize;
    vec2 uv = clamp(screenUv * rectMax, halfTexel, rectMax - halfTexel);
    return textureLod(colortex1, uv, 0.0).rgb * (1.0 / BLOOM_WEIGHT_SUM);
}
#endif
