// 阴影贴图 pass：支持 4 档入口宏以在 Iris 下按几何类型特化，同时保留默认 shadow 兜底兼容 OptiFine：
// - SHADOW_SOLID      ：实心地形 pass（关闭 RSM_GI 时纯深度空 DRAWBUFFERS 满速 Early-Z；开启时高 mip 写 shadowcolor0/1）；
// - SHADOW_CUTOUT     ：镂空地形 pass（自适应 mip 采贴图，开启 RSM_GI 时复用同一次采样写 shadowcolor0/1）；
// - SHADOW_TRANSLUCENT：半透明地形 pass（水面 16-bit 深度 + 彩玻/冰按 alpha 调制透射色，免植物晃动与法线/光照计算）；
// - 默认（shadow）     ：完整兼容路径（OptiFine 全几何 + Iris 实体/方块实体，保持彩玻透射、水深与 RSM 写入）。

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/pipeline/varying_io.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/utils/packing.glsl"
#include "/lib/common/utils/space.glsl"
#if !defined(SHADOW_SOLID) && !defined(SHADOW_TRANSLUCENT)
#include "/lib/common/pipeline/waving.glsl"
#endif

#if !defined(SHADOW_SOLID) || defined(RSM_GI)
noperspective VARYING vec2 vTexCoord;
#endif
#if defined(SHADOW_TRANSLUCENT) || (!defined(SHADOW_SOLID) && !defined(SHADOW_CUTOUT))
noperspective VARYING vec4 vColor;
#elif defined(RSM_GI)
noperspective VARYING vec3 vColor;
#endif
#if defined(SHADOW_TRANSLUCENT) || (!defined(SHADOW_SOLID) && !defined(SHADOW_CUTOUT))
flat VARYING float vIsWater; // 水面标记（block.8）
#endif
#if defined(RSM_GI) && !defined(SHADOW_TRANSLUCENT)
#if defined(SHADOW_SOLID) || defined(SHADOW_CUTOUT)
flat VARYING vec2 vShadowNormalEnc; // shadow 视图迎光半球法线 xy 编码 [0, 1]
#else
noperspective VARYING vec3 vShadowNormal; // 默认路径保留平滑法线（兼容曲面实体）
#endif
noperspective VARYING float vSkyMask; // 预计算 RSM 天光权重 [0, 1]
#endif

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

#ifdef SHADOW_SOLID

#ifdef RSM_GI
/* DRAWBUFFERS:01 */
layout(location = 0) out vec4 outColor;  // shadowcolor0：rgb=sRGB albedo, a=打包天光权重
layout(location = 1) out vec2 outNormal; // shadowcolor1（RG8）：迎光半球法线 xy（零天光写 0）
#else
/* DRAWBUFFERS: */
#endif

void main() {
#ifdef RSM_GI
    // 零 discard 保留硬件 Early-Z；RSM 仅需方块宏观色，高 mip 采样显著降低图集缓存失效率
    vec3 albedo = textureLod(tex, vTexCoord, SHADOW_SOLID_RSM_MIP).rgb * vColor;
    outColor = vec4(albedo, mix(SHADOW_COLOR_RSM_SKY_BASE, 1.0, vSkyMask));
    outNormal = vSkyMask > 0.01 ? vShadowNormalEnc : vec2(0.0);
#endif
}

#elif defined(SHADOW_CUTOUT)

#ifdef RSM_GI
/* DRAWBUFFERS:01 */
layout(location = 0) out vec4 outColor;
layout(location = 1) out vec2 outNormal;
#else
/* DRAWBUFFERS: */
#endif

void main() {
    // 位于 discard 前一致控制流：标准 1:1 自适应 mip 兼顾近景树叶锐度与中远景 L2/VRAM 缓存局部性
    vec4 texCol = texture(tex, vTexCoord);
    if (texCol.a < ALPHA_CUTOUT) discard;
#ifdef RSM_GI
    outColor = vec4(texCol.rgb * vColor, mix(SHADOW_COLOR_RSM_SKY_BASE, 1.0, vSkyMask));
    outNormal = vSkyMask > 0.01 ? vShadowNormalEnc : vec2(0.0);
#endif
}

#elif defined(SHADOW_TRANSLUCENT)

#ifdef RSM_GI
/* DRAWBUFFERS:01 */
layout(location = 0) out vec4 outColor;  // shadowcolor0：水面 16-bit 深度(a=0.5) / 彩玻透射色(a=1)
layout(location = 1) out vec2 outNormal; // shadowcolor1：半透明统一写无效 VPL 标记 0
#else
/* DRAWBUFFERS:0 */
layout(location = 0) out vec4 outColor;
#endif

void main() {
    if (vIsWater > 0.5) {
        // 零纹理采样：16-bit 打包水面阴影深度（deferred 端以 texelFetch 无损解包），彻底免除 PCF 焦散糊化
        outColor = vec4(pack16To2x8(gl_FragCoord.z), 0.0, SHADOW_COLOR_WATER_A);
#ifdef RSM_GI
        outNormal = vec2(0.0);
#endif
        return;
    }
    vec4 color = textureLod(tex, vTexCoord, 0.0) * vColor;
    if (color.a < ALPHA_CUTOUT) discard;
    // 透射色按不透明度调制，避免浅色玻璃或冰投下过饱和彩色阴影
    outColor = vec4(mix(vec3(1.0), color.rgb, color.a), 1.0);
#ifdef RSM_GI
    outNormal = vec2(0.0);
#endif
}

