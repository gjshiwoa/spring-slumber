// 坐标空间换算、超分运动矢量、阴影扭曲与 TBN 构造
// 依赖：uniforms.glsl（投影与视图矩阵）、constants.glsl（阴影与超分常量）
#ifndef LIB_SPACE_GLSL
#define LIB_SPACE_GLSL

// ---- 坐标换算 ----

// 将 x 从 [e0, e1] 线性重映射到 [v0, v1] 并钳制
float remapSaturate(float x, float e0, float e1, float v0, float v1) {
    float t = clamp((x - e0) / (e1 - e0), 0.0, 1.0);
    return v0 + t * (v1 - v0);
}

// 含远景 LOD 视距的边界雾最大距离（Voxy 单位为区块须 ×16，DH 单位为格）
float boundaryFogDistance() {
    float boundaryDistance = max(far, 1.0);
#ifdef VOXY
    boundaryDistance = max(boundaryDistance, float(vxRenderDistance) * 16.0);
#elif defined(DISTANT_HORIZONS)
    boundaryDistance = max(boundaryDistance, float(dhRenderDistance));
#endif
    return boundaryDistance;
}

// 屏幕空间 [0, 1] -> 观察空间位置（z = 1 对应远平面视线）
vec3 screenToView(vec3 screenPos) {
    vec4 viewPos = gbufferProjectionInverse * vec4(screenPos * 2.0 - 1.0, 1.0);
    return viewPos.xyz / viewPos.w;
}

// 典则对称透视投影的闭式 screenToView，免去每像素 mat4 乘法
vec3 screenToViewCanonical(vec2 uv, float depth) {
    float projC = gbufferProjection[2].z;
    float projD = gbufferProjection[3].z;
    vec2 projXY = 1.0 / vec2(gbufferProjection[0].x, gbufferProjection[1].y);

    vec2 ndc = uv * 2.0 - 1.0;
    float viewZ = -projD / (depth * 2.0 - 1.0 + projC);
    return vec3(ndc * projXY * (-viewZ), viewZ);
}

// 观察空间方向 -> 世界空间方向（纯旋转，不要求归一化）
vec3 viewToWorldDirection(vec3 dirView) {
    return mat3(gbufferModelViewInverse) * dirView;
}

// 观察空间位置 -> 玩家相对世界空间（含逆视图平移，绝对坐标为结果 + cameraPosition）
// 视线方向须用 viewToWorldDirection 旋转获得，不可直接归一化本结果
vec3 viewToRelativeWorld(vec3 viewPos) {
    return (gbufferModelViewInverse * vec4(viewPos, 1.0)).xyz;
}

// 相对世界位置 -> 上一帧无抖动屏幕 UV（随相机几何传 cameraDelta = 0）
vec2 relativeWorldToPreviousScreen(vec3 relativeWorldPos, vec3 cameraDelta) {
    vec4 prevClip = gbufferPreviousProjection * (gbufferPreviousModelView
                  * vec4(relativeWorldPos + cameraDelta, 1.0));
    return prevClip.xy / prevClip.w * 0.5 + 0.5;
}

// 观察空间无穷远方向 -> 上一帧无抖动屏幕 UV（仅受相机旋转影响）
vec2 viewDirectionToPreviousScreen(vec3 dirView) {
    vec4 prevClip = gbufferPreviousProjection * (gbufferPreviousModelView
                  * vec4(viewToWorldDirection(dirView), 0.0));
    return prevClip.xy / prevClip.w * 0.5 + 0.5;
}

