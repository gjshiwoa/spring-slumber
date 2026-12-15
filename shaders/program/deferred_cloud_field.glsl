// 延迟预处理 pass（deferred）：生成 128x128 低频 2D 云形状场（colortex1，仅 CLOUDS_2D），
// 并同步将 colortex7 的 pass 顺序标记置 1 且透传左下角杂项簇（免除 deferred1 全屏读写 colortex7）。

#define COLORTEX3_IS_3D
#include "/lib/common/globals/constants.glsl"
#include "/lib/common/pipeline/varying_io.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/noise.glsl"
#include "/lib/common/utils/filters.glsl"
#include "/lib/post/bloom.glsl"
#ifdef CLOUDS_2D
#include "/lib/atmosphere/atmosphere.glsl"
#include "/lib/atmosphere/clouds.glsl"
#endif

flat VARYING vec2 vMiscRectMaxPx;
#ifdef CLOUDS_2D
flat VARYING vec4 vCloudRectPx;
#endif

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

#ifdef CLOUDS_2D
/* DRAWBUFFERS:17 */
layout(location = 0) out vec4 outColor; // colortex1：云形状场槽位
layout(location = 1) out vec4 outMisc;  // colortex7：pass 顺序标记与杂项簇透传
#else
/* DRAWBUFFERS:7 */
layout(location = 0) out vec4 outMisc;  // colortex7：pass 顺序标记与杂项簇透传
#endif

void main() {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    vec2 pixelF = vec2(pixel);
#ifdef CLOUDS_2D
    if (all(greaterThanEqual(pixelF, vCloudRectPx.xy))
     && all(lessThan(pixelF, vCloudRectPx.xy + vCloudRectPx.zw))) {
        // 槽位内按相机锚定世界 xz 计算低频形状，其余区域写 0
        vec2 texelLocal = (pixelF - vCloudRectPx.xy + 0.5) / vCloudRectPx.zw;
        vec2 worldXz = cameraPosition.xz + (texelLocal - 0.5) * CLOUDS_2D_FIELD_WORLD;
        outColor = vec4(cloudFieldShape(worldXz / (EARTH_RADIUS + CLOUDS_2D_HEIGHT)), 0.0, 0.0, 1.0);
    } else {
        outColor = vec4(0.0);
    }
#endif
    // 写入 pass 顺序标记 1（标志已过 deferred），杂项包围盒内透传保值、盒外写 0
    if (pixel == PASS_ORDER_MARKER_TEXEL) {
        outMisc = vec4(1.0);
    } else if (all(lessThan(pixelF, vMiscRectMaxPx))) {
        outMisc = texelFetch(colortex7, pixel, 0);
    } else {
        outMisc = vec4(0.0);
    }
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

void main() {
    vec4 pos = ftransform();
    vec2 quadUv = pos.xy / pos.w * 0.5 + 0.5;
    vec2 miscSize = vec2(textureSize(colortex7, 0));
#ifdef DIM_NO_ATMOSPHERE
    // 下界/末地 colortex7 仅保留曝光槽与顺序标记（y=0 行前 SKYVIEW_LUT_ORIGIN_X 纹素）
    vec2 miscMaxPx = vec2(float(SKYVIEW_LUT_ORIGIN_X), 1.0);
    vec2 rectMaxUv = miscMaxPx / miscSize;
#else
    vec2 miscMaxUv = bloomMiscRectMax();
    vec2 miscMaxPx = ceil(miscMaxUv * miscSize);
    vec2 rectMaxUv = miscMaxUv;
#endif
    vMiscRectMaxPx = miscMaxPx;
#ifdef CLOUDS_2D
    vec4 cloudRect = cloudFieldRect();
    vCloudRectPx = cloudRect;
    vec2 cloudMaxUv = (cloudRect.xy + cloudRect.zw) / vec2(textureSize(colortex1, 0));
    rectMaxUv = max(rectMaxUv, cloudMaxUv);
#endif
    // 压缩全屏 quad 至杂项簇与云形状场的联合最小包围盒
    vec2 rectUv = quadUv * rectMaxUv;
    pos.xy = (rectUv * 2.0 - 1.0) * pos.w;
    gl_Position = pos;
}

#endif
