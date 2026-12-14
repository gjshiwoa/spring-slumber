// 不透明几何 gbuffer（terrain / block / hand）：MRT 写入 colortex4/5。
// colortex4 打包 sRGB albedo（a 通道复用为材质标记）与高光贴图；colortex5 存八面体观察法线与原始 lmcoord。
// 植被标记与植物晃动由 block.properties 的 mc_Entity 驱动，与 shadow 阶段共享晃动函数。

#include "/lib/common/globals/constants.glsl"
#include "/lib/common/pipeline/varying_io.glsl"
#include "/lib/common/globals/uniforms.glsl"
#include "/lib/common/pipeline/material_texture.glsl"
#include "/lib/common/utils/space.glsl"
#include "/lib/common/pipeline/waving.glsl"
#include "/lib/common/utils/packing.glsl"
#include "/lib/common/pipeline/material.glsl"
#include "/lib/common/pipeline/wetness.glsl"
#include "/lib/common/utils/noise.glsl"

VARYING vec2 vTexCoord;
VARYING vec4 vColor;
VARYING vec2 vLmcoord;
VARYING vec3 vViewPos;
flat VARYING float vMaterialID; // 材质标记（由 mc_Entity 判定）

// ================================ FRAGMENT ================================
#ifdef STAGE_FRAGMENT

/* DRAWBUFFERS:45 */

layout(location = 0) out vec4 outMaterial; // colortex4
layout(location = 1) out vec4 outDetail;  // colortex5

void main() {
    // 导数须在 discard 前计算，避免 cutout 边缘法线与 LOD 异常
    vec3 dp1 = dFdx(vViewPos);
    vec3 dp2 = dFdy(vViewPos);
    vec2 duv1 = dFdx(vTexCoord);
    vec2 duv2 = dFdy(vTexCoord);

    if (outsideRenderRegion()) discard;
    vec4 color = sampleMaterialTexture(tex, vTexCoord, duv1, duv2) * vColor;
    if (color.a < CUTOUT_REF) discard;

    // cutout 结束后复用 a 通道存储材质标记
    color.a = vMaterialID;

    vec3 geomNormalView;
    vec3 viewNormal = gbufferViewNormal(dp1, dp2, duv1, duv2, vTexCoord, geomNormalView);

#if defined(WET_SURFACE) && defined(WET_SURFACE_GBUFFER)
    // 雨天地表湿滑：按露天度、朝上度与水坑噪声将法线压向几何面法线（hand 不启用）
    if (rainStrength > 0.0 && vLmcoord.y > WET_SKY_LM_LOW) {
        vec3 geomNormalW = mat3(gbufferModelViewInverse) * geomNormalView;
        float wetGate = terrainWetnessSkyGate(vLmcoord.y) * terrainWetnessUpGate(geomNormalW.y);
        if (wetGate > 0.0) {
            // 保留逆视图平移，使噪声锚点与 deferred2 一致
            vec2 worldXz = viewToRelativeWorld(vViewPos).xz + cameraPosition.xz;
            float wet = terrainWetnessFromGate(worldXz, wetGate);
            if (wet > 0.0) viewNormal = normalize(mix(viewNormal, geomNormalView, wet));
        }
    }
#endif

    outMaterial = packGbufferMaterial(color, vTexCoord, duv1, duv2);
    outDetail = packGbufferDetail(viewNormal, vLmcoord);
}

#endif

// ================================= VERTEX =================================
#ifdef STAGE_VERTEX

// 须使用 attribute vec4 声明以兼容旧版 OptiFine 属性绑定
attribute vec4 mc_Entity;

#ifdef WAVING_PLANTS
attribute vec4 mc_midTexCoord; // 纹理中点 UV，用于区分草类上下顶点
#endif

void main() {
    // 显式视图-投影链以便在观察空间插入植物晃动偏移
    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
#ifdef WAVING_PLANTS
    viewPos = applyPlantWaving(viewPos, gbufferModelViewInverse, mat3(gbufferModelView),
                               mc_Entity.x, gl_MultiTexCoord0.t, mc_midTexCoord.t);
#endif
    gl_Position = applyTAAJitter(gl_ProjectionMatrix * viewPos);
    vViewPos = viewPos.xyz;
    vTexCoord = gl_MultiTexCoord0.xy;
    vColor = gl_Color;
    vLmcoord = (gl_TextureMatrix[1] * gl_MultiTexCoord1).xy;
    vMaterialID = isVegetationId(mc_Entity.x) ? MATERIAL_VEGETATION : MATERIAL_NONE;
}

#endif
