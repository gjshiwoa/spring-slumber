// Bloom 下采样 pass（入口定义 BLOOM_LEVEL = 0~5），按级写入 colortex1 图集。
// 低级 tile 复制回写以免疫 main/alt 翻转，当前级从上一级或 colortex6 做 13-tap 下采样。

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/pipeline/varying_io.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/filters.glsl"
#include "/lib/post/bloom.glsl"

VARYING vec2 vTexCoord;
flat VARYING vec4 vTargetRectPx;
#if BLOOM_LEVEL > 0
flat VARYING vec2 vTile0Size;
#endif

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

/* DRAWBUFFERS:1 */

layout(location = 0) out vec4 outColor;

void main() {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    vec2 pixelF = vec2(pixel);
    if (all(greaterThanEqual(pixelF, vTargetRectPx.xy))
     && all(lessThan(pixelF, vTargetRectPx.xy + vTargetRectPx.zw))) {
        vec2 tileLocal = (pixelF + 0.5 - vTargetRectPx.xy) / vTargetRectPx.zw;
        outColor = vec4(bloomDownsampleTile(BLOOM_LEVEL, tileLocal), 1.0);
        return;
    }
#if BLOOM_LEVEL > 0
    // 仅对已写入的低级 tile 区域复制回写；间隔与未写区显式写黑，免疫旧版 OptiFine 忽略 clearColor 残留白底
    bool inTile0 = pixelF.x < vTile0Size.x && pixelF.y < vTile0Size.y;
    bool inPrevStack = pixelF.x >= vTile0Size.x + 4.0 && pixelF.y < vTargetRectPx.y - 4.0;
    if (inTile0 || inPrevStack) {
        outColor = texelFetch(colortex1, pixel, 0);
        return;
    }
#endif
    outColor = vec4(0.0);
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

void main() {
    vec4 pos = ftransform();
    vec2 quadUv = pos.xy / pos.w * 0.5 + 0.5;
    // 将 quad 压缩到 tiles 0~BLOOM_LEVEL 的包围盒以减少填充率浪费，并将当前级矩形预传给片元阶段
    vec2 rectMax = vec2(0.0);
    for (int k = 0; k <= BLOOM_LEVEL; k++) {
        vec4 rect = bloomTileRect(k);
        rectMax = max(rectMax, rect.xy + rect.zw);
    }
    vTargetRectPx = bloomTilePixelRect(BLOOM_LEVEL);
#if BLOOM_LEVEL > 0
    vTile0Size = bloomTilePixelRect(0).zw;
#endif
    vec2 rectUv = quadUv * rectMax;
    pos.xy = (rectUv * 2.0 - 1.0) * pos.w;
    gl_Position = pos;
    vTexCoord = rectUv;
}

#endif
