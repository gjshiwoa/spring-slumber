// 远景 LOD 统一场景抽象（Voxy / Distant Horizons）：深度重建、最近表面选择、法线坐标映射与 SR 导出
// 依赖：constants.glsl、uniforms.glsl、utils/noise.glsl、utils/space.glsl
// 调用方在 deferred1/2 引入前定义 DH_STAGE_DEFERRED 以选择本帧未含水面的 DH 深度源。
#ifndef LIB_COMPAT_LOD_SCENE_GLSL
#define LIB_COMPAT_LOD_SCENE_GLSL

#ifdef LOD_ACTIVE

// 含 LOD 远景视距的边界雾最大距离（Voxy 单位为区块须 ×16，DH 单位为格）
float lodBoundaryDistance() {
    float boundaryDistance = max(far, 1.0);
#ifdef VOXY
    boundaryDistance = max(boundaryDistance, float(vxRenderDistance) * 16.0);
#elif defined(DISTANT_HORIZONS)
    boundaryDistance = max(boundaryDistance, float(dhRenderDistance));
#endif
    return boundaryDistance;
}

#ifdef STAGE_FRAGMENT

#ifdef VOXY
bool voxyDepthViewPosition(sampler2D tex, vec2 bufferPx, vec2 jitterUv, out vec3 viewPos) {
    // 与写入材质的光栅像素一一对应，避免重映射到相邻深度。
    ivec2 size = textureSize(tex, 0);
    ivec2 pixel = clamp(ivec2(bufferPx), ivec2(0), size - 1);
    float depth = texelFetch(tex, pixel, 0).r;
    viewPos = vec3(0.0);
    if (depth <= 0.0 || depth >= 1.0) return false;
    vec2 fullUv = (vec2(pixel) + 0.5 - jitterUv * vec2(viewWidth, viewHeight)) / vec2(size);
    vec4 lodView = vxProjInv * vec4(fullUv * 2.0 - 1.0, depth * 2.0 - 1.0, 1.0);
    if (abs(lodView.w) < 1e-10) return false;
    // 逐向量变换，避免每像素构造 mat4 乘积
    vec4 nativeView = gbufferModelView * (vxModelViewInv * vec4(lodView.xyz / lodView.w, 1.0));
    viewPos = nativeView.xyz;
    return viewPos.z < 0.0;
}
#elif defined(DISTANT_HORIZONS)
// DH 深度图单点宏配置：deferred 阶段 dh_water 尚未绘制，读 dhDepthTex0 即本帧纯不透明深度，
// 避免拷贝时序差异导致读到上帧残留；dh_water 及之后不透明读 dhDepthTex1、全可见表面读 dhDepthTex0。
#define DH_DEPTH_OPAQUE_DEFERRED dhDepthTex0
#define DH_DEPTH_OPAQUE_POST     dhDepthTex1
#define DH_DEPTH_VISIBLE         dhDepthTex0

#ifdef DH_STAGE_DEFERRED
#define DH_DEPTH_OPAQUE DH_DEPTH_OPAQUE_DEFERRED
#else
#define DH_DEPTH_OPAQUE DH_DEPTH_OPAQUE_POST
#endif

bool dhDepthViewPosition(sampler2D depthTex, vec2 bufferPx, vec2 jitterUv, out vec3 viewPos) {
    ivec2 size = textureSize(depthTex, 0);
    ivec2 pixel = clamp(ivec2(bufferPx), ivec2(0), size - 1);
    float depth = texelFetch(depthTex, pixel, 0).r;
    viewPos = vec3(0.0);
    if (depth <= 0.0 || depth >= 1.0) return false;
    vec2 fullUv = applyInverseJitter((vec2(pixel) + 0.5) / vec2(size), jitterUv);
    vec4 lodView = dhProjectionInverse * vec4(fullUv * 2.0 - 1.0, depth * 2.0 - 1.0, 1.0);
    if (abs(lodView.w) < 1e-10) return false;
    // DH 共享 gbufferModelView，反投影结果已处于原版观察空间
    viewPos = lodView.xyz / lodView.w;
    return viewPos.z < 0.0;
}
#endif

