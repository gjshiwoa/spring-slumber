// 远景 LOD 统一场景抽象（Voxy / Distant Horizons）：深度重建、最近表面选择、法线坐标映射与 SR 导出
// 依赖：constants.glsl、uniforms.glsl、utils/noise.glsl、utils/space.glsl
// 调用方在 deferred1/2 引入前定义 DH_STAGE_DEFERRED 以选择本帧未含水面的 DH 深度源。
#ifndef LIB_COMPAT_LOD_SCENE_GLSL
#define LIB_COMPAT_LOD_SCENE_GLSL

#ifdef LOD_ACTIVE

#ifdef STAGE_FRAGMENT

#ifdef VOXY
// Voxy 深度快速求值预计算参数（循环外单次提取，免循环内 textureSize 与 3×mat4 乘法）：
// (gbufferModelView * vxModelViewInv * vxProjInv * ndc).z / (vxProjInv * ndc).w = dot(zRow, ndc) / dot(wRow, ndc)
struct VoxyDepthZParams {
    vec4 zRow;
    vec4 wRow;
    vec2 ndcScale;
    vec2 ndcOffset;
    ivec2 maxPixel;
};

void voxyPrepareDepthZParams(sampler2D depthTex, vec2 jitterUv, out VoxyDepthZParams p) {
    ivec2 size = textureSize(depthTex, 0);
    p.maxPixel = size - 1;
    p.ndcScale = 2.0 / vec2(size);
    p.ndcOffset = (0.5 - jitterUv * vec2(viewWidth, viewHeight)) * p.ndcScale - 1.0;
    vec4 gRowZ = vec4(gbufferModelView[0].z, gbufferModelView[1].z, gbufferModelView[2].z, gbufferModelView[3].z);
    p.zRow = (gRowZ * vxModelViewInv) * vxProjInv;
    p.wRow = vec4(vxProjInv[0].w, vxProjInv[1].w, vxProjInv[2].w, vxProjInv[3].w);
}

// 由已采样的 Voxy 深度与预计算参数直接求原版观察空间 Z（viewZ < 0，仅 9 FMA + 1 除）
bool voxyDepthSampleToViewZ(float depth, ivec2 pixel, VoxyDepthZParams p, out float viewZ) {
    if (depth <= 0.0 || depth >= 1.0) {
        viewZ = 0.0;
        return false;
    }
    vec4 ndc = vec4(vec2(pixel) * p.ndcScale + p.ndcOffset, depth * 2.0 - 1.0, 1.0);
    float w = dot(p.wRow, ndc);
    if (abs(w) < 1e-10) {
        viewZ = 0.0;
        return false;
    }
    viewZ = dot(p.zRow, ndc) / w;
    return viewZ < 0.0;
}

// 由已采样的 Voxy 深度直接求原版观察空间负倒数视深（1/viewZ < 0，供 SSR 屏幕线性比较）
bool voxyDepthSampleToInvViewZ(float depth, ivec2 pixel, VoxyDepthZParams p, out float invViewZ) {
    if (depth <= 0.0 || depth >= 1.0) {
        invViewZ = 1.0;
        return false;
    }
    vec4 ndc = vec4(vec2(pixel) * p.ndcScale + p.ndcOffset, depth * 2.0 - 1.0, 1.0);
    float w = dot(p.wRow, ndc);
    float zNum = dot(p.zRow, ndc);
    if (abs(w) < 1e-10 || abs(zNum) < 1e-10 || zNum * w >= 0.0) {
        invViewZ = 1.0;
        return false;
    }
    invViewZ = w / zNum;
    return true;
}

// 由已采样的 Voxy 深度与像素坐标重建完整原版观察空间 3D 位置（免二次 textureSize/texelFetch）
bool voxyDepthSampleViewPosition(float depth, ivec2 pixel, vec2 ndcScale, vec2 ndcOffset, out vec3 viewPos) {
    viewPos = vec3(0.0);
    if (depth <= 0.0 || depth >= 1.0) return false;
    vec4 ndc = vec4(vec2(pixel) * ndcScale + ndcOffset, depth * 2.0 - 1.0, 1.0);
    vec4 lodView = vxProjInv * ndc;
    if (abs(lodView.w) < 1e-10) return false;
    // 逐向量变换，避免每像素构造 mat4 乘积
    vec4 nativeView = gbufferModelView * (vxModelViewInv * vec4(lodView.xyz / lodView.w, 1.0));
    viewPos = nativeView.xyz;
    return viewPos.z < 0.0;
}

