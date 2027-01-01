// 不透明几何 gbuffer（terrain_solid / terrain / block / hand）：MRT 写入 colortex4/5。
// colortex4 打包 sRGB albedo（a 通道复用为材质标记/视差自阴影遮蔽度）与高光贴图；colortex5 存八面体观察法线与原始 lmcoord。
// 支持入口宏特化：GBUFFER_SOLID 免 cutout discard 与 TXD 显式导数并支持 early_fragment_tests；
// GBUFFER_PARALLAX 开启地形视差与视差自阴影；GBUFFER_HAND 裁掉植物晃动与 mc_Entity。

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/pipeline/varying_io.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/pipeline/material_texture.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/common/pipeline/waving.glsl"
#include "/lib/common/utils/packing.glsl"
#include "/lib/common/pipeline/material.glsl"
#include "/lib/common/utils/noise.glsl"
#include "/lib/common/pipeline/parallax.glsl"

VARYING vec2 vTexCoord;
#ifdef GBUFFER_SOLID
VARYING vec3 vColor; // 实心不透明几何无顶点 alpha，省 1 路 IPA 插值
#else
VARYING vec4 vColor;
#endif
VARYING vec2 vLmcoord;
#ifdef PBR_MATERIALS
VARYING vec3 vViewPos;
#else
VARYING vec3 vViewNormal; // 非 PBR 档直接插值顶点法线，省 vViewPos、dFdx/dFdy 与 TBN
#endif
#ifndef GBUFFER_HAND
flat VARYING float vMaterialID; // 材质标记（由 mc_Entity 判定）
#endif
#if defined(PARALLAX_ACTIVE) && defined(GBUFFER_PARALLAX)
flat VARYING vec4 vTexCoordAM;  // tile 在图集中的 UV 起点（st）与跨度（pq）
VARYING vec2 vTexCoordLocal;    // 片元在当前 tile 内的局部 UV [0, 1]
#endif

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

/* DRAWBUFFERS:45 */

layout(location = 0) out vec4 outMaterial; // colortex4
layout(location = 1) out vec4 outDetail;  // colortex5

