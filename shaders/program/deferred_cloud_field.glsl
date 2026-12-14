// 云形状场生成 pass：在 deferred 阶段将低频 2D 云形状场写入 colortex1 预留槽位（128x128），
// 供同帧 deferred_init 伪自阴影采样；CLOUDS_2D 关闭时移出裁剪空间并 discard。

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/noise.glsl"
#include "/lib/common/utils/filters.glsl"
#include "/lib/post/bloom.glsl"
#include "/lib/atmosphere/atmosphere.glsl"
#include "/lib/atmosphere/clouds.glsl"

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

/* DRAWBUFFERS:1 */

layout(location = 0) out vec4 outColor;

void main() {
#ifdef CLOUDS_2D
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    vec4 rect = cloudFieldRect();
    if (all(greaterThanEqual(vec2(pixel), rect.xy))
     && all(lessThan(vec2(pixel), rect.xy + rect.zw))) {
        // 槽位内按相机锚定世界 xz 计算低频形状，边缘容差带写 0
        vec2 texelLocal = (vec2(pixel) - rect.xy + 0.5) / rect.zw;
        vec2 worldXz = cameraPosition.xz + (texelLocal - 0.5) * CLOUDS_2D_FIELD_WORLD;
        outColor = vec4(cloudFieldShape(worldXz / (EARTH_RADIUS + CLOUDS_2D_HEIGHT)), 0.0, 0.0, 1.0);
    } else {
        outColor = vec4(0.0);
    }
#else
    discard;
#endif
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

void main() {
    vec4 pos = ftransform();
#ifdef CLOUDS_2D
    // 将全屏 quad 压缩至云形状场槽位矩形
    vec2 quadUv = pos.xy / pos.w * 0.5 + 0.5;
    vec2 bufSize = vec2(textureSize(colortex1, 0));
    vec4 rect = cloudFieldRect();
    vec2 rectMinUv = rect.xy / bufSize;
    vec2 rectMaxUv = (rect.xy + rect.zw) / bufSize;
    vec2 rectUv = mix(rectMinUv, rectMaxUv, quadUv);
    pos.xy = (rectUv * 2.0 - 1.0) * pos.w;
    gl_Position = pos;
#else
    gl_Position = vec4(2.0, 2.0, 2.0, 1.0); // 移出裁剪空间，跳过光栅化
#endif
}

#endif