#else

#ifdef RSM_GI
/* DRAWBUFFERS:01 */
layout(location = 0) out vec4 outColor;  // shadowcolor0：不透明 albedo+天光 / 彩玻透射色(a=1) / 水面 16-bit 深度(a=0.5)
layout(location = 1) out vec2 outNormal; // shadowcolor1（RG8）：不透明迎光法线 xy，水面/半透明/零天光写 0
#else
/* DRAWBUFFERS:0 */
layout(location = 0) out vec4 outColor;
#endif

void main() {
    if (vIsWater > 0.5) {
        outColor = vec4(pack16To2x8(gl_FragCoord.z), 0.0, SHADOW_COLOR_WATER_A);
#ifdef RSM_GI
        outNormal = vec2(0.0);
#endif
        return;
    }
    vec4 color = textureLod(tex, vTexCoord, 0.0) * vColor;
    if (color.a < ALPHA_CUTOUT) discard;

    if (color.a < 0.99) {
        // 半透明（彩玻/冰）按不透明度调制透射色，不作为不透明漫反射 VPL 发光
        outColor = vec4(mix(vec3(1.0), color.rgb, color.a), 1.0);
#ifdef RSM_GI
        outNormal = vec2(0.0);
#endif
    } else {
#ifdef RSM_GI
        // 双面植被/实体背光面法线翻正至迎光侧（shadow 视图 +Z），与 SHADOW_CUTOUT 保持一致
        vec3 nShadow = normalize(vShadowNormal);
        if (nShadow.z < 0.0) nShadow = -nShadow;
        outColor = vec4(color.rgb, mix(SHADOW_COLOR_RSM_SKY_BASE, 1.0, vSkyMask));
        outNormal = vSkyMask > 0.01 ? (nShadow.xy * 0.5 + 0.5) : vec2(0.0);
#else
        outColor = vec4(color.rgb, 1.0);
#endif
    }
}

#endif

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

#if !defined(SHADOW_SOLID) && (!defined(SHADOW_CUTOUT) || defined(WAVING_PLANTS))
attribute vec4 mc_Entity; // block.properties 自定义 ID（须用 attribute 以兼容旧版 OptiFine）
#endif
#if defined(WAVING_PLANTS) && !defined(SHADOW_SOLID) && !defined(SHADOW_TRANSLUCENT)
attribute vec4 mc_midTexCoord; // 纹理中点 uv，用于判定草类上顶点
#endif

void main() {
#if defined(SHADOW_SOLID) || defined(SHADOW_TRANSLUCENT)
    // 实心与半透明无需植物晃动：直接走 ftransform() 省去一次完整 mat4 乘法
    gl_Position = ftransform();
#else
    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
#ifdef WAVING_PLANTS
    // 阴影侧零纹理纯解析植物晃动（缩距免 VTF 停顿）
    viewPos = applyPlantWavingShadow(viewPos, shadowModelViewInverse, mat3(shadowModelView),
                                     mc_Entity.x, gl_MultiTexCoord0.t, mc_midTexCoord.t);
#endif
    gl_Position = gl_ProjectionMatrix * viewPos;
#endif
    gl_Position.xy = shadowDistort(gl_Position.xy); // 正交投影下 clip.xy 即 NDC.xy
    gl_Position.z *= SHADOW_DEPTH_SCALE;

#if !defined(SHADOW_SOLID) || defined(RSM_GI)
    vTexCoord = gl_MultiTexCoord0.xy;
#endif
#if defined(SHADOW_TRANSLUCENT) || (!defined(SHADOW_SOLID) && !defined(SHADOW_CUTOUT))
    vColor = gl_Color;
    vIsWater = mc_Entity.x == BLOCK_WATER ? 1.0 : 0.0;
#elif defined(RSM_GI)
    vColor = gl_Color.rgb;
#endif
#if defined(RSM_GI) && !defined(SHADOW_TRANSLUCENT)
#if defined(SHADOW_SOLID) || defined(SHADOW_CUTOUT)
    // 地形面片法线为单位刚体旋转，VS 内直接翻正并编码为 flat 输出，免去片元插值与 normalize
    vec3 nShadow = gl_NormalMatrix * gl_Normal;
    if (nShadow.z < 0.0) nShadow = -nShadow;
    vShadowNormalEnc = nShadow.xy * 0.5 + 0.5;
#else
    // 默认路径保留零法线防御：避免缺失法线的模组方块或实体产生 NaN
    vec3 nShadow = gl_NormalMatrix * gl_Normal;
    float nLenSq = dot(nShadow, nShadow);
    vShadowNormal = nLenSq > 1e-8 ? nShadow * inversesqrt(nLenSq) : vec3(0.0, 0.0, 1.0);
#endif
    float rawSkyLm = (gl_TextureMatrix[1] * gl_MultiTexCoord1).y;
    float skyLm = clamp((rawSkyLm - LIGHTMAP_MIN) / LIGHTMAP_SPAN, 0.0, 1.0);
    vSkyMask = smoothstep(0.0, RSM_VPL_SKY_HIGH, skyLm);
#endif
}

#endif