bool voxyDepthViewPosition(sampler2D depthTex, vec2 bufferPx, vec2 jitterUv, out vec3 viewPos) {
    // 与写入材质的光栅像素一一对应，避免重映射到相邻深度。
    ivec2 size = textureSize(depthTex, 0);
    ivec2 pixel = clamp(ivec2(bufferPx), ivec2(0), size - 1);
    float depth = texelFetch(depthTex, pixel, 0).r;
    vec2 ndcScale = 2.0 / vec2(size);
    vec2 ndcOffset = (0.5 - jitterUv * vec2(viewWidth, viewHeight)) * ndcScale - 1.0;
    return voxyDepthSampleViewPosition(depth, pixel, ndcScale, ndcOffset, viewPos);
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

// DH 对称透视闭式观察深度（viewZ < 0），免去每像素 textureSize 与 mat4*vec4
float dhDepthToViewZ(float depth) {
    return -dhProjection[3].z / (depth * 2.0 - 1.0 + dhProjection[2].z);
}

// 由已读取的 DH 深度与无抖动全视场 UV 闭式重建观察空间位置（保留 [2].xy 偏心项兼容）
vec3 dhViewPositionFromDepth(vec2 fullUv, float depth) {
    float viewZ = dhDepthToViewZ(depth);
    vec2 ndc = fullUv * 2.0 - 1.0;
    vec2 viewXY = (ndc + dhProjection[2].xy) / vec2(dhProjection[0].x, dhProjection[1].y) * (-viewZ);
    return vec3(viewXY, viewZ);
}

bool dhDepthViewPosition(sampler2D depthTex, vec2 bufferPx, vec2 jitterUv, out vec3 viewPos) {
    vec2 viewSize = vec2(viewWidth, viewHeight);
    ivec2 pixel = clamp(ivec2(bufferPx), ivec2(0), ivec2(viewSize) - 1);
    float depth = texelFetch(depthTex, pixel, 0).r;
    viewPos = vec3(0.0);
    if (depth <= 0.0 || depth >= 1.0) return false;
    vec2 fullUv = applyInverseJitter((vec2(pixel) + 0.5) / viewSize, jitterUv);
    // DH 共享 gbufferModelView，闭式反投影结果已处于原版观察空间
    viewPos = dhViewPositionFromDepth(fullUv, depth);
    return viewPos.z < 0.0;
}
#endif

// 重建不透明 LOD 观察空间位置（供 deferred_init 调用）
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
    // vxDepthTexOpaque 与 vxDepthTexTrans 共用同一视口与投影，单次 textureSize 并直接以窗口深度择近，仅重建胜出层一次
    ivec2 size = textureSize(vxDepthTexOpaque, 0);
    ivec2 pixel = clamp(ivec2(bufferPx), ivec2(0), size - 1);
    float opDepth = texelFetch(vxDepthTexOpaque, pixel, 0).r;
    float trDepth = includeTrans ? texelFetch(vxDepthTexTrans, pixel, 0).r : 1.0;
    bool hasOp = opDepth > 0.0 && opDepth < 1.0;
    bool hasTr = trDepth > 0.0 && trDepth < 1.0;
    if (!hasOp && !hasTr) return valid;
    float bestVxDepth = (hasOp && hasTr) ? min(opDepth, trDepth) : (hasOp ? opDepth : trDepth);
    vec2 ndcScale = 2.0 / vec2(size);
    vec2 ndcOffset = (0.5 - jitterUv * vec2(viewWidth, viewHeight)) * ndcScale - 1.0;
    vec3 lodPos;
    if (voxyDepthSampleViewPosition(bestVxDepth, pixel, ndcScale, ndcOffset, lodPos)
        && (!valid || lodPos.z > viewPos.z)) {
        viewPos = lodPos;
        valid = true;
        lodSurface = true;
    }
    return valid;
#elif defined(DISTANT_HORIZONS)
    // DH 不透明先于原版绘制（原版覆盖 c4/5），不透明阶段原版直接优先；
    // 全可见阶段（includeTrans == true）：仅当原版深度远于 dhNearPlane 且 dhDepthTex0 < dhDepthTex1
    // （确认 dh_water 绘制了半透明而非粗粒度 DH 不透明重叠）时比较深度取近者。
    if (valid) {
#ifndef DH_STAGE_DEFERRED
        if (includeTrans && nativeDepth >= TAA_HAND_DEPTH && -viewPos.z > dhNearPlane) {
            vec2 viewSize = vec2(viewWidth, viewHeight);
            ivec2 pixel = clamp(ivec2(bufferPx), ivec2(0), ivec2(viewSize) - 1);
            float dhVis = texelFetch(DH_DEPTH_VISIBLE, pixel, 0).r;
            if (dhVis > 0.0 && dhVis < 1.0 && dhVis < texelFetch(DH_DEPTH_OPAQUE_POST, pixel, 0).r) {
                float dhZ = dhDepthToViewZ(dhVis);
                if (dhZ < 0.0 && dhZ > viewPos.z) {
                    vec2 fullUv = applyInverseJitter((vec2(pixel) + 0.5) / viewSize, jitterUv);
                    viewPos = dhViewPositionFromDepth(fullUv, dhVis);
                    lodSurface = true;
                }
            }
        }
#endif
        return true;
    }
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
// 导出原版投影域深度供 SR 外部接口使用（闭式透视投影，免 mat4 乘法），不回写 depthtex
float lodWindowDepth(vec3 viewPos) {
    return 0.5 * (1.0 - gbufferProjection[2].z - gbufferProjection[3].z / viewPos.z);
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