void main() {
#ifdef PBR_MATERIALS
    // 导数须在 discard 前计算，避免边界与 cutout 边缘法线/LOD 异常
    vec3 dp1 = dFdx(vViewPos);
    vec3 dp2 = dFdy(vViewPos);
    vec2 duv1 = dFdx(vTexCoord);
    vec2 duv2 = dFdy(vTexCoord);
#endif

    if (outsideRenderRegion()) discard;

#if defined(PARALLAX_ACTIVE) && defined(GBUFFER_PARALLAX)
    bool tbnValid;
    mat3 tbn = calculateTBN(dp1, dp2, duv1, duv2, tbnValid);
    // 植被薄片与退化 UV 跳过视差；其余地形在视距内按平滑/体素模式步进
    bool skipParallax = !tbnValid || (abs(vMaterialID - MATERIAL_VEGETATION) < 0.5 / 255.0);
    ParallaxTile pTile;
    parallaxInitTile(vTexCoordAM, vViewPos, duv1, duv2, skipParallax, pTile);

    vec2 sampleUv = vTexCoord;
    float dither = 0.0;
    ParallaxResult pRes;
    pRes.uv = vTexCoord;
    pRes.hitLocalUV = vTexCoordLocal;
    pRes.hitHeight = 1.0;
    pRes.normalTS = vec3(0.0, 0.0, 1.0);
    pRes.normalAo = 1.0;
    pRes.hasNormal = false;
    pRes.isSideWall = false;

    if (pTile.valid) {
        vec3 rawViewTS = (-vViewPos) * tbn;
        vec3 viewDirTS = normalize(vec3(rawViewTS.xy * pTile.aspectScale, max(rawViewTS.z, 0.0)));
        dither = temporalBayer64(gl_FragCoord.xy);
        evalParallaxMapping(pTile, vTexCoord, vTexCoordLocal, viewDirTS, duv1, duv2, dither, pRes);
        sampleUv = pRes.uv;
    }

#ifdef GBUFFER_SOLID
    vec3 albedoRgb = sampleMaterialTexture(tex, sampleUv, duv1, duv2).rgb * vColor;
    vec4 color = vec4(albedoRgb, vMaterialID);
#else
    vec4 color = sampleMaterialTexture(tex, sampleUv, duv1, duv2) * vColor;
    if (color.a < CUTOUT_REF) discard;
    color.a = vMaterialID;
#endif

    vec4 specularSample = sampleMaterialTexture(specular, sampleUv, duv1, duv2);
    vec3 viewNormal;
    float normalAo;
    if (pRes.hasNormal) {
        viewNormal = normalize(tbn * pRes.normalTS);
        normalAo = pRes.normalAo;
        if (pRes.isSideWall) {
            // 体素侧壁在极掠角下平滑回退至几何法线，抑制远距锯齿闪烁
            float ndvGeom = max(dot(tbn[2], -normalize(vViewPos)), 0.0);
            float grazeFade = smoothstep(0.0, PARALLAX_VOXEL_GRAZE_END, ndvGeom);
            viewNormal = normalize(mix(tbn[2], viewNormal, grazeFade));
        }
    } else {
#if PARALLAX_TYPE == 1
        // 体素视差不受材质法线贴图影响，顶层与远距回退统一保持纯几何面法线
        viewNormal = tbn[2];
        normalAo = sampleMaterialTexture(normals, sampleUv, duv1, duv2).b;
#else
        vec3 normalSample = sampleMaterialTexture(normals, sampleUv, duv1, duv2).rgb;
        viewNormal = tbnValid ? normalize(tbn * decodeNormalTS(normalSample.rg)) : tbn[2];
        normalAo = normalSample.b;
#endif
    }

    // 叠加 labPBR normals.b 微 AO（sRGB 域乘 sqrt(ao) 近似线性域乘 ao）
    color.rgb = applyNormalMicroAoSrgb(color.rgb, normalAo);

#ifdef PARALLAX_SHADOW_ACTIVE
    if (pTile.valid) {
        vec3 rawLightTS = shadowLightPosition * tbn;
        vec3 lightDirTS = normalize(vec3(rawLightTS.xy * pTile.aspectScale, rawLightTS.z));
        float parallaxShadow = evalParallaxShadow(pTile, pRes, lightDirTS, vLmcoord.y,
                                                  fract(dither + 0.5));
        color.a = encodeParallaxShadowMarker(color.a, parallaxShadow);
    }
#endif

    outMaterial = packGbufferMaterialFromSample(color, specularSample);
    outDetail = packGbufferDetail(viewNormal, vLmcoord);
#else
#ifdef GBUFFER_SOLID
    // 实心无 cutout discard：全部采样均处一致控制流，直接走 TXB
    vec3 albedoRgb = sampleMaterialTexture(tex, vTexCoord).rgb * vColor;
    vec4 color = vec4(albedoRgb, vMaterialID);
#ifdef PBR_MATERIALS
    vec3 normalSample = sampleMaterialTexture(normals, vTexCoord).rgb;
    vec4 specularSample = sampleMaterialTexture(specular, vTexCoord);
#endif
#else
    // cutout 之前 tex 处一致控制流走 TXB
    vec4 color = sampleMaterialTexture(tex, vTexCoord) * vColor;
    if (color.a < CUTOUT_REF) discard;

#ifdef PBR_MATERIALS
    // discard 之后并发发射 normals/specular（显式梯度保规范）重叠长延迟
    vec3 normalSample = sampleMaterialTexture(normals, vTexCoord, duv1, duv2).rgb;
    vec4 specularSample = sampleMaterialTexture(specular, vTexCoord, duv1, duv2);
#endif

    // cutout 结束后复用 a 通道存储材质标记
#ifdef GBUFFER_HAND
    color.a = MATERIAL_NONE;
#else
    color.a = vMaterialID;
#endif
#endif

#ifdef PBR_MATERIALS
    vec3 viewNormal = gbufferViewNormalFromSample(dp1, dp2, duv1, duv2, normalSample);
    color.rgb = applyNormalMicroAoSrgb(color.rgb, normalSample.b);

    outMaterial = packGbufferMaterialFromSample(color, specularSample);
    outDetail = packGbufferDetail(viewNormal, vLmcoord);
#else
    // 非 PBR 档：零 normals/specular 采样、零 TBN；encodeOctahedral 具 L1 齐次尺度不变性，免片元 normalize
    outMaterial = vec4(pack4x8To2x16(color), 0.0, 0.0);
    outDetail = packGbufferDetail(vViewNormal, vLmcoord);
#endif
#endif
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

#ifndef GBUFFER_HAND
// 须使用 attribute vec4 声明以兼容旧版 OptiFine 属性绑定
attribute vec4 mc_Entity;
#if (defined(WAVING_PLANTS) && !defined(GBUFFER_SOLID)) || (defined(PARALLAX_ACTIVE) && defined(GBUFFER_PARALLAX))
attribute vec4 mc_midTexCoord; // 纹理中点 UV（用于植物上下顶点判定与视差 tile 定位）
#endif
#endif

void main() {
    // 显式视图-投影链以便在观察空间插入植物晃动偏移
    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
#if defined(WAVING_PLANTS) && !defined(GBUFFER_HAND)
#ifdef GBUFFER_SOLID
    // 兼容流畅画质（Fast Leaves）树叶进入 solid 队列时的晃动
    viewPos = applyLeavesWaving(viewPos, gbufferModelViewInverse, mat3(gbufferModelView), mc_Entity.x);
#else
    viewPos = applyPlantWaving(viewPos, gbufferModelViewInverse, mat3(gbufferModelView),
                               mc_Entity.x, gl_MultiTexCoord0.t, mc_midTexCoord.t);
#endif
#endif
    gl_Position = applyTAAJitter(gl_ProjectionMatrix * viewPos);
#ifdef PBR_MATERIALS
    vViewPos = viewPos.xyz;
#else
    // 零法线防御：避免缺失法线的模组方块产生 NaN
    vec3 nView = gl_NormalMatrix * gl_Normal;
    float nLenSq = dot(nView, nView);
    vViewNormal = nLenSq > 1e-8 ? nView * inversesqrt(nLenSq) : vec3(0.0, 0.0, 1.0);
#endif
    vTexCoord = gl_MultiTexCoord0.xy;
#if defined(PARALLAX_ACTIVE) && defined(GBUFFER_PARALLAX)
    vec2 midCoord = mc_midTexCoord.st;
    vec2 texMinMid = vTexCoord - midCoord;
    vTexCoordAM = vec4(min(vTexCoord, midCoord - texMinMid), abs(texMinMid) * 2.0);
    vTexCoordLocal = sign(texMinMid) * 0.5 + 0.5;
#endif
#ifdef GBUFFER_SOLID
    vColor = gl_Color.rgb;
#else
    vColor = gl_Color;
#endif
    vLmcoord = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;
#ifndef GBUFFER_HAND
#ifdef GBUFFER_SOLID
    vMaterialID = mc_Entity.x == 18.0 ? MATERIAL_VEGETATION : MATERIAL_NONE;
#else
    vMaterialID = isVegetationId(mc_Entity.x) ? MATERIAL_VEGETATION : MATERIAL_NONE;
#endif
#endif
}

#endif