// 重建不透明 LOD 观察空间位置（供 deferred_init 与 SSR 步进调用）
bool lodOpaqueDepthViewPosition(vec2 bufferPx, vec2 jitterUv, out vec3 viewPos) {
#ifdef VOXY
    return voxyDepthViewPosition(vxDepthTexOpaque, bufferPx, jitterUv, viewPos);
#elif defined(DISTANT_HORIZONS)
    return dhDepthViewPosition(DH_DEPTH_OPAQUE, bufferPx, jitterUv, viewPos);
#else
    viewPos = vec3(0.0);
    return false;
#endif
}

// 比较原版与 LOD 深度并选出最近表面（原版手部优先；无几何时保留原版远平面视线）
bool lodScenePosition(vec2 bufferPx, vec2 jitterUv, float nativeDepth, bool includeTrans,
                      inout vec3 viewPos, out bool lodSurface) {
    bool valid = nativeDepth < 1.0;
    lodSurface = false;
#ifdef VOXY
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
#elif defined(DISTANT_HORIZONS)
    // DH 不透明先于原版绘制（原版覆盖 c4/5），dh_water 亦在片元内剔除原版遮挡像素；
    // nativeDepth < 1.0 时原版直接优先，既防 Overdraw 穿帮又免去原版像素的 DH 采样与反投影。
    if (valid) return true;
    vec3 lodPos;
    bool hit = includeTrans
             ? dhDepthViewPosition(DH_DEPTH_VISIBLE, bufferPx, jitterUv, lodPos)
             : dhDepthViewPosition(DH_DEPTH_OPAQUE, bufferPx, jitterUv, lodPos);
    if (hit) {
        viewPos = lodPos;
        lodSurface = true;
        return true;
    }
    return false;
#else
    return valid;
#endif
}

bool lodOpaqueBackgroundPosition(vec2 bufferPx, vec2 jitterUv, float nativeDepth, inout vec3 viewPos) {
    bool lodSurface;
    return lodScenePosition(bufferPx, jitterUv, nativeDepth, false, viewPos, lodSurface);
}

void lodVisibleSurfacePosition(vec2 bufferPx, vec2 jitterUv, float nativeDepth,
                               inout vec3 viewPos, inout bool skyPixel) {
    bool lodSurface;
    skyPixel = !lodScenePosition(bufferPx, jitterUv, nativeDepth, true, viewPos, lodSurface);
}

// LOD 法线坐标转换：Voxy 须由 vxModelView 转至原版观察/世界空间，DH 已在原版观察空间零开销直通
vec3 lodNormalToView(vec3 normalView) {
#ifdef VOXY
    return normalize(mat3(gbufferModelView) * (mat3(vxModelViewInv) * normalView));
#else
    return normalView;
#endif
}

vec3 lodNormalToWorld(vec3 normalView) {
#ifdef VOXY
    return mat3(vxModelViewInv) * normalView;
#else
    return mat3(gbufferModelViewInverse) * normalView;
#endif
}

#if defined(SR_UPSCALE)
// 导出原版投影域深度供 SR 外部接口使用，不回写 depthtex
float lodWindowDepth(vec3 viewPos) {
    vec4 clip = gbufferProjection * vec4(viewPos, 1.0);
    return clip.z / clip.w * 0.5 + 0.5;
}

vec2 lodSceneMotionVector(vec2 uv, vec3 viewPos) {
    vec4 prevClip = gbufferPreviousProjection * (gbufferPreviousModelView * vec4(
        viewToRelativeWorld(viewPos) + cameraPosition - previousCameraPosition, 1.0));
    return prevClip.w > 1e-5 ? prevClip.xy / prevClip.w * 0.5 + 0.5 - uv : vec2(0.0);
}
#endif

#endif // STAGE_FRAGMENT
#endif // LOD_ACTIVE
#endif
