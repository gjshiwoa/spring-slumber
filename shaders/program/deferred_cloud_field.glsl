// 延迟预处理 pass（deferred）：生成 128x128 低频 2D 云形状场（colortex1 右侧，仅 CLOUDS_2D）与
// 128x128 线性 RSM Flux 降采样图块（colortex1 左下，仅 RSM_ACTIVE，将 16 MB shadowcolor0 压至 64 KB 驻留 L1/L2），
// 并同步将 colortex7 的 pass 顺序标记置 1 且透传左下角杂项簇（免除 deferred5 全屏读写 colortex7）。

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/pipeline/varying_io.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/color.glsl"
#include "/lib/common/utils/space.glsl"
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
#ifdef RSM_ACTIVE
flat VARYING float vRsmFluxActive;
#endif

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

#if defined(CLOUDS_2D) || (defined(RSM_GI) && !defined(NETHER) && !defined(END))
/* DRAWBUFFERS:17 */
layout(location = 0) out vec4 outColor; // colortex1：云形状场与 RSM 线性 Flux 槽位
layout(location = 1) out vec4 outMisc;  // colortex7：pass 顺序标记与杂项簇透传
#else
/* DRAWBUFFERS:7 */
layout(location = 0) out vec4 outMisc;  // colortex7：pass 顺序标记与杂项簇透传
#endif

void main() {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    vec2 pixelF = vec2(pixel);
#if defined(CLOUDS_2D) || (defined(RSM_GI) && !defined(NETHER) && !defined(END))
    bool wroteColor = false;
#ifdef CLOUDS_2D
    if (all(greaterThanEqual(pixelF, vCloudRectPx.xy))
     && all(lessThan(pixelF, vCloudRectPx.xy + vCloudRectPx.zw))) {
        // 槽位内按相机锚定世界 xz 计算低频形状
        vec2 texelLocal = (pixelF - vCloudRectPx.xy + 0.5) / vCloudRectPx.zw;
        vec2 worldXz = cameraPosition.xz + (texelLocal - 0.5) * CLOUDS_2D_FIELD_WORLD;
        outColor = vec4(cloudFieldShape(worldXz / (EARTH_RADIUS + CLOUDS_2D_HEIGHT)), 0.0, 0.0, 1.0);
        wroteColor = true;
    }
#endif
#ifdef RSM_ACTIVE
    if (!wroteColor && vRsmFluxActive > 0.5
     && pixel.x < RSM_FLUX_TILE_RES && pixel.y < RSM_FLUX_TILE_RES) {
        // 2x2 盒式 texelFetch 仅平均有效不透明天光 VPL，避免水面打包深度(a=0.5)与低天光洞穴污染边界
        int cellStep = max(shadowMapResolution / RSM_FLUX_TILE_RES, 1);
        int q0 = cellStep >> 2;
        int q1 = max((cellStep * 3) >> 2, q0);
        ivec2 baseTx = pixel * cellStep;
        ivec2 maxTx = ivec2(shadowMapResolution - 1);

        vec4 s0 = texelFetch(shadowcolor0, min(baseTx + ivec2(q0, q0), maxTx), 0);
        vec4 s1 = texelFetch(shadowcolor0, min(baseTx + ivec2(q1, q0), maxTx), 0);
        vec4 s2 = texelFetch(shadowcolor0, min(baseTx + ivec2(q0, q1), maxTx), 0);
        vec4 s3 = texelFetch(shadowcolor0, min(baseTx + ivec2(q1, q1), maxTx), 0);

        const float invSkySpan = 1.0 / (1.0 - SHADOW_COLOR_RSM_SKY_BASE);
        float m0 = clamp((s0.a - SHADOW_COLOR_RSM_SKY_BASE) * invSkySpan, 0.0, 1.0);
        float m1 = clamp((s1.a - SHADOW_COLOR_RSM_SKY_BASE) * invSkySpan, 0.0, 1.0);
        float m2 = clamp((s2.a - SHADOW_COLOR_RSM_SKY_BASE) * invSkySpan, 0.0, 1.0);
        float m3 = clamp((s3.a - SHADOW_COLOR_RSM_SKY_BASE) * invSkySpan, 0.0, 1.0);

        vec3 fluxSum = vec3(0.0);
        float validCnt = 0.0;
        if (m0 > 1e-4) { fluxSum += srgbToLinear(s0.rgb) * m0; validCnt += 1.0; }
        if (m1 > 1e-4) { fluxSum += srgbToLinear(s1.rgb) * m1; validCnt += 1.0; }
        if (m2 > 1e-4) { fluxSum += srgbToLinear(s2.rgb) * m2; validCnt += 1.0; }
        if (m3 > 1e-4) { fluxSum += srgbToLinear(s3.rgb) * m3; validCnt += 1.0; }
        vec3 flux = validCnt > 0.0 ? (fluxSum / validCnt) : vec3(0.0);
        outColor = vec4(flux, 1.0);
        wroteColor = true;
    }
#endif
    if (!wroteColor) {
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
#if defined(CLOUDS_2D) || defined(RSM_ACTIVE)
    vec2 color1Size = vec2(textureSize(colortex1, 0));
#endif
#ifdef CLOUDS_2D
    vec4 cloudRect = cloudFieldRect();
    vCloudRectPx = cloudRect;
    vec2 cloudMaxUv = (cloudRect.xy + cloudRect.zw) / color1Size;
    rectMaxUv = max(rectMaxUv, cloudMaxUv);
#endif
#ifdef RSM_ACTIVE
    // 夜间与水下 RSM 停用，直接跳过 128x128 盒式降采样
    float fluxOn = (isEyeInWater == 0 && viewToWorldDirection(sunPosition).y > 0.0) ? 1.0 : 0.0;
    vRsmFluxActive = fluxOn;
    if (fluxOn > 0.5) {
        rectMaxUv = max(rectMaxUv, min(vec2(float(RSM_FLUX_TILE_RES)) / color1Size, vec2(1.0)));
    }
#endif
    // 压缩全屏 quad 至杂项簇、云形状场与 RSM Flux 槽位的联合最小包围盒
    vec2 rectUv = quadUv * min(rectMaxUv, vec2(1.0));
    pos.xy = (rectUv * 2.0 - 1.0) * pos.w;
    gl_Position = pos;
}

#endif
