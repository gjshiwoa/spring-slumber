// pass 执行时机判定：通过 colortex7 标记槽区分当前 gbuffer pass 位于 deferred 之前还是之后
// 周期：composite12 复位 0 -> deferred 前读 0 -> deferred_init 写 1 -> deferred 后读 1
// 依赖：constants.glsl（PASS_ORDER_MARKER_TEXEL）、uniforms.glsl（gaux4）
#ifndef LIB_PASS_ORDER_MARKER_GLSL
#define LIB_PASS_ORDER_MARKER_GLSL

// gbuffers 阶段读 colortex7 须使用别名 gaux4
bool isAfterDeferred() {
    return texelFetch(gaux4, PASS_ORDER_MARKER_TEXEL, 0).r > 0.5;
}

#endif
