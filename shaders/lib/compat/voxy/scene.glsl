// Voxy 深度重建与最近可见表面选择（将 LOD 深度变换至原版观察空间）
// 依赖：constants.glsl、uniforms.glsl、utils/noise.glsl、utils/space.glsl
#ifndef LIB_COMPAT_VOXY_SCENE_GLSL
#define LIB_COMPAT_VOXY_SCENE_GLSL
#if defined(VOXY) && defined(STAGE_FRAGMENT)
bool voxyDepthViewPosition(sampler2D tex, vec2 bufferPx, vec2 jitterUv, out vec3 viewPos) {
    vec2 bufferSize = renderRegionSize();
    ivec2 size = textureSize(tex, 0);
#ifdef SR_UPSCALE
    // SR 与 Voxy 均按整数截断视口直接对应，其他路径按比例映射
    ivec2 pixel = clamp(ivec2(bufferPx), ivec2(0), size - 1);
#else
    ivec2 pixel = clamp(ivec2(bufferPx / bufferSize * vec2(size)), ivec2(0), size - 1);
#endif
    float depth = texelFetch(tex, pixel, 0).r;
    viewPos = vec3(0.0);
    if (depth <= 0.0 || depth >= 1.0) return false;
#ifdef SR_UPSCALE
    // 在深度纹素中心直接去抖，避免先缩放再除回的舍入误差
    vec2 fullUv = (vec2(pixel) + 0.5 - jitterUv * vec2(viewWidth, viewHeight)) / vec2(size);
#else
    vec2 lodBufferUv = (vec2(pixel) + 0.5) / vec2(size);
#if defined(EFFECTIVE_RENDER_SCALE)
    lodBufferUv *= renderRegionScale();
#endif
    vec2 fullUv = applyInverseJitter(lodBufferUv, jitterUv);
#endif
    vec4 lodView = vxProjInv * vec4(fullUv * 2.0 - 1.0, depth * 2.0 - 1.0, 1.0);
    if (abs(lodView.w) < 1e-10) return false;
    // 逐向量变换，避免每像素构造 mat4 乘积
    vec4 nativeView = gbufferModelView * (vxModelViewInv * vec4(lodView.xyz / lodView.w, 1.0));
    viewPos = nativeView.xyz;
    return viewPos.z < 0.0;
}

// 比较原版与 Voxy 深度并选出最近表面（原版手部优先；无几何时保留原版远平面视线）
bool voxyScenePosition(vec2 bufferPx, vec2 jitterUv, float nativeDepth, bool includeTrans,
                       inout vec3 viewPos, out bool lodSurface) {
    bool valid = nativeDepth < 1.0;
    lodSurface = false;
    if (valid && nativeDepth < TAA_HAND_DEPTH) return true;
    vec3 lodPos;
    if (voxyDepthViewPosition(vxDepthTexOpaque, bufferPx, jitterUv, lodPos)
        && (!valid || lodPos.z > viewPos.z)) {
        viewPos = lodPos;
        valid = true;
        lodSurface = true;
    }
    if (includeTrans && voxyDepthViewPosition(vxDepthTexTrans, bufferPx, jitterUv, lodPos)
        && (!valid || lodPos.z > viewPos.z)) {
        viewPos = lodPos;
        valid = true;
        lodSurface = true;
    }
    return valid;
}

bool voxyOpaqueBackgroundPosition(vec2 bufferPx, vec2 jitterUv, float nativeDepth, inout vec3 viewPos) {
    bool lodSurface;
    return voxyScenePosition(bufferPx, jitterUv, nativeDepth, false, viewPos, lodSurface);
}

void voxyVisibleSurfacePosition(vec2 bufferPx, vec2 jitterUv, float nativeDepth,
                                inout vec3 viewPos, inout bool skyPixel) {
    bool lodSurface;
    skyPixel = !voxyScenePosition(bufferPx, jitterUv, nativeDepth, true, viewPos, lodSurface);
}

#if defined(SR_UPSCALE)
// 导出原版投影域深度供 SR 外部接口使用，不回写 depthtex
float voxyWindowDepth(vec3 viewPos) {
    vec4 clip = gbufferProjection * vec4(viewPos, 1.0);
    return clip.z / clip.w * 0.5 + 0.5;
}

vec2 voxySceneMotionVector(vec2 uv, vec3 viewPos) {
    vec4 prevClip = gbufferPreviousProjection * gbufferPreviousModelView * vec4(
        viewToRelativeWorld(viewPos) + cameraPosition - previousCameraPosition, 1.0);
    return prevClip.w > 1e-5 ? prevClip.xy / prevClip.w * 0.5 + 0.5 - uv : vec2(0.0);
}
#endif
#endif
#endif