// ---- 超分运动矢量（输入为无抖动全视场 UV，返回 prev - cur）----
#if defined(SR_UPSCALE)
// 场景运动矢量：天空仅旋转重投影，手部清零相机位移，出视锥时返回 0
vec2 srSceneMotionVector(vec2 uv, float depth) {
    vec4 prevClip;
    if (depth >= 1.0) {
        prevClip = gbufferPreviousProjection * (gbufferPreviousModelView
                 * vec4(viewToWorldDirection(screenToViewCanonical(uv, 1.0)), 0.0));
    } else {
        vec3 cameraDelta = depth < TAA_HAND_DEPTH ? vec3(0.0)
                         : cameraPosition - previousCameraPosition;
        prevClip = gbufferPreviousProjection * (gbufferPreviousModelView * vec4(
            viewToRelativeWorld(screenToViewCanonical(uv, depth)) + cameraDelta, 1.0));
    }
    return prevClip.w > 1e-5 ? prevClip.xy / prevClip.w * 0.5 + 0.5 - uv : vec2(0.0);
}
#endif
#if defined(SR_ENTITY_VELOCITY)
// 实体运动矢量：velocity 为观察空间至上帧的偏移，curUv 须为透视除后的无抖动 UV
vec2 srEntityMotionVector(vec3 viewPos, vec3 velocity, vec2 curUv) {
    vec4 prevClip = gbufferPreviousProjection * vec4(viewPos + velocity, 1.0);
    return prevClip.w > 1e-5 ? prevClip.xy / prevClip.w * 0.5 + 0.5 - curUv : vec2(0.0);
}
#endif

// ---- 阴影空间换算（写读两侧共用）----

// 阴影线性扭曲因子，提升相机附近纹素密度
float shadowDistortFactor(vec2 ndcXY) {
    return length(ndcXY) * SHADOW_DISTORT_FACTOR + (1.0 - SHADOW_DISTORT_FACTOR);
}

// 扭曲正交阴影 NDC 坐标 xy
vec2 shadowDistort(vec2 ndcXY) {
    return ndcXY / shadowDistortFactor(ndcXY);
}

// 相对世界位置 -> 阴影贴图 UVZ，并输出局部扭曲因子（括号避免保守驱动执行逐像素 mat4*mat4）
vec3 relativeWorldToShadowScreen(vec3 relativeWorldPos, out float distortFactor) {
    vec4 clipPos = shadowProjection * (shadowModelView * vec4(relativeWorldPos, 1.0));
    vec3 ndcPos = clipPos.xyz;
    distortFactor = shadowDistortFactor(ndcPos.xy);
    return vec3(shadowDistort(ndcPos.xy), ndcPos.z * SHADOW_DEPTH_SCALE) * 0.5 + 0.5;
}

#ifdef STAGE_FRAGMENT

// ---- 片段导数法线与 TBN ----

// 由预求位置屏幕导数计算观察空间几何法线（便于推迟至 discard 后调用；零面积三角形回退 +Z）
vec3 geomNormalFromDerivatives(vec3 dp1, vec3 dp2) {
    vec3 c = cross(dp1, dp2);
    float lenSq = dot(c, c);
    return lenSq > 1e-30 ? c * inversesqrt(lenSq) : vec3(0.0, 0.0, 1.0);
}

vec3 calculateGeomNormal(vec3 viewPos) {
    return geomNormalFromDerivatives(dFdx(viewPos), dFdy(viewPos));
}

// 由观察空间位置与 UV 屏幕导数构造 TBN（导数须在 discard 前求好传入；退化 UV 时标记 valid = false）
// 注意：|t|^2 = (|dp| * |duv|)^2 在近景高分屏 + 大图集下可小至 ~1e-14..1e-22，阈值须远小于该量级
mat3 calculateTBN(vec3 dp1, vec3 dp2, vec2 duv1, vec2 duv2, out bool valid) {
    vec3 n = geomNormalFromDerivatives(dp1, dp2);

    vec3 dp2perp = cross(dp2, n);
    vec3 dp1perp = cross(n, dp1);

    vec3 t = dp2perp * duv1.x + dp1perp * duv2.x;
    vec3 b = dp2perp * duv1.y + dp1perp * duv2.y;

    float maxLenSq = max(dot(t, t), dot(b, b));
    if (maxLenSq <= 1e-30) {
        valid = false;
        return mat3(vec3(1.0, 0.0, 0.0), vec3(0.0, 1.0, 0.0), n);
    }
    valid = true;
    float invmax = inversesqrt(maxLenSq);
    return mat3(t * invmax, b * invmax, n);
}

mat3 calculateTBN(vec3 dp1, vec3 dp2, vec2 duv1, vec2 duv2) {
    bool valid;
    return calculateTBN(dp1, dp2, duv1, duv2, valid);
}

#endif

#endif
